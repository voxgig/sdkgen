# ProjectName SDK pipeline test
#
# Direct unit tests for the operation-pipeline utilities. The generated
# entity tests exercise the happy path; these drive the error and edge
# branches (missing spec/response/result, 4xx handling, transport
# failures, feature ordering, auth header shaping) that a normal
# success-path op never reaches. All utilities are reached through the
# client's utility view, so this suite is API-agnostic.

require "minitest/autorun"
require "date"
require "delegate"
require "json"
require "net/http"
require "pathname"
require "set"
require "socket"
require "stringio"
begin
  require "bigdecimal"
rescue LoadError
  nil
end
require_relative "../ProjectName_sdk"
require_relative "runner"

class PipelineTest < Minitest::Test
  def setup
    @client = ProjectNameSDK.test(nil, nil)
    @utility = @client.get_utility
  end

  # Fake client so the exact options shape is controlled (prepare_auth).
  class OptClient
    def initialize(options)
      @options = options
    end

    def options
      out = ProjectNameStruct.clone(@options)
      out.is_a?(Hash) ? out : {}
    end
  end

  def make_ctx(opname: "load", client: nil, utility: nil)
    utility ||= @utility
    ctx = utility.make_context.call({
      "opname" => opname,
      "client" => client || @client,
      "utility" => utility,
    }, nil)
    ctx.options = ctx.client.options if ctx.options.nil? && ctx.client.respond_to?(:options)
    ctx
  end

  # A context with options of its own, read as make_options would read them:
  # at this SDK's paths, and without the client's table.
  def own(ctx, options)
    ctx.options = ProjectNameTestRunner.at_path(options)
    ctx.optable = nil
    ctx
  end

  # Transport-shaped response with a re-readable body + lowercase headers.
  def resp(status, data = nil, headers = nil)
    h = {}
    (headers || {}).each { |k, v| h[k.to_s.downcase] = v }
    ProjectNameResponse.new({
      "status" => status,
      "statusText" => status < 400 ? "OK" : "ERR",
      "body" => "body",
      "json" => -> { data },
      "headers" => h,
    })
  end

  # A body that counts the times it is let go.
  class LetGo
    attr_reader :released

    def initialize
      @released = 0
    end

    def close
      @released += 1
    end
  end

  # A transport's answer whose body counts the times it is let go.
  def counted(status, body)
    { "status" => status, "statusText" => status < 400 ? "OK" : "ERR", "headers" => {},
      "json" => -> { { "ok" => status < 400 } }, "body" => body }
  end

  def spec_of(map = {})
    ProjectNameSpec.new({ "step" => "s", "method" => "GET", "headers" => {} }.merge(map))
  end

  # A utility view whose fetcher (or other member) is overridden.
  def util_with(fetcher)
    u = @client.get_utility
    u.fetcher = fetcher
    u
  end


  # === feature order ===
  # options["feature"] accepts an ordered ARRAY (developer add-order) or a map
  # (defaults test-first); make_options records the resolved order in the
  # option table.

  # The config declares each feature named here, and the server the options
  # name: make_options refuses any other. The order is of the active ones, as
  # the constructor reads it: an option filled in names its feature too.
  def resolve_order(feature)
    ctx = @utility.make_context.call({
      "client" => @client,
      "utility" => @utility,
    }, nil)
    ctx.options = ProjectNameTestRunner.at_path({ "feature" => feature })
    named = ProjectNameTestRunner.walk(ctx.options, ProjectNameTestRunner.path_of("server.name"))
    ctx.config = { "options" => {},
                   "servers" => [{ "name" => named, "url" => "https://order.example.test" }],
                   "feature" => { "cache" => {}, "metrics" => {}, "retry" => {}, "test" => {} } }
    @utility.make_options.call(ctx)
    order = ProjectNameUtilities.option(ctx, ProjectNameUtilities::DERIVED["featureorder"]) || []
    order.select { |name| ProjectNameUtilities.feature_option(ctx, name, "active") == true }.join(",")
  end

  def test_feature_order_map_is_test_first
    assert_equal "test,metrics", resolve_order({
      "metrics" => { "active" => true },
      "test" => { "active" => true },
    })
  end

  def test_feature_order_array_preserves_order
    assert_equal "metrics,test", resolve_order([
      { "name" => "metrics", "active" => true },
      { "name" => "test", "active" => true },
    ])
  end

  def test_feature_order_no_test_deterministic
    assert_equal "cache,retry", resolve_order({
      "retry" => { "active" => true },
      "cache" => { "active" => true },
    })
  end


  # === make_point ===

  def test_make_point_rejects_a_disallowed_operation
    ctx = make_ctx(opname: "nope")
    _, err = @utility.make_point.call(ctx)
    assert_equal "point_op_allow", err.code
  end

  def test_make_point_rejects_an_operation_with_no_endpoints
    ctx = make_ctx
    ctx.op.points = []
    _, err = @utility.make_point.call(ctx)
    assert_equal "point_no_points", err.code
  end

  def test_make_point_returns_the_single_point
    ctx = make_ctx
    point = { "parts" => ["a"], "args" => { "params" => [] } }
    ctx.op.points = [point]
    out, err = @utility.make_point.call(ctx)
    assert_nil err
    assert_equal point, out
  end

  def test_make_point_short_circuits_a_feature_supplied_point
    ctx = make_ctx
    preset = { "parts" => ["a"] }
    ctx.out["point"] = preset
    out, err = @utility.make_point.call(ctx)
    assert_nil err
    assert_equal preset, out
  end

  def test_make_point_surfaces_a_feature_supplied_error
    # The PrePoint short-circuit analog: a feature (e.g. rbac) places an
    # error in ctx.out["point"]; make_point must fail before any network.
    ctx = make_ctx
    denial = ctx.make_error("rbac_denied", "denied")
    ctx.out["point"] = denial
    out, err = @utility.make_point.call(ctx)
    assert_nil out
    assert_equal "rbac_denied", err.code
  end


  def test_make_point_an_allow_list_entry_may_name_an_action
    plain = { "method" => "GET", "parts" => ["episode", "{id}"], "select" => { "exist" => ["id"] } }
    audio = { "method" => "GET", "parts" => ["episode", "{id}", "audio"],
              "select" => { "exist" => ["id"], "$action" => "audio" } }
    point = ->(allow, reqmatch) {
      ctx = make_ctx
      ctx.op = ProjectNameOperation.new({
        "name" => "load", "entity" => "episode", "input" => "match", "points" => [plain, audio] })
      own(ctx, { "allow" => { "op" => [allow] } })
      ctx.reqmatch = reqmatch
      ctx.match = {}
      out, err = @utility.make_point.call(ctx)
      err.nil? ? out : err.code
    }
    audio_req = { "$action" => "audio", "id" => "e1" }
    record_req = { "id" => "e1" }
    assert_same audio, point.call("episode.load:audio", audio_req)
    assert_equal "point_op_allow", point.call("episode.load:audio", record_req)
    assert_same audio, point.call("Episode.Load:AUDIO", audio_req)
    assert_equal "point_op_allow", point.call("episode.load:video", audio_req)
    assert_same audio, point.call("episode.load", audio_req)
    assert_same audio, point.call("load", audio_req)
    assert_same plain, point.call("load", record_req)
    assert_equal "point_op_allow", point.call("list", record_req)
  end

  def test_make_point_an_action_refusal_names_the_action
    ctx = make_ctx
    ctx.op = ProjectNameOperation.new({ "name" => "load", "entity" => "episode", "input" => "match",
                                        "points" => [{ "parts" => ["a"] }] })
    own(ctx, { "allow" => { "op" => ["list"] } })
    ctx.reqmatch = { "$action" => "audio" }
    _, err = @utility.make_point.call(ctx)
    assert_includes err.message, "Operation \"load:audio\""
  end

  def test_make_point_a_create_reaches_the_route_its_match_or_a_default_fills
    byid = { "method" => "POST", "parts" => ["pet", "{id}"],
             "args" => { "params" => [{ "name" => "id", "orig" => "petId" }] },
             "select" => { "exist" => ["id"] } }
    plain = { "method" => "POST", "parts" => ["pet"], "args" => { "params" => [] }, "select" => {} }
    create = ->(params, match, reqdata) {
      ctx = make_ctx
      ctx.op = ProjectNameOperation.new({
        "name" => "create", "entity" => "pet", "input" => "data", "points" => [byid, plain] })
      own(ctx, ProjectNameTestRunner.at_home(ctx.options || {}).merge("params" => params))
      ctx.match = match
      ctx.reqmatch = {}
      ctx.reqdata = reqdata
      ctx.data = {}
      out, err = @utility.make_point.call(ctx)
      assert_nil err
      out
    }
    assert_same byid, create.call({}, { "id" => 101 }, {})
    assert_same byid, create.call({ "id" => 101 }, {}, {})
    assert_same byid, create.call({ "petId" => 101 }, {}, {})
    assert_same byid, create.call({}, {}, { "id" => 101 })
    assert_same plain, create.call({}, {}, {})
  end

  def test_make_point_the_route_the_call_names_most_closely_wins
    header = [{ "name" => "lw_client", "orig" => "Lw-Client" }]
    users = { "method" => "GET", "parts" => ["v2", "users"],
              "args" => { "header" => header, "params" => [] }, "select" => { "exist" => ["lw_client"] } }
    seat = { "method" => "GET", "parts" => ["v2", "seats", "{seat_id}", "users"],
             "args" => { "header" => header, "params" => [{ "name" => "seat_id", "orig" => "id" }] },
             "select" => { "exist" => ["seat_id"] } }
    ctx = make_ctx
    ctx.op = ProjectNameOperation.new({
      "name" => "list", "entity" => "user", "input" => "match", "points" => [users, seat] })
    ctx.reqmatch = { "seat_id" => "p1", "lw_client" => "h1" }
    ctx.match = {}
    out, err = @utility.make_point.call(ctx)
    assert_nil err
    assert_same seat, out
  end


  # === make_spec ===

  def test_make_spec_short_circuits_a_feature_supplied_spec
    ctx = make_ctx
    preset = spec_of("method" => "GET")
    ctx.out["spec"] = preset
    out, err = @utility.make_spec.call(ctx)
    assert_nil err
    assert_equal preset, out
  end


  # === make_response ===

  def test_make_response_guards_missing_spec_response_result
    ctx = make_ctx
    ctx.spec = nil
    ctx.response = resp(200)
    ctx.result = ProjectNameResult.new({})
    _, err = @utility.make_response.call(ctx)
    assert_equal "response_no_spec", err.code

    ctx = make_ctx
    ctx.spec = spec_of
    ctx.response = nil
    ctx.result = ProjectNameResult.new({})
    _, err = @utility.make_response.call(ctx)
    assert_equal "response_no_response", err.code

    ctx = make_ctx
    ctx.spec = spec_of
    ctx.response = resp(200)
    ctx.result = nil
    _, err = @utility.make_response.call(ctx)
    assert_equal "response_no_result", err.code
  end

  def test_make_response_4xx_sets_result_err_and_copies_headers
    ctx = make_ctx
    ctx.spec = spec_of
    ctx.response = resp(404, nil, { "x-a" => "1" })
    ctx.result = ProjectNameResult.new({})
    _, err = @utility.make_response.call(ctx)
    assert_nil err
    refute_nil ctx.result.err
    assert_equal 404, ctx.result.status
    assert_equal "1", ctx.result.headers["x-a"]
    assert_equal false, ctx.result.ok
  end

  def test_make_response_2xx_parses_the_body_and_marks_ok
    ctx = make_ctx
    ctx.spec = spec_of
    ctx.response = resp(200, { "v" => 1 })
    ctx.result = ProjectNameResult.new({})
    _, err = @utility.make_response.call(ctx)
    assert_nil err
    assert_equal true, ctx.result.ok
    assert_equal({ "v" => 1 }, ctx.result.body)
  end

  def test_make_response_records_to_ctrl_explain
    ctx = make_ctx
    ctx.ctrl.explain = {}
    ctx.spec = spec_of
    ctx.response = resp(200, { "v" => 2 })
    ctx.result = ProjectNameResult.new({})
    @utility.make_response.call(ctx)
    refute_nil ctx.ctrl.explain["result"]
  end

  def test_make_response_short_circuits_a_feature_supplied_response
    ctx = make_ctx
    preset = resp(299)
    ctx.out["response"] = preset
    ctx.spec = spec_of
    ctx.response = resp(200)
    ctx.result = ProjectNameResult.new({})
    out, err = @utility.make_response.call(ctx)
    assert_nil err
    assert_equal preset, out
  end


  # A failed call's answer that offers no json(): no step reads its body.
  def test_make_response_an_unread_answer_to_a_failed_call_is_let_go_once
    shapes = {}
    [["its own error", 200, false], ["a failed status", 503, false], ["read by its json", 503, true]]
      .each do |shape, status, reads|
      body = LetGo.new
      answer = counted(status, body)
      answer.delete("json") unless reads
      answer["err"] = ProjectNameError.new("own", code: "own") if status == 200
      ctx = make_ctx
      ctx.spec = spec_of
      ctx.response = ProjectNameResponse.new(answer)
      ctx.result = ProjectNameResult.new({})
      _, err = @utility.make_response.call(ctx)
      assert_nil err, shape
      refute_nil ctx.result.err, shape
      shapes[shape] = body.released
    end
    assert_equal({ "its own error" => 1, "a failed status" => 1, "read by its json" => 0 }, shapes,
      "the answers were let go #{shapes} time(s)")
  end


  # === make_result ===

  def test_make_result_guards_missing_spec_and_result
    ctx = make_ctx
    ctx.spec = nil
    ctx.result = ProjectNameResult.new({})
    _, err = @utility.make_result.call(ctx)
    assert_equal "result_no_spec", err.code

    ctx = make_ctx
    ctx.spec = spec_of
    ctx.result = nil
    _, err = @utility.make_result.call(ctx)
    assert_equal "result_no_result", err.code
  end

  def make_fake_entity(made)
    fake = Object.new
    fake.define_singleton_method(:make) do
      rec = Object.new
      rec.define_singleton_method(:data_set) { |d| made << d }
      rec
    end
    fake
  end

  def test_make_result_list_op_wraps_resdata_into_entities
    made = []
    ctx = @utility.make_context.call({
      "opname" => "list",
      "client" => @client,
      "utility" => @utility,
      "entity" => make_fake_entity(made),
    }, nil)
    ctx.spec = spec_of
    ctx.result = ProjectNameResult.new({
      "ok" => true, "resdata" => [{ "a" => 1 }, "b.md"],
    })
    result, err = @utility.make_result.call(ctx)
    assert_nil err
    assert_equal 2, result.resdata.length
    assert_equal 2, made.length
    assert_equal [{ "a" => 1 }, "b.md"], made
  end

  def test_make_result_empty_list_yields_an_empty_resdata_array
    made = []
    ctx = @utility.make_context.call({
      "opname" => "list",
      "client" => @client,
      "utility" => @utility,
      "entity" => make_fake_entity(made),
    }, nil)
    ctx.spec = spec_of
    ctx.result = ProjectNameResult.new({ "ok" => true, "resdata" => [] })
    result, err = @utility.make_result.call(ctx)
    assert_nil err
    assert_equal [], result.resdata
  end

  def test_make_result_short_circuits_a_preset_result
    ctx = make_ctx
    preset = ProjectNameResult.new({ "ok" => true })
    ctx.out["result"] = preset
    out, err = @utility.make_result.call(ctx)
    assert_nil err
    assert_equal preset, out
  end

  ITEMS = [{ "id" => "item0" }, { "id" => "item1" }, { "id" => "item2" }].freeze

  # The first entity the client makes that has an operation, whatever this API
  # names it.
  def an_entity(client, op = :make)
    client.public_methods(false).sort.each do |m|
      next unless m.to_s.match?(/\A[A-Z]/)
      ent = begin
        client.public_send(m)
      rescue StandardError, ArgumentError
        next
      end
      return ent if ent.respond_to?(op)
    end
    skip("this SDK has no entity with a #{op}")
  end

  # A hook that records each name it fires, in front of the client's own.
  def recording(utility, fired)
    hook = utility.feature_hook
    utility.feature_hook = lambda do |ctx, name|
      fired << name
      hook.call(ctx, name)
    end
  end

  def test_make_result_each_listed_record_is_one_entity_on_the_client_utility
    ent = an_entity(@client)
    utility = @client.get_root_ctx.utility
    fired = []
    recording(utility, fired)

    ctx = utility.make_context.call({ "opname" => "list" }, ent.instance_variable_get(:@_entctx))
    ctx.spec = spec_of
    ctx.result = ProjectNameResult.new({ "ok" => true, "resdata" => ITEMS.map(&:dup) })
    result, err = utility.make_result.call(ctx)
    assert_nil err

    counts = %w[PostConstructEntity SetData GetData].map { |name| fired.count(name) }
    assert_equal [3, 3, 0], counts
    result.resdata.each do |listed|
      assert_same utility, listed.instance_variable_get(:@_utility)
    end
    assert_equal ITEMS, result.resdata.map(&:data_get)
  end

  def test_an_entity_context_makes_its_maps_when_first_read
    ctx = an_entity(@client).instance_variable_get(:@_entctx)
    %i[out data reqdata match reqmatch].each do |name|
      assert_nil ctx.instance_variable_get(:"@#{name}"), "#{name} was made before it was read"
      made = ctx.public_send(name)
      assert_equal({}, made)
      assert_same made, ctx.public_send(name)
    end
  end

  def test_an_entity_sees_a_utility_member_the_client_sets_after_the_entity_was_made
    ent = an_entity(@client)
    seen = []
    recording(@client.get_root_ctx.utility, seen)
    ent.data_set({ "id" => "item0" })
    assert_equal ["SetData"], seen
  end


  # === make_request ===

  def test_make_request_guards_a_missing_spec
    ctx = make_ctx
    ctx.spec = nil
    _, err = @utility.make_request.call(ctx)
    assert_equal "request_no_spec", err.code
  end

  def request_spec
    spec_of("base" => "http://h", "path" => "a")
  end

  def test_make_request_a_transport_error_tuple_lands_on_the_response
    boom = ProjectNameError.new("boom", code: "boom")
    u = util_with(->(_c, _u, _f) { [nil, boom] })
    ctx = make_ctx(utility: u)
    ctx.spec = request_spec
    response, err = u.make_request.call(ctx)
    assert_nil err
    assert_equal boom, response.err
  end

  def test_make_request_a_nil_transport_result_becomes_a_response_error
    u = util_with(->(_c, _u, _f) { [nil, nil] })
    ctx = make_ctx(utility: u)
    ctx.spec = request_spec
    response, err = u.make_request.call(ctx)
    assert_nil err
    refute_nil response.err
  end

  def test_make_request_wraps_a_normal_transport_response
    u = util_with(->(_c, _u, _f) {
      [{ "status" => 200, "statusText" => "OK", "headers" => {},
         "json" => -> { { "a" => 1 } }, "body" => "b" }, nil]
    })
    ctx = make_ctx(utility: u)
    ctx.spec = request_spec
    response, err = u.make_request.call(ctx)
    assert_nil err
    assert_equal 200, response.status
  end

  def test_make_request_records_the_fetchdef_to_ctrl_explain
    u = util_with(->(_c, _u, _f) {
      [{ "status" => 200, "statusText" => "OK", "headers" => {},
         "json" => -> { nil }, "body" => "b" }, nil]
    })
    ctx = make_ctx(utility: u)
    ctx.ctrl.explain = {}
    ctx.spec = request_spec
    u.make_request.call(ctx)
    refute_nil ctx.ctrl.explain["fetchdef"]
  end

  def test_the_cleaned_explain_record_keeps_the_body_size_never_a_sensitive_field
    field = "CANARY-PW-j4k8m2n6p0"
    sent = nil
    u = util_with(->(_c, _u, fetchdef) {
      sent = fetchdef["body"]
      [{ "status" => 200, "statusText" => "OK", "headers" => {},
         "json" => -> { nil }, "body" => "b" }, nil]
    })
    ctx = make_ctx(utility: u)
    ctx.ctrl.explain = {}
    ctx.spec = spec_of("base" => "http://h", "path" => "a", "method" => "POST",
                       "body" => { "password" => field, "title" => "t" })
    u.make_request.call(ctx)
    ctx.ctrl.explain["spec"] = ctx.spec
    ctx.result.ok = true
    u.done.call(ctx)
    assert_kind_of String, sent
    assert_includes sent, field
    refute_includes ctx.ctrl.explain.inspect, field
    fetchdef = ctx.ctrl.explain["fetchdef"]
    refute fetchdef.key?("body"), "the explain record keeps the body"
    assert_equal sent.length, fetchdef["bodySize"]
    assert_equal "POST", fetchdef["method"]
  end

  def test_make_request_a_fetchdef_error_surfaces_as_a_response_error
    u = @client.get_utility
    u.make_fetch_def = ->(ctx) { [nil, ProjectNameError.new("boom", code: "fetchdef_boom")] }
    ctx = make_ctx(utility: u)
    ctx.spec = request_spec
    response, err = u.make_request.call(ctx)
    assert_nil err
    refute_nil response.err
    assert_equal "fetchdef_boom", response.err.code
  end

  def test_make_request_short_circuits_a_feature_supplied_request
    ctx = make_ctx
    preset = resp(201)
    ctx.out["request"] = preset
    ctx.spec = request_spec
    out, err = @utility.make_request.call(ctx)
    assert_nil err
    assert_equal preset, out
  end

  def test_make_request_an_answer_beside_an_error_held_as_stream_and_body_is_let_go_once
    body = LetGo.new
    boom = ProjectNameError.new("boom", code: "boom")
    answer = counted(200, body).merge("stream" => body)
    u = util_with(->(_c, _u, _f) { [answer, boom] })
    ctx = make_ctx(utility: u)
    ctx.spec = request_spec
    response, err = u.make_request.call(ctx)
    assert_nil err
    assert_equal boom, response.err
    assert_equal 1, body.released, "the answer was let go #{body.released} time(s)"
  end

  def test_make_request_an_answer_that_comes_as_the_signal_is_set_is_let_go_once
    body = LetGo.new
    stopped = false
    answer = counted(200, body)
    u = util_with(->(_c, _u, _f) {
      stopped = true
      [answer, nil]
    })
    ctx = make_ctx(utility: u)
    ctx.spec = request_spec
    ctx.ctrl.signal = -> { stopped }
    response, err = u.make_request.call(ctx)
    assert_nil err
    assert_equal "request_aborted", response.err.code
    assert_equal 1, body.released, "the answer was let go #{body.released} time(s)"
  end


  # === direct ===

  def direct(fetch)
    # A cache would read the answer itself, and retry ask for another.
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "auth" => { "active" => false },
      "base" => "http://direct.test/api", "system" => { "fetch" => fetch },
      "feature" => { "cache" => { "active" => false }, "retry" => { "active" => false } } }))
    client.direct({ "path" => "/thing" })
  end

  def test_direct_an_answer_returned_beside_an_error_is_let_go_once
    body = LetGo.new
    answer = counted(200, body)
    res = direct(->(_u, _d) { [answer, "read: connection reset by peer"] })
    assert_equal false, res["ok"]
    refute_nil res["err"]
    assert_equal 1, body.released, "the answer returned beside the error was let go #{body.released} time(s)"
  end

  def test_direct_an_answer_whose_body_direct_does_not_read_is_let_go_once
    shapes = {}
    [["no content", 204, true], ["no reader", 200, false], ["a null body", 200, true],
     ["read", 200, true]].each do |shape, status, reads|
      body = LetGo.new
      answer = counted(status, body)
      answer.delete("json") unless reads
      answer.merge!("stream" => body, "body" => nil) if shape == "a null body"
      res = direct(->(_u, _d) { [answer, nil] })
      assert_equal true, res["ok"], shape
      shapes[shape] = body.released
    end
    assert_equal({ "no content" => 1, "no reader" => 1, "a null body" => 1, "read" => 0 }, shapes,
      "the answers were let go #{shapes} time(s)")
  end


  # === what a call passes ===
  # The values of a call's own types, and what goes out for them.

  DAY = Time.new(2026, 1, 2, 3, 4, 5, "+09:00").freeze
  DAY_TEXT = "2026-01-02T03:04:05+09:00"

  Home = Struct.new(:street, :since)

  # Data came with Ruby 3.2.
  Pair = defined?(Data.define) ? Data.define(:a, :b) : Struct.new(:a, :b, keyword_init: true)

  # A map of another type.
  class Names
    def initialize(held)
      @held = held
    end

    def to_hash
      @held
    end
  end

  # An object with a text of its own beside what it holds.
  class Money
    def to_s
      "5 EUR"
    end

    def to_h
      { amount: 5 }
    end
  end

  # A list with a text of its own.
  # As a Tempfile, whose class has a method for each of the file it hands on to.
  class Handed < DelegateClass(StringIO)
  end

  class Tags < SimpleDelegator
    def to_s
      join("-")
    end
  end

  class Shown
    def as_json(*)
      { shown: :yes }
    end
  end

  # The options of its method have no default.
  class Written
    def to_json(_options)
      '{"written":true}'
    end
  end

  # Whether this SDK's model settles one of the options that hold names.
  SETTLED = %w[headers params].any? { |id| ProjectNameUtilities::OPTION.dig(id, "active") != true }

  def test_passed_a_value_is_read_as_the_one_json_has_for_it
    [
      [:open, "open"], [DAY, DAY_TEXT], [Time.utc(2026, 1, 2), "2026-01-02T00:00:00Z"],
      [Time.utc(2026, 1, 2, 3, 4, 5.25r), "2026-01-02T03:04:05.250Z"], [Date.new(2026, 1, 2), "2026-01-02"],
      [DateTime.new(2026, 1, 2, 3, 4), "2026-01-02T03:04:00+00:00"], [URI("http://h/x?q=1"), "http://h/x?q=1"],
      [Set[3, :a], [3, "a"]], [[1, DAY].each, [1, DAY_TEXT]], [[1].lazy.map { |one| one * 2 }, [2]],
      [Home.new("s", [DAY]), { "street" => "s", "since" => [DAY_TEXT] }], [Names.new({ a: :b }), { "a" => "b" }],
      [Pair.new(a: 1, b: DAY), { "a" => 1, "b" => DAY_TEXT }],
      [Shown.new, { "shown" => "yes" }], [Written.new, { "written" => true }],
      [{ a: 1, 2 => "x", nil => 3 }, { "a" => 1, "2" => "x", "" => 3 }], [{ "a" => 1, a: 2 }, { "a" => 1 }],
      [SimpleDelegator.new([1, :a]), [1, "a"]], [SimpleDelegator.new(DAY), DAY_TEXT], [SimpleDelegator.new(nil), nil],
    ].each do |given, want|
      assert_equal({ "deep" => [want, nil] }, ProjectNameUtilities.plain({ deep: [given, nil] }), given.inspect)
    end
  end

  def test_passed_a_typed_argument_of_this_sdk_leaves_out_what_it_was_not_given
    types = ProjectName.constants.map { |name| ProjectName.const_get(name) }
    type = types.find { |one| one.is_a?(Class) && one < Struct && 1 < one.members.size }
    skip "this SDK has no type with two members" if type.nil?
    given = type.new(type.members[1] => DAY)
    assert_equal({ type.members[1].to_s => DAY_TEXT }, ProjectNameUtilities.record(given))
    assert_equal %({"#{type.members[1]}":"#{DAY_TEXT}"}), passed_body(given)
  end

  def test_passed_a_value_that_needs_no_change_a_function_a_stream_and_a_file_stay_the_same_object
    given = { "a" => 1, "b" => [{ "c" => nil }], "bytes" => "a".b, "call" => -> {}, "stream" => StringIO.new("a"),
              "file" => @client.binary.bytes("hi") }
    changed = ProjectNameUtilities.plain(given.merge("at" => DAY))
    assert_same given, ProjectNameUtilities.plain(given)
    %w[b bytes call stream file].each { |name| assert_same given[name], changed[name], name }
    assert_equal DAY_TEXT, changed["at"]
  end

  def test_passed_an_operation_reads_its_match_and_its_data_so
    read = lambda do |reqdata, reqmatch|
      ctx = @utility.make_context.call({ "opname" => "update", "reqdata" => reqdata, "reqmatch" => reqmatch },
        @client.get_root_ctx)
      [ctx.reqdata, ctx.reqmatch]
    end
    assert_equal [{ "due" => DAY_TEXT }, { "id" => [1, 2] }], read.call({ due: DAY }, { id: Set[1, 2] })
    assert_equal [{ "street" => "s", "since" => nil }, { "id" => "low" }],
      read.call(SimpleDelegator.new(Home.new("s")), Names.new({ id: :low }))
    pieces = %w[a b].each
    assert_same pieces, read.call({ "$body": pieces }, nil)[0]["$body"]
  end

  # The body a request goes out with, or the code and the text of its error.
  def passed_body(body)
    ctx = make_ctx
    ctx.spec = spec_of("method" => "POST", "base" => "http://h", "path" => "a", "body" => body)
    fetchdef, err = @utility.make_fetch_def.call(ctx)
    err.nil? ? fetchdef["body"] : [err.code, err.message]
  end

  def assert_unsendable(said, sent)
    assert_equal "request_body_encode", sent[0], said
    assert_includes sent[1], "request body: the value #{said}"
  end

  # The code and the text of an error, less what names the call.
  def refusal(err)
    [err.code, err.message[/the value of .*/m]]
  end

  def no_text(place, kind)
    ["request_param_encode", "the value of \"#{place}\" has no text (#{kind})"]
  end

  def test_passed_a_body_of_them_is_written_as_json_and_a_text_goes_as_it_is
    [
      [{ at: DAY, kind: :open, days: 1..3 }, %({"at":"#{DAY_TEXT}","kind":"open","days":[1,2,3]})],
      [{ "rate" => Float::NAN }, '{"rate":NaN}'], [Set[5], "[5]"], [Home.new("s"), '{"street":"s","since":null}'],
      [Money.new, '{"amount":5}'], [[1, 2].each, "[1,2]"], [Tags.new([DAY]), %(["#{DAY_TEXT}"])], [5, "5"],
      [2.5, "2.5"], [true, "true"], [0, "0"], [false, "false"], ["a=1", "a=1"], ["ab".b, "ab"], ["", ""], [nil, nil],
    ].each { |body, want| want.nil? ? assert_nil(passed_body(body)) : assert_equal(want, passed_body(body)) }
  end

  def test_passed_a_body_in_pieces_goes_on_unread_and_an_operation_reads_it_whole
    read = 0
    pieces = Enumerator.new { |out| %w[a b].each { |text| out << text and read += 1 } }
    assert_same pieces, passed_body(pieces)
    assert_equal 0, read
    assert_equal "ab", passed_record({ "$body": pieces }, "raw")
  end

  def test_passed_a_pathname_as_the_body_is_its_file_read_once
    file = Pathname.new(__FILE__)
    assert_same file, passed_body(file)
    assert_equal File.binread(__FILE__), passed_record({ "$body": file }, "raw")
  end

  def test_passed_a_body_with_a_value_json_has_no_form_for_is_refused_and_the_error_names_the_place
    around = { "n" => 1 }
    around["self"] = around
    file = @client.binary.bytes("hi")
    endless = Class.new { define_method(:to_hash) { { "more" => self.class.new } } }.new
    [
      [{ items: [{ v: Object.new }] }, 'of "items.0.v" has no JSON form (Object)'],
      [{ "path" => Pathname.new("/a") }, 'of "path" has no JSON form (Pathname)'],
      [{ "part" => 1r / 2 }, 'of "part" has no JSON form (Rational)'],
      [{ "all" => (1..) }, 'of "all" has no JSON form (Range)'],
      [{ "text" => "\xff" }, 'of "text" has no JSON form (binary String)'],
      [around, 'of "self" has no JSON form (a circular reference)'],
      [{ "v" => endless }, "of \"v\" has no JSON form (#{endless.class})"],
      [{ "list" => [file] }, 'of "list.0" has no JSON form (BinarySource)'],
      [{ "file" => StringIO.new("hi") }, 'of "file" has no JSON form (StringIO)'],
      [file, "has no JSON form (BinarySource)"],
    ].each { |body, said| assert_unsendable(said, passed_body(body)) }
  end

  # What a call makes of the first of forty maps that each hold them all. Read
  # once for each way to them, these would take days.
  def of_linked
    maps = Array.new(40) { |at| { "id" => at } }
    maps.each { |one| one["near"] = maps.dup }
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    made = yield maps[0]
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 5
    made
  end

  def test_passed_values_that_hold_each_other_are_each_read_once
    assert_unsendable 'of "near.0" has no JSON form (a circular reference)', of_linked { |maps| passed_body(maps) }
    assert_nil(of_linked { |maps| ProjectNameUtilities.source_at(maps) })
    around = [1]
    around << around
    assert_equal "1,a circular reference", ProjectNameUtilities.header_text("x", around)
  end

  %w[load create update patch remove].product([false, true]).each do |op, hooked|
    define_method("test_passed_values_that_hold_each_other_are_read_at_once_by_a_#{op}#{"_a_hook_gives_them" if hooked}") do
      sdk = Driven.new(ONE_PATH)
      ent = an_entity(sdk.client, op)
      err = of_linked do |maps|
        sdk.hooks["PreRequest"] = ->(ctx) { ctx.spec.body = maps } if hooked
        assert_raises(ProjectNameError) { ent.public_send(op, hooked ? {} : maps) }
      end
      if !hooked && %w[load remove].include?(op)
        assert_equal no_text("near.0", "a circular reference"), refusal(err)
      else
        assert_unsendable 'of "near.0" has no JSON form (a circular reference)', [err.code, err.message]
      end
      assert_empty sdk.sent
    end
  end

  [["create", "PreSpec", ["reqdata"], '{"v":"2026-01-02T03:04:00Z","w":[1,2]}'],
   ["load", "PreSpec", ["reqmatch"], "?v=2026-01-02T03%3A04%3A00Z&w=1&w=2"],
   ["load", "PreRequest", %w[spec query], "?v=2026-01-02T03%3A04%3A00Z&w=1&w=2"],
   ["load", "PreRequest", %w[spec params], "/2026-01-02T03%3A04%3A00Z/1,2"],
   ["load", "PreSpec", %w[ctrl headers], " 2026-01-02T03:04:00Z 1,2"],
   # The SDK's own transport writes the text of these.
   ["load", "PreRequest", %w[spec headers], ""]].each do |op, stage, place, sent|
    define_method("test_passed_what_a_hook_sets_as_#{place.join("_")}_is_read_as_what_a_call_passes") do
      sdk = Driven.new(ONE_PATH)
      ent = an_entity(sdk.client, op)
      held = { "v" => Time.utc(2026, 1, 2, 3, 4), "w" => Set[1, 2] }
      sdk.hooks[stage] = lambda do |ctx|
        place[0...-1].reduce(ctx, :public_send).public_send("#{place[-1]}=", held)
        ctx.spec.path += "/{v}/{w}" if "params" == place[-1]
      end
      ent.public_send(op, {})
      url, fetchdef = sdk.asked
      assert_includes [url, fetchdef["body"], *fetchdef["headers"].values_at("v", "w")].join(" "), sent

      err = of_linked do |maps|
        held = { "v" => maps, "w" => 1 }
        assert_raises(ProjectNameError) { ent.public_send(op, {}, { "explain" => { "on" => true } }) }
      end
      next assert_equal(no_text("v.near.0", "a circular reference"), refusal(err)) unless "create" == op
      assert_unsendable 'of "v.near.0" has no JSON form (a circular reference)', [err.code, err.message]
    end
  end

  def test_passed_a_whole_body_json_has_no_form_for_goes_on_and_the_sdks_own_transport_refuses_it
    [Object.new, -> {}, 1r / 2].each do |body|
      assert_same body, passed_record({ "$body": body }, "raw")
      args = { path: "x", method: "PUT", body: body }
      given = nil
      fetch = ->(_url, fetchdef) { [resp_map, (given = fetchdef["body"]) && nil] }
      client = ProjectNameSDK.new(asked_options({ "system" => { "fetch" => fetch } }))
      assert_same body, client.prepare(args)["body"]
      client.direct(args)
      assert_same body, given
      err = ProjectNameSDK.new(asked_options({ "base" => "http://127.0.0.1:1" })).direct(args)["err"]
      assert_unsendable "has no JSON form (#{body.class})", [err.code, err.message]
    end
    refused = ProjectNameUtilities.request_body({ "body" => { "kind" => "json" } }, Object.new)
    assert_equal "request body: the value has no JSON form (Object)", refused.message
  end

  # With a list of what it saw, searched for each part, this takes many seconds.
  def test_a_record_of_many_parts_is_searched_for_a_file_source_in_one_pass
    parts = Array.new(20_000) { |at| { "a" => at } }
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_nil ProjectNameUtilities.source_at({ "items" => parts })
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 3
    parts << { "file" => @client.binary.bytes("x") }
    assert_equal "items.20000.file", ProjectNameUtilities.source_at({ "items" => parts })
  end

  # What an operation sends for a record: the body, or the code and the text of its error.
  def passed_record(data, kind = "json", field = {})
    ctx = make_ctx(opname: "create")
    ctx.op = ProjectNameOperation.new({ "name" => "create", "entity" => "x", "input" => "data" })
    ctx.point = { "method" => "POST", "parts" => ["x"], "transform" => { "req" => "`reqdata`", "res" => "`body`" },
                  "body" => { "kind" => kind, "field" => [], "fields" =>
                    [{ "name" => "file", "binary" => true }.merge(field), { "name" => "q" }.merge(field)] } }
    ctx.reqdata = ProjectNameUtilities.record(data)
    ctx.spec = spec_of("method" => "POST", "base" => "http://h", "path" => "x")
    body = @utility.prepare_body.call(ctx)
    return [body.code, body.message] if body.is_a?(ProjectNameError)
    ctx.spec.body = body
    fetchdef, err = @utility.make_fetch_def.call(ctx)
    err.nil? ? fetchdef["body"] : [err.code, err.message]
  end

  def test_passed_a_record_sends_what_an_object_holds_and_refuses_what_has_no_json_form
    assert_equal '{"cost":{"amount":5},"days":[1,2]}', passed_record({ cost: Money.new, days: 1..2 })
    assert_unsendable 'of "items.0.v" has no JSON form (Object)', passed_record({ "items" => [{ "v" => Object.new }] })
  end

  def test_passed_a_form_field_keeps_a_values_text_and_refuses_what_has_none
    skip "this SDK sends no form" if (@utility.codec || {})["form"].nil?
    assert_equal "at=2026-01-02T03%3A04%3A05%2B09%3A00&cost=5%20EUR",
      passed_record({ cost: Money.new, at: DAY }, "form").to_s.gsub("+", "%20")
    given = [{ a: Money.new }, ["a", 2], "b"]
    text = given.map { |item| URI.encode_www_form_component(item.is_a?(String) ? item : passed_body(item)) }
    around = { "n" => 1 }
    around["self"] = around
    %w[v file].each do |name|
      assert_equal text.map { |item| "#{name}=#{item}" }.join("&"), passed_record({ name => given }, "form")
      [[[1, Object.new], ".1", "Object"], [Object.new, "", "Object"], [around, ".self", "a circular reference"],
       [[[around]], ".0.0.self", "a circular reference"], [{ "call" => -> {} }, ".call", "Proc"]].each do |val, at, kind|
        assert_unsendable "of \"#{name}#{at}\" has no JSON form (#{kind})", passed_record({ name => val }, "form")
      end
    end
  end

  def test_passed_a_file_in_a_multipart_is_taken_or_refused_as_a_whole_body_is
    skip "this SDK sends no multipart" if (@utility.codec || {})["multipart"].nil?
    parts = lambda do |val|
      sent = passed_record({ file: val }, "multipart")
      sent.is_a?(Array) ? sent : sent.split("\r\n--")[0..-2].map { |part| part.split("\r\n\r\n", 2)[1] }
    end
    pieces = Enumerator.new { |out| out << "h" << "i" }
    [["hi", "hi"], ["hi".b, "hi"], [@client.binary.bytes("hi"), "hi"], [7, "7"], [true, "true"], [:low, "low"],
     [{ a: [1] }, '{"a":[1]}'], [Money.new, '{"amount":5}'], [["a", nil, 2], "a", "2"]].each do |val, *want|
      assert_equal want, parts.call(val)
    end
    [StringIO.new("hi"), Pathname.new(__FILE__), pieces, ["a", pieces], [].each].each do |val|
      code, text = parts.call(val)
      assert_equal "binary_feature_inactive", code, val.inspect
      assert_includes text, '"file" holds a stream, which needs the binary feature: pass bytes or a source.'
    end
    [[Object.new, "", "Object"], [/a/, "", "Regexp"], [-> {}, "", "Proc"], [["a", /a/], ".1", "Regexp"],
     [{ "of" => StringIO.new }, ".of", "StringIO"]].each do |val, at, kind|
      assert_unsendable "of \"file#{at}\" has no JSON form (#{kind})", parts.call(val)
    end
    assert_unsendable 'of "v" has no JSON form (StringIO)', passed_record({ v: StringIO.new("hi") }, "multipart")
  end

  def test_passed_a_value_in_pieces_is_a_list_in_any_other_field
    skip "this SDK sends no form" if (@utility.codec || {})["form"].nil?
    assert_equal "v=a&v=b", passed_record({ v: Enumerator.new { |out| out << "a" << "b" } }, "form")
    assert_equal "binary_source_refused", passed_record({ file: Enumerator.new { |out| out << "a" } }, "form")[0]
  end

  def test_passed_test_mode_keeps_a_record_as_a_server_reads_it
    ctx = make_ctx(opname: "create")
    ctx.entity = an_entity(@client)
    ctx.op = ProjectNameOperation.new({ "name" => "create", "entity" => "x", "input" => "data" })
    ctx.reqdata = { "id" => "e1", "at" => DAY, "cost" => Money.new, "tags" => [:low] }
    res, err = @utility.fetcher.call(ctx, "", {})
    assert_nil err
    assert_equal({ "id" => "e1", "at" => DAY_TEXT, "cost" => { "amount" => 5 }, "tags" => ["low"] }, res["json"].call)
  end

  def test_passed_a_graphql_argument_is_its_text_and_an_input_object_is_not
    ctx = make_ctx(opname: "update")
    ctx.op = ProjectNameOperation.new({ "name" => "update", "entity" => "x", "input" => "data" })
    ctx.point = { "args" => { "params" => [{ "name" => "id" }, { "name" => "line" }] },
      "graphql" => { "doc" => "doc", "vars" => [{ "name" => "noteId", "from" => "id" },
        { "name" => "line", "from" => "line", "json" => true }, { "name" => "input", "from" => "" }] } }
    own = Money.new
    ctx.reqdata = { "id" => own, "line" => own, "n" => own }
    assert_equal({ "query" => "doc", "variables" => { "noteId" => "5 EUR", "line" => own, "input" => { "n" => own } } },
      @utility.graphql_body.call(ctx))
  end

  def test_passed_a_graphql_variable_is_the_calls_else_the_entitys_and_else_left_out
    ctx = make_ctx(opname: "update")
    ctx.op = ProjectNameOperation.new({ "name" => "update", "entity" => "x", "input" => "data" })
    ctx.point = { "args" => { "params" => [{ "name" => "id" }, { "name" => "after" }] }, "graphql" => { "doc" => "doc",
      "vars" => [["id", "id"], ["after", "after"], ["input", ""]].map { |name, from| { "name" => name, "from" => from } } } }
    ctx.reqdata, ctx.data = { "title" => "T" }, { "id" => "i1", "title" => "S" }
    assert_equal({ "query" => "doc", "variables" => { "id" => "i1", "input" => { "title" => "T" } } },
      @utility.graphql_body.call(ctx))
  end

  def test_passed_test_mode_knows_a_record_by_the_text_its_id_has
    name = an_entity(@client).get_name
    client = ProjectNameSDK.test({ "entity" => { name => {} } })
    ran = lambda do |opname, arg|
      ctx = make_ctx(opname: opname, client: client, utility: client.get_utility)
      ctx.entity = an_entity(client)
      ctx.op = ProjectNameOperation.new({ "name" => opname, "entity" => name, "input" => "data" })
      ctx.point = { "args" => { "params" => [{ "name" => "id", "reqd" => true }] } }
      ctx.reqdata = ctx.reqmatch = arg
      res, err = ctx.utility.fetcher.call(ctx, "", {})
      assert_nil err
      [res["status"], res["json"].call]
    end

    assert_equal [200, { "id" => "5 EUR" }], ran.call("create", { "id" => Money.new })
    assert_equal [200, { "id" => "5 EUR", "n" => 1 }], ran.call("update", { "id" => Money.new, "n" => 1 })
    assert_equal [200, { "id" => "5 EUR", "n" => 1 }], ran.call("load", { "id" => "5 EUR" })
    assert_equal 200, ran.call("remove", { "id" => Money.new })[0]
    assert_equal 404, ran.call("load", { "id" => "5 EUR" })[0]
    ran.call("create", { "id" => "caf\u00e9" })
    ["caf\u00e9".encode("ISO-8859-1"), "caf\u00e9".b].each do |id|
      assert_equal [200, { "id" => "caf\u00e9" }], ran.call("load", { "id" => id })
    end
  end

  def test_passed_an_entity_in_a_record_goes_out_as_its_data
    ent = an_entity(@client)
    ent.data_set({ "id" => "e1", at: DAY })
    text = %({"id":"e1","at":"#{DAY_TEXT}"})
    assert_equal text, passed_body(ent)
    assert_equal %({"held":#{text},"list":[#{text}]}), passed_body({ "held" => ent, "list" => [ent] })
  end

  # What a direct call sends: its method, URL and x-a header, or its error's code.
  def asked(args, options = {})
    sent = nil
    fetch = lambda do |url, fetchdef|
      sent = [fetchdef["method"], url, fetchdef["headers"].transform_keys(&:downcase)["x-a"]]
      [resp_map, nil]
    end
    res = ProjectNameSDK.new(asked_options({ "system" => { "fetch" => fetch } }.merge(options))).direct(args)
    res["err"].nil? ? sent : res["err"].code
  end

  def asked_options(options)
    ProjectNameTestRunner.at_path({ "base" => "http://direct.test", "auth" => { "active" => false },
      "feature" => { "cache" => { "active" => false } } }.merge(options))
  end

  def resp_map
    { "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }
  end

  def test_passed_a_direct_call_takes_its_arguments_in_any_form_that_holds_names
    wanted = asked({ "path" => "x/{id}", "method" => "POST", "headers" => { "x-a" => "one" },
                     "query" => { "q" => [1, 2] }, "params" => { "id" => 7 } })
    assert_equal ["POST", true, "one"], [wanted[0], wanted[1].end_with?("x/7?q=1&q=2"), wanted[2]], wanted.inspect
    [
      [Net::HTTP::Get.new("/", { "X-A" => "one" }), [["q", 1], ["q", 2]], Names.new({ id: 7 })],
      [Names.new({ "x-a": "one" }), "q=1&q=2", [[:id, 7]]],
      [[["x-a", "one"]], "?q=1&q=2", { id: "7" }],
      [{ "x-a": :one }, { q: Set[1, 2] }, { "id" => 7 }],
    ].each do |headers, query, params|
      args = { path: "x/{id}", method: :post, query: query, params: params }
      assert_equal wanted, asked({ **args, headers: headers })
      assert_equal wanted, asked({ **args, ctrl: { headers: headers } })
      assert_equal wanted, asked(Names.new({ **args, headers: headers }))
    end
  end

  def test_passed_a_direct_call_reads_an_enumerator_once_and_keeps_what_it_gave
    seen = []
    fetcher = lambda do |ctx, url, fetchdef|
      seen << [ctx.ctrl.headers, ctx.out["direct"]["query"], url, fetchdef["headers"]["x-a"]]
      [resp_map, nil]
    end
    client = ProjectNameSDK.new(asked_options({ "utility" => { "fetcher" => fetcher } }))
    once = lambda do |*pairs|
      Enumerator.new { |out| out << pairs.shift until pairs.empty? }
    end
    client.direct({ path: "x/{id}", headers: once.call(["x-a", "one"]), query: once.call(["q", 1]),
                    params: once.call(["id", 7]) })
    client.direct({ path: "x/{id}", ctrl: { headers: once.call(["x-a", "one"]) }, query: once.call(["q", 1]),
                    params: once.call(["id", 7]) })
    assert_equal 2, seen.length
    assert_equal seen[0], seen[1]
    headers, query, url, sent = seen[0]
    assert_equal [{ "x-a" => "one" }, { "q" => 1 }, "one", true], [headers, query, sent, url.end_with?("x/7?q=1")]
  end

  def test_passed_a_direct_call_reads_a_null_argument_as_one_not_given
    given = %w[path method headers query params body].to_h { |name| [name, nil] }
    assert_equal asked({}), asked(given)
    assert_equal asked({}), asked(nil)
  end

  def test_passed_a_text_goes_out_in_a_url_as_its_utf_8_whatever_its_encoding
    [Encoding::UTF_8, Encoding::ISO_8859_1, Encoding::UTF_16LE].map { |encoding| "caf\u00e9".encode(encoding) }
      .push("caf\u00e9".b).each do |text|
      url = asked({ path: "x/{id}", params: { id: text }, query: { q: [text, "\u00e9"] } })[1]
      assert url.end_with?("x/caf%C3%A9?q=caf%C3%A9&q=%C3%A9"), "#{text.encoding}: #{url}"
    end
  end

  def test_passed_a_query_given_as_text_follows_the_one_in_the_path
    url = asked({ path: "x?z=0#end", query: "q=1" })[1]
    assert_equal "?z=0&q=1#end", url[url.index("?")..]
  end

  def test_passed_a_null_in_a_list_or_a_map_of_the_query_goes_out_empty_and_a_null_alone_is_not_sent
    url = asked({ path: "x", query: { m: { a: 1, b: nil }, q: ["a", nil, "b"], z: nil } })[1]
    assert url.end_with?("x?a=1&b=&q=a&q=&q=b"), url
  end

  def test_passed_a_list_or_a_map_in_a_path_goes_out_in_the_simple_style_and_an_empty_one_fills_nothing
    [[["a", "b c"], "a,b%20c"], [Set[1, nil, 2.5], "1,2.5"], [{ r: 1, g: true, n: nil }, "g,true,r,1"],
     ["a,b", "a%2Cb"], [1..2, "1..2"]].each do |id, route|
      url = asked({ path: "x/{id}", params: { id: id } })[1]
      assert url.end_with?("x/#{route}"), url
    end
    [[], [nil], nil].each { |id| assert_equal "url_param_missing", asked({ path: "x/{id}", params: { id: id } }) }
  end

  def test_passed_a_header_goes_out_as_text_whatever_the_call_gives
    [[5, "5"], [2.5, "2.5"], [false, "false"], [["a", 1], "a,1"], [{ a: 1 }, "a,1"], [DAY, DAY_TEXT],
     [:low, "low"], [Money.new, "5 EUR"], [Tags.new(%w[a b]), "a-b"], [Home.new("s"), "street,s"],
     [Pair.new(a: 1, b: 2), "a,1,b,2"]].each do |given, text|
      assert_equal text, asked({ path: "x", headers: { "x-a" => given } })[2]
    end
    ctx = make_ctx
    ctx.ctrl.headers = Names.new({ Cookie: ["a=1", "b=2"] })
    ctx.reqmatch = { "tags" => %w[a b] }
    ctx.point = { "args" => { "header" => [{ "name" => "tags", "orig" => "X-Tags", "kind" => "header" }] } }
    headers = @utility.prepare_headers.call(ctx)
    assert_equal ["a=1; b=2", "a,b"], [headers["Cookie"], headers["x-tags"]]
  end

  def test_passed_a_cookie_argument_goes_out_as_text_whatever_the_call_or_a_hook_gives
    [["a b", "sid=a%20b"], [DAY, "sid=2026-01-02T03%3A04%3A05%2B09%3A00"], [Set[1, nil, :low], "sid=1; sid=null; sid=low"],
     [Names.new({ b: 2.5, a: true }), "a=true; b=2.5"], ["\u00e9".encode("ISO-8859-1"), "sid=%C3%A9"], [[], nil],
     [nil, nil], [Money.new, "sid=5%20EUR"], [Tags.new(%w[a b]), "sid=a-b"]].each do |given, text|
      ctx = make_ctx
      ctx.reqmatch = { "sid" => given }
      ctx.point = { "args" => { "cookie" => [{ "name" => "sid", "orig" => "sid", "kind" => "cookie" }] } }
      sent = @utility.prepare_headers.call(ctx)["cookie"]
      text.nil? ? assert_nil(sent) : assert_equal(text, sent)
    end
  end

  # A double holds 2**53 and the number after it as one.
  def test_passed_a_number_goes_out_as_javascript_writes_it
    numbers = [
      [12345678.9, "12345678.9"], [0.0005, "0.0005"], [0.00005, "0.00005"], [0.000001, "0.000001"],
      [0.0000005, "5e-7"], [-0.0000000015, "-1.5e-9"], [1767225600.123456, "1767225600.123456"],
      [0.1 + 0.2, "0.30000000000000004"], [2.0, "2"], [-0.0, "0"], [1e20, "100000000000000000000"],
      [123456789012345683968.0, "123456789012345680000"], [1e21, "1e+21"], [1.5e300, "1.5e+300"],
      [9007199254740993, "9007199254740993"], [10**30, "1" + "0" * 30], [Rational(1, 3), "1/3"]
    ]
    if defined?(BigDecimal)
      numbers += [["0.00005", "0.00005"], ["5E-7", "5e-7"], ["1E+3", "1000"], ["1E+30", "1e+30"],
                  ["12345678901234567890.5", "12345678901234567890.5"]].map { |given, text| [BigDecimal(given), text] }
    end
    numbers.each do |given, text|
      sent = URI.encode_www_form_component(text)
      _, url, header = asked({ path: "x/{id}", params: { id: given }, query: { q: [given, 1] }, headers: { "x-a" => given } })
      assert_equal ["x/#{sent}?q=#{sent}&q=1", text], [url[/x\/.*/], header]
      ctx = make_ctx
      ctx.reqmatch = { "sid" => given }
      ctx.point = { "args" => { "cookie" => [{ "name" => "sid", "orig" => "sid", "kind" => "cookie" }] } }
      assert_equal "sid=#{sent}", @utility.prepare_headers.call(ctx)["cookie"]
      assert_equal text, ProjectNameUtilities.item_text(given), "a form"
    end
  end

  def test_passed_a_number_that_is_not_finite_goes_out_as_javascript_writes_it
    [[Float::NAN, "NaN"], [Float::INFINITY, "Infinity"], [-Float::INFINITY, "-Infinity"]].each do |given, text|
      _, url, header = asked({ path: "x/{id}", params: { id: given }, query: { q: given }, headers: { "x-a" => [given, 1] } })
      assert_equal ["x/#{text}?q=#{text}", "#{text},1"], [url[/x\/.*/], header]
    end
  end

  # What has no text, with where in it that is and what the error calls it.
  def without_text
    ring = { "n" => 1 }
    ring["self"] = ring
    listed = []
    listed << listed
    source = @client.binary.bytes("hi")
    [
      [-> { 1 }, "", "Proc"], [method(:puts), "", "Method"], [Object.new, "", "Object"], [Object, "", "Class"],
      [Thread.current, "", "Thread"], [StringIO.new("hi"), "", "StringIO"], [Handed.new(StringIO.new("hi")), "", "PipelineTest::Handed"],
      [ring, ".self", "a circular reference"],
      [listed, ".0", "a circular reference"], [[1, -> {}], ".1", "Proc"], [{ a: Object.new }, ".a", "Object"],
      [[ring], ".0.self", "a circular reference"], [{ "a" => [{ b: Object.new }] }, ".a.0.b", "Object"],
      [{ "a" => { "b" => "\xff" } }, ".a.b", "binary String"], [[[1r / 2]], ".0.0", "Rational"],
      [source, "", "BinarySource"], [[Names.new({ k: source })], ".0.k", "BinarySource"],
    ]
  end

  def test_passed_a_raw_request_refuses_a_value_that_has_no_text_and_names_its_place
    calls = 0
    fetch = ->(_url, _fetchdef) { (calls += 1) && [resp_map, nil] }
    client = ProjectNameSDK.new(asked_options({ "system" => { "fetch" => fetch } }))
    without_text.each do |val, at, kind|
      [{ path: "x/{v}", params: { v: val } }, { path: "x", query: { q: 1, v: val } }, { path: "x", headers: { v: val } },
       { path: "x", ctrl: { headers: { v: val } } }].each do |args|
        res = client.direct(args)
        assert_equal [false, no_text("v#{at}", kind)], [res["ok"], refusal(res["err"])]
        assert_equal no_text("v#{at}", kind), refusal(assert_raises(ProjectNameError) { client.prepare(args) })
      end
    end
    assert_equal 0, calls
  end

  SINGLE_OPS = %w[load create update patch remove].freeze

  SINGLE_OPS.each do |op|
    define_method("test_passed_so_does_a_#{op}_under_the_name_the_call_gives_the_argument") do
      sdk = Driven.new(ONE_PATH)
      declared = ->(name) { [{ "name" => name, "orig" => "X-#{name}" }] }
      sdk.hooks["PrePoint"] = lambda do |ctx|
        ctx.out["point"].merge!("parts" => ["a", "{id}"], "args" => { "params" => [{ "name" => "id", "orig" => "id" }],
          "query" => declared.("filter"), "header" => declared.("trace"), "cookie" => declared.("sid") })
      end
      ent = an_entity(sdk.client, op)
      without_text.each do |val, at, kind|
        refused = lambda do |name, args, ctrl = {}|
          err = assert_raises(ProjectNameError) { ent.public_send(op, args, ctrl) }
          # A source given as an argument is refused earlier, as one in any field that is not binary.
          next if "BinarySource" == kind && "binary_source_refused" == err.code
          assert_equal no_text("#{name}#{at}", kind), refusal(err)
        end
        %w[id filter trace sid].each { |name| refused.(name, { "id" => "i1", name => val }) }
        refused.("x-a", { "id" => "i1" }, { "headers" => { "x-a" => val } })
        %w[params query headers].each do |place|
          sdk.hooks["PreRequest"] = ->(ctx) { ctx.spec.public_send("#{place}=", ctx.spec.public_send(place).merge("v" => val)) }
          refused.("v", { "id" => "i1" })
        end
        sdk.hooks.delete("PreRequest")
        held = an_entity(sdk.client, op)
        held.match_set({ "id" => val })
        refute_nil held.match_get
        assert_equal no_text("id#{at}", kind), refusal(assert_raises(ProjectNameError) { held.public_send(op, {}) })
      end
      assert_empty sdk.sent
    end
  end

  %w[load remove].each do |op|
    define_method("test_passed_test_mode_refuses_it_too_and_retry_does_not_repeat_a_#{op}") do
      waits = []
      known = ProjectNameConfig.shared_config["feature"]
      sdk = Driven.new(ONE_PATH, { "feature" => {
        "test" => { "active" => true }, "cache" => { "active" => known.key?("cache") },
        "retry" => { "active" => known.key?("retry"), "sleep" => ->(ms) { waits << ms } } } })
      ent = an_entity(sdk.client, op)
      err = assert_raises(ProjectNameError) { ent.public_send(op, { "q" => -> {} }) }
      assert_equal no_text("q", "Proc"), refusal(err)
      assert_empty waits
    end
  end

  def test_passed_a_list_or_a_map_inside_another_goes_out_as_its_json_text
    held = '{"t":"a\\"b, c","n":null,"d":"' + DAY_TEXT + '"}'
    [
      [{ a: { b: 1 } }, ["a", '{"b":1}'], [["a", '{"b":1}']]],
      [[{ a: 1 }, 2], ['{"a":1}', "2"], [["q", '{"a":1}'], ["q", "2"]]],
      [[Set[1, 2], [3]], ["[1,2]", "[3]"], [["q", "[1,2]"], ["q", "[3]"]]],
      [{ a: [1, 2] }, ["a", "[1,2]"], [["a", "[1,2]"]]],
      [[[], {}], ["[]", "{}"], [["q", "[]"], ["q", "{}"]]],
      [[{ t: 'a"b, c', n: nil, d: DAY }], [held], [["q", held]]],
      [Names.new({ a: [{ n: Money.new }] }), ["a", '[{"n":{"amount":5}}]'], [["a", '[{"n":{"amount":5}}]']]],
      [[Money.new, 2], ["5 EUR", "2"], [["q", "5 EUR"], ["q", "2"]]],
      [{ a: Money.new }, ["a", "5 EUR"], [["a", "5 EUR"]]],
    ].each do |given, items, query|
      esc = ->(text) { ProjectNameStruct.escurl(text) }
      pairs = query.map { |name, text| "#{name}=#{esc.(text)}" }
      _, url, header = asked({ path: "x/{id}", params: { id: given }, query: { q: given }, headers: { "x-a" => given } })
      assert_equal ["x/#{items.map(&esc).join(",")}?#{pairs.join("&")}", items.join(",")], [url[/x\/.*/], header]
      ctx = make_ctx
      ctx.reqmatch = { "q" => given }
      ctx.point = { "args" => { "cookie" => [{ "name" => "q", "orig" => "q", "kind" => "cookie" }] } }
      assert_equal pairs.join("; "), @utility.prepare_headers.call(ctx)["cookie"]
    end
  end

  # The query of a request whose one argument is declared so, or the error's message.
  def query_of(val, arg = {})
    ctx = make_ctx
    ctx.point = { "args" => { "query" => [{ "name" => "q", "orig" => "q" }.merge(arg)] } }
    ctx.spec = spec_of("base" => "http://h", "path" => "a", "query" => { "q" => val })
    fetchdef, err = @utility.make_fetch_def.call(ctx)
    err.nil? ? fetchdef["url"].split("?", 2)[1] : refusal(err)[1]
  end

  def test_passed_it_does_so_under_every_style_of_a_query
    one, two = ['{"b":1}', "[1,2]"].map { |text| ProjectNameStruct.escurl(text) }
    given = { "a" => { "b" => 1 }, "c" => [1, 2] }
    assert_equal "q=a,#{one},c,#{two}", query_of(given, { "style" => "form", "explode" => false })
    assert_equal "a=#{one}&c=#{two}", query_of(given)
    [["form", ","], ["spaceDelimited", "%20"], ["pipeDelimited", "%7C"], ["tabDelimited", "%09"]].each do |style, sep|
      assert_equal "q=" + [one, two, "3"].join(sep),
        query_of([{ "b" => 1 }, [1, 2], 3], { "style" => style, "explode" => false })
    end
  end

  def test_passed_under_deep_object_a_list_of_plain_values_in_a_map_is_its_items
    deep = { "style" => "deepObject" }
    [
      [[500, 1000], "500,1000"], [Set["Brand", "a, b"], "Brand,a, b"], [[1, nil, true], "1,true"],
      [[Money.new, DAY], "5 EUR,#{DAY_TEXT}"], [nil, ""],
    ].each do |val, text|
      assert_equal "q%5Ba%5D=#{ProjectNameStruct.escurl(text)}&q%5Bz%5D=1", query_of({ a: val, z: 1 }, deep)
    end
    [[], [nil]].each { |none| assert_equal "q%5Bz%5D=1", query_of({ a: none, z: 1 }, deep) }
    assert_equal 'the value of "q.a.1" has no text (Proc)', query_of({ a: [1, -> {}] }, deep)
  end

  # A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
  BRACKETS = [
    ["x y", "q=x y"], [{ b: 1, "c d" => "x y" }, "q[b]=1&q[c d]=x y"], [{ b: { d: { e: true }, c: 2 } }, "q[b][d][e]=true&q[b][c]=2"],
    [["x y", 2, true], "q[]=x y&q[]=2&q[]=true"], [[{ b: "p", c: 2 }, { b: "r" }], "q[0][b]=p&q[0][c]=2&q[1][b]=r"],
    [[1, { b: 2 }, "c"], "q[0]=1&q[1][b]=2&q[2]=c"], [[[1, 2], Set[3]], "q[0][]=1&q[0][]=2&q[1][]=3"],
    [{ b: [1, "x y"] }, "q[b][]=1&q[b][]=x y", "q[b]=1,x y"], [{ b: { c: [1, 2] } }, "q[b][c][]=1&q[b][c][]=2"],
    [{ b: [{ c: 1, d: [2, 3] }, 4] }, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4"],
    [{ b: [[1], 2] }, "q[b][0][]=1&q[b][1]=2"], [[nil, 1], "q[]=1"], [[nil, { b: 1, c: nil }], "q[1][b]=1"],
    [{ b: nil, c: { d: nil }, e: [nil] }, "", "q[b]="], [{}, ""], [[], ""], [{ b: {}, c: [], d: [{}] }, ""],
    [{ b: "", c: [""] }, "q[b]=&q[c][]=", "q[b]=&q[c]="],
    [{ b: DAY, c: [{ d: 2**53 }] }, "q[b]=#{DAY_TEXT}&q[c][0][d]=9007199254740992"],
    [{ b: Money.new, c: [{ d: Money.new }] }, "q[b][amount]=5&q[c][0][d][amount]=5", "q[b]=5 EUR&q[c][0][d]=5 EUR"]
  ].freeze

  def test_passed_under_deep_object_a_list_or_a_map_goes_out_in_brackets
    deep = { "style" => "deepObject" }
    codec = @utility.codec || {}
    BRACKETS.each do |val, sent, query|
      pairs = ->(text) { text.split("&").map { |pair| pair.split("=", -1) } }
      [deep, deep.merge("explode" => false)].each do |arg|
        assert_equal pairs.(query || sent).map { |pair| pair.map { |part| ProjectNameStruct.escurl(part) }.join("=") }.join("&"),
          query_of(val, arg).to_s, val.inspect
      end
      unless codec["form"].nil?
        assert_equal pairs.(sent).map { |pair| pair.map { |part| URI.encode_www_form_component(part) }.join("=") }.join("&"),
          passed_record({ q: val }, "form", deep), val.inspect
      end
      next if codec["multipart"].nil?
      body = passed_record({ q: val }, "multipart", deep)
      edge = body[/\A--[^\r]*?(?=(--)?\r\n)/]
      assert_equal pairs.(sent).map { |name, part|
        "#{edge}\r\nContent-Disposition: form-data; name=\"#{name}\"\r\n\r\n#{part}\r\n"
      }.join + "#{edge}--\r\n", body, val.inspect
    end
  end

  def test_passed_in_brackets_a_value_without_a_text_is_refused_with_its_place
    deep = { "style" => "deepObject" }
    assert_equal 'the value of "q.a.0.b" has no text (Proc)', query_of({ a: [{ b: -> {} }] }, deep)
    (%w[form multipart] & (@utility.codec || {}).keys).each do |kind|
      assert_unsendable 'of "q.0.b" has no JSON form (Object)', passed_record({ q: [{ b: Object.new }] }, kind, deep)
      assert_unsendable 'of "file.b" has no JSON form (BinarySource)',
        passed_record({ file: { b: @client.binary.bytes("x") } }, kind, deep)
    end
  end

  def test_passed_a_number_that_is_a_credential_is_a_secret_in_each_of_its_texts
    support = ProjectNameUtilities::CleanSupport
    ctx = make_ctx
    ctx.cleancfg = support.make_config({ "keys" => ["apikey"] })
    support.add_sensitive(ctx, { "apikey" => 0.00005 })
    [0.00005.to_s, ProjectNameStruct.stringify(0.00005), "0.00005"].each do |text|
      assert_equal "q=[redacted]", support.clean(ctx, "q=#{text}"), text
    end
  end

  # What a hook left is still in the types it chose.
  def test_passed_the_sdks_own_transport_writes_a_header_as_text_and_a_body_in_pieces_whole
    arrived = nil
    port = ProjectNameTransferTest.listen("127.0.0.1") do |sock|
      _, _, headers = ProjectNameTransferTest.request(sock)
      arrived = [headers.slice("x-a", "x-b", "x-c"), ProjectNameTransferTest.body(sock, headers)]
      ProjectNameTransferTest.http_answer(sock, 200, { "content-length" => 2 }, "{}")
      sock.close
    end
    sent = { "method" => "POST", "headers" => { "x-a" => ["a", 1], "x-b" => true, "x-c" => nil },
             "body" => Enumerator.new { |out| out << "a" << "\u00e9" } }
    _, err = ProjectNameUtilities::DefaultHttpFetch.call("http://127.0.0.1:#{port}/", sent)
    assert_nil err
    assert_equal [{ "x-a" => "a,1", "x-b" => "true" }, "a\u00e9".b], arrived
  end

  def test_passed_a_direct_call_refuses_an_argument_that_holds_no_names
    ["x", [1], { path: "x", headers: "X-A: 1" }, { path: "x", query: 5 }, { path: "x", params: ["id"] }].each do |args|
      assert_equal "request_args_invalid", asked(args), args.inspect
    end
  end

  def test_passed_the_headers_and_params_options_take_the_same_forms
    skip "this SDK settles one of the options itself" if SETTLED
    wanted = asked({ path: "x/{id}" }, { "headers" => { "x-a" => "one" }, "params" => { "id" => 7 } })
    assert_equal [true, "one"], [wanted[1].end_with?("x/7"), wanted[2]], wanted.inspect
    [[Names.new({ "x-a": "one" }), [["id", 7]]], [[["x-a", "one"]], Names.new({ id: 7 })],
     [{ "x-a": :one }, { id: 7 }]].each do |headers, params|
      assert_equal wanted, asked({ path: "x/{id}" }, { "headers" => headers, "params" => params })
    end
  end

  def symbols(val)
    return val.map { |item| symbols(item) } if val.is_a?(Array)
    val.is_a?(Hash) ? val.to_h { |name, item| [name.to_sym, symbols(item)] } : val
  end

  def test_passed_the_client_and_its_test_mode_take_options_named_by_symbols
    fetch = ->(_url, _fetchdef) { [resp_map.merge("json" => -> { { "id" => "e1" } }), nil] }
    client = ProjectNameSDK.new(symbols(asked_options({ "system" => { "fetch" => fetch } })))
    assert_equal({ "id" => "e1" }, client.direct({ path: "x" })["data"])

    seed = { an_entity(@client).get_name.to_sym => { "5 EUR": { at: DAY } } }
    ent = an_entity(ProjectNameSDK.test({ entity: seed }))
    ctx = make_ctx(opname: "load", client: ent.get_client, utility: ent.get_client.get_utility)
    ctx.entity = ent
    ctx.op = ProjectNameOperation.new({ "name" => "load", "entity" => ent.get_name, "input" => "match" })
    ctx.reqmatch = { "id" => Money.new }
    res, err = ctx.utility.fetcher.call(ctx, "", {})
    assert_nil err
    # The mock answers the key under the API's own name for it as well.
    record = res["json"].call.reject { |field, val| "id" != field && "5 EUR" == val }
    assert_equal({ "id" => "5 EUR", "at" => DAY_TEXT }, record)
  end


  # === prepare_body ===

  # What the generated config holds for an update whose definition declares no body.
  UNDECLARED_BODY = {
    "method" => "PUT", "parts" => ["thing", "{id}", "seen"], "params" => ["id"],
    "args" => {
      "params" => [{ "name" => "id", "orig" => "id", "kind" => "param" }],
      "header" => [{ "name" => "trace", "orig" => "X-Trace", "kind" => "header" }],
      "query" => [{ "name" => "full", "orig" => "full", "kind" => "query" }],
      "path" => [{ "name" => "id" }],
    },
    "transform" => { "req" => "`reqdata`", "res" => "`body`" },
    "body" => { "kind" => "none" },
  }.freeze

  def undeclared_body_spec(data, call = nil)
    ctx = make_ctx(opname: "update")
    ctx.op = ProjectNameOperation.new({ "name" => "update", "entity" => "x", "input" => "data" })
    ctx.point = UNDECLARED_BODY
    ctx.reqdata = data
    ctx.ctrl.headers = call
    ctx.spec = spec_of("base" => "http://h", "path" => "a", "method" => "PUT",
                       "headers" => (call || { "content-type" => "application/json" }).dup)
    ctx.spec.params = @utility.prepare_params.call(ctx)
    ctx.spec.body = @utility.prepare_body.call(ctx)
    _, err = @utility.make_fetch_def.call(ctx)
    assert_nil err
    ctx.spec
  end

  def test_prepare_body_an_operation_that_declares_no_body_sends_its_arguments_without_one
    spec = undeclared_body_spec({ "id" => "t1", "trace" => "a1", "full" => true })
    assert_nil spec.body
    assert_equal({}, spec.headers)
    assert_equal({ "id" => "t1" }, spec.params)
  end

  def test_prepare_body_without_one_the_content_type_a_call_passes_itself_stays
    spec = undeclared_body_spec({ "id" => "t1" }, { "Content-Type" => "text/plain" })
    assert_nil spec.body
    assert_equal({ "Content-Type" => "text/plain" }, spec.headers)
  end

  def test_prepare_body_a_name_beyond_the_arguments_is_sent_as_the_body
    spec = undeclared_body_spec({ "id" => "t1", "trace" => "a1", "note" => "n" })
    assert_equal({ "note" => "n" }, spec.body)
    assert_equal({ "content-type" => "application/json" }, spec.headers)
  end


  # === make_fetch_def ===

  def test_make_fetch_def_guards_a_missing_spec
    ctx = make_ctx
    ctx.spec = nil
    _, err = @utility.make_fetch_def.call(ctx)
    assert_equal "fetchdef_no_spec", err.code
  end

  # The headers a request goes out with: the call's own, or else the client's.
  def sent_headers(method, body = nil, call = nil)
    ctx = make_ctx
    ctx.ctrl.headers = call
    ctx.spec = spec_of("method" => method, "base" => "http://h", "path" => "a", "body" => body,
                       "headers" => (call || { "content-type" => "application/json" }).dup)
    fetchdef, err = @utility.make_fetch_def.call(ctx)
    assert_nil err
    fetchdef["headers"]
  end

  def test_make_fetch_def_a_write_or_a_delete_without_a_body_states_no_content_type
    ["POST", "PUT", "PATCH", "DELETE"].each { |method| assert_equal({}, sent_headers(method), method) }
  end

  def test_make_fetch_def_a_delete_without_a_body_keeps_the_content_type_its_call_passes
    own = { "Content-Type" => "text/plain" }
    assert_equal own, sent_headers("DELETE", nil, own)
  end

  def test_make_fetch_def_a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does_without_one
    client = { "content-type" => "application/json" }
    assert_equal client, sent_headers("DELETE", { "x" => 1 })
    assert_equal client, sent_headers("GET")
    assert_equal client, sent_headers("HEAD")
  end

  def test_make_fetch_def_serialises_a_hash_body_and_inits_a_missing_result
    ctx = make_ctx
    ctx.result = nil
    ctx.spec = spec_of(
      "method" => "POST", "base" => "http://h", "path" => "a",
      "body" => { "x" => 1 })
    fetchdef, err = @utility.make_fetch_def.call(ctx)
    assert_nil err
    assert_kind_of String, fetchdef["body"]
    assert_includes fetchdef["url"], "http://h"
    refute_nil ctx.result # result was lazily created
  end


  # === make_url ===

  # With no origin in the base, a path that starts with // names a host.
  def test_make_url_a_followed_link_is_sent_as_written_and_names_no_host
    [
      ["http://h", "/v1//a", "http://h/v1//a"],
      ["http://h", "//other.test/a", "http://h//other.test/a"],
      ["", "//other.test/a", "/other.test/a"],
    ].each do |base, path, url|
      ctx = make_ctx
      ctx.result = ProjectNameResult.new({})
      ctx.spec = spec_of("base" => base, "path" => path, "followed" => true)
      assert_equal [url, nil], @utility.make_url.call(ctx)
    end
  end

  def test_make_url_the_parameters_follow_the_query_a_path_holds
    asked = lambda do |path, query = {}|
      ctx = make_ctx
      ctx.result = ProjectNameResult.new({})
      ctx.spec = spec_of("base" => "http://h", "path" => path, "params" => { "id" => "u1" },
                         "query" => query, "authquery" => ["api_key"])
      url, err = @utility.make_url.call(ctx)
      refute (ctx.result.resmatch || {}).key?("api_key")
      err.nil? ? url : err.code
    end
    assert_equal "http://h/x?page=2", asked.call("/x?page=2")
    assert_equal "http://h/x?page=2&size=5", asked.call("/x?page=2", { "size" => 5 })
    assert_equal "http://h/x?page=2&api_key=KEY01", asked.call("/x?page=2", { "api_key" => "KEY01" })
    assert_equal "http://h/x?page=2&size=5#top", asked.call("/x?page=2#top", { "size" => 5 })
    assert_equal "http://h/x?size=5", asked.call("/x?", { "size" => 5 })
    assert_equal "http://h/x/?next=https://a/b", asked.call("/x/?next=https://a/b")
    assert_equal "http://h/x/u1?user=u1", asked.call("/x/{id}?user={id}")
    assert_equal "url_param_missing", asked.call("/x?user={name}")
  end

  def test_make_url_a_boolean_goes_out_as_true_or_false
    [true, false].each do |on|
      ctx = make_ctx
      ctx.point = {
        "method" => "GET", "parts" => ["lamp", "{on}"],
        "args" => { "params" => [{ "name" => "on", "orig" => "on", "kind" => "param" }] },
      }
      ctx.reqmatch = { "on" => on, "archived" => on, "flags" => [true, false] }
      ctx.result = ProjectNameResult.new({})
      ctx.spec = spec_of("base" => "http://h", "path" => "/lamp/{on}")
      ctx.spec.params = @utility.prepare_params.call(ctx)
      ctx.spec.query = @utility.prepare_query.call(ctx)
      assert_equal ["http://h/lamp/#{on}?archived=#{on}&flags=true&flags=false", nil], @utility.make_url.call(ctx)
    end
  end


  # === make_error + done ===

  def test_done_returns_resdata_on_success
    ctx = make_ctx
    ctx.result = ProjectNameResult.new({ "ok" => true, "resdata" => 42 })
    assert_equal 42, @utility.done.call(ctx)
  end

  def test_done_raises_the_error_when_not_ok
    ctx = make_ctx
    ctx.result = ProjectNameResult.new({ "ok" => false })
    assert_raises(ProjectNameError) { @utility.done.call(ctx) }
  end

  def test_done_cleans_ctrl_explain_on_success
    ctx = make_ctx
    ctx.ctrl.explain = { "result" => { "err" => "x" } }
    ctx.result = ProjectNameResult.new({ "ok" => true, "resdata" => 7 })
    assert_equal 7, @utility.done.call(ctx)
  end

  def test_make_error_returns_resdata_when_throw_is_disabled
    ctx = make_ctx
    ctx.ctrl.throw_err = false
    ctx.result = ProjectNameResult.new({ "ok" => false, "resdata" => "fallback" })
    assert_equal "fallback", @utility.make_error.call(ctx, nil)
  end

  def test_make_error_records_to_ctrl_explain
    ctx = make_ctx
    ctx.ctrl.throw_err = false
    ctx.ctrl.explain = {}
    ctx.result = ProjectNameResult.new({ "ok" => false })
    @utility.make_error.call(ctx, nil)
    refute_nil ctx.ctrl.explain["err"]
  end

  def test_make_error_preserves_the_error_code
    ctx = make_ctx
    err = assert_raises(ProjectNameError) {
      @utility.make_error.call(ctx, ctx.make_error("rbac_denied", "denied"))
    }
    assert_equal "rbac_denied", err.code
  end

  # minitest reports an escaped error it cannot marshal as
  # `e.class.new(e.message)`, so both forms must keep the message.
  def test_make_error_survives_a_rebuild_and_a_marshal
    ctx = make_ctx
    ctx.result = ProjectNameResult.new({ "ok" => false, "status" => 429 })
    err = assert_raises(ProjectNameError) {
      @utility.make_error.call(ctx, ctx.make_error("request_status", "request: 429: Too Many Requests"))
    }
    refute_empty err.message
    assert_equal err.message, err.class.new(err.message).message

    copy = Marshal.load(Marshal.dump(err))
    assert_equal [ProjectNameError, err.message, "request_status", 429, err.backtrace],
      [copy.class, copy.message, copy.code, copy.status, copy.backtrace]
    assert_nil copy.ctx
  end


  # === feature ordering ===

  def test_feature_add_appends_in_call_order
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({
      "opname" => "load", "client" => client, "utility" => utility,
    }, nil)

    client.features = []
    a = ProjectNameBaseFeature.new
    b = ProjectNameBaseFeature.new
    utility.feature_add.call(ctx, a)
    utility.feature_add.call(ctx, b)
    assert_equal [a, b], client.features
  end

  def named_feature(name)
    f = ProjectNameBaseFeature.new
    f.name = name
    f
  end

  # `_options` on an extend-feature instance positions it relative to an
  # already-added feature (mirrors the ts featureAdd).
  def test_feature_add_ordering_before_after_replace
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({
      "opname" => "load", "client" => client, "utility" => utility,
    }, nil)

    client.features = []
    names = -> { client.features.map(&:name) }

    utility.feature_add.call(ctx, named_feature("a"))
    utility.feature_add.call(ctx, named_feature("b"))
    assert_equal %w[a b], names.call

    before = named_feature("z1")
    before._options = { "__before__" => "b" }
    utility.feature_add.call(ctx, before)
    assert_equal %w[a z1 b], names.call

    after = named_feature("z2")
    after._options = { "__after__" => "a" }
    utility.feature_add.call(ctx, after)
    assert_equal %w[a z2 z1 b], names.call

    replace = named_feature("z3")
    replace._options = { "__replace__" => "z1" }
    utility.feature_add.call(ctx, replace)
    assert_equal %w[a z2 z3 b], names.call

    # An ordering option naming no existing feature falls back to append.
    miss = named_feature("z4")
    miss._options = { "__before__" => "missing" }
    utility.feature_add.call(ctx, miss)
    assert_equal %w[a z2 z3 b z4], names.call
  end


  # === prepare_auth ===

  # A first set of several schemes places each where the API declares it, and
  # takes no auth.prefix. Minitest has no skip for a group, so each test skips.
  SEVERAL = (((ProjectNameConfig.shared_config["sets"] || [])[0] || {})["scheme"] || [nil]).length > 1 ?
    "the first set of this SDK sends several schemes, each placed where the API declares it" : nil

  # A cookie credential as prepare_auth writes it: `<scheme>=K` for the probe
  # key, with no scheme prefix and nothing else in the bag.
  COOKIE_PAIR = /\A[^=;]+=K\z/

  # The first scheme decides what goes out: a key or a token as it is, HTTP
  # Basic the user and password joined and base64-encoded (RFC 7617).
  BASIC = "basic" == (((ProjectNameConfig.shared_config["schemes"] || [])[0]) || {})["kind"]

  # A key, a token or a Basic pair: a static scheme that does not sign, so
  # prepare_auth places it.
  STATIC = %w[apikey bearer basic].include?(
    (((ProjectNameConfig.shared_config["schemes"] || [])[0]) || {})["kind"])

  def b64(text)
    [text].pack("m0")
  end

  def auth_sent(key, password = nil)
    BASIC ? b64("#{key}:#{password}") : key
  end

  # A client of these exact options: the context reads its client's, and the
  # primary scheme from the config, as a client's root context does.
  def auth_ctx(options, spec)
    ctx = ProjectNameContext.new({
      "client" => OptClient.new(ProjectNameTestRunner.at_path(options)),
      "utility" => @utility,
      "config" => ProjectNameConfig.shared_config,
      "opname" => "load",
    }, nil)
    ctx.spec = spec
    ctx
  end

  def auth_bags
    ProjectNameSpec.new({ "headers" => {}, "query" => {}, "step" => "s" })
  end

  # A cookie credential rides the header bag, because a cookie IS a header.
  def auth_bag(spec, where)
    "query" == where ? spec.query : spec.headers
  end

  def cred(value, second = nil)
    ProjectNameTestRunner.credential(value, second)
  end

  # Run prepare_auth with both containers present and see which one the
  # generated utility writes to, and under what name. nil means this SDK
  # places no credential at all - a public API - which is a legitimate shape,
  # and the tests below assert exactly that instead. `pair` is the `<scheme>=`
  # lead-in of a COOKIE credential, which rides the header bag under the key
  # `cookie` instead of taking a header of its own.
  def auth_probe(options)
    ctx = auth_ctx(options, auth_bags)
    @utility.prepare_auth.call(ctx)
    ["headers", "query"].each do |where|
      bag = auth_bag(ctx.spec, where)
      bag.each do |name, value|
        pair = ""
        if "headers" == where && "cookie" == name && value.is_a?(String) &&
           COOKIE_PAIR.match?(value)
          pair = value[0..-2]
        end
        return { "where" => where, "name" => name, "value" => value, "pair" => pair }
      end
    end
    nil
  end

  def auth_credential
    auth_probe(cred("K").merge("auth" => { "prefix" => "Bearer" }))
  end

  # Every credential this SDK could place: each slot its scheme binds set, so
  # something lands unless the API is public.
  def auth_any_credential
    auth_probe(cred("K", "S").merge("auth" => { "prefix" => "Bearer" }))
  end

  def auth_placed(options, seed = nil)
    found = auth_credential
    spec = auth_bags
    # Seed what prepare_auth would have written: found["pair"] is the
    # "<scheme>=" lead-in for a cookie and "" for a header or query.
    auth_bag(spec, found["where"])[found["name"]] = found["pair"] + seed if !found.nil? && !seed.nil?
    ctx = auth_ctx(options, spec)
    @utility.prepare_auth.call(ctx)
    found.nil? ? nil : auth_bag(ctx.spec, found["where"])[found["name"]]
  end

  def test_prepare_auth_guards_a_missing_spec
    skip(SEVERAL) unless SEVERAL.nil?
    ctx = auth_ctx({ "auth" => { "prefix" => "" } }.merge(cred("K")), nil)
    _, err = @utility.prepare_auth.call(ctx)
    assert_equal "auth_no_spec", err.code
  end

  # Without this the cases below cannot fail for an SDK whose credential the
  # probe misses: every one of them takes the public-API path instead.
  def test_prepare_auth_probe_finds_the_credential_this_sdk_places
    skip(SEVERAL) unless SEVERAL.nil?
    found = auth_credential
    assert_equal found.nil?, auth_any_credential.nil?
    assert(!found.nil? || !STATIC, "the probe found nothing where the primary scheme places a credential")
  end

  def test_prepare_auth_places_the_credential_where_this_api_puts_it
    skip(SEVERAL) unless SEVERAL.nil?
    found = auth_credential
    if found.nil?
      # A public API places nothing, and that is the whole assertion.
      assert_nil auth_placed(cred("K").merge("auth" => { "prefix" => "Bearer" }))
      return
    end
    assert_includes ["headers", "query"], found["where"]
    if "" != found["pair"]
      # A cookie credential is a `<scheme>=<key>` pair, and the scheme name
      # leaves no room for the option's prefix.
      assert_match COOKIE_PAIR, found["value"]
      return
    end
    # A header credential is prefix-joined; a query credential is the raw
    # key, because a query parameter has nowhere to put a scheme name.
    assert_equal("headers" == found["where"] ? "Bearer #{auth_sent("K")}" : "K", found["value"])
  end

  def test_prepare_auth_a_raw_credential_goes_in_as_is
    skip(SEVERAL) unless SEVERAL.nil?
    found = auth_credential
    placed = auth_placed(cred("K").merge("auth" => { "prefix" => "" }))
    return assert_nil placed if found.nil?
    assert_equal found["pair"] + auth_sent("K"), placed
  end

  # Where no credential is placed, what holds the scheme's name is the caller's and goes out.
  def assert_none_placed(options)
    found = auth_credential
    placed = auth_placed(options, "stale")
    return assert_nil placed if found.nil?
    assert_equal found["pair"] + "stale", placed
  end

  def test_prepare_auth_an_empty_credential_places_none
    skip(SEVERAL) unless SEVERAL.nil?
    assert_none_placed cred("").merge("auth" => { "prefix" => "Bearer" })
  end

  def test_prepare_auth_auth_switched_off_places_no_credential
    skip(SEVERAL) unless SEVERAL.nil?
    assert_none_placed cred("K").merge("auth" => { "active" => false })
  end

  def test_prepare_auth_a_missing_credential_option_places_no_credential
    skip(SEVERAL) unless SEVERAL.nil?
    assert_none_placed({ "auth" => { "prefix" => "Bearer" } })
  end

  # A header's name has no case, the header that holds the cookies included; a
  # cookie's and a query parameter's name has one. A query argument gives way.
  def test_prepare_auth_a_credential_replaces_the_callers_under_its_name_and_what_a_call_passes_stays
    skip(SEVERAL) unless SEVERAL.nil?
    found = auth_credential
    return if found.nil?
    kind = "" != found["pair"] ? "cookie" : "query" == found["where"] ? "query" : "header"
    name = "cookie" == kind ? found["pair"][0..-2] : found["name"]
    upper = name.upcase == name ? name.downcase : name.upcase
    seeded = {
      "header" => { "x-other" => "1", upper => "stale" },
      "cookie" => { "Cookie" => "other=1; #{upper}=2; #{name}=stale" },
      "query" => { "other" => "1", upper => "2", name => "stale" },
    }[kind]
    wanted = {
      "header" => { "x-other" => "1", name => auth_sent("K") },
      "cookie" => { "cookie" => "other=1; #{upper}=2; #{name}=K" },
      "query" => { "other" => "1", upper => "2", name => "K" },
    }[kind]
    [[{}, wanted], [{ "own" => "stale" }, "query" == kind ? wanted : seeded]].each do |given, want|
      ctx = auth_ctx(cred("K").merge("auth" => { "prefix" => "" }), auth_bags)
      ctx.point = { "args" => { kind => [{ "name" => "own", "orig" => name }] } }
      ctx.reqmatch = given
      bag = auth_bag(ctx.spec, found["where"]).merge!(seeded)
      @utility.prepare_auth.call(ctx)
      assert_equal want, bag, given.inspect
    end
  end

  # HTTP Basic joins the user with a password, which may be empty (RFC 7617):
  # Lob documents its key as the user with a blank password.
  def test_prepare_auth_http_basic_sends_the_user_with_a_blank_password
    skip(SEVERAL) unless SEVERAL.nil?
    return unless BASIC
    found = auth_credential
    assert(!found.nil? && "headers" == found["where"] && "" == found["pair"],
      "the probe did not find the Basic credential in the headers: #{found.inspect}")
    basic = { "auth" => { "prefix" => "Basic" } }
    assert_equal "Basic #{b64("K:S")}", auth_placed(cred("K", "S").merge(basic))
    assert_equal "Basic #{b64("K:")}", auth_placed(cred("K").merge(basic))
    assert_equal "Basic #{b64("K:")}", auth_placed(cred("K", "").merge(basic))
    assert_equal "stale", auth_placed(cred("", "S").merge(basic), "stale")
  end


  # === result helpers ===

  def test_result_headers_with_non_hash_headers_yields_an_empty_map
    ctx = make_ctx
    ctx.response = ProjectNameResponse.new({ "status" => 200 })
    ctx.result = ProjectNameResult.new({})
    @utility.result_headers.call(ctx)
    assert_equal({}, ctx.result.headers)
  end

  def test_result_body_skips_parsing_when_the_body_is_nil
    ctx = make_ctx
    ctx.response = ProjectNameResponse.new({
      "status" => 200, "json" => -> { { "a" => 1 } }, "body" => nil,
    })
    ctx.result = ProjectNameResult.new({})
    @utility.result_body.call(ctx)
    assert_nil ctx.result.body
  end

  def test_result_body_reads_a_file_points_json_error_past_a_byte_order_mark
    ctx = make_ctx
    ctx.point = { "response" => { "kind" => "raw", "binary" => true } }
    ctx.response = ProjectNameResponse.new({ "status" => 422, "body" => "\uFEFF{\"id\":\"e1\"}" })
    ctx.result = ProjectNameResult.new({ "status" => 422 })
    @utility.result_body.call(ctx)
    assert_equal({ "id" => "e1" }, ctx.result.body)
  end

  # === an answer and its body ===
  # A transport may answer with its json alone, as the README's does.

  ITEM = { "id" => "mock01" }.freeze
  NO_JSON = -> { JSON.parse("no json") }
  CUT = -> { raise IOError, "cut off" }

  # An answer, its json, what an operation and a raw request make of it, and the
  # calls of json in two of each, without the cache and with it.
  ANSWERS = {
    "names_no_body" => [{}, -> { ITEM.dup }, [true, ITEM, nil], [true, ITEM, nil], 4, 2],
    "nil_body" => [{ "body" => nil }, -> { ITEM.dup }, [true, nil, nil], [true, nil, nil], 0, 0],
    "status_204" => [{ "status" => 204 }, -> { ITEM.dup }, [true, nil, nil], [true, nil, nil], 0, 0],
    "no_length" => [{ "headers" => { "Content-Length" => "0" } }, -> { ITEM.dup },
                    [true, nil, nil], [true, nil, nil], 0, 0],
    "json_fails" => [{}, NO_JSON, [false, nil, "response_json_invalid"],
                     [false, nil, "response_json_invalid"], 4, 4],
    "body_cut_off" => [{}, CUT, [false, nil, "response_body_read"],
                       [false, nil, "response_body_read"], 4, 4],
    "http_failure" => [{ "status" => 500 }, NO_JSON, [false, nil, "request_status"],
                       [false, nil, "request_status"], 4, 4],
    "http_failure_cut_off" => [{ "status" => 500 }, CUT, [false, nil, "request_status"],
                               [false, nil, "request_status"], 4, 4],
    "http_failure_body" => [{ "status" => 500, "body" => "x" }, NO_JSON,
                            [false, nil, "request_status"], [false, nil, "request_status"], 4, 4],
  }.freeze

  def read_answer(more, json, feature)
    calls = 0
    fetch = ->(_url, _fetchdef) {
      [{ "status" => 200, "statusText" => "OK", "headers" => {},
         "json" => -> { calls += 1; json.call } }.merge(more), nil]
    }
    # A project may start retry or the cache for every client.
    off = { "retry" => { "active" => false }, "cache" => { "active" => false } }
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(
      { "base" => "http://h", "auth" => { "active" => false }, "feature" => off.merge(feature),
        "system" => { "fetch" => fetch } }))
    utility = client.get_utility
    operated = Array.new(2) { operate(client, utility) }
    asked = Array.new(2) do
      res = client.direct({ "path" => "b" })
      assert_equal more["status"] || 200, res["status"]
      [res["ok"], res["data"], res["err"]&.code]
    end
    [operated, asked, calls]
  end

  def operate(client, utility)
    ctx = make_ctx(client: client, utility: utility)
    ctx.spec = spec_of({ "base" => "http://h", "prefix" => "", "suffix" => "", "path" => "a" })
    utility.make_request.call(ctx)
    utility.make_response.call(ctx)
    err = ctx.result.err
    [ctx.result.ok, ctx.result.body, err && err.code]
  end

  ANSWERS.each do |name, (more, json, operation, direct, calls, cached)|
    define_method("test_an_answer_and_its_body_#{name}") do
      assert_equal [[operation] * 2, [direct] * 2, calls], read_answer(more, json, {})
    end

    define_method("test_an_answer_and_its_body_#{name}_through_the_cache") do
      skip "no cache in this SDK" if ProjectNameConfig.shared_config["feature"]["cache"].nil?
      assert_equal [[operation] * 2, [direct] * 2, cached],
                   read_answer(more, json, { "cache" => { "active" => true, "ttl" => 10000 } })
    end
  end

  # Spaced, so that no copy of the body is this text again.
  RECORD_TEXT = '{ "items": { "id": "item0", "b": [1, { "x": null }], "a": 2.5 } }'
  RECORD = JSON.parse(RECORD_TEXT)["items"]
  ONE_PATH = { "req" => "`reqdata`", "res" => "`body.items`" }.freeze
  SINGLE = { "load" => "GET", "create" => "POST", "update" => "PUT", "patch" => "PATCH", "remove" => "DELETE" }.freeze

  # A client whose every operation takes the test's transform and answer. Its
  # hooks are the test's alone, so that no feature of the project takes a part.
  class Driven
    attr_reader :client, :sent, :asked, :hooks, :ctx

    def initialize(transform, options = {})
      @sent = []
      @hooks = {}
      off = { "retry" => { "active" => false }, "cache" => { "active" => false } }
      given = { "base" => "http://h", "auth" => { "active" => false },
                "system" => { "fetch" => ->(url, fetchdef) { answer(url, fetchdef) } } }.merge(options).compact
      given["feature"] = off.merge(options["feature"] || {})
      @client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(given))
      @client.get_root_ctx.utility.feature_hook = lambda do |ctx, name|
        if "PrePoint" == name
          @ctx = ctx
          ctx.out["point"] = { "method" => SINGLE[ctx.op.name], "parts" => ["a"], "params" => [], "args" => {},
                               "transform" => transform }
        end
        @hooks[name]&.call(ctx)
      end
    end

    def answer(url, fetchdef)
      @sent << fetchdef["body"]
      @asked = [url, fetchdef]
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "body" => RECORD_TEXT.dup,
         "json" => -> { JSON.parse(RECORD_TEXT) } }, nil]
    end
  end

  # What a module's function was called with while the block ran.
  def called(mod, name)
    real = mod.method(name)
    calls = []
    mod.define_singleton_method(name) { |*args| calls << args.first; real.call(*args) }
    yield calls
    calls
  ensure
    mod.define_singleton_method(name, real)
  end

  def changed(record)
    record["id"] = record["b"][1]["x"] = "changed"
  end

  SINGLE.each_key do |op|
    define_method("test_one_path_an_entity_holds_the_value_itself_and_hands_out_copies_#{op}") do
      sdk = Driven.new(ONE_PATH)
      ent = an_entity(sdk.client, op)
      shaped = called(ProjectNameStruct, :transform) { ent.public_send(op, {}) }
      assert_equal RECORD, sdk.ctx.result.resdata
      assert_same sdk.ctx.result.body["items"], ent.instance_variable_get(:@_data), "the record was copied"
      changed(ent.data_get)
      assert_equal RECORD, ent.data_get, "a change to what data_get gave reached the entity"
      assert_empty shaped
    end
  end

  def test_one_path_that_leads_nowhere_gives_nothing_and_a_map_is_shaped
    [["`body.nope`", nil], ["`body.items.b.1.x`", nil], ["`body.items.id`", "item0"],
     [{ "id" => "`body.items.id`", "none" => "`body.nope`" }, { "id" => "item0" }]].each do |res, want|
      sdk = Driven.new({ "req" => "`reqdata`", "res" => res })
      ent = an_entity(sdk.client, "load")
      shaped = called(ProjectNameStruct, :transform) { ent.load }
      assert_equal [want], [sdk.ctx.result.resdata], res.to_s
      assert_equal res.is_a?(Hash), !shaped.empty?, res.to_s
    end
  end

  %w[create update patch].each do |op|
    define_method("test_one_path_a_body_is_a_copy_of_the_callers_data_which_a_hook_may_write_into_#{op}") do
      make = -> { { "name" => "n", "list" => [{ "n" => 1.5 }], "none" => nil } }
      sdk = Driven.new(ONE_PATH)
      ent = an_entity(sdk.client, op)
      data = make.call
      shaped = called(ProjectNameStruct, :transform) do
        ent.public_send(op, data)
        sdk.hooks["PreRequest"] = ->(ctx) { ctx.spec.body["name"] = ctx.spec.body["list"][0]["n"] = "hook" }
        ent.public_send(op, data)
      end
      assert_equal ['{"name":"n","list":[{"n":1.5}],"none":null}',
                    '{"name":"hook","list":[{"n":"hook"}],"none":null}'], sdk.sent
      assert_equal make.call, data, "a hook changed the data of the caller"
      assert_empty shaped
    end
  end

  def test_one_path_an_explain_record_holds_data_of_its_own_with_clean_off_too
    [true, false].each do |active|
      ctrl = { "explain" => {} }
      ent = an_entity(Driven.new(ONE_PATH, { "clean" => { "active" => active } }).client, "load")
      ent.load(nil, ctrl)
      held = ctrl["explain"]["result"]
      held = { "body" => held.body, "resdata" => held.resdata } unless held.is_a?(Hash)
      [held["resdata"], held["body"]["items"]].each do |record|
        assert_equal RECORD, record
        changed(record)
      end
      assert_equal RECORD, ent.data_get, "a change to the record reached the entity"
    end
  end

  def test_an_answer_is_parsed_once_from_the_server_as_a_miss_and_as_a_hit
    known = ProjectNameConfig.shared_config["feature"]
    (["", "cache", "timeout"] & ["", *known.keys]).each do |wrapped|
      cached = "" != wrapped && known.key?("cache")
      ProjectNameEventStreamTest.serving(200, "application/json", RECORD_TEXT) do |base|
        sdk = Driven.new(ONE_PATH, {
          "base" => base, "system" => nil,
          "feature" => { "cache" => { "active" => cached, "ttl" => 10000 }, "timeout" => { "active" => "timeout" == wrapped } }
        })
        ent = an_entity(sdk.client, "load")
        [-> { sdk.client.direct({ "path" => "b" })["data"]["items"] },
         -> { ent.load.instance_variable_get(:@_data) }].each do |read|
          3.times do
            record = nil
            texts = called(JSON, :parse) { record = read.call }
            assert_equal 1, texts.count(RECORD_TEXT), "under #{wrapped.inspect}"
            assert_equal RECORD, record, "a change made to an answer before it is here"
            changed(record)
          end
        end
      end
    end
  end


  # === a value that holds itself ===

  def ring
    held = { "list" => [1] }
    held["self"] = held
  end

  def nested(levels)
    levels.times.reduce("end") { |val, _| { "in" => val } }
  end

  def levels_of(val)
    val.is_a?(Hash) ? 1 + levels_of(val["in"]) : 0
  end

  # Every entity the client makes of one argument.
  def entities_of(client, arg)
    made = client.public_methods(false).sort.grep(/\A[A-Z]/).map { |name| client.public_send(name, arg) }
    made.select { |ent| ent.respond_to?(:match_get) }
  end

  def no_ring_text(name)
    no_text("#{name}.self", "a circular reference")
  end

  def no_ring_form(place)
    ["request_body_encode", "the value of \"#{place}\" has no JSON form (a circular reference)"]
  end

  def assert_no_option(path)
    err = assert_raises(ProjectNameError) { yield }
    name = ProjectNameConfig.shared_config["main"]["name"]
    assert_equal ["options_invalid", "#{name}: the #{path}.self option is a circular reference"], [err.code, err.message]
  end

  def by_id
    sdk = Driven.new(ONE_PATH)
    sdk.hooks["PrePoint"] = lambda do |ctx|
      ctx.out["point"].merge!("parts" => ["a", "{id}"], "args" => { "params" => [{ "name" => "id", "orig" => "id" }] })
    end
    sdk
  end

  def test_a_value_that_holds_itself_an_entity_keeps_it
    given = ring
    ent = an_entity(@client)
    [%i[data_set data_get], %i[match_set match_get]].each do |put, get|
      ent.public_send(put, given)
      handed = ent.public_send(get)
      given["late"] = handed["mine"] = true
      again = ent.public_send(get)
      given.delete("late")
      assert_same handed, handed["self"]
      assert_same again, again["self"]
      assert_equal %w[list self], again.keys
    end
    entities_of(@client, given).each do |made|
      held = made.match_get
      assert_same held, held["self"], made.get_name
    end
  end

  SINGLE.each_key do |op|
    define_method("test_a_value_that_holds_itself_a_call_that_would_send_it_is_refused_by_name_#{op}") do
      sdk = by_id
      given = %w[load remove].include?(op) ? no_ring_text("more") : no_ring_form("more.self")
      [[given, { "id" => "i1", "more" => ring }], [no_ring_text("id"), { "id" => ring }],
       [no_ring_text("x-a"), { "id" => "i1" }, { "headers" => { "x-a" => ring } }]].each do |want, *args|
        ent = an_entity(sdk.client, op)
        assert_equal want, refusal(assert_raises(ProjectNameError) { ent.public_send(op, *args) })
      end
      %i[data_set match_set].each do |put|
        ent = an_entity(sdk.client, op)
        ent.public_send(put, { "id" => ring })
        assert_equal no_ring_text("id"), refusal(assert_raises(ProjectNameError) { ent.public_send(op, {}) }), put
      end
      assert_empty sdk.sent
    end

    define_method("test_a_value_that_holds_itself_a_call_that_does_not_send_it_succeeds_#{op}") do
      sdk = by_id
      ent = an_entity(sdk.client, op)
      ent.data_set(ring)
      ent.match_set(ring)
      ent.public_send(op, { "id" => "i1" })
      assert_equal 1, sdk.sent.length
    end

    define_method("test_a_value_that_holds_itself_what_is_written_of_it_ends_#{op}") do
      sdk = by_id
      ent = an_entity(sdk.client, op)
      explain = { "mine" => ring }
      err = of_linked do |maps|
        explain["all"] = maps
        assert_raises(ProjectNameError) { ent.public_send(op, { "id" => "i1", "more" => maps }, { "explain" => explain }) }
      end
      ent.data_set(ring)
      { "error" => err.to_h, "explain" => explain, "context" => sdk.ctx.to_h, "entity" => ent.to_h,
        "text" => ent.to_s }.each do |name, val|
        assert_includes JSON.generate(val), "circular", name
      end
    end
  end

  def test_a_value_that_holds_itself_a_raw_request_that_would_send_it_is_refused_by_name
    sdk = Driven.new(ONE_PATH)
    [[no_ring_form("self"), { "method" => "POST", "body" => ring }],
     [no_ring_text("q"), { "query" => { "q" => ring } }],
     [no_ring_text("v"), { "path" => "x/{v}", "params" => { "v" => ring } }],
     [no_ring_text("h"), { "headers" => { "h" => ring } }],
     [no_ring_text("h"), { "ctrl" => { "headers" => { "h" => ring } } }]].each do |want, args|
      args = { "path" => "x" }.merge(args)
      assert_equal want, refusal(sdk.client.direct(args)["err"])
      assert_equal want, refusal(assert_raises(ProjectNameError) { sdk.client.prepare(args) })
    end
    refused = sdk.client.graphql("query($v: V) { a(v: $v) }", { "v" => ring })["err"]
    assert_equal no_ring_form("variables.v.self"), refusal(refused)
    assert_empty sdk.sent
  end

  def test_a_value_that_holds_itself_an_option_is_refused_by_name
    feature = ProjectNameUtilities::OPTION["feature"]["path"]
    given = ProjectNameUtilities::OPTION.values.map { |entry| [entry["path"], entry["path"], ring] }
    given << ["#{feature}.mine.held", feature, { "mine" => { "held" => ring } }]
    given << ["#{feature}.0.held", feature, [{ "name" => "mine", "held" => ring }]]
    given.each do |at, path, val|
      opts = {}
      ProjectNameTestRunner.place(opts, path, val)
      assert_no_option(at) { ProjectNameSDK.new(opts) }
    end
  end

  def test_a_value_that_holds_itself_a_seed_is_refused_by_name
    seed = { "entity" => { "thing" => { "a" => ring } } }
    assert_no_option("#{ProjectNameUtilities.feature_path("test", "entity")}.thing.a") { ProjectNameSDK.test(seed) }
  end

  def test_200_levels_work_everywhere
    given = { "id" => "i1", "deep" => nested(200) }
    ProjectNameSDK.test({ "entity" => { "thing" => { "a" => given } } })
    sdk = Driven.new(ONE_PATH)
    entities_of(sdk.client, given).each do |ent|
      assert_equal 200, levels_of(ent.match_get["deep"]), ent.get_name
      ent.match_set(given)
      ent.data_set(given)
      assert_equal [200, 200], [ent.match_get, ent.data_get].map { |held| levels_of(held["deep"]) }
    end
    an_entity(sdk.client, :create).create(given)
    assert_equal 200, sdk.sent[0].scan('{"in":').length
  end
