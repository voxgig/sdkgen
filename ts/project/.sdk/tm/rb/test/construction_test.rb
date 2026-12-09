# ProjectName SDK construction test
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

require "minitest/autorun"
require "uri"
require_relative "../ProjectName_sdk"

class ConstructionTest < Minitest::Test
  CONFIG = {
    "main" => { "name" => "Probe" },
    "feature" => { "secrets" => {}, "test" => {} },
    "options" => {
      "base" => "https://{region}.api.example.test",
      "server" => { "region" => "eu" },
    },
    "servers" => [
      { "name" => "production", "url" => "https://{region}.api.example.test",
        "variables" => { "region" => "eu" } },
      { "name" => "sandbox", "url" => "https://sandbox.example.test" },
    ],
    "credential" => ["apikey", "secret"],
  }.freeze

  def construct(options)
    client = ProjectNameSDK.test(nil, nil)
    utility = client.get_utility
    ctx = utility.make_context.call({ "options" => options, "config" => CONFIG }, nil)
    ctx.client = client
    ctx.utility = utility
    utility.make_options.call(ctx)
  end

  def refused(options, code, *words)
    err = assert_raises(ProjectNameError) { construct(options) }
    assert_equal code, err.code, err.message
    words.each { |word| assert_includes err.message, word }
  end

  def test_construction_refuses_a_client_with_no_credential
    refused({}, "auth_required", "apikey and secret options", "\"auth\" => nil")
    refused({ "apikey" => "k1" }, "auth_required", "the secret option")
    refused({ "apikey" => "k1", "secret" => "" }, "auth_required", "the secret option")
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
    assert_kind_of Hash, construct({ "auth" => nil, "feature" => { "nosuch" => on }, "extend" => [Carrier.new] })
  end

  # A base of its own, so the client takes the first scheme, not a server's.
  KEYLESS_BASE = "https://keyless.example.test"

  # A client built with no credential, outside test mode, as this SDK's config
  # describes it: created, with its one request carrying none, unless the
  # project requires the credential, when construction is refused.
  def test_construction_keyless
    config = ProjectNameConfig.shared_config
    options = config["options"] || {}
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
      err = assert_raises(ProjectNameError) { ProjectNameSDK.new(opts) }
      assert_equal "auth_required", err.code, err.message
      (credential + ["\"auth\" => nil"]).each { |name| assert_includes err.message, name }
      assert_empty sent, "a refused client sent a request"
      puts "keyless: refused without #{credential.join(", ")}"
      return
    end

    res = ProjectNameSDK.new(opts).direct({ "path" => "/keyless", "method" => "GET" })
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
    options = config["options"] || {}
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
      client = ProjectNameSDK.new({ "base" => KEYLESS_BASE, "utility" => { "fetcher" => fetcher } }.merge(set))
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
        assert_equal(bare + unset.call(needs.take(1)), answer.call(needs.drop(1).to_h { |name| [name, "k1"] }))
        puts "keyless: 401 with #{needs.drop(1).join(" and ")} set names #{needs.first}"
      end
    end
    unless needs.empty?
      assert_equal "#{bare}: auth is switched off for this client", answer.call({ "auth" => nil })
      puts "keyless: 401 with auth off says so"
    end
    keyed = answer.call((needs.empty? ? ["apikey"] : needs).to_h { |name| [name, "k1"] })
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
end
