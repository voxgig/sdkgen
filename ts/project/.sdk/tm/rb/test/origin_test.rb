# ProjectName SDK origin test
#
# The API's origins are the client's base, the servers a point declares, for
# that point, and the origins a link declares, for that link. A request to any
# other origin is built bare and sent bare. Two listeners record every request
# they are sent; 127.0.0.1 and localhost differ as hosts, so as origins.

require "minitest/autorun"
require "json"
require "socket"
require "stringio"

require_relative "../ProjectName_sdk"
require_relative "runner"

class ProjectNameOriginTest < Minitest::Test
  KEY = "APIKEY-canary-k4f8w2"
  BEARER = "BEARER-canary-b7d2x5"
  REFRESH = "REFRESH-canary-r3n6y8"
  BOUGHT = "BOUGHT-canary-t9q1z4"
  OPT = "OPTION-canary-o5h3j7"
  COOKIE = "COOKIE-canary-c2m8l6"
  HSECRET = "HMAC-secret-s6v4p9"
  STATED = "STATED-canary-l1k5m3"

  CREDENTIAL_NAMES = %w[authorization cookie x-api-key x-hmac].freeze

  HMAC_SCHEME = {
    "name" => "hmac", "kind" => "hmac", "credential" => %w[apikey secret],
    "hmac" => {
      "header" => "x-hmac",
      "value" => ['Hmac id="', "id", '", nonce="', "nonce", '", timestamp="', "timestamp",
                  '", response="', "signature", '"'],
      "sign" => ["", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""],
      "digest" => "sha256", "decode" => "utf8", "output" => "hex",
      "body" => { "digest" => "sha256", "output" => "hex" },
      "nonce" => { "bytes" => 32, "output" => "hex" },
      "time" => "unix", "path" => "path",
    },
  }.freeze

  ARRIVALS = []
  SIGNATURES = []
  HELD = Mutex.new

  # A carrier of header pairs that is neither a Hash nor an Array.
  class Pairs
    def initialize(pairs)
      @pairs = pairs
    end

    def each(&block)
      @pairs.each(&block)
    end
  end

  def self.listen(&serve)
    server = TCPServer.new("127.0.0.1", 0)
    Thread.new do
      loop do
        sock = server.accept
        Thread.new(sock) do |s|
          begin
            serve.call(s)
          rescue StandardError
            nil
          ensure
            s.close unless s.closed?
          end
        end
      end
    end
    server.addr[1]
  end

  def self.request(sock)
    method, full = sock.gets("\r\n").to_s.split(" ")
    headers = {}
    while (line = sock.gets("\r\n")) && line != "\r\n"
      k, v = line.split(":", 2)
      k = k.strip.downcase
      v = v.to_s.strip
      headers[k] = headers.key?(k) ? "#{headers[k]}, #{v}" : v
    end
    sock.write("HTTP/1.1 100 Continue\r\n\r\n") if headers["expect"].to_s.downcase == "100-continue"
    body = +""
    if headers["transfer-encoding"].to_s.downcase == "chunked"
      while (size = sock.gets("\r\n").to_s.strip.to_i(16)) > 0
        body << sock.read(size)
        sock.read(2)
      end
      sock.gets("\r\n")
    else
      length = headers["content-length"].to_i
      body << sock.read(length) if length > 0
    end
    [method.to_s, full.to_s, headers, body]
  end

  def self.route(where, full, headers)
    path = full.split("?")[0]
    json = { "content-type" => "application/json" }
    if where == "api"
      case path
      when "/token" then return [200, json, JSON.generate("access_token" => BOUGHT)]
      when "/guarded"
        held = full.include?(BOUGHT) || headers.values.any? { |v| v.include?(BOUGHT) }
        return held ? [200, json, '{"ok":true}'] : [403, json, "{}"]
      when "/up" then return [307, { "location" => "#{bases["declared"]}/landed" }, ""]
      when "/up-other" then return [307, { "location" => "#{bases["otherhost"]}/landed" }, ""]
      end
      return [200, json, '{"ok":true}']
    end
    case path
    when "/denied" then [403, json, "{}"]
    when "/unauthorized" then [401, json, "{}"]
    when "/hop" then [302, { "location" => "#{bases["otherhost"]}/landed" }, ""]
    when "/hop-same" then [302, { "location" => "/landed" }, ""]
    else [200, json.merge("x-cost" => "5"), '{"id":"landed","title":"Landed"}']
    end
  end

  # Each request is recorded before it is answered.
  def self.serve(where, sock)
    method, full, headers, body = request(sock)
    HELD.synchronize do
      SIGNATURES << headers["x-hmac"] if where == "api" && !headers["x-hmac"].nil?
      ARRIVALS << { "where" => where, "origin" => "http://#{headers["host"]}", "method" => method,
                    "url" => full, "headers" => headers, "body" => body }
    end
    status, out, text = route(where, full, headers)
    text = "" if method == "HEAD"
    answer = "HTTP/1.1 #{status} X\r\n"
    out.merge("content-length" => text.bytesize.to_s, "connection" => "close").each do |k, v|
      answer << "#{k}: #{v}\r\n"
    end
    sock.write(answer + "\r\n" + text)
  end

  def self.bases
    @bases ||= begin
      api = listen { |sock| serve("api", sock) }
      other = listen { |sock| serve("other", sock) }
      { "api" => "http://127.0.0.1:#{api}", "declared" => "http://127.0.0.1:#{other}",
        "otherhost" => "http://localhost:#{other}" }
    end
  end

  def bases
    self.class.bases
  end

  def setup
    bases
    HELD.synchronize { ARRIVALS.clear }
  end

  def at(where)
    HELD.synchronize { ARRIVALS.select { |a| a["where"] == where } }
  end

  def tokens
    at("api").count { |a| a["url"].split("?")[0] == "/token" }
  end

  # Every canary a request to another origin must not carry, wherever it hides.
  def leaked(arrival)
    text = ([arrival["url"], arrival["body"]] + arrival["headers"].map { |k, v| "#{k}: #{v}" }).join("\n")
    canaries = [KEY, BEARER, REFRESH, BOUGHT, OPT, COOKIE, HSECRET] + HELD.synchronize { SIGNATURES.dup }
    canaries.select { |c| text.include?(c) } + CREDENTIAL_NAMES.select { |n| arrival["headers"].key?(n) }
  end

  def self.without(name)
    features = ProjectNameConfig.shared_config["feature"] || {}
    features.key?(name) ? nil : "this SDK was generated without the #{name} feature"
  end

  # A client as its constructor leaves it, signing with an hmac scheme of the
  # test's own, its features' wrappers made again over the base transport, or
  # over send where one is given.
  def stack(features = {}, send: nil, wrap: nil, over: {})
    fmap = {}
    features.each do |name, fopts|
      reason = self.class.without(name)
      skip(reason) unless reason.nil?
      fmap[name] = { "active" => true }.merge(fopts || {})
    end
    options = {
      "base" => bases["api"], "apikey" => KEY, "secret" => HSECRET,
      "headers" => { "x-opt" => OPT, "cookie" => "sid=#{COOKIE}" },
      "auth" => { "prefix" => "Bearer" }, "feature" => fmap,
    }.merge(over)
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(options))
    utility = client.get_utility
    utility.fetcher = send || ProjectNameUtilities::Fetcher
    root = client.get_root_ctx
    table = root.optable.dup
    table[ProjectNameUtilities::DERIVED["scheme"]["slot"]] = HMAC_SCHEME
    rootctx = utility.make_context.call({ "client" => client, "utility" => utility, "optable" => table }, root)
    fmap.each do |name, fopts|
      client.features.each { |made| made.init(rootctx, fopts) if made.get_name == name }
    end
    utility.fetcher = wrap.call(utility.fetcher) unless wrap.nil?
    [client, utility, rootctx]
  end

  def ctx(rootctx, point = nil)
    rootctx.utility.make_context.call({ "point" => point }, rootctx)
  end

  def feature(client, name)
    client.features.find { |made| made.get_name == name }
  end

  def signed_count(client)
    client.instance_variable_get(:@_hmac)["signed"]
  end

  # What the pipeline gives an API request before the transport.
  def api_headers
    { "authorization" => "Bearer #{BEARER}", "x-api-key" => KEY, "x-opt" => OPT, "cookie" => "sid=#{COOKIE}" }
  end

  def stated_headers
    { "content-type" => "application/octet-stream", "range" => "bytes=0-9" }
  end

  def declaring(server)
    { "servers" => [{ "url" => "#{server}/api/2.0" }] }
  end

  def refused(label, err, name, *values)
    assert_kind_of ProjectNameError, err, "#{label}: not refused"
    assert_equal "binary_link_refused", err.code, "#{label}: #{err.message}"
    assert_includes err.message, name, label
    values.each { |value| refute_includes err.message, value, label }
  end

  def test_api_origin_base
    _, _, rootctx = stack({}, over: { "base" => "https://api.example.test/v1" })
    c = ctx(rootctx)
    ["https://api.example.test/v2/x", "https://API.example.test", "https://api.example.test:443/x",
     "HTTPS://api.example.test/v1/a?b=c#d"].each do |url|
      assert ProjectNameUtilities.api_origin?(c, url), url
    end
    ["http://api.example.test/v1/x", "https://api.example.test:8443/v1/x", "https://upload.example.test/v1/x",
     "https://example.test/v1", "https://api.example.test.evil.test/v1",
     "https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "", "not a url",
     "file:///etc/passwd", "http://[::1", "https://api.example.test:99999/x", nil, 42].each do |url|
      refute ProjectNameUtilities.api_origin?(c, url), url.inspect
    end
  end

  def test_api_origin_server
    _, _, rootctx = stack({}, over: { "base" => "https://api.example.test" })
    point = { "servers" => [{ "url" => "https://upload.example.test/api/2.0" },
                            { "url" => "https://{region}.example.test" }] }
    assert ProjectNameUtilities.api_origin?(ctx(rootctx, point), "https://upload.example.test/x")
    refute ProjectNameUtilities.api_origin?(ctx(rootctx, {}), "https://upload.example.test/x")
    refute ProjectNameUtilities.api_origin?(ctx(rootctx), "https://upload.example.test/x")
    refute ProjectNameUtilities.api_origin?(ctx(rootctx, point), "http://upload.example.test/x")
    refute ProjectNameUtilities.api_origin?(ctx(rootctx, point), "https://{region}.example.test/x")
  end

  def test_api_origin_link
    _, _, rootctx = stack({}, over: { "base" => "https://api.example.test" })
    c = ctx(rootctx)
    link = { "origins" => ["https://files.example.test"] }
    assert ProjectNameUtilities.api_origin?(c, "https://files.example.test/f/1", link)
    refute ProjectNameUtilities.api_origin?(c, "https://files.example.test/f/1")
    refute ProjectNameUtilities.api_origin?(c, "https://files.example.test/f/1", { "origins" => [] })
    refute ProjectNameUtilities.api_origin?(c, "https://files.example.test:444/f/1", link)
  end

  def test_api_origin_no_base
    _, _, rootctx = stack({}, over: { "base" => "" })
    refute ProjectNameUtilities.api_origin?(ctx(rootctx), "#{bases["api"]}/x")
    refute ProjectNameUtilities.api_origin?(ctx(rootctx, { "servers" => [{ "url" => "/relative" }] }),
      "#{bases["api"]}/x")
  end

  def signed
    unless ProjectNameTestRunner.at_home(ProjectNameConfig.shared_config["options"] || {}).key?("auth")
      skip "this SDK's config declares no auth, so its secrets feature buys no token"
    end
    made = stack({
      "hmac" => nil,
      "secrets" => { "exchange" => { "active" => true, "url" => "#{bases["api"]}/token",
                                     "statuses" => [403], "refresh" => REFRESH } },
    })
    feature(made[0], "secrets").resolve
    made
  end

  def test_bare_control
    _, utility, rootctx = signed
    res, err = utility.fetcher.call(ctx(rootctx), "#{bases["api"]}/guarded",
      { "method" => "GET", "headers" => api_headers })
    assert_nil err
    assert_equal 200, res["status"]
    assert_equal 1, tokens
    guarded = at("api").select { |a| a["url"].split("?")[0] == "/guarded" }
    assert_equal 2, guarded.length
    assert_includes guarded[1]["url"] + " " + guarded[1]["headers"].values.join(" "), BOUGHT
    guarded.each do |a|
      refute_empty a["headers"]["x-hmac"].to_s, "the API was not sent a signature"
      assert_equal OPT, a["headers"]["x-opt"]
    end
  end

  def test_bare_other
    client, utility, rootctx = signed
    utility.fetcher.call(ctx(rootctx), "#{bases["api"]}/guarded", { "method" => "GET", "headers" => api_headers })
    assert_equal 1, tokens
    count = signed_count(client)
    HELD.synchronize { ARRIVALS.clear }

    [["GET", "/denied", 403], ["PUT", "/denied", 403], ["GET", "/unauthorized", 401],
     ["HEAD", "/landed", 200]].each do |method, path, code|
      spec = { "method" => method, "headers" => stated_headers }
      spec["body"] = "BYTES" if method == "PUT"
      res, err = ProjectNameUtilities.bare_request(ctx(rootctx), "#{bases["declared"]}#{path}", spec)
      assert_nil err, "#{method} #{path}"
      assert_equal code, res["status"], "#{method} #{path}"
    end
    assert_equal 0, tokens, "a refusal from another origin bought a token"
    assert_equal count, signed_count(client), "a request to another origin was signed"
    assert_equal 0, at("api").length
    assert_equal 4, at("other").length
    at("other").each do |a|
      assert_equal [], leaked(a), "#{a["method"]} #{a["url"]}"
      assert_equal "bytes=0-9", a["headers"]["range"]
      assert_equal "application/octet-stream", a["headers"]["content-type"]
      refute_equal "PROJECTUSERAGENT", a["headers"]["user-agent"]
    end
  end

  def test_bare_stated
    _, utility, rootctx = stack({ "hmac" => nil })
    c = ctx(rootctx)
    refute utility.clean_secret.call(c, "x-note", "Token #{STATED}")
    res, err = ProjectNameUtilities.bare_request(c, "#{bases["declared"]}/landed", {
      "method" => "GET", "headers" => { "authorization" => "Token #{STATED}", "x-amz-meta-note" => "kept" } })
    assert_nil err
    assert_equal 200, res["status"]
    other = at("other")
    assert_equal 1, other.length
    assert_equal "Token #{STATED}", other[0]["headers"]["authorization"]
    assert_equal "kept", other[0]["headers"]["x-amz-meta-note"]
    refute other[0]["headers"].key?("x-hmac")
    assert utility.clean_secret.call(c, "x-note", "Token #{STATED}")
    refute_includes JSON.generate(utility.clean.call(c, { "note" => "the token is #{STATED}" })), STATED
  end

  def test_bare_redirected
    client, _, rootctx = stack({ "hmac" => nil })
    count = signed_count(client)
    ["/hop-same", "/hop"].each do |path|
      res, err = ProjectNameUtilities.bare_request(ctx(rootctx), "#{bases["declared"]}#{path}",
        { "method" => "GET", "headers" => { "authorization" => "Token #{STATED}" } })
      assert_nil err, path
      assert_equal 200, res["status"], path
    end
    assert_equal count, signed_count(client)
    assert_equal [
      "#{bases["declared"]}/hop-same Token #{STATED}",
      "#{bases["declared"]}/landed Token #{STATED}",
      "#{bases["declared"]}/hop Token #{STATED}",
      "#{bases["otherhost"]}/landed -",
    ], at("other").map { |a| "#{a["origin"]}#{a["url"]} #{a["headers"]["authorization"] || "-"}" }
    at("other").each { |a| refute a["headers"].key?("x-hmac"), a["url"] }
  end

  HEADED = lambda do |change|
    lambda do |inner|
      ->(fctx, url, fetchdef) { inner.call(fctx, url, fetchdef.merge("headers" => change.call(fetchdef["headers"]))) }
    end
  end

  WRAPPERS = {
    "adds" => [HEADED.call(->(h) { h.merge("x-added" => "added-value") }), "x-added"],
    "adds, spelled otherwise" => [HEADED.call(->(h) { h.merge("X-Added" => "added-value") }), "x-added"],
    "adds, as a symbol" => [HEADED.call(->(h) { h.merge("x-added": "added-value") }), "x-added"],
    "changes" => [HEADED.call(->(h) { h.merge("range" => "bytes=0-99999") }), "range"],
    "changes, spelled otherwise" => [HEADED.call(->(h) { h.merge("Range" => "bytes=0-99999") }), "range"],
    "removes" => [HEADED.call(->(h) { h.reject { |k, _| k == "content-type" } }), "content-type"],
  }.freeze

  { "alone" => {}, "under hmac" => { "hmac" => nil } }.each do |under, features|
    WRAPPERS.each do |label, (wrap, name)|
      define_method("test_bare_wrapped #{label}, #{under}") do
        _, utility, rootctx = stack(features, wrap: wrap)
        %w[GET HEAD PUT].each do |method|
          spec = { "method" => method, "headers" => stated_headers }
          spec["body"] = "BYTES" if method == "PUT"
          _, err = ProjectNameUtilities.bare_request(ctx(rootctx), "#{bases["declared"]}/landed", spec)
          refused("#{label} #{method}", err, name, "added-value", "99999")
        end
        assert_equal 0, at("other").length, "#{label}: a refused request was sent"
        res, err = utility.fetcher.call(ctx(rootctx), "#{bases["api"]}/ok",
          { "method" => "GET", "headers" => api_headers })
        assert_nil err, "#{label}: the wrapper broke an API request"
        assert_equal 200, res["status"], "#{label}: the wrapper broke an API request"
        assert_equal 1, at("api").length
      end
    end
  end

  # The transport sends the string values of whatever its headers yield in
  # pairs, under a String or Symbol name.
  CARRIERS = {
    "an array of pairs" => ->(h) { h.to_a + [["authorization", "Bearer #{BEARER}"]] },
    "an enumerator" => ->(h) { h.merge("authorization" => "Bearer #{BEARER}").each },
    "an object that yields pairs" => ->(h) { Pairs.new(h.to_a + [["authorization", "Bearer #{BEARER}"]]) },
    "a symbol name" => ->(h) { h.merge(authorization: "Bearer #{BEARER}") },
  }.freeze

  CARRIERS.each do |label, carry|
    define_method("test_bare_carried #{label}") do
      _, _, rootctx = stack({}, wrap: HEADED.call(carry))
      _, err = ProjectNameUtilities.bare_request(ctx(rootctx), "#{bases["declared"]}/landed",
        { "method" => "GET", "headers" => stated_headers })
      refused(label, err, "authorization", BEARER)
      assert_equal 0, at("other").length, "a refused request was sent"
    end
  end

  UNREADABLE = {
    "a string" => ->(_h) { "authorization: Bearer #{BEARER}" },
    "a name that is not a name" => ->(_h) { { 1 => "Bearer #{BEARER}" } },
  }.freeze

  UNREADABLE.each do |label, carry|
    define_method("test_bare_unreadable #{label}") do
      _, _, rootctx = stack({}, wrap: HEADED.call(carry))
      _, err = ProjectNameUtilities.bare_request(ctx(rootctx), "#{bases["declared"]}/landed", { "method" => "GET" })
      refused(label, err, "cannot be read", BEARER)
      assert_equal 0, at("other").length, "a refused request was sent"
    end
  end

  STREAMS = {
    "a string stream" => ->(_c) { StringIO.new("STREAMED-BYTES") },
    "a pipe" => lambda do |_c|
      reader, writer = IO.pipe
      writer.write("STREAMED-BYTES")
      writer.close
      reader
    end,
    "a body read as it is sent" => ->(c) { ProjectNameBodyPlan.new([ProjectNameBinary.bytes("STREAMED-BYTES")]).open(c) },
  }.freeze

  STREAMS.each do |label, body|
    define_method("test_bare_stream #{label}") do
      _, _, rootctx = stack
      c = ctx(rootctx)
      res, err = ProjectNameUtilities.bare_request(c, "#{bases["declared"]}/landed", {
        "method" => "PUT", "headers" => { "content-type" => "application/octet-stream" }, "body" => body.call(c) })
      assert_nil err
      assert_equal 200, res["status"]
      other = at("other")
      assert_equal 1, other.length
      assert_equal "STREAMED-BYTES", other[0]["body"]
    end
  end

  FEATURES = {
    "cache" => nil,
    "cost" => { "header" => "x-cost" },
    "hmac" => nil,
    "netsim" => nil,
    "proxy" => { "url" => "http://proxy.example.test:3128" },
    "ratelimit" => { "rate" => 100 },
    "retry" => nil,
    "secrets" => { "exchange" => { "active" => true, "statuses" => [401, 403] } },
    "timeout" => { "ms" => 5000 },
  }.freeze

  FEATURES.each do |name, fopts|
    define_method("test_bare_features #{name}") do
      sent = []
      recorder = lambda do |_fctx, _url, fetchdef|
        sent << fetchdef
        [{ "status" => 403, "statusText" => "Forbidden", "headers" => { "content-type" => "application/json" },
           "json" => -> { {} }, "body" => "{}" }, nil]
      end
      opts = name == "secrets" ? { "exchange" => fopts["exchange"].merge("url" => "#{bases["api"]}/token") } : fopts
      _, _, rootctx = stack({ name => opts }, send: recorder)
      res, err = ProjectNameUtilities.bare_request(ctx(rootctx), "#{bases["declared"]}/denied",
        { "method" => "GET", "headers" => stated_headers })
      assert_nil err
      assert_equal 403, res["status"]
      assert_equal 1, sent.length, "#{name}: sent #{sent.length} times"
      assert_equal stated_headers, sent[0]["headers"]
      assert ProjectNameUtilities.bare?(sent[0])
      assert_equal "omit", sent[0]["credentials"]
      assert_equal 0, tokens
    end
  end

  def test_redirect_declared
    _, utility, rootctx = stack
    res, err = utility.fetcher.call(ctx(rootctx, declaring(bases["declared"])), "#{bases["api"]}/up",
      { "method" => "GET", "headers" => api_headers })
    assert_nil err
    assert_equal 200, res["status"]
    landed = at("other")
    assert_equal 1, landed.length
    assert_equal bases["declared"], landed[0]["origin"]
    api_headers.each { |name, value| assert_equal value, landed[0]["headers"][name], name }
  end

  ELSEWHERE = {
    "another host than the declared server" => ["/up-other", "declared"],
    "a point that declares none" => ["/up", {}],
    "no point" => ["/up", nil],
  }.freeze

  ELSEWHERE.each do |label, (path, point)|
    define_method("test_redirect_elsewhere #{label}") do
      _, utility, rootctx = stack
      at_point = point == "declared" ? declaring(bases["declared"]) : point
      res, err = utility.fetcher.call(ctx(rootctx, at_point), "#{bases["api"]}#{path}",
        { "method" => "GET", "headers" => api_headers })
      assert_nil err
      assert_equal 200, res["status"]
      landed = at("other")
      assert_equal 1, landed.length
      %w[authorization x-api-key cookie].each do |name|
        refute landed[0]["headers"].key?(name), "#{path}: #{name}"
      end
      assert_equal OPT, landed[0]["headers"]["x-opt"]
    end
  end

  # A declared server named by another host than the base's.
  { "to the declared host" => ["/up-other", true], "to the base host" => ["/up", false] }.each do |label, (path, kept)|
    define_method("test_redirect_host #{label}") do
      _, utility, rootctx = stack
      res, err = utility.fetcher.call(ctx(rootctx, declaring(bases["otherhost"])), "#{bases["api"]}#{path}",
        { "method" => "GET", "headers" => api_headers })
      assert_nil err
      assert_equal 200, res["status"]
      landed = at("other")
      assert_equal 1, landed.length
      %w[authorization x-api-key cookie].each do |name|
        assert_equal kept, landed[0]["headers"].key?(name), "#{path}: #{name}"
      end
    end
  end

  def test_redirect_not_signed_again
    client, utility, rootctx = stack({ "hmac" => nil })
    res, err = utility.fetcher.call(ctx(rootctx, declaring(bases["declared"])), "#{bases["api"]}/up",
      { "method" => "GET", "headers" => api_headers })
    assert_nil err
    assert_equal 200, res["status"]
    assert_equal 1, signed_count(client)
    api = at("api")
    other = at("other")
    refute_empty api[0]["headers"]["x-hmac"].to_s
    assert_equal api[0]["headers"]["x-hmac"], other[0]["headers"]["x-hmac"]
  end
end
