# ProjectName SDK secrets feature
#
# Secret access via a vendored voxgig_sekreto provider chain, and the
# access-token exchange some APIs require on top of it. The ruby port of
# tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, ruby idiom,
# and structurally go's (tm/go/feature/secrets_feature.go), for the reason
# spelled out under RESOLUTION LIVES AT THE TRANSPORT below.
#
# The SDK's `apikey` option keeps exactly its old meaning: an explicit
# credential given in code. This feature makes it ONE SOURCE among several
# rather than the only one: when active, the apikey is resolved through a
# sekreto chain in which the explicit option (when set) is the FIRST
# provider - a provider named 'options' - so an explicit value always
# wins, by sekreto's own first-hit rule rather than by special-case logic.
# When the option is unset, the remaining providers (env, dotenv, a vault)
# are asked in order, and moving a credential from code to a vault becomes
# a configuration change.
#
# RESOLUTION LIVES AT THE TRANSPORT, not in the PreSpec hook. `direct()`
# and `graphql()` reach the wire through ProjectNameSDK#raw_request, which
# runs NO feature hooks at all - so a hook-only design would leave the raw
# paths silently unauthenticated, and would have no way to refuse them when
# the chain is broken. The transport is the ONE seam every wire path
# crosses (utility/make_request.rb and Main's raw_request both call
# `utility.fetcher`), so the wrapper installed in `init` resolves there,
# rewrites the credential prepare_auth placed, and refuses the
# request outright when a provider errors.
#
# MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
# op proceeds, unauthenticated if nothing else supplies a credential. A
# provider ERROR (unreachable vault, bad credentials) must FAIL the op: a
# broken vault never degrades into an unauthenticated request. The wrapper
# answers `[nil, ctx.make_error("secrets_provider", ...)]`, which the
# entity pipeline turns into a raised ProjectNameError and the raw paths
# report as `{ "ok" => false, "err" => ... }`.
#
# EXCHANGE: some APIs will not take a long-lived credential at all. What
# the chain resolves is then a REFRESH token, which refreshes a short-lived
# ACCESS token from a token endpoint (`exchange.path`, relative to
# options.base); the access token is what every request carries, and when a
# response status in `exchange.statuses` (401) says it is spent the wrapper
# refreshes it and retries the same request once. Test mode refreshes nothing
# and answers with a deterministic fake token.
#
# THREADS: ruby has real ones. Requests at once share one resolution and one
# refresh, with what each gives or the error it ends in. The state mutex
# guards what they publish, and is never held across a lookup or an exchange.

require 'json'
require 'timeout'
require 'uri'

require_relative 'base_feature'
require_relative '../utility/struct/voxgig_struct'
require_relative '../utility/fetcher'
require_relative '../utility/make_url'
require_relative '../utility/origin'
require_relative '../utility/option'
require_relative '../utility/prepare_headers'
require_relative 'secrets/voxgig_sekreto'