end


# A connection that ends in the middle of an answer.
class ProjectNameCutAnswerTest < Minitest::Test
  LINES = "data: one\n\n" * 40
  RECORD = { "id" => "mock01", "title" => (1..200).to_a.join(" ") }
  KINDS = {
    "a JSON answer" => ["application/json", JSON.generate(RECORD), { "kind" => "json" }, RECORD],
    "an event stream" => ["text/event-stream", LINES, { "kind" => "json" }, { "$body" => LINES }],
    "a declared text" => ["text/csv", LINES, { "kind" => "raw", "media" => "text/csv" }, { "$body" => LINES }],
  }.freeze

  HALF = ->(data) { data.byteslice(0, data.bytesize / 2) }
  CHUNK = ->(data) { "#{data.bytesize.to_s(16)}\r\n#{data}\r\n" }

  # The headers that say where a body ends, what is sent of it, and whether
  # that is all.
  ENDS = {
    "at its length" => ->(data) { ["Content-Length: #{data.bytesize}", data, true] },
    "at its last chunk" => ->(data) { ["Transfer-Encoding: chunked", "#{CHUNK.call(data)}0\r\n\r\n", true] },
    "with its gzip data" => ->(data) { ["Content-Encoding: gzip", Zlib.gzip(data), true] },
    "with its deflate data" => ->(data) { ["Content-Encoding: deflate", Zlib.deflate(data), true] },
    "short of its length" => ->(data) { ["Content-Length: #{data.bytesize}", HALF.call(data), false] },
    "between two chunks" => ->(data) { ["Transfer-Encoding: chunked", CHUNK.call(data), false] },
    "inside a chunk" => ->(data) { ["Transfer-Encoding: chunked", HALF.call(CHUNK.call(data)), false] },
    "inside its gzip data" => ->(data) { ["Content-Encoding: gzip", HALF.call(Zlib.gzip(data)), false] },
    "inside its deflate data" => ->(data) { ["Content-Encoding: deflate", HALF.call(Zlib.deflate(data)), false] },
  }.freeze

  KINDS.each do |kind, (ctype, text, response, body)|
    ENDS.each do |form, ending|
      define_method("test_#{kind} that ends #{form}".tr(" ", "_")) do
        more, sent, whole = ending.call(text)
        port = ProjectNameTransferTest.listen("127.0.0.1") do |sock|
          ProjectNameTransferTest.request(sock)
          sock.write("HTTP/1.1 200 OK\r\nContent-Type: #{ctype}\r\n#{more}\r\nConnection: close\r\n\r\n", sent)
          sock.close
        end
        base = "http://127.0.0.1:#{port}"
        client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({
          "base" => base, "auth" => { "active" => false },
          "feature" => { "retry" => { "active" => false }, "cache" => { "active" => false } } }))
        utility = client.get_utility
        # Only an SDK with an operation that answers a text carries its reader.
        skip "no declared text in this SDK" if response["kind"] == "raw" && (utility.codec || {})["raw"].nil?
        ctx = utility.make_context.call({ "opname" => "load", "client" => client, "utility" => utility },
          client.get_root_ctx)
        ctx.point = { "response" => response }
        ctx.spec = ProjectNameSpec.new({ "base" => base, "path" => "a", "method" => "GET", "headers" => {}, "step" => "s" })
        utility.make_request.call(ctx)
        utility.make_response.call(ctx)
        assert_equal [whole, whole], [ctx.result.ok, ctx.result.err.nil?], ctx.result.err.to_s
        if whole
          assert_equal body, ctx.result.body
        else
          res = client.direct({ "path" => "a" })
          assert_equal [false, false], [res["ok"], res["err"].nil?]
        end
      end
    end
  end

  # A text whose body raises in the middle, as a supplied transport's may.
  def test_a_text_whose_read_fails_is_a_failed_read_or_a_cancelled_call
    [["response_body_read", false], ["request_aborted", true]].each do |code, cancel|
      cancelled = false
      cut = IOError.new("the connection is gone")
      body = Enumerator.new do |out|
        out << "data: "
        cancelled = cancel
        raise cut
      end
      client = ProjectNameSDK.test(nil, nil)
      ctx = client.get_utility.make_context.call({ "opname" => "load", "client" => client,
        "utility" => client.get_utility, "ctrl" => { "signal" => -> { cancelled } } }, client.get_root_ctx)
      err = ProjectNameUtilities.read_text(ctx, ProjectNameResponse.new({ "status" => 200, "headers" => {}, "body" => body }))
      assert_equal [code, cancel ? nil : cut], [err.code, err.cause]
    end
  end
