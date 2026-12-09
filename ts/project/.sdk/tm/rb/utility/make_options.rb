# ProjectName SDK utility: make_options
require_relative 'struct/voxgig_struct'
require_relative '../schema'
require_relative 'clean'
module ProjectNameUtilities
  # The secrets feature supplies the credential at the transport, after the
  # construction check and the auth step.
  # @param options [Hash]
  # @return [Boolean]
  def self.secrets_active?(options)
    ProjectNameStruct.getpath(options, "feature.secrets.active") == true
  end

  # The model's options for a feature sit beneath the caller's, key by key: a
  # key the caller sets replaces the default whole, so a list is never merged.
  # @param cfgfeature [Hash, nil]
  # @param feature [Hash, nil]
  # @return [Hash, nil]
  def self.feature_defaults(cfgfeature, feature)
    return nil unless feature.nil? || feature.is_a?(Hash)
    out = (feature || {}).dup
    (cfgfeature.is_a?(Hash) ? cfgfeature : {}).each do |name, fdef|
      dflt = fdef.is_a?(Hash) ? fdef["options"] : nil
      given = out[name]
      next unless dflt.is_a?(Hash)
      next if given.nil? && dflt["active"] != true
      next unless given.nil? || given.is_a?(Hash)
      out[name] = ProjectNameStruct.clone(dflt).merge(given || {})
    end
    out
  end

  # The caller's scheme, else the named server's, else the default server's
  # where the caller gave no base, else the primary.
  # @param ctx [ProjectNameContext]
  # @param cleanctx [ProjectNameContext, #cleancfg]
  # @param config [Hash]
  # @param given [Hash]
  # @param sdkname [String]
  # @return [Hash, nil]
  def self.auth_scheme(ctx, cleanctx, config, given, sdkname)
    schemes = config["schemes"].is_a?(Array) ? config["schemes"].select { |s| s.is_a?(Hash) } : []
    return nil if (given.key?("auth") && given["auth"].nil?) || schemes.empty?

    servers = config["servers"].is_a?(Array) ? config["servers"].select { |s| s.is_a?(Hash) } : []
    server = if given["server"].is_a?(String)
      servers.find { |s| given["server"] == s["name"] }
    elsif !given["base"].is_a?(String) || given["base"].empty?
      servers[0]
    end
    asked = ProjectNameStruct.getpath(given, "auth.scheme")
    name = asked.is_a?(String) && !asked.empty? ? asked : (server || {})["scheme"]
    return schemes[0] if name.nil? || name == ""

    # A declared name, else a kind exactly one scheme has.
    kinded = schemes.select { |s| name == s["kind"] }
    found = schemes.find { |s| name == s["name"] } || (kinded.length == 1 ? kinded[0] : nil)
    names = schemes.map { |s| s["name"] }.reject { |n| n == "" }
    if found.nil? && 1 < kinded.length
      raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_ambiguous",
        "#{sdkname}: the API declares #{kinded.length} '#{name}' schemes: name one of " +
        kinded.map { |s| s["name"] }.join(", "))), cause: nil
    end
    if found.nil?
      raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_unknown",
        "#{sdkname}: no auth scheme is named '#{name}': the API declares " +
        (names.empty? ? "none" : names.join(", ")))), cause: nil
    end

    # prepare_auth places a credential where the primary scheme does, and nowhere else.
    where = ->(auth) { (auth.is_a?(Hash) && auth["in"].is_a?(String) && !auth["in"].empty?) ? auth["in"] : "header" }
    cfgauth = ProjectNameStruct.getpath(config, "options.auth")
    if found["kind"] != "hmac" && where.(found["auth"]) != where.(cfgauth)
      raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_placement",
        "#{sdkname}: the auth scheme '#{name}' sends its credential in the " \
        "#{where.(found["auth"])}, and this client places one in the #{where.(cfgauth)}")), cause: nil
    end

    found
  end

  # The spec less the optional entries the options leave out, one per set:
  # validating their alternatives is the bulk of a client's construction.
  GIVEN_OPTSPEC = {}
  GIVEN_OPTSPEC_LOCK = Mutex.new

  def self.given_optspec(optspec, opts)
    top = unused_optional(optspec, opts)
    named = unused_optional(ProjectNameStruct.getprop(optspec, "feature"),
                            ProjectNameStruct.getprop(opts, "feature"))
    return optspec if top.empty? && named.empty?

    GIVEN_OPTSPEC_LOCK.synchronize do
      GIVEN_OPTSPEC[[top, named]] ||= begin
        spec = ProjectNameStruct.clone(optspec)
        top.each { |name| ProjectNameStruct.delprop(spec, name) }
        feature = ProjectNameStruct.getprop(spec, "feature")
        named.each { |name| ProjectNameStruct.delprop(feature, name) }
        spec.freeze
      end
    end
  end

  # An absent value gives no keys. A map spec left with no named key validates
  # as open, unless its `$CHILD` names every given key anyway.
  def self.unused_optional(spec, given)
    given = {} if given.nil?
    return [] unless ProjectNameStruct.ismap(spec) && ProjectNameStruct.ismap(given)

    names = ProjectNameStruct.keysof(given)
    keys = ProjectNameStruct.keysof(spec)
    drop = keys.select do |key|
      !key.include?("$") && !names.include?(key) &&
        optional_entry?(ProjectNameStruct.getprop(spec, key))
    end
    named = keys.any? { |key| !key.include?("$") && !drop.include?(key) }
    named || ProjectNameStruct.haskey(spec, "`$CHILD`") ? drop : []
  end

  # [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
  def self.optional_entry?(spec)
    count = ProjectNameStruct.getelem(spec, 1)
    least = ProjectNameStruct.getprop(count, "min")
    ProjectNameStruct.islist(spec) && ProjectNameStruct.getelem(spec, 0) == "`$NOF`" &&
      ProjectNameStruct.getelem(spec, -1) == "`$NIL`" && ProjectNameStruct.ismap(count) &&
      ProjectNameStruct.keysof(count).length == 1 && least.is_a?(Numeric) && least == 1
  end

  # @param ctx [ProjectNameContext]
  # @return [Hash]
  MakeOptions = ->(ctx) {
    options = ctx.options || {}
    options = {} unless options.is_a?(Hash)

    # Merge custom utility overrides.
    #
    # A key naming a real utility member REPLACES it; anything else is
    # attached as a custom extra. This mirrors ts, where the utility is an
    # open object and one setprop does both.
    #
    # Without the replace half this was a no-op: every entry went to
    # `utility.custom`, which nothing reads, so a caller passing
    # `"utility" => {"fetcher" => my_transport}` - the documented way to
    # script the transport, and the seam the shared feature corpus runs on -
    # was silently ignored while ts and js honoured it.
    #
    # Option keys are camelCase, as ts spells them; members here are
    # snake_case. Converting rather than listing keeps the mapping to one
    # rule, so a utility added later is overridable without touching this.
    custom_utils = ProjectNameStruct.getprop(options, "utility")
    if custom_utils.is_a?(Hash) && ctx.utility
      utility = ctx.utility
      custom_utils.each do |k, v|
        # Public utility names are camelCase and carry no underscore, so an
        # underscore means the caller named something of their own - possibly
        # the INTERNAL spelling of a real member. `make_error` must stay an
        # extension in `custom`; replacing the pipeline function with it (ts,
        # js and go all keep it) would break the error path on the next
        # request, silently.
        public_name = !k.to_s.include?("_")
        member = k.to_s.gsub(/([A-Z])/) { "_#{$1.downcase}" }
        setter = "#{member}="
        if public_name && member != "custom" && utility.respond_to?(setter)
          utility.public_send(setter, v)
        else
          utility.custom[k] = v
        end
      end
    end

    # `auth: nil` is the documented way to disable auth outright, and
    # prepare_auth honours it before it ever reads the apikey. It cannot
    # survive validate: depending on the struct port a stored null is either
    # REPLACED by the optspec default - transmitting the credential the
    # caller withheld - or REJECTED outright. Withhold the key for validate,
    # then put the nil back. Same fix as ts/js/go make_options.
    #
    # Suppliedness cannot be recovered after validate, hence here, and it
    # must tell an ABSENT auth from a present nil: only the latter is a
    # suppression.
    authsuppressed = options.is_a?(Hash) && options.key?('auth') && options['auth'].nil?

    opts = ProjectNameStruct.clone(options)
    opts = {} unless opts.is_a?(Hash)

    opts.delete('auth') if authsuppressed

    config = ctx.config || {}
    cfgopts = config["options"].is_a?(Hash) ? config["options"] : {}

    # The secret registry exists BEFORE validation, fed from the raw input, so
    # the constructor's own rejection of a mistyped credential is clean too.
    cfgclean = cfgopts["clean"].is_a?(Hash) ? ProjectNameStruct.clone(cfgopts["clean"]) : nil
    cleancfg = CleanSupport.make_config(ProjectNameStruct.merge(
      [{}, ProjectNameSchema::OPTSPEC["clean"], cfgclean, opts["clean"]].select { |c| c.is_a?(Hash) }))
    cleanctx = { "cleancfg" => cleancfg }
    CleanSupport.add_options(cleanctx, opts.reject { |k, _| k == "clean" })
    [cfgopts, opts].each do |block|
      CleanSupport.splitvalues(ProjectNameStruct.getpath(block, "clean.values")).each do |raw|
        CleanSupport.add(cleanctx, raw)
      end
    end

    # Feature add-order. options["feature"] may be given as an ordered ARRAY of
    # { "name" => ..., "active" => ..., ... } entries (the array position IS the
    # order in which features are added), or as a { "name" => {opts} } map.
    # Normalize an array to a map (so merge/validate/init are unchanged) and
    # remember the explicit order; a map defaults to test-first so the `test`
    # mock transport is installed as the base of the transport wrapper chain.
    featureorder = []
    if opts["feature"].is_a?(Array)
      fmap = {}
      opts["feature"].each do |entry|
        next unless entry.is_a?(Hash)
        name = entry["name"]
        next if name.nil?
        fopts = entry.reject { |k, _| k == "name" }
        fmap[name] = fopts
        featureorder << name
      end
      opts["feature"] = fmap
    end

    fdefaults = ProjectNameUtilities.feature_defaults(config["feature"], opts["feature"])
    opts["feature"] = fdefaults unless fdefaults.nil?

    sdkname = ProjectNameStruct.getpath(config, "main.name")
    sdkname = "SDK" unless sdkname.is_a?(String) && !sdkname.empty?
    given = options.is_a?(Hash) ? options : {}

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = ProjectNameUtilities.auth_scheme(ctx, cleanctx, config, given, sdkname)
    cfgopts = { **cfgopts, "auth" => scheme["auth"] } if scheme.is_a?(Hash) && scheme["auth"].is_a?(Hash)

    # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    #
    # `ProjectNameSchema::OPTSPEC` is built from the model:
    # `main.kit.optspec` for the standard options, plus one entry per
    # feature this target carries, taken from that feature's own
    # `config.options` / `config.optspec`. Editing this file to add an
    # option would put it back where it was — one of twenty
    # hand-maintained copies of a schema nothing cross-checked — so add
    # it to the model instead and every ported target validates it.
    #
    # NOT MUTATED. It is a frozen module constant shared by every client
    # this process constructs; anything defaulted below is applied to the
    # RESULT, never to the spec.
    optspec = ProjectNameSchema::OPTSPEC

    sys_fetch = ProjectNameStruct.getpath(opts, "system.fetch")

    # Clone the config side before merging: `config` is a process-wide
    # singleton (see Config.shared_config), and merge would otherwise use its
    # nested hashes as merge TARGETS — one instance's options (server,
    # headers, ...) would contaminate every instance constructed after it.
    merged = ProjectNameStruct.merge([{}, ProjectNameStruct.clone(cfgopts), opts])
    begin
      validated = ProjectNameStruct.validate(merged, ProjectNameUtilities.given_optspec(optspec, merged))
    rescue StandardError => e
      # Not a cause: the raw error would print beneath the cleaned one.
      raise CleanSupport.clean(cleanctx, e), cause: nil
    end
    opts = validated.is_a?(Hash) ? validated : {}

    # Restore the suppression the optspec default would otherwise erase.
    opts['auth'] = nil if authsuppressed

    # Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    # Every placeholder must resolve to a non-empty value: from
    # options["server"] (user), else the config default. A placeholder that
    # resolves to "" is a construction ERROR in live mode — the URL cannot
    # work — but in test mode substitutes the deterministic value
    # "test-<name>" so offline tests need no configuration.
    testmode = ProjectNameStruct.getpath(opts, "test.active") == true ||
      ProjectNameStruct.getpath(opts, "feature.test.active") == true
    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    server = opts["server"]
    if given["server"].is_a?(String)
      servers = config["servers"].is_a?(Array) ? config["servers"].select { |s| s.is_a?(Hash) } : []
      named = servers.find { |s| given["server"] == s["name"] }
      if named.nil?
        names = servers.map { |s| s["name"].to_s }
        raise CleanSupport.clean(cleanctx, ctx.make_error("server_unknown",
          "#{sdkname}: no server is named '#{given["server"]}': the API declares " +
          (names.empty? ? "none" : names.join(", ")))), cause: nil
      end
      opts["base"] = named["url"] unless given["base"].is_a?(String) && !given["base"].empty?
      server = named["variables"]
    end

    base = opts["base"]
    if base.is_a?(String) && base.include?("{")
      server = {} unless server.is_a?(Hash)
      opts["base"] = base.gsub(/\{([A-Za-z0-9_]+)\}/) do
        name = Regexp.last_match(1)
        val = server[name]
        val = "" unless val.is_a?(String)
        if val.empty?
          if testmode
            "test-#{name}"
          else
            raise ArgumentError,
              "#{sdkname}: the server variable '#{name}' is required: " \
              "the API base URL is '#{base}' — pass " \
              "{ \"server\" => { \"#{name}\" => \"...\" } } in the SDK options"
          end
        else
          val
        end
      end
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    generated = config["feature"].is_a?(Hash) ? config["feature"].keys.map(&:to_s).sort : []
    extended = (opts["extend"].is_a?(Array) ? opts["extend"] : [])
      .select { |f| f.respond_to?(:get_name) }.map(&:get_name)
    fmap = opts["feature"].is_a?(Hash) ? opts["feature"] : {}
    unknown = fmap.keys.map(&:to_s).sort.find do |fname|
      fopts = fmap[fname]
      fopts.is_a?(Hash) && fopts["active"] == true &&
        !generated.include?(fname) && !extended.include?(fname)
    end
    unless unknown.nil?
      raise CleanSupport.clean(cleanctx, ctx.make_error("feature_unknown",
        "#{sdkname}: no feature is named '#{unknown}': the SDK generates " +
        (generated.empty? ? "none" : generated.join(", ")))), cause: nil
    end

    # Refused without the credential the scheme needs, unless auth is off,
    # the client is in test mode, or the secrets feature supplies it later.
    credential = config["credential"].is_a?(Array) ? config["credential"] : []
    credential = scheme["credential"] if scheme.is_a?(Hash) && scheme["credential"].is_a?(Array)
    missing = credential.reject { |name| opts[name].is_a?(String) && !opts[name].empty? }
    if !missing.empty? && !authsuppressed && !testmode && !secrets_active?(opts)
      raise CleanSupport.clean(cleanctx, ctx.make_error("auth_required",
        "#{sdkname}: the API requires a credential: set the #{missing.join(" and ")} " \
        "option#{1 < missing.length ? "s" : ""}, or, for a client that calls only endpoints " \
        "needing no credential, pass \"auth\" => nil")), cause: nil
    end

    if !scheme.nil? && !authsuppressed
      opts["auth"]["scheme"] = scheme["name"] if opts["auth"].is_a?(Hash)
      if scheme["kind"] == "hmac" && !testmode &&
          ProjectNameStruct.getpath(opts, "feature.hmac.active") != true
        which = generated.include?("hmac") ? "is not active: set feature.hmac.active, or" :
          "is not in this SDK:"
        raise CleanSupport.clean(cleanctx, ctx.make_error("hmac_inactive",
          "#{sdkname}: the auth scheme '#{scheme["name"]}' signs every request, and the hmac " \
          "feature that signs #{which} choose another scheme with auth.scheme")), cause: nil
      end
    end

    if sys_fetch
      opts["system"] = {} unless opts["system"].is_a?(Hash)
      opts["system"]["fetch"] = sys_fetch
    end

    # Resolve the feature add-order: an explicit array order (above) wins, and
    # the names it leaves out follow it test-first, then sorted, so the outcome
    # is deterministic and `test` is the base transport of a map.
    begin
      fmap = opts["feature"]
      names = fmap.is_a?(Hash) ?
        fmap.keys.select { |k| k.is_a?(String) && !featureorder.include?(k) }.sort : []
      if names.include?("test")
        rest = ["test"] + names.reject { |n| n == "test" }
      else
        rest = names
      end
      # Station special case, mirroring test's: its transport wrap must
      # sit immediately outside the base transport (inside every other
      # transport wrap), so map-form activation hoists it to just after
      # test - or first, when no test entry exists. Without this the
      # sorted default would init station last and wrap OUTSIDE the
      # recording features, turning its wire-truth events into fiction.
      si = rest.index("station")
      unless si.nil?
        rest.delete_at(si)
        ti = rest.index("test")
        rest.insert(ti.nil? ? 0 : ti + 1, "station")
      end
      featureorder += rest
    end

    # Again over the merged result: the config's own defaults can carry one.
    CleanSupport.add_options(cleanctx, opts.reject { |k, _| k == "clean" })

    opts["__derived__"] = {
      "featureorder" => featureorder, "testmode" => testmode,
      "scheme" => scheme.nil? || authsuppressed ? nil : ProjectNameStruct.clone(scheme),
    }

    # Beside the options, not in them: options_map hands them to callers.
    ctx.cleancfg = cleancfg

    opts
  }
end
