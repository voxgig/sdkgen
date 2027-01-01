# ProjectName SDK feature test
#
# Behavioural tests for the enterprise features shipped with this SDK.
# Each block runs only when its feature is present (see has_feature?),
# driving the real generated feature class through an offline miniature of
# the operation pipeline - the same hook order and short-circuit rules as
# the generated entity operations - against a configurable mock transport.
# All timing goes through an injectable virtual clock, so the suite is
# fully deterministic.

require "minitest/autorun"
require "date"
require "json"
require "digest"
require "stringio"
require_relative "../ProjectName_sdk"
require_relative "runner"

module ProjectNameFeatureHarness
  # True when this SDK was generated with the named feature.
  def self.has_feature?(name)
    f = ProjectNameConfig.shared_config["feature"]
    f.is_a?(Hash) && !f[name].nil?
  end

  def self.default_method(opname)
    return "POST" if opname == "create"
    return "PATCH" if opname == "update" || opname == "patch"
    return "DELETE" if opname == "remove"
    "GET"
  end

  # Build a transport-shaped response hash the pipeline understands.
  def self.make_response(status, data = nil, headers = nil)
    h = {}
    (headers || {}).each { |k, v| h[k.to_s.downcase] = v }
    {
      "status" => status,
      "statusText" => status < 400 ? "OK" : "ERR",
      "body" => "not-used",
      "json" => -> { data },
      "headers" => h,
    }
  end

  # make_response as the SDK's own transport answers: the text it read, and
  # the values it parsed from it.
  def self.make_texted(text, headers = nil)
    data = JSON.parse(text)
    make_response(200, nil, headers).merge(
      "body" => text, "json" => ProjectNameUtilities::TextJson.new(text) { data }, "unreadable" => false)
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

  # A response whose body counts the times it is let go.
  def self.held(status, body)
    make_response(status, { "ok" => status < 400 }).merge("body" => body)
  end

  def self.default_server
    ->(_fctx, _fullurl, fetchdef) {
      method = (fetchdef["method"] || "GET").to_s.upcase
      if method == "GET"
        [make_response(200, { "ok" => true, "method" => method }), nil]
      else
        [make_response(200, { "ok" => true, "method" => method, "echo" => fetchdef["body"] }), nil]
      end
    }
  end

  # A recording transport: returns [server_lambda, calls_array]. The
  # optional reply block maps (n, fetchdef) -> [response, err] tuple.
  def self.recording_server(&reply)
    calls = []
    server = ->(_fctx, fullurl, fetchdef) {
      calls << { "url" => fullurl, "fetchdef" => fetchdef }
      if reply
        reply.call(calls.length, fetchdef)
      else
        [make_response(200, { "ok" => true, "n" => calls.length }), nil]
      end
    }
    [server, calls]
  end

  # A deterministic virtual clock: now() advances only when sleep(ms) is
  # called, so timing-based features can be asserted without real delays.
  class Clock
    attr_reader :time

    def initialize(start = 0)
      @time = start
    end

    def now
      clock = self
      -> { clock.time }
    end

    def sleeper
      clock = self
      ->(ms) { clock.advance(ms || 0) }
    end

    def advance(ms)
      @time += ms
    end
  end

  class FakeClient
    attr_accessor :features, :mode, :options

    def initialize(options)
      @features = []
      @mode = "test"
      @options = options
    end

    def options
      out = ProjectNameStruct.clone(@options)
      out.is_a?(Hash) ? out : {}
    end
  end

  class FakeEntity
    def initialize(name)
      @name = name
    end

    def get_name
      @name
    end
  end

  # A fake client wired with the given features (in init order) plus a mini
  # operation pipeline. `features` is a list of {"name"=>..,"options"=>..}.
  class Harness
    attr_reader :client, :utility, :rootctx

    def initialize(features, server: nil, base: "http://api.test", headers: {})
      @base = base
      @headers = headers

      @utility = ProjectNameUtility.new
      @utility.fetcher = server || ProjectNameFeatureHarness.default_server

      @client = FakeClient.new(ProjectNameTestRunner.at_path({ "base" => base, "headers" => headers, "feature" => {} }))

      @rootctx = @utility.make_context.call({
        "client" => @client,
        "utility" => @utility,
        "options" => @client.options,
      }, nil)

      # Instantiate + init the requested features (skipping any not present
      # in this SDK). Features self-gate on options["active"].
      features.each do |fspec|
        name = fspec["name"]
        next unless ProjectNameFeatureHarness.has_feature?(name)
        f = ProjectNameFeatures.make_feature(name)
        fopts = { "active" => true }.merge(fspec["options"] || {})
        @client.options["feature"][name] = fopts
        f.init(@rootctx, fopts)
        @client.features << f
      end

      @booted = false
    end

    def ready
      return if @booted
      @booted = true
      @utility.feature_hook.call(@rootctx, "PostConstruct")
    end

    # Registers a secret value with the SDK's own clean configuration, as
    # make_options registers a credential.
    def register_secret(value)
      @utility.clean_add.call(@rootctx, value) if clean_config
    end

    # The SDK's own clean configuration, installed as make_options does.
    def clean_config
      @rootctx.cleancfg ||=
        ProjectNameUtilities::CleanSupport.make_config(ProjectNameUtilities::CleanSupport.defaults)
    end

    def feature(name)
      @client.features.find { |f| f.get_name == name }
    end

    def track(ivar)
      @client.instance_variable_get(ivar)
    end

    # Run one operation through the mini pipeline (mirrors the generated
    # entity op fragment: hook, short-circuit, make*, hook, ...).
    def op(opname: "load", entity: "widget", method: nil, path: nil, point: nil, query: nil,
           headers: nil, body: nil, ctrl: nil, reqmatch: nil, reqdata: nil)
      method ||= ProjectNameFeatureHarness.default_method(opname)

      ctx = @utility.make_context.call({
        "opname" => opname,
        "entity" => FakeEntity.new(entity),
        "ctrl" => ctrl || {},
        "reqmatch" => reqmatch || {},
        "reqdata" => reqdata || {},
      }, @rootctx)
      ctx.point = point unless point.nil?

      fire(ctx, "PostConstructEntity")

      begin
        fire(ctx, "PrePoint")
        raise ctx.out["point"] if ctx.out["point"].is_a?(ProjectNameError)

        fire(ctx, "PreSpec")
        ctx.spec = ProjectNameSpec.new({
          "method" => method,
          "base" => @base,
          "path" => path || "/#{entity}",
          "params" => {},
          "headers" => @headers.merge(headers || {}),
          "query" => query || {},
          "body" => body,
          "step" => "start",
        })

        fire(ctx, "PreRequest")
        url = build_url(ctx.spec)
        ctx.spec.url = url

        body = ctx.spec.body
        fetchdef = {
          "url" => url,
          "method" => ctx.spec.method,
          "headers" => ctx.spec.headers,
          # Serialised, as make_fetch_def serialises a structured body.
          "body" => body.is_a?(Hash) || body.is_a?(Array) ? JSON.generate(body) : body,
        }
        ctx.out["fetchdef"] = fetchdef
        fetched, fetch_err = @utility.fetcher.call(ctx, url, fetchdef)

        ctx.response = fetched.is_a?(Hash) ? ProjectNameResponse.new(fetched) : nil
        fire(ctx, "PreResponse")

        populate_result(ctx, fetched, fetch_err)
        fire(ctx, "PreResult")
        fire(ctx, "PreDone")

        if ctx.result && ctx.result.ok
          return { "ok" => true, "data" => ctx.result.resdata, "result" => ctx.result, "ctx" => ctx }
        end
        err = (ctx.result && ctx.result.err) || ctx.make_error("op_failed", "operation failed")
        raise err
      rescue ProjectNameError => err
        ctx.ctrl.err = err
        fire(ctx, "PreUnexpected")
        { "ok" => false, "error" => err, "result" => ctx.result, "ctx" => ctx }
      end
    end

    private

    def fire(ctx, name)
      @utility.feature_hook.call(ctx, name)
    end

    def build_url(spec)
      q = spec.query || {}
      keys = q.keys.select { |k| !q[k].nil? }.sort
      qs = keys.map { |k|
        "#{ProjectNameStruct.escurl(k.to_s)}=#{ProjectNameStruct.escurl(q[k].to_s)}"
      }.join("&")
      "#{spec.base}#{spec.path}#{qs.empty? ? '' : '?' + qs}"
    end

    def populate_result(ctx, fetched, fetch_err)
      result = ProjectNameResult.new({})
      ctx.result = result

      if fetch_err
        result.err = fetch_err
        return
      end
      if fetched.nil?
        result.err = ctx.make_error("op_no_response", "response: undefined")
        return
      end

      response = ctx.response
      result.status = response.status
      result.status_text = response.status_text
      headers = {}
      if response.headers.is_a?(Hash)
        response.headers.each { |k, v| headers[k.to_s.downcase] = v }
      end
      result.headers = headers
      result.body = response.json_func.call if response.json_func
      result.resdata = result.body

      if result.status >= 400
        result.err = ctx.make_error("request_status",
          "request: #{result.status}: #{result.status_text}")
      end
      result.ok = true if result.err.nil?
    end
  end
end


