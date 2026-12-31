# ProjectName SDK primary utility test
#
# Corpus sections run through the vendored omni runner, via the resolver
# in test/omni.rb (struct-runner shape over native voxgig_omni). The
# inline corpus engine this file used to carry is retired: omni resolves
# arguments, applies the null rules, and enforces out/err/match - the
# subjects below only adapt each utility's calling convention.
#
# Two conventions to know when adding a section:
#
# - Utilities that answer as a `return value, err` TUPLE go through
#   `unwrap`, which raises the err so omni can match it against `err:`
#   expectations. Utilities that answer bare values (or raise) are passed
#   straight in.
#
# - `match: {ctx: ...}` assertions read the LIVE context after the
#   subject ran - the resolver's ObjView takes care of presenting the
#   context object as the map omni walks, camelCase keys included.

require "minitest/autorun"
require "socket"
require "json"
require_relative "../ProjectName_sdk"
require_relative "omni"
require_relative "runner"

class PrimaryUtilityTest < Minitest::Test

  # Resolved against test/omni.rb's own directory, so the suite works
  # from any working directory.
  TEST_JSON_FILE = "../SDKREL/.sdk/test/test.json"

  # Sections deliberately left empty in the shared corpus
  # (.sdk/test/primary/<name>.aontu carries a PENDING header). Everything
  # else MUST contribute cases.
  PENDING = %w[
    fetcher makeFetchDef makeResult
    featureAdd featureHook featureInit
  ].freeze

  def setup
    @runner = ProjectNameOmni.make_runner(TEST_JSON_FILE, ProjectNameSDK.test(nil, nil))
    @run = @runner.call("primary")

    @spec = translated_corpus(@run[:spec])
    @runset = @run[:runset]
    @runsetflags = @run[:runsetflags]

    # Under the old inline runner the suite drove the SDK directly; under
    # omni the runpack's client is the provider wrapping it. This suite
    # treats the client as the SDK - so unwrap the real instance
    # (mirrors ts).
    @client = @run[:client][:sdk]
    @utility = @client.get_utility
  end

  # Run one corpus section, failing loudly when it would run ZERO cases.
  # A renamed section or a fixture that compiled to an empty `set` used
  # to pass silently, which defeats the point of a shared oracle. EVERY
  # corpus-backed test goes through here (mirrors ts).
  def runsection(name, subject)
    section = @spec.is_a?(Hash) ? @spec[name] : nil
    refute_nil section,
      "test corpus section '#{name}' missing - check the name against .sdk/test/primary/"
    basic = section.is_a?(Hash) ? section["basic"] : nil
    assert basic.is_a?(Hash) && basic["set"].is_a?(Array),
      "test corpus section '#{name}' has no basic.set list"
    if basic["set"].empty? && !PENDING.include?(name)
      flunk "test corpus section '#{name}' is EMPTY - zero cases would run; " \
            "add cases, or mark the fixture PENDING in .sdk/test/primary/"
    end
    @runset.call(basic, subject)
  end

  TRANSLATED = {}

  # What a case that gives no option expects: this SDK's own defaults, which
  # its project may set.
  def defaults(out, spec)
    out.to_h { |key, val| [key, val.is_a?(Hash) ? defaults(val, spec[key]) : spec[key]] }
  end

  # The options a case gives, by id or by a former path, where this SDK sets
  # them, with what make_options returns; an error naming an option by a
  # former name names it by today's. The corpus is frozen and shared, so this
  # is a copy of it, made once.
  def translated_corpus(corpus)
    TRANSLATED[corpus.object_id] ||= begin
      out = JSON.parse(JSON.generate(corpus))
      at = ->(node, keys) { keys.reduce(node) { |n, key| n.is_a?(Hash) ? n[key] : nil } }
      (out.is_a?(Hash) ? out : {}).each do |name, section|
        next unless section.is_a?(Hash)
        setup = at.call(section, %w[DEF setup])
        setup.each_key { |key| setup[key] = ProjectNameTestRunner.translated(setup[key]) } if setup.is_a?(Hash)
        section.each_value do |group|
          cases = group.is_a?(Hash) ? group["set"] : nil
          (cases.is_a?(Array) ? cases : []).each do |kase|
            [["ctx"], ["in"], %w[in config]].each do |keys|
              holder = at.call(kase, keys)
              if holder.is_a?(Hash) && holder["options"].is_a?(Hash)
                holder["options"] = ProjectNameTestRunner.translated(holder["options"])
              end
            end
            matched = at.call(kase, %w[match out])
            if name == "makeOptions" && !matched.nil?
              expected = ProjectNameTestRunner.translated(matched)
              given = [%w[in options], %w[in config options]].any? { |keys| !(at.call(kase, keys) || {}).empty? }
              kase["match"]["out"] = given ? expected : defaults(expected, ProjectNameSchema::OPTSPEC)
            end
            kase["err"] = ProjectNameTestRunner.renamed_text(kase["err"]) if kase["err"].is_a?(String)
          end
        end
      end
      out
    end
  end

  # `return value, err` tuple convention -> value-or-raise, omni's shape.
  def unwrap(pair)
    value, err = pair
    raise err unless err.nil?
    value
  end

  def err_from_map(m)
    return nil unless m.is_a?(Hash)
    msg = m["message"]
    return nil unless msg.is_a?(String) && !msg.empty?
    ProjectNameError.new(msg, code: m["code"] || "")
  end


  # === exists ===

  def test_exists
    assert @utility.clean, "clean should not be nil"
    assert @utility.done, "done should not be nil"
    assert @utility.make_error, "make_error should not be nil"
    assert @utility.feature_add, "feature_add should not be nil"
    assert @utility.feature_hook, "feature_hook should not be nil"
    assert @utility.feature_init, "feature_init should not be nil"
    assert @utility.fetcher, "fetcher should not be nil"
    assert @utility.make_fetch_def, "make_fetch_def should not be nil"
    assert @utility.make_context, "make_context should not be nil"
    assert @utility.make_options, "make_options should not be nil"
    assert @utility.make_request, "make_request should not be nil"
    assert @utility.make_response, "make_response should not be nil"
    assert @utility.make_result, "make_result should not be nil"
    assert @utility.make_point, "make_point should not be nil"
    assert @utility.make_spec, "make_spec should not be nil"
    assert @utility.make_url, "make_url should not be nil"
    assert @utility.param, "param should not be nil"
    assert @utility.prepare_auth, "prepare_auth should not be nil"
    assert @utility.prepare_body, "prepare_body should not be nil"
    assert @utility.prepare_headers, "prepare_headers should not be nil"
    assert @utility.prepare_method, "prepare_method should not be nil"
    assert @utility.prepare_params, "prepare_params should not be nil"
    assert @utility.prepare_path, "prepare_path should not be nil"
    assert @utility.prepare_query, "prepare_query should not be nil"
    assert @utility.result_basic, "result_basic should not be nil"
    assert @utility.result_body, "result_body should not be nil"
    assert @utility.result_headers, "result_headers should not be nil"
    assert @utility.transform_request, "transform_request should not be nil"
    assert @utility.transform_response, "transform_response should not be nil"
  end


  # === clean ===

  def test_clean_basic
    ctx = make_test_ctx(@client, @utility, nil)
    val = { "key" => "secret123", "name" => "test" }
    cleaned = @utility.clean.call(ctx, val)
    assert cleaned, "clean should return a value"
  end


  # === done ===

  def test_done_basic
    runsection("done", ->(ctx) { @utility.done.call(ctx) })
  end


  # === makeError ===

  def test_make_error_basic
    subject = lambda do |ctx, errmap = nil|
      err = errmap.is_a?(Hash) ? err_from_map(errmap) : nil
      # make_error raises the constructed exception on the default
      # (throw) path; omni matches it against the entry's err.
      @utility.make_error.call(ctx, err)
    end

    runsection("makeError", subject)
  end

  def test_make_error_no_throw
    ctx = make_test_full_ctx(@client, @utility)
    ctx.ctrl.throw_err = false
    ctx.result = ProjectNameResult.new({
      "ok" => false,
      "resdata" => { "id" => "safe01" },
    })

    # throw_err is false: make_error returns the bare result data instead
    # of raising (the result-object / no-throw escape hatch).
    out = @utility.make_error.call(ctx, ctx.make_error("test_code", "test message"))
    assert out.is_a?(Hash)
    assert_equal "safe01", out["id"]
  end


  # === featureAdd ===

  def test_feature_add_basic
    ctx = make_test_ctx(@client, @utility, nil)
    start_len = @client.features.length

    feature = ProjectNameBaseFeature.new
    @utility.feature_add.call(ctx, feature)

    assert_equal start_len + 1, @client.features.length
  end


  # === featureHook ===

  def test_feature_hook_basic
    hook_client = ProjectNameSDK.test(nil, nil)
    hook_utility = hook_client.get_utility
    ctx = make_test_ctx(hook_client, hook_utility, nil)

    called = false
    hook_feature = TestHookFeature.new { called = true }
    hook_client.features = [hook_feature]

    hook_utility.feature_hook.call(ctx, "TestHook")
    assert called, "hook should have been called"
  end


  # === featureInit ===

  def test_feature_init_basic
    init_client = ProjectNameSDK.test(nil, nil)
    init_utility = init_client.get_utility
    ctx = make_test_ctx(init_client, init_utility, nil)
    # The context reads the options it holds, not its client's table.
    ctx.optable = nil
    ctx.options = { "feature" => { "initfeat" => { "active" => true } } }

    called = false
    feature = TestInitFeature.new("initfeat", true) { called = true }
    init_utility.feature_init.call(ctx, feature)
    assert called, "init should have been called"
  end

  def test_feature_init_inactive
    init_client = ProjectNameSDK.test(nil, nil)
    init_utility = init_client.get_utility
    ctx = make_test_ctx(init_client, init_utility, nil)
    # The context reads the options it holds, not its client's table.
    ctx.optable = nil
    ctx.options = { "feature" => { "nofeat" => { "active" => false } } }

    called = false
    feature = TestInitFeature.new("nofeat", false) { called = true }
    init_utility.feature_init.call(ctx, feature)
    assert_equal false, called, "init should not have been called"
  end


  # === fetcher ===

  def test_fetcher_live
    calls = []
    live_client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "auth" => { "active" => false },
      # Concrete base: a live construction must satisfy any server
      # variables a templated base URL declares; a literal base sidesteps
      # the requirement.
      "base" => "http://localhost:8080",
      "system" => {
        "fetch" => lambda { |url, fetchdef|
          calls << { "url" => url, "init" => fetchdef }
          [{ "status" => 200, "statusText" => "OK" }, nil]
        },
      },
    }))
    live_utility = live_client.get_utility
    ctx = live_utility.make_context.call({
      "opname" => "load",
      "client" => live_client,
      "utility" => live_utility,
    }, nil)

    fetchdef = { "method" => "GET", "headers" => {} }
    _, err = live_utility.fetcher.call(ctx, "http://example.com/test", fetchdef)
    assert_nil err
    assert_equal 1, calls.length
    assert_equal "http://example.com/test", calls[0]["url"]
  end

  def test_fetcher_blocked_test_mode
    blocked_client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "auth" => { "active" => false },
      "base" => "http://localhost:8080",
      "system" => {
        "fetch" => lambda { |_url, _fetchdef| [{}, nil] },
      },
    }))
    blocked_client.mode = "test"

    blocked_utility = blocked_client.get_utility
    ctx = blocked_utility.make_context.call({
      "opname" => "load",
      "client" => blocked_client,
      "utility" => blocked_utility,
    }, nil)

    fetchdef = { "method" => "GET", "headers" => {} }
    _, err = blocked_utility.fetcher.call(ctx, "http://example.com/test", fetchdef)
    assert err, "expected blocked error"
    assert_includes err.to_s.downcase, "blocked"
  end

  # A Django route answers its slashless form with a relative Location. The
  # transport follows each hop, and answers a "manual" fetch with the 3xx.
  def test_fetcher_redirect
    seen = Queue.new
    moved = { "/redirect/r1" => [301, "/redirect/r1/"], "/redirect/r1/" => [308, "done"] }
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        sock = server.accept
        path = sock.gets.to_s.split(" ")[1].to_s
        nil until ["\r\n", "\n", nil].include?(sock.gets)
        seen << path
        hop = moved[path]
        body = path == "/redirect/r1/done" ? '{"id":"r1"}' : ""
        status = hop ? hop[0] : (body.empty? ? 404 : 200)
        sock.write("HTTP/1.1 #{status} X\r\n#{hop ? "Location: #{hop[1]}\r\n" : ""}" \
          "Content-Type: application/json\r\nContent-Length: #{body.bytesize}\r\n" \
          "Connection: close\r\n\r\n#{body}")
        sock.close
      end
    end
    base = "http://127.0.0.1:#{server.addr[1]}"
    # A project may start cache for every client, which would answer the second.
    live_client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => base, "auth" => { "active" => false },
      "feature" => { "cache" => { "active" => false } } }))
    live_utility = live_client.get_utility
    ctx = live_utility.make_context.call({
      "opname" => "load",
      "client" => live_client,
      "utility" => live_utility,
    }, nil)

    res, err = live_utility.fetcher.call(ctx, "#{base}/redirect/r1", { "method" => "GET", "headers" => {} })
    assert_nil err
    assert_equal 200, res["status"]
    assert_equal({ "id" => "r1" }, res["json"].call)
    assert_equal ["/redirect/r1", "/redirect/r1/", "/redirect/r1/done"], Array.new(seen.size) { seen.pop }

    res, err = live_utility.fetcher.call(ctx, "#{base}/redirect/r1",
      { "method" => "GET", "headers" => {}, "redirect" => "manual" })
    assert_nil err
    assert_equal 301, res["status"]
  ensure
    thread&.kill
    server&.close
  end

  REDIRECT_SECRET = "REDIRECT-SECRET-q7w3e9r1"
  REDIRECT_CREDENTIALS = %w[authorization cookie x-api-key private-token x-acme-auth].freeze

  # x-acme-auth is not a sensitive name: a credential by the value it holds.
  def redirect_headers
    {
      "authorization" => "Bearer #{REDIRECT_SECRET}",
      "cookie" => "sid=#{REDIRECT_SECRET}",
      "x-api-key" => REDIRECT_SECRET,
      "private-token" => "pt-12345",
      "x-acme-auth" => "v1 #{REDIRECT_SECRET}",
      "x-tenant" => "acme",
    }
  end

  # Records what reaches it, and answers a path in `routes` with its redirect.
  def redirect_listener(arrived, where, routes)
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        sock = server.accept
        method, path = sock.gets.to_s.split(" ")
        headers = {}
        while (line = sock.gets) && !["\r\n", "\n"].include?(line)
          name, value = line.chomp.split(":", 2)
          headers[name.downcase] = value.to_s.strip
        end
        sent = sock.read(headers["content-length"].to_i).to_s
        arrived << { "where" => where, "method" => method, "path" => path, "headers" => headers, "body" => sent }
        hop = routes[path]
        body = hop ? "" : '{"id":"r1"}'
        sock.write("HTTP/1.1 #{hop ? hop[0] : 200} X\r\n#{hop ? "Location: #{hop[1]}\r\n" : ""}" \
          "Content-Type: application/json\r\nContent-Length: #{body.bytesize}\r\n" \
          "Connection: close\r\n\r\n#{body}")
        sock.close
      end
    end
    [server, thread]
  end

  # The API's origin redirects; the other origin, another port, records what
  # reaches it. The secret is registered as a caller's is: as the client's
  # credential, or, where the client takes none, as a value to clean.
  def with_redirect_origins(options = {})
    arrived = Queue.new
    other, otherthread = redirect_listener(arrived, "other", {})
    otherbase = "http://127.0.0.1:#{other.addr[1]}"
    api, apithread = redirect_listener(arrived, "api", {
      "/out" => [302, "#{otherbase}/landed"],
      "/out307" => [307, "#{otherbase}/landed"],
      "/in" => [302, "/landed"],
    })
    apibase = "http://127.0.0.1:#{api.addr[1]}"
    keys = ProjectNameTestRunner.credential(REDIRECT_SECRET)
    clean = (options["clean"] || {}).merge(keys.empty? ? { "values" => [REDIRECT_SECRET] } : {})
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(
      { "base" => apibase, "auth" => { "active" => false } }.merge(keys).merge(options)
        .merge(clean.empty? ? {} : { "clean" => clean })))
    utility = client.get_utility
    ctx = utility.make_context.call({ "opname" => "load" }, client.get_root_ctx)
    fetch = lambda do |path, fetchdef|
      res, err = utility.fetcher.call(ctx, "#{apibase}#{path}", fetchdef)
      [res, err, Array.new(arrived.size) { arrived.pop }]
    end
    yield fetch
  ensure
    [otherthread, apithread].each { |t| t&.kill }
    [other, api].each { |s| s&.close }
  end

  def assert_redirect_other_origin(options)
    with_redirect_origins(options) do |fetch|
      res, err, arrived = fetch.call("/out", { "method" => "GET", "headers" => redirect_headers })
      assert_nil err
      assert_equal 200, res["status"]
      assert_equal ["api /out", "other /landed"], arrived.map { |a| "#{a['where']} #{a['path']}" }
      REDIRECT_CREDENTIALS.each do |name|
        refute_nil arrived[0]["headers"][name], "the API itself was not sent #{name}"
        assert_nil arrived[1]["headers"][name], "another origin was sent #{name}"
      end
      assert_equal "acme", arrived[1]["headers"]["x-tenant"]
      refute_includes arrived[1]["headers"].to_s, REDIRECT_SECRET
    end
  end

  def test_fetcher_redirect_other_origin_carries_no_credential
    assert_redirect_other_origin({})
  end

  def test_fetcher_redirect_other_origin_with_clean_off
    assert_redirect_other_origin({ "clean" => { "active" => false } })
  end

  def test_fetcher_redirect_same_origin_keeps_headers
    with_redirect_origins do |fetch|
      res, err, arrived = fetch.call("/in", { "method" => "GET", "headers" => redirect_headers })
      assert_nil err
      assert_equal 200, res["status"]
      assert_equal ["api /in", "api /landed"], arrived.map { |a| "#{a['where']} #{a['path']}" }
      (REDIRECT_CREDENTIALS + ["x-tenant"]).each do |name|
        refute_nil arrived[1]["headers"][name], "the same origin lost #{name}"
      end
    end
  end

  # A PUT follows nothing. A GET follows, and Net::HTTP sends the body it is given.
  def test_fetcher_redirect_body_stays_on_its_origin
    with_redirect_origins do |fetch|
      %w[PUT GET].each do |method|
        res, err, arrived = fetch.call("/out307",
          { "method" => method, "headers" => redirect_headers, "body" => "BODY-#{REDIRECT_SECRET}" })
        assert_nil err
        assert_equal 307, res["status"], method
        assert_equal ["api /out307"], arrived.map { |a| "#{a['where']} #{a['path']}" }, method
        assert_equal "BODY-#{REDIRECT_SECRET}", arrived[0]["body"]
      end
    end
  end

  # Nothing listens on port 9: a request the guard let through fails there.
  def test_fetcher_getonly_guard
    live_client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => "http://127.0.0.1:9", "auth" => { "active" => false } }))
    live_utility = live_client.get_utility
    ctx = live_utility.make_context.call({
      "opname" => "create",
      "client" => live_client,
      "utility" => live_utility,
    }, nil)
    url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"
    prior = ENV["VOXGIG_GETONLY_GUARD"]
    ENV["VOXGIG_GETONLY_GUARD"] = "TRUE"
    begin
      _, err = live_utility.fetcher.call(ctx, url, { "method" => "POST", "headers" => {} })
      assert_kind_of ProjectNameError, err
      assert_equal "fetch_getonly_block", err.code
      assert_includes err.msg, "[GET-ONLY GUARD] blocked POST /planet/p1"
      refute_includes err.msg, "GUARDKEY01"

      _, geterr = live_utility.fetcher.call(ctx, url, { "method" => "GET", "headers" => {} })
      assert geterr, "expected the GET to reach the closed port"
      refute_kind_of ProjectNameError, geterr
    ensure
      ENV["VOXGIG_GETONLY_GUARD"] = prior
    end
  end


  # === makeContext ===

  def test_make_context_basic
    subject = lambda do |vin|
      next nil unless vin.is_a?(Hash)

      ctx = @utility.make_context.call(vin, nil)
      out = { "id" => ctx.id }
      if ctx.op
        out["op"] = {
          "name" => ctx.op.name,
          "input" => ctx.op.input,
        }
      end
      out
    end

    runsection("makeContext", subject)
  end


  # === makeFetchDef ===

  def test_make_fetch_def_basic
    ctx = make_test_full_ctx(@client, @utility)
    ctx.spec = ProjectNameSpec.new({
      "base" => "http://localhost:8080",
      "prefix" => "/api",
      "path" => "items/{id}",
      "suffix" => "",
      "params" => { "id" => "item01" },
      "query" => {},
      "headers" => { "content-type" => "application/json" },
      "method" => "GET",
      "step" => "start",
    })
    ctx.result = ProjectNameResult.new({})

    fetchdef, err = @utility.make_fetch_def.call(ctx)
    assert_nil err, "should not be error: #{err}"
    assert_equal "GET", fetchdef["method"]
    url = fetchdef["url"] || ""
    assert_includes url, "/api/items/item01"
    assert_equal "application/json", fetchdef["headers"]["content-type"]
    assert_nil fetchdef["body"], "expected nil body"
  end

  def test_make_fetch_def_with_body
    ctx = make_test_full_ctx(@client, @utility)
    ctx.spec = ProjectNameSpec.new({
      "base" => "http://localhost:8080",
      "prefix" => "",
      "path" => "items",
      "suffix" => "",
      "params" => {},
      "query" => {},
      "headers" => {},
      "method" => "POST",
      "step" => "start",
      "body" => { "name" => "test" },
    })
    ctx.result = ProjectNameResult.new({})

    fetchdef, err = @utility.make_fetch_def.call(ctx)
    assert_nil err, "should not be error: #{err}"
    assert_equal "POST", fetchdef["method"]
    body_str = fetchdef["body"]
    assert body_str.is_a?(String), "expected body string, got #{body_str.class}"
    assert_includes body_str, "\"name\""
  end

  def test_make_fetch_def_compact_body
    ctx = make_test_full_ctx(@client, @utility)
    body = { "thing" => { "items" => [1, true, { "box" => "a  b" }] } }
    ctx.spec = ProjectNameSpec.new({
      "base" => "http://localhost:8080", "prefix" => "", "path" => "items", "suffix" => "",
      "params" => {}, "query" => {}, "headers" => {}, "method" => "POST", "step" => "start",
      "body" => body,
    })
    ctx.result = ProjectNameResult.new({})

    fetchdef, err = @utility.make_fetch_def.call(ctx)
    assert_nil err, "should not be error: #{err}"
    assert_equal '{"thing":{"items":[1,true,{"box":"a  b"}]}}', fetchdef["body"]
    assert_equal body, JSON.parse(fetchdef["body"])

    # A string or bytes on a point that declares no JSON body go as given.
    ["{\n  \"box\": 1\n}", "{\n  }".b].each do |given|
      ctx.spec.body = given
      fetchdef, err = @utility.make_fetch_def.call(ctx)
      assert_nil err, "should not be error: #{err}"
      assert_same given, fetchdef["body"]
    end
  end

  def test_make_fetch_def_number_digits
    ctx = make_test_full_ctx(@client, @utility)
    body = { "n" => [1234567.89, 0.1234567890123456, 9007199254740993] }
    ctx.spec = ProjectNameSpec.new({
      "base" => "http://localhost:8080", "prefix" => "", "path" => "items", "suffix" => "",
      "params" => {}, "query" => {}, "headers" => {}, "method" => "POST", "step" => "start",
      "body" => body,
    })
    ctx.result = ProjectNameResult.new({})

    fetchdef, err = @utility.make_fetch_def.call(ctx)
    assert_nil err, "should not be error: #{err}"
    assert_equal '{"n":[1234567.89,0.1234567890123456,9007199254740993]}', fetchdef["body"]
    assert_equal body, JSON.parse(fetchdef["body"])
  end


  # === makeOptions ===

  def test_make_options_basic
    subject = lambda do |vin|
      vin = {} unless vin.is_a?(Hash)
      # Test mode, so a case may leave out an option this SDK requires.
      options = (vin["options"] || {}).dup
      ProjectNameTestRunner.place(options, ProjectNameTestRunner.path_of("test.active"), true)
      ctx = @utility.make_context.call({
        "options" => options,
        "config" => vin["config"],
      }, nil)
      ctx.client = @client
      ctx.utility = @utility
      @utility.make_options.call(ctx)
    end

    runsection("makeOptions", subject)
  end


  # === makeRequest ===

  def test_make_request_basic
    runsection("makeRequest", ->(ctx) { unwrap(@utility.make_request.call(ctx)) })
  end


  # === makeResponse ===

  def test_make_response_basic
    runsection("makeResponse", ->(ctx) { unwrap(@utility.make_response.call(ctx)) })
  end


  # === makeResult ===

  def test_make_result_basic
    ctx = make_test_full_ctx(@client, @utility)
    ctx.spec = ProjectNameSpec.new({
      "base" => "http://localhost:8080",
      "prefix" => "/api",
      "path" => "items/{id}",
      "suffix" => "",
      "params" => { "id" => "item01" },
      "query" => {},
      "headers" => {},
      "method" => "GET",
      "step" => "start",
    })
    ctx.result = ProjectNameResult.new({
      "ok" => true,
      "status" => 200,
      "statusText" => "OK",
      "headers" => {},
      "resdata" => { "id" => "item01", "name" => "Test" },
    })

    result, err = @utility.make_result.call(ctx)
    assert_nil err, "expected no error, got: #{err}"
    assert_equal 200, result.status
  end

  def test_make_result_no_spec
    ctx = make_test_full_ctx(@client, @utility)
    ctx.spec = nil
    ctx.result = ProjectNameResult.new({
      "ok" => true,
      "status" => 200,
      "statusText" => "OK",
      "headers" => {},
    })

    _, err = @utility.make_result.call(ctx)
    assert err, "expected error for nil spec"
  end

  def test_make_result_no_result
    ctx = make_test_full_ctx(@client, @utility)
    ctx.spec = ProjectNameSpec.new({ "step" => "start" })
    ctx.result = nil

    _, err = @utility.make_result.call(ctx)
    assert err, "expected error for nil result"
  end


  # === makeSpec ===

  def test_make_spec_basic
    setup_opts = @spec.dig("makeSpec", "DEF", "setup", "a")
    spec_client = ProjectNameSDK.test(nil, setup_opts || {})

    subject = lambda do |ctx|
      ctx.client = spec_client
      ctx.options = spec_client.options
      unwrap(@utility.make_spec.call(ctx))
    end

    runsection("makeSpec", subject)
  end


  # === makePoint ===

  def test_make_point_basic
    # Driven from the corpus like every other section. The corpus asserts
    # refusals by code (`match: {out: {code: ...}}`), so an error is the
    # RESULT here - answered as its attribute map, because the vendored
    # runner's own errify keeps only {name,message} (see test/omni.rb).
    subject = lambda do |ctx|
      point, err = @utility.make_point.call(ctx)
      err.nil? ? point : ProjectNameOmni.errify(err)
    end

    runsection("makePoint", subject)
  end

  def test_make_point_single
    ctx = make_test_ctx(@client, @utility, nil)
    point = {
      "parts" => ["items", "{id}"],
      "args" => { "params" => [] },
      "params" => [],
      "alias" => {},
      "select" => {},
      "active" => true,
      "transform" => {},
    }
    ctx.op.points = [point]

    _, err = @utility.make_point.call(ctx)
    assert_nil err, "expected no error, got: #{err}"
    assert ctx.point, "expected point to be set"
  end


  # === makeUrl ===

  def test_make_url_basic
    subject = lambda do |ctx|
      ctx.result = ProjectNameResult.new({}) unless ctx.result
      unwrap(@utility.make_url.call(ctx))
    end

    runsection("makeUrl", subject)
  end


  # === operator ===

  def test_operator_basic
    subject = lambda do |vin|
      vin = {} unless vin.is_a?(Hash)
      op = ProjectNameOperation.new(vin)
      {
        "entity" => op.entity,
        "name" => op.name,
        "input" => op.input,
        "points" => op.points,
      }
    end

    runsection("operator", subject)
  end


  # === param ===

  def test_param_basic
    # The corpus names the parameter; param takes its record.
    runsection("param", ->(ctx, name = nil) {
      @utility.param.call(ctx, name.is_a?(String) ? { "name" => name } : name)
    })
  end


  # === prepareAuth ===

  def test_prepare_auth_basic
    # Read from the config, never from a probe: a probe that finds no
    # credential is the regression this section exists to catch.
    unless ProjectNameTestRunner.at_home(ProjectNameConfig.shared_config["options"] || {}).key?("auth")
      skip("this SDK's config declares no auth, so it places no credential")
    end

    # The case sends its key as given: a scheme that encodes or signs it cannot.
    setup = @spec.dig("prepareAuth", "DEF", "setup", "a") || {}
    setup_opts = ProjectNameTestRunner.keyed(setup, ProjectNameTestRunner::RAW)
    if setup_opts.nil?
      skip(ProjectNameTestRunner.keyed(setup).nil? ? ProjectNameTestRunner::UNKEYED : ProjectNameTestRunner::UNRAW)
    end
    auth_client = ProjectNameSDK.test(nil, setup_opts)

    # The client's own option table, scheme and all: the case's context
    # copied the suite client's table when it was made, so it drops that and
    # reads its client's.
    subject = lambda do |ctx|
      ctx.client = auth_client
      ctx.options = nil
      ctx.optable = nil
      unwrap(@utility.prepare_auth.call(ctx))
    end

    # The corpus writes the credential as `headers.authorization`: a
    # PLACEHOLDER each runner points at the container and name this API
    # actually uses.
    cred = auth_credential(auth_client)
    refute_nil cred, "prepare_auth placed no credential in headers or query"

    # An absent section is runsection's report to make.
    section = @spec.is_a?(Hash) ? @spec["prepareAuth"] : nil
    if section.is_a?(Hash) &&
       !("headers" == cred["where"] && "authorization" == cred["name"])
      # The corpus is shared by every test and frozen, so the retargeted
      # cases go into this test's own copy of the spec.
      @spec = @spec.merge(
        "prepareAuth" => section.merge("basic" => retarget_auth(section["basic"], cred)))
    end

    runsection("prepareAuth", subject)
  end


  # === prepareBody ===

  def test_prepare_body_basic
    runsection("prepareBody", ->(ctx) { @utility.prepare_body.call(ctx) })
  end


  # === prepareHeaders ===

  def test_prepare_headers_basic
    runsection("prepareHeaders", ->(ctx) { @utility.prepare_headers.call(ctx) })
  end


  # === prepareMethod ===

  def test_prepare_method_basic
    runsection("prepareMethod", ->(ctx) { @utility.prepare_method.call(ctx) })
  end


  # === prepareParams ===

  def test_prepare_params_basic
    runsection("prepareParams", ->(ctx) { @utility.prepare_params.call(ctx) })
  end


  # === preparePath ===

  def test_prepare_path_basic
    runsection("preparePath", ->(ctx) { @utility.prepare_path.call(ctx) })
  end

  def test_prepare_path_single
    ctx = make_test_full_ctx(@client, @utility)
    ctx.point = {
      "parts" => ["items"],
      "args" => { "params" => [] },
    }

    path = @utility.prepare_path.call(ctx)
    assert_equal "items", path
  end


  # === prepareQuery ===

  def test_prepare_query_basic
    runsection("prepareQuery", ->(ctx) { @utility.prepare_query.call(ctx) })
  end


  # === resultBasic ===

  def test_result_basic_basic
    subject = lambda do |ctx|
      result = @utility.result_basic.call(ctx)
      out = {
        "status" => result.status,
        "statusText" => result.status_text,
      }
      out["err"] = { "message" => result.err.to_s } if result.err
      out
    end

    runsection("resultBasic", subject)
  end


  # === resultBody ===

  def test_result_body_basic
    runsection("resultBody", ->(ctx) { @utility.result_body.call(ctx) })
  end


  # === body codecs ===

  # A codec section a project's corpus has not pulled yet is skipped, as is
  # one for a codec this SDK was generated without: its model has no such point.
  def runcodec(name, kind, codec, subject)
    section = @spec.is_a?(Hash) && @spec[name].is_a?(Hash) ? @spec[name][kind] : nil
    skip "this project's test.json has no #{name}.#{kind} section" if section.nil?
    unless codec.nil? || (@utility.codec.is_a?(Hash) && @utility.codec[codec].respond_to?(:call))
      skip "this SDK was generated without a #{codec} codec"
    end
    assert section["set"].is_a?(Array) && !section["set"].empty?,
      "test corpus section '#{name}.#{kind}' is EMPTY"
    @runset.call(section, subject)
  end

  def unlatin1(text)
    text.encode(Encoding::ISO_8859_1).b
  end

  # `source$` is a source built by binary.bytes, `bytes$` bytes; both latin1.
  # Ruby has no platform blob, so a `blob` source is built from its bytes.
  def sourced(val)
    return val.map { |item| sourced(item) } if val.is_a?(Array)
    return val unless val.is_a?(Hash)
    if val["source$"].is_a?(String)
      return @client.binary.bytes(unlatin1(val["source$"]), { "name" => val["name"], "type" => val["type"] })
    end
    return unlatin1(val["bytes$"]) if val["bytes$"].is_a?(String)
    val.each_with_object({}) { |(k, v), out| out[k] = sourced(v) }
  end

  def latin1(body)
    return body unless body.is_a?(String) && body.encoding == Encoding::BINARY
    body.dup.force_encoding(Encoding::ISO_8859_1).encode(Encoding::UTF_8)
  end

  %w[form multipart raw].each do |kind|
    define_method("test_prepare_body_#{kind}") do
      subject = lambda do |ctx|
        ctx.utility = ProjectNameUtility.copy(ctx.utility)
        ctx.utility.multipart_boundary = ->(_ctx) { "BOUNDARY" }
        ctx.reqdata = sourced(ctx.reqdata)
        ctx.reqmatch = sourced(ctx.reqmatch)
        ctx.spec = ProjectNameSpec.new({ "headers" => {} })
        body = @utility.prepare_body.call(ctx)
        raise body if body.is_a?(ProjectNameError)
        type = ctx.spec.headers["content-type"]
        type.nil? ? { "body" => latin1(body) } : { "type" => type, "body" => latin1(body) }
      end
      runcodec("prepareBody", kind, "raw" == kind ? nil : kind, subject)
    end
  end

  def test_result_body_raw
    subject = lambda do |ctx|
      ctx.response.body = sourced(ctx.response.body)
      @utility.result_body.call(ctx)
      raise ctx.result.err if ctx.result.err.is_a?(Exception)
      transfer = ctx.ctrl.transfer
      transfer["bytes"] = latin1(transfer["bytes"]) if transfer.is_a?(Hash) && transfer.key?("bytes")
      ctx.result
    end
    runcodec("resultBody", "raw", "raw", subject)
  end

  def test_make_fetch_def_encoded
    subject = lambda do |ctx|
      ctx.spec.body = sourced(ctx.spec.body)
      utility = ProjectNameUtility.copy(@utility)
      utility.make_url = ->(c) { [c.spec.url, nil] }
      ctx.utility = utility
      fetchdef = unwrap(utility.make_fetch_def.call(ctx))
      fetchdef.merge("body" => latin1(fetchdef["body"]))
    end
    runcodec("makeFetchDef", "encoded", nil, subject)
  end

  # `spec$` names the context's spec by the fields the corpus gives it: the
  # rest of a spec object is its defaults, which the corpus does not write.
  def test_clean_binary
    subject = lambda do |ctx, val|
      ctx.spec.body = sourced(ctx.spec.body) unless ctx.spec.nil?
      target = "spec$" == val ? { "headers" => ctx.spec.headers, "body" => ctx.spec.body } : sourced(val)
      ctx.utility.clean.call(ctx, target)
    end
    runcodec("clean", "binary", nil, subject)
  end

  %w[text link].each do |kind|
    define_method("test_clean_#{kind}") do
      runcodec("clean", kind, nil, ->(held) { @utility.clean.call(holding(held), held["value"]) })
    end
  end

  # The clean settings a case is written for, whatever this project sets.
  CLEANING = {
    "active" => true, "hint" => 0, "mask" => "[redacted]", "min" => 4,
    "keys" => %w[key secret token refresh password passwd authorization cookie credential signature],
  }.freeze

  # A call that holds what a case says it does: its client's clean settings, the
  # places of its entity's links, the entity's data, and the answer.
  def holding(held)
    settings = ProjectNameTestRunner.translated({ "clean" => CLEANING.merge(held["clean"] || {}) })
    ctx = ProjectNameContext.new({
      "cleancfg" => ProjectNameSDK.test(nil, settings).get_root_ctx.cleancfg,
      "config" => { "entity" => { "file" => { "links" => held["links"] } } },
      "entity" => HeldEntity.new(held["data"]),
      "result" => held["result"] && ProjectNameResult.new(held["result"]),
      "response" => held["response"] && ProjectNameResponse.new(held["response"]),
    })
    ctx.reqdata = held["reqdata"]
    ctx
  end

  class HeldEntity
    def initialize(data)
      @_data = data
    end

    def get_name
      "file"
    end
  end


  # === resultHeaders ===

  def test_result_headers_basic
    runsection("resultHeaders", ->(ctx) { @utility.result_headers.call(ctx) })
  end


  # === transformRequest ===

  def test_transform_request_basic
    runsection("transformRequest", ->(ctx) { @utility.transform_request.call(ctx) })
  end


  # === transformResponse ===

  def test_transform_response_basic
    runsection("transformResponse", ->(ctx) { @utility.transform_response.call(ctx) })
  end


  private

  # === Helper: make_test_ctx ===
  def make_test_ctx(client, utility, overrides)
    ctxmap = {
      "opname" => "load",
      "client" => client,
      "utility" => utility,
    }
    if overrides
      overrides.each { |k, v| ctxmap[k] = v }
    end
    utility.make_context.call(ctxmap, client.get_root_ctx)
  end

  # Where this SDK's prepare_auth actually puts the credential: the name is
  # the API's OWN scheme name, not always `authorization`, so it is
  # discovered by running prepare_auth once.
  def auth_credential(client)
    utility = client.get_utility
    ctx = make_test_ctx(client, utility, nil)
    ctx.spec = ProjectNameSpec.new({ "headers" => {}, "query" => {}, "step" => "s" })
    _, err = utility.prepare_auth.call(ctx)
    return nil unless err.nil?
    ["headers", "query"].each do |where|
      # A cookie credential rides the header bag, because a cookie IS a header.
      bag = "query" == where ? ctx.spec.query : ctx.spec.headers
      bag.each { |name, _value| return { "where" => where, "name" => name } }
    end
    nil
  end

  # Rename the corpus's `headers` bag to the real container, and the
  # `authorization` key inside it to the real credential name. Applied only
  # to the prepareAuth section, so real header assertions elsewhere are
  # untouched.
  def retarget_auth(node, cred)
    return node.map { |child| retarget_auth(child, cred) } if node.is_a?(Array)
    return node unless node.is_a?(Hash)

    out = {}
    node.each do |key, value|
      if "headers" == key
        bag = {}
        (value.is_a?(Hash) ? value : {}).each do |bagkey, bagvalue|
          name = "authorization" == bagkey ? cred["name"] : bagkey
          bag[name] = retarget_auth(bagvalue, cred)
        end
        out[cred["where"]] = bag
      else
        out[key] = retarget_auth(value, cred)
      end
    end
    out
  end

  # === Helper: make_test_full_ctx ===
  def make_test_full_ctx(client, utility)
    ctx = make_test_ctx(client, utility, nil)
    ctx.point = {
      "parts" => ["items", "{id}"],
      "args" => { "params" => [{ "name" => "id", "reqd" => true }] },
      "params" => ["id"],
      "alias" => {},
      "select" => {},
      "active" => true,
      "transform" => {},
    }
    ctx.match = { "id" => "item01" }
    ctx.reqmatch = { "id" => "item01" }
    ctx
  end
end


# === Test hook feature for featureHook test ===
class TestHookFeature < ProjectNameBaseFeature
  def initialize(&hook_fn)
    super()
    @hook_fn = hook_fn
  end

  def TestHook(ctx)
    @hook_fn.call if @hook_fn
  end
end


# === Test init feature for featureInit test ===
class TestInitFeature < ProjectNameBaseFeature
  def initialize(name, active, &init_fn)
    super()
    @name = name
    @active = active
    @init_fn = init_fn
  end

  def get_name; @name; end
  def get_active; @active; end

  def init(ctx, options)
    @init_fn.call if @init_fn
  end
end