end


# A server that answers with an event stream where the model gives JSON: its
# text is the record.
class ProjectNameEventStreamTest < Minitest::Test
  TEXT = "event: ping\ndata: {\"id\": \"\u00e91\"}\n\ndata: [DONE]\n\n"
  EVENTS = "text/event-stream"

  # Yields the base URL of a server that answers each request so.
  def self.serving(status, ctype, text)
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        sock = server.accept
        _, _, headers = ProjectNameTransferTest.request(sock)
        ProjectNameTransferTest.body(sock, headers)
        ProjectNameTransferTest.http_answer(sock, status, { "content-type" => ctype }, text)
        sock.close
      end
    end
    yield "http://127.0.0.1:#{server.addr[1]}"
  ensure
    thread&.kill
    server&.close
  end

  def client(options)
    ProjectNameSDK.new(ProjectNameTestRunner.at_path(
                         { "base" => "http://h", "auth" => { "active" => false } }.merge(options)
                       ))
  end

  def ran(opname, status, ctype, text, options = {})
    sdk = client(options)
    utility = sdk.get_utility
    ctx = utility.make_context.call({ "opname" => opname, "client" => sdk, "utility" => utility }, sdk.get_root_ctx)
    ctx.point = { "response" => { "kind" => "json", "media" => "application/json" },
                  "transform" => { "res" => "`body.item`" } }
    self.class.serving(status, ctype, text) do |base|
      ctx.spec = ProjectNameSpec.new({ "base" => base, "path" => "thing", "method" => "POST",
                                       "headers" => {}, "step" => "s" })
      [utility.make_request, utility.make_response, utility.make_result].each do |step|
        _, err = step.call(ctx)
        assert_nil err
      end
    end
    ctx
  end

  def test_its_text_is_the_record_which_no_response_transform_reads
    %w[load create update patch remove].each do |opname|
      result = ran(opname, 200, EVENTS, TEXT).result
      assert_nil result.err
      assert_equal [true, TEXT, { "$body" => TEXT }], [result.ok, result.text, result.resdata]
    end
  end

  def test_its_type_counts_in_any_case_and_with_parameters
    ["#{EVENTS}; charset=utf-8", "TEXT/Event-Stream", "#{EVENTS};x=y"].each do |ctype|
      assert_equal({ "$body" => TEXT }, ran("create", 200, ctype, TEXT).result.resdata)
    end
  end

  def test_an_empty_one_is_an_empty_text_and_a_204_has_none
    result = ran("load", 200, EVENTS, "").result
    assert_equal [true, { "$body" => "" }], [result.ok, result.resdata]
    result = ran("load", 204, EVENTS, "").result
    assert_equal [true, nil], [result.ok, result.resdata]
  end

  # A server may send plain JSON under this type, which has always given its record.
  def test_a_body_that_is_one_json_value_is_its_record_not_a_text
    assert_equal({ "id" => "e1" }, ran("load", 200, EVENTS, '{"item": {"id": "e1"}}').result.resdata)
  end

  def test_a_list_another_type_and_a_failed_status_keep_their_errors
    [["list", 200, EVENTS, "response_content_type"], ["load", 200, "text/html", "response_content_type"],
     ["load", 200, "text/plain", "response_content_type"],
     ["load", 401, EVENTS, "request_status"]].each do |opname, status, ctype, code|
      result = ran(opname, status, ctype, TEXT).result
      assert_equal [false, code], [result.ok, result.err.code]
      assert_includes result.err.message, "body: event: ping"
    end
  end

  def test_it_is_held_to_limit_buffer
    options = { "limit" => { "buffer" => 64 } }
    assert_equal({ "$body" => "x" * 64 }, ran("load", 200, EVENTS, "x" * 64, options).result.resdata)
    assert_equal "response_too_large", ran("load", 200, EVENTS, "x" * 65, options).result.err&.code
  end

  # A server that sends one byte past the bound, or a longer length alone, then
  # waits for the client to go; it answers whether the client went.
  def left?(more, sent)
    server = TCPServer.new("127.0.0.1", 0)
    waiting = Thread.new do
      sock = server.accept
      _, _, headers = ProjectNameTransferTest.request(sock)
      ProjectNameTransferTest.body(sock, headers)
      sock.write("HTTP/1.1 200 X\r\ncontent-type: #{EVENTS}\r\n#{more}\r\n#{sent}")
      gone = !IO.select([sock], nil, nil, 5).nil?
      sock.close
      gone
    end
    yield "http://127.0.0.1:#{server.addr[1]}"
    waiting.value
  ensure
    server&.close
  end

  def test_one_past_limit_buffer_is_refused_before_it_ends
    packed = Zlib.gzip("x" * 65)
    { "x" * 65 => "", "41\r\n#{"x" * 65}\r\n" => "transfer-encoding: chunked\r\n",
      "" => "content-length: 65\r\n",
      packed => "content-encoding: gzip\r\ncontent-length: #{packed.bytesize + 1}\r\n" }.each do |sent, more|
      err = nil
      went = left?(more, sent) do |base|
        sdk = client({ "limit" => { "buffer" => 64 } })
        utility = sdk.get_utility
        ctx = utility.make_context.call({ "opname" => "load", "client" => sdk, "utility" => utility }, sdk.get_root_ctx)
        ctx.point = { "response" => { "kind" => "json" } }
        ctx.spec = ProjectNameSpec.new({ "base" => base, "path" => "thing", "method" => "GET", "headers" => {}, "step" => "s" })
        [utility.make_request, utility.make_response].each { |step| step.call(ctx) }
        err = ctx.result.err
      end
      assert_equal ["response_too_large", true], [err&.code, went], more
    end
  end

  def test_a_cleaned_copy_masks_a_secret_in_it_and_calls_it_no_file
    secret = "PIPELINE-STREAM-a1b2c3d4e5f6"
    ctx = ran("load", 200, EVENTS, "data: #{secret}\n\n",
      { "clean" => { "values" => [secret], "mask" => "[redacted]" } })
    assert_equal({ "$body" => "data: [redacted]\n\n" }, ctx.utility.clean.call(ctx, ctx.result.body))
  end

  def test_direct_answers_its_text_as_the_data
    direct = lambda do |status, ctype, text|
      self.class.serving(status, ctype, text) do |base|
        client({ "base" => base }).direct({ "method" => "POST", "path" => "thing", "body" => { "stream" => true } })
      end
    end
    [TEXT, ""].each do |text|
      res = direct.call(200, "#{EVENTS}; charset=utf-8", text)
      assert_equal [true, text, text.b, nil], [res["ok"], res["data"], res["text"].b, res["err"]]
    end
    assert_equal({ "id" => "e1" }, direct.call(200, EVENTS, '{"id": "e1"}')["data"])
    [[200, "text/html", "response_content_type"], [401, EVENTS, "request_status"]].each do |status, ctype, code|
      res = direct.call(status, ctype, TEXT)
      assert_equal [false, code, status], [res["ok"], res["err"].code, res["err"].status]
    end
  end

  def test_a_failed_graphql_request_gives_the_code_of_the_kind_its_server_names
    [[{ "type" => "NOT_FOUND", "message" => "No such thing" }, "request_notfound", true],
     [{ "extensions" => { "code" => "THROTTLED" }, "message" => "Too fast" }, "request_ratelimit", false],
     [{ "message" => "No kind" }, "request_graphql", false]].each do |first, code, missing|
      answer = JSON.generate({ "data" => nil, "errors" => [first] })
      res = self.class.serving(200, "application/json", answer) do |base|
        client({ "base" => base }).graphql("query { a }")
      end
      err = res["err"]
      assert_equal [false, code, 200, missing, "ProjectNameSDK: graphql: #{first['message']}"],
        [res["ok"], err.code, err.status, err.not_found?, err.message]
    end
  end