class FeatureTest < Minitest::Test
  H = ProjectNameFeatureHarness

  # What a feature that lists its records on the client keeps of them. The
  # default keeps a thousand.
  MAX_CASES = [[3, 2, { "max" => 2 }], [3, 0, { "max" => 0 }], [1001, 1000, {}]].freeze

  def harness(features, server: nil, base: "http://api.test", headers: {})
    H::Harness.new(features, server: server, base: base, headers: headers)
  end

  def fspec(name, options = nil)
    { "name" => name, "options" => options || {} }
  end

  def skip_unless_feature(name)
    skip "feature \"#{name}\" not present in this SDK" unless H.has_feature?(name)
  end


  def test_at_least_the_test_feature_is_present
    assert H.has_feature?("test")
  end


  # === netsim ===

  def test_netsim_fixed_latency_then_delegate
    skip_unless_feature("netsim")
    clock = H::Clock.new
    h = harness([fspec("netsim", "latency" => 250, "sleep" => clock.sleeper)])
    res = h.op(ctrl: { "explain" => {} })
    assert_equal true, res["ok"]
    assert_equal 250, clock.time
    assert_equal 1, h.track(:@_netsim)["calls"]
  end

  def test_netsim_ranged_latency_samples_within_range
    skip_unless_feature("netsim")
    clock = H::Clock.new
    h = harness([fspec("netsim",
      "latency" => { "min" => 100, "max" => 300 }, "seed" => 7, "sleep" => clock.sleeper)])
    h.op
    assert clock.time >= 100 && clock.time < 300, "latency in range, got #{clock.time}"
  end

  def test_netsim_equal_min_max_latency_is_exact
    skip_unless_feature("netsim")
    clock = H::Clock.new
    h = harness([fspec("netsim",
      "latency" => { "min" => 50, "max" => 50 }, "sleep" => clock.sleeper)])
    h.op
    assert_equal 50, clock.time
  end

  def test_netsim_fail_times_returns_a_retryable_status
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "failTimes" => 2, "failStatus" => 503)])
    assert_equal 503, h.op["result"].status
    assert_equal 503, h.op["result"].status
    assert_equal true, h.op["ok"]
  end

  def test_netsim_fail_every_fails_every_nth_call
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "failEvery" => 2)])
    assert_equal true, h.op["ok"]
    assert_equal false, h.op["ok"]
    assert_equal true, h.op["ok"]
  end

  def test_netsim_fail_rate_with_a_seed_is_deterministic
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "failRate" => 1, "seed" => 5)])
    assert_equal false, h.op["ok"]
  end

  def test_netsim_error_times_yields_a_connection_error
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "errorTimes" => 1)])
    assert_equal "netsim_conn", h.op["error"].code
  end

  def test_netsim_offline_fails_every_call
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "offline" => true)])
    assert_equal "netsim_offline", h.op["error"].code
  end

  def test_netsim_rate_limit_times_returns_429_and_retry_after
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "rateLimitTimes" => 1, "retryAfter" => 3)])
    res = h.op
    assert_equal 429, res["result"].status
    assert_equal "3", res["result"].headers["retry-after"]
  end

  def test_netsim_keeps_the_last_max_records
    skip_unless_feature("netsim")
    MAX_CASES.each do |records, kept, options|
      h = harness([fspec("netsim", { "errorTimes" => 1, "failTimes" => 2 }.merge(options))])
      records.times { h.op }
      track = h.track(:@_netsim)
      assert_equal [records, kept], [track["calls"], track["applied"].length]
      assert_equal [503] * [kept, 1].min, track["applied"].first(1).map { |r| r["failStatus"] }
    end
  end

  def test_netsim_inactive_does_not_wrap
    skip_unless_feature("netsim")
    h = harness([fspec("netsim", "active" => false)])
    assert_equal true, h.op["ok"]
    assert_nil h.track(:@_netsim)
  end

  # The body faults of netsim and of the test feature's net block, one
  # implementation behind both: each fetcher is driven on its own answers.
  def body_fault_fetchers(net, status: 200, body: :split)
    inner = lambda do |_c, _u, _d|
      stream = body == :split ? ["abcde", "fghij"] : body
      [H.make_response(status).merge("body" => nil, "stream" => stream), nil]
    end
    out = []
    if H.has_feature?("netsim")
      h = harness([fspec("netsim", net)], server: inner)
      out << ["netsim", h.rootctx, h.utility.fetcher]
    end
    out << ["test", harness([]).rootctx, ProjectNameTestFeature.new.make_netsim(net, inner)]
    out
  end

  MOVING = { "transfer" => { "slot" => "", "direction" => "read" } }.freeze

  def drained(res)
    got = +""
    begin
      res["stream"].each { |chunk| got << chunk }
    rescue ProjectNameError => e
      return [got, e.code]
    end
    [got, nil]
  end

  def test_netsim_body_cut_fails_the_body_once_after_its_bytes
    body_fault_fetchers({ "body" => { "cut" => { "after" => 4, "times" => 1 } } }).each do |name, ctx, f|
      res, = f.call(ctx, "u", MOVING)
      assert_equal 200, res["status"], name
      assert_equal ["abcd", "netsim_cut"], drained(res), name
      assert_equal ["abcdefghij", nil], drained(f.call(ctx, "u", MOVING)[0]), name
    end
  end

  def test_netsim_body_corrupt_flips_its_byte_times_answers
    flipped = "abcdef" + ("g".ord ^ 0xff).chr.b + "hij"
    body_fault_fetchers({ "body" => { "corrupt" => { "at" => 6, "times" => 2 } } }).each do |name, ctx, f|
      2.times { assert_equal [flipped, nil], drained(f.call(ctx, "u", MOVING)[0]), name }
      assert_equal ["abcdefghij", nil], drained(f.call(ctx, "u", MOVING)[0]), name
    end
  end

  def test_netsim_body_stall_waits_through_the_injected_sleep
    slept = []
    net = { "sleep" => ->(ms) { slept << ms }, "body" => { "stall" => { "after" => 3, "ms" => 250 } } }
    body_fault_fetchers(net).each do |name, ctx, f|
      slept.clear
      assert_equal ["abcdefghij", nil], drained(f.call(ctx, "u", MOVING)[0]), name
      assert_equal [250], slept, name
    end
  end

  def test_netsim_body_fault_leaves_an_error_and_an_empty_answer_untouched
    net = { "body" => { "cut" => { "after" => 1 } } }
    body_fault_fetchers(net, status: 404).each do |name, ctx, f|
      assert_equal ["abcdefghij", nil], drained(f.call(ctx, "u", MOVING)[0]), name
    end
    body_fault_fetchers(net, body: nil).each do |name, ctx, f|
      res, = f.call(ctx, "u", MOVING)
      assert_nil res["stream"], name
      assert_nil res["body"], name
    end
  end

  def test_netsim_body_fault_touches_only_a_transfer_counted_fail_closed
    body_fault_fetchers({ "body" => { "cut" => { "after" => 2, "times" => -1 } } }).each do |name, ctx, f|
      assert_equal ["abcdefghij", nil], drained(f.call(ctx, "u", {})[0]), name
      assert_equal ["ab", "netsim_cut"], drained(f.call(ctx, "u", MOVING)[0]), name
      assert_equal ["abcdefghij", nil], drained(f.call(ctx, "u", MOVING)[0]), name
    end
  end


  # === retry ===

  def test_retry_retries_transient_failures_then_succeeds
    skip_unless_feature("retry")
    skip_unless_feature("netsim")
    clock = H::Clock.new
    h = harness([
      fspec("netsim", "failTimes" => 2, "failStatus" => 503),
      fspec("retry", "retries" => 3, "minDelay" => 10, "jitter" => false, "sleep" => clock.sleeper),
    ])
    assert_equal true, h.op["ok"]
    assert_equal 2, h.track(:@_retry)["attempts"]
  end

  def test_retry_gives_up_after_the_budget
    skip_unless_feature("retry")
    skip_unless_feature("netsim")
    clock = H::Clock.new
    h = harness([
      fspec("netsim", "failTimes" => 9, "failStatus" => 500),
      fspec("retry", "retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => clock.sleeper),
    ])
    assert_equal 500, h.op["result"].status
  end

  def test_retry_keeps_the_last_max_records
    skip_unless_feature("retry")
    MAX_CASES.each do |records, kept, options|
      clock = H::Clock.new
      server, = H.recording_server { |n, _fd| [H.make_response(n <= records ? 503 : 200, {}), nil] }
      h = harness([fspec("retry", { "retries" => records, "minDelay" => 1, "factor" => 1,
        "jitter" => false, "sleep" => clock.sleeper }.merge(options))], server: server)
      assert_equal true, h.op["ok"]
      track = h.track(:@_retry)
      assert_equal [records, kept], [track["attempts"], track["retries"].length]
      assert_equal [2] * [kept, 1].min, track["retries"].first(1).map { |r| r["attempt"] }
    end
  end

  def test_retry_does_not_retry_a_non_retryable_status
    skip_unless_feature("retry")
    server, calls = H.recording_server { |_n, _fd| [H.make_response(404), nil] }
    h = harness([fspec("retry", "retries" => 3, "minDelay" => 0, "jitter" => false)],
      server: server)
    h.op
    assert_equal 1, calls.length
  end

  def test_retry_retries_a_transport_error_tuple
    skip_unless_feature("retry")
    clock = H::Clock.new
    server, calls = H.recording_server { |n, _fd|
      n < 3 ? [nil, ProjectNameError.new("boom", code: "boom")] : [H.make_response(200, { "ok" => true }), nil]
    }
    h = harness([fspec("retry",
      "retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => clock.sleeper)],
      server: server)
    res = h.op
    assert_equal true, res["ok"]
    assert_equal 3, calls.length
  end

  def test_retry_exhausted_transport_error_surfaces
    skip_unless_feature("retry")
    clock = H::Clock.new
    server, calls = H.recording_server { |_n, _fd| [nil, ProjectNameError.new("boom", code: "boom")] }
    h = harness([fspec("retry",
      "retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => clock.sleeper)],
      server: server)
    res = h.op
    assert_equal false, res["ok"]
    assert_equal 3, calls.length
  end

  def test_retry_a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is
    skip_unless_feature("retry")
    once = [1, 0, 0]
    thrice = [3, 2, 3]
    { "fetch_getonly_block" => once, "fetch_tls" => once, "hmac_secret" => once, "request_aborted" => once,
      "request_body_encode" => once, "timeout" => thrice, "netsim_conn" => thrice, nil => thrice }.each do |code, want|
      clock = H::Clock.new
      server, calls = H.recording_server { |_n, _fd|
        [nil, code.nil? ? RuntimeError.new("no answer") : ProjectNameError.new("no answer", code: code)]
      }
      h = harness([fspec("retry",
        "retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => clock.sleeper)],
        server: server)
      _, err = h.utility.fetcher.call(h.rootctx, "http://api.test/w", { "method" => "GET", "headers" => {} })
      refute_nil err, code.inspect
      records = (h.track(:@_retry) || { "retries" => [] })["retries"]
      assert_equal want, [calls.length, records.length, clock.time], code.inspect
    end
  end

  def test_retry_a_fingerprint_that_is_none_is_refused_once
    skip_unless_feature("retry")
    clock = H::Clock.new
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "base" => "https://127.0.0.1:1", "auth" => { "active" => false }, "tls" => { "fingerprint" => "none" },
      "feature" => { "retry" => { "active" => true, "sleep" => clock.sleeper } } }))
    res = client.direct({ "path" => "/w" })
    assert_equal ["fetch_tls", 0], [res["err"].code, clock.time]
  end

  def test_retry_honours_a_server_retry_after
    skip_unless_feature("retry")
    skip_unless_feature("netsim")
    clock = H::Clock.new
    h = harness([
      fspec("netsim", "rateLimitTimes" => 1, "retryAfter" => 2),
      fspec("retry", "retries" => 2, "minDelay" => 10, "maxDelay" => 60000,
        "jitter" => false, "sleep" => clock.sleeper),
    ])
    assert_equal true, h.op["ok"]
    assert_equal 2000, clock.time
  end

  def test_retry_inactive_does_not_wrap
    skip_unless_feature("retry")
    server, calls = H.recording_server { |_n, _fd| [H.make_response(503), nil] }
    h = harness([fspec("retry", "active" => false)], server: server)
    h.op
    assert_equal 1, calls.length
  end

  def test_retry_an_answer_it_tries_again_after_is_let_go_once
    skip_unless_feature("retry")
    clock = H::Clock.new
    bodies = []
    server, _calls = H.recording_server { |n, _fd|
      bodies << H::LetGo.new
      [H.held(n < 3 ? 503 : 200, bodies.last), nil]
    }
    h = harness([fspec("retry", "retries" => 3, "minDelay" => 1, "jitter" => false,
      "sleep" => clock.sleeper)], server: server)
    assert_equal true, h.op["ok"]
    released = bodies.map(&:released)
    assert_equal [1, 1, 0], released, "the answers were let go #{released} time(s)"
  end

  def test_retry_an_answer_a_spent_stream_is_not_sent_again_for_is_let_go_once
    skip_unless_feature("retry")
    body = H::LetGo.new
    fetch, _calls = retrying("retries" => 3) { |_n, _fd| [H.held(503, body), nil] }
    err = fetch.call({ "method" => "PUT", "headers" => {}, "body" => StringIO.new("B") })
    assert_equal "binary_source_spent", err.code
    assert_equal 1, body.released, "the answer was let go #{body.released} time(s)"
  end

  def test_retry_an_answer_in_hand_as_the_wait_is_aborted_is_let_go_once
    skip_unless_feature("retry")
    body = H::LetGo.new
    stopped = false
    server, _calls = H.recording_server { |_n, _fd| [H.held(503, body), nil] }
    h = harness([fspec("retry", "retries" => 3, "minDelay" => 1, "jitter" => false,
      "sleep" => ->(_ms) { stopped = true })], server: server)
    res, err = h.utility.fetcher.call(h.rootctx, "http://api.test/x",
      { "method" => "GET", "headers" => {}, "signal" => -> { stopped } })
    assert_nil res
    assert_equal "request_aborted", err.code
    assert_equal 1, body.released, "the answer was let go #{body.released} time(s)"
  end


  # === timeout ===

  def test_timeout_expires_a_slow_request
    skip_unless_feature("timeout")
    clock = H::Clock.new
    sleeper = clock.sleeper
    server = ->(_fctx, _u, _fd) {
      sleeper.call(80)
      [H.make_response(200, { "ok" => true }), nil]
    }
    h = harness([fspec("timeout", "ms" => 10, "now" => clock.now)], server: server)
    res = h.op
    assert_equal "timeout", res["error"].code
    assert_equal 1, h.track(:@_timeout)["count"]
  end

  def test_timeout_passes_a_fast_request_through
    skip_unless_feature("timeout")
    clock = H::Clock.new
    h = harness([fspec("timeout", "ms" => 1000, "now" => clock.now)])
    assert_equal true, h.op["ok"]
  end

  def test_timeout_ms_zero_disables_the_timeout
    skip_unless_feature("timeout")
    h = harness([fspec("timeout", "ms" => 0)])
    assert_equal true, h.op["ok"]
  end

  def test_timeout_interrupts_a_hanging_transport
    skip_unless_feature("timeout")
    server = ->(_fctx, _u, _fd) {
      sleep(0.05)
      [H.make_response(200, { "ok" => true }), nil]
    }
    h = harness([fspec("timeout", "ms" => 10)], server: server)
    assert_equal "timeout", h.op["error"].code
  end

  # The interrupt is no StandardError, and the attempt was sent all the same.
  def test_timeout_an_interrupted_attempt_is_charged_to_its_operation
    skip_unless_feature("timeout")
    skip_unless_feature("cost")
    server = ->(_fctx, _u, _fd) { sleep(5) }
    h = harness([fspec("cost", "unit" => 1), fspec("timeout", "ms" => 10)], server: server)
    assert_equal "timeout", h.op["error"].code
    cost = h.track(:@_cost)
    assert_equal({ "widget.load" => { "calls" => 1, "amount" => 1 } }, cost["ops"])
    assert_equal [1, 1, 1], cost["total"].values_at("calls", "attempts", "amount")

    # No hook ends a direct call: its attempt is charged as it goes.
    direct = h.utility.make_context.call({ "opname" => "direct", "ctrl" => {} }, h.rootctx)
    _res, err = h.utility.fetcher.call(direct, "http://api.test/x", { "method" => "GET", "headers" => {} })
    assert_equal "timeout", err.code
    assert_equal({ "calls" => 1, "amount" => 1 }, cost["ops"]["_.direct"])
  end

  # What an answer said of its price stands: the attempt after it, cut off,
  # adds its estimate and names no source.
  def test_timeout_an_interrupted_attempt_names_no_source_over_an_answer
    %w[timeout cost retry].each { |name| skip_unless_feature(name) }
    sent = 0
    server = ->(_fctx, _u, _fd) {
      sleep(5) if 1 < (sent += 1)
      [H.make_response(503, {}, { "x-cost" => "2" }), nil]
    }
    h = harness([
      fspec("cost", "unit" => 5, "header" => "x-cost", "perUnit" => 1),
      fspec("timeout", "ms" => 50),
      fspec("retry", "retries" => 1, "minDelay" => 1),
    ], server: server)
    assert_equal "timeout", h.op["error"].code
    assert_equal [2, 7, "header"], h.track(:@_cost)["last"].values_at("attempts", "amount", "source")
  end

  def test_timeout_a_deadline_ends_the_retry_beneath_it
    %w[timeout retry].each { |name| skip_unless_feature(name) }
    asked = 0
    server = ->(_fctx, _u, _fd) {
      asked += 1
      sleep(5)
      [nil, "the request was ended"]
    }
    h = harness([fspec("retry", "minDelay" => 1), fspec("timeout", "ms" => 30)], server: server)
    assert_equal "timeout", h.op["error"].code
    assert_equal 1, asked, "requests"
  end

  def test_timeout_inactive_does_not_wrap
    skip_unless_feature("timeout")
    h = harness([fspec("timeout", "active" => false)])
    assert_equal true, h.op["ok"]
  end

  def test_timeout_an_answer_that_comes_after_the_deadline_is_let_go_once
    skip_unless_feature("timeout")
    clock = H::Clock.new
    body = H::LetGo.new
    server = ->(_fctx, _u, _fd) {
      clock.advance(80)
      [H.held(200, body), nil]
    }
    h = harness([fspec("timeout", "ms" => 10, "now" => clock.now)], server: server)
    assert_equal "timeout", h.op["error"].code
    assert_equal 1, body.released, "the late answer was let go #{body.released} time(s)"
  end


  # === ratelimit ===

  def test_ratelimit_throttles_once_the_burst_is_spent
    skip_unless_feature("ratelimit")
    clock = H::Clock.new
    h = harness([fspec("ratelimit",
      "rate" => 1, "burst" => 2, "now" => clock.now, "sleep" => clock.sleeper)])
    h.op
    h.op
    h.op
    assert_equal 1, h.track(:@_ratelimit)["throttled"]
    assert clock.time > 0
  end

  def test_ratelimit_burst_defaults_to_rate_and_refills_over_time
    skip_unless_feature("ratelimit")
    clock = H::Clock.new
    h = harness([fspec("ratelimit",
      "rate" => 2, "now" => clock.now, "sleep" => clock.sleeper)])
    h.op
    h.op
    clock.advance(1000) # refill
    h.op
    track = h.track(:@_ratelimit)
    assert_equal 0, track.nil? ? 0 : track["throttled"]
  end

  def test_ratelimit_inactive_does_not_wrap
    skip_unless_feature("ratelimit")
    h = harness([fspec("ratelimit", "active" => false)])
    assert_equal true, h.op["ok"]
    assert_nil h.track(:@_ratelimit)
  end


  # === cache ===

  def test_cache_serves_a_repeated_read_from_cache
    skip_unless_feature("cache")
    server, calls = H.recording_server
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    a = h.op(path: "/w/1")
    b = h.op(path: "/w/1")
    assert_equal 1, calls.length
    assert_equal a["data"], b["data"]
    assert_equal 1, h.track(:@_cache)["hit"]
  end

  def test_cache_does_not_cache_non_get
    skip_unless_feature("cache")
    server, calls = H.recording_server
    h = harness([fspec("cache")], server: server)
    h.op(opname: "create", path: "/w")
    h.op(opname: "create", path: "/w")
    assert_equal 2, calls.length
  end

  def test_cache_does_not_cache_a_non_2xx
    skip_unless_feature("cache")
    server, calls = H.recording_server { |_n, _fd| [H.make_response(500), nil] }
    h = harness([fspec("cache")], server: server)
    h.op(path: "/w")
    h.op(path: "/w")
    assert_equal 2, calls.length
    assert_equal 2, h.track(:@_cache)["bypass"]
  end

  def test_cache_does_not_cache_an_answer_that_says_to_ask_again
    skip_unless_feature("cache")
    server, = H.recording_server do |n, _fd|
      [H.make_response(202, { "n" => n }, n == 2 ? {} : { "Retry-After" => "1" }), nil]
    end
    h = harness([fspec("cache")], server: server)
    assert_equal [1, 2, 2], Array.new(3) { h.op(path: "/w")["data"]["n"] }
    assert_equal({ "hit" => 1, "miss" => 1, "bypass" => 1 }, h.track(:@_cache))
  end

  def test_cache_asks_each_time_for_the_answer_of_a_point_that_hands_out_a_link_to_a_file
    skip_unless_feature("cache")
    server, calls = H.recording_server do |n, _fd|
      [H.make_texted(%({"url":"https://files.example.test/e1?sig=#{n}"})), nil]
    end
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    load = ->(point) { h.op(path: "/episode/e1/audio-link", point: point)["data"]["url"] }

    linked = { "links" => [{ "url" => "url", "slot" => "audio", "dir" => "read" }] }
    assert_equal "https://files.example.test/e1?sig=1", load.call(linked)
    assert_equal "https://files.example.test/e1?sig=2", load.call(linked)
    assert_equal({ "hit" => 0, "miss" => 0, "bypass" => 2 }, h.track(:@_cache))
    assert_empty h.feature("cache").instance_variable_get(:@store)

    # Another point's answer is stored as before.
    assert_equal load.call({}), load.call({})
    assert_equal 3, calls.length
  end

  def test_cache_each_answer_has_a_body_of_its_own
    skip_unless_feature("cache")
    text = '{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null,"empty":[],"bare":{}}'
    server, calls = H.recording_server { |_n, _fd| [H.make_texted(text.dup), nil] }
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    want = JSON.parse(text)
    miss = h.op(path: "/w/1")
    hit = h.op(path: "/w/1")
    [miss, hit].each do |answer|
      seen = answer["data"]
      assert_equal want.inspect, seen.inspect
      seen["list"][1]["deep"] = "changed"
      seen["id"] << " changed"
      answer["ctx"].response.body << " changed"
      assert_equal want, h.op(path: "/w/1")["data"], "a change to one answer reached a later one"
    end
    assert_equal 1, calls.length
    assert_equal text, h.op(path: "/w/1")["ctx"].response.body
    h.feature("cache").instance_variable_get(:@store).each_value do |entry|
      assert_nil entry["snapshot"]["data"], "the entry holds a parsed body beside the text"
      assert_equal text.bytesize, entry["size"]
    end
  end

  def test_cache_a_byte_order_mark_stays_in_the_text_alone
    skip_unless_feature("cache")
    text = "\uFEFF{\"id\":\"w1\"}"
    server, calls = H.recording_server { |_n, _fd| [H.make_texted('{"id":"w1"}').merge("body" => text.dup), nil] }
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    2.times do
      res = h.op(path: "/w/1")
      assert_equal({ "id" => "w1" }, res["data"])
      assert_equal text, res["ctx"].response.body
    end
    assert_equal 1, calls.length
    entries = h.feature("cache").instance_variable_get(:@store).values
    assert_equal [text.bytesize], entries.map { |entry| entry["size"] }
  end

  # Read from its text, the date would be a string.
  def test_cache_values_come_back_as_the_transport_gave_them
    skip_unless_feature("cache")
    made = -> { { "id" => +"w1", "seen" => Date.new(2020, 1, 2), "list" => [1, { "deep" => true }] } }
    ["not-used", '{"id":"w1","seen":"2020-01-02","list":[1,{"deep":true}]}'].each do |text|
      seed = made.call
      server, calls = H.recording_server { |_n, _fd| [H.make_response(200, seed).merge("body" => text), nil] }
      h = harness([fspec("cache", "ttl" => 10000)], server: server)
      2.times do
        seen = h.op(path: "/w/1")["data"]
        assert_equal made.call.inspect, seen.inspect
        seen["list"][1]["deep"] = "changed"
        seen["id"] << " changed"
        assert_equal made.call, seed, "a change reached the transport's own value"
      end
      seed["id"] << " theirs"
      assert_equal made.call.inspect, h.op(path: "/w/1")["data"].inspect
      assert_equal 1, calls.length
    end
  end

  def test_cache_keeps_what_a_wrapper_beneath_it_changed
    skip_unless_feature("cache")
    changes = {
      "in place" => ->(res) { res["json"].call["name"] = "ours" },
      "in place, by []" => ->(res) { res["json"][]["name"] = "ours" },
      "in place, as a block" => ->(res) { nil.then(&res["json"])["name"] = "ours" },
      "its own json" => ->(res) { res["json"] = -> { { "id" => "w1", "name" => "ours" } } },
      "in place, once read" => ->(res) {
        read = res["json"]
        res["json"] = -> { read.call.merge!("name" => "ours") }
      },
      "in its text and its json" => ->(res) {
        res["body"].sub!("theirs", "ours")
        res["json"] = -> { JSON.parse(res["body"]) }
      },
    }
    changes.each do |how, change|
      server, calls = H.recording_server do |_n, _fd|
        res = H.make_texted('{"id":"w1","name":"theirs"}')
        change.call(res)
        [res, nil]
      end
      h = harness([fspec("cache", "ttl" => 10000)], server: server)
      2.times { assert_equal({ "id" => "w1", "name" => "ours" }, h.op(path: "/w/1")["data"], how) }
      assert_equal 1, calls.length, how
    end
  end

  # No JSON, so that a reading of it shows.
  def test_cache_a_miss_takes_the_value_the_transport_read_and_reads_no_text
    skip_unless_feature("cache")
    value = { "id" => "w1" }
    server = lambda do |*_args|
      json = ProjectNameUtilities::TextJson.new("unread") { value }
      [H.make_response(200).merge("body" => "unread", "json" => json), nil]
    end
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    assert_same value, h.op(path: "/w/1")["data"]
    entries = h.feature("cache").instance_variable_get(:@store).values
    assert_equal [6], entries.map { |entry| entry["size"] }
  end

  def test_cache_hands_on_unread_what_it_will_not_store
    skip_unless_feature("cache")
    long = "x" * 99
    {
      "a text over the bound" => [H.make_texted("\"#{long}\""), 0],
      "no lifetime" => [H.make_texted('"x"', { "cache-control" => "no-store" }), 0],
      # How long values are shows only once they are read.
      "values over the bound" => [H.make_response(200, long), 1],
    }.each do |what, (res, reads)|
      want = res["json"].call
      seen = 0
      res["json"] = -> { seen += 1; want }
      h = harness([fspec("cache", "ttl" => 10000, "size" => { "max" => 100 })], server: ->(*_args) { [res, nil] })
      out, err = h.utility.fetcher.call(h.rootctx, "http://api.test/w/1", { "method" => "GET" })
      assert_nil err, what
      assert_equal reads, seen, what
      assert_equal want, out["json"].call, what
      assert_equal 1, h.track(:@_cache)["bypass"], what
      assert_empty h.feature("cache").instance_variable_get(:@store), what
    end
  end

  def test_cache_a_max_of_zero_or_below_stores_nothing
    skip_unless_feature("cache")
    [0, -1].each do |max|
      server, = H.recording_server { |n, _fd| [H.make_texted("\"#{n}\""), nil] }
      h = harness([fspec("cache", "max" => max)], server: server)
      assert_equal %w[1 2], [h.op["data"], h.op["data"]], "max #{max}"
      assert_equal({ "hit" => 0, "miss" => 0, "bypass" => 2 }, h.track(:@_cache), "max #{max}")
      assert_equal 0, h.feature("cache").instance_variable_get(:@store).size
    end
  end

  def test_cache_bounds_the_text_of_the_store
    skip_unless_feature("cache")
    sizes = { "/a" => 40, "/b" => 40, "/c" => 40, "/large" => 90, "/over" => 101 }
    calls = 0
    server = ->(_fctx, url, _fd) {
      calls += 1
      [H.make_texted("\"#{"x" * (sizes[url.sub("http://api.test", "")] - 2)}\""), nil]
    }
    h = harness([fspec("cache", "ttl" => 10000, "size" => { "max" => 100 })], server: server)
    [
      ["/a", 1, 40], ["/b", 2, 80],
      # The oldest goes, and the two newest stay.
      ["/c", 3, 80], ["/b", 3, 80], ["/c", 3, 80],
      # Longer than the bound by itself: handed on whole, and nothing goes.
      ["/over", 4, 80], ["/b", 4, 80],
      ["/large", 5, 90], ["/large", 5, 90], ["/b", 6, 40],
    ].each_with_index do |(path, wanted, total), n|
      assert_equal sizes[path] - 2, h.op(path: path)["data"].length, "read #{n}"
      assert_equal [wanted, total], [calls, h.feature("cache").instance_variable_get(:@size)], "read #{n}"
    end
    assert_equal 1, h.track(:@_cache)["bypass"]
  end

  def test_cache_an_entry_gives_its_text_back
    skip_unless_feature("cache")
    clock = H::Clock.new
    server, = H.recording_server { |n, _fd| [n == 9 ? H.make_response(500) : H.make_texted("\"#{n}\""), nil] }
    h = harness([fspec("cache", "ttl" => 10000, "max" => 2, "now" => clock.now)], server: server)
    [
      ["load", "/a", 0, 3],
      ["load", "/a", 20000, 3], # replaces the expired one
      ["load", "/b", 0, 6],
      ["load", "/c", 0, 6], # evicts /a
      ["update", "/b", 0, 3],
      ["update", "/c", 0, 0],
      ["load", "/d", 0, 3],
      ["load", "/e", 20000, 6],
      ["load", "/d", 0, 3], # expired, and the read then failed
    ].each do |opname, path, wait, total|
      clock.advance(wait)
      h.op(opname: opname, path: path)
      assert_equal total, h.feature("cache").instance_variable_get(:@size), "#{opname} #{path}"
    end
  end

  def test_cache_a_body_that_declares_another_type_than_json_passes_by_unread
    skip_unless_feature("cache")
    sent = []
    server, calls = H.recording_server do |n, _fd|
      res = H.make_response(200, nil, { "content-type" => "audio/wav" })
      res["body"] = +"RIFF#{n}"
      sent << res
      [res, nil]
    end
    h = harness([fspec("cache")], server: server)
    a = h.op(path: "/w/1/audio")["ctx"].response
    b = h.op(path: "/w/1/audio")["ctx"].response
    assert_equal 2, calls.length, "the body was stored"
    assert_same sent[0]["body"], a.body, "the cache handed on a copy it had read"
    assert_same sent[0]["json"], a.json_func
    assert_same sent[1]["body"], b.body
    assert_same sent[1]["json"], b.json_func
    assert_equal 2, h.track(:@_cache)["bypass"]
  end

  def test_cache_an_answer_the_replay_stands_in_for_its_body_unread_is_let_go_once
    skip_unless_feature("cache")
    shapes = {}
    [["no reader", false, nil], ["a null body", true, nil], ["read by its json", true, nil],
     ["another type than json", false, "audio/wav"]].each do |shape, reads, mtype|
      body = H::LetGo.new
      answer = H.held(200, body)
      answer.delete("json") unless reads
      answer.merge!("stream" => body, "body" => nil) if shape == "a null body"
      answer["headers"] = { "content-type" => mtype } unless mtype.nil?
      server, _calls = H.recording_server { |_n, _fd| [answer, nil] }
      harness([fspec("cache")], server: server).op(path: "/w/1")
      shapes[shape] = body.released
    end
    assert_equal({ "no reader" => 1, "a null body" => 1, "read by its json" => 0,
      "another type than json" => 0 }, shapes, "the answers were let go #{shapes} time(s)")
  end

  def test_cache_refetches_after_the_ttl
    skip_unless_feature("cache")
    clock = H::Clock.new
    server, calls = H.recording_server
    h = harness([fspec("cache", "ttl" => 1000, "now" => clock.now)], server: server)
    h.op(path: "/w")
    clock.advance(1500)
    h.op(path: "/w")
    assert_equal 2, calls.length
  end

  def test_cache_evicts_the_oldest_entry_past_max
    skip_unless_feature("cache")
    server, calls = H.recording_server
    h = harness([fspec("cache", "ttl" => 10000, "max" => 1)], server: server)
    h.op(path: "/a")
    h.op(path: "/b") # evicts /a
    h.op(path: "/a") # miss again
    assert_equal 3, calls.length
  end

  def test_cache_keys_on_the_request_headers
    skip_unless_feature("cache")
    server, calls = H.recording_server
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    h.op(path: "/w/1", headers: { "x-tenant" => "tenant-a" })
    h.op(path: "/w/1", headers: { "X-Tenant" => "tenant-b" })
    assert_equal 2, calls.length
    h.op(path: "/w/1", headers: { "x-tenant" => "tenant-b" })
    assert_equal 2, calls.length
  end

  def test_cache_a_header_written_anew_for_each_call_stays_out_of_the_key
    ["cache", "clienttrack", "telemetry"].each { |name| skip_unless_feature(name) }
    # A feature, the names it gives its headers, and a header of the caller's.
    [
      ["clienttrack", {}, "X-Client-Id"],
      ["clienttrack", { "request" => "X-Call" }, "X-Request-Id"],
      ["telemetry", {}, "X-Mine"],
      ["telemetry", { "trace" => "X-A", "span" => "X-B", "parent" => "X-C" }, "traceparent"],
    ].each do |name, headers, own|
      server, calls = H.recording_server
      h = harness([fspec("cache", "ttl" => 10000), fspec(name, "headers" => headers)], server: server)
      sent = [{}, {}, { own => "a" }, { own => "b" }, { own => "b" }].map do |mine|
        h.op(path: "/w/1", headers: mine)
        calls.length
      end
      assert_equal [1, 1, 2, 3, 3], sent, "#{name} beside #{own}"
    end
  end

  def test_cache_idempotency_keys_keep_two_equal_writes_apart
    ["cache", "idempotency"].each { |name| skip_unless_feature(name) }
    server, calls = H.recording_server
    h = harness([fspec("cache", "methods" => ["GET", "POST"]), fspec("idempotency")], server: server)
    h.op(opname: "create", path: "/w")
    h.op(opname: "create", path: "/w")
    assert_equal 2, calls.length
  end

  def test_cache_a_write_drops_its_collection
    skip_unless_feature("cache")
    server, calls = H.recording_server
    h = harness([fspec("cache", "ttl" => 10000)], server: server)
    paths = ["/w/1", "/w", "/w/1/part", "/other/1", "/w/2"]
    paths.each { |p| h.op(path: p) }
    h.op(opname: "update", method: "PUT", path: "/w/1")
    paths.each { |p| h.op(path: p) }
    assert_equal 9, calls.length
    assert_equal 2, h.track(:@_cache)["hit"]
  end

  def test_cache_control_prevents_storing
    skip_unless_feature("cache")
    ["no-store", "private", "No-Cache", "max-age=60, private"].each do |control|
      server, calls = H.recording_server do |_n, _fd|
        [H.make_response(200, { "ok" => true }, { "Cache-Control" => control }), nil]
      end
      h = harness([fspec("cache", "ttl" => 10000)], server: server)
      h.op(path: "/w")
      h.op(path: "/w")
      assert_equal 2, calls.length, control
    end
  end

  def test_cache_max_age_caps_the_ttl
    skip_unless_feature("cache")
    clock = H::Clock.new
    server, calls = H.recording_server do |_n, _fd|
      [H.make_response(200, { "ok" => true }, { "cache-control" => "max-age=1" }), nil]
    end
    h = harness([fspec("cache", "ttl" => 10000, "now" => clock.now)], server: server)
    h.op(path: "/w")
    clock.advance(500)
    h.op(path: "/w")
    assert_equal 1, calls.length
    clock.advance(600)
    h.op(path: "/w")
    assert_equal 2, calls.length
  end

  def test_cache_inactive_does_not_wrap
    skip_unless_feature("cache")
    server, calls = H.recording_server
    h = harness([fspec("cache", "active" => false)], server: server)
    h.op(path: "/x")
    h.op(path: "/x")
    assert_equal 2, calls.length
  end


  # === idempotency ===

  def test_idempotency_adds_a_key_to_mutating_ops
    skip_unless_feature("idempotency")
    server, calls = H.recording_server
    h = harness([fspec("idempotency")], server: server)
    h.op(opname: "create", path: "/w")
    refute_nil calls[0]["fetchdef"]["headers"]["Idempotency-Key"]
    assert_equal 1, h.track(:@_idempotency)["issued"]
  end

  def test_idempotency_adds_a_key_based_on_http_method
    skip_unless_feature("idempotency")
    server, calls = H.recording_server
    h = harness([fspec("idempotency")], server: server)
    h.op(opname: "act", method: "PUT", path: "/w")
    refute_nil calls[0]["fetchdef"]["headers"]["Idempotency-Key"]
  end

  def test_idempotency_leaves_reads_untouched
    skip_unless_feature("idempotency")
    server, calls = H.recording_server
    h = harness([fspec("idempotency")], server: server)
    h.op(path: "/w/1")
    assert_nil calls[0]["fetchdef"]["headers"]["Idempotency-Key"]
  end

  def test_idempotency_preserves_a_caller_key_and_custom_header
    skip_unless_feature("idempotency")
    server, calls = H.recording_server
    h = harness([fspec("idempotency", "header" => "X-Idem")], server: server)
    h.op(opname: "create", path: "/w", headers: { "X-Idem" => "caller-1" })
    assert_equal "caller-1", calls[0]["fetchdef"]["headers"]["X-Idem"]
  end

  # An empty header option reads as the default, in the feature and in the
  # transfer that asks whether a request may be sent again.
  def test_idempotency_an_empty_header_option_reads_as_the_default
    skip_unless_feature("idempotency")
    server, calls = H.recording_server
    h = harness([fspec("idempotency", "header" => "")], server: server)
    h.op(opname: "create", path: "/w")
    refute_nil calls[0]["fetchdef"]["headers"]["Idempotency-Key"]
    assert_equal true, ProjectNameUtilities.idempotent?(h.rootctx,
      { "method" => "POST", "headers" => { "Idempotency-Key" => "k1" } })
  end

  def test_idempotency_keys_and_client_ids_do_not_follow_a_seed
    ["idempotency", "clienttrack"].each { |name| skip_unless_feature(name) }
    before = srand(42)
    seen = 2.times.flat_map do
      srand(42)
      server, calls = H.recording_server
      h = harness([fspec("idempotency"), fspec("clienttrack")], server: server)
      h.op(opname: "create", path: "/w")
      calls[0]["fetchdef"]["headers"].values_at("Idempotency-Key", "X-Client-Id", "X-Request-Id")
    end
    assert_equal 6, seen.uniq.length, seen.inspect
    assert_match(/\A[0-9a-f]{24}\z/, seen[0])
    assert_match(/\As-[0-9a-f]{18}\z/, seen[1])
    assert_match(/\Ar-[0-9a-f]{18}\z/, seen[2])
  ensure
    srand(before) if before
  end

  def test_idempotency_injected_keygen
    skip_unless_feature("idempotency")
    server, calls = H.recording_server
    h = harness([fspec("idempotency", "keygen" => -> { "K1" })], server: server)
    h.op(opname: "create", path: "/w")
    assert_equal "K1", calls[0]["fetchdef"]["headers"]["Idempotency-Key"]
  end


  # === rbac ===

  def test_rbac_denies_before_any_network_call
    skip_unless_feature("rbac")
    server, calls = H.recording_server
    h = harness([fspec("rbac",
      "rules" => { "widget.remove" => "admin" }, "permissions" => [])], server: server)
    res = h.op(opname: "remove", path: "/w/1")
    assert_equal "rbac_denied", res["error"].code
    assert_equal 0, calls.length
    assert_equal 1, h.track(:@_rbac)["denied"]
  end

  def test_rbac_allows_a_held_permission
    skip_unless_feature("rbac")
    h = harness([fspec("rbac",
      "rules" => { "widget.remove" => "admin" }, "permissions" => ["admin"])])
    assert_equal true, h.op(opname: "remove", path: "/w/1")["ok"]
    assert_equal 1, h.track(:@_rbac)["allowed"]
  end

  def test_rbac_rule_by_op_name_and_wildcard_grant
    skip_unless_feature("rbac")
    h = harness([fspec("rbac", "rules" => { "load" => "read" }, "permissions" => ["*"])])
    assert_equal true, h.op["ok"]
  end

  def test_rbac_no_rule_allows_by_default_and_deny_blocks
    skip_unless_feature("rbac")
    allow = harness([fspec("rbac", "permissions" => [])])
    assert_equal true, allow.op["ok"]
    deny = harness([fspec("rbac", "deny" => true, "permissions" => [])])
    assert_equal "rbac_denied", deny.op["error"].code
  end


  # === metrics ===

  def test_metrics_counts_ok_and_err_per_op
    skip_unless_feature("metrics")
    skip_unless_feature("netsim")
    h = harness([
      fspec("netsim", "failTimes" => 1, "failStatus" => 500),
      fspec("metrics"),
    ])
    h.op
    h.op
    h.op(opname: "list")
    m = h.track(:@_metrics)
    assert_equal 3, m["total"]["count"]
    assert_equal 2, m["total"]["ok"]
    assert_equal 1, m["total"]["err"]
    assert_equal 2, m["ops"]["widget.load"]["count"]
  end

  def test_metrics_injected_clock
    skip_unless_feature("metrics")
    t = 0
    h = harness([fspec("metrics", "now" => -> { t += 10 })])
    h.op
    m = h.track(:@_metrics)
    assert_equal 1, m["total"]["count"]
    assert_equal 10, m["total"]["totalMs"]
    assert_equal 10, m["total"]["maxMs"]
  end


  # === sensitive names ===
  # clean masks a value by the name of its field, and an operation or an actor
  # is no field: a name holding a sensitive word reaches the sink in full.

  def test_sensitive_names_metrics_the_sink_gets_the_counters_of_each_such_operation
    skip_unless_feature("metrics")
    seen = []
    h = harness([fspec("metrics", "sink" => ->(m) { seen << m })])
    h.op(entity: "api_key_scope", opname: "list")
    h.op(entity: "token")
    assert_equal 2, seen.length
    assert_equal 1, seen[1]["ops"]["api_key_scope.list"]["count"]
    assert_equal 1, seen[1]["ops"]["token.load"]["count"]
    assert_equal 2, seen[1]["total"]["count"]
  end

  def test_sensitive_names_cost_the_sink_gets_each_such_actor_and_operation
    skip_unless_feature("cost")
    sink = []
    h = harness([fspec("cost", "unit" => 1, "sink" => ->(r) { sink << r })])
    h.op(entity: "api_key_scope", opname: "list", ctrl: { "actor" => "token-bot" })
    assert_equal "api_key_scope", sink[0]["entity"]
    assert_equal "token-bot", sink[0]["actor"]
    cost = h.track(:@_cost)
    assert_equal({ "calls" => 1, "amount" => 1 }, cost["ops"]["api_key_scope.list"])
    assert_equal({ "calls" => 1, "amount" => 1 }, cost["actors"]["token-bot"])
  end


  # === telemetry ===

  def test_telemetry_opens_spans_and_propagates_trace_headers
    skip_unless_feature("telemetry")
    server, calls = H.recording_server
    spans = []
    h = harness([fspec("telemetry", "exporter" => ->(s) { spans << s })], server: server)
    res = h.op
    assert_equal true, res["ok"]
    t = h.track(:@_telemetry)
    assert_equal 1, t["spans"].length
    assert_equal 1, spans.length
    sent = calls[0]["fetchdef"]["headers"]
    assert_equal t["spans"][0]["traceId"], sent["X-Trace-Id"]
    assert_match(/\A00-.+-.+-01\z/, sent["traceparent"])
  end

  def test_telemetry_records_a_failed_span_on_error
    skip_unless_feature("telemetry")
    skip_unless_feature("netsim")
    h = harness([
      fspec("netsim", "failTimes" => 1, "failStatus" => 500),
      fspec("telemetry"),
    ])
    h.op
    t = h.track(:@_telemetry)
    assert_equal false, t["spans"][0]["ok"]
    assert_equal 0, t["active"]
  end

  def test_telemetry_keeps_the_last_max_spans
    skip_unless_feature("telemetry")
    MAX_CASES.each do |records, kept, options|
      exported = 0
      h = harness([fspec("telemetry", { "exporter" => ->(_span) { exported += 1 } }.merge(options))])
      records.times { |n| h.op(entity: "w#{n + 1}") }
      track = h.track(:@_telemetry)
      assert_equal [records, kept, 0], [exported, track["spans"].length, track["active"]]
      assert_equal ["w2.load"] * [kept, 1].min, track["spans"].first(1).map { |s| s["name"] }
    end
  end

  def test_telemetry_injected_idgen_and_clock
    skip_unless_feature("telemetry")
    h = harness([fspec("telemetry",
      "idgen" => ->(k) { "#{k}-X" }, "now" => -> { 5 })])
    h.op
    span = h.track(:@_telemetry)["spans"][0]
    assert_equal "trace-X", span["traceId"]
    assert_equal 0, span["durationMs"]
  end


  # === debug ===

  def test_debug_a_max_of_zero_or_below_keeps_nothing
    skip_unless_feature("debug")
    [0, -1].each do |max|
      seen = []
      h = harness([fspec("debug", "max" => max, "onEntry" => ->(e) { seen << e })])
      h.op
      h.op(opname: "list")
      assert_equal [0, 2], [h.track(:@_debug)["entries"].length, seen.length], "max #{max}"
    end
  end

  def test_debug_captures_a_redacted_trace_and_honours_on_entry_and_max
    skip_unless_feature("debug")
    seen = []
    h = harness([fspec("debug", "max" => 1, "onEntry" => ->(e) { seen << e })])
    h.op(headers: { "authorization" => "Bearer secret" })
    h.op(opname: "list")
    entries = h.track(:@_debug)["entries"]
    assert_equal 1, entries.length # ring buffer capped at max
    assert_equal 2, seen.length
    # Masked by the SDK's own clean rule (authorization is a clean.keys
    # name), which the feature's redact list now sits on top of.
    assert_equal "[redacted]", seen[0]["headers"]["authorization"]
  end

  def test_debug_captures_failures
    skip_unless_feature("debug")
    skip_unless_feature("netsim")
    h = harness([
      fspec("netsim", "failTimes" => 1, "failStatus" => 500),
      fspec("debug"),
    ])
    h.op
    entry = h.track(:@_debug)["entries"][0]
    assert_equal false, entry["ok"]
    assert_equal 500, entry["status"]
  end

  def test_debug_injected_clock_and_custom_redact
    skip_unless_feature("debug")
    h = harness([fspec("debug", "now" => -> { 7 }, "redact" => ["x-secret"])])
    h.op(headers: { "x-secret" => "hide", "x-ok" => "show" })
    entry = h.track(:@_debug)["entries"][0]
    assert_equal "[redacted]", entry["headers"]["x-secret"]
    assert_equal "show", entry["headers"]["x-ok"]
  end

  def test_debug_trace_off_by_default_and_on_records_context_spec_fetchdef
    skip_unless_feature("debug")
    off = harness([fspec("debug")])
    off.op
    refute off.track(:@_debug)["entries"][0].key?("trace")

    h = harness([fspec("debug", "trace" => true)])
    h.op(opname: "create", reqdata: { "name" => "w1" }, query: { "q" => "x" },
         body: { "name" => "w1" },
         headers: { "authorization" => "Bearer secret", "x-plain" => "kept" })
    trace = h.track(:@_debug)["entries"][0]["trace"]
    assert_equal "create", trace["context"]["op"]
    assert_equal ["name"], trace["context"]["reqdata"]
    assert_equal "POST", trace["spec"]["method"]
    assert_equal({ "q" => "x" }, trace["spec"]["query"])
    assert_equal({ "name" => "w1" }, trace["spec"]["body"])
    assert_equal "[redacted]", trace["spec"]["headers"]["authorization"]
    assert_equal "POST", trace["fetchdef"]["method"]
    assert_includes trace["fetchdef"]["url"], "q=x"
    assert_equal "kept", trace["fetchdef"]["headers"]["x-plain"]
  end

  def test_debug_trace_keeps_the_body_size_never_a_sensitive_field
    skip_unless_feature("debug")
    field = "CANARY-PW-j4k8m2n6p0"
    seen = []
    server, calls = H.recording_server
    h = harness([fspec("debug", "trace" => true, "onEntry" => ->(e) { seen << e })], server: server)
    data = { "name" => "w1", "password" => field }
    h.op(opname: "create", reqdata: data, body: data)
    sent = calls[0]["fetchdef"]["body"]
    assert_kind_of String, sent
    assert_includes sent, field
    [h.track(:@_debug)["entries"], *seen].each do |out|
      refute_includes JSON.generate(out), field
    end
    fetchdef = h.track(:@_debug)["entries"][0]["trace"]["fetchdef"]
    assert_equal sent.length, fetchdef["bodySize"]
    refute fetchdef.key?("body")
  end


  # === audit ===

  def test_audit_one_record_per_op_with_sink_and_actor
    skip_unless_feature("audit")
    skip_unless_feature("netsim")
    sink = []
    h = harness([
      fspec("netsim", "failTimes" => 1, "failStatus" => 500),
      fspec("audit", "actor" => "svc", "sink" => ->(r) { sink << r }, "max" => 5),
    ])
    h.op(opname: "remove", path: "/w/1")
    h.op(ctrl: { "actor" => "per-call" })
    recs = h.track(:@_audit)["records"]
    assert_equal 2, recs.length
    assert_equal "error", recs[0]["outcome"]
    assert_equal "svc", recs[0]["actor"]
    assert_equal "per-call", recs[1]["actor"]
    assert_equal "ok", recs[1]["outcome"]
    assert_equal 2, sink.length
  end

  def test_audit_default_actor_and_injected_clock
    skip_unless_feature("audit")
    h = harness([fspec("audit", "now" => -> { 42 })])
    h.op
    rec = h.track(:@_audit)["records"][0]
    assert_equal "anonymous", rec["actor"]
    assert_equal 42, rec["ts"]
  end

  def test_audit_a_max_of_zero_or_below_keeps_nothing
    skip_unless_feature("audit")
    [0, -1].each do |max|
      sink = []
      h = harness([fspec("audit", "max" => max, "sink" => ->(r) { sink << r })])
      h.op
      h.op(opname: "list")
      assert_equal [0, 2], [h.track(:@_audit)["records"].length, sink.length], "max #{max}"
    end
  end

  def test_audit_bounds_the_record_list
    skip_unless_feature("audit")
    h = harness([fspec("audit", "max" => 2)])
    h.op
    h.op
    h.op
    recs = h.track(:@_audit)["records"]
    assert_equal 2, recs.length
    assert_equal [2, 3], recs.map { |r| r["seq"] }
  end


  # === action keys ===
  # A custom action is "$action" in the request argument, and its keys name
  # it: "<entity>.<op>:<action>", most specific first.

  AUDIO = { "$action" => "audio", "id" => "e1" }.freeze
  RECORD = { "id" => "e1" }.freeze
  ACTION_RULES = { "episode.load" => "read", "episode.load:audio" => "audio" }.freeze

  def test_action_keys_rbac_the_record_is_granted_and_the_action_refused
    skip_unless_feature("rbac")
    server, calls = H.recording_server
    h = harness([fspec("rbac", "rules" => ACTION_RULES, "permissions" => ["read"])], server: server)
    assert_equal true, h.op(entity: "episode", reqmatch: RECORD)["ok"]
    res = h.op(entity: "episode", reqmatch: AUDIO)
    assert_equal "rbac_denied", res["error"].code
    assert_includes res["error"].message, "operation \"load:audio\""
    assert_equal 1, calls.length
    assert_equal "audio", h.track(:@_rbac)["last"]["action"]
  end

  def test_action_keys_rbac_the_action_is_granted_and_the_record_refused
    skip_unless_feature("rbac")
    h = harness([fspec("rbac", "rules" => ACTION_RULES, "permissions" => ["audio"])])
    assert_equal "rbac_denied", h.op(entity: "episode", reqmatch: RECORD)["error"].code
    refute h.track(:@_rbac)["last"].key?("action")
    assert_equal true, h.op(entity: "episode", reqmatch: AUDIO)["ok"]
  end

  def test_action_keys_rbac_with_no_action_rule_an_action_falls_back_to_its_operation
    skip_unless_feature("rbac")
    h = harness([fspec("rbac", "rules" => { "episode.load" => "read" }, "permissions" => [])])
    assert_equal "rbac_denied", h.op(entity: "episode", reqmatch: AUDIO)["error"].code
  end

  def test_action_keys_rbac_a_data_op_reads_its_action_from_reqdata
    skip_unless_feature("rbac")
    h = harness([fspec("rbac", "rules" => { "episode.create:upload" => "write" }, "permissions" => [])])
    upload = { "$action" => "upload" }
    assert_equal "rbac_denied", h.op(opname: "create", entity: "episode", reqdata: upload)["error"].code
    assert_equal true, h.op(opname: "create", entity: "episode", reqmatch: upload)["ok"]
  end

  def test_action_keys_metrics_an_action_is_counted_apart_from_its_operation
    skip_unless_feature("metrics")
    h = harness([fspec("metrics")])
    h.op(entity: "episode", reqmatch: RECORD)
    h.op(entity: "episode", reqmatch: AUDIO)
    h.op(entity: "episode", reqmatch: AUDIO)
    m = h.track(:@_metrics)
    assert_equal 3, m["total"]["count"]
    assert_equal 1, m["ops"]["episode.load"]["count"]
    assert_equal 2, m["ops"]["episode.load:audio"]["count"]
  end

  def test_action_keys_audit_a_record_names_its_action_and_a_plain_one_has_none
    skip_unless_feature("audit")
    h = harness([fspec("audit")])
    h.op(entity: "episode", reqmatch: RECORD)
    h.op(entity: "episode", reqmatch: AUDIO)
    recs = h.track(:@_audit)["records"]
    refute recs[0].key?("action")
    assert_equal "load", recs[0]["op"]
    assert_equal "audio", recs[1]["action"]
    assert_equal "load", recs[1]["op"]
  end

  def test_action_keys_cost_an_action_is_priced_and_attributed_apart_from_its_operation
    skip_unless_feature("cost")
    sink = []
    h = harness([fspec("cost",
      "rates" => { "episode.load" => 1, "episode.load:audio" => 5 },
      "sink" => ->(r) { sink << r })])
    h.op(entity: "episode", reqmatch: RECORD)
    h.op(entity: "episode", reqmatch: AUDIO)
    cost = h.track(:@_cost)
    assert_equal 6, cost["total"]["amount"]
    assert_equal({ "calls" => 1, "amount" => 1 }, cost["ops"]["episode.load"])
    assert_equal({ "calls" => 1, "amount" => 5 }, cost["ops"]["episode.load:audio"])
    refute sink[0].key?("action")
    assert_equal "audio", sink[1]["action"]
    assert_equal "audio", cost["last"]["action"]
  end

  def test_action_keys_cost_an_action_with_no_rate_of_its_own_takes_its_operations
    skip_unless_feature("cost")
    h = harness([fspec("cost", "rates" => { "episode.load" => 2, "*" => 9 })])
    h.op(entity: "episode", reqmatch: AUDIO)
    assert_equal({ "calls" => 1, "amount" => 2 }, h.track(:@_cost)["ops"]["episode.load:audio"])
  end

  # An action is the caller's own string, so what a consumer reads of it is
  # cleaned; the rule or rate it names still matches the raw action.
  SECRET_ACTION = "CANARY-ACTION-k9x2m7q4p1"
  SECRET_REQ = { "$action" => SECRET_ACTION, "id" => "e1" }.freeze

  def test_action_keys_rbac_a_secret_action_is_cleaned_in_its_record
    skip_unless_feature("rbac")
    h = harness([fspec("rbac", "rules" => { "episode.load:#{SECRET_ACTION}" => "never" }, "permissions" => [])])
    h.register_secret(SECRET_ACTION)
    assert_equal "rbac_denied", h.op(entity: "episode", reqmatch: SECRET_REQ)["error"].code
    last = h.track(:@_rbac)["last"]
    assert_equal "[redacted]", last["action"]
    refute_includes JSON.generate(last), SECRET_ACTION
  end

  def test_action_keys_metrics_a_secret_action_is_cleaned_in_its_bucket_name
    skip_unless_feature("metrics")
    h = harness([fspec("metrics")])
    h.register_secret(SECRET_ACTION)
    h.op(entity: "episode", reqmatch: SECRET_REQ)
    h.op(entity: "episode", reqmatch: AUDIO)
    ops = h.track(:@_metrics)["ops"]
    assert(ops.keys.none? { |k| k.include?(SECRET_ACTION) }, ops.keys.inspect)
    assert_equal 1, ops["episode.load:[redacted]"]["count"]
    assert_equal 1, ops["episode.load:audio"]["count"]
  end

  def test_action_keys_cost_a_secret_action_is_cleaned_in_its_bucket_name
    skip_unless_feature("cost")
    h = harness([fspec("cost", "rates" => { "episode.load:#{SECRET_ACTION}" => 5, "episode.load" => 1 })])
    h.register_secret(SECRET_ACTION)
    h.op(entity: "episode", reqmatch: SECRET_REQ)
    h.op(entity: "episode", reqmatch: AUDIO)
    cost = h.track(:@_cost)
    assert(cost["ops"].keys.none? { |k| k.include?(SECRET_ACTION) }, cost["ops"].keys.inspect)
    assert_equal({ "calls" => 1, "amount" => 5 }, cost["ops"]["episode.load:[redacted]"])
    assert_equal({ "calls" => 1, "amount" => 1 }, cost["ops"]["episode.load:audio"])
  end

  def test_action_keys_a_sensitive_action_key_masks_the_action
    skip_unless_feature("rbac")
    skip_unless_feature("metrics")
    skip_unless_feature("cost")
    h = harness([
      fspec("rbac", "rules" => { "episode.load:audio" => "read" }, "permissions" => ["read"]),
      fspec("metrics"),
      fspec("cost", "rates" => { "episode.load:audio" => 3 }),
    ])
    h.clean_config["keys"] << "action"
    assert_equal true, h.op(entity: "episode", reqmatch: AUDIO)["ok"]
    assert_equal "[redacted]", h.track(:@_rbac)["last"]["action"]
    assert_equal ["episode.load:[redacted]"], h.track(:@_metrics)["ops"].keys
    assert_equal({ "episode.load:[redacted]" => { "calls" => 1, "amount" => 3 } }, h.track(:@_cost)["ops"])
  end

  def test_action_keys_a_secret_action_stays_raw_with_clean_off
    skip_unless_feature("metrics")
    h = harness([fspec("metrics")])
    h.register_secret(SECRET_ACTION)
    h.clean_config["active"] = false
    h.op(entity: "episode", reqmatch: SECRET_REQ)
    assert_equal 1, h.track(:@_metrics)["ops"]["episode.load:#{SECRET_ACTION}"]["count"]
  end


  # === per-call state ===

  def test_no_feature_keeps_a_context_past_its_call
    skip_unless_feature("netsim")
    names = %w[audit debug telemetry metrics cost].select { |n| H.has_feature?(n) }
    skip "no feature here keeps per-call state" if names.empty?
    h = harness([fspec("netsim", "failEvery" => 2, "failStatus" => 500)] +
      names.map { |n| fspec(n) })
    20.times { |i| h.op(path: "/w/#{i}") }
    names.each do |n|
      f = h.feature(n)
      f.instance_variables.each do |iv|
        table = f.instance_variable_get(iv)
        next unless table.is_a?(Hash)
        held = table.keys.count { |k| k.is_a?(ProjectNameContext) }
        assert_equal 0, held, "#{n} #{iv} still holds #{held} context(s) after 20 calls"
      end
    end
    assert_equal 20, h.track(:@_audit)["records"].length if names.include?("audit")
  end


  # === one call, one id ===

  def test_telemetry_debug_and_audit_carry_one_calls_context_id
    skip_unless_feature("telemetry")
    skip_unless_feature("debug")
    skip_unless_feature("audit")
    h = harness([fspec("telemetry"), fspec("debug"), fspec("audit")])
    h.op
    h.op(opname: "list")
    ids = ->(recs) { recs.map { |r| r["correlationId"] } }
    calls = ids.call(h.track(:@_audit)["records"])
    assert_equal 2, calls.length
    assert calls.all? { |id| id.is_a?(String) && !id.empty? }, calls.inspect
    refute_equal calls[0], calls[1]
    assert_equal calls, ids.call(h.track(:@_telemetry)["spans"])
    assert_equal calls, ids.call(h.track(:@_debug)["entries"])
  end


  # === clienttrack ===

  def test_clienttrack_stable_client_id_unique_request_ids_and_ua
    skip_unless_feature("clienttrack")
    server, calls = H.recording_server
    h = harness([fspec("clienttrack",
      "clientName" => "Acme", "clientVersion" => "2.0.0")], server: server)
    h.ready
    h.op
    h.op
    h0 = calls[0]["fetchdef"]["headers"]
    h1 = calls[1]["fetchdef"]["headers"]
    assert_equal "Acme/2.0.0", h0["User-Agent"]
    assert_equal h0["X-Client-Id"], h1["X-Client-Id"]
    refute_equal h0["X-Request-Id"], h1["X-Request-Id"]
    assert_equal 2, h.track(:@_clienttrack)["requests"]
  end

  def test_clienttrack_does_not_clobber_a_caller_user_agent
    skip_unless_feature("clienttrack")
    server, calls = H.recording_server
    h = harness([fspec("clienttrack")], server: server)
    h.ready
    h.op(headers: { "User-Agent" => "mine" })
    assert_equal "mine", calls[0]["fetchdef"]["headers"]["User-Agent"]
  end

  def test_clienttrack_injected_idgen_and_fixed_session
    skip_unless_feature("clienttrack")
    server, calls = H.recording_server
    h = harness([fspec("clienttrack",
      "sessionId" => "S1", "idgen" => ->(k) { "#{k}-1" })], server: server)
    h.ready
    h.op
    assert_equal "S1", calls[0]["fetchdef"]["headers"]["X-Client-Id"]
    assert_equal "request-1", calls[0]["fetchdef"]["headers"]["X-Request-Id"]
  end

  def test_clienttrack_lazily_creates_the_session_id
    skip_unless_feature("clienttrack")
    server, calls = H.recording_server
    h = harness([fspec("clienttrack")], server: server)
    # no ready() -> PreRequest lazily creates the session id
    h.op
    refute_nil calls[0]["fetchdef"]["headers"]["X-Client-Id"]
  end


  # === paging ===

  # What the config says of a list's paging, the answer the list gets, the
  # requests it sends and the record it leaves. One with `answers` gets them in
  # turn, and its record is that of the last one.
  PAGING_CASES = JSON.parse(<<~'JSON')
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
  JSON

  # A point as the generated config writes it.
  def paging_point(c)
    if c["vars"]
      return { "kind" => "graphql", "method" => "POST", "graphql" => {
        "vars" => c["vars"].map { |name| { "name" => name } },
        "page" => { "connpath" => "data.w", "cursor" => "pageInfo.endCursor",
                    "more" => "pageInfo.hasNextPage" }
      } }
    end
    query = (c["query"] || []).map { |name| { "name" => name, "orig" => name, "kind" => "query" } }
    transform = { "res" => "`body.items`" }
    transform["page"] = c["page"].transform_values { |held| held.is_a?(String) ? "`#{held}`" : held } if c["page"]
    point = { "kind" => "http", "method" => "GET", "args" => { "query" => query }, "transform" => transform }
    c["fields"] ? point.merge("method" => "POST", "fields" => c["fields"]) : point
  end

  PAGING_CASES.each do |c|
    define_method("test_paging_#{c["name"].tr(" ", "_")}") do
      skip_unless_feature("paging")
      answers = c["answers"] || [c]
      server, calls = H.recording_server { |n, _fd|
        answer = answers[[n, answers.length].min - 1]
        [H.make_response(200, answer["res"], answer["headers"] || {}), nil]
      }
      h = harness([fspec("paging", c["options"] || {})], server: server)
      pg = {}
      c["urls"].each_with_index do |url, n|
        point = paging_point(c)
        h.op(opname: "list", method: point["method"], path: "/w", point: point,
          body: c["body"]&.dup, ctrl: { "paging" => pg })
        assert_equal "http://api.test" + url, calls[n]["url"]
        assert_equal c["bodies"][n], JSON.parse(calls[n]["fetchdef"]["body"]) if c["bodies"]
        assert_equal true, pg["hasMore"] if n + 1 < answers.length
        if n + 1 == answers.length
          c["paging"].each { |part, want| want.nil? ? assert_nil(pg[part], part) : assert_equal(want, pg[part], part) }
        end
      end
    end
  end

  def test_paging_stamps_page_limit_and_reads_header_signals
    skip_unless_feature("paging")
    server, calls = H.recording_server { |_n, _fd|
      [H.make_response(200, { "items" => [1, 2] },
        "x-next-page" => "2", "x-total-count" => "5",
        "link" => "</w?page=2>; rel=\"next\""), nil]
    }
    h = harness([fspec("paging", "limit" => 2)], server: server)
    res = h.op(opname: "list", path: "/w", point: paging_point("query" => ["page"]))
    assert_match(/[?&]page=1(&|\z)/, calls[0]["url"])
    assert_match(/[?&]limit=2(&|\z)/, calls[0]["url"])
    paging = res["result"].paging
    assert_equal 2, paging["nextPage"]
    assert_equal 5, paging["totalCount"]
    assert_equal "/w?page=2", paging["next"]
    assert_equal true, paging["hasMore"]
  end

  def test_paging_body_cursor_and_explicit_cursor_request
    skip_unless_feature("paging")
    server, calls = H.recording_server { |_n, _fd|
      [H.make_response(200, { "nextCursor" => "abc", "hasMore" => true }), nil]
    }
    h = harness([fspec("paging")], server: server)
    res = h.op(opname: "list", path: "/w", ctrl: { "paging" => { "cursor" => "xyz" } })
    assert_match(/[?&]cursor=xyz(&|\z)/, calls[0]["url"])
    assert_equal "abc", res["result"].paging["cursor"]
    assert_equal true, res["result"].paging["hasMore"]
  end

  def test_paging_snake_case_signals_and_ctrl_write_back
    skip_unless_feature("paging")
    server, calls = H.recording_server { |n, _fd|
      body = 1 == n ? { "has_more" => true, "next_cursor" => "c2" } : { "has_more" => false }
      [H.make_response(200, body), nil]
    }
    h = harness([fspec("paging")], server: server)
    pg = {}
    ctrl = { "paging" => pg }
    res = h.op(opname: "list", path: "/w", ctrl: ctrl)
    assert_equal true, res["result"].paging["hasMore"]
    assert_equal "c2", res["result"].paging["cursor"]
    assert_equal "c2", pg["cursor"], "record written back into ctrl"
    assert_equal true, pg["hasMore"]
    h.op(opname: "list", path: "/w", ctrl: ctrl)
    assert_match(/[?&]cursor=c2(&|\z)/, calls[1]["url"])
    assert_equal false, pg["hasMore"]
    assert_nil pg["cursor"]
  end

  def test_paging_continues_from_written_back_next_page
    skip_unless_feature("paging")
    server, calls = H.recording_server { |n, _fd|
      body = 1 == n ? { "next_page" => 2 } : {}
      [H.make_response(200, body, "x-page" => n.to_s), nil]
    }
    h = harness([fspec("paging")], server: server)
    pg = {}
    ctrl = { "paging" => pg }
    h.op(opname: "list", path: "/w", ctrl: ctrl)
    assert_equal 1, pg["page"]
    assert_equal 2, pg["nextPage"]
    assert_equal true, pg["hasMore"]
    h.op(opname: "list", path: "/w", ctrl: ctrl)
    assert_match(/[?&]page=2(&|\z)/, calls[1]["url"])
    assert_equal false, pg["hasMore"]
  end

  def test_paging_follows_a_link_to_a_server_the_operation_declares
    skip_unless_feature("paging")
    point = { "servers" => [{ "url" => "https://files.api.test/v1" }] }
    link = "https://files.api.test/v1/widget?after=b3"
    server, calls = H.recording_server { |n, _fd|
      [H.make_response(200, [n], 1 == n ? { "link" => "<#{link}>; rel=\"next\"" } : {}), nil]
    }
    h = harness([fspec("paging")], server: server)
    pg = {}
    h.op(opname: "list", path: "/widget", ctrl: { "paging" => pg }, point: point)
    assert_nil pg["foreign"]
    assert_equal true, pg["hasMore"]
    h.op(opname: "list", path: "/widget", ctrl: { "paging" => pg }, point: point)
    assert_equal ["http://api.test/widget", link], calls.map { |c| c["url"] }
    assert_equal false, pg["hasMore"]

    other, = H.recording_server { |_n, _fd|
      [H.make_response(200, [1], "link" => "<#{link}>; rel=\"next\""), nil]
    }
    without = harness([fspec("paging")], server: other)
    pg = {}
    without.op(opname: "list", path: "/widget", ctrl: { "paging" => pg })
    assert_equal link, pg["foreign"]
    assert_equal false, pg["hasMore"]
  end

  def test_paging_keeps_a_path_from_a_declared_server_it_followed_on_that_server
    skip_unless_feature("paging")
    point = { "servers" => [{ "url" => "https://files.api.test/v1" }] }
    links = ["<https://files.api.test/v1/widget?after=b3>; rel=\"next\"", "</v1/widget?after=c4>; rel=\"next\""]
    server, calls = H.recording_server { |n, _fd|
      [H.make_response(200, [n], links[n - 1].nil? ? {} : { "link" => links[n - 1] }), nil]
    }
    h = harness([fspec("paging")], server: server)
    pg = {}
    h.op(opname: "list", path: "/widget", ctrl: { "paging" => pg }, point: point)
    h.op(opname: "list", path: "/widget", ctrl: { "paging" => pg }, point: point)
    assert_equal "https://files.api.test/v1/widget?after=c4", pg["next"]
    h.op(opname: "list", path: "/widget", ctrl: { "paging" => pg }, point: point)
    assert_equal ["http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
                  "https://files.api.test/v1/widget?after=c4"], calls.map { |c| c["url"] }
    assert_equal false, pg["hasMore"]
  end

  def test_paging_non_list_op_is_not_paged
    skip_unless_feature("paging")
    server, calls = H.recording_server
    h = harness([fspec("paging")], server: server)
    res = h.op(path: "/w/1", point: paging_point("query" => ["page"]))
    refute_match(/[?&]page=/, calls[0]["url"])
    assert_nil res["result"].paging
  end


  # === streaming ===

  def test_streaming_streams_list_items
    skip_unless_feature("streaming")
    clock = H::Clock.new
    server, _calls = H.recording_server { |_n, _fd|
      [H.make_response(200, ["a", "b", "c"]), nil]
    }
    h = harness([fspec("streaming",
      "chunkDelay" => 5, "sleep" => clock.sleeper)], server: server)
    res = h.op(opname: "list", path: "/w")
    assert_equal true, res["result"].streaming
    seen = res["result"].stream.to_a
    assert_equal ["a", "b", "c"], seen
    assert_equal 15, clock.time
    assert_equal 1, h.track(:@_streaming)["opened"]
  end

  def test_streaming_batches_with_chunk_size
    skip_unless_feature("streaming")
    server, _calls = H.recording_server { |_n, _fd|
      [H.make_response(200, [1, 2, 3, 4, 5]), nil]
    }
    h = harness([fspec("streaming", "chunkSize" => 2)], server: server)
    res = h.op(opname: "list", path: "/w")
    assert_equal [[1, 2], [3, 4], [5]], res["result"].stream.to_a
  end

  def test_streaming_non_list_op_is_not_streamed
    skip_unless_feature("streaming")
    h = harness([fspec("streaming")])
    res = h.op
    assert_nil res["result"].streaming
  end


  # === proxy ===

  def test_proxy_routes_and_invokes_an_agent_factory
    skip_unless_feature("proxy")
    server, calls = H.recording_server
    agent_url = nil
    h = harness([fspec("proxy",
      "url" => "http://proxy:8080",
      "agent" => ->(u, _target) { agent_url = u; { "a" => 1 } })], server: server)
    h.op
    assert_equal "http://proxy:8080", calls[0]["fetchdef"]["proxy"]
    assert_equal({ "a" => 1 }, calls[0]["fetchdef"]["dispatcher"])
    assert_equal "http://proxy:8080", agent_url
    assert_equal 1, h.track(:@_proxy)["routed"]
  end

  def test_proxy_bypasses_no_proxy_hosts
    skip_unless_feature("proxy")
    server, calls = H.recording_server
    h = harness([fspec("proxy",
      "url" => "http://proxy:8080", "noProxy" => ["api.test"])],
      server: server, base: "http://api.test")
    h.op
    assert_nil calls[0]["fetchdef"]["proxy"]
  end

  def test_proxy_from_env_reads_https_proxy
    skip_unless_feature("proxy")
    prev = ENV["HTTPS_PROXY"]
    ENV["HTTPS_PROXY"] = "http://env-proxy:8080"
    begin
      server, calls = H.recording_server
      h = harness([fspec("proxy", "fromEnv" => true)], server: server)
      h.op
      assert_equal "http://env-proxy:8080", calls[0]["fetchdef"]["proxy"]
    ensure
      if prev.nil?
        ENV.delete("HTTPS_PROXY")
      else
        ENV["HTTPS_PROXY"] = prev
      end
    end
  end

  def test_proxy_from_env_fills_an_empty_option
    skip_unless_feature("proxy")
    vars = { "HTTPS_PROXY" => "http://env-proxy:8080", "NO_PROXY" => "api.test" }
    prev = vars.to_h { |k, _| [k, ENV[k]] }
    ENV.update(vars)
    begin
      [[[], nil], [["other.test"], "http://env-proxy:8080"]].each do |no_proxy, expected|
        server, calls = H.recording_server
        h = harness([fspec("proxy", "fromEnv" => true, "url" => "", "noProxy" => no_proxy)],
          server: server, base: "http://api.test")
        h.op
        got = calls[0]["fetchdef"]["proxy"]
        assert expected == got, "noProxy #{no_proxy.inspect}: #{got.inspect}"
      end
    ensure
      prev.each { |k, v| ENV[k] = v }
    end
  end

  def test_proxy_inactive_or_without_url_is_a_no_op
    skip_unless_feature("proxy")
    server, calls = H.recording_server
    h = harness([fspec("proxy", "active" => false)], server: server)
    h.op
    assert_nil calls[0]["fetchdef"]["proxy"]

    server2, calls2 = H.recording_server
    h2 = harness([fspec("proxy")], server: server2)
    h2.op
    assert_nil calls2[0]["fetchdef"]["proxy"]

    server3, calls3 = H.recording_server
    h3 = harness([fspec("proxy", "url" => "", "noProxy" => [])], server: server3)
    h3.op
    assert_nil calls3[0]["fetchdef"]["proxy"]
  end


  # === composition ===

  def test_cache_plus_netsim_a_hit_skips_the_simulated_failure
    skip_unless_feature("cache")
    skip_unless_feature("netsim")
    h = harness([
      fspec("netsim", "failEvery" => 2),
      fspec("cache", "ttl" => 10000),
    ])
    assert_equal true, h.op(path: "/w")["ok"]
    assert_equal true, h.op(path: "/w")["ok"]
    assert_equal 1, h.track(:@_netsim)["calls"]
  end

  # === file transfers: retry, metrics, audit, validate ===

  def retrying(options = {}, &reply)
    server, calls = H.recording_server(&reply)
    h = harness([fspec("retry", { "minDelay" => 0, "jitter" => false,
      "sleep" => H::Clock.new.sleeper }.merge(options))], server: server)
    fetch = ->(fetchdef) {
      res, err = h.utility.fetcher.call(h.rootctx, "http://api.test/x", fetchdef)
      err || res
    }
    [fetch, calls]
  end

  def test_file_transfer_retry_sends_a_stream_body_again_only_from_its_reopen
    skip_unless_feature("retry")
    bodies = []
    opened = 0
    fetch, calls = retrying { |n, fd|
      bodies << fd["body"].read
      [H.make_response(n < 3 ? 503 : 200), nil]
    }
    res = fetch.call({ "method" => "PUT", "headers" => {}, "body" => StringIO.new("B"),
      "reopen" => -> { opened += 1; StringIO.new("B") } })
    assert_equal 200, res["status"]
    assert_equal 2, opened
    assert_equal ["B", "B", "B"], bodies
    refute_same calls[0]["fetchdef"]["body"], calls[1]["fetchdef"]["body"]
  end

  def test_file_transfer_without_a_reopen_the_first_failure_is_final
    skip_unless_feature("retry")
    fetch, calls = retrying { |_n, _fd| [H.make_response(503), nil] }
    err = fetch.call({ "method" => "PUT", "headers" => {}, "body" => StringIO.new("B") })
    assert_equal 1, calls.length
    assert_equal "binary_source_spent", err.code
    assert_match(/status 503/, err.message)
    assert_match(/cannot be sent again/, err.message)
    assert_equal 503, err.cause["status"]
  end

  def test_file_transfer_a_stream_body_is_retried_only_on_a_repeatable_method
    skip_unless_feature("retry")
    post, pcalls = retrying { |_n, _fd| [H.make_response(503), nil] }
    res = post.call({ "method" => "POST", "headers" => {}, "body" => StringIO.new("B"),
      "reopen" => -> { StringIO.new("B") } })
    assert_equal 1, pcalls.length
    assert_equal 503, res["status"]

    keyed, kcalls = retrying { |n, _fd| [H.make_response(n < 2 ? 503 : 200), nil] }
    res = keyed.call({ "method" => "POST", "headers" => { "Idempotency-Key" => "k1" },
      "body" => StringIO.new("B"), "reopen" => -> { StringIO.new("B") } })
    assert_equal 200, res["status"]
    assert_equal 2, kcalls.length

    plain, bcalls = retrying { |n, _fd| [H.make_response(n < 3 ? 503 : 200), nil] }
    assert_equal 200, plain.call({ "method" => "POST", "headers" => {}, "body" => "\x01".b })["status"]
    assert_equal 3, bcalls.length
  end

  def test_file_transfer_retry_never_rerequests_a_download_that_failed_inside_its_body
    skip_unless_feature("retry")
    fetch, calls = retrying { |_n, _fd|
      [H.make_response(200).merge("stream" => Enumerator.new { |y| y << "half"; raise "cut" }), nil]
    }
    res = fetch.call({ "method" => "GET", "headers" => {},
      "transfer" => { "slot" => "a", "direction" => "read" } })
    assert_equal 200, res["status"]
    assert_raises(RuntimeError, /cut/) { res["stream"].each { |_c| nil } }
    assert_equal 1, calls.length
  end

  def test_file_transfer_metrics_and_audit_count_the_bytes_a_transfer_moved
    skip_unless_feature("metrics")
    skip_unless_feature("audit")
    h = harness([fspec("metrics"), fspec("audit")])
    h.op(entity: "episode", reqmatch: AUDIO,
      ctrl: { "transfer" => { "slot" => "audio", "direction" => "read", "count" => 5 } })
    h.op(entity: "episode", reqmatch: AUDIO,
      ctrl: { "transfer" => { "slot" => "audio", "direction" => "read", "bytes" => "ZQZ".b } })
    h.op(opname: "update", entity: "episode", reqdata: { "$action" => "audio" }, body: "WXYZ".b,
      ctrl: { "transfer" => { "slot" => "audio", "direction" => "write" } })
    h.op(opname: "list", entity: "episode")
    m = h.track(:@_metrics)
    assert_equal({ "read" => 8, "written" => 4 }, m["total"]["bytes"])
    assert_equal({ "read" => 8, "written" => 0 }, m["ops"]["episode.load:audio"]["bytes"])
    refute m["ops"]["episode.list"].key?("bytes")
    recs = h.track(:@_audit)["records"]
    assert_equal [["load", "audio", 5], ["load", "audio", 3], ["update", "audio", 4], ["list", nil, nil]],
      recs.map { |r| [r["op"], r["slot"], r["bytes"]] }
    refute recs[3].key?("slot")
    refute recs[3].key?("bytes")
    seen = JSON.generate({ "m" => m, "recs" => recs.map { |r| r.reject { |_k, v| v.is_a?(Proc) } } })
    refute_includes seen, "ZQZ"
    refute_includes seen, "WXYZ"
  end

  VALIDATE_SPEC = { "episode" => { "op" => { "create" => {
    "`$OPEN`" => true, "title" => "`$STRING`", "audio" => "`$STRING`",
  } } } }.freeze

  def test_file_transfer_validate_checks_a_lifted_binary_field_as_file_content
    skip_unless_feature("validate")
    h = harness([])
    seen = []
    run = ->(sources, options = {}, reqdata = { "title" => "t" }) {
      v = ProjectNameFeatures.make_feature("validate")
      v.init(h.rootctx, { "active" => true, "onInvalid" => ->(x) { seen << x } }.merge(options))
      v.instance_variable_set(:@spec, options["strict"] ? v._close(VALIDATE_SPEC) : VALIDATE_SPEC)
      ctx = h.utility.make_context.call({ "opname" => "create", "entity" => H::FakeEntity.new("episode"),
        "reqdata" => reqdata }, h.rootctx)
      ctx.sources = sources
      v.PreSpec(ctx)
    }
    src = ProjectNameBinary.bytes("RIFF-CONTENT", { "type" => "audio/wav" })
    assert_nil run.call({ "audio" => src })
    assert_nil run.call({ "audio" => src }, { "strict" => true })
    assert_nil run.call({ "audio" => [src, "\x00\x01".b, "text"] })
    bad = run.call({ "audio" => 7 })
    assert_equal "validate_failed", bad.code
    assert_match(/audio to be file content/, bad.message)
    assert_match(/audio/, run.call({}).message)
    refute_includes JSON.generate(seen), "RIFF-CONTENT"

    %w[throw report].each do |mode|
      { "t" => 1, 5 => 2 }.each do |title, count|
        seen.clear
        out = run.call({ "audio" => 7 }, { "mode" => mode }, { "title" => title, "password" => "hunter22" })
        assert_equal mode == "report", out.nil?
        assert_equal [count], seen.map { |r| r["errs"].length }, mode
        assert_match(/audio to be file content/, seen[0]["errs"][0])
        assert_equal "[redacted]", seen[0]["data"]["password"]
      end
    end

    ctx = h.utility.make_context.call({ "opname" => "create", "entity" => H::FakeEntity.new("episode"),
      "reqdata" => { "title" => src },
      "point" => { "body" => { "kind" => "multipart",
        "fields" => [{ "name" => "audio", "binary" => true }, { "name" => "title" }] } } }, h.rootctx)
    assert_equal "binary_source_refused", ProjectNameUtilities.lift_sources(ctx).code
  end

  def test_validate_holds_an_action_to_what_its_own_route_takes
    skip_unless_feature("validate")
    h = harness([])
    v = ProjectNameFeatures.make_feature("validate")
    v.init(h.rootctx, { "active" => true })
    v.instance_variable_set(:@spec, { "episode" => {
      "op" => { "create" => { "`$OPEN`" => true, "title" => "`$STRING`" } },
      "action" => { "create" => { "publish" => { "title" => "`$ANY`", "shelf" => "`$STRING`" } } },
    } })
    [["publish", "shelf", nil], ["publish", "title", "shelf"], [nil, "shelf", "title"],
     ["copy", "title", nil]].each do |action, given, lacks|
      ctx = h.utility.make_context.call({ "opname" => "create", "entity" => H::FakeEntity.new("episode"),
        "reqdata" => { given => "a" }, "point" => action ? { "select" => { "$action" => action } } : {} }, h.rootctx)
      err = v.PreSpec(ctx)
      assert_equal lacks.nil?, err.nil?, "#{action} given #{given}"
      assert_includes err.message, "field #{lacks}" if lacks
    end
  end


  # === the test feature's byte store, at the mock transport ===

  FILE_POINT = {
    "parts" => ["doc", "{id}", "file"], "select" => { "$action" => "file", "exist" => ["id"] },
    "args" => { "params" => [{ "name" => "id", "reqd" => true }] }, "alias" => {},
  }.freeze
  READ_POINT = FILE_POINT.merge("response" => { "kind" => "raw", "media" => "text/plain", "binary" => true }).freeze
  WRITE_POINT = FILE_POINT.merge("body" => { "kind" => "raw", "media" => "text/plain", "binary" => true }).freeze
  CREATE_POINT = { "parts" => ["doc"], "args" => {}, "alias" => {},
    "body" => { "kind" => "multipart", "media" => "multipart/form-data",
      "fields" => [{ "name" => "file", "binary" => true }, { "name" => "title" }] } }.freeze
  STORE_CONFIG = { "entity" => { "doc" => { "op" => {
    "load" => { "points" => [{ "parts" => ["doc", "{id}"],
      "args" => { "params" => [{ "name" => "id", "reqd" => true }] } }, READ_POINT] },
    "update" => { "points" => [WRITE_POINT] },
    "create" => { "points" => [CREATE_POINT] },
  } } } }.freeze

  def store_seed
    { "entity" => { "doc" => { "d1" => { "title" => "t" } } },
      "binary" => { "doc" => { "d1" => { "file" => { "data" => "0123456789", "type" => "text/plain" } } } } }
  end

  def store(seeds)
    utility = ProjectNameUtility.new
    root = utility.make_context.call({ "client" => H::FakeClient.new({}), "utility" => utility,
      "config" => ProjectNameStruct.clone(STORE_CONFIG) }, nil)
    inst = ProjectNameFeatures.make_feature("test")
    inst.init(root, seeds)
    call = ->(opname, point, headers = {}, body = nil, explain = nil, match = { "id" => "d1", "$action" => "file" },
              data = { "$action" => "file" }) {
      ctx = utility.make_context.call({ "opname" => opname, "entity" => H::FakeEntity.new("doc"),
        "point" => ProjectNameStruct.clone(point), "reqmatch" => match, "reqdata" => data,
        "ctrl" => explain.nil? ? {} : { "explain" => explain } }, root)
      res, _err = utility.fetcher.call(ctx, "doc/d1/file", { "method" => "GET", "headers" => headers, "body" => body })
      res
    }
    [inst, call]
  end

  def body_of(res)
    stream = res["stream"]
    stream.nil? ? "" : stream.map(&:b).join.b
  end

  def test_store_a_read_answers_the_bytes_with_their_validators
    _inst, call = store(store_seed)
    res = call.call("load", READ_POINT)
    assert_equal 200, res["status"]
    assert_equal "0123456789", body_of(res)
    assert_equal "text/plain", res["headers"]["content-type"]
    assert_equal "10", res["headers"]["content-length"]
    assert_equal "bytes", res["headers"]["accept-ranges"]
    assert_equal 1, (res["headers"]["etag"] =~ /\A"[0-9a-f]{32}"\z/) ? 1 : 0
    assert_equal "sha-256=:#{[Digest::SHA256.digest('0123456789')].pack('m0')}:", res["headers"]["repr-digest"]
  end

  def test_store_one_range_answers_206_and_an_unsatisfiable_one_416
    _inst, call = store(store_seed)
    [
      ["bytes=2-4", 206, "234", "bytes 2-4/10"],
      ["bytes=7-", 206, "789", "bytes 7-9/10"],
      ["bytes=-3", 206, "789", "bytes 7-9/10"],
      ["bytes=8-20", 206, "89", "bytes 8-9/10"],
      ["bytes=-20", 206, "0123456789", "bytes 0-9/10"],
      ["bytes=10-", 416, "", "bytes */10"],
      ["bytes=-0", 416, "", "bytes */10"],
      ["bytes=4-2", 200, "0123456789", ""],
      ["bytes=0-1,4-5", 200, "0123456789", ""],
    ].each do |range, status, body, crange|
      res = call.call("load", READ_POINT, { "Range" => range })
      assert_equal status, res["status"], range
      assert_equal body, body_of(res), range
      assert_equal crange, res["headers"]["content-range"].to_s, range
      assert_equal body.length.to_s, res["headers"]["content-length"], range if status == 206
    end
  end

  def test_store_if_none_match_304_if_match_412_a_stale_if_range_the_whole
    _inst, call = store(store_seed)
    etag = call.call("load", READ_POINT)["headers"]["etag"]
    assert_equal 304, call.call("load", READ_POINT, { "if-none-match" => etag })["status"]
    assert_equal 304, call.call("load", READ_POINT, { "if-none-match" => "\"other\", W/#{etag}" })["status"]
    assert_equal 200, call.call("load", READ_POINT, { "if-none-match" => "\"other\"" })["status"]
    assert_equal 412, call.call("load", READ_POINT, { "if-match" => "\"other\"" })["status"]
    assert_equal 200, call.call("load", READ_POINT, { "if-match" => etag })["status"]
    assert_equal 412, call.call("load", READ_POINT, { "if-match" => "W/#{etag}" })["status"]
    assert_equal 200, call.call("load", READ_POINT, { "range" => "bytes=0-0", "if-range" => "\"other\"" })["status"]
    assert_equal 206, call.call("load", READ_POINT, { "range" => "bytes=0-0", "if-range" => etag })["status"]
  end

  def test_store_a_write_stores_the_bytes_honours_its_conditions_and_a_digest
    inst, call = store(store_seed)
    before = call.call("load", READ_POINT)["headers"]["etag"]
    assert_equal 412, call.call("update", WRITE_POINT, { "if-match" => "\"other\"" }, "x")["status"]
    assert_equal 412, call.call("update", WRITE_POINT, { "if-none-match" => "*" }, "x")["status"]
    assert_equal 400, call.call("update", WRITE_POINT, { "repr-digest" => "sha-256=:AAAA:" }, "x")["status"]

    put = call.call("update", WRITE_POINT, { "content-type" => "image/png", "if-match" => before }, "\x00\xff\x01".b)
    assert_equal 200, put["status"]
    assert_equal({ "title" => "t", "id" => "d1" }, put["json"].call)
    res = call.call("load", READ_POINT)
    assert_equal "\x00\xff\x01".b, body_of(res)
    assert_equal "image/png", res["headers"]["content-type"]
    refute_equal before, res["headers"]["etag"]

    sum = [Digest::SHA256.digest("abc")].pack("m0")
    assert_equal 200, call.call("update", WRITE_POINT, { "repr-digest" => "sha-256=:#{sum}:" },
      StringIO.new("abc"))["status"]
    assert_equal "abc", body_of(call.call("load", READ_POINT))
    assert_equal ["etag", "size", "type"], inst.slots["doc"]["d1"]["file"].keys.sort
  end

  def test_store_a_slot_never_written_or_of_a_missing_record_answers_404
    _inst, call = store({ "entity" => { "doc" => { "d1" => {} } } })
    assert_equal 404, call.call("load", READ_POINT)["status"]
    assert_equal 404, call.call("load", READ_POINT, { "if-match" => "*" })["status"]
    _none, nocall = store({ "entity" => { "doc" => {} } })
    assert_equal 404, nocall.call("update", WRITE_POINT, {}, "x")["status"]
  end

  def test_store_bytes_never_enter_a_record_or_the_explain_output
    inst, call = store(store_seed)
    explain = {}
    body_of(call.call("load", READ_POINT, {}, nil, explain))
    assert_equal inst.slots["doc"]["d1"]["file"], explain["test"]["slot"]
    assert_equal 10, explain["test"]["slot"]["size"]
    leaked = JSON.generate({ "explain" => explain, "slots" => inst.slots })
    refute_includes leaked, "0123456789"
  end

  def test_store_a_multipart_create_fills_the_slot_of_its_binary_field
    _inst, call = store({ "entity" => { "doc" => {} } })
    body = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.bin\"\r\n" \
      "Content-Type: image/png\r\n\r\n\x00PART\r\n--B\r\nContent-Disposition: form-data; " \
      "name=\"title\"\r\n\r\nT\r\n--B--\r\n"
    made = call.call("create", CREATE_POINT, { "content-type" => "multipart/form-data; boundary=B" },
      body.b, nil, {}, { "title" => "T", "id" => "d9" })
    assert_equal({ "title" => "T", "id" => "d9" }, made["json"].call)
    res = call.call("load", READ_POINT, {}, nil, nil, { "id" => "d9", "$action" => "file" })
    assert_equal "\x00PART".b, body_of(res)
    assert_equal "image/png", res["headers"]["content-type"]
  end

end