class ProjectNameSecretsFeature < ProjectNameBaseFeature
  REDIRECT_MAX = 5

  # The fewest seconds a refresh has where the timeout feature limits a call.
  REFRESH_LIMIT = 30

  GRANT_CLIENT = "client_credentials"

  # An env store holds these as CLIENT_ID and CLIENT_SECRET.
  CLIENT_ID = "client.id"
  CLIENT_SECRET = "client.secret"

  # The values given in code, each under its record's own name.
  class GivenProvider
    def initialize(values)
      @values = values
    end

    def lookup(name)
      @values[name]
    end

    def describe
      "options"
    end
  end

  # A lookup or a refresh that requests at once share. The first thread to
  # hold its mutex does the work, and each later one finds what that gave or
  # the error it ended in. Where the first was interrupted, as the timeout
  # feature does to a lookup, ruby frees the mutex and the next does the work
  # afresh.
  class Shared
    attr_reader :value, :err

    def initialize
      @running = Mutex.new
      @starting = Mutex.new
      @thread = nil
      @ended = false
    end

    # The block publishes the end, which an interrupt waits for.
    def run(work)
      @running.synchronize do
        next if @ended
        begin
          @value = work.call
        rescue StandardError => e
          @err = e
        end
        Thread.handle_interrupt(Object => :never) do
          yield @value
          @ended = true
        end
      end
    end

    # As run, on one thread that every call waits for and none interrupts.
    def run_apart(work, &publish)
      thread = @starting.synchronize do
        next if @ended
        next @thread if @thread&.alive?
        @thread = Thread.new do
          Thread.current.report_on_exception = false
          # A thread starts with the interrupts its maker holds back.
          Thread.handle_interrupt(Object => :immediate) { run(work, &publish) }
        end
      end
      thread&.join
      raise VoxgigSekreto::SekretoError, "secrets: token exchange failed: its thread was killed" unless @ended
    end
  end

  # Renewed a minute early, as sekreto renews its own tokens, and never
  # within a second of the refresh. No expires_in sets no expiry.
  def self.expiry(expires)
    seconds = expires.is_a?(Numeric) ? expires.to_f : Float(expires.to_s, exception: false)
    return nil if seconds.nil? || seconds <= 0
    Time.now.to_f + [seconds - 60, 1].max
  end

  # The form codec's serialisation, repeated: that codec ships only with a
  # model whose points send a form body, and the grant is chosen at run time.
  def self.form_part(value)
    value.to_s.b.each_byte.map do |byte|
      if (48..57).cover?(byte) || (65..90).cover?(byte) || (97..122).cover?(byte) ||
         [42, 45, 46, 95].include?(byte)
        byte.chr
      elsif 32 == byte
        "+"
      else
        format("%%%02X", byte)
      end
    end.join
  end

  # The refresh token an answer gives in place of the one sent, by the name
  # that one had, else `refresh_token`. An exchange can also send a key or a
  # password, which it is asked with again whatever the answer holds.
  def self.reissued(x, body)
    return nil unless x["request"].downcase.include?("refresh")
    [x["request"], "refresh_token"].each do |name|
      value = body[name]
      return value if x["response"] != name && value.is_a?(String) && !value.empty?
    end
    nil
  end

  # Where a method-keeping redirect points, when that is on the exchange's
  # own origin. Any other redirect would drop the body or leave the origin.
  def self.moved(url, at, res)
    return nil unless res.is_a?(Hash) && [307, 308].include?(res["status"].to_i)
    headers = res["headers"]
    location = headers.is_a?(Hash) ? headers["location"] : nil
    return nil unless location.is_a?(String) && !location.empty?
    nxt = ProjectNameUtilities.joined(at, location)
    here = URI.parse(url)
    origin = ->(u) { [u.scheme.to_s.downcase, u.host.to_s.downcase, u.port] }
    origin.call(nxt) == origin.call(here) ? nxt.to_s : nil
  rescue URI::Error, ArgumentError
    nil
  end

  # The URL with the credential's pair in its query, as make_url writes one,
  # holding the token in place of the one the API refused; with no token the
  # pair is taken out.
  def self.requery(url, name, token)
    key = ProjectNameStruct.escurl(name)
    base, query, fragment = ProjectNameUtilities::PartUrl.call(url.to_s)
    pairs = query.delete_prefix("?").split("&")
    kept = pairs.reject { |pair| key == pair.split("=", 2)[0] }
    unless token.nil?
      first = pairs.index { |pair| key == pair.split("=", 2)[0] } || kept.length
      kept.insert(first, key + "=" + ProjectNameStruct.escurl(token))
    end
    base + (kept.empty? ? "" : "?" + kept.join("&")) + fragment
  end

  def initialize
    super
    @version = "0.1.0"
    @name = "secrets"
    # Inactive until init (feature_init only fires init when active).
    @active = false

    @client = nil
    @options = {}
    @declared = false
    @schemes = []
    @target = nil
    @lone = true
    @basic = false
    @where = "header"
    @credname = "Authorization"
    @prefix = ""
    @tokenid = nil

    # The chain's name for each record the set sends, by the record's id, and
    # the records whose value a scheme sends as its credential.
    @names = {}
    @sends = []
    @held = {}

    @secretname = ""
    @refreshname = ""
    @clientnames = [CLIENT_ID, CLIENT_SECRET]
    @cache = true
    @sekreto = nil
    @initerr = nil

    # Exchange state: nil config when off, so every later decision is a nil
    # check; `@stored` is the credential the chain last gave and `@refresh`
    # the one held, which an answer can replace, and the client grant holds
    # the client's pair instead. `@renewat` is when a token that stated its
    # life is refreshed again, in epoch seconds.
    @exchange = nil
    @stored = nil
    @refresh = nil
    @clientid = nil
    @clientsecret = nil
    @renewat = nil

    # The RESOLVED credential, held in FEATURE STATE and injected into each
    # request at the transport seam. prepare_auth reads it through
    # `credential`, so `sdk.prepare(...)` agrees with what goes on the wire,
    # and it is never written into the options: `options` returns what
    # the caller set.
    @cred = ""

    # The resolution and the refresh in flight, how many refreshes have
    # ended, and the last of them. A cached resolution stays in its slot.
    @resolving = nil
    @refreshing = nil
    @refreshed = 0
    @last = nil

    # The seconds a refresh has, nil where the timeout feature limits no call.
    @refreshlimit = nil

    # The root context, for registering what this feature resolves.
    @ctx = nil

    @statelock = Mutex.new
  end

  # Sync by feature contract: build the chain, never look anything up here.
  def init(ctx, options)
    @client = ctx.client
    @ctx = ctx
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true

    # What prepare_auth places: the config declares auth only where it places
    # a credential, and the client's set gives each scheme's kind and
    # placement, with auth on or off. A refreshed token goes to the scheme that
    # refreshes its token, else to the set's first that sends a credential.
    schemes = ProjectNameStruct.getprop(ProjectNameUtilities.declared_set(ctx), "scheme")
    @schemes = schemes.is_a?(Array) ? schemes.select { |s| s.is_a?(Hash) } : []
    @target = @schemes.find { |s| @name == s["feature"] } || @schemes.find { |s| "hmac" != s["kind"] }
    @lone = @schemes.length == 1
    @declared = ProjectNameUtilities.config_option(ctx, ProjectNameUtilities::OPTION["auth"]).is_a?(Hash)
    @basic = "basic" == ProjectNameStruct.getprop(@target, "kind")
    where = ProjectNameStruct.getpath(@target, "auth.in")
    @where = ["query", "cookie"].include?(where) ? where : "header"
    @credname = _str(ProjectNameStruct.getpath(@target, "auth.name"), "Authorization")
    prefix = ProjectNameStruct.getpath(@target, "auth.prefix")
    @prefix = prefix.is_a?(String) ? prefix : ""
    @tokenid = ProjectNameUtilities.slot_id(@target)

    return unless @active

    # The provider chain is asked for each credential by its option's id, or
    # for the one of a set of one scheme by the name the caller gives.
    named = _str(@options["name"], nil)
    name_of = ->(scheme, id) { @lone && !named.nil? && id == ProjectNameUtilities.slot_id(scheme) ? named : id }
    @secretname = @target.nil? || @tokenid.nil? ? (named || "") : name_of.(@target, @tokenid)
    # A refresh token is asked for by its record's id, else the credential's name.
    refreshid = @name == ProjectNameStruct.getprop(@target, "feature") ?
      ProjectNameStruct.getpath(@target, "slot.refresh") : nil
    @refreshname = !refreshid.is_a?(String) ? @secretname : (@lone && !named.nil? ? named : refreshid)
    @cache = @options["cache"] != false

    if ProjectNameUtilities.feature_option(ctx, "timeout", "active") == true
      ms = ProjectNameUtilities.feature_option(ctx, "timeout", "ms") || 30000
      @refreshlimit = [REFRESH_LIMIT, ms / 1000.0].max if 0 < ms
    end

    xopts = @options["exchange"]
    xopts = {} unless xopts.is_a?(Hash)

    # Exchange config, normalised once. A set with no scheme to place a
    # refreshed token refreshes none.
    if !@target.nil? && xopts["active"] == true
      statuses = xopts["statuses"].is_a?(Array) ?
        xopts["statuses"].select { |s| s.is_a?(Numeric) }.map(&:to_i) : []
      statuses = [401] if statuses.empty?
      @exchange = {
        "grant" => GRANT_CLIENT == xopts["grant"] ? GRANT_CLIENT : "refresh_token",
        "path" => _str(xopts["path"], "auth/token"),
        "url" => _str(xopts["url"], ""),
        "method" => _str(xopts["method"], "POST"),
        "request" => _str(xopts["request"], "refresh_token"),
        "response" => _str(xopts["response"], "access_token"),
        "scope" => xopts["scope"].is_a?(String) ? xopts["scope"] : "",
        "statuses" => statuses,
        "retries" => xopts["retries"].is_a?(Numeric) ? xopts["retries"].to_i : 1,
        "redirect" => "same-origin" == xopts["redirect"] ? "same-origin" : "refuse",
      }
    end

    # The explicit credentials, where set, are the first store in the chain.
    #
    # WHICH options those are depends on the exchange. Without one, each
    # record of the set is resolved as the transport sends it. With one, the
    # scheme that refreshes its token is asked for what refreshes it instead - a REFRESH
    # token, or the client grant's id and secret - and its credential option is
    # left alone to serve as the starting access token (see _hold).
    values = {}
    give = ->(name, value) {
      next unless value.is_a?(String) && !value.empty?
      _register(value)
      values[name] = value unless name.empty?
    }
    value = ->(id) { id.nil? ? nil : ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION[id]) }

    @schemes.each do |scheme|
      next if !@exchange.nil? && scheme.equal?(@target)
      ids = @name == scheme["feature"] ? [ProjectNameUtilities.slot_id(scheme)] :
        (scheme["slot"].is_a?(Hash) ? scheme["slot"].values : [])
      ids.each do |id|
        next unless id.is_a?(String) && !@names.key?(id)
        @names[id] = name_of.(scheme, id)
        give.(name_of.(scheme, id), value.(id))
        @sends << id if id == ProjectNameUtilities.slot_id(scheme)
      end
    end

    # The exchange reads the records of the scheme it refreshes for, where the
    # set has one, else the feature's own options.
    slot = _slot
    if !@exchange.nil? && GRANT_CLIENT == @exchange["grant"]
      @clientnames = [slot["id"] || CLIENT_ID, slot["secret"] || CLIENT_SECRET]
      give.(@clientnames[0], slot["id"].nil? ? xopts["clientid"] : value.(slot["id"]))
      give.(@clientnames[1], slot["secret"].nil? ? xopts["clientsecret"] : value.(slot["secret"]))
      @exchange["scope"] = value.(slot["scope"]).to_s unless slot["scope"].nil?
    elsif !@exchange.nil?
      give.(@refreshname, slot["refresh"].nil? ? xopts["refresh"] : value.(slot["refresh"]))
    end

    begin
      specs = []

      specs << GivenProvider.new(values) unless values.empty?

      providers = @options["providers"]
      specs.concat(providers) if providers.is_a?(Array)

      @sekreto = VoxgigSekreto::Sekreto.new(
        "providers" => specs,
        "plugins" => _plugins,
        "cache" => @cache,
        # A vault provider's own requests meet the GET-only guard too.
        "refuse" => ->(method, url) { ProjectNameUtilities.getonly_refusal(@ctx, url, method) },
      )
    rescue StandardError => e
      # A misconfigured chain must not degrade into unauthenticated
      # requests: remember the failure and let the transport gate below
      # refuse every send. (init cannot raise - the constructor would take
      # the whole client down for a fault the caller can only see at
      # request time anyway.)
      @initerr = e
      @sekreto = nil
    end

    # What prepare_auth and the signer read through held_option.
    @client.instance_variable_set(:@_secrets, self)

    # Wrap the transport UNCONDITIONALLY while active - including after an
    # init failure, which is exactly when the gate matters most. The
    # exchange additionally needs to SEE responses (a spent token is only
    # ever discovered from one), and this is the one place a response can
    # be seen and the request tried again.
    feature = self
    utility = ctx.utility
    inner = utility.fetcher

    utility.fetcher = ->(fctx, fullurl, fetchdef) {
      feature.transport(fctx, fullurl, fetchdef, inner)
    }
  end

  # The LIVE Sekreto instance, for callers who want arbitrary secrets or
  # redaction:
  #
  #   sdk.features.find { |f| f.get_name == "secrets" }.sekreto.get('db.password')
  #
  # Never a clone: sekreto holds provider state (caches, vault leases) that
  # has to stay live to be worth anything.
  def sekreto
    @sekreto
  end

  # What the chain resolved for a record, or the token the exchange holds
  # (empty when none) - the state the transport injects. Tests and callers
  # read it here rather than inferring it.
  def credential(id = nil)
    @statelock.synchronize { id.nil? || id == @tokenid ? @cred : @held[id] }
  end

  # transport wraps whatever transport was current at init.
  def transport(ctx, url, fetchdef, inner)
    return inner.call(ctx, url, fetchdef) unless ProjectNameUtilities.bare_of(ctx, url, fetchdef).nil?

    # A call that passes the client's one credential itself needs nothing
    # resolved or refreshed for it.
    transfer = ProjectNameUtilities.transfer_of(ctx, fetchdef)
    own = (transfer.is_a?(Hash) ? transfer["names"] : nil) || ProjectNameUtilities.own_names(ctx)
    owned = !@target.nil? && _owns(own, @target)
    if @initerr.nil? && @lone && owned
      ProjectNameUtilities.register_query(@ctx, url)
      return inner.call(ctx, url, fetchdef)
    end

    before = @schemes.reject { |scheme| _value(scheme).nil? }

    # Fail-closed, at the ONE seam every wire path crosses. Entity ops,
    # direct, graphql and the exchange retries all come through here, so
    # resolving HERE is what gives the raw paths - which run no feature
    # hooks at all - the same credential the entity pipeline gets. A
    # provider ERROR refuses the request with the provider's own message;
    # never an unauthenticated send.
    err = resolve
    return nil, err if err.is_a?(ProjectNameError)
    unless err.nil?
      return nil, ctx.make_error("secrets_provider", err.to_s)
    end

    _renew

    # Inject each resolved credential into THIS request, where prepare_auth
    # placed it, from the same options.auth.prefix so the two cannot drift.
    # With the feature active the chain is the authority: an uncached miss
    # after an earlier hit (a revoked secret) must stop transmitting the value
    # prepare_auth placed from this feature's own earlier credential.
    url, token = _place_all(ctx, own, before, url, fetchdef)
    ProjectNameUtilities.register_query(@ctx, url)

    # A refusal of the call's own credential is not one of an expired token.
    return inner.call(ctx, url, fetchdef) if @exchange.nil? || owned

    _with_refresh(ctx, url, fetchdef, token, inner)
  end

  # One resolution, shared by every concurrent caller. A settled HIT is
  # kept only when caching is on (`cache: false` means every request asks
  # the chain again); a FAILURE is never cached, so a transient vault
  # outage does not poison the client after the vault recovers.
  #
  # A MISS is not kept either, however caching is set. That rule is
  # sekreto's, not this feature's: `A miss is never cached: the next read
  # asks again`, in sekreto's own source. Keeping a settled miss here would
  # override that from the layer above, and a secret provisioned after
  # startup - a mounted file, a policy granted a minute late - would never
  # be picked up for the life of the client. `cache` is about caching a
  # HIT; it was never a promise to keep saying no.
  #
  # Answers the error rather than raising it: the caller is the transport
  # gate, whose contract is a [value, err] pair.
  def resolve
    return @initerr unless @initerr.nil?

    resolving = @statelock.synchronize { @resolving ||= Shared.new }
    resolving.run(method(:_resolve_once)) do |hit|
      @statelock.synchronize { @resolving = nil unless @cache && hit }
    end
    resolving.err
  end

  private

  # prepare_auth's decision: auth the config declares, not switched off by the caller.
  def _authon
    @declared && _option("auth.active") != false
  end

  # A client option, read from the table on the client's root context.
  def _option(id)
    ProjectNameUtilities.option(@ctx, ProjectNameUtilities::OPTION[id])
  end

  # Every value this feature resolves or refreshes is a secret the SDK handles,
  # and none arrives under an option key the intake registration saw.
  def _register(value)
    ctx = @ctx
    return if ctx.nil? || ctx.utility.nil? || !ctx.utility.respond_to?(:clean_add)
    add = ctx.utility.clean_add
    add.call(ctx, value) if add.respond_to?(:call)
  end

  # Resolve once, answering whether a credential came out of it. That
  # boolean is the whole of what resolve needs to tell a cacheable HIT from
  # a miss it must not keep.
  def _resolve_once
    return false if @sekreto.nil? || !_authon

    # Miss-vs-error: `try` answers nil for "no store has it" and RAISES for
    # "a store could not answer" - only the miss falls through. A credential
    # each scheme sends decides the hit.
    hit = true
    @names.each do |id, name|
      found = _secret(name)
      @statelock.synchronize { @held[id] = found }
      hit = false if @sends.include?(id) && found.nil?
    end

    # The client-credentials grant asks the chain for the client's pair.
    if !@exchange.nil? && GRANT_CLIENT == @exchange["grant"]
      clientid = _secret(@clientnames[0])
      clientsecret = _secret(@clientnames[1])
      @statelock.synchronize { @clientid, @clientsecret = clientid, clientsecret }
      return _hold && hit
    end

    if @exchange.nil?
      # An UNCACHED miss after an earlier hit is a revocation: the chain
      # now says no provider has the secret, so the resolved value must not
      # keep going out on the wire. (An explicit credential OPTION is never
      # lost here - it seats FIRST in the chain, so the chain HITS while one
      # is set and the miss branch is unreachable.)
      _setcred(@tokenid.nil? ? nil : @statelock.synchronize { @held[@tokenid] })
      return hit
    end

    found = _secret(@refreshname)
    found = _secret(@secretname) if found.nil? && !@secretname.empty? && @secretname != @refreshname

    # Exchanging: what the chain resolved is the REFRESH token. A miss is not
    # fatal here - the credential the caller set may already be a usable
    # access token, and the API is what gets to say whether it does. A chain
    # that answers as before leaves the token an exchange gave in place of it.
    @statelock.synchronize { @stored = @refresh = found if found != @stored }

    _hold && hit
  end

  def _secret(name)
    found = @sekreto.try(name)
    found = nil unless found.is_a?(String)
    _register(found)
    found
  end

  def _hold
    # A starting access token the caller supplied is spent first: if it is
    # stale the API answers with an expiry status and the wrapper refreshes
    # it, which is the same path expiry takes anyway.
    starting = @tokenid.nil? ? nil : _option(@tokenid)
    held, seen = @statelock.synchronize do
      @cred = starting if @cred.empty? && starting.is_a?(String)
      [!@cred.empty?, @refreshed]
    end

    _refresh_now(seen) unless held

    true
  end

  # A token past the life its refresh stated is replaced before it is
  # sent. A failed refresh leaves it held for the API to judge, as a failed
  # refresh on a refusal does.
  def _renew
    expired, seen = @statelock.synchronize do
      [!@renewat.nil? && Time.now.to_f >= @renewat, @refreshed]
    end
    return unless expired

    begin
      _refresh_now(seen)
    rescue StandardError
      nil
    end
  end

  # Refresh the token and try the request again when the API says the current one
  # is spent.
  #
  # The retry places the credential again, because the request carries the
  # token that just failed: `used`, which another request's refresh may have
  # replaced since it was placed.
  def _with_refresh(ctx, url, fetchdef, used, inner)
    # A refusal of an unauthenticated request is not an expired token, and
    # retrying would transmit the credential that auth off withholds.
    return inner.call(ctx, url, fetchdef) unless _authon

    max = @exchange["retries"]
    attempt = 0

    loop do
      res, err = inner.call(ctx, url, fetchdef)

      return res, err if !err.nil? || attempt >= max || !_spent(res)

      # Another request may have refreshed a token while this one was in
      # flight. Concurrent expiries share the in-flight refresh, but
      # STAGGERED ones do not - so use what is current before refreshing: a
      # second exchange for a token that is already fresh is wasted, and on
      # a provider that invalidates the previous credential on issuance it
      # breaks the first request's own retry.
      current, seen = @statelock.synchronize { [@cred, @refreshed] }

      if !current.empty? && current != used
        token = current
      else
        begin
          token = _refresh_now(seen)
        rescue StandardError
          # The refresh failed: answer with the API's own refusal rather
          # than this one. The caller asked for data, and the 401 is the
          # more useful of the two - the exchange error is a symptom.
          return res, err
        end
      end

      ProjectNameUtilities.cancel_body(res)
      # The token is renewed for the calls after this one even where its stream is spent.
      resent = ProjectNameUtilities.resend_body(fetchdef)
      if resent["spent"]
        return nil, ProjectNameUtilities.body_spent(ctx, res, nil, "repeated with the new token")
      end
      fetchdef = fetchdef.merge("body" => resent["body"]) unless resent["body"].nil?
      url = _inject(url, fetchdef, token)
      used = token

      attempt += 1
    end
  end

  def _spent(res)
    return false unless res.is_a?(Hash)
    status = res["status"]
    return false unless status.is_a?(Numeric)
    @exchange["statuses"].include?(status.to_i)
  end

  # Refresh an access token by the exchange's grant, one refresh at a time.
  # `seen` is how many had ended when the caller found that it needed a token:
  # it takes the result of the refresh in flight, or of the last where one has
  # ended since.
  def _refresh_now(seen)
    # TEST MODE REFRESHES NOTHING.
    #
    # The test feature replaces the transport so that no request leaves the
    # process; an exchange here would be the one HTTP call it could not
    # stop, and it would need a live token endpoint for a suite whose whole
    # point is not needing one. A deterministic, obviously-fake token
    # instead - the same answer make_options gives a required server
    # variable, for the same reason.
    if @client.mode != "live"
      token = "test-" + @exchange["response"]
      _setcred(token)
      return token
    end

    refreshing = @statelock.synchronize do
      next @last if @refreshing.nil? && seen != @refreshed
      @refreshing ||= Shared.new
    end
    # The timeout feature interrupts a call's thread, and an endpoint that has
    # taken a refresh token gives the next one only in the answer that call
    # would not read: there the refresh has a thread of its own.
    if @refreshlimit.nil?
      refreshing.run(method(:_refresh_once)) { |fresh| _refreshed(refreshing, fresh) }
    else
      refreshing.run_apart(method(:_refresh_limited)) { |fresh| _refreshed(refreshing, fresh) }
    end

    raise refreshing.err unless refreshing.err.nil?
    refreshing.value[0]
  end

  def _refreshed(refreshing, fresh)
    @statelock.synchronize do
      @refreshing, @last = nil, refreshing
      @refreshed += 1
      unless fresh.nil?
        @cred, @renewat, sent, reissued = fresh
        @refresh = reissued if !reissued.nil? && sent == @refresh
      end
    end
  end

  # A supplied fetch may never answer, and every later call waits for this one.
  def _refresh_limited
    Timeout.timeout(@refreshlimit, nil, format("no answer in %g seconds", @refreshlimit)) { _refresh_once }
  rescue Timeout::Error => e
    raise VoxgigSekreto::SekretoError, "secrets: token exchange failed: #{e.message}"
  end

  # The exchange: the token, when to renew it, the refresh token sent, and the
  # one the answer gives in its place.
  def _refresh_once
    x = @exchange
    client = GRANT_CLIENT == x["grant"]
    refresh, clientid, clientsecret = @statelock.synchronize { [@refresh, @clientid, @clientsecret] }

    # Each named by the option the caller sets it with.
    slot = _slot
    path = ->(id, key) {
      entry = id.nil? ? nil : ProjectNameUtilities::OPTION[id]
      entry.nil? ? ProjectNameUtilities.feature_path("secrets", key) : entry["path"]
    }
    if client
      [[clientid, @clientnames[0], path.(slot["id"], "exchange.clientid")],
       [clientsecret, @clientnames[1], path.(slot["secret"], "exchange.clientsecret")]]
        .each do |value, name, at|
          next unless value.nil? || value.empty?
          raise VoxgigSekreto::SekretoError,
            "secrets: no client credentials: the provider chain has no '#{name}', and #{at} is unset"
        end
    elsif refresh.nil? || refresh.empty?
      raise VoxgigSekreto::SekretoError,
        "secrets: no refresh token: the provider chain has no '#{@refreshname}" +
        (!@secretname.empty? && @secretname != @refreshname ? "' or '#{@secretname}" : "") +
        "', and #{path.(slot["refresh"], "exchange.refresh")} is unset"
    end

    # Without exchange.url the token endpoint is RELATIVE to the base, which
    # already carries whatever account or tenant segment the server URL declares.
    base = _option("base")
    base = "" unless base.is_a?(String)
    url = x["url"].empty? ? base.sub(%r{/+\z}, "") + "/" + x["path"].sub(%r{\A/+}, "") : x["url"]

    # The SDK's own transport, beneath every feature's wrapper: it holds the
    # test feature's block and the GET-only guard, and the wrapped one would
    # recurse on the first expiry.
    fetch = ->(at, fd) { ProjectNameUtilities::Fetcher.call(@ctx, at, fd) }

    # The body is MARSHALLED, never concatenated: a refresh token (or a
    # configured request-field name) carrying a quote, backslash or newline
    # must arrive as that literal value, not as malformed JSON.
    fetchdef = {
      "method" => x["method"],
      "headers" => client ? {
        "content-type" => "application/x-www-form-urlencoded",
        "authorization" => "Basic " + _clientpair(clientid, clientsecret),
      } : { "content-type" => "application/json" },
      "body" => client ? _grantbody : JSON.generate({ x["request"] => refresh }),
      # Never followed by the client: a redirect would carry the refresh token on.
      "redirect" => "manual",
      # Its own bound, in milliseconds: the timeout feature's wrapper is above.
      "timeout" => 30_000,
    }

    res, err = fetch.call(url, fetchdef)

    # By option alone, and only while the exchange stays on its own origin.
    at = url
    hops = 0
    while err.nil? && "same-origin" == x["redirect"] && hops < REDIRECT_MAX
      nxt = ProjectNameSecretsFeature.moved(url, at, res)
      break if nxt.nil?
      at = nxt
      hops += 1
      ProjectNameUtilities.cancel_body(res)
      res, err = fetch.call(at, fetchdef)
    end

    ProjectNameUtilities.cancel_body(res) unless err.nil?
    raise err if err.is_a?(ProjectNameError)
    unless err.nil?
      raise VoxgigSekreto::SekretoError,
        "secrets: token exchange failed: #{err} from #{url}"
    end

    status = res.is_a?(Hash) ? res["status"].to_i : 0

    if 200 > status || 300 <= status
      ProjectNameUtilities.cancel_body(res)
      raise VoxgigSekreto::SekretoError,
        "secrets: token exchange failed: #{status} from #{url}"
    end

    jf = res["json"]
    body = jf.is_a?(Proc) ? jf.call : res["body"]
    if body.is_a?(String)
      begin
        body = JSON.parse(ProjectNameUtilities.json_text(body))
      rescue StandardError
        body = nil
      end
    end

    token = body.is_a?(Hash) ? body[x["response"]] : nil

    ProjectNameUtilities.cancel_body(res) unless jf.is_a?(Proc)

    unless token.is_a?(String) && !token.empty?
      raise VoxgigSekreto::SekretoError,
        "secrets: token exchange returned no '#{x['response']}' field from #{url}"
    end

    _register(token)

    # The endpoint may refuse the token sent from now on, or revoke both.
    reissued = client ? nil : ProjectNameSecretsFeature.reissued(x, body)
    _register(reissued)

    [token, ProjectNameSecretsFeature.expiry(body["expires_in"]), refresh, reissued]
  end

  # RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
  def _clientpair(clientid, clientsecret)
    pair = [ProjectNameSecretsFeature.form_part(clientid) + ":" +
      ProjectNameSecretsFeature.form_part(clientsecret)].pack("m0")
    _register(pair)
    pair
  end

  def _grantbody
    scope = @exchange["scope"]
    "grant_type=" + GRANT_CLIENT +
      (scope.empty? ? "" : "&scope=" + ProjectNameSecretsFeature.form_part(scope))
  end

  # An empty value RETRACTS: the transport then takes back what prepare_auth
  # placed from the one before it.
  def _setcred(value)
    value = "" unless value.is_a?(String)
    @statelock.synchronize { @cred = value }
  end

  # The records of the scheme this feature refreshes a token for; none otherwise.
  def _slot
    slot = @name == ProjectNameStruct.getprop(@target, "feature") ? @target["slot"] : nil
    slot.is_a?(Hash) ? slot : {}
  end

  # Whether a call passes a scheme's credential itself.
  def _owns(own, scheme)
    (ProjectNameUtilities.scheme_names(@ctx, [scheme], @lone) & own).any?
  end

  # What a scheme's credential is formed from: the token for the scheme that
  # refreshes its token, else the first that sends a credential, and each other scheme's
  # own record.
  def _value(scheme)
    return nil if !_authon || "hmac" == scheme["kind"]
    value = scheme.equal?(@target) ? credential :
      ProjectNameUtilities.held_option(@ctx, ProjectNameUtilities.slot_id(scheme))
    value.is_a?(String) && !value.empty? ? value : nil
  end

  # Each credential of the set where prepare_auth places it, over what the
  # caller set under a scheme's name and beside what the call passes. The hmac
  # feature writes a signature after this. Answers the URL and the target's
  # token: each value is read once, as a refresh can replace it meanwhile.
  def _place_all(ctx, own, before, url, fetchdef)
    signing = ProjectNameUtilities.feature_option(@ctx, "hmac", "active") == true
    schemes = @schemes.reject { |scheme| ("hmac" == scheme["kind"] && signing) || _owns(own, scheme) }
    values = schemes.to_h { |scheme| [scheme, _value(scheme)] }
    lacking = schemes.select { |scheme| values[scheme].nil? }
    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : nil

    url = _retract(ctx, url, headers, lacking & before)
    if lacking.length < schemes.length
      ProjectNameUtilities.drop_caller(@ctx, headers, own, lacking).each do |name|
        url = ProjectNameSecretsFeature.requery(url, name, nil)
      end
    end
    (schemes - lacking).each do |scheme|
      value = values[scheme]
      url = scheme.equal?(@target) ? _inject(url, fetchdef, value) : _inject_scheme(url, fetchdef, scheme, value)
    end
    [url, values[@target]]
  end

  # Takes back what prepare_auth placed from a value the chain no longer has,
  # and what the caller set that gave way to it goes out again.
  def _retract(ctx, url, headers, schemes)
    return url if schemes.empty? || !headers.is_a?(Hash)
    util = ProjectNameUtilities
    requery = ProjectNameSecretsFeature.method(:requery)
    util.take_out(headers, util.scheme_names(@ctx, schemes, @lone)).each { |name| url = requery.call(url, name, nil) }

    back = util.credential_names(@ctx, util.config_sets(@ctx).first(1)) - util.names_in(headers, nil, url)
    given = ctx.utility.prepare_headers.call(ctx)
    given.each { |name, val| headers[name] = val if back.include?(util.placed("header", name)) }
    cookies = util.sent_cookies(given, []).select { |cookie| back.include?(util.cookie_names([cookie])[0]) }
    util.set_cookies(headers, util.sent_cookies(headers, []) + cookies) unless cookies.empty?
    ctx.utility.prepare_query.call(ctx).each do |name, val|
      url = requery.call(url, name, ProjectNameStruct.stringify(val)) if back.include?(util.placed("query", name))
    end
    url
  end

  # Rebuild the credential from the token where prepare_auth places it, and
  # exactly as it builds it: a header, the query of the URL it returns, or
  # the cookie. A set of one scheme takes the client's auth.name and
  # auth.prefix, another its scheme's own.
  def _inject(url, fetchdef, token)
    name = _str(@lone ? _option("auth.name") : nil, @credname)
    prefix = @lone ? _option("auth.prefix") : @prefix
    _put(url, fetchdef, @where, name, prefix, @basic ? _pair(token) : token)
  end

  # Another scheme of a set of several, from its own records.
  def _inject_scheme(url, fetchdef, scheme, value)
    auth = scheme["auth"].is_a?(Hash) ? scheme["auth"] : {}
    where = ["query", "cookie"].include?(auth["in"]) ? auth["in"] : "header"
    if "basic" == scheme["kind"]
      value = _basic_pair(value, ProjectNameUtilities.held_option(@ctx, ProjectNameStruct.getpath(scheme, "slot.pass")))
    end
    _put(url, fetchdef, where, _str(auth["name"], "Authorization"), auth["prefix"], value)
  end

  # Sets a credential under a name.
  def _put(url, fetchdef, where, name, prefix, value)
    return ProjectNameSecretsFeature.requery(url, name, value) if "query" == where

    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : nil
    return url unless headers.is_a?(Hash)

    if "cookie" == where
      kept = ProjectNameUtilities.sent_cookies(headers, [name])
      ProjectNameUtilities.set_cookies(headers, kept << "#{name}=#{value}")
      return url
    end

    prefix = "" unless prefix.is_a?(String)

    # The header prepare_auth writes: its name lower-cased. An empty prefix
    # (raw apiKey credential) must not add a leading space.
    ProjectNameUtilities.drop_headers(headers, [name.downcase])
    headers[name.downcase] = prefix.empty? ? value : "#{prefix} #{value}"
    url
  end

  # Under Basic the token is the user half: prepare_auth's pair.
  def _pair(token)
    _basic_pair(token, ProjectNameUtilities.held_option(@ctx, ProjectNameStruct.getpath(@target, "slot.pass")))
  end

  def _basic_pair(user, pass)
    pair = ["#{user}:#{pass.is_a?(String) ? pass : ""}"].pack("m0")
    _register(pair)
    pair
  end

  # The plugin DEFINITIONS the model selected for this feature, emitted by
  # config generically from the catalogue's active `plugin.def` entries.
  # Upstream sekreto's contract since the registry was retired: a kind not
  # passed in `plugins` is unknown to this Sekreto, so the model's choice of
  # plugin groups IS the SDK's provider vocabulary.
  #
  # Read LAZILY, here rather than at file scope: config.rb requires
  # features.rb, so a top-level reference would close a require cycle.
  def _plugins
    return [] unless Object.const_defined?(:ProjectNameConfig)
    config = Object.const_get(:ProjectNameConfig)
    return [] unless config.const_defined?(:FEATURE_PLUGINS)
    plugs = config.const_get(:FEATURE_PLUGINS)[@name]
    plugs.is_a?(Array) ? plugs : []
  end

  def _str(value, dflt)
    value.is_a?(String) && !value.empty? ? value : dflt
  end
end
