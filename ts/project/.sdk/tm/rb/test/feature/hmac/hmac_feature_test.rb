# Behavioural tests for the hmac feature: each request the transport sends is
# signed as the API's scheme describes, afresh on every attempt.

require "minitest/autorun"
require "base64"
require "erb"
require "json"
require "openssl"
require "socket"
require "stringio"
require "uri"

require_relative "../../../ProjectName_sdk"
require_relative "../../runner"

class HmacFeatureTest < Minitest::Test
  # The vendor's published example request, and the same request as a POST.
  VENDOR = {
    "id" => "api_0c169931aa624727a6d7202ab1e9d320",
    "secret" => "6bf6b48e1794489598bbef89aab69948",
    "nonce" => "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67",
    "now" => 1664932648,
    "base" => "https://api.payconex.net",
    "path" => "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1",
    "header" => 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ' \
                'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ' \
                'timestamp="1664932648", ' \
                'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"',
  }.freeze

  POSTED = {
    "body" => '{"url":"https://example.test/hook","events":["payment.created"]}',
    "header" => 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ' \
                'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ' \
                'timestamp="1664932648", ' \
                'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"',
  }.freeze

  # The vendor's format as the generator compiles it.
  VENDOR_FORMAT = {
    "header" => "authorization",
    "value" => ['Hmac id="', "id", '", nonce="', "nonce", '", timestamp="', "timestamp",
                '", response="', "signature", '"'],
    "sign" => ["", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""],
    "digest" => "sha256", "decode" => "utf8", "output" => "hex",
    "body" => { "digest" => "sha256", "output" => "hex" },
    "nonce" => { "bytes" => 32, "output" => "hex" },
    "time" => "unix", "path" => "path",
  }.freeze

  RFC4231_2 = {
    "key" => "Jefe",
    "data" => "what do ya want for nothing?",
    "sha256" => "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "sha512" => "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" \
                "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
  }.freeze

  SCHEME = (ProjectNameConfig.shared_config["schemes"] || []).find { |s| "hmac" == s["kind"] }

  NO_SCHEME = SCHEME.nil? ? "this SDK's API declares no hmac scheme" : nil

  NO_VENDOR = NO_SCHEME || (SCHEME["hmac"] == VENDOR_FORMAT ? nil :
                            "this SDK's hmac scheme does not sign as the vendor example does")

  HASHES = !SCHEME.nil? && (SCHEME["hmac"]["sign"] + SCHEME["hmac"]["value"]).include?("bodyhash")

  # Whether the project requires the credential of the set the scheme is sent alone in.
  REQUIRED = !SCHEME.nil? && !((((ProjectNameConfig.shared_config["sets"] || []).find do |s|
    (s["scheme"] || []).length == 1 && SCHEME["name"] == s["scheme"][0]["name"]
  end) || {})["credential"] || []).empty?

  # Each level answers as a logger does, so a log line reaches the sweep.
  class Sink
    attr_reader :records

    def initialize
      @records = []
    end

    def puts(line)
      @records << line
    end

    def to_proc
      ->(rec, *_rest) { @records << rec }
    end
  end

  def without(*names)
    features = ProjectNameConfig.shared_config["feature"] || {}
    missing = names.find { |n| !features.key?(n) }
    missing.nil? ? nil : "this SDK was generated without the #{missing} feature"
  end

  def skip_unless(reason)
    skip(reason) unless reason.nil?
  end

  # A client of the hmac scheme, in test mode unless told otherwise, whose
  # transport records what it is sent and answers with the statuses given.
  def client(feature: nil, statuses: nil, seam: nil, test: true, id: nil, secret: nil)
    sent = []
    statuses ||= [200]
    lock = Mutex.new
    fetch = lambda do |url, fetchdef|
      status = lock.synchronize do
        sent << { "url" => url, "method" => fetchdef["method"],
                  "headers" => (fetchdef["headers"] || {}).dup, "body" => fetchdef["body"] }
        statuses[[sent.length, statuses.length].min - 1]
      end
      [{ "status" => status, "statusText" => "", "headers" => { "content-type" => "application/json" },
         "json" => -> { { "id" => "i1" } }, "body" => '{"id":"i1"}' }, nil]
    end

    system = { "fetch" => fetch }.merge(
      seam.nil? ? { "now" => VENDOR["now"], "nonce" => VENDOR["nonce"] } : seam)
    sdk = ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "test" => { "active" => test },
      "base" => VENDOR["base"], "path" => { "prefix" => "", "suffix" => "" },
      "auth" => { "scheme" => SCHEME.nil? ? nil : SCHEME["name"] },
      "system" => system,
      "feature" => unmocked(feature.nil? ? { "hmac" => { "active" => true } } : feature),
    }.merge(ProjectNameTestRunner.credential(id.nil? ? VENDOR["id"] : id,
      secret.nil? ? VENDOR["secret"] : secret, SCHEME))))
    [sdk, sent]
  end

  # Test mode answers from the mock unless the test feature is switched off,
  # as these clients' own transport must answer.
  def unmocked(feature)
    carried = ProjectNameConfig.shared_config["feature"]
    return feature unless carried.is_a?(Hash) && carried.key?("test")
    return feature + [{ "name" => "test", "active" => false }] if feature.is_a?(Array)
    { "test" => { "active" => false } }.merge(feature)
  end

  def signed(sdk)
    sdk.instance_variable_get(:@_hmac)
  end

  # The client signing with the format given in place of its API's.
  def signing_as(sdk, format)
    sdk.features.find { |f| "hmac" == f.name }.instance_variable_set(:@format, format)
    sdk
  end

  def signed_parts(req)
    req["headers"]["authorization"].match(/nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"/)
      .captures
  end

  # What OpenSSL signs for a request the transport received, in the vendor's format.
  def verify(req, secret = VENDOR["secret"])
    nonce, timestamp, response = signed_parts(req)
    bodyhash = OpenSSL::Digest.new("SHA256").hexdigest((req["body"] || "").to_s)
    data = "#{req["method"]} #{URI.parse(req["url"]).path}\n#{nonce}\n#{timestamp}\n\n#{bodyhash}"
    assert_equal OpenSSL::HMAC.hexdigest("SHA256", secret, data), response
    nonce
  end

  # A local server recording each request into seen: a path in redirects
  # answers 307 to its location (/first to /second unless told otherwise),
  # anything else 200.
  def serving(redirects = { "/first" => "/second" }, seen = [])
    server = TCPServer.new("127.0.0.1", 0)
    base = "http://127.0.0.1:#{server.addr[1]}"
    thread = Thread.new do
      loop do
        sock = server.accept
        method, path = sock.gets.to_s.split(" ")
        headers = {}
        while (line = sock.gets) && line != "\r\n"
          name, value = line.chomp.split(":", 2)
          headers[name.downcase] = value.to_s.strip
        end
        length = headers["content-length"].to_i
        seen << { "url" => base + path, "method" => method, "headers" => headers,
                  "body" => 0 < length ? sock.read(length) : "" }
        sock.write(redirects.key?(path) ?
          "HTTP/1.1 307 Temporary Redirect\r\nLocation: #{redirects[path]}\r\nContent-Length: 0\r\n\r\n" :
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n\r\n{\"id\":\"i1\"}")
        sock.close
      rescue IOError, SystemCallError
        break
      end
    end
    yield base, seen
  ensure
    server&.close
    thread&.join(1)
  end

  def live_client(base)
    ProjectNameSDK.new(ProjectNameTestRunner.at_path({
      "test" => { "active" => false },
      "base" => base, "path" => { "prefix" => "", "suffix" => "" },
      "auth" => { "scheme" => SCHEME["name"] },
      "feature" => { "hmac" => { "active" => true } },
    }.merge(ProjectNameTestRunner.credential(VENDOR["id"], VENDOR["secret"], SCHEME))))
  end

  OPS = %w[create list load patch remove update].freeze

  # The first operation, of those named, that completes against a plain 200:
  # with no arguments, else with every path parameter its points declare. Where
  # none does, an error not the SDK's own, or nothing tried, fails the search.
  def usable_op(only = OPS)
    failures = []
    probe, = client(feature: {})
    entities = ProjectNameConfig.shared_config["entity"] || {}
    probe.class.instance_methods(false).select { |m| m.to_s =~ /\A[A-Z]/ }.sort.each do |attr|
      inst = begin
        probe.public_send(attr)
      rescue StandardError
        next
      end
      name = inst.respond_to?(:get_name) ? inst.get_name : nil
      opdefs = ((entities[name] || {})["op"]) || {}
      only.select { |o| opdefs.key?(o) }.each do |op|
        filled = {}
        (opdefs[op]["points"] || []).each do |point|
          ((((point || {})["args"] || {})["params"]) || []).each do |p|
            filled[p["name"]] = "p1" if p.is_a?(Hash) && p["name"].is_a?(String)
          end
        end
        [{}, filled].each do |match|
          begin
            fresh, = client(feature: {})
            fresh.public_send(attr).public_send(op, match.dup, {})
          rescue StandardError => e
            failures << e
            next
          end
          return ->(sdk) { sdk.public_send(attr).public_send(op, match.dup, {}) }
        end
      end
    end
    broken = failures.find { |e| !e.is_a?(ProjectNameError) }
    raise broken unless broken.nil?
    declared = entities.values.any? { |e| only.any? { |op| (e["op"] || {}).key?(op) } }
    assert !failures.empty? || !declared, "the search tried none of the operations this SDK declares"
    nil
  end

  def test_a_get_is_signed_as_the_vendor_example_is
    skip_unless(NO_VENDOR)
    sdk, sent = client
    res = sdk.direct({ "method" => "GET", "path" => VENDOR["path"] })
    assert_equal true, res["ok"], res["err"].to_s
    assert_equal VENDOR["header"], sent[0]["headers"]["authorization"]
    assert_equal({ "signed" => 1, "refused" => 0 }, signed(sdk))
  end

  def test_a_post_hashes_its_body_exactly_as_sent
    skip_unless(NO_VENDOR)
    sdk, sent = client
    res = sdk.direct({ "method" => "POST", "path" => VENDOR["path"], "body" => POSTED["body"] })
    assert_equal true, res["ok"], res["err"].to_s
    assert_equal POSTED["body"], sent[0]["body"]
    assert_equal POSTED["header"], sent[0]["headers"]["authorization"]

    [42, 2.5, true, false].each do |body|
      sdk, sent = client
      res = sdk.direct({ "method" => "POST", "path" => VENDOR["path"], "body" => body })
      assert_equal true, res["ok"], res["err"].to_s
      assert_equal body.to_s, sent[0]["body"]
      verify(sent[0])
    end
  end

  def test_an_untyped_body_is_signed_with_the_type_it_is_sent_with
    skip_unless(NO_SCHEME)
    serving do |base, seen|
      sdk = signing_as(live_client(base), VENDOR_FORMAT.merge(
        "sign" => ["", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", ""]))
      # The request reaches the signer untyped, whatever this SDK's default headers say.
      utility = sdk.instance_variable_get(:@_utility)
      signing = utility.fetcher
      utility.fetcher = ->(ctx, url, fetchdef) {
        signing.call(ctx, url, fetchdef.merge(
          "headers" => (fetchdef["headers"] || {}).reject { |k, _| "content-type" == k.to_s.downcase }))
      }
      res = sdk.direct({ "method" => "POST", "path" => "/typed", "body" => POSTED["body"] })
      assert_equal true, res["ok"], res["err"].to_s
      assert_equal 1, seen.length
      type = seen[0]["headers"]["content-type"]
      assert_equal "application/x-www-form-urlencoded", type
      nonce, timestamp, response = signed_parts(seen[0])
      assert_equal OpenSSL::HMAC.hexdigest("SHA256", VENDOR["secret"],
        "POST /typed\n#{type}\n#{nonce}\n#{timestamp}"), response
    end
  end

  def test_the_signing_primitive_meets_rfc_4231_test_case_2
    %w[sha256 sha512].each do |digest|
      mac = ProjectNameHmacFeature.hmac(digest, RFC4231_2["key"], RFC4231_2["data"])
      assert_equal RFC4231_2[digest], mac.unpack1("H*"), digest
    end
  end

  def test_a_hex_key_signs_as_the_bytes_it_spells
    skip_unless(NO_SCHEME)
    headers = [[RFC4231_2["key"], "utf8"], %w[4a656665 hex]].map do |secret, decode|
      sdk, sent = client(secret: secret)
      signing_as(sdk, VENDOR_FORMAT.merge("decode" => decode))
      res = sdk.direct({ "method" => "GET", "path" => VENDOR["path"] })
      assert_equal true, res["ok"], res["err"].to_s
      assert_equal({ "signed" => 1, "refused" => 0 }, signed(sdk), decode)
      verify(sent[0], RFC4231_2["key"])
      sent[0]["headers"]["authorization"]
    end
    assert_equal headers[0], headers[1]
  end

  def test_a_retry_is_signed_afresh_wherever_hmac_is_activated
    skip_unless(NO_SCHEME || without("retry"))
    retry_feature = { "name" => "retry", "active" => true, "delay" => { "min" => 1 }, "jitter" => false }
    signer = { "name" => "hmac", "active" => true }
    [[signer, retry_feature], [retry_feature, signer]].each do |feature|
      sdk, sent = client(feature: feature, statuses: [503, 200], seam: { "now" => VENDOR["now"] })
      res = sdk.direct({ "method" => "GET", "path" => VENDOR["path"] })
      assert_equal true, res["ok"], res["err"].to_s
      assert_equal 2, sent.length
      header = SCHEME["hmac"]["header"]
      refute_equal sent[0]["headers"][header], sent[1]["headers"][header], "one signature per attempt"
      refute_equal verify(sent[0]), verify(sent[1]) if NO_VENDOR.nil?
      assert_equal({ "signed" => 2, "refused" => 0 }, signed(sdk))
    end
  end

  def test_a_redirect_on_the_same_origin_is_signed_afresh_for_its_own_path
    skip_unless(NO_SCHEME)
    serving do |base, seen|
      sdk = signing_as(live_client(base), VENDOR_FORMAT)
      res = sdk.direct({ "method" => "GET", "path" => "/first" })
      assert_equal true, res["ok"], res["err"].to_s
      assert_equal %w[/first /second], seen.map { |req| URI.parse(req["url"]).path }
      refute_equal verify(seen[0]), verify(seen[1])
      assert_equal({ "signed" => 2, "refused" => 0 }, signed(sdk))
    end
  end

  def test_a_redirect_chain_that_has_left_its_first_origin_is_never_signed_again
    skip_unless(NO_SCHEME)
    routes = {}
    seen = []
    serving(routes, seen) do |home, _|
      serving(routes, seen) do |away, _|
        routes.merge!("/first" => "#{away}/second", "/second" => "/third", "/third" => "#{home}/fourth")
        sdk = signing_as(live_client(home), VENDOR_FORMAT)
        res = sdk.direct({ "method" => "GET", "path" => "/first" })
        assert_equal true, res["ok"], res["err"].to_s
        assert_equal ["#{home}/first", "#{away}/second", "#{away}/third", "#{home}/fourth"],
          seen.map { |req| req["url"] }
        verify(seen[0])
        seen.drop(1).each do |req|
          refute req["headers"].key?(VENDOR_FORMAT["header"]), "signed: #{req["url"]}"
        end
        assert_equal({ "signed" => 1, "refused" => 0 }, signed(sdk))
      end
    end
  end

  def test_a_retried_write_keeps_its_idempotency_key_and_is_signed_afresh
    skip_unless(NO_SCHEME || without("retry", "idempotency"))
    write = usable_op(%w[create update remove])
    skip("no write of this SDK completes against a plain 200") if write.nil?
    sdk, sent = client(statuses: [503, 200], seam: { "now" => VENDOR["now"] }, feature: [
      { "name" => "idempotency", "active" => true },
      { "name" => "retry", "active" => true, "delay" => { "min" => 1 }, "jitter" => false },
      { "name" => "hmac", "active" => true },
    ])
    write.call(sdk)
    assert_equal 2, sent.length
    keys = sent.map { |req| req["headers"]["Idempotency-Key"] }
    assert keys[0].is_a?(String) && keys[0] == keys[1], "one key for both"
    header = SCHEME["hmac"]["header"]
    refute_equal sent[0]["headers"][header], sent[1]["headers"][header], "one signature per attempt"
  end

  def test_a_response_served_from_the_cache_is_never_signed
    skip_unless(NO_SCHEME || without("cache"))
    sdk, sent = client(feature: [{ "name" => "cache", "active" => true, "ttl" => 10000 },
                                 { "name" => "hmac", "active" => true }])
    sdk.direct({ "method" => "GET", "path" => VENDOR["path"] })
    sdk.direct({ "method" => "GET", "path" => VENDOR["path"] })
    assert_equal 1, sent.length
    assert_equal({ "signed" => 1, "refused" => 0 }, signed(sdk))
  end

  def test_a_stream_body_is_refused_naming_it_before_it_is_sent
    skip_unless(NO_SCHEME)
    skip("this SDK's hmac scheme does not hash the body") unless HASHES
    sdk, sent = client
    res = sdk.direct({ "method" => "POST", "path" => VENDOR["path"],
                       "body" => StringIO.new("\x01\x02\x03".b) })
    assert_equal false, res["ok"]
    assert_equal "hmac_body", res["err"].code
    assert_includes res["err"].to_s, "a stream body"
    assert_equal 0, sent.length
    assert_equal({ "signed" => 0, "refused" => 1 }, signed(sdk))
  end

  def test_the_time_and_nonce_options_are_read_in_test_mode_only
    skip_unless(NO_SCHEME)
    first, first_sent = client
    second, second_sent = client
    first.direct({ "method" => "GET", "path" => VENDOR["path"] })
    second.direct({ "method" => "GET", "path" => VENDOR["path"] })
    header = SCHEME["hmac"]["header"]
    assert_equal first_sent[0]["headers"][header], second_sent[0]["headers"][header]

    live, live_sent = client(test: false)
    live.direct({ "method" => "GET", "path" => VENDOR["path"] })
    refute_equal first_sent[0]["headers"][header], live_sent[0]["headers"][header]
    refute_includes live_sent[0]["headers"][header], VENDOR["nonce"]
  end

  def test_a_test_client_without_its_credentials_is_sent_unsigned
    skip_unless(NO_SCHEME)
    sdk, sent = client(id: "", secret: "")
    assert_equal true, sdk.direct({ "method" => "GET", "path" => VENDOR["path"] })["ok"]
    refute sent[0]["headers"].key?(SCHEME["hmac"]["header"])
    assert_equal({ "signed" => 0, "refused" => 0 }, signed(sdk))
  end

  # Switched off by name: an empty map keeps a model default that turns it on.
  # Where the project requires the credential the client is refused; else it
  # sends the request unsigned, and the refusal names the feature.
  def test_a_live_client_of_the_scheme_without_the_feature_is_refused_only_where_its_credential_is_required
    skip_unless(NO_SCHEME)
    if REQUIRED
      err = assert_raises(StandardError) do
        client(test: false, feature: { "hmac" => { "active" => false } })
      end
      assert_match(/hmac_inactive|signs every request/, err.to_s)
      return
    end
    sdk, sent = client(test: false, feature: { "hmac" => { "active" => false } }, statuses: [401])
    utility = sdk.get_utility
    point = { "parts" => [], "args" => { "params" => [] }, "params" => [], "alias" => {}, "transform" => {} }
    ctx = utility.make_context.call({ "opname" => "list", "point" => point }, sdk.get_root_ctx)
    [utility.make_spec, utility.make_request, utility.make_response].each do |step|
      _, err = step.call(ctx)
      raise err unless err.nil?
    end
    assert_equal 1, sent.length
    refute_includes sent[0]["headers"].keys.map { |k| k.to_s.downcase }, SCHEME["hmac"]["header"].downcase
    assert_equal 401, ctx.result&.status
    assert_match(/: the hmac feature is not active\z/, ctx.result.err.to_s)
    puts "hmac: a client without the feature constructed and its 401 named the feature"
  end

  def test_neither_a_credential_nor_a_signature_reaches_a_diagnostic
    skip_unless(NO_SCHEME)
    canary = { "id" => "CANARY-ID-r4t7y1u3i9", "secret" => "CANARY-SECRET-o2p5a8s1d4" }
    forms = canary.values.flat_map do |v|
      [v, Base64.strict_encode64(v), ERB::Util.url_encode(v)]
    end
    sink = Sink.new

    feature = { "hmac" => { "active" => true } }
    feature["log"] = { "active" => true, "logger" => sink } if without("log").nil?
    feature["debug"] = { "active" => true, "trace" => true, "sink" => sink.to_proc } if without("debug").nil?
    feature["audit"] = { "active" => true, "sink" => sink.to_proc } if without("audit").nil?
    feature["telemetry"] = { "active" => true, "exporter" => sink.to_proc } if without("telemetry").nil?

    # Each call is answered once with success and once with a failure.
    op = usable_op
    sdk, sent = client(id: canary["id"], secret: canary["secret"], feature: feature,
                       statuses: [200, 401, 200, 401])
    results = []
    (op.nil? ? [] : [op, op]).each do |call|
      begin
        results << call.call(sdk)
      rescue StandardError => e
        results << e
      end
    end
    [nil, POSTED["body"]].each do |body|
      res = sdk.direct({ "method" => body.nil? ? "GET" : "POST", "path" => VENDOR["path"], "body" => body })
      results.push(res, res["err"])
    end
    puts "hmac: swept #{op.nil? ? 0 : 2} operation call(s), 2 direct call(s)"

    header = SCHEME["hmac"]["header"]
    assert !sent.empty? && sent.all? { |req| req["headers"][header].is_a?(String) }
    if !op.nil? && 1 < feature.length
      refute_empty sink.records, "the diagnostics recorded the calls they are swept for"
    end

    swept = [sink.records, results, sdk].map { |v| "#{v.inspect} #{v}" }.join(" ") +
            " " + JSON.generate([sink.records, results.map(&:to_s)])
    (forms + sent.map { |req| req["headers"][header] }).each do |value|
      refute_includes swept, value, "emitted: #{value}"
    end
  end
end
