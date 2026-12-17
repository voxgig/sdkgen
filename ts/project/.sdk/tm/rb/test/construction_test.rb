# ProjectName SDK construction test
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

require "minitest/autorun"
require "uri"
require_relative "../ProjectName_sdk"
require_relative "runner"

class ConstructionTest < Minitest::Test
  RUNNER = ProjectNameTestRunner

  CONFIG = {
    "main" => { "name" => "Probe" },
    "feature" => { "secrets" => {}, "test" => {} },
    "options" => RUNNER.at_path({
      "base" => "https://{region}.api.example.test",
      "server" => { "region" => "eu" },
    }),
    "servers" => [
      { "name" => "production", "url" => "https://{region}.api.example.test",
        "variables" => { "region" => "eu" } },
      { "name" => "sandbox", "url" => "https://sandbox.example.test" },
    ],
    "credential" => [RUNNER.path_of("apikey"), RUNNER.path_of("secret")],
  }.freeze

  # The config's options where the generator sets them.
  CONFIGURED = RUNNER.at_home(ProjectNameConfig.shared_config["options"] || {})

  def construct(options)
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({ "options" => RUNNER.at_path(options), "config" => CONFIG }, nil)
    ctx.client = client
    ctx.utility = utility
    RUNNER.at_home(utility.make_options.call(ctx))
  end

  def refused(options, code, *words)
    err = assert_raises(ProjectNameError) { construct(options) }
    assert_equal code, err.code, err.message
    words.each { |word| assert_includes err.message, word }
  end

  def test_construction_refuses_a_client_with_no_credential
    both = "#{RUNNER.path_of("apikey")} and #{RUNNER.path_of("secret")} options"
    refused({}, "auth_required", both, "\"#{RUNNER.path_of("auth")}\" => nil")
    refused({ "apikey" => "k1" }, "auth_required", "the #{RUNNER.path_of("secret")} option")
    refused({ "apikey" => "k1", "secret" => "" }, "auth_required", "the #{RUNNER.path_of("secret")} option")
    refused({ "feature" => { "secrets" => { "active" => false } } }, "auth_required")
  end

  def test_construction_exemptions
    [
      { "apikey" => "k1", "secret" => "s1" },
      { "auth" => nil },
      { "test" => { "active" => true } },
      { "feature" => { "test" => { "active" => true } } },
      { "feature" => { "secrets" => { "active" => true } } },
    ].each { |options| assert_kind_of Hash, construct(options) }
  end

  def test_construction_names_a_server
    [
      [{ "server" => "sandbox" }, "https://sandbox.example.test"],
      [{ "server" => "production" }, "https://eu.api.example.test"],
      [{ "server" => "sandbox", "base" => "http://localhost:9000" }, "http://localhost:9000"],
      [{}, "https://eu.api.example.test"],
      [{ "server" => { "region" => "us" } }, "https://us.api.example.test"],
    ].each do |options, base|
      assert_equal base, construct(options.merge("auth" => nil))["base"], options.inspect
    end
    refused({ "auth" => nil, "server" => "prod" }, "server_unknown", "'prod'", "production, sandbox")
    refused({ "auth" => nil, "server" => "prod", "test" => { "active" => true } }, "server_unknown")
  end

  def test_construction_refuses_an_unfillable_server_variable
    refused({ "auth" => nil, "server" => { "region" => "" } }, "server_var_required",
      "the server variable 'region' is required", "https://{region}.api.example.test")
    assert_equal "https://test-region.api.example.test",
      construct({ "server" => { "region" => "" }, "test" => { "active" => true } })["base"]
  end

  def test_construction_refuses_an_invalid_option
    refused({ "auth" => nil, "base" => { "zz" => "ZZVALUE1" } }, "options_invalid", "base", "ZZVALUE1")
    err = assert_raises(ProjectNameError) do
      construct({ "apikey" => "ZZSECRET1", "secret" => "s1", "base" => { "zz" => "ZZSECRET1" } })
    end
    assert_equal "options_invalid", err.code, err.message
    refute_includes err.message + err.full_message, "ZZSECRET1"
  end

  class Carrier
    def get_name
      "nosuch"
    end
  end

  def test_construction_refuses_a_feature_the_sdk_does_not_generate
    on = { "active" => true }
    refused({ "auth" => nil, "feature" => { "nosuch" => on } }, "feature_unknown",
      "no feature is named 'nosuch'", "the SDK generates secrets, test")
    refused({ "auth" => nil, "feature" => [on.merge("name" => "nosuch")] }, "feature_unknown", "'nosuch'")
    refused({ "feature" => { "nosuch" => on, "secrets" => on } }, "feature_unknown", "'nosuch'")
    refused({ "auth" => nil, "clean" => { "values" => "nosuch" }, "feature" => { "nosuch" => on } },
      "feature_unknown", "no feature is named '[redacted]'")
    assert_kind_of Hash, construct({ "auth" => nil, "feature" => { "nosuch" => { "active" => false } } })
    assert_kind_of Hash, construct({ "auth" => nil, "feature" => { "nosuch" => {} } })
    carried = { "auth" => nil, "feature" => { "nosuch" => on }, "extend" => [Carrier.new] }
    if ProjectNameUtilities::OPTION["extend"]["retired"].nil?
      assert_kind_of Hash, construct(carried)
    else
      refused(carried, "option_retired", "the extend option is retired")
    end
  end

  # A base of its own, so the client takes the first scheme, not a server's.
  KEYLESS_BASE = "https://keyless.example.test"

  # A client built with no credential, outside test mode, as this SDK's config
  # describes it: created, with its one request carrying none, unless the
  # project requires the credential, when construction is refused.
  def test_construction_keyless
    config = ProjectNameConfig.shared_config
    options = CONFIGURED
    scheme = (config["schemes"] || [])[0] || {}
    credential = scheme["credential"].is_a?(Array) ? scheme["credential"] : (config["credential"] || [])
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : (options["auth"] || {})
    skip("keyless: skipped, the first scheme signs, which the hmac feature does") if "hmac" == scheme["kind"]
    if %w[apikey secret].any? { |name| options[name].is_a?(String) && !options[name].empty? }
      skip("keyless: skipped, this SDK's config sets a credential")
    end

    sent = []
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      given = (fetchdef || {})["headers"] || {}
      sent << { url: fullurl, headers: given.to_h { |k, v| [k.to_s.downcase, v.to_s] } }
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    opts = { "base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher } }

    unless credential.empty?
      err = assert_raises(ProjectNameError) { ProjectNameSDK.new(RUNNER.at_path(opts)) }
      assert_equal "auth_required", err.code, err.message
      (credential + ["\"#{RUNNER.path_of("auth")}\" => nil"]).each { |name| assert_includes err.message, name }
      assert_empty sent, "a refused client sent a request"
      puts "keyless: refused without #{credential.join(", ")}"
      return
    end

    res = ProjectNameSDK.new(RUNNER.at_path(opts)).direct({ "path" => "/keyless", "method" => "GET" })
    assert_equal true, res["ok"], "the request failed: #{res["err"].inspect}"
    assert_equal 1, sent.length, "one request"

    seen = sent[0].inspect
    name = auth["name"].is_a?(String) ? auth["name"] : ""
    where = auth["in"].is_a?(String) && !auth["in"].empty? ? auth["in"] : "header"
    ["authorization", "cookie", "header" == where ? name.downcase : ""].each do |header|
      refute sent[0][:headers].key?(header), "#{header} was sent: #{seen}"
    end
    refute(sent[0][:headers].values.any? { |v| v =~ /\A(basic|bearer)\b/i }, "a credential header was sent: #{seen}")
    if "query" == where && !name.empty?
      query = URI.decode_www_form(URI.parse(sent[0][:url]).query || "").map(&:first)
      refute_includes query, name, "the credential parameter was sent: #{seen}"
    end
    puts "keyless: sent 1 request, no credential"
  end

  # The keyless client's request answered 401, through the steps an operation
  # takes from its point to its response: the error names the options the
  # scheme takes that the client has not set, and only those. With auth
  # switched off it says that, and with a credential it reads as it always has.
  def test_construction_keyless_401
    config = ProjectNameConfig.shared_config
    options = CONFIGURED
    scheme = (config["schemes"] || [])[0] || {}
    credential = scheme["credential"].is_a?(Array) ? scheme["credential"] : (config["credential"] || [])
    needs = scheme["needs"].is_a?(Array) ? scheme["needs"] : (config["needs"] || [])
    skip("keyless: skipped, the first scheme signs, which the hmac feature does") if "hmac" == scheme["kind"]
    if %w[apikey secret].any? { |name| options[name].is_a?(String) && !options[name].empty? }
      skip("keyless: skipped, this SDK's config sets a credential")
    end

    # What the transport was given last, by lower-cased name.
    given = {}
    fetcher = lambda do |_ctx, _fullurl, fetchdef|
      given = ((fetchdef || {})["headers"] || {}).to_h { |k, v| [k.to_s.downcase, v.to_s] }
      [{ "status" => 401, "statusText" => "Unauthorized", "headers" => { "content-type" => "application/json" },
         "json" => -> { {} }, "body" => "{}" }, nil]
    end
    point = { "parts" => [], "args" => { "params" => [] }, "params" => [], "alias" => {}, "transform" => {} }

    answer = lambda do |set|
      client = ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher } }.merge(set)))
      utility = client.get_utility
      ctx = utility.make_context.call({ "opname" => "list", "point" => point }, client.get_root_ctx)
      [utility.make_spec, utility.make_request, utility.make_response].each do |step|
        _, err = step.call(ctx)
        raise err unless err.nil?
      end
      err = ctx.result&.err
      assert_equal "request_status", err.respond_to?(:code) ? err.code : nil, err.to_s
      assert_equal 401, ctx.result.status
      err.to_s
    end

    bare = "request: 401: Unauthorized"
    named = needs.join(" and ")
    unset = ->(names) { ": the #{names.join(" and ")} #{1 < names.length ? "options are" : "option is"} not set" }
    if credential.empty?
      assert_equal(needs.empty? ? bare : bare + unset.call(needs), answer.call({}))
      puts "keyless: 401 names #{needs.empty? ? "no option" : named}"
      if 1 < needs.length
        assert_equal(bare + unset.call(needs.take(1)), answer.call(needs.drop(1).to_h { |name| [RUNNER.home_of(name), "k1"] }))
        puts "keyless: 401 with #{needs.drop(1).join(" and ")} set names #{needs.first}"
      end
    end
    unless needs.empty?
      assert_equal "#{bare}: auth is switched off for this client", answer.call({ "auth" => nil })
      puts "keyless: 401 with auth off says so"
    end
    keyed = answer.call((needs.empty? ? ["apikey"] : needs).to_h { |name| [RUNNER.home_of(name), "k1"] })
    assert_equal bare, keyed
    puts "keyless: 401 with a credential reads #{keyed}"
    return unless credential.empty?

    # The caller's own header under the scheme's name, its first letter upper
    # case: where it went out, the refusal names no option.
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : (options["auth"] || {})
    # The config omits the name where it is the default.
    lower = auth["name"].is_a?(String) ? auth["name"].downcase : (needs.empty? ? "" : "authorization")
    where = auth["in"].is_a?(String) && !auth["in"].empty? ? auth["in"] : "header"
    if "header" != where || lower.empty?
      puts "keyless: 401 with the caller's own header: none, the scheme places no header"
      return
    end
    own = lower[0].upcase + lower[1..]
    sent = read = removed = 0
    [{}, { "auth" => nil }].each do |off|
      said = answer.call({ "headers" => { own => "OWN01" } }.merge(off))
      if "OWN01" == given[lower]
        sent += 1
        assert_equal bare, said, "#{own} went out, yet the refusal reads: #{said}"
        read += 1
      else
        removed += 1
        assert(needs.empty? || said.start_with?("#{bare}: "), said)
      end
    end
    puts "keyless: 401 with the caller's own header: sent #{sent}, bare #{read}" \
      "#{removed.positive? ? ", removed #{removed}" : ""}"
  end

  # A client that records each request it sends, by its URL and the probe
  # headers it carries.
  def probe_client(sent)
    fetcher = lambda do |_ctx, fullurl, fetchdef|
      given = (fetchdef || {})["headers"] || {}
      sent << [fullurl.to_s,
        given.keys.map { |k| k.to_s.downcase }.select { |k| k.start_with?("x-probe-") }.sort]
      [{ "status" => 200, "statusText" => "OK", "headers" => {}, "json" => -> { {} }, "body" => "{}" }, nil]
    end
    # A base of the client's own: a write into the constant would move the
    # expected URL with it.
    client = ProjectNameSDK.new(RUNNER.at_path({ "base" => KEYLESS_BASE.dup, "auth" => nil,
      "headers" => { "x-probe-a" => "1" }, "utility" => { "fetcher" => fetcher } }))
    url = "https://keyless.example.test/probe"
    call = lambda do
      assert_equal true, client.direct({ "path" => "/probe", "method" => "GET" })["ok"]
      assert_equal [url, ["x-probe-a"]], sent.last, "a write reached the request"
    end
    [client, call]
  end

  # The client's options are a copy made on each read, and its root
  # context's a copy of its own: a write into either, a string's included,
  # changes no request, and neither takes another map.
  def test_construction_the_options_take_no_write
    sent = []
    client, call = probe_client(sent)
    call.call
    ProjectNameStruct.getpath(client.options, RUNNER.path_of("headers"))["x-probe-b"] = "2"
    ProjectNameStruct.getpath(client.options, RUNNER.path_of("base")) << "/x"
    call.call
    assert_nil ProjectNameStruct.getpath(client.options, RUNNER.path_of("headers"))["x-probe-b"],
      "a write stayed in the client options"
    assert_raises(NoMethodError) { client.options = RUNNER.at_path({ "headers" => { "x-probe-c" => "3" } }) }
    root = client.get_root_ctx
    ProjectNameStruct.getpath(root.options, RUNNER.path_of("headers"))["x-probe-d"] = "4"
    ProjectNameStruct.getpath(root.options, RUNNER.path_of("base")) << "/y"
    call.call
    refused = assert_raises(FrozenError) { root.options = RUNNER.at_path({ "headers" => { "x-probe-e" => "5" } }) }
    assert_includes refused.message, "fixed at construction"
    call.call
  end

  # The client reads its options once, from a map of its own that options_map
  # copies: a write into the copy, at any depth or into a string, changes no
  # request.
  def test_construction_a_write_into_the_options_changes_no_request
    sent = []
    client, call = probe_client(sent)
    call.call
    copy = client.options_map
    ProjectNameStruct.getpath(copy, RUNNER.path_of("headers"))["x-probe-b"] = "2"
    ProjectNameStruct.getpath(copy, RUNNER.path_of("base")) << "/written"
    call.call
    *up, key = RUNNER.path_of("base").split(".")
    (up.empty? ? copy : ProjectNameStruct.getpath(copy, up.join(".")))[key] = "https://written.example.test"
    call.call
    assert_equal 3, sent.length
    held = ProjectNameStruct.getpath(client.options_map, RUNNER.path_of("headers")) || {}
    assert_equal ["x-probe-a"], held.keys.select { |k| k.to_s.start_with?("x-probe-") }
    assert_equal "https://keyless.example.test", ProjectNameStruct.getpath(client.options_map, RUNNER.path_of("base"))
  end
end
