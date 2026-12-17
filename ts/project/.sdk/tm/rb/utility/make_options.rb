# ProjectName SDK utility: make_options
require_relative 'struct/voxgig_struct'
require_relative '../schema'
require_relative 'clean'
require_relative 'option'
module ProjectNameUtilities
  CLEAN_SETTINGS = %w[active keys values mask hint min].freeze

  # The auth options a scheme sets, by the key after `auth.` in each option's id.
  SCHEME_AUTH = %w[prefix basic in name].freeze

  # A credential is one by its record, wherever the model moves it.
  SECRET_OPTIONS = OPTION_ENTRIES.select { |entry| entry["active"] == true && entry["secret"] == true }.freeze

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
    authpath = OPTION["auth"]["path"]
    return nil if (present?(given, authpath) && walk(given, authpath).nil?) || schemes.empty?

    servers = config["servers"].is_a?(Array) ? config["servers"].select { |s| s.is_a?(Hash) } : []
    named = read(given, "server.name")
    givenbase = read(given, "base")
    server = if named.is_a?(String)
      servers.find { |s| named == s["name"] }
    elsif !givenbase.is_a?(String) || givenbase.empty?
      servers[0]
    end
    asked = read(given, "auth.scheme")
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
    primary = read(config["options"], "auth.in")
    primary = "header" unless primary.is_a?(String) && !primary.empty?
    if found["kind"] != "hmac" && where.(found["auth"]) != primary
      raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_placement",
        "#{sdkname}: the auth scheme '#{name}' sends its credential in the " \
        "#{where.(found["auth"])}, and this client places one in the #{primary}")), cause: nil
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

  # A copy of the config's options with the primary's auth options replaced by
  # the scheme's, each at its option's path.
  def self.scheme_auth(cfgopts, auth)
    out = ProjectNameStruct.clone(cfgopts)
    place(out, OPTION["auth"]["path"], {})
    SCHEME_AUTH.each do |key|
      path = OPTION["auth.#{key}"]["path"]
      auth.key?(key) ? place(out, path, auth[key]) : drop(out, path)
    end
    out
  end

  # An option's value at its path in a map, by its id.
  def self.read(node, id)
    entry = OPTION[id]
    walk(node, entry.nil? ? id : entry["path"])
  end

  def self.walk(node, path)
    path.split(".").each do |key|
      return nil unless node.is_a?(Hash)
      node = node[key]
    end
    node
  end

  def self.add_secrets(cleanctx, opts)
    SECRET_OPTIONS.each { |entry| CleanSupport.add_sensitive(cleanctx, walk(opts, entry["path"]), true) }
  end

  # The clean settings a map holds, by key, each read at its option's path.
  def self.clean_layer(node)
    CLEAN_SETTINGS.each_with_object({}) do |key, out|
      val = read(node, "clean.#{key}")
      out[key] = val unless val.nil?
    end
  end

  # A value as a caller passes it at a path: `{ "a" => { "b" => value } }`.
  def self.passed(path, value)
    path.split(".").reverse.reduce(value) { |inner, key| "{ \"#{key}\" => #{inner} }" }
  end

  # Sets a value at a path, making the maps on the way.
  def self.place(node, path, value)
    keys = path.split(".")
    keys[0...-1].each do |key|
      node[key] = {} unless node[key].is_a?(Hash)
      node = node[key]
    end
    node[keys[-1]] = value
  end

  def self.drop(node, path)
    keys = path.split(".")
    keys[0...-1].each { |key| node = node.is_a?(Hash) ? node[key] : nil }
    node.delete(keys[-1]) if node.is_a?(Hash)
  end

  private_class_method :scheme_auth, :read, :walk, :add_secrets, :clean_layer, :passed,
                       :place, :drop

  # @param ctx [ProjectNameContext]
  # @return [Hash]
  MakeOptions = ->(ctx) {
    options = ctx.options || {}
    options = {} unless options.is_a?(Hash)

    # `auth: nil` is the documented way to disable auth outright, and
    # prepare_auth honours it before it ever reads the apikey. It cannot
    # survive validate: depending on the struct port a stored null is either
    # REPLACED by the optspec default - transmitting the credential the
    # caller withheld - or REJECTED outright. Withhold it for validate, then
    # put the nil back. Suppliedness cannot be recovered after validate, and
    # only a present nil, not an absent auth, is a suppression.
    authpath = OPTION["auth"]["path"]
    authsuppressed = present?(options, authpath) && walk(options, authpath).nil?

    opts = ProjectNameStruct.clone(options)
    opts = {} unless opts.is_a?(Hash)

    config = ctx.config || {}
    cfgopts = config["options"].is_a?(Hash) ? config["options"] : {}
    sdkname = ProjectNameStruct.getpath(config, "main.name")
    sdkname = "SDK" unless sdkname.is_a?(String) && !sdkname.empty?
    given = options

    # The secret registry exists BEFORE validation, fed from the raw input, so
    # the constructor's own rejection of a mistyped credential is clean too.
    # An absent setting is left out, or merge would erase the defaults.
    cleancfg = CleanSupport.make_config(ProjectNameStruct.merge([
      {}, clean_layer(ProjectNameSchema::OPTSPEC), ProjectNameStruct.clone(clean_layer(cfgopts)),
      clean_layer(opts)]))
    cleanctx = { "cleancfg" => cleancfg }
    CleanSupport.add_options(cleanctx, opts)
    (CleanSupport.splitvalues(read(cfgopts, "clean.values")) +
      CleanSupport.splitvalues(read(opts, "clean.values"))).each do |raw|
      CleanSupport.add(cleanctx, raw)
    end

    drop(opts, authpath) if authsuppressed

    # Feature add-order. The feature option may be given as an ordered ARRAY
    # of { "name" => ..., "active" => ..., ... } entries (the array position
    # IS the order in which features are added), or as a { "name" => {opts} }
    # map. An array becomes a map (so merge/validate/init are unchanged) and
    # its order is kept; a map defaults to test-first so the `test` mock
    # transport is installed as the base of the transport wrapper chain.
    fpath = OPTION["feature"]["path"]
    featureorder = []
    flist = walk(opts, fpath)
    if flist.is_a?(Array)
      fmap = {}
      flist.each do |entry|
        next unless entry.is_a?(Hash)
        name = entry["name"]
        next if name.nil?
        fmap[name] = entry.reject { |k, _| k == "name" }
        featureorder << name
      end
      place(opts, fpath, fmap)
    end
    add_secrets(cleanctx, opts)

    # Refused before validation: a moved or retired option, naming where it is set now.
    refused = refused_option(opts)
    unless refused.nil?
      entry, at, moved = refused
      retired = entry["retired"]
      err = moved ?
        ctx.make_error("option_moved",
          "#{sdkname}: the #{at} option has moved: set #{entry["path"]} instead") :
        ctx.make_error("option_retired",
          "#{sdkname}: the #{at} option is retired" + (retired == "" ? "" : ": #{retired}"))
      raise CleanSupport.clean(cleanctx, err), cause: nil
    end

    fdefaults = ProjectNameUtilities.feature_defaults(config["feature"], walk(opts, fpath))
    place(opts, fpath, fdefaults) unless fdefaults.nil?

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = ProjectNameUtilities.auth_scheme(ctx, cleanctx, config, given, sdkname)
    cfgopts = scheme_auth(cfgopts, scheme["auth"]) if scheme.is_a?(Hash) && scheme["auth"].is_a?(Hash)

    # A key naming a real utility member REPLACES it; anything else is
    # attached as a custom extra, as one setprop does both in ts. Option keys
    # are camelCase, as ts spells them; members here are snake_case.
    custom_utils = read(opts, "utility")
    if custom_utils.is_a?(Hash) && ctx.utility
      utility = ctx.utility
      custom_utils.each do |k, v|
        # Public utility names are camelCase and carry no underscore, so an
        # underscore means the caller named something of their own - possibly
        # the INTERNAL spelling of a real member. `make_error` must stay an
        # extension in `custom`; replacing the pipeline function with it
        # would break the error path on the next request, silently.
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

    # The spec is generated from the option records and each feature's own
    # options, so an option is added to the model, never here. It is frozen
    # and shared by every client: a default is applied to the RESULT only.
    optspec = ProjectNameSchema::OPTSPEC

    sys_fetch = read(opts, "system.fetch")

    # Clone the config side before merging: `config` is a process-wide
    # singleton (see Config.shared_config), and merge would otherwise use its
    # nested hashes as merge TARGETS - one instance's options (server,
    # headers, ...) would contaminate every instance constructed after it.
    merged = ProjectNameStruct.merge([{}, ProjectNameStruct.clone(cfgopts), opts])
    add_secrets(cleanctx, merged)
    begin
      validated = ProjectNameStruct.validate(merged, ProjectNameUtilities.given_optspec(optspec, merged))
    rescue StandardError => e
      # Not a cause: the raw error would print beneath the cleaned one.
      raise CleanSupport.clean(cleanctx, ctx.make_error("options_invalid", e.message)), cause: nil
    end
    opts = validated.is_a?(Hash) ? validated : {}

    place(opts, OPTION["system.fetch"]["path"], sys_fetch) unless sys_fetch.nil?

    # Restore the suppression the optspec default would otherwise erase.
    place(opts, authpath, nil) if authsuppressed

    testmode = read(opts, "test.active") == true || read(opts, "feature.test.active") == true

    unset = testmode ? nil : OPTION_ENTRIES.find { |entry|
      entry["required"] == true && [nil, ""].include?(walk(opts, entry["path"]))
    }
    unless unset.nil?
      raise CleanSupport.clean(cleanctx, ctx.make_error("option_required",
        "#{sdkname}: the #{unset["path"]} option is required")), cause: nil
    end

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    basepath = OPTION["base"]["path"]
    named = read(given, "server.name")
    givenbase = read(given, "base")
    server = read(opts, "server.name")
    if named.is_a?(String)
      servers = config["servers"].is_a?(Array) ? config["servers"].select { |s| s.is_a?(Hash) } : []
      found = servers.find { |s| named == s["name"] }
      if found.nil?
        names = servers.map { |s| s["name"].to_s }
        raise CleanSupport.clean(cleanctx, ctx.make_error("server_unknown",
          "#{sdkname}: no server is named '#{named}': the API declares " +
          (names.empty? ? "none" : names.join(", ")))), cause: nil
      end
      place(opts, basepath, found["url"]) unless givenbase.is_a?(String) && !givenbase.empty?
      server = found["variables"]
    end

    # Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io). Every
    # placeholder must resolve to a non-empty value, from the caller's server
    # variables, else the config default. One that resolves to "" is a
    # construction ERROR in live mode - the URL cannot work - but in test mode
    # is the value "test-<name>", so offline tests need no configuration.
    base = read(opts, "base")
    if base.is_a?(String) && base.include?("{")
      server = {} unless server.is_a?(Hash)
      place(opts, basepath, base.gsub(/\{([A-Za-z0-9_]+)\}/) do
        name = Regexp.last_match(1)
        val = server[name]
        val = "" unless val.is_a?(String)
        if val.empty?
          if testmode
            "test-#{name}"
          else
            raise CleanSupport.clean(cleanctx, ctx.make_error("server_var_required",
              "#{sdkname}: the server variable '#{name}' is required: " \
              "the API base URL is '#{base}' — pass " \
              "#{passed(OPTION["server.name"]["path"], "{ \"#{name}\" => \"...\" }")} in the SDK options")), cause: nil
          end
        else
          val
        end
      end)
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    generated = config["feature"].is_a?(Hash) ? config["feature"].keys.map(&:to_s).sort : []
    extend = read(opts, "extend")
    extended = (extend.is_a?(Array) ? extend : [])
      .select { |f| f.respond_to?(:get_name) }.map(&:get_name)
    fmap = walk(opts, fpath)
    fmap = {} unless fmap.is_a?(Hash)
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
    missing = credential.reject do |path|
      val = walk(opts, path)
      val.is_a?(String) && !val.empty?
    end
    if !missing.empty? && !authsuppressed && !testmode && !secrets_active?(opts)
      raise CleanSupport.clean(cleanctx, ctx.make_error("auth_required",
        "#{sdkname}: the API requires a credential: set the #{missing.join(" and ")} " \
        "option#{1 < missing.length ? "s" : ""}, or, for a client that calls only endpoints " \
        "needing no credential, pass \"#{authpath}\" => nil")), cause: nil
    end

    if !scheme.nil? && !authsuppressed
      place(opts, OPTION["auth.scheme"]["path"], scheme["name"])
      if scheme["kind"] == "hmac" && !testmode && read(opts, "feature.hmac.active") != true
        which = generated.include?("hmac") ?
          "is not active: set #{feature_path("hmac", "active")}, or" : "is not in this SDK:"
        raise CleanSupport.clean(cleanctx, ctx.make_error("hmac_inactive",
          "#{sdkname}: the auth scheme '#{scheme["name"]}' signs every request, and the hmac " \
          "feature that signs #{which} choose another scheme with " +
          OPTION["auth.scheme"]["path"])), cause: nil
      end
    end

    # The names an explicit array order leaves out follow it test-first, then
    # sorted, so the outcome is deterministic and `test` is the base transport
    # of a map. A feature this SDK generates is placed too where its switch
    # sits outside the map.
    listed = fmap.keys.select { |k| k.is_a?(String) }
    names = (listed + generated.select { |n| !listed.include?(n) && read(opts, "feature.#{n}.active") == true })
      .reject { |n| featureorder.include?(n) }.sort
    names = ["test"] + names.reject { |n| n == "test" } if names.include?("test")
    # Station special case, mirroring test's: its transport wrap must sit
    # immediately outside the base transport (inside every other transport
    # wrap), so map-form activation hoists it to just after test - or first,
    # when no test entry exists. Without this the sorted default would init
    # station last and wrap OUTSIDE the recording features, turning its
    # wire-truth events into fiction.
    si = names.index("station")
    unless si.nil?
      names.delete_at(si)
      ti = names.index("test")
      names.insert(ti.nil? ? 0 : ti + 1, "station")
    end
    featureorder += names

    # Beside the options, not in them: options_map hands them to callers.
    ctx.cleancfg = cleancfg

    # Again over the merged result: the config's own defaults can carry one.
    CleanSupport.add_options(cleanctx, opts)

    # Last, once the options are final: each is read here, once, by its path.
    ctx.optable = make_option_table(opts, {
      "featureorder" => featureorder, "testmode" => testmode,
      "scheme" => scheme.nil? || authsuppressed ? nil : ProjectNameStruct.clone(scheme),
      "allowmethod" => allow_set(read(opts, "allow.method")),
      "allowop" => allow_set(read(opts, "allow.op")),
    })

    opts
  }
end
