# ProjectName SDK origin test: the API's credential goes to its own origins,
# and a request to any other is built bare and sent bare. Two listeners record
# every request they are sent; 127.0.0.1 and localhost differ as hosts, so as
# origins.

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
  REFRESHED = "REFRESHED-canary-t9q1z4"
  OPT = "OPTION-canary-o5h3j7"
  COOKIE = "COOKIE-canary-c2m8l6"
  HSECRET = "HMAC-secret-s6v4p9"
  STATED = "STATED-canary-l1k5m3"
  CAPSIG = "CAPSIG-p9o8i7u6y5"
  CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
  CAPTOKEN = "captok-7"

  # As a store signs a download, plain values beside the secret ones.
  SIGNED_LINK = "/file?X-Amz-Algorithm=HMAC-SHA256" \
    "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600" \
    "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=#{CAPTOKEN}&X-Amz-Signature=#{CAPSIG}" \
    "&response-content-type=application%2Foctet-stream" \
    "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

  CREDENTIAL_NAMES = %w[authorization cookie x-api-key x-hmac].freeze

  # PayConex's format, signing into a header of its own.
  HMAC_SCHEME = {
    "name" => "hmac", "kind" => "hmac",
    "slot" => { "id" => "key.id", "secret" => "key.secret" },
    "credential" => %w[key.id key.secret],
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

  # The scheme a refreshed token goes to, beside the one that signs.
  BEARER_TOKEN = {
    "name" => "bearer", "kind" => "bearer",
    "slot" => { "token" => "token" },
    "credential" => ["token"],
    "auth" => { "in" => "header", "name" => "Authorization", "prefix" => "Bearer" },
  }.freeze

  FILES_SERVER = {
    "url" => "https://eu.files.example.test/v1",
    "template" => "https://{region}.files.example.test/{version}",
    "variables" => { "region" => "eu", "version" => "v1" },
  }.freeze

  ARRIVALS = []
  SIGNATURES = []
  STATE = { "guarded" => 0, "move" => "" }
  HELD = Mutex.new

  # A client as the generated constructor leaves it, with the context its
  # features were given.
  class Stack
    attr_reader :client, :utility, :rootctx

    def initialize(client, utility, rootctx)
      @client = client
      @utility = utility
      @rootctx = rootctx
    end

    def ctx(point = nil)
      @utility.make_context.call({ "point" => point }, @rootctx)
    end

    def feature(name)
      @client.features.find { |made| made.get_name == name } || raise("no #{name} feature")
    end

    # A feature's own record, read by name.
    def state(name, field)
      feature(name).instance_variable_get("@#{field}")
    end

    def signed
      (@client.instance_variable_get(:@_hmac) || {})["signed"] || 0
    end

    def attempts
      ((@client.instance_variable_get(:@_cost) || {})["total"] || {})["attempts"] || 0
    end

    def cost_source
      last = (@client.instance_variable_get(:@_cost) || {})["last"]
      last.is_a?(Hash) ? last["source"] : nil
    end
  end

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
    holds = ->(value) { full.include?(value) || headers.values.any? { |v| v.include?(value) } }
    if where == "api"
      case path
      when "/token" then return [200, json, JSON.generate("access_token" => REFRESHED)]
      when "/guarded"
        # The token a client holds before its first call there is spent.
        count = HELD.synchronize { STATE["guarded"] += 1 }
        return 1 < count && holds.call(REFRESHED) ? [200, json, '{"ok":true}'] : [403, json, "{}"]
      when "/up" then return [307, { "location" => "#{bases["declared"]}/landed" }, ""]
      when "/up-other" then return [307, { "location" => "#{bases["otherhost"]}/landed" }, ""]
      when "/away-back" then return [307, { "location" => "#{bases["otherhost"]}/back" }, ""]
      when "/signed" then return [302, { "location" => bases["otherhost"] + SIGNED_LINK }, ""]
      when "/created"
        return [201, json.merge("location" => bases["otherhost"] + SIGNED_LINK), '{"id":"c1"}']
      when "/home", "/ok" then return [200, json, '{"ok":true}']
      end
      move = HELD.synchronize { STATE["move"] }
      return move.empty? ? [200, json, '{"ok":true}'] : [307, { "location" => move }, ""]
    end
    case path
    when "/denied" then [403, json, "{}"]
    when "/unauthorized" then [401, json, "{}"]
    when "/hop" then [302, { "location" => "#{bases["otherhost"]}/landed" }, ""]
    when "/hop-same" then [302, { "location" => "/landed" }, ""]
    when "/back" then [307, { "location" => "#{bases["api"]}/home" }, ""]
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
    answer = +"HTTP/1.1 #{status} X\r\n"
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
    HELD.synchronize do
      ARRIVALS.clear
      STATE["guarded"] = 0
      STATE["move"] = ""
    end
  end

  # Where the API sends any request no route of its own answers.
  def move(url)
    HELD.synchronize { STATE["move"] = url }
  end

  def all
    HELD.synchronize { ARRIVALS.dup }
  end

  def reset
    HELD.synchronize { ARRIVALS.clear }
  end

  def at(where)
    all.select { |a| a["where"] == where }
  end

  def refreshed
    at("api").count { |a| a["url"].split("?")[0] == "/token" }
  end

  # Wherever the config places the credential: a header, the query or the cookie.
  def self.holds(arrival, value)
    arrival["url"].include?(value) || arrival["headers"].values.any? { |v| v.include?(value) }
  end

  # Every canary a request to another origin must not carry, wherever it hides.
  def leaked(arrival)
    text = ([arrival["url"], arrival["body"]] + arrival["headers"].map { |k, v| "#{k}: #{v}" }).join("\n")
    canaries = [KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET] + HELD.synchronize { SIGNATURES.dup }
    canaries.select { |c| text.include?(c) } + CREDENTIAL_NAMES.select { |n| arrival["headers"].key?(n) }
  end

  def self.set(*schemes)
    { "name" => schemes.map { |s| s["name"] }.join("+"), "scheme" => schemes, "option" => [], "credential" => [] }
  end

  def needs(name)
    return if (ProjectNameConfig.shared_config["feature"] || {}).key?(name)
    skip "this SDK was generated without the #{name} feature"
  end

  # A client as the generated constructor leaves it: the options table, the
  # clean registry, the check of a bare request in front of the transport,
  # and the features' wrappers over it, in the order given.
  def stack(features: {}, base: nil, wrap: nil, options: {}, set: nil, testmode: false)
    # The constructor is given each feature on; its options go to the init
    # below, as a project's model would give them.
    fmap = {}
    features.each_key do |name|
      needs(name)
      fmap[name] = { "active" => true }
    end
    # Auth is off where no feature supplies the credential, which this SDK may
    # require, and on in the table the features read.
    options = {
      "base" => bases["api"],
      "headers" => { "x-opt" => OPT, "cookie" => "origin-probe=#{COOKIE}" },
      "feature" => fmap,
      "auth" => { "active" => fmap.key?("secrets") },
    }.merge(options)
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(ProjectNameTestRunner.signed(options)))
    utility = client.get_utility
    utility.fetcher = ProjectNameUtilities.bare_guard(base || ProjectNameUtilities::Fetcher)

    root = client.get_root_ctx
    table = root.optable.dup
    table[ProjectNameUtilities::DERIVED["set"]["slot"]] = set || self.class.set(HMAC_SCHEME)
    table[ProjectNameUtilities::DERIVED["testmode"]["slot"]] = testmode
    table[ProjectNameUtilities::OPTION["auth.active"]["slot"]] = true
    table[ProjectNameUtilities::DERIVED["server"]["slot"]] = {
      "base" => true, "variable" => ProjectNameTestRunner.walk(options, "server.variable") }
    table[ProjectNameUtilities::OPTION["key.id"]["slot"]] = KEY
    table[ProjectNameUtilities::OPTION["key.secret"]["slot"]] = HSECRET

    rootctx = utility.make_context.call({ "client" => client, "utility" => utility, "optable" => table }, root)
    [KEY, HSECRET, "origin-probe=#{COOKIE}"].each { |value| utility.clean_add.call(rootctx, value) }
    made = Stack.new(client, utility, rootctx)
    features.each do |name, fopts|
      made.feature(name).init(rootctx, { "active" => true }.merge(fopts || {}))
    end
    utility.fetcher = wrap.call(utility.fetcher) unless wrap.nil?
    made
  end

  # What the pipeline gives an API request before the transport.
  def self.api_headers
    { "authorization" => "Bearer #{BEARER}", "x-api-key" => KEY, "x-opt" => OPT, "cookie" => "origin-probe=#{COOKIE}" }
  end

  def self.stated_headers
    { "content-type" => "application/octet-stream", "range" => "bytes=0-9" }
  end

  def self.response(status, headers = {})
    { "status" => status, "statusText" => "X", "headers" => headers, "json" => -> { {} }, "body" => "{}" }
  end

  # An answer that prices itself, from no origin.
  def self.answer
    response(200, "content-type" => "application/json", "x-cost" => "5")
  end

  def skip_without_auth
    options = ProjectNameTestRunner.at_home(ProjectNameConfig.shared_config["options"] || {})
    return unless (options.is_a?(Hash) ? options["auth"] : nil).nil?
    skip "this SDK's config declares no auth, so its secrets feature refreshes no token"
  end

  def refused(label, err, word, *values)
    assert_kind_of ProjectNameError, err, "#{label}: not refused"
    assert_equal "binary_link_refused", err.code, "#{label}: #{err.message}"
    assert_includes err.message, word, label
    values.each { |value| refute_includes err.message, value, "#{label}: the refusal names a value" }
  end

  def ok(label, res, err, status = 200)
    assert_nil err, "#{label}: #{err.respond_to?(:message) ? err.message : err}"
    assert_equal status, (res.is_a?(Hash) ? res["status"] : nil), label
  end

  # --- api_origin? ---------------------------------------------------------------

  def test_api_origin_base
    c = stack(options: { "base" => "https://api.example.test/v1" }).ctx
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
    s = stack(options: { "base" => "https://api.example.test" })
    point = { "servers" => [{ "url" => "https://upload.example.test/api/2.0" },
                            { "url" => "https://{region}.example.test" }] }
    assert ProjectNameUtilities.api_origin?(s.ctx(point), "https://upload.example.test/x")
    [{}, nil].each do |other|
      refute ProjectNameUtilities.api_origin?(s.ctx(other), "https://upload.example.test/x"),
        "another point's server is the API's"
    end
    refute ProjectNameUtilities.api_origin?(s.ctx(point), "http://upload.example.test/x")
    refute ProjectNameUtilities.api_origin?(s.ctx(point), "https://{region}.example.test/x"),
      "a server still naming a variable names an origin"
  end

  def test_api_origin_link
    c = stack(options: { "base" => "https://api.example.test" }).ctx
    link = { "origins" => ["https://files.example.test"] }
    assert ProjectNameUtilities.api_origin?(c, "https://files.example.test/f/1", link)
    refute ProjectNameUtilities.api_origin?(c, "https://files.example.test/f/1")
    refute ProjectNameUtilities.api_origin?(c, "https://files.example.test/f/1", { "origins" => [] })
    refute ProjectNameUtilities.api_origin?(c, "https://files.example.test:444/f/1", link)
  end

  def test_api_origin_no_base
    s = stack(options: { "base" => "" })
    refute ProjectNameUtilities.api_origin?(s.ctx, "#{bases["api"]}/x"), "an empty base names an origin"
    refute ProjectNameUtilities.api_origin?(s.ctx({ "servers" => [{ "url" => "/relative" }] }), "#{bases["api"]}/x"),
      "a relative server names an origin"
  end

  def test_api_origin_direct_without_base
    c = stack(options: { "base" => "" }).ctx
    c.out["direct"] = { "path" => "#{bases["otherhost"]}/direct", "query" => {} }
    assert ProjectNameUtilities.api_origin?(c, "#{bases["otherhost"]}/elsewhere"),
      "without a base, the URL direct() was given is not the API's"
    refute ProjectNameUtilities.api_origin?(c, "#{bases["api"]}/elsewhere")
    based = stack(options: { "base" => bases["api"] }).ctx
    based.out["direct"] = { "path" => "#{bases["otherhost"]}/direct", "query" => {} }
    refute ProjectNameUtilities.api_origin?(based, "#{bases["otherhost"]}/elsewhere"),
      "with a base, the URL direct() was given is the API's"
  end

  # --- a reference against the URL it was read at -------------------------------

  def test_joined
    [
      ["https://api.example.test:8443/a/b?c=1", "//files.example.test/x", "https://files.example.test/x"],
      ["https://user:pw@api.example.test/a/b", "//files.example.test/x", "https://files.example.test/x"],
      ["http://user:pw@api.example.test:8080/a", "//files.example.test:99/x", "http://files.example.test:99/x"],
      ["https://api.example.test:8443/a/b?c=1", "/path", "https://api.example.test:8443/path"],
      ["https://api.example.test:8443/a/b?c=1", "?q=1", "https://api.example.test:8443/a/b?q=1"],
      ["https://api.example.test:8443/a/b?c=1", "x/y", "https://api.example.test:8443/a/x/y"],
      ["https://user:pw@api.example.test:8443/a", "https://other.example.test/z", "https://other.example.test/z"],
      ["https://api.example.test:8443/a", "///x", "https://api.example.test:8443/x"],
    ].each do |base, reference, whole|
      assert_equal whole, ProjectNameUtilities.joined(base, reference).to_s, "#{reference} at #{base}"
      assert_equal whole, ProjectNameUtilities.joined(URI.parse(base), reference).to_s, "#{reference} at #{base}"
    end
  end

  def test_redirect_to_a_host_alone
    sent = []
    fetch = lambda do |url, _fetchdef|
      sent << url
      [self.class.response(1 == sent.length ? 302 : 200, { "location" => "//files.example.test/landed" }), nil]
    end
    from = "https://user:pw@api.example.test:8443/x"
    res, err = ProjectNameUtilities.follow_redirects(stack.ctx, fetch, from, { "method" => "GET", "headers" => {} })
    ok("moved", res, err)
    assert_equal [from, "https://files.example.test/landed"], sent
  end

  def test_trust_holds
    s = stack(options: { "base" => "https://api.example.test" })
    api, files, moved = "https://api.example.test/x", "https://files.example.test/f", "https://eu.example.test/x"
    bare = ProjectNameUtilities.mark_bare(files, { "headers" => {} })
    declared = { "servers" => [{ "url" => "https://files.example.test" }] }
    [
      [api, api, {}, nil, true], [files, api, {}, nil, false],
      ["http://api.example.test/x", api, {}, nil, false],
      # A chain that comes back, and a server that the operation declares.
      [api, files, {}, nil, true], [files, api, {}, declared, true],
      # A request that a feature sent elsewhere, credentials and all.
      [moved, moved, {}, nil, true], [files, moved, {}, nil, false],
      [files, files, bare, nil, false], [api, files, bare, nil, true],
    ].each_with_index do |(url, first, fdef, point, held), i|
      assert_equal held, ProjectNameUtilities.trust_holds?(s.ctx(point), url, first, fdef),
        "row #{i}: #{url} after #{first}"
    end
  end

  # --- a server a point declares, as the client reaches it ----------------------

  def server_url(s, server, url, *missing)
    assert_equal({ "url" => url, "missing" => missing }, ProjectNameUtilities.server_url(s.ctx, server),
      JSON.generate(server))
  end

  def self.variables(variable, over = {})
    { "server" => { "variable" => variable } }.merge(over)
  end

  def test_server_variables
    server_url(stack, FILES_SERVER, "https://eu.files.example.test/v1")
    given = stack(options: self.class.variables({ "region" => "us", "other" => "x" }))
    server_url(given, FILES_SERVER, "https://us.files.example.test/v1")
    # Without the template, only a variable the URL still names can be given.
    server_url(given, { "url" => FILES_SERVER["url"], "variables" => FILES_SERVER["variables"] },
      "https://eu.files.example.test/v1")
  end

  def test_server_missing
    open = { "url" => "https://{tenant}.example.test", "variables" => {} }
    server_url(stack, open, "https://{tenant}.example.test", "tenant")
    server_url(stack(testmode: true), open, "https://test-tenant.example.test")
  end

  def test_server_relative
    s = stack(options: { "base" => "https://api.example.test/v2/" })
    server_url(s, { "url" => "/upload" }, "https://api.example.test/upload")
    server_url(s, { "url" => "upload" }, "https://api.example.test/v2/upload")
    server_url(s, { "url" => "/open?next=https://files.example.test/a" },
      "https://api.example.test/open?next=https://files.example.test/a")
    bare = stack(options: { "base" => "https://api.example.test/v2" })
    server_url(bare, { "url" => "?version=2" }, "https://api.example.test/v2?version=2")
  end

  def test_server_origin_variable
    lead = { "url" => "https://files.example.test/files", "template" => "{origin}/files",
             "variables" => { "origin" => "files.example.test" } }
    plain = stack
    server_url(plain, lead, "https://files.example.test/files")
    server_url(stack(options: self.class.variables({ "origin" => "http://localhost:9000" })), lead,
      "http://localhost:9000/files")
    server_url(stack(options: self.class.variables({ "host" => "eu.example.test:8443" },
      { "base" => "https://api.example.test/v2/" })), { "url" => "{host}/v1" }, "https://eu.example.test:8443/v1")
    server_url(stack(options: self.class.variables({ "host" => "/up" }, { "base" => "https://api.example.test/v2/" })),
      { "url" => "{host}/v1" }, "https://api.example.test/up/v1")
    server_url(plain, { "url" => "{host}/v1" }, "{host}/v1", "host")
  end

  def test_server_hyphen_name
    box = { "url" => "https://upload.box.test/api/2.0", "template" => "https://{box-upload-server}/api/2.0",
            "variables" => { "box-upload-server" => "upload.box.test" } }
    plain = stack
    server_url(plain, box, "https://upload.box.test/api/2.0")
    server_url(stack(options: self.class.variables({ "box-upload-server" => "eu.box.test" })), box,
      "https://eu.box.test/api/2.0")
    server_url(plain, { "url" => "https://{tenant-id}.example.test" }, "https://{tenant-id}.example.test",
      "tenant-id")
  end

  def test_server_as_filled
    given = stack(options: self.class.variables({ "region" => "us" }, { "base" => "https://api.example.test" }))
    point = { "servers" => [FILES_SERVER] }
    assert ProjectNameUtilities.api_origin?(given.ctx(point), "https://us.files.example.test/f")
    refute ProjectNameUtilities.api_origin?(given.ctx(point), "https://eu.files.example.test/f"),
      "the server at its default is the API's where the caller filled it"
    open = stack(options: { "base" => "https://api.example.test" })
    refute ProjectNameUtilities.api_origin?(open.ctx({ "servers" => [{ "url" => "https://{tenant}.example.test" }] }),
      "https://acme.example.test/f"), "a server with a variable missing names an origin"
  end

  # --- a bare request -----------------------------------------------------------

  def signed_stack(statuses = [403])
    skip_without_auth
    stack(features: {
      "hmac" => nil,
      "secrets" => { "exchange" => { "active" => true, "url" => "#{bases["api"]}/token",
                                     "statuses" => statuses, "refresh" => REFRESH } },
    }, set: self.class.set(HMAC_SCHEME, BEARER_TOKEN))
  end

  # The chain refreshes the scheme's first token as it resolves, at the first call.
  def resolved(s)
    res, err = s.utility.fetcher.call(s.ctx, "#{bases["api"]}/ok",
      { "method" => "GET", "headers" => self.class.api_headers })
    ok("resolve", res, err)
    reset
  end

  def test_bare_control
    s = signed_stack
    resolved(s)
    res, err = s.utility.fetcher.call(s.ctx, "#{bases["api"]}/guarded",
      { "method" => "GET", "headers" => self.class.api_headers })
    ok("the API refused its own credential", res, err)
    assert_equal 1, refreshed, "tokens refreshed"
    guarded = at("api").select { |a| a["url"].split("?")[0] == "/guarded" }
    assert_equal 2, guarded.length
    assert self.class.holds(guarded[1], REFRESHED), "the refreshed token was not sent again"
    guarded.each do |a|
      refute_empty a["headers"]["x-hmac"].to_s, "the API was not sent a signature"
      assert_equal OPT, a["headers"]["x-opt"]
    end
  end

  def test_bare_other
    s = signed_stack
    resolved(s)
    s.utility.fetcher.call(s.ctx, "#{bases["api"]}/guarded",
      { "method" => "GET", "headers" => self.class.api_headers })
    assert_equal 1, refreshed, "tokens refreshed"
    count = s.signed
    reset

    [["GET", "/denied", 403], ["PUT", "/denied", 403], ["GET", "/unauthorized", 401],
     ["HEAD", "/landed", 200]].each do |method, path, status|
      spec = { "method" => method, "headers" => self.class.stated_headers }
      spec["body"] = "BYTES" if method == "PUT"
      res, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}#{path}", spec)
      ok("#{method} #{path}", res, err, status)
    end
    assert_equal 0, refreshed, "a refusal from another origin refreshed a token"
    assert_equal count, s.signed, "a request to another origin was signed"
    assert_equal 0, at("api").length
    assert_equal 4, at("other").length
    at("other").each do |a|
      assert_equal [], leaked(a), "#{a["method"]} #{a["url"]}"
      assert_equal "bytes=0-9", a["headers"]["range"]
      assert_equal "application/octet-stream", a["headers"]["content-type"]
      refute_equal "PROJECTUSERAGENT", a["headers"]["user-agent"], "sent the SDK's user agent"
    end
  end

  def test_bare_stated
    s = stack(features: { "hmac" => nil })
    c = s.ctx
    refute s.utility.clean_secret.call(c, "x-note", "Token #{STATED}"),
      "the stated credential was a secret before it was stated"
    res, err = ProjectNameUtilities.bare_request(c, "#{bases["declared"]}/landed", {
      "method" => "GET", "headers" => { "authorization" => "Token #{STATED}", "x-amz-meta-note" => "kept" } })
    ok("stated", res, err)
    other = at("other")
    assert_equal 1, other.length
    assert_equal "Token #{STATED}", other[0]["headers"]["authorization"]
    assert_equal "kept", other[0]["headers"]["x-amz-meta-note"]
    refute other[0]["headers"].key?("x-hmac")
    assert s.utility.clean_secret.call(c, "x-note", "Token #{STATED}"), "the stated credential is not masked"
    refute_includes JSON.generate(s.utility.clean.call(c, { "note" => "the token is #{STATED}" })), STATED
    refute s.utility.clean_secret.call(s.ctx, "x-note", "Token #{STATED}"), "a later call masks what this one stated"
    assert_empty s.rootctx.cleancfg["values"].select { |value| value.include?(STATED) },
      "the client kept the stated credential"
  end

  def test_redirect_named
    s = stack
    kept = s.rootctx.cleancfg["values"].dup
    seen = ["CAPSIG", CAPSIG, CAPKEY, CAPTOKEN, bases["otherhost"] + SIGNED_LINK].join(" ")
    hidden = "CAPSIG" + " [redacted]" * 4
    plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    download = s.ctx
    res, err = s.utility.fetcher.call(download, "#{bases["api"]}/signed", {
      "method" => "GET", "headers" => self.class.api_headers,
      "transfer" => { "slot" => "file", "direction" => "read" } })
    ok("signed", res, err)
    assert_equal 1, at("other").length
    assert_equal hidden, s.utility.clean.call(download, seen)
    assert_equal plain, s.utility.clean.call(download, plain)

    # An answer that names a resource there, as the create of an upload session does.
    create = s.ctx({})
    create.spec = ProjectNameSpec.new({ "base" => bases["api"], "path" => "created", "method" => "POST" })
    create.result = ProjectNameResult.new({})
    response, err = s.utility.make_request.call(create)
    assert_nil err
    assert_equal 201, response.status
    assert_equal hidden, s.utility.clean.call(create, seen)
    assert_equal plain, s.utility.clean.call(create, plain)

    assert_equal kept, s.rootctx.cleancfg["values"]
    assert_equal seen, s.utility.clean.call(s.ctx, seen)
  end

  def test_bare_redirected
    s = stack(features: { "hmac" => nil })
    count = s.signed
    ["/hop-same", "/hop"].each do |path|
      res, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}#{path}",
        { "method" => "GET", "headers" => { "authorization" => "Token #{STATED}" } })
      ok(path, res, err)
    end
    assert_equal count, s.signed, "a hop of a bare request was signed"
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
    "adds, as a number" => [HEADED.call(->(h) { h.merge("x-added" => 99999) }), "x-added"],
    "adds, as a list" => [HEADED.call(->(h) { h.merge("x-added" => ["added-value", "b"]) }), "x-added"],
    "changes" => [HEADED.call(->(h) { h.merge("range" => "bytes=0-99999") }), "range"],
    "changes, spelled otherwise" => [HEADED.call(->(h) { h.merge("Range" => "bytes=0-99999") }), "range"],
    "removes" => [HEADED.call(->(h) { h.reject { |k, _| k == "content-type" } }), "content-type"],
  }.freeze

  { "alone" => {}, "under hmac" => { "hmac" => nil } }.each do |under, features|
    WRAPPERS.each do |label, (wrap, name)|
      define_method("test_bare_wrapped #{label}, #{under}") do
        s = stack(features: features, wrap: wrap)
        %w[GET HEAD PUT].each do |method|
          spec = { "method" => method, "headers" => self.class.stated_headers }
          spec["body"] = "BYTES" if method == "PUT"
          _, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed", spec)
          refused("#{label} #{method}", err, name, "added-value", "99999")
        end
        assert_equal 0, at("other").length, "#{label}: a refused request was sent"
        res, err = s.utility.fetcher.call(s.ctx, "#{bases["api"]}/ok",
          { "method" => "GET", "headers" => self.class.api_headers })
        ok("#{label}: the wrapper broke an API request", res, err)
        assert_equal 1, at("api").length
      end
    end
  end

  def test_bare_moved
    moved = lambda do |inner|
      ->(fctx, _url, fetchdef) { inner.call(fctx, "#{self.class.bases["otherhost"]}/moved", fetchdef) }
    end
    posted = lambda do |inner|
      ->(fctx, url, fetchdef) { inner.call(fctx, url, fetchdef.merge("method" => "POST")) }
    end
    { "moves" => [moved, "URL"], "posts" => [posted, "method"] }.each do |label, (wrap, word)|
      reset
      s = stack(wrap: wrap)
      _, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed", { "method" => "GET" })
      refused(label, err, word)
      assert_equal 0, all.length, "#{label}: a refused request was sent"
    end
  end

  def test_bare_rebuilt
    rebuilt = lambda do |inner|
      ->(fctx, url, fetchdef) { inner.call(fctx, url, { "method" => fetchdef["method"], "headers" => fetchdef["headers"] }) }
    end
    added = lambda do |inner|
      lambda do |fctx, url, fetchdef|
        inner.call(fctx, url, { "method" => fetchdef["method"],
                                "headers" => fetchdef["headers"].merge("authorization" => "Bearer #{BEARER}") })
      end
    end
    features = lambda do
      { "hmac" => nil,
        "secrets" => { "exchange" => { "active" => true, "url" => "#{bases["api"]}/token", "statuses" => [401, 403] } } }
    end

    s = stack(features: features.call, wrap: rebuilt, set: self.class.set(HMAC_SCHEME, BEARER_TOKEN))
    c = s.ctx
    res, err = ProjectNameUtilities.bare_request(c, "#{bases["declared"]}/unauthorized",
      { "method" => "GET", "headers" => { "range" => "bytes=0-9" } })
    ok("rebuilt", res, err, 401)
    assert_equal 0, s.signed, "a request to another origin was signed"
    assert_equal 0, refreshed, "a refusal from another origin refreshed a token"
    other = at("other")
    assert_equal 1, other.length
    assert_equal [], leaked(other[0])
    assert_equal "bytes=0-9", other[0]["headers"]["range"]
    assert_equal [], c.out["bare"], "the call holds a request it sent"

    reset
    u = stack(features: features.call, wrap: added, set: self.class.set(HMAC_SCHEME, BEARER_TOKEN))
    _, err = ProjectNameUtilities.bare_request(u.ctx, "#{bases["declared"]}/landed", { "method" => "GET" })
    refused("added", err, "authorization", BEARER)
    assert_equal 0, all.length, "a refused request was sent"
  end

  def test_bare_rebuilt_moved
    { "adds a query" => ->(url) { "#{url}?added=1" },
      "another host" => ->(_url) { "#{bases["otherhost"]}/moved" } }.each do |label, move|
      [{}, { "authorization" => "Bearer #{BEARER}" }].each do |added|
        reset
        wrap = lambda do |inner|
          lambda do |fctx, url, fetchdef|
            inner.call(fctx, move.call(url), { "method" => fetchdef["method"],
                                               "headers" => fetchdef["headers"].merge(added) })
          end
        end
        s = stack(features: {
          "hmac" => nil,
          "secrets" => { "exchange" => { "active" => true, "url" => "#{bases["api"]}/token", "statuses" => [401, 403] } },
        }, wrap: wrap, set: self.class.set(HMAC_SCHEME, BEARER_TOKEN))
        _, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed", { "method" => "GET" })
        refused(label, err, "URL", BEARER)
        assert_equal 0, s.signed, "#{label}: a request to another origin was signed"
        assert_equal 0, all.length, "#{label}: a refused request was sent"
      end
    end
  end

  def test_bare_beside_api
    wrap = lambda do |inner|
      lambda do |fctx, url, fetchdef|
        own, err = inner.call(fctx, "#{bases["api"]}/ok", { "method" => "GET", "headers" => {} })
        ok("the API request beside it", own, err)
        inner.call(fctx, url, fetchdef)
      end
    end
    s = stack(features: { "hmac" => nil }, wrap: wrap)
    res, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed", { "method" => "GET" })
    ok("bare", res, err)
    assert_equal [["api", "/ok", true], ["other", "/landed", false]],
      all.map { |a| [a["where"], a["url"], a["headers"].key?("x-hmac")] }
  end

  def test_bare_uncounted
    sent = []
    answer = lambda do |_fctx, url, fetchdef|
      sent << "#{fetchdef.key?("bare") ? "bare" : "api"} #{url}"
      [self.class.answer, nil]
    end
    s = stack(base: answer, features: {
      "cost" => { "header" => "x-cost" },
      "ratelimit" => { "rate" => 100, "burst" => 3 },
      "cache" => { "ttl" => 10000 },
    })
    2.times do
      res, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/file", { "method" => "GET" })
      ok("bare", res, err)
    end
    file = "bare #{bases["declared"]}/file"
    assert_equal [file, file], sent
    assert_equal 0, s.attempts, "cost counted a bare request"
    cost = s.client.instance_variable_get(:@_cost) || {}
    assert_nil cost["last"], "cost recorded a bare request"
    assert_equal 3.0, s.state("ratelimit", "tokens").to_f, "ratelimit spent a token on a bare request"
    assert_equal 0, s.state("cache", "store").length, "cache stored a bare request's answer"

    2.times do
      res, err = s.utility.fetcher.call(s.ctx, "#{bases["api"]}/ok",
        { "method" => "GET", "headers" => self.class.api_headers })
      ok("api", res, err)
    end
    assert_equal ["api #{bases["api"]}/ok"], sent[2..]
    assert_equal 1, s.attempts
    assert_equal "header", s.cost_source
    assert_operator s.state("ratelimit", "tokens").to_f, :<, 3.0, "ratelimit spent no token on an API request"
    assert_equal 1, s.state("cache", "store").length, "cache did not store an API answer"
  end

  def test_bare_respelled
    respelled = lambda do |inner|
      lambda do |fctx, url, fetchdef|
        inner.call(fctx, url, fetchdef.merge("headers" => fetchdef["headers"].merge("Authorization" => "Bearer #{BEARER}")))
      end
    end
    s = stack(wrap: respelled)
    _, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed",
      { "method" => "GET", "headers" => { "authorization" => "Token #{STATED}" } })
    refused("respelled", err, "authorization", BEARER, STATED)
    assert_equal 0, at("other").length, "a refused request was sent"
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
      s = stack(wrap: HEADED.call(carry))
      _, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed",
        { "method" => "GET", "headers" => self.class.stated_headers })
      refused(label, err, "authorization", BEARER)
      assert_equal 0, at("other").length, "#{label}: a refused request was sent"
    end
  end

  UNREADABLE = {
    "a string" => ->(_h) { "authorization: Bearer #{BEARER}" },
    "a name that is not a name" => ->(_h) { { 1 => "Bearer #{BEARER}" } },
  }.freeze

  UNREADABLE.each do |label, carry|
    define_method("test_bare_unreadable #{label}") do
      s = stack(wrap: HEADED.call(carry))
      _, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/landed", { "method" => "GET" })
      refused(label, err, "cannot be read", BEARER)
      assert_equal 0, at("other").length, "#{label}: a refused request was sent"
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
      c = stack.ctx
      res, err = ProjectNameUtilities.bare_request(c, "#{bases["declared"]}/landed", {
        "method" => "PUT", "headers" => { "content-type" => "application/octet-stream" }, "body" => body.call(c) })
      ok(label, res, err)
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
        [self.class.response(403, "content-type" => "application/json"), nil]
      end
      opts = name == "secrets" ? { "exchange" => fopts["exchange"].merge("url" => "#{bases["api"]}/token") } : fopts
      s = stack(features: { name => opts }, base: recorder)
      res, err = ProjectNameUtilities.bare_request(s.ctx, "#{bases["declared"]}/denied",
        { "method" => "GET", "headers" => self.class.stated_headers })
      ok(name, res, err, 403)
      assert_equal 1, sent.length, "#{name}: sent #{sent.length} times"
      assert_equal self.class.stated_headers, sent[0]["headers"]
      assert ProjectNameUtilities.bare?(sent[0]), "#{name}: no longer bare"
      assert_equal "omit", sent[0]["credentials"]
    end
  end

  # --- the redirect loop asks api_origin? ---------------------------------------

  def self.declaring(server)
    { "servers" => [{ "url" => "#{server}/api/2.0" }] }
  end

  def test_redirect_declared
    s = stack
    res, err = ProjectNameUtilities::Fetcher.call(s.ctx(self.class.declaring(bases["declared"])),
      "#{bases["api"]}/up", { "method" => "GET", "headers" => self.class.api_headers })
    ok("declared", res, err)
    landed = at("other")
    assert_equal 1, landed.length
    assert_equal bases["declared"], landed[0]["origin"]
    self.class.api_headers.each { |name, value| assert_equal value, landed[0]["headers"][name], name }
  end

  ELSEWHERE = {
    "another host than the declared server" => ["/up-other", "declared"],
    "a point that declares none" => ["/up", {}],
    "no point" => ["/up", nil],
  }.freeze

  ELSEWHERE.each do |label, (path, point)|
    define_method("test_redirect_elsewhere #{label}") do
      s = stack
      at_point = point == "declared" ? self.class.declaring(bases["declared"]) : point
      res, err = ProjectNameUtilities::Fetcher.call(s.ctx(at_point), "#{bases["api"]}#{path}",
        { "method" => "GET", "headers" => self.class.api_headers })
      ok(path, res, err)
      landed = at("other")
      assert_equal 1, landed.length
      %w[authorization x-api-key cookie].each do |name|
        refute landed[0]["headers"].key?(name), "#{path}: carried #{name}"
      end
      assert_equal OPT, landed[0]["headers"]["x-opt"]
    end
  end

  # A declared server named by another host than the base's.
  { "to the declared host" => ["/up-other", true], "to the base host" => ["/up", false] }.each do |label, (path, kept)|
    define_method("test_redirect_host #{label}") do
      s = stack
      res, err = s.utility.fetcher.call(s.ctx(self.class.declaring(bases["otherhost"])), "#{bases["api"]}#{path}",
        { "method" => "GET", "headers" => self.class.api_headers })
      ok(path, res, err)
      landed = at("other")
      assert_equal 1, landed.length
      %w[authorization x-api-key cookie].each do |name|
        assert_equal kept, landed[0]["headers"].key?(name), "#{path}: #{name}"
      end
    end
  end

  def test_redirect_signed_again
    s = stack(features: { "hmac" => nil })
    res, err = s.utility.fetcher.call(s.ctx(self.class.declaring(bases["declared"])), "#{bases["api"]}/up",
      { "method" => "GET", "headers" => self.class.api_headers })
    ok("signed again", res, err)
    assert_equal 2, s.signed
    api = at("api")
    other = at("other")
    assert_equal 1, api.length
    assert_equal 1, other.length
    first = api[0]["headers"]["x-hmac"].to_s
    again = other[0]["headers"]["x-hmac"].to_s
    refute_empty first
    refute_empty again
    refute_equal first, again, "not signed afresh"
  end

  def test_redirect_left_never_signed
    s = stack(features: { "hmac" => nil })
    res, err = s.utility.fetcher.call(s.ctx(self.class.declaring(bases["declared"])), "#{bases["api"]}/away-back",
      { "method" => "GET", "headers" => self.class.api_headers })
    ok("left", res, err)
    assert_equal 1, s.signed
    assert_equal ["api /away-back signed", "other /back -", "api /home -"],
      all.map { |a| "#{a["where"]} #{a["url"]} #{a["headers"].key?("x-hmac") ? "signed" : "-"}" }
  end

  PRICED = {
    "a declared server" => ["/up", true, "header"],
    "another host than the declared server" => ["/up-other", true, "unit"],
    "a point that declares none" => ["/up", false, "unit"],
  }.freeze

  PRICED.each do |label, (path, declares, source)|
    define_method("test_redirect_cost_price #{label}") do
      s = stack(features: { "cost" => { "header" => "x-cost", "unit" => 1 } })
      point = declares ? self.class.declaring(bases["declared"]) : {}
      res, err = s.utility.fetcher.call(s.ctx(point), "#{bases["api"]}#{path}",
        { "method" => "GET", "headers" => self.class.api_headers })
      ok(path, res, err)
      assert_equal source, s.cost_source
    end
  end

  def test_redirect_cost_no_origin
    answer = ->(_fctx, _url, _fetchdef) { [self.class.answer, nil] }
    ["", bases["api"]].each do |base|
      s = stack(base: answer, options: { "base" => base },
        features: { "cost" => { "header" => "x-cost", "unit" => 1 } })
      res, err = s.utility.fetcher.call(s.ctx, "/planet/p01", { "method" => "GET", "headers" => {} })
      ok(base.inspect, res, err)
      assert_equal "header", s.cost_source, base.inspect
    end
  end

  def test_redirect_cost_cached
    s = stack(features: { "cache" => { "ttl" => 10000 }, "cost" => { "header" => "x-cost", "unit" => 1 } })
    %w[stored replayed].each do |round|
      res, err = s.utility.fetcher.call(s.ctx(self.class.declaring(bases["declared"])), "#{bases["api"]}/up-other",
        { "method" => "GET", "headers" => self.class.api_headers })
      ok(round, res, err)
      assert_equal "#{bases["otherhost"]}/landed", res["url"], "#{round}: answered by"
      assert_equal "unit", s.cost_source, round
    end
    assert_equal 1, s.state("cache", "store").length
  end

  # --- what a generated client sends to another origin --------------------------

  # The first entity, by name, whose load the config declares at one point with
  # no path parameter, and that point; nil where none. A plain load takes no
  # action and gives no bytes.
  def self.load_point(client)
    entities = client.get_root_ctx.config["entity"] || {}
    entities.keys.sort.each do |name|
      points = ProjectNameTestRunner.walk(entities, "#{name}.op.load.points") || []
      next unless points.is_a?(Array) && 1 == points.length
      next if points[0].dig("select", "$action") || points[0].dig("response", "binary")
      params = (points[0]["parts"] || []).select { |part| part.is_a?(String) && part.start_with?("{") }
      return [name, points[0]] if params.empty?
    end
    nil
  end

  # A client of these options, its auth off unless they say otherwise, whose
  # entity's load declares these servers, and the load itself, which answers the
  # error it raised, if any.
  def entity(options, servers = nil)
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "auth" => { "active" => false } }.merge(options)))
    found = self.class.load_point(client)
    skip "this SDK has no entity whose load takes no path parameter" if found.nil?
    name, point = found
    unless servers.nil?
      # The client reads the config its root context holds: a copy along the path.
      rootctx = client.get_root_ctx
      config = rootctx.config.dup
      entities = config["entity"].dup
      made = entities[name].dup
      ops = made["op"].dup
      load = ops["load"].dup
      load["points"] = [point.merge("servers" => servers)]
      ops["load"] = load
      made["op"] = ops
      entities[name] = made
      config["entity"] = entities
      rootctx.config = config
    end
    run = lambda do
      accessor = ProjectNameSDK.public_instance_methods(false).find do |m|
        next false unless m.to_s.match?(/\A[A-Z]/)
        made = begin
          client.public_send(m, nil)
        rescue StandardError
          nil
        end
        made.respond_to?(:get_name) && name == made.get_name
      end
      next RuntimeError.new("no accessor for #{name}") if accessor.nil?
      begin
        client.public_send(accessor, nil).load({}, nil)
        nil
      rescue StandardError => err
        err
      end
    end
    [client, run]
  end

  # The options of a client holding a credential its scheme sends as given,
  # where this SDK declares one; else its auth is off.
  def self.credentialed(over = {})
    options = { "headers" => { "x-opt" => OPT, "cookie" => "origin-probe=#{COOKIE}" }, "auth" => { "active" => false } }
    keyed = false
    unless (ProjectNameConfig.shared_config["sets"] || []).empty?
      opts = ProjectNameTestRunner.keyed(ProjectNameTestRunner.credential(BEARER), ProjectNameTestRunner::RAW)
      unless opts.nil?
        options = options.merge("auth" => { "active" => true }).merge(opts)
        keyed = true
      end
    end
    [options.merge(over), keyed]
  end

  # Whether this SDK's credential is itself a header named Cookie, which the API
  # is then sent in place of the options'.
  def self.replaced
    keyed = ProjectNameTestRunner.keyed(ProjectNameTestRunner.credential(BEARER), ProjectNameTestRunner::RAW)
    auth = (ProjectNameTestRunner.scheme_of(keyed) || {})["auth"] || {}
    !%w[query cookie].include?(auth["in"]) && "cookie" == auth["name"].to_s.downcase
  end

  # The caller's own cookie, beside which the SDK may place its credential's.
  def self.cookie_held(arrival)
    replaced || (arrival["headers"]["cookie"] || "").split("; ").include?("origin-probe=#{COOKIE}")
  end

  def skip_unkeyed(keyed)
    skip ProjectNameTestRunner::UNRAW unless keyed
  end

  def self.failed(err)
    err.nil? ? "" : err.message
  end

  def test_client_direct_without_base
    options, keyed = self.class.credentialed({ "base" => "" })
    skip_unkeyed(keyed)
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(options))
    res = client.direct({ "path" => "#{bases["otherhost"]}/direct", "method" => "GET" })
    assert_equal true, res["ok"], res.inspect
    got = at("other")
    assert_equal 0, at("api").length
    assert_equal 1, got.length
    assert_equal bases["otherhost"], got[0]["origin"]
    assert self.class.holds(got[0], BEARER), "not sent with its credential"
    assert_equal OPT, got[0]["headers"]["x-opt"]
    assert self.class.cookie_held(got[0]), got[0]["headers"]["cookie"].inspect
  end

  def test_client_direct_with_base
    options, = self.class.credentialed({ "base" => bases["api"] })
    client = ProjectNameSDK.new(ProjectNameTestRunner.at_path(options))
    client.direct({ "path" => "#{bases["otherhost"]}/direct", "method" => "GET" })
    assert_equal 0, at("other").length
    assert_equal 1, at("api").length
  end

  # Whether a redirect to another origin is followed: only a GET or a HEAD is, without a body.
  def self.hops(arrival)
    arrival["body"].empty? && %w[GET HEAD].include?(arrival["method"])
  end

  # Where the SDK places its credential in a header, a redirect carries it.
  def self.header_held(arrival)
    arrival["headers"].values.any? { |v| v.include?(BEARER) }
  end

  def test_client_redirect_declared
    options, keyed = self.class.credentialed({ "base" => bases["api"] })
    skip_unkeyed(keyed)
    _, load = entity(options, [{ "url" => bases["declared"] }])
    move("#{bases["declared"]}/landed")
    err = load.call
    assert_nil err, self.class.failed(err)
    api = at("api")
    got = at("other")
    if 1 != api.length || !self.class.header_held(api[0])
      skip "this SDK places its credential outside the headers, where a redirect's Location replaces it"
    end
    unless self.class.hops(api[0])
      assert_equal 0, got.length, JSON.generate(all)
      return
    end
    assert_equal 1, got.length
    assert_equal "#{bases["declared"]}/landed", got[0]["origin"] + got[0]["url"]
    assert self.class.header_held(got[0]), "not carried to the declared server"
    assert self.class.cookie_held(got[0]), got[0]["headers"]["cookie"].inspect
    assert_equal OPT, got[0]["headers"]["x-opt"]
  end

  def test_client_declared_server
    options, keyed = self.class.credentialed(self.class.baseless)
    _, control = entity(options.merge("base" => bases["api"]))
    err = control.call
    assert_nil err, self.class.failed(err)
    path = at("api")[0]["url"]
    reset

    _, load = entity(options, [{ "url" => bases["declared"] }])
    err = load.call
    assert_nil err, self.class.failed(err)
    got = at("other")
    assert_equal 0, at("api").length, "not sent to the declared server"
    assert_equal 1, got.length
    assert_equal "#{bases["declared"]}#{path}", got[0]["origin"] + got[0]["url"]
    assert self.class.holds(got[0], BEARER), "sent without its credential" if keyed

    reset
    _, load = entity(options.merge("base" => bases["api"]), [{ "url" => bases["declared"] }])
    err = load.call
    assert_nil err, self.class.failed(err)
    assert_equal 0, at("other").length, "the caller's base did not win"
    assert_equal 1, at("api").length
    assert_equal path, at("api")[0]["url"]
  end

  # The server variables the API's own base names and leaves empty, each at test
  # mode's value: a client that gives no base is refused where one is missing.
  def self.own_variables(more = {})
    own = ProjectNameConfig.shared_config["options"] || {}
    base = ProjectNameTestRunner.walk(own, ProjectNameTestRunner.path_of("base"))
    held = ProjectNameTestRunner.walk(own, ProjectNameTestRunner.path_of("server.variable")) || {}
    names = base.is_a?(String) ? base.scan(/\{([A-Za-z0-9_]+)\}/).flatten : []
    names.select { |name| [nil, ""].include?(held[name]) }.to_h { |name| [name, "test-#{name}"] }.merge(more)
  end

  # Options that give no base.
  def self.baseless(variable = {})
    own = own_variables(variable)
    own.empty? ? {} : variables(own)
  end

  # The method a load goes out by, and the path it adds to its server's own:
  # none for a GraphQL one.
  def own_route
    _, control = entity({ "base" => "#{bases["api"]}/control" })
    err = control.call
    assert_nil err, self.class.failed(err)
    arrival = at("api")[0]
    assert arrival["url"].start_with?("/control"), "sent to #{arrival["url"]}"
    reset
    [arrival["method"], arrival["url"]["/control".length..]]
  end

  def sent
    at("other").map { |a| "#{a["method"]} #{a["origin"]}#{a["url"]}" }
  end

  def required(err, name)
    assert_kind_of ProjectNameError, err, "not refused for #{name}"
    assert_equal "server_var_required", err.code, err.message
    assert_includes err.message, "'#{name}'"
    assert_includes err.message, ProjectNameUtilities::OPTION["server.variable"]["path"]
  end

  def test_client_server_variable
    method, route = own_route

    servers = [{ "url" => "#{bases["declared"]}/{ver}", "variables" => { "ver" => "" } }]
    _, load = entity(self.class.baseless({ "ver" => "v9" }), servers)
    err = load.call
    assert_nil err, self.class.failed(err)
    assert_equal ["#{method} #{bases["declared"]}/v9#{route}"], sent

    reset
    _, load = entity(self.class.baseless, servers)
    required(load.call, "ver")
    assert_equal 0, all.length, "a call without its server variable was sent"
  end

  def test_client_server_variable_default
    entry = ProjectNameUtilities::OPTION["server.variable"]
    skip "this SDK has no server.variable option" unless entry.is_a?(Hash) && true == entry["active"]
    unless self.class.own_variables.empty?
      skip "this API's own base names a server variable, so a client that sets none is refused"
    end
    had = entry.key?("default")
    prior = entry["default"]
    entry["default"] = { "zone" => "z1" }
    begin
      method, route = own_route
      at_zone = ->(zone) { ["#{method} #{bases["declared"]}/#{zone}#{route}"] }
      servers = [{ "url" => "#{bases["declared"]}/{zone}", "variables" => { "zone" => "" } }]

      _, load = entity({}, servers)
      err = load.call
      assert_nil err, self.class.failed(err)
      assert_equal at_zone.call("z1"), sent

      reset
      _, load = entity(self.class.baseless({ "zone" => "z2" }), servers)
      err = load.call
      assert_nil err, self.class.failed(err)
      assert_equal at_zone.call("z2"), sent

      reset
      _, load = entity(self.class.baseless({ "ver" => "v9" }), servers)
      required(load.call, "zone")
      assert_equal 0, all.length, "a call without its server variable was sent"
    ensure
      had ? entry["default"] = prior : entry.delete("default")
    end
  end

  def test_client_guarded
    mine_sent = []
    mine = lambda do |_fctx, url, fetchdef|
      mine_sent << "#{fetchdef["credentials"]} #{url} #{JSON.generate(fetchdef["headers"])}"
      [self.class.response(200, "content-type" => "application/json"), nil]
    end
    built = lambda do
      ProjectNameUtilities.mark_bare("#{bases["declared"]}/file",
        { "method" => "GET", "headers" => { "range" => "bytes=0-9" } })
    end
    supplied = ProjectNameSDK.new(ProjectNameTestRunner.at_path({ "base" => bases["api"], "auth" => { "active" => false },
                                                                  "utility" => { "fetcher" => mine } }))
    [supplied, ProjectNameSDK.test].each do |client|
      utility = client.get_utility
      c = utility.make_context.call({ "opname" => "direct" }, client.get_root_ctx)
      added = built.call
      added["headers"]["authorization"] = "Bearer #{BEARER}"
      [["#{bases["declared"]}/file", added], ["#{bases["otherhost"]}/file", built.call]].each do |url, fetchdef|
        _, err = utility.fetcher.call(c, url, fetchdef)
        refused(url, err, "", BEARER)
      end
    end
    assert_equal 0, mine_sent.length
    utility = supplied.get_utility
    c = utility.make_context.call({ "opname" => "direct" }, supplied.get_root_ctx)
    res, err = utility.fetcher.call(c, "#{bases["declared"]}/file", built.call)
    ok("guarded", res, err)
    assert_equal ["omit #{bases["declared"]}/file {\"range\":\"bytes=0-9\"}"], mine_sent
  end

  { "from a declared server" => true, "from the base" => false }.each do |label, declares|
    define_method("test_client_redirect_elsewhere #{label}") do
      options, = self.class.credentialed({ "base" => bases["api"] })
      servers = nil
      if declares
        servers = [{ "url" => bases["declared"] }]
        move("#{bases["otherhost"]}/landed")
      else
        move("#{bases["declared"]}/landed")
      end
      _, load = entity(options, servers)
      err = load.call
      assert_nil err, self.class.failed(err)
      got = at("other")
      unless self.class.hops(at("api")[0])
        assert_equal 0, got.length, JSON.generate(all)
        next
      end
      assert_equal 1, got.length, JSON.generate(all)
      %w[authorization cookie].each do |name|
        refute got[0]["headers"].key?(name), "carried #{name}"
      end
      refute self.class.holds(got[0], BEARER), "carried the credential"
      assert_equal OPT, got[0]["headers"]["x-opt"]
    end
  end
end
