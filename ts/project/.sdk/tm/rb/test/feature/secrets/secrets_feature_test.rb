# Behavioural tests for the secrets feature (vendored voxgig_sekreto) - the
# ruby port of tm/ts/test/feature/secrets/Secrets.test.ts.
#
# The contract under test: the credential OPTION keeps its exact old meaning
# and always wins, because the feature places it FIRST in the provider chain
# (a provider named 'options') - explicit-beats-lookup falls out of
# sekreto's first-hit rule rather than from special-case logic. With the
# feature inactive nothing changes at all. With it active and the option
# unset, the chain (env, a custom provider, a vault) supplies the credential
# instead.
#
# This file lives in the test `feature/` container on purpose: `target add`
# trims it, along with the feature source and the vendored library, for a
# project whose model does not select `secrets`.
#
# The credential is asserted ON THE WIRE: a live-mode client with a
# recording system.fetch, driven through real entity operations AND through
# `direct()`. An options-level assertion would pass for a port that never
# consults the value, and the raw paths run NO feature hooks - which is
# exactly why resolution lives at the transport seam.

require "minitest/autorun"
require "json"
require "socket"
require "stringio"
require "uri"

require_relative "../../../ProjectName_sdk"
require_relative "../../runner"

class SecretsFeatureTest < Minitest::Test
  # EVERYTHING BUT THE TEST CLASS IS NESTED. Ruby has ONE constant namespace
  # and reassigning a constant silently replaces it, so a top-level helper here
  # is a name an API entity could clobber (helpers/naming.ts RB_SDK_CONSTANTS
  # is the guard, and the shortest list is the safest one). Nested constants
  # resolve lexically inside the instance methods below, so nothing else
  # changes.
  ENVPREFIX = "PROJECTENV_TEST_SECRETS_"

  # The scheme these clients use, the option it reads its credential from, and
  # the name an env provider finds it under.
  SCHEME = begin
    pinned = ProjectNameTestRunner.keyed({})
    pinned.nil? ? nil : ProjectNameTestRunner.scheme_of(pinned)
  end
  CREDID = ProjectNameTestRunner.slot_ids(SCHEME)[0] || "apikey"
  CREDKEY = CREDID.tr(".", "_").upcase

  # Where the credential travels, as the scheme places it.
  CREDIN = begin
    where = ((SCHEME || {})["auth"] || {})["in"]
    where.is_a?(String) && !where.empty? ? where : "header"
  end

  # The name the credential travels under: the DEFAULT client's auth.name, a
  # header's lower-cased as prepare_auth sends it. Read from a default client
  # because a test's auth switched off leaves no name to read.
  CREDNAME = begin
    auth = ProjectNameTestRunner.at_home(ProjectNameSDK.test(nil,
      ProjectNameTestRunner.keyed({}) || {}).options)["auth"]
    name = auth.is_a?(Hash) ? auth["name"] : nil
    if name.is_a?(String) && !name.empty?
      "header" == CREDIN ? name.downcase : name
    else
      "authorization"
    end
  end

  # The form prepare_auth writes, from the DEFAULT client's auth: under Basic
  # the token is the user half of the encoded pair, and a prefix is
  # space-joined. The query and the cookie take the key as it is.
  CREDFORM = begin
    auth = "header" == CREDIN ? ProjectNameTestRunner.at_home(ProjectNameSDK.test(nil,
      ProjectNameTestRunner.keyed({}) || {}).options)["auth"] : {}
    auth = {} unless auth.is_a?(Hash)
    prefix = auth["prefix"].is_a?(String) ? auth["prefix"] : ""
    { "prefix" => prefix, "basic" => "basic" == (SCHEME || {})["kind"] }
  end

  # The credential at its option, for the scheme these clients use.
  def self.cred(value, second = nil)
    ProjectNameTestRunner.credential(value, second, SCHEME)
  end

  OFF = { "active" => false }.freeze

  # The credential a request carries where the scheme places it, nil where
  # it carries none. A second copy reads as both, joined, so a request still
  # holding the refused one fails.
  def self.placed(url, headers)
    headers = {} unless headers.is_a?(Hash)
    found = []
    if "query" == CREDIN
      query = url.to_s.partition("?")[2]
      query.split("&").each do |pair|
        key, val = pair.split("=", 2)
        found << URI.decode_www_form_component(val.to_s) if CREDNAME == URI.decode_www_form_component(key.to_s)
      end
    elsif "cookie" == CREDIN
      headers["cookie"].to_s.split(";").each do |piece|
        key, val = piece.strip.split("=", 2)
        found << val.to_s if CREDNAME == key
      end
    elsif headers.key?(CREDNAME)
      found << headers[CREDNAME].to_s
    end
    found.empty? ? nil : found.join(", ")
  end

  # ---------------------------------------------------------------------
  # The recording transport: system.fetch for a LIVE client, scripting one
  # status per API call (the last repeating) and a token endpoint for the
  # exchange tests.

  class Wire
    # `expires` is the expires_in on each token, when set; past `tokenok`
    # refreshes the token endpoint answers 500. With `marked` it answers by its
    # text alone, after a byte-order mark.
    attr_accessor :apistatus, :tokens, :tokenpath, :respfield, :expires, :tokenok, :marked

    def initialize
      @calls = []
      @apistatus = [200]
      @tokens = ["ACCESS01", "ACCESS02", "ACCESS03"]
      @tokenpath = "auth/token"
      @respfield = "access_token"
      @issued = 0
      @apicalls = 0
      @expires = nil
      @tokenok = nil
      @marked = false
      @lock = Mutex.new
    end

    # The Proc the SDK options take as system.fetch.
    def fetch
      wire = self
      ->(fullurl, fetchdef) { wire.record(fullurl, fetchdef) }
    end

    def record(fullurl, fetchdef)
      @lock.synchronize do
        headers = fetchdef["headers"].is_a?(Hash) ? fetchdef["headers"] : {}
        auth = SecretsFeatureTest.placed(fullurl, headers)
        @calls << {
          "url" => fullurl,
          "auth" => auth,
          "has" => !auth.nil?,
          "values" => headers.values.map(&:to_s).join("\n"),
          "headers" => headers.dup,
          "body" => fetchdef["body"],
          "redirect" => fetchdef["redirect"],
          "ctype" => headers["content-type"],
          "authz" => headers["authorization"],
        }

        if _istoken(fullurl)
          if !@tokenok.nil? && @tokenok <= @issued
            return [{ "status" => 500, "statusText" => "X", "headers" => {},
                      "json" => -> { {} } }, nil]
          end
          token = @tokens[[@issued, @tokens.length - 1].min]
          @issued += 1
          payload = { @respfield => token }
          payload["expires_in"] = @expires unless @expires.nil?
          return [{ "status" => 200, "headers" => {}, "body" => "\uFEFF" + JSON.generate(payload) }, nil] if @marked
          return [{ "status" => 200, "statusText" => "OK", "headers" => {},
                    "json" => -> { payload } }, nil]
        end

        status = @apistatus[[@apicalls, @apistatus.length - 1].min]
        @apicalls += 1
        payload = { "ok" => status < 400 }
        [{ "status" => status, "statusText" => "X", "headers" => {},
           "json" => -> { payload } }, nil]
      end
    end

    # This transport with a token endpoint `answer` has the last word on: given
    # what a refresh sent, it gives the fields it adds, or nil to refuse it.
    def answering(answer)
      lambda do |fullurl, fetchdef|
        res, err = record(fullurl, fetchdef)
        if _istoken(fullurl)
          added = answer.call(JSON.parse(fetchdef["body"]))
          payload = added.nil? ? {} : res["json"].call.merge(added)
          res = res.merge("status" => added.nil? ? 401 : 200, "json" => -> { payload })
        end
        [res, err]
      end
    end

    def calls
      @lock.synchronize { @calls.dup }
    end

    # The recorded calls that did NOT go to the token endpoint.
    def api
      calls.reject { |c| _istoken(c["url"]) }
    end

    def token
      calls.select { |c| _istoken(c["url"]) }
    end

    def _istoken(url)
      url.to_s.end_with?("/" + @tokenpath)
    end
  end

  # A sekreto provider built in code: the contract is structural (lookup +
  # describe), and rb's ProjectNameStruct.clone preserves a bare object by
  # reference, so it reaches the feature as itself.
  class CustomProvider
    def initialize(&lookup)
      @lookup = lookup
    end

    def lookup(name)
      @lookup.call(name)
    end

    def describe
      "custom:test"
    end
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

  # A one-connection-at-a-time HTTP stand-in, in stdlib sockets alone: the
  # raw-fallback exchange has to be exercised over REAL HTTP (that is the
  # whole point of the lane), and webrick is a bundled gem a consumer's ruby
  # may not carry. Answers the token endpoint with an access token and every
  # other path with an empty JSON body, recording what each request carried.
  class HttpStub
    def initialize
      @lock = Mutex.new
      @refresh = nil
      @auth = nil
    end

    def start
      @server = TCPServer.new("127.0.0.1", 0)
      port = @server.addr[1]
      @thread = Thread.new { serve }
      port
    end

    def stop
      @running = false
      @server.close rescue nil
      @thread&.join
    end

    def refresh
      @lock.synchronize { @refresh }
    end

    def auth
      @lock.synchronize { @auth }
    end

    def serve
      @running = true
      while @running
        socket = begin
          @server.accept
        rescue StandardError
          break
        end
        begin
          handle(socket)
        ensure
          socket.close rescue nil
        end
      end
    end

    def handle(socket)
      request = socket.gets.to_s
      path = request.split(" ")[1].to_s

      headers = {}
      while (line = socket.gets)
        line = line.chomp
        break if line.empty?
        k, v = line.split(":", 2)
        headers[k.to_s.downcase.strip] = v.to_s.strip
      end

      length = headers["content-length"].to_i
      body = 0 < length ? socket.read(length) : ""

      if path.end_with?("/auth/token")
        parsed = begin
          JSON.parse(body)
        rescue StandardError
          {}
        end
        @lock.synchronize { @refresh = parsed["refresh_token"] }
        payload = '{"access_token": "RAWTOK01"}'
      else
        @lock.synchronize { @auth = SecretsFeatureTest.placed(path, headers) }
        payload = "{}"
      end

      socket.print("HTTP/1.1 200 OK\r\n" \
        "content-type: application/json\r\n" \
        "content-length: #{payload.bytesize}\r\n" \
        "connection: close\r\n\r\n#{payload}")
    end
  end

  # -------------------------------------------------------------------
  # Support.

  # The header value prepare_auth writes for a token.
  def credential(token, secret = "")
    value = CREDFORM["basic"] ? ["#{token}:#{secret}"].pack("m0") : token
    CREDFORM["prefix"].empty? ? value : "#{CREDFORM["prefix"]} #{value}"
  end

  def assert_credential(header, token, secret = "")
    assert_equal credential(token, secret), header,
      "expected the #{CREDIN} #{CREDNAME} to carry #{token}"
  end

  def credential_of(fetchdef)
    SecretsFeatureTest.placed(fetchdef["url"], fetchdef["headers"])
  end

  def secrets_feature_of(client)
    client.features.find { |f| f.is_a?(ProjectNameSecretsFeature) }
  end

  # Construct the client and ADOPT the feature via `extend` ONLY when the
  # generated config did not already install it - when this SDK was
  # generated with `secrets` model-active, the ordinary factory path builds
  # the instance, and adding a second via extend would DOUBLE the feature:
  # two transport wraps, two resolutions, and a token refresh the
  # assertions cannot account for. (go's withSecrets and py's _has_feature
  # guard the same way.)
  def with_secrets
    client = yield(false)
    client = yield(true) if secrets_feature_of(client).nil?
    client
  end

  def secrets_opts(extra = {})
    fopts = {
      "active" => true,
      "providers" => [{ "kind" => "env", "prefix" => ENVPREFIX }],
    }
    { "secrets" => fopts.merge(extra) }
  end

  # A LIVE client carrying the secrets feature, wired to the recorder.
  def secrets_client(wire, sdkopts = {})
    opts = {
      "base" => "http://secrets.test/api",
      "system" => { "fetch" => wire.fetch },
    }.merge(sdkopts)

    with_secrets do |extend_it|
      o = opts.dup
      o["extend"] = [ProjectNameSecretsFeature.new] if extend_it
      ProjectNameTestRunner.extended_client(keyed(o))
    end
  end

  # The calls that can reach the API. Read off the SDK's config rather than
  # named: this file is a TEMPLATE and no project's entity names are known here.
  def calls(client)
    found = ProjectNameTestRunner.calls(client)
    skip(ProjectNameTestRunner::UNCALLED) if found.empty?
    found
  end

  # Perform real entity operations until `stop` reports the observable state
  # the test is waiting for. Each op's own outcome is irrelevant (no seeded
  # data, a scripted response); an op may fail before it reaches the
  # transport, which is why several may need driving.
  def drive_until(client, what)
    calls(client).each do |call|
      begin
        call.call
      rescue StandardError
        # The op's own failure is not the assertion.
      end
      return if yield
    end

    flunk "no entity operation #{what} - nothing to assert on"
  end

  # Drive ops until one request reached the recorder.
  def drive_op(client, wire)
    before = wire.api.length
    drive_until(client, "reached the transport") { before < wire.api.length }
  end

  # Drive real entity operations until ONE of them is refused, returning
  # what that op raised (nil if it returned instead).
  #
  # ONE op, not all of them: driving every call would consult the chain once
  # per op, which would make 'refused once, not retried' unassertable. The
  # block reports the caller's own observable state saying the chain was
  # actually reached - an op that fails before the transport never consults it
  # at all, so the search moves on rather than asserting on an outcome the
  # feature never took part in.
  def drive_refusal(client)
    calls(client).each do |call|
      caught = begin
        call.call
        nil
      rescue StandardError => e
        e
      end
      return caught if yield
    end

    flunk "no entity operation consulted the chain - nothing to assert on"
  end

  def setenv(name, value)
    ENV[ENVPREFIX + name] = value
  end

  def clearenv(name)
    ENV.delete(ENVPREFIX + name)
  end

  # Read from the config, never from a probe: an SDK whose config declares no
  # auth places no credential, and these tests assert on the one it places.
  # The auth-off test asserts it places none.
  def setup
    return if name.start_with?("test_auth_off_")
    unless ProjectNameTestRunner.at_home(ProjectNameConfig.shared_config["options"] || {}).key?("auth")
      skip("this SDK's config declares no auth, so it places no credential")
    end
    skip(ProjectNameTestRunner::UNKEYED) if ProjectNameTestRunner.keyed({}).nil?
  end

  # Where the API's scheme signs, each client is pinned to one placing a key.
  # The options are where the generator sets them, as the clients take them.
  def keyed(opts)
    found = ProjectNameTestRunner.keyed(ProjectNameTestRunner.at_path(opts))
    found.nil? ? opts : ProjectNameTestRunner.at_home(found)
  end

  def cred(value, second = nil)
    SecretsFeatureTest.cred(value, second)
  end

  # Options with the feature off, whatever the project's model says.
  def inactive(sdkopts = {})
    sdkopts.merge("feature" => { "secrets" => { "active" => false } })
  end

  # -------------------------------------------------------------------
  # The feature-inactive baseline: bit-identical behaviour.

  def test_inactive_apikey_option_behaves_exactly_as_before
    client = ProjectNameSDK.test(nil, ProjectNameTestRunner.at_path(keyed(inactive(cred("OPTKEY01")))))
    fetchdef = client.prepare({ "path" => "/" })
    assert_credential(credential_of(fetchdef), "OPTKEY01")

    assert_nil secrets_feature_of(client),
      "the feature is switched off: it must not be installed"
  end

  def test_inactive_no_apikey_means_no_credential_header
    client = ProjectNameSDK.test(nil, ProjectNameTestRunner.at_path(keyed(inactive)))
    fetchdef = client.prepare({ "path" => "/" })
    auth = credential_of(fetchdef)
    assert_nil auth, "unexpected #{CREDIN} #{CREDNAME}: #{auth.inspect}"
  end

  # -------------------------------------------------------------------
  # Active: the provider chain, driven through real entity operations.

  def test_apikey_option_still_wins_over_the_chain
    setenv(CREDKEY, "ENVKEY01")
    wire = Wire.new
    client = secrets_client(wire, cred("OPTKEY01").merge("feature" => secrets_opts))

    drive_op(client, wire)
    assert_credential(wire.api[0]["auth"], "OPTKEY01")

    # The explicit option is a real store, not a special case: a directed
    # read names it like any other.
    feature = secrets_feature_of(client)
    refute_nil feature, "the extend seam did not install the feature"
    assert_equal "OPTKEY01", feature.sekreto.getfrom("options", CREDID)
  ensure
    clearenv(CREDKEY)
  end

  def test_an_omitted_apikey_defers_to_the_chain_at_the_transport_seam
    setenv(CREDKEY, "ENVKEY02")
    wire = Wire.new
    client = secrets_client(wire, { "feature" => secrets_opts })

    # Before any op, nothing has been resolved.
    assert_includes [nil, ""], ProjectNameTestRunner.walk(client.options, ProjectNameTestRunner.path_of(CREDID))

    drive_op(client, wire)

    # Resolution happens AT THE TRANSPORT - the one seam every wire path
    # crosses - so the credential is ON THE WIRE, not merely resolved.
    assert_credential(wire.api[0]["auth"], "ENVKEY02")
    assert_equal "ENVKEY02", secrets_feature_of(client).credential
  ensure
    clearenv(CREDKEY)
  end

  def test_a_resolved_key_is_placed_as_prepare_auth_places_it_the_secret_kept
    setenv(CREDKEY, "ENVKEY04")
    wire = Wire.new
    client = secrets_client(wire, cred(nil, "PASS01").merge("feature" => secrets_opts))

    drive_op(client, wire)
    assert_credential(wire.api[0]["auth"], "ENVKEY04", "PASS01")
  ensure
    clearenv(CREDKEY)
  end

  def test_custom_provider_objects_are_accepted_verbatim
    asked = []
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |name|
          asked << name
          CREDID == name ? "CUSTOM01" : nil
        }],
      } },
    })

    drive_op(client, wire)
    assert_credential(wire.api[0]["auth"], "CUSTOM01")
    assert_equal ProjectNameTestRunner.slot_ids(SCHEME), asked
  end

  def test_a_miss_everywhere_leaves_the_header_off
    clearenv(CREDKEY)
    wire = Wire.new
    client = secrets_client(wire, { "feature" => secrets_opts })

    drive_op(client, wire)
    refute wire.api[0]["has"],
      "a chain MISS must fall through to an unauthenticated request, got #{wire.api[0]['auth'].inspect}"
  end

  def test_a_provider_error_fails_the_op_and_nothing_reaches_the_wire
    asked = false
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |_name|
          asked = true
          raise VoxgigSekreto::SekretoError, "vault unreachable"
        }],
      } },
    })

    drive_until(client, "consulted the chain") { asked }

    assert_equal 0, wire.api.length,
      "a broken vault must never yield a request: #{wire.api.length} calls went out"
  end

  # The entity pipeline turns the refusal into a raised SDK error carrying
  # the feature's own code - never a silent unauthenticated send.
  def test_a_provider_error_raises_a_sdk_error_on_the_entity_path
    asked = false
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |_name|
          asked = true
          raise VoxgigSekreto::SekretoError, "vault unreachable"
        }],
      } },
    })

    err = drive_refusal(client) { asked }

    # An op that RETURNED yields nil here, which is the fail-open
    # regression this case exists to catch - it must not read as a pass.
    assert_kind_of ProjectNameError, err,
      "the entity path did not raise the refusal: #{err.inspect}"
    assert_match(/vault unreachable/, err.to_s)
    assert_equal 0, wire.api.length,
      "a broken vault must never yield a request: #{wire.api.inspect}"
  end

  # MISS vs ERROR, the invariant the whole feature is worth having for,
  # asserted as a PAIR on the same two-provider chain: a store that does
  # not hold the secret falls through to the next one...
  def test_a_miss_falls_through_to_the_next_provider
    setenv(CREDKEY, "ENVKEY04")
    asked = false
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [
          CustomProvider.new { |_name| asked = true; nil },
          { "kind" => "env", "prefix" => ENVPREFIX },
        ],
      } },
    })

    drive_op(client, wire)
    assert asked, "the first provider was never consulted"
    assert_credential(wire.api[0]["auth"], "ENVKEY04")
  ensure
    clearenv(CREDKEY)
  end

  # ...while a store that COULD NOT ANSWER fails the operation, even though
  # the very next provider in the chain holds the secret. A broken vault
  # never degrades into an unauthenticated - or a differently-authenticated
  # - request.
  def test_an_error_fails_the_op_even_though_a_later_provider_has_the_secret
    setenv(CREDKEY, "ENVKEY05")
    wire = Wire.new
    client = secrets_client(wire, {
      "allow" => { "op" => ["direct"] },
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [
          CustomProvider.new { |_name|
            raise VoxgigSekreto::SekretoError, "vault unreachable"
          },
          { "kind" => "env", "prefix" => ENVPREFIX },
        ],
      } },
    })

    res = client.direct({ "path" => "/probe" })
    refute res["ok"], "an ERROR must not fall through to the next provider"
    assert_equal "secrets_provider", res["err"].code
    assert_equal 0, wire.calls.length
  ensure
    clearenv(CREDKEY)
  end

  def test_a_provider_recovers_after_a_transient_failure
    calls = 0
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |name|
          calls += 1
          raise VoxgigSekreto::SekretoError, "vault unreachable" if calls == 1
          CREDID == name ? "RECOVERED01" : nil
        }],
      } },
    })

    # The first op fails closed; a failed resolution is never cached, so the
    # second op asks the chain again and succeeds.
    drive_until(client, "consulted the chain") { calls > 0 }
    assert_equal 0, wire.api.length, "the first op must not reach the wire"

    drive_op(client, wire)
    assert_credential(wire.api[0]["auth"], "RECOVERED01")
  end

  # With `cache: false`, a provider that answered once and then reports a
  # MISS (a revoked secret) must RETRACT the credential: nothing the feature
  # held may keep going out on the wire.
  def test_an_uncached_miss_retracts_the_credential
    have = true
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "cache" => false,
        "providers" => [CustomProvider.new { |name|
          have && CREDID == name ? "REVOCABLE01" : nil
        }],
      } },
    })

    drive_op(client, wire)
    assert_credential(wire.api[0]["auth"], "REVOCABLE01")

    have = false

    drive_op(client, wire)
    last = wire.api[-1]
    refute(last["has"] && !last["auth"].to_s.empty?,
      "after the chain reports a miss the retracted credential must not go out; the wire saw #{last['auth'].inspect}")
  end

  # A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
  # feature used to override from the layer above.
  #
  # DEFAULT caching here, which is the whole point: `cache: true` is about
  # holding a HIT, and keeping the settled resolution after a miss meant the
  # chain was never asked again for the life of the client. A secret
  # provisioned after startup (a mounted file, a vault policy granted a
  # minute late) was invisible forever, and the only workaround was giving
  # up hit caching entirely.
  def test_a_cached_miss_is_reasked
    present = false
    calls = 0
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |name|
          next nil unless CREDID == name
          calls += 1
          present ? "LATEKEY01" : nil
        }],
      } },
    })

    drive_op(client, wire)
    first = wire.api[0]
    refute(first["has"] && !first["auth"].to_s.empty?,
      "the chain has nothing yet, so no credential should go out")

    asked = calls
    assert_operator asked, :>, 0

    # The secret is provisioned while the client is live.
    present = true

    drive_op(client, wire)
    assert_credential(wire.api[-1]["auth"], "LATEKEY01")

    assert_operator calls, :>, asked,
      "the MISS was cached: a secret that appears later can never be picked up"
  end

  # The other half of the same rule: a HIT is still cached by default, so
  # the fix above must not turn every request into a chain walk.
  def test_a_cached_hit_is_kept
    calls = 0
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |name|
          next nil unless CREDID == name
          calls += 1
          "STABLEKEY01"
        }],
      } },
    })

    drive_op(client, wire)
    drive_op(client, wire)

    assert_equal 1, calls,
      "a hit must be cached under the default cache: true"
  end

  def test_auth_switched_off_suppresses_the_credential_chain_or_no_chain
    setenv(CREDKEY, "ENVKEY03")
    wire = Wire.new
    client = secrets_client(wire, cred("OPTKEY01").merge(
      "auth" => OFF,
      "feature" => secrets_opts,
    ))

    drive_op(client, wire)

    refute wire.api[0]["has"],
      "auth switched off must suppress the credential, got #{wire.api[0]['auth'].inspect}"

    # The switch survives option validation.
    assert_equal false, ProjectNameTestRunner.walk(client.options, ProjectNameTestRunner.path_of("auth.active"))
  ensure
    clearenv(CREDKEY)
  end

  # -------------------------------------------------------------------
  # The RAW paths - direct and graphql - run no feature hooks at all, so for
  # them the transport seam is the ONLY place resolution can happen.

  def test_direct_carries_the_chain_credential_and_fails_closed
    setenv(CREDKEY, "DIRECTKEY01")
    wire = Wire.new
    client = secrets_client(wire, {
      "allow" => { "op" => ["direct"] },
      "feature" => secrets_opts,
    })

    res = client.direct({ "path" => "/direct-probe" })
    assert res["ok"], "direct refused: #{res['err']}"
    assert_equal 1, wire.api.length
    assert_credential(wire.api[0]["auth"], "DIRECTKEY01")

    # And fail-closed holds for raw access too: a broken chain refuses the
    # direct call before anything reaches the wire.
    brokenwire = Wire.new
    broken = secrets_client(brokenwire, {
      "allow" => { "op" => ["direct"] },
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |_name|
          raise VoxgigSekreto::SekretoError, "vault unreachable"
        }],
      } },
    })

    res = broken.direct({ "path" => "/direct-probe" })
    refute res["ok"], "a broken chain must refuse the raw path fail-closed"
    assert_equal "secrets_provider", res["err"].code
    assert_equal 0, brokenwire.calls.length,
      "a broken vault must never yield a request on the raw path"
  ensure
    clearenv(CREDKEY)
  end

  def test_graphql_carries_the_chain_credential_and_fails_closed
    setenv(CREDKEY, "GQLKEY01")
    wire = Wire.new
    client = secrets_client(wire, {
      "allow" => { "op" => ["graphql"] },
      "feature" => secrets_opts,
    })

    client.graphql("{ probe }")
    assert_equal 1, wire.api.length
    assert_credential(wire.api[0]["auth"], "GQLKEY01")

    brokenwire = Wire.new
    broken = secrets_client(brokenwire, {
      "allow" => { "op" => ["graphql"] },
      "feature" => { "secrets" => {
        "active" => true,
        "providers" => [CustomProvider.new { |_name|
          raise VoxgigSekreto::SekretoError, "vault unreachable"
        }],
      } },
    })

    res = broken.graphql("{ probe }")
    refute res["ok"], "a broken chain must refuse graphql fail-closed"
    assert_equal 0, brokenwire.calls.length
  ensure
    clearenv(CREDKEY)
  end

  # -------------------------------------------------------------------
  # The access-token exchange.

  def test_an_exchange_answered_by_its_text_alone_is_read_past_a_byte_order_mark
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new
    wire.marked = true
    client = secrets_client(wire, {
      "feature" => secrets_opts({ "name" => "refresh_token", "exchange" => { "active" => true } }),
    })

    client.direct({ "path" => "/thing" })

    assert_equal 1, wire.api.length
    assert_credential wire.api[0]["auth"], "ACCESS01"
  end

  def test_the_refresh_token_refreshes_an_access_token_and_a_spent_one_is_refreshed_once
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new
    # First API call is refused, the retry succeeds.
    wire.apistatus = [401, 200]

    client = secrets_client(wire, {
      "feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }),
    })

    drive_op(client, wire)

    assert_equal 2, wire.token.length,
      "expected the first refresh plus one more, got #{wire.token.length}"
    assert_includes wire.token[0]["body"].to_s, "REFRESH01"
    assert_equal "manual", wire.token[0]["redirect"],
      "the exchange must ask system.fetch to follow no redirect"

    api = wire.api
    assert_equal 2, api.length, "expected the request to be retried exactly once"
    assert_credential(api[0]["auth"], "ACCESS01")
    # The retry must carry the NEW token, not the spent one.
    assert_credential(api[1]["auth"], "ACCESS02")
  ensure
    clearenv("REFRESH_TOKEN")
  end

  def test_a_token_refreshed_on_a_refusal_is_placed_as_prepare_auth_places_it
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new
    wire.apistatus = [401, 200]

    client = secrets_client(wire, cred(nil, "PASS01").merge({
      "feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }),
    }))

    drive_op(client, wire)

    api = wire.api
    assert_equal 2, api.length, "expected the request to be retried exactly once"
    assert_credential(api[0]["auth"], "ACCESS01", "PASS01")
    assert_credential(api[1]["auth"], "ACCESS02", "PASS01")
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # Whichever scheme the client chose, and whatever it says of Basic, the
  # re-placed token is what prepare_auth places with it as the credential.
  def test_a_token_refreshed_on_a_refusal_is_re_placed_as_prepare_auth_places_it_for_the_same_options
    setenv("REFRESH_TOKEN", "REFRESH01")
    where = ->(scheme) { ((scheme || {})["auth"] || {})["in"] || "header" }
    schemes = ProjectNameConfig.shared_config["schemes"] || []
    auths = [{}] + schemes.select do |s|
      s["name"] != "" && SCHEME != s && %w[apikey bearer basic].include?(s["kind"]) &&
        where.call(s) == where.call(schemes[0])
    end.map { |s| { "scheme" => s["name"] } }
    auths.each do |auth|
      chosen = schemes.find { |s| auth["scheme"] == s["name"] } || SCHEME
      sdkopts = ProjectNameTestRunner.credential(nil, "PASS01", chosen).merge("auth" => auth)
      wire = Wire.new
      wire.apistatus = [401, 200]
      secrets_client(wire, sdkopts.merge("feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }))).direct({ "path" => "/thing" })

      keyopts = sdkopts.merge(ProjectNameTestRunner.credential("ACCESS02", "PASS01", chosen))
      fetchdef = ProjectNameSDK.test(nil, ProjectNameTestRunner.at_path(keyed(keyopts)))
        .prepare({ "path" => "/" })

      assert_equal 2, wire.api.length, "expected the request to be retried"
      assert_equal credential_of(fetchdef), wire.api[1]["auth"],
        "auth #{auth}: the re-placed token differs from prepare_auth's"
    end
    puts "secrets: re-placed #{auths.length} refreshed token(s) in the #{CREDIN} as prepareAuth places one"
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # The refresh grant renews a token past its expires_in before it is sent,
  # as the client grant does, and keeps one still in its life.
  def test_a_token_past_its_expires_in_is_renewed_before_it_is_sent
    setenv("REFRESH_TOKEN", "REFRESH01")
    exchange = lambda do |wire|
      secrets_client(wire, {
        "feature" => secrets_opts({
          "name" => "refresh_token",
          "exchange" => { "active" => true },
        }),
      })
    end

    wire = Wire.new
    wire.expires = 3600
    client = exchange.call(wire)
    client.direct({ "path" => "/one" })
    client.direct({ "path" => "/two" })
    assert_equal 1, wire.token.length, "a token still in its life was refreshed"

    wire = Wire.new
    wire.expires = 1
    client = exchange.call(wire)
    client.direct({ "path" => "/one" })
    before = wire.token.length
    sleep 1.1
    client.direct({ "path" => "/two" })
    renewed = wire.token.length - before
    assert_operator renewed, :>, 0, "an expired token went out instead of a new one"
    wire.token.each { |call| assert_includes call["body"].to_s, "REFRESH01" }
    assert_equal 2, wire.api.length, "the renewal waited for a refusal"
    assert_credential(wire.api[1]["auth"], "ACCESS0#{wire.token.length}")
    puts "secrets: refresh grant renewed #{renewed} token(s) on expiry"
  ensure
    clearenv("REFRESH_TOKEN")
  end

  def test_a_new_refresh_token_an_answer_gives_is_the_one_sent_next_until_the_store_changes_its_own
    exchanging = lambda do |wire, answer, extra|
      secrets_client(wire, {
        "system" => { "fetch" => wire.answering(answer) },
        "feature" => secrets_opts({
          "name" => "refresh_token",
          "exchange" => { "active" => true },
        }.merge(extra)),
      })
    end

    # What each refresh sends a token endpoint that takes each refresh token
    # once, and answers with the next.
    rotated = lambda do |cache|
      setenv("REFRESH_TOKEN", "REFRESH01")
      takes = "REFRESH01"
      sent = []
      rotate = lambda do |body|
        sent << body["refresh_token"]
        next nil if takes != sent.last
        takes = "ROTATED0#{sent.length}"
        { "refresh_token" => takes }
      end
      wire = Wire.new
      wire.apistatus = [401, 200, 401, 200, 401, 200]
      client = exchanging.call(wire, rotate, { "cache" => cache })
      direct = lambda do |path|
        res = client.direct({ "path" => path })
        assert_equal true, res["ok"], "#{path}, cache #{cache}: sent #{sent}"
      end

      direct.call("/one")
      direct.call("/two")
      assert_equal %w[REFRESH01 ROTATED01 ROTATED02], sent, "cache #{cache}"
      said = client.get_utility.clean.call(client.get_root_ctx, "sent ROTATED01, then ROTATED02")
      refute_includes said, "ROTATED0", "the clean registry lacks a new refresh token"

      unless cache
        takes = "REFRESH02"
        setenv("REFRESH_TOKEN", takes)
        direct.call("/three")
      end
      sent.drop(1)
    end

    held = rotated.call(true)
    uncached = rotated.call(false)
    assert_equal "REFRESH02", uncached[2]

    # What each kind of request sends next, by what the answer holds.
    setenv("REFRESH_TOKEN", "REFRESH01")
    kept = 0
    [
      ["refresh", { "refresh" => "NEXT01" }, "NEXT01"],
      ["refreshToken", { "refreshToken" => "NEXT01", "refresh_token" => "OTHER01" }, "NEXT01"],
      ["refreshToken", { "refresh_token" => "NEXT01" }, "NEXT01"],
      ["refresh_token", { "refresh_token" => "" }, "REFRESH01"],
      ["api_key", { "api_key" => "OTHER01", "refresh_token" => "OTHER01" }, "REFRESH01"],
    ].each do |request, answer, following|
      wire = Wire.new
      wire.apistatus = [401, 200]
      exchanging.call(wire, ->(_body) { answer }, { "exchange" => { "active" => true, "request" => request } })
        .direct({ "path" => "/thing" })
      assert_equal [{ request => "REFRESH01" }, { request => following }],
        wire.token.map { |call| JSON.parse(call["body"]) }, "#{request} answered #{answer}"
      kept += 1 if "REFRESH01" == following
    end

    puts "secrets: rotated refresh tokens: sent next #{held.length} of 2, " \
         "with cache off #{uncached.first(2).length} of 2, " \
         "a changed store's #{uncached.drop(2).length} of 1, another kind's kept #{kept} of 2"
  ensure
    clearenv("REFRESH_TOKEN")
  end

  def test_exchange_url_is_the_token_endpoint_and_a_relative_one_is_refused
    setenv("REFRESH_TOKEN", "REFRESH01")
    opts = lambda do |wire, exchange|
      {
        "base" => "http://secrets.test/api",
        "system" => { "fetch" => wire.fetch },
        "feature" => secrets_opts({
          "name" => "refresh_token",
          "exchange" => { "active" => true }.merge(exchange),
        }),
      }
    end

    url = "https://auth.example.com/auth/token"
    wire = Wire.new
    client = with_secrets do |extend_it|
      o = opts.call(wire, { "url" => url, "path" => "not/here" })
      o["extend"] = [ProjectNameSecretsFeature.new] if extend_it
      ProjectNameTestRunner.extended_client(keyed(o))
    end
    client.direct({ "path" => "/thing" })

    assert_equal [url], wire.token.map { |c| c["url"] }
    assert_equal 1, wire.api.length
    assert wire.api[0]["url"].start_with?("http://secrets.test/api/"),
           "the API left the base: #{wire.api[0]["url"]}"
    assert_credential(wire.api[0]["auth"], "ACCESS01")

    refused = 0
    ["auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
     "auth.example.com/token", "http://?x"].each do |bad|
      message = ""
      begin
        ProjectNameTestRunner.extended_client(keyed(opts.call(Wire.new, { "url" => bad })))
      rescue StandardError => e
        message = e.message
      end
      assert message.include?("feature.secrets") && message.include?("url:#{bad}"),
             "exchange.url #{bad.inspect} was not refused at construction: #{message}"
      refused += 1
    end

    puts "secrets: exchange.url refreshed #{wire.token.length} token(s) at its endpoint, " \
         "and construction refused #{refused} url(s)"
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # options returns what the caller set, and clean still masks every
  # token the exchange refreshed.
  def test_a_refreshed_token_is_held_by_the_feature_not_the_options
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new
    # Refused once, so the client refreshes twice.
    wire.apistatus = [401, 200]

    client = secrets_client(wire, {
      "feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }),
    })

    drive_op(client, wire)

    assert_credential(wire.api[1]["auth"], "ACCESS02")
    assert_equal "ACCESS02", secrets_feature_of(client).credential

    held = client.options
    heldjson = JSON.generate(held) rescue held.inspect
    ["REFRESH01", "ACCESS01", "ACCESS02"].each do |secret|
      refute_includes heldjson, secret, "options carries #{secret}"
    end

    said = client.get_utility.clean.call(client.get_root_ctx, "refreshed ACCESS01, then ACCESS02")
    refute_match(/ACCESS0[12]/, said, "the clean registry lost a refreshed token")
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # Auth switched off SUPPRESSES THE REFRESH, not just the retry.
  #
  # resolve runs before _with_refresh's suppression check, so the refresh
  # token used to go to the token endpoint in a request body even here.
  # Stopping the retry does not unsend it - this asserts on the token
  # endpoint, which is the half the API-header assertions cannot see.
  def test_auth_switched_off_refreshes_no_token_at_all
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new
    wire.apistatus = [401]

    client = secrets_client(wire, {
      "auth" => OFF,
      "feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }),
    })

    drive_op(client, wire)

    assert_equal 0, wire.token.length,
      "auth off suppressed the credential but the refresh token was still " \
      "POSTed to the exchange endpoint"
    refute wire.api[0]["has"],
      "no credential may be sent when auth is suppressed"
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # A second refusal on a token refreshed moments ago is a real failure, not a
  # spin: exactly one refresh, and the refusal is returned as it stands.
  def test_a_second_refusal_is_returned_as_is
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new
    wire.apistatus = [401]

    client = secrets_client(wire, {
      "feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }),
    })

    drive_op(client, wire)

    assert_equal 2, wire.api.length, "one attempt plus one retry, no more"
    assert_equal 2, wire.token.length
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # A body that is read once goes out again only from a fresh copy; the calls
  # after it carry the renewed token either way.
  def test_a_refused_stream_goes_out_again_from_a_fresh_copy_or_not_at_all
    setenv("REFRESH_TOKEN", "REFRESH01")
    sent = lambda do |given|
      wire = Wire.new
      wire.apistatus = [401, 200]
      bodies = []
      fetch = lambda do |url, fetchdef|
        body = fetchdef.fetch("body", "none")
        bodies << (body.respond_to?(:read) ? body.read : body) unless url.end_with?("/auth/token")
        wire.record(url, fetchdef)
      end
      client = secrets_client(wire, {
        "system" => { "fetch" => fetch },
        "feature" => secrets_opts({ "name" => "refresh_token", "exchange" => { "active" => true } }),
      })
      ctx = client.get_utility.make_context.call({ "opname" => "direct" }, client.get_root_ctx)
      fetchdef = client.prepare({ "path" => "/thing" }).merge({ "method" => "PUT" }, given)
      res, err = client.get_utility.fetcher.call(ctx, fetchdef["url"], fetchdef)
      [client, wire, bodies, res, err]
    end

    _, wire, bodies, res, err = sent.call({ "body" => StringIO.new("FILE"), "reopen" => -> { StringIO.new("FILE") } })
    assert_nil err
    assert_equal [200, %w[FILE FILE], 2], [res["status"], bodies, wire.token.length]
    assert_credential(wire.api[1]["auth"], "ACCESS02")

    client, wire, bodies, _, err = sent.call({ "body" => StringIO.new("FILE") })
    assert_equal ["binary_source_spent", %w[FILE], 2], [err&.code, bodies, wire.token.length]
    assert_includes err.msg, "(status 401)"
    client.direct({ "path" => "/thing" })
    assert_equal 2, wire.token.length
    assert_credential(wire.api[1]["auth"], "ACCESS02")

    _, _, bodies, res, = sent.call({})
    assert_equal [200, %w[none none]], [res["status"], bodies]
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # Test mode refreshes nothing and needs no token endpoint, so an offline suite
  # never makes the one HTTP call the test mock cannot stop.
  def test_test_mode_refreshes_nothing_and_needs_no_token_endpoint
    setenv("REFRESH_TOKEN", "REFRESH01")
    wire = Wire.new

    client = with_secrets do |extend_it|
      opts = {
        "system" => { "fetch" => wire.fetch },
        "feature" => secrets_opts({
          "name" => "refresh_token",
          "exchange" => { "active" => true },
        }),
      }
      opts["extend"] = [ProjectNameSecretsFeature.new] if extend_it
      ProjectNameSDK.test(nil, ProjectNameTestRunner.at_path(keyed(opts)))
    end

    drive_until(client, "resolved the fake token") do
      !secrets_feature_of(client).credential.to_s.empty?
    end

    assert_equal 0, wire.calls.length, "test mode must not do IO"
    # A deterministic placeholder, so offline suites need no configuration.
    assert_equal "test-access_token", secrets_feature_of(client).credential
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # A failed REFRESH answers with the API's own refusal, not the exchange
  # error: the caller asked for data, and the 401 is the more useful of the
  # two.
  def test_a_failed_refresh_answers_with_the_apis_own_refusal
    clearenv("REFRESH_TOKEN")
    wire = Wire.new
    wire.apistatus = [401]

    client = secrets_client(wire, cred("STALE01").merge({
      "allow" => { "op" => ["direct"] },
      "feature" => secrets_opts({
        "name" => "refresh_token",
        "exchange" => { "active" => true },
      }),
    }))

    res = client.direct({ "path" => "/probe" })

    # 401 from the API, surfaced as the raw path's ok:false - not a token
    # exchange error.
    refute res["ok"]
    assert_equal 401, res["status"]
    assert_equal 1, wire.api.length
  end

  # An answer the exchange or its retry does not hand on is let go once: a
  # refusal retried, a refresh refused, a hop followed, an answer beside an
  # error. One handed on, or read for its token, is not.
  def test_an_answer_the_exchange_or_its_retry_does_not_hand_on_is_let_go_once
    setenv("REFRESH_TOKEN", "REFRESH01")
    held = lambda do |fetch, exchange|
      seen = []
      counting = lambda do |url, fetchdef|
        res, err = fetch.call(url, fetchdef)
        if res.is_a?(Hash)
          body = LetGo.new
          res = res.merge("body" => body)
          seen << ["#{res['status']} #{url.sub('http://exchange.test/api', '').split('?').first}", body]
        end
        [res, err]
      end
      client = with_secrets do |extend_it|
        o = {
          "base" => "http://exchange.test/api",
          # The project may give every client a prefix, which the paths below leave out.
          "path" => { "prefix" => "" },
          "system" => { "fetch" => counting },
          "feature" => secrets_opts({ "name" => "refresh_token", "exchange" => exchange }),
        }
        o["extend"] = [ProjectNameSecretsFeature.new] if extend_it
        ProjectNameTestRunner.extended_client(keyed(o))
      end
      client.direct({ "path" => "/thing" })
      seen.map { |what, body| "#{what}: #{body.released}" }
    end

    retried = Wire.new
    retried.apistatus = [401, 200]
    refused = Wire.new
    refused.apistatus = [401]
    refused.tokenok = 1
    moved = Wire.new
    beside = Wire.new

    got = {
      "retried" => held.call(retried.fetch, { "active" => true }),
      "refused" => held.call(refused.fetch, { "active" => true }),
      "moved" => held.call(lambda do |url, fetchdef|
        if url.end_with?("/auth/token")
          next [{ "status" => 307, "statusText" => "Temporary Redirect",
                  "headers" => { "location" => "/api/moved/token" } }, nil]
        end
        moved.record(url.sub("/moved/token", "/auth/token"), fetchdef)
      end, { "active" => true, "redirect" => "same-origin" }),
      "beside" => held.call(lambda do |url, fetchdef|
        res, err = beside.record(url, fetchdef)
        url.end_with?("/auth/token") ? [res, "read: connection reset by peer"] : [res, err]
      end, { "active" => true }),
    }
    assert_equal({
      "retried" => ["200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0", "200 /thing: 0"],
      "refused" => ["200 /auth/token: 0", "401 /thing: 0", "500 /auth/token: 1"],
      "moved" => ["307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 0"],
      "beside" => ["200 /auth/token: 1"],
    }, got, "the answers were let go #{got} time(s)")
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # An exchange answer json() does not read is let go once, its token taken
  # or not, and a body that is data is let go to no harm.
  def test_an_exchange_answer_json_does_not_read_is_let_go_once
    setenv("REFRESH_TOKEN", "REFRESH01")
    held_data = Class.new(Hash) do
      def released
        @released || 0
      end

      def close
        @released = released + 1
      end
    end
    answering = lambda do |body, with_json|
      wire = Wire.new
      fetch = lambda do |url, fetchdef|
        res, err = wire.record(url, fetchdef)
        if url.end_with?("/auth/token")
          res = res.reject { |k, _| "json" == k && !with_json }.merge("body" => body)
        end
        [res, err]
      end
      client = with_secrets do |extend_it|
        o = {
          "base" => "http://exchange.test/api",
          "system" => { "fetch" => fetch },
          "feature" => secrets_opts({ "name" => "refresh_token", "exchange" => { "active" => true } }),
        }
        o["extend"] = [ProjectNameSecretsFeature.new] if extend_it
        ProjectNameTestRunner.extended_client(keyed(o))
      end
      client.direct({ "path" => "/thing" })
      wire
    end

    shapes = {
      "a reader" => LetGo.new,
      "data" => held_data.new.merge!("access_token" => "ACCESS01"),
      "read by its json" => LetGo.new,
    }
    wires = shapes.to_h { |shape, body| [shape, answering.call(body, "read by its json" == shape)] }
    assert_credential(wires["data"].api.first&.fetch("auth"), "ACCESS01")
    got = shapes.transform_values(&:released)
    assert_equal({ "a reader" => 1, "data" => 1, "read by its json" => 0 }, got,
      "the answers were let go #{got} time(s)")
  ensure
    clearenv("REFRESH_TOKEN")
  end

  # The exchange with NO system.fetch: the raw fallback transport carries
  # the refresh end to end over REAL HTTP, and the body is MARSHALLED - a
  # refresh token full of JSON-hostile characters must arrive as that
  # literal value.
  def test_the_exchange_works_with_ordinary_options_and_marshals_its_body
    tricky = "re\"fresh\\to\nken"

    server = HttpStub.new
    port = server.start

    begin
      base = "http://127.0.0.1:#{port}/api"
      client = with_secrets do |extend_it|
        opts = {
          "base" => base,
          "allow" => { "op" => ["direct"] },
          "refresh" => tricky,
          "feature" => { "secrets" => {
            "active" => true,
            "name" => "refresh_token",
            # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
            "exchange" => { "active" => true, "url" => base + "/auth/token" },
          } },
        }
        # The scheme the stub reads, which a refresh value alone would not choose
        # where a scheme of its own holds it.
        opts["auth"] = { "scheme" => SCHEME["name"] } unless SCHEME.nil? || SCHEME["name"].to_s.empty?
        opts["extend"] = [ProjectNameSecretsFeature.new] if extend_it
        ProjectNameTestRunner.extended_client(keyed(opts))
      end

      # No system.fetch anywhere: the API call takes the SDK's default
      # transport and the token refresh takes the feature's raw fallback.
      res = client.direct({ "path" => "/probe" })
      assert res["ok"], "the raw fallback exchange failed: #{res['err']}"
    ensure
      server.stop
    end

    assert_equal tricky, server.refresh,
      "the refresh token must arrive as its literal value (marshalled, not concatenated)"
    assert_credential(server.auth, "RAWTOK01")
  end

  # Real listeners and the raw fallback: a stub follows nothing. The
  # origin answers the exchange as o["answer"] says and records what else it gets.
  def with_origins
    o = { "elsewhere" => [], "followed" => [], "exchanged" => 0, "answer" => [307, ""] }
    lock = Mutex.new
    o["lock"] = lock

    listen = lambda do |&handle|
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new do
        loop do
          socket = begin
            server.accept
          rescue StandardError
            break
          end
          begin
            line = socket.gets.to_s.split(" ")
            length = 0
            while (h = socket.gets) && !h.chomp.empty?
              k, v = h.split(":", 2)
              length = v.to_i if "content-length" == k.to_s.downcase.strip
            end
            body = 0 < length ? socket.read(length) : ""
            socket.print(handle.call(line[0].to_s, line[1].to_s, body))
          ensure
            socket.close rescue nil
          end
        end
      end
      [server, thread]
    end

    ok = lambda do |payload|
      "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n" \
        "content-length: #{payload.bytesize}\r\nconnection: close\r\n\r\n#{payload}"
    end

    other, otherthread = listen.call do |method, path, body|
      lock.synchronize { o["elsewhere"] << { "method" => method, "path" => path, "body" => body } }
      ok.call('{"access_token":"ELSEWHERE01"}')
    end
    origin, originthread = listen.call do |method, path, body|
      if "/api/auth/token" == path
        status, location = lock.synchronize do
          o["exchanged"] += 1
          o["answer"]
        end
        "HTTP/1.1 #{status} Redirect\r\nlocation: #{location}\r\n" \
          "content-length: 0\r\nconnection: close\r\n\r\n"
      else
        lock.synchronize { o["followed"] << "#{method} #{path} #{body}".strip }
        ok.call('{"access_token":"MOVED01"}')
      end
    end

    o["origin"] = "http://127.0.0.1:#{origin.addr[1]}"
    o["base"] = o["origin"] + "/api"
    o["away"] = "http://127.0.0.1:#{other.addr[1]}/api/auth/token"

    begin
      yield o
    ensure
      origin.close rescue nil
      other.close rescue nil
      originthread.join
      otherthread.join
    end
  end

  def redirect_client(o, exchange = {})
    with_secrets do |extend_it|
      opts = {
        "base" => o["base"],
        "allow" => { "op" => ["direct"] },
        "refresh" => "REFRESH01",
        "feature" => { "secrets" => {
          "active" => true,
          "name" => "refresh_token",
          # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
          "exchange" => { "active" => true, "url" => o["base"] + "/auth/token" }.merge(exchange),
        } },
      }
      opts["extend"] = [ProjectNameSecretsFeature.new] if extend_it
      ProjectNameTestRunner.extended_client(keyed(opts))
    end
  end

  def redirect_probe(client)
    res = client.direct({ "path" => "/probe" })
    [res, res.is_a?(Hash) && !res["err"].nil? ? res["err"].to_s : res.inspect]
  rescue StandardError => e
    [nil, e.message]
  end

  def test_a_redirect_answering_the_exchange_is_a_failure_and_nothing_follows_it
    with_origins do |o|
      base = o["base"]
      away = o["away"]
      elsewhere = o["elsewhere"]
      followed = o["followed"]

      answers = [[307, away], [308, away], [302, away], [307, "/api/moved/token"]]
      allowed = []
      refused = 0

      answers.each do |a|
        o["lock"].synchronize { o["answer"] = a }
        _res, message = redirect_probe(redirect_client(o))

        if message.include?("token exchange failed: #{a[0]} from #{base}/auth/token")
          refused += 1
        else
          allowed << "#{a[0]} to #{a[1]}: #{message}"
        end
      end

      puts "secrets: exchange refused #{refused} redirect(s), " \
        "#{elsewhere.length + followed.length} followed"

      assert_equal [], elsewhere, "the exchange reached another origin"
      assert_equal [], followed, "a request followed a refused exchange"
      assert_equal [], allowed, "a redirect was not a failed exchange"
      assert_equal answers.length, refused
    end
  end

  def test_with_the_option_a_redirect_on_the_exchanges_own_origin_is_followed_and_no_other
    with_origins do |o|
      sent = ' {"refresh_token":"REFRESH01"}'
      # Each case: the status, the Location, and the path the exchange is
      # asked again at, or nil where the redirect is refused.
      cases = [
        [307, "/api/moved/token", "/api/moved/token"],
        [308, o["origin"] + "/api/moved/token", "/api/moved/token"],
        # A Location of a query alone keeps the path that answered.
        [307, "?step=2", "/api/auth/token?step=2"],
        [307, o["away"], nil],
        [302, "/api/moved/token", nil],
        [307, "/api/auth/token", nil],
      ]

      wrong = []
      followed = 0
      refused = 0
      looped = 0

      cases.each do |status, location, path|
        o["lock"].synchronize do
          o["answer"] = [status, location]
          o["followed"].clear
          o["exchanged"] = 0
        end

        res, message = redirect_probe(redirect_client(o, { "redirect" => "same-origin" }))
        seen = "#{status} to #{location}: #{message} #{o['followed'].inspect}"

        if path
          if res.is_a?(Hash) && true == res["ok"] &&
             "POST #{path}#{sent}" == o["followed"][0] && 2 == o["followed"].length
            followed += 1
          else
            wrong << seen
          end
        elsif o["followed"].empty? &&
              message.include?("token exchange failed: #{status} from #{o['base']}/auth/token")
          refused += 1
        else
          wrong << seen
        end

        looped = o["exchanged"] if "/api/auth/token" == location
      end

      puts "secrets: exchange opt-in followed #{followed} redirect(s) on its own origin, " \
        "refused #{refused}, #{o['elsewhere'].length} elsewhere"

      assert_equal [], o["elsewhere"], "the exchange reached another origin"
      assert_equal [], wrong
      assert_equal 3, followed
      assert_equal 3, refused
      # A redirect to itself is followed up to the hop limit and no more.
      assert_equal 6, looped
    end
  end

  # -------------------------------------------------------------------
  # The refusal is NOT retried. The gate lives at the transport, so a
  # provider ERROR must fail the operation once - never spin the chain, and
  # never let a later attempt through unauthenticated.
  def test_a_provider_error_is_refused_once_and_not_retried
    calls = 0
    wire = Wire.new
    client = secrets_client(wire, {
      "feature" => {
        "secrets" => {
          "active" => true,
          "providers" => [CustomProvider.new { |_name|
            calls += 1
            raise VoxgigSekreto::SekretoError, "vault unreachable"
          }],
        },
      },
    })

    err = drive_refusal(client) { 0 < calls }

    assert_kind_of ProjectNameError, err,
      "the entity path did not raise the refusal: #{err.inspect}"
    assert_equal 1, calls, "the refusal must not be retried"
    assert_equal 0, wire.calls.length,
      "a refused op must never yield a request: #{wire.calls.inspect}"
  end

  # -------------------------------------------------------------------
  # The client-credentials grant: a form body, the client's own Basic
  # credentials, and the token renewed on a refusal or once its life is spent.

  def test_the_client_credentials_grant
    clientid = "CLIENT01"
    # Each half is form-encoded before the pair is joined: the colon, the
    # slash and the space must not reach the Basic value as they are.
    clientsecret = "S3CR:ET/01 x"
    pair = ["CLIENT01:S3CR%3AET%2F01+x"].pack("m0")
    grant = "grant_type=client_credentials"
    setenv("CLIENT_ID", clientid)
    setenv("CLIENT_SECRET", clientsecret)
    seen = { "refreshed" => 0, "refusal" => 0, "expiry" => 0, "getonly" => 0, "leaks" => 0 }

    grant_client = lambda do |wire, exchange = {}, base = "http://grant.test/api", sdkopts = {}|
      opts = sdkopts.merge(
        "base" => base,
        "allow" => { "op" => ["direct"] },
        "feature" => secrets_opts({
          "exchange" => { "active" => true, "grant" => "client_credentials" }.merge(exchange),
        }),
      )
      opts["system"] = { "fetch" => wire.fetch } unless wire.nil?
      with_secrets do |extend_it|
        o = opts.dup
        o["extend"] = [ProjectNameSecretsFeature.new] if extend_it
        ProjectNameTestRunner.extended_client(keyed(o))
      end
    end

    # Every refresh was the grant: this form body, and the client's own Basic credentials.
    granted = lambda do |wire, body, basic = pair|
      wire.token.each do |call|
        assert_equal "application/x-www-form-urlencoded", call["ctype"]
        assert_equal "Basic " + basic, call["authz"]
        assert_equal body, call["body"]
        assert_equal "manual", call["redirect"]
      end
      seen["refreshed"] += wire.token.length
    end

    # The grant posts a form body with Basic client authentication, and the
    # request carries the token.
    wire = Wire.new
    grant_client.call(wire, {}, "http://grant.test/api", { "client" => { "scope" => "payments:read accounts" } })
      .direct({ "path" => "/thing" })
    assert_equal 1, wire.token.length
    granted.call(wire, grant + "&scope=payments%3Aread+accounts")
    assert_equal 1, wire.api.length
    assert_credential(wire.api[0]["auth"], "ACCESS01")

    # Without a scope the body is the grant alone, and a token with a life
    # serves the next request.
    wire = Wire.new
    wire.expires = 3600
    client = grant_client.call(wire)
    client.direct({ "path" => "/one" })
    client.direct({ "path" => "/two" })
    assert_equal 1, wire.token.length, "a token still in its life was refreshed"
    granted.call(wire, grant)
    assert_credential(wire.api[1]["auth"], "ACCESS01")

    # An explicit clientid and clientsecret win over the chain. The pair can
    # meet a set whose scheme declares its own exchange: the refresh goes there.
    explicit = { "client" => { "id" => "EXPLICITID01", "secret" => "EXPLICITSECRET01" } }
    base = "http://grant.test/api"
    found = ProjectNameTestRunner.set_of(ProjectNameTestRunner.at_path(explicit.merge("base" => base)))
    exchange = ((found || {})["scheme"] || []).map { |s| s["exchange"] }.compact.first || {}
    wire = Wire.new
    wire.tokenpath = SecretsFeatureTest.exchange_path(exchange)
    client = grant_client.call(wire, {}, base, explicit)
    res = client.direct({ "path" => "/thing" })
    assert_equal true, res["ok"], res.inspect
    assert_equal 1, wire.token.length, "expected one refresh"
    assert_equal exchange["url"], wire.token[0]["url"] unless exchange["url"].nil?
    scope = exchange["scope"].nil? ? "" : "&" + URI.encode_www_form("scope" => exchange["scope"])
    granted.call(wire, grant + scope, ["EXPLICITID01:EXPLICITSECRET01"].pack("m0"))
    assert_equal "EXPLICITID01", secrets_feature_of(client).sekreto.getfrom("options", "client.id")

    # A 401 refreshes the token with the grant and retries the request.
    wire = Wire.new
    wire.apistatus = [401, 200]
    res = grant_client.call(wire).direct({ "path" => "/thing" })
    assert_equal 2, wire.token.length, "expected a second refresh"
    granted.call(wire, grant)
    assert_equal 2, wire.api.length, "expected the request to be retried"
    assert_credential(wire.api[1]["auth"], "ACCESS02")
    assert res["ok"]
    seen["refusal"] += 1

    # A token past its expires_in is renewed before it is sent.
    wire = Wire.new
    wire.expires = 1
    client = grant_client.call(wire)
    client.direct({ "path" => "/one" })
    before = wire.token.length
    sleep 1.1
    client.direct({ "path" => "/two" })
    assert_operator wire.token.length, :>, before, "an expired token went out instead of a new one"
    granted.call(wire, grant)
    assert_equal 2, wire.api.length, "the renewal waited for a refusal"
    assert_credential(wire.api[1]["auth"], "ACCESS0#{wire.token.length}")
    seen["expiry"] += 1

    # No client credentials anywhere is an error, not an unauthenticated call.
    clearenv("CLIENT_SECRET")
    wire = Wire.new
    res = grant_client.call(wire).direct({ "path" => "/thing" })
    refute res["ok"]
    assert_includes res["err"].to_s,
      "no client credentials: the provider chain has no 'client.secret'"
    assert_equal 0, wire.calls.length, "a request went out without the client credentials"
    setenv("CLIENT_SECRET", clientsecret)

    # A GET-only run refuses the refresh before anything is sent. No
    # system.fetch: a supplied one is the caller's, and is not guarded.
    # Nothing listens on port 9, so a refresh the guard let through fails there.
    kept = ENV["VOXGIG_GETONLY_GUARD"]
    begin
      ENV["VOXGIG_GETONLY_GUARD"] = "TRUE"
      res = grant_client.call(nil, {}, "http://127.0.0.1:9/api").direct({ "path" => "/thing" })
    ensure
      kept.nil? ? ENV.delete("VOXGIG_GETONLY_GUARD") : ENV["VOXGIG_GETONLY_GUARD"] = kept
    end
    refute res["ok"]
    assert_equal "fetch_getonly_block", res["err"].code, res["err"].inspect
    assert_includes res["err"].to_s, "blocked POST /api/auth/token"
    seen["getonly"] += 1

    # The client credentials stay in the feature: options and an error
    # hold none of them. Refreshed, refused, and the second refresh fails:
    # the refusal is the answer. Then the first refresh fails.
    wire = Wire.new
    wire.apistatus = [401]
    wire.tokenok = 1
    client = grant_client.call(wire)
    failed = client.direct({ "path" => "/thing" })
    assert_equal 2, wire.token.length
    refute failed["ok"]

    brokenwire = Wire.new
    brokenwire.tokenok = 0
    broken = grant_client.call(brokenwire).direct({ "path" => "/thing" })
    refute broken["ok"]
    assert_includes broken["err"].to_s, "token exchange failed: 500"

    surfaces = [
      (JSON.generate(client.options) rescue client.options.inspect),
      failed.inspect,
      broken.inspect,
      broken["err"].to_s,
      client.get_utility.clean.call(client.get_root_ctx,
        "id #{clientid}, secret #{clientsecret}, basic #{pair}").to_s,
    ]
    leaked = surfaces.select { |s| [clientid, clientsecret, pair].any? { |held| s.include?(held) } }
    seen["leaks"] += leaked.length
    assert_equal [], leaked, "a client credential was carried out"

    puts "secrets: client credentials grant refreshed #{seen["refreshed"]} token(s), renewed " \
      "#{seen["refusal"]} on a refusal and #{seen["expiry"]} on expiry, refused " \
      "#{seen["getonly"]} under GET-only, #{seen["leaks"]} leak(s)"
  ensure
    clearenv("CLIENT_ID")
    clearenv("CLIENT_SECRET")
  end

  # -------------------------------------------------------------------
  # Off by the config where it declares no auth, else by auth.active: either
  # way the feature places no credential, refreshes no token and retries nothing.

  def test_auth_off_places_no_credential_and_refreshes_no_token
    declared = ProjectNameTestRunner.at_home(ProjectNameConfig.shared_config["options"] || {}).key?("auth")
    by = declared ? "option" : "config"
    off = declared ? { "auth" => OFF } : {}
    secrets = ["OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"]
    carries = ->(call) { call["has"] || secrets.any? { |s| "#{call["url"]}\n#{call["values"]}".include?(s) } }
    sent = []
    refreshed = 0
    unnamed = 0

    # An unnamed exchange names its secret as with auth on, by the scheme's
    # credential option, or not at all where the API declares no scheme.
    scenarios = [
      ["a key the chain resolves", { CREDKEY => "OFFKEY01" }, {}, {}, [200]],
      ["an explicit credential", {}, ProjectNameTestRunner.credential("OFFKEY02"), {}, [200]],
      ["a refusal", { "REFRESH_TOKEN" => "OFFREFRESH01" }, {},
       { "name" => "refresh_token", "exchange" => { "active" => true } }, [401]],
      ["an unnamed refresh exchange", {}, { "refresh" => "OFFREFRESH01" },
       { "exchange" => { "active" => true } }, [401]],
      ["an unnamed client credentials exchange", {},
       { "client" => { "id" => "OFFKEY01", "secret" => "OFFKEY02" } },
       { "exchange" => { "active" => true, "grant" => "client_credentials" } }, [401]],
    ]

    scenarios.each do |what, env, sdkopts, fopts, statuses|
      env.each { |k, v| setenv(k, v) }
      wire = Wire.new
      wire.apistatus = statuses
      client = secrets_client(wire, sdkopts.merge(off).merge("feature" => secrets_opts(fopts)))
      drive_op(client, wire)

      assert_equal 1, wire.api.length, "#{what}: a request was retried with auth off"
      assert_equal 0, wire.token.length, "#{what}: a token was refreshed with auth off"
      refute carries.call(wire.api[0]), "#{what}: a credential was sent with auth off"
      assert_equal "", secrets_feature_of(client).credential,
        "#{what}: the feature resolved a credential with auth off"

      sent.concat(wire.api)
      refreshed += wire.token.length
      unnamed += 1 if what.start_with?("an unnamed")
    ensure
      env.each_key { |k| clearenv(k) }
    end

    puts "secrets: auth off by #{by}: #{sent.length} request(s), " \
      "#{sent.count { |c| carries.call(c) }} credential(s), #{refreshed} token(s)"
    puts "secrets: auth off with an unnamed exchange: #{unnamed} client(s) built"
  end

  # With the feature active the auth step leaves no mark, since the
  # credential is placed later, at the transport: a refusal reads as the
  # server sent it.
  def test_with_the_feature_active_a_refusal_reads_bare
    seen = { "resolved" => 0, "refreshed" => 0, "none" => 0 }

    refused = lambda do |wire, fopts|
      client = secrets_client(wire, "feature" => secrets_opts(fopts))
      before = wire.api.length
      err = drive_refusal(client) { before < wire.api.length }
      refute_nil err, "a 401 did not fail the operation"
      assert_match(/request: 401: [^:]*\z/, err.message)
    end

    setenv(CREDKEY, "BAREKEY01")
    wire = Wire.new
    wire.apistatus = [401]
    refused.call(wire, {})
    assert_credential wire.api[0]["auth"], "BAREKEY01"
    seen["resolved"] += 1
    clearenv(CREDKEY)

    setenv("REFRESH_TOKEN", "BAREREFRESH01")
    wire = Wire.new
    wire.apistatus = [401, 401]
    refused.call(wire, { "name" => "refresh_token", "exchange" => { "active" => true } })
    assert_equal 2, wire.api.length, "expected the request to be retried once"
    assert_credential wire.api[1]["auth"], "ACCESS02"
    seen["refreshed"] += 1
    clearenv("REFRESH_TOKEN")

    wire = Wire.new
    wire.apistatus = [401]
    refused.call(wire, {})
    refute wire.api[0]["has"], "nothing resolved, yet the #{CREDIN} #{CREDNAME} went out"
    seen["none"] += 1

    puts "secrets: 401 bare with a resolved credential: #{seen["resolved"]}, " \
      "after a refresh: #{seen["refreshed"]}, with none: #{seen["none"]}"
  ensure
    clearenv(CREDKEY)
    clearenv("REFRESH_TOKEN")
  end

  # -------------------------------------------------------------------
  # What the caller sets under the credential's name.

  # A header name in lower case, and with its first letter upper case.
  def self.spellings(name)
    [name.downcase, name.capitalize]
  end

  # The values a request carries under a header name, however it is spelled.
  def self.values_of(call, name)
    call["headers"].select { |key, _| name.casecmp?(key.to_s) }.values.map(&:to_s)
  end

  def self.where_of(scheme)
    (scheme["auth"] || {})["in"] || "header"
  end

  def self.name_of(scheme)
    ((scheme["auth"] || {})["name"] || "Authorization").to_s
  end

  # The options that set a value under a scheme's name for every call: a header
  # or a cookie, in each spelling of the header, or a parameter's default.
  def self.ways(scheme, value)
    where, name = where_of(scheme), name_of(scheme)
    return [{ "params" => { name => value } }] if "query" == where
    name, value = "cookie", "theme=dark; #{name}=#{value}" if "cookie" == where
    spellings(name).map { |own| { "headers" => { own => value } } }
  end

  OWNED = { "auth" => { "in" => CREDIN, "name" => CREDNAME } }.freeze

  # A refused client: the key as its option with the feature off, or the feature
  # on with a chain that resolves nothing, the key, or a refresh token that gets
  # one.
  def with_chain(state, sdkopts = {})
    setenv(CREDKEY, "HELDKEY01") if "key" == state
    setenv("REFRESH_TOKEN", "REFRESH01") if "token" == state
    wire = Wire.new
    wire.apistatus = [401]
    sdkopts = sdkopts.merge(cred("HELDKEY01", "PASS01")) if "option" == state
    feature = case state
    when "option" then { "secrets" => OFF }
    when "token" then secrets_opts("name" => "refresh_token", "exchange" => { "active" => true })
    else secrets_opts
    end
    yield wire, secrets_client(wire, sdkopts.merge("feature" => feature))
  ensure
    clearenv(CREDKEY)
    clearenv("REFRESH_TOKEN")
  end

  # Whether a value that went out as a credential is one the cleaned copies mask.
  def registered(client, value)
    !client.get_utility.clean.call(client.get_root_ctx, { "probe" => value }).inspect.include?(value)
  end

  # An operation that declares the scheme's name as an argument, which its match
  # gives or not, through the steps it takes to its response.
  def operate(client, scheme, match = nil)
    utility = client.get_utility
    where, name = SecretsFeatureTest.where_of(scheme), SecretsFeatureTest.name_of(scheme)
    args = { "params" => [], where => [{ "name" => name, "orig" => name, "kind" => where }] }
    ctx = utility.make_context.call({
      "opname" => "load",
      "point" => { "parts" => ["thing"], "args" => args, "params" => [], "alias" => {}, "transform" => {} },
      "reqmatch" => match,
    }, client.get_root_ctx)
    [utility.make_spec, utility.make_request].each do |step|
      _, err = step.call(ctx)
      raise err unless err.nil?
    end
  end

  def test_what_a_call_passes_itself_goes_out_as_passed_and_its_refusal_refreshes_nothing
    own = kept = 0
    %w[option empty key token].product(SecretsFeatureTest.ways(OWNED, "OWN01")).each do |state, way|
      with_chain(state) do |wire, client|
        calls = "query" != CREDIN ? [{ "ctrl" => way }, way] :
          [{ "query" => { CREDNAME => "OWN01" } }, { "path" => "/thing?#{CREDNAME}=OWN01" }]
        calls.each { |call| client.direct({ "path" => "/thing" }.merge(call)) }
        # A query argument is not the call's own.
        operate(client, OWNED, { CREDNAME => "OWN01" }) if "query" != CREDIN

        assert_empty wire.token, "#{state}: a token was refreshed"
        assert_equal "query" == CREDIN ? 2 : 3, wire.api.length, "#{state}: a refusal was retried"
        own += wire.api.length
        wire.api.each do |call|
          assert_equal "OWN01", SecretsFeatureTest.carried(call, OWNED), "#{state}: #{way}"
          kept += 1
        end
      end
    end
    puts "secrets: the call's own #{CREDIN} kept on #{kept} of #{own} request(s)"
  end

  def test_what_the_client_sets_gives_way_to_a_credential_the_client_holds_and_to_nothing_else
    seen = { true => 0, false => 0 }
    given = SecretsFeatureTest.ways(OWNED, "OWN01").map { |way| [way, {}] }
    # A query argument does as the client's own parameter.
    given << [{}, { CREDNAME => "OWN01" }] if "query" == CREDIN
    [{}, { "auth" => OFF }].product(%w[option empty key token], given).each do |auth, state, (way, match)|
      with_chain(state, auth.merge(way)) do |wire, client|
        operate(client, OWNED, match)

        held = auth.empty? && "empty" != state
        refused = held && "token" == state
        which = "#{auth} #{state}: #{way} #{match}"
        assert_equal refused ? 2 : 0, wire.token.length, which
        assert_equal refused ? 2 : 1, wire.api.length, which
        pass = "option" == state ? "PASS01" : ""
        wire.api.each_with_index do |call, i|
          value = held ? credential(refused ? "ACCESS0#{1 + i}" : "HELDKEY01", pass) : "OWN01"
          assert_equal value, SecretsFeatureTest.carried(call, OWNED), which
          seen[held] += 1
        end
        assert_equal !held, registered(client, "OWN01"), which unless match.empty?
      end
    end
    puts "secrets: the client's #{CREDIN} sent on #{seen[false]} request(s), replaced on #{seen[true]}"
  end

  # An uncached chain that no longer has the value: what gave way to it goes
  # out again. A project may start cache for every client, which would answer
  # the repeat.
  def test_what_the_client_sets_goes_out_again_where_an_uncached_chain_stops_answering
    SecretsFeatureTest.ways(OWNED, "OWN01").each do |way|
      value = "REVOCABLE01"
      wire = Wire.new
      client = secrets_client(wire, way.merge("feature" => { "cache" => OFF, "secrets" => {
        "active" => true, "cache" => false, "providers" => [CustomProvider.new { |id| CREDID == id ? value : nil }],
      } }))
      operate(client, OWNED)
      value = nil
      2.times { operate(client, OWNED) }

      assert_equal [credential("REVOCABLE01"), "OWN01", "OWN01"],
        wire.api.map { |call| SecretsFeatureTest.carried(call, OWNED) }, way.inspect
      assert registered(client, "OWN01"), way.inspect
      next if "cookie" != CREDIN
      wire.api.each { |call| assert_includes SecretsFeatureTest.values_of(call, "cookie").join, "theme=dark", way.inspect }
    end
  end

  # -------------------------------------------------------------------
  # The sets of schemes this SDK chooses between. Requests go through
  # `direct`, since resolution lives at the transport.

  SETS = ProjectNameConfig.shared_config["sets"] || []

  SEEN = { "records" => 0, "several" => 0, "basic" => 0, "signing" => 0, "first" => 0,
           "refresh" => 0, "credname" => 0, "given" => 0, "scope" => 0, "again" => 0,
           "beside" => 0, "gave" => 0, "alone" => 0 }

  # The kinds of scheme that send a key as given, and those that refresh a token.
  RAWKINDS = %w[apikey bearer].freeze
  REFRESHING = %w[client refresh].freeze

  Minitest.after_run do
    puts "secrets: sets asked the chain for #{SEEN["records"]} record(s) of #{SEEN["several"]} " \
      "set(s) of several schemes, #{SEEN["basic"]} Basic set(s) and #{SEEN["signing"]} signing " \
      "set(s), and spent the caller's token first in #{SEEN["first"]} client set(s)"
    puts "secrets: refresh sets asked the chain for the refresh token by its own id in " \
      "#{SEEN["refresh"]} set(s), and by the credential's name where that held none in " \
      "#{SEEN["credname"]}"
    puts "secrets: #{SEEN["given"]} value(s) given in code reached their own scheme, " \
      "#{SEEN["scope"]} token request(s) carried their scheme's scope, and #{SEEN["again"]} " \
      "set(s) resolved in part were asked again"
    puts "secrets: the caller's credential went out beside #{SEEN["beside"]} set(s) resolved in part, " \
      "gave way to #{SEEN["gave"]} other set(s), and went out for #{SEEN["alone"]} that resolved none"
  end

  # What a request carries under one scheme of a set, where that scheme places it.
  def self.carried(call, scheme)
    where, name = where_of(scheme), name_of(scheme)
    found = []
    if "query" == where
      call["url"].to_s.partition("?")[2].split("&").each do |pair|
        key, val = pair.split("=", 2)
        found << URI.decode_www_form_component(val.to_s) if name == URI.decode_www_form_component(key.to_s)
      end
    elsif "cookie" == where
      values_of(call, "cookie").join(", ").split(";").each do |piece|
        key, val = piece.strip.split("=", 2)
        found << val.to_s if name == key
      end
    else
      found = values_of(call, name)
    end
    found.empty? ? nil : found.join(", ")
  end

  def self.formed(scheme, value)
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : {}
    prefix = "header" == (auth["in"] || "header") && auth["prefix"].is_a?(String) ? auth["prefix"] : ""
    prefix.empty? ? value : "#{prefix} #{value}"
  end

  # The env name of a record, beneath ENVPREFIX.
  def self.env_of(id)
    id.tr(".", "_").upcase
  end

  def self.holding(entries)
    opts = {}
    entries.each { |id, value| ProjectNameTestRunner.place(opts, ProjectNameUtilities::OPTION[id]["path"], value) }
    opts
  end

  def self.exchange_path(exchange)
    url = exchange["url"]
    url.nil? ? "auth/token" : URI.parse(url).path.sub(%r{\A/+}, "")
  end

  def alone(kind)
    SETS.find { |s| (s["scheme"] || []).length == 1 && kind == s["scheme"][0]["kind"] }
  end

  # A live client of the set named, its transport the recorder. Not pinned:
  # the set is the subject.
  def set_client(wire, found, opts)
    with_secrets do |extend_it|
      o = {
        "base" => "http://sets.test/api",
        "allow" => { "op" => ["direct"] },
        "system" => { "fetch" => wire.fetch },
        "auth" => { "scheme" => found["name"] },
      }.merge(opts)
      o["extend"] = [ProjectNameSecretsFeature.new] if extend_it
      ProjectNameTestRunner.extended_client(o)
    end
  end

  def test_each_record_of_a_set_of_several_schemes_is_asked_of_the_chain_by_its_own_id
    # Records that meet as environment names are one variable there.
    found = SETS.find do |s|
      ids = ProjectNameTestRunner.set_ids(s)
      (s["scheme"] || []).length > 1 && s["scheme"].all? { |x| RAWKINDS.include?(x["kind"]) } &&
        ids.map { |id| SecretsFeatureTest.env_of(id) }.uniq.length == ids.length
    end
    skip("no set of this SDK sends several schemes that each place a key") if found.nil?
    ids = ProjectNameTestRunner.set_ids(found)
    ids.each_with_index { |id, i| setenv(SecretsFeatureTest.env_of(id), "CHAINED0#{i}") }

    wire = Wire.new
    res = set_client(wire, found, "feature" => secrets_opts).direct({ "path" => "/thing" })
    assert res["ok"], "direct refused: #{res['err']}"
    found["scheme"].each do |scheme|
      id = ProjectNameTestRunner.slot_ids(scheme)[0]
      assert_equal SecretsFeatureTest.formed(scheme, "CHAINED0#{ids.index(id)}"),
        SecretsFeatureTest.carried(wire.api[0], scheme), scheme["name"]
    end
    SEEN["records"] += ids.length
    SEEN["several"] += 1
  ensure
    (ids || []).each { |id| clearenv(SecretsFeatureTest.env_of(id)) }
  end

  def test_feature_secrets_name_is_refused_where_the_chosen_set_asks_for_several_records
    found = SETS.find { |s| (s["scheme"] || []).length > 1 }
    skip("every set of this SDK holds one scheme") if found.nil?
    err = assert_raises(StandardError) do
      ProjectNameSDK.test(nil, ProjectNameTestRunner.at_path({
        "auth" => { "scheme" => found["name"] },
        "feature" => secrets_opts("name" => "zzname"),
      }))
    end
    assert_equal "secrets_name", (err.respond_to?(:code) ? err.code : nil), err.message
    assert_includes err.message, "'#{found["name"]}'"
  end

  def test_a_basic_set_asks_the_chain_for_its_user_and_its_password_by_their_ids
    found = alone("basic")
    skip("no set of this SDK sends HTTP Basic alone") if found.nil?
    scheme = found["scheme"][0]
    user, pass = ProjectNameTestRunner.slot_ids(scheme)
    setenv(SecretsFeatureTest.env_of(user), "CHAINUSER01")
    setenv(SecretsFeatureTest.env_of(pass), "CHAINPASS01")

    wire = Wire.new
    res = set_client(wire, found, "feature" => secrets_opts).direct({ "path" => "/thing" })
    assert res["ok"], "direct refused: #{res['err']}"
    assert_equal SecretsFeatureTest.formed(scheme, ["CHAINUSER01:CHAINPASS01"].pack("m0")),
      SecretsFeatureTest.carried(wire.api[0], scheme)
    SEEN["records"] += 2
    SEEN["basic"] += 1
  ensure
    [user, pass].compact.each { |id| clearenv(SecretsFeatureTest.env_of(id)) } unless found.nil?
  end

  def test_the_signer_asks_the_chain_for_its_key_by_each_records_id
    features = ProjectNameConfig.shared_config["feature"] || {}
    found = alone("hmac")
    if found.nil? || features["hmac"].nil?
      skip("no set of this SDK signs alone with the hmac feature generated")
    end
    scheme = found["scheme"][0]
    id, secret = ProjectNameTestRunner.slot_ids(scheme)
    header = ((scheme["hmac"] || {})["header"] || "authorization").to_s.downcase
    signed = []

    # In test mode, so the time and nonce options are read; the test feature
    # off, so this transport answers.
    signed_by = lambda do |opts|
      sent = []
      fetch = lambda do |_url, fetchdef|
        sent << (fetchdef["headers"] || {}).map { |k, v| [k.to_s.downcase, v.to_s] }
        [{ "status" => 200, "statusText" => "OK", "headers" => { "content-type" => "application/json" },
           "json" => -> { {} }, "body" => "{}" }, nil]
      end
      feature = (opts["feature"] || {}).merge("hmac" => { "active" => true })
      feature["test"] = { "active" => false } unless features["test"].nil?
      sdk = ProjectNameSDK.new(ProjectNameTestRunner.at_path(opts.merge(
        "test" => { "active" => true },
        "base" => "http://sign.test", "path" => { "prefix" => "", "suffix" => "" },
        "allow" => { "op" => ["direct"] },
        "auth" => { "scheme" => found["name"] },
        "system" => { "fetch" => fetch, "now" => 1664932648, "nonce" => "n0" },
        "feature" => feature,
      )))
      sdk.direct({ "method" => "GET", "path" => "/thing" })
      signed.concat(sent)
      sent.empty? ? nil : sent[0].to_h[header]
    end

    given = signed_by.call(SecretsFeatureTest.holding([[id, "SIGNID01"], [secret, "SIGNSECRET01"]]))
    setenv(SecretsFeatureTest.env_of(id), "SIGNID01")
    setenv(SecretsFeatureTest.env_of(secret), "SIGNSECRET01")
    chained = signed_by.call("feature" => secrets_opts)
    # With the exchange on, the set has no scheme to place a refreshed token:
    # it refreshes none, and its request goes out signed as before.
    exchanged = signed_by.call(SecretsFeatureTest.holding([[id, "SIGNID01"], [secret, "SIGNSECRET01"]]).merge(
      "refresh" => "REFRESH01",
      "feature" => { "secrets" => { "active" => true, "exchange" => { "active" => true } } },
    ))
    assert given.is_a?(String) && !given.empty?, "the signer signed nothing with its key given"
    assert_equal given, chained
    assert_equal given, exchanged, "with the exchange on, the signing set did not sign as without it"
    beside = signed.flatten(1).select do |name, val|
      name != header && ("authorization" == name || val.match?(/SIGNID01|SIGNSECRET01|ACCESS/))
    end
    assert_equal 3, signed.length, "expected one request of each client"
    assert_empty beside, "a header beside the signature carried a credential"
    puts "secrets: signed #{signed.length} request(s) in #{header}, #{beside.length} credential header(s) beside it"
    SEEN["records"] += 2
    SEEN["signing"] += 1
  ensure
    [id, secret].compact.each { |rid| clearenv(SecretsFeatureTest.env_of(rid)) } unless found.nil?
  end

  # As the auth step has it for the options' own credentials: what the caller
  # sets stands in for the scheme it names, and under the first set's name
  # gives way to another set the chain resolves.
  def test_what_the_caller_sets_goes_out_beside_a_set_the_chain_resolves_in_part_and_not_beside_another
    # Where a scheme sends, and under what name, whatever a header's case.
    named = lambda do |scheme|
      where, name = SecretsFeatureTest.where_of(scheme), SecretsFeatureTest.name_of(scheme)
      [where, "header" == where ? name.downcase : name]
    end
    raw = SETS.select do |s|
      ids = ProjectNameTestRunner.set_ids(s)
      s["scheme"].all? { |x| RAWKINDS.include?(x["kind"]) } &&
        ids.map { |id| SecretsFeatureTest.env_of(id) }.uniq.length == ids.length
    end
    several = raw.select { |s| 1 < s["scheme"].length }
    first = (SETS.empty? ? [] : SETS[0]["scheme"]).reject { |x| "hmac" == x["kind"] }
    others = first.empty? ? [] : raw.reject do |s|
      s.equal?(SETS[0]) || (s["scheme"].map(&named) & first.map(&named)).any?
    end
    skip("no set of this SDK leaves a name for the caller to set") if several.empty? && others.empty?

    send = lambda do |found, scheme, way, ids|
      ids.each { |id| setenv(SecretsFeatureTest.env_of(id), "CHAINED01") }
      wire = Wire.new
      operate(set_client(wire, found, way.merge("feature" => secrets_opts)), scheme)
      ids.each { |id| clearenv(SecretsFeatureTest.env_of(id)) }
      assert_equal 1, wire.api.length, found["name"]
      wire.api[0]
    end

    several.each do |found|
      found["scheme"].each do |scheme|
        rest = found["scheme"].reject { |x| x.equal?(scheme) }
        SecretsFeatureTest.ways(scheme, "CALLER01").each do |way|
          call = send.call(found, scheme, way, rest.flat_map { |x| ProjectNameTestRunner.slot_ids(x) })
          assert_equal "CALLER01", SecretsFeatureTest.carried(call, scheme), "#{found["name"]}: #{call}"
          rest.each do |x|
            assert_equal SecretsFeatureTest.formed(x, "CHAINED01"), SecretsFeatureTest.carried(call, x), x["name"]
          end
          SEEN["beside"] += 1
        end
      end
    end
    tried = first.flat_map { |scheme| SecretsFeatureTest.ways(scheme, "CALLER01").map { |way| [scheme, way] } }
    others.product(tried).each do |found, (scheme, way)|
      ids = ProjectNameTestRunner.set_ids(found)
      assert_nil SecretsFeatureTest.carried(send.call(found, scheme, way, ids), scheme), "#{found["name"]}: #{way}"
      SEEN["gave"] += 1
      assert_equal "CALLER01", SecretsFeatureTest.carried(send.call(found, scheme, way, []), scheme), "#{found["name"]}: #{way}"
      SEEN["alone"] += 1
    end
  end

  def test_a_client_scheme_spends_the_callers_token_first_then_refreshes_with_its_declared_exchange
    found = SETS.find do |s|
      (s["scheme"] || []).length == 1 && "client" == s["scheme"][0]["kind"] && !s["scheme"][0]["exchange"].nil?
    end
    skip("no set of this SDK sends a client credentials scheme with a declared exchange") if found.nil?
    scheme = found["scheme"][0]
    exchange = scheme["exchange"]
    slot = scheme["slot"]
    wire = Wire.new
    wire.tokenpath = SecretsFeatureTest.exchange_path(exchange)
    wire.apistatus = [401, 200]
    opts = {
      "base" => "http://grant.test/api",
      "allow" => { "op" => ["direct"] },
      "system" => { "fetch" => wire.fetch },
      "auth" => { "scheme" => found["name"] },
    }.merge(SecretsFeatureTest.holding([[slot["token"], "CALLER01"], [slot["id"], "CLIENT01"],
      [slot["secret"], "SECRET01"]]))
    opts["feature"] = { "secrets" => { "active" => true, "providers" => [], "exchange" => { "active" => true } } }

    res = ProjectNameSDK.new(ProjectNameTestRunner.at_path(opts)).direct({ "path" => "/thing" })
    assert res["ok"], "direct refused: #{res['err']}"
    api = wire.api
    assert_equal 2, api.length, "expected the refused request and its retry"
    assert_equal SecretsFeatureTest.formed(scheme, "CALLER01"), SecretsFeatureTest.carried(api[0], scheme)
    assert_equal SecretsFeatureTest.formed(scheme, "ACCESS01"), SecretsFeatureTest.carried(api[1], scheme)
    refreshed = wire.token
    assert_equal 1, refreshed.length, "expected one refresh, on the refusal"
    assert_equal exchange["url"], refreshed[0]["url"] unless exchange["url"].nil?
    assert refreshed[0]["body"].to_s.start_with?("grant_type=client_credentials"), refreshed[0]["body"].to_s
    assert_equal "Basic " + ["CLIENT01:SECRET01"].pack("m0"), refreshed[0]["authz"]
    SEEN["first"] += 1
  end

  def test_a_refresh_scheme_asks_the_chain_for_its_refresh_token_by_that_records_id
    found = SETS.find do |s|
      (s["scheme"] || []).length == 1 && "refresh" == s["scheme"][0]["kind"] &&
        !s["scheme"][0]["exchange"].nil? && (s["scheme"][0]["slot"] || {})["refresh"].is_a?(String)
    end
    skip("no set of this SDK sends a refresh scheme with a declared exchange") if found.nil?
    scheme = found["scheme"][0]
    exchange = scheme["exchange"]
    field = exchange["request"].is_a?(String) ? exchange["request"] : "refresh_token"
    refreshname = SecretsFeatureTest.env_of(scheme["slot"]["refresh"])
    tokenname = SecretsFeatureTest.env_of(scheme["slot"]["token"])

    stub = lambda do
      wire = Wire.new
      wire.tokenpath = SecretsFeatureTest.exchange_path(exchange)
      wire.apistatus = [401, 200]
      wire
    end
    refreshed_with = lambda do |wire|
      opts = {
        "base" => "http://grant.test/api",
        "allow" => { "op" => ["direct"] },
        "system" => { "fetch" => wire.fetch },
        "auth" => { "scheme" => found["name"] },
      }.merge(SecretsFeatureTest.holding([[scheme["slot"]["token"], "CALLER01"]]))
      opts["feature"] = secrets_opts("exchange" => { "active" => true })
      res = ProjectNameSDK.new(ProjectNameTestRunner.at_path(opts)).direct({ "path" => "/thing" })
      assert res["ok"], "direct refused: #{res['err']}"
      refreshed = wire.token
      assert_equal 1, refreshed.length, "expected one refresh, on the refusal"
      JSON.parse(refreshed[0]["body"].to_s)[field]
    end

    setenv(refreshname, "CHAINREFRESH01")
    setenv(tokenname, "WRONGREFRESH01")
    wire = stub.call
    assert_equal "CHAINREFRESH01", refreshed_with.call(wire)
    api = wire.api
    assert_equal 2, api.length, "expected the refused request and its retry"
    assert_equal SecretsFeatureTest.formed(scheme, "CALLER01"), SecretsFeatureTest.carried(api[0], scheme)
    assert_equal SecretsFeatureTest.formed(scheme, "ACCESS01"), SecretsFeatureTest.carried(api[1], scheme)
    SEEN["refresh"] += 1

    # Where the chain holds it under the credential's name alone, as 5.1.0
    # asked for it, the exchange still finds it.
    clearenv(refreshname)
    setenv(tokenname, "OLDREFRESH01")
    assert_equal "OLDREFRESH01", refreshed_with.call(stub.call)
    SEEN["credname"] += 1
  ensure
    clearenv(refreshname) unless refreshname.nil?
    clearenv(tokenname) unless tokenname.nil?
  end

  def test_each_value_given_in_code_reaches_its_own_scheme_where_two_records_meet_as_environment_names
    found = SETS.find do |s|
      ids = ProjectNameTestRunner.set_ids(s)
      (s["scheme"] || []).length > 1 && s["scheme"].all? { |x| RAWKINDS.include?(x["kind"]) } &&
        ids.map { |id| SecretsFeatureTest.env_of(id) }.uniq.length < ids.length
    end
    skip("no set of this SDK sends two keys whose records meet as environment names") if found.nil?
    ids = ProjectNameTestRunner.set_ids(found)

    wire = Wire.new
    opts = SecretsFeatureTest.holding(ids.each_with_index.map { |id, i| [id, "GIVEN0#{i}"] })
    opts["feature"] = { "secrets" => { "active" => true, "providers" => [] } }
    res = set_client(wire, found, opts).direct({ "path" => "/thing" })
    assert res["ok"], "direct refused: #{res['err']}"
    found["scheme"].each do |scheme|
      id = ProjectNameTestRunner.slot_ids(scheme)[0]
      assert_equal SecretsFeatureTest.formed(scheme, "GIVEN0#{ids.index(id)}"),
        SecretsFeatureTest.carried(wire.api[0], scheme), scheme["name"]
    end
    SEEN["given"] += ids.length
  end

  def test_each_client_scheme_asks_for_its_token_with_the_scope_its_own_exchange_declares
    sets = SETS.select do |s|
      (s["scheme"] || []).length == 1 && "client" == s["scheme"][0]["kind"] &&
        s["scheme"][0]["exchange"].is_a?(Hash) && s["scheme"][0]["exchange"]["scope"].is_a?(String) &&
        !s["scheme"][0]["exchange"]["scope"].empty?
    end
    skip("no set of this SDK sends a client scheme whose exchange declares a scope") if sets.empty?
    sets.each do |found|
      scheme = found["scheme"][0]
      wire = Wire.new
      wire.tokenpath = SecretsFeatureTest.exchange_path(scheme["exchange"])
      opts = {
        "base" => "http://grant.test/api",
        "allow" => { "op" => ["direct"] },
        "system" => { "fetch" => wire.fetch },
        "auth" => { "scheme" => found["name"] },
      }.merge(SecretsFeatureTest.holding([[scheme["slot"]["id"], "CLIENT01"],
        [scheme["slot"]["secret"], "SECRET01"]]))
      opts["feature"] = { "secrets" => { "active" => true, "providers" => [], "exchange" => { "active" => true } } }

      res = ProjectNameSDK.new(ProjectNameTestRunner.at_path(opts)).direct({ "path" => "/thing" })

      assert res["ok"], "#{found["name"]}: direct refused: #{res['err']}"
      refreshed = wire.token
      assert_equal 1, refreshed.length, "#{found["name"]}: expected one refresh"
      assert_equal scheme["exchange"]["scope"], URI.decode_www_form(refreshed[0]["body"].to_s).to_h["scope"],
        "#{found["name"]}: #{refreshed[0]["body"]}"
      SEEN["scope"] += 1
    end
  end

  def test_a_set_the_chain_resolves_in_part_is_asked_again_on_the_next_request
    sets = SETS.select do |s|
      (s["scheme"] || []).length == 2 &&
        s["scheme"].any? { |x| REFRESHING.include?(x["kind"]) && !x["exchange"].nil? } &&
        s["scheme"].any? { |x| RAWKINDS.include?(x["kind"]) }
    end
    skip("no set of this SDK sends a key beside a scheme that refreshes its token") if sets.empty?
    sets.each do |found|
      refresher = found["scheme"].find { |x| REFRESHING.include?(x["kind"]) }
      key = found["scheme"].find { |x| RAWKINDS.include?(x["kind"]) }
      keyenv = SecretsFeatureTest.env_of(ProjectNameTestRunner.slot_ids(key)[0])
      given = if "client" == refresher["kind"]
        [[refresher["slot"]["id"], "CLIENT01"], [refresher["slot"]["secret"], "SECRET01"]]
      else
        [[refresher["slot"]["refresh"], "REFRESH01"]]
      end
      wire = Wire.new
      wire.tokenpath = SecretsFeatureTest.exchange_path(refresher["exchange"])
      clearenv(keyenv)
      begin
        opts = {
          "base" => "http://grant.test/api",
          "allow" => { "op" => ["direct"] },
          "system" => { "fetch" => wire.fetch },
          "auth" => { "scheme" => found["name"] },
        }.merge(SecretsFeatureTest.holding(given))
        opts["feature"] = secrets_opts("exchange" => { "active" => true })
        sdk = ProjectNameSDK.new(ProjectNameTestRunner.at_path(opts))

        first = sdk.direct({ "path" => "/one" })
        setenv(keyenv, "LATEKEY01")
        second = sdk.direct({ "path" => "/two" })

        assert first["ok"], "#{found["name"]}: direct refused: #{first['err']}"
        assert second["ok"], "#{found["name"]}: direct refused: #{second['err']}"
        api = wire.api
        assert_equal 2, api.length, "#{found["name"]}: expected two requests"
        assert_nil SecretsFeatureTest.carried(api[0], key), found["name"]
        assert_equal SecretsFeatureTest.formed(key, "LATEKEY01"), SecretsFeatureTest.carried(api[1], key),
          "#{found["name"]}: the second request"
        assert_equal SecretsFeatureTest.formed(refresher, "ACCESS01"), SecretsFeatureTest.carried(api[1], refresher),
          found["name"]
        SEEN["again"] += 1
      ensure
        clearenv(keyenv)
      end
    end
  end
end