end


# A file transfer at the fetcher: other origins (a capability URL, uploads,
# bodies sent again) and the connect and idle limits, against local
# listeners. A request that is not a transfer keeps the rule it had.
class ProjectNameTransferTest < Minitest::Test
  SECRET = "XFER-SECRET-a1s2d3f4"
  CAPABILITY = "CAPSIG-z9x8c7v6"
  # Seconds a stalled answer holds its connection, past every limit put
  # against it; nothing waits for it.
  STALL = 10

  @@arrivals = []
  @@bases = nil

  def self.http_answer(sock, status, headers, body)
    sock.write("HTTP/1.1 #{status} X\r\n" + headers.map { |k, v| "#{k}: #{v}\r\n" }.join +
      "connection: close\r\n\r\n" + body.to_s)
  end

  def self.request(sock)
    method, path = sock.gets("\r\n").to_s.split(" ")
    headers = {}
    while (line = sock.gets("\r\n")) && line != "\r\n"
      k, v = line.split(":", 2)
      headers[k.strip.downcase] = v.to_s.strip
    end
    [method, path.to_s, headers]
  end

  def self.body(sock, headers)
    length = headers["content-length"].to_i
    length > 0 ? sock.read(length).to_s : ""
  end

  def self.listen(host, &serve)
    server = TCPServer.new(host, 0)
    Thread.new do
      loop do
        sock = server.accept
        Thread.new(sock) do |s|
          begin
            serve.call(s)
          rescue StandardError
            nil
          end
        end
      end
    end
    server.addr[1]
  end

  # Two origins and a listener of limits, started once.
  def self.bases
    return @@bases unless @@bases.nil?
    other = listen("127.0.0.1") do |sock|
      method, path, headers = request(sock)
      data = body(sock, headers)
      @@arrivals << { "where" => "other", "method" => method, "path" => path, "headers" => headers, "body" => data }
      out = method == "GET" ? "BYTES" : "{}"
      http_answer(sock, 200, { "content-type" => "application/octet-stream", "content-length" => out.bytesize }, out)
      sock.close
    end
    otherbase = "http://localhost:#{other}"
    api = listen("127.0.0.1") do |sock|
      method, path, headers = request(sock)
      data = body(sock, headers)
      @@arrivals << { "where" => "api", "method" => method, "path" => path, "headers" => headers, "body" => data }
      route = {
        "/dl-out" => [302, "#{otherbase}/file?sig=#{CAPABILITY}&x=1"],
        "/dl-in" => [302, "/file"],
        "/up-out" => [307, "#{otherbase}/up"],
        "/up-in" => [307, "/up-landed"],
      }[path.split("?")[0]]
      if route.nil?
        out = method == "GET" ? "BYTES" : "{}"
        http_answer(sock, 200, { "content-type" => "application/octet-stream", "content-length" => out.bytesize }, out)
      else
        http_answer(sock, route[0], { "location" => route[1], "content-length" => 0 }, "")
      end
      sock.close
    end
    stall = lambda do |sock|
      sleep STALL
      sock.close
    end
    limits = listen("127.0.0.1") do |sock|
      _, path, headers = request(sock)
      case path
      when "/silent"
        stall.call(sock)
      when "/stall-headers"
        sock.write("HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: 100\r\n\r\n")
        stall.call(sock)
      when "/stall-body"
        sock.write("HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: 100\r\n\r\nabc")
        stall.call(sock)
      when "/stall-upload"
        stall.call(sock)
      when "/trickle"
        body(sock, headers)
        sock.write("HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: 8\r\n\r\n")
        8.times do
          sleep 0.08
          sock.write("x")
        end
        sock.close
      end
    end
    @@bases = { "api" => "http://127.0.0.1:#{api}", "other" => otherbase, "limits" => "http://127.0.0.1:#{limits}" }
  end

  def setup
    @@arrivals.clear
  end

  def ctx_for(binary = {}, extra = {})
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://127.0.0.1:1", "auth" => { "active" => false },
      "clean" => { "values" => [SECRET] }, "feature" => { "binary" => binary } }.merge(extra)))
    utility = client.get_utility
    ctx = utility.make_context.call({ "opname" => "load", "client" => client, "utility" => utility },
      client.get_root_ctx)
    [ctx, utility]
  end

  def fetchdef(method, transfer, body = nil, reopen = nil)
    defn = { "method" => method, "headers" => { "authorization" => "Bearer #{SECRET}" } }
    defn["transfer"] = transfer unless transfer.nil?
    defn["body"] = body unless body.nil?
    defn["reopen"] = reopen unless reopen.nil?
    defn
  end

  def read_all(res)
    return res["body"].to_s unless res["stream"]
    out = +""
    res["stream"].each { |chunk| out << chunk }
    out
  end

  def refused(res, err)
    assert_nil res
    assert_kind_of ProjectNameError, err
    err
  end

  def where
    @@arrivals.map { |a| a["where"] }
  end

  def test_o1_a_download_follows_to_another_origin_bare_and_masks_the_capability
    ctx, utility = ctx_for
    res, err = utility.fetcher.call(ctx, self.class.bases["api"] + "/dl-out", fetchdef("GET", { "direction" => "read" }))
    assert_nil err
    assert_equal 200, res["status"]
    assert_equal "BYTES", read_all(res)
    assert_equal ["api", "other"], where
    refute_includes JSON.generate(@@arrivals[1]["headers"]), SECRET
    refute_includes utility.clean.call(ctx, "at #{self.class.bases['other']}/file?sig=#{CAPABILITY}&x=1"), CAPABILITY
  end

  def test_o2_a_request_that_is_no_transfer_keeps_its_rule
    ctx, utility = ctx_for
    res, = utility.fetcher.call(ctx, self.class.bases["api"] + "/dl-out", fetchdef("GET", nil))
    assert_equal 200, res["status"]
    assert_includes utility.clean.call(ctx, "sig=#{CAPABILITY}"), CAPABILITY
    res, = utility.fetcher.call(ctx, self.class.bases["api"] + "/up-out", fetchdef("PUT", nil, "UP"))
    assert_equal 307, res["status"]
  end

  # With retry on, where this SDK carries it: it repeats no refusal.
  def test_o3_an_upload_never_follows_to_another_origin
    feature = ProjectNameConfig.shared_config["feature"] || {}
    retrying = feature.key?("retry") ? { "retry" => { "active" => true, "delay" => { "min" => 1 } } } : {}
    ctx, utility = ctx_for({}, { "feature" => retrying })
    [fetchdef("PUT", { "direction" => "write" }, "UP"),
      fetchdef("PUT", { "direction" => "write" }, StringIO.new("UP")),
      fetchdef("PUT", { "direction" => "read" }, "UP")].each do |defn|
      @@arrivals.clear
      err = refused(*utility.fetcher.call(ctx, self.class.bases["api"] + "/up-out", defn))
      assert_equal "binary_redirect_refused", err.code
      assert_includes err.message, "an upload never follows a redirect to another origin"
      assert_equal ["api"], where
    end
  end

  def test_o4_a_listed_host_takes_the_upload_bare
    ctx, utility = ctx_for({ "hosts" => ["localhost"] })
    res, err = utility.fetcher.call(ctx, self.class.bases["api"] + "/up-out", fetchdef("PUT", { "direction" => "write" }, "UP"))
    assert_nil err
    assert_equal 200, res["status"]
    assert_equal "UP", @@arrivals[1]["body"]
    refute_includes JSON.generate(@@arrivals[1]["headers"]), SECRET
  end

  def test_o5_a_stream_without_reopen_is_not_sent_again
    ctx, utility = ctx_for
    err = refused(*utility.fetcher.call(ctx, self.class.bases["api"] + "/up-in",
      fetchdef("PUT", { "direction" => "write" }, StringIO.new("UP"))))
    assert_includes err.message, "cannot be sent again"
    assert_equal 1, @@arrivals.length
  end

  def test_o6_a_stream_with_reopen_is_sent_again_from_it
    ctx, utility = ctx_for
    reopened = 0
    reopen = -> { reopened += 1; StringIO.new("UP") }
    res, err = utility.fetcher.call(ctx, self.class.bases["api"] + "/up-in",
      fetchdef("PUT", { "direction" => "write" }, StringIO.new("UP"), reopen))
    assert_nil err
    assert_equal 200, res["status"]
    assert_equal 1, reopened
    assert_equal ["UP", "UP"], @@arrivals.map { |a| a["body"] }
    assert_includes @@arrivals[1]["headers"]["authorization"].to_s, SECRET
  end

  # A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  def test_a_direct_request_goes_out_under_its_own_method
    methods = %w[HEAD OPTIONS PURGE]
    port = self.class.listen("127.0.0.1") do |sock|
      asked, = self.class.request(sock)
      self.class.http_answer(sock, 200, { "Content-Type" => "application/json", "Content-Length" => 11, "X-Asked" => asked },
        asked == "HEAD" ? "" : '{"id":"e1"}')
      sock.close
    end
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "base" => "http://127.0.0.1:#{port}", "auth" => { "active" => false }, "allow" => { "method" => methods },
      "feature" => { "retry" => { "active" => false }, "cache" => { "active" => false } } }))
    methods.each do |method|
      res = client.direct({ "path" => "a", "method" => method })
      assert_equal [true, 200, method], [res["ok"], res["status"], res["headers"]["x-asked"]]
      method == "HEAD" ? assert_nil(res["data"]) : assert_equal({ "id" => "e1" }, res["data"])
    end
    res = client.direct({ "path" => "a", "method" => "TRACE" })
    assert_equal [false, "spec_method_allow"], [res["ok"], res["err"].code]
    assert_includes res["err"].message, '"HEAD,OPTIONS,PURGE"'
  end

  def test_o7_a_hosts_list_narrows_a_download
    ctx, utility = ctx_for({ "hosts" => ["cdn.example.com"] })
    err = refused(*utility.fetcher.call(ctx, self.class.bases["api"] + "/dl-out", fetchdef("GET", { "direction" => "read" })))
    assert_equal "binary_redirect_refused", err.code
    refute_includes err.message, CAPABILITY
    assert_equal ["api"], where
  end

  def test_o8_the_hop_rule
    ctx, = ctx_for
    hop = lambda do |from, to, way = "read", listed = []|
      c, = listed.empty? ? [ctx] : ctx_for({ "hosts" => listed })
      ProjectNameUtilities.hop_refusal(c, { "direction" => way }, {}, URI.parse(from), URI.parse(to))
    end
    assert_nil hop.call("https://a.test/x", "https://b.test/y")
    refute_nil hop.call("https://a.test/x", "http://b.test/y")
    refute_nil hop.call("https://a.test/x", "http://a.test/y")
    refute_nil hop.call("https://127.0.0.1/x", "http://localhost/y")
    refute_nil hop.call("http://a.test/x", "http://b.test/y")
    refute_nil hop.call("http://a.test/x", "ftp://a.test/y")
    assert_nil hop.call("http://127.0.0.1:1/x", "http://localhost:2/y")
    assert_nil hop.call("http://a.test/x", "http://b.test/y", "read", ["b.test"])
    refute_nil hop.call("https://a.test/x", "http://b.test/y", "read", ["b.test"])
    refute_nil hop.call("https://a.test/x", "https://b.test/y", "write")
  end

  def limited(binary, method, path, transfer, body = nil)
    ctx, utility = ctx_for(binary)
    utility.fetcher.call(ctx, self.class.bases["limits"] + path, fetchdef(method, transfer, body))
  end

  def assert_timeout(err, kind, ms)
    assert_kind_of ProjectNameError, err
    assert_equal "timeout", err.code
    assert_equal({ "kind" => kind, "ms" => ms }, err.timeout)
  end

  def test_l1_nothing_answers_within_connect
    res, err = limited({ "connect" => 60 }, "GET", "/silent", { "direction" => "read" })
    assert_nil res
    assert_timeout(err, "connect", 60)
  end

  def test_l2_l3_a_body_that_stops_fails_idle
    ["/stall-headers", "/stall-body"].each do |path|
      res, err = limited({ "idle" => 1000 }, "GET", path, { "direction" => "read" })
      assert_nil err
      assert_equal 200, res["status"]
      failed = begin
        read_all(res)
        nil
      rescue ProjectNameError => e
        e
      end
      assert_timeout(failed, "idle", 1000)
    end
  end

  # With retry off: another attempt would find the stream spent.
  def test_l4_an_upload_the_server_never_reads_fails_idle
    endless = Object.new
    def endless.read(n = 65536, _buf = nil)
      ("\0" * (n || 65536)).b
    end
    ctx, utility = ctx_for({}, { "feature" => { "binary" => { "idle" => 100 }, "retry" => { "active" => false } } })
    res, err = utility.fetcher.call(ctx, self.class.bases["limits"] + "/stall-upload",
      fetchdef("PUT", { "direction" => "write" }, endless))
    assert_nil res
    assert_timeout(err, "idle", 100)
  end

  # The limit is many times the gap, for a loaded machine.
  def test_l5_a_trickle_within_idle_arrives
    res, err = limited({ "idle" => 1500 }, "GET", "/trickle", { "direction" => "read" })
    assert_nil err
    assert_equal "xxxxxxxx", read_all(res)
  end

  def test_l6_a_record_request_is_not_timed_by_the_limits
    res, err = limited({ "connect" => 1, "idle" => 1 }, "GET", "/trickle", nil)
    assert_nil err
    assert_equal "xxxxxxxx", read_all(res)
  end

  def test_l7_the_timeout_feature_leaves_a_transfer_to_its_limits
    # Made by name, so the suite outlives a trim that drops the feature.
    feature = ProjectNameFeatures.make_feature("timeout")
    skip "this SDK was generated without the timeout feature" unless feature.get_name == "timeout"
    run = lambda do |binary, path, transfer|
      ctx, utility = ctx_for(binary)
      feature.init(ctx, { "active" => true, "ms" => 50 })
      ctx.utility.fetcher.call(ctx, self.class.bases["limits"] + path, fetchdef("GET", transfer))
    end
    res, err = run.call({ "idle" => 1500 }, "/trickle", { "direction" => "read" })
    assert_nil err
    assert_equal "xxxxxxxx", read_all(res)
    res, = run.call({ "idle" => 1000 }, "/stall-body", { "direction" => "read" })
    failed = begin
      read_all(res)
      nil
    rescue ProjectNameError => e
      e
    end
    assert_timeout(failed, "idle", 1000)
    _, err = run.call({ "connect" => 200 }, "/silent", { "direction" => "read" })
    assert_timeout(err, "connect", 200)
    _, err = run.call({}, "/silent", nil)
    assert_equal "timeout", err.code
    assert_nil err.timeout
  end
end
