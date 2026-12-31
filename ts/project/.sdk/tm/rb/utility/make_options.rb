# ProjectName SDK utility: make_options
require_relative 'struct/voxgig_struct'
require_relative '../schema'
require_relative 'clean'
require_relative 'option'
require_relative 'plain'
require_relative 'ring'
module ProjectNameUtilities
  # The auth options a scheme sets, by the key after `auth.` in each option's id.
  SCHEME_AUTH = %w[prefix name].freeze

  # A credential is one by its record, wherever the model moves it.
  SECRET_OPTIONS = OPTION_ENTRIES.select { |entry| entry["active"] == true && entry["secret"] == true }.freeze

  # The options whose names the caller chooses.
  NAMED_OPTIONS = %w[headers params server.variable].freeze

  # The options whose type the spec cannot default: lists and integers.
  TYPED_OPTIONS = OPTION_ENTRIES.select { |entry| entry["active"] == true && entry.key?("default") }.freeze

  # A copy of a caller's options with each name as text, and those whose names
  # the caller chooses from any form that holds names. Options that hold
  # themselves stay as given, for MakeOptions to refuse.
  # @param options [Object]
  # @return [Object]
  def self.named_options(options)
    return options unless ring_at(options).nil?
    out = named_tree(options, "")
    NAMED_OPTIONS.each do |id|
      names = name_map(walk(out, option_path(id)))
      place(out, option_path(id), sent_form(names)) unless names.nil?
    end
    out
  end

  # The utility option stays: its names are the caller's own functions.
  # @param val [Object]
  # @param path [String]
  # @return [Object]
  def self.named_tree(val, path)
    return val.map { |item| named_tree(item, path) } if val.is_a?(Array)
    return val if !val.is_a?(Hash) || OPTION.dig("utility", "path") == path
    text_keys(val).to_h { |key, item| [key, named_tree(item, "#{path}.#{key}".delete_prefix("."))] }
  end

  # Whether the constructor turns a feature on, asked before there is a table.
  # @param options [Hash]
  # @param name [String]
  # @return [Boolean]
  def self.feature_active?(options, name)
    feature_option(OptionsOnly.new(options), name, "active") == true
  end

  # Whether a feature starts: its switch may sit outside the feature map.
  # @param name [String]
  # @param dflt [Hash]
  # @param layers [Array<Hash>]
  # @return [Boolean]
  def self.starts?(name, dflt, layers)
    given = layers.map { |layer| walk(layer, feature_path(name, "active")) }.compact.first
    (given.nil? ? dflt["active"] : given) == true
  end

  # The model's options for a feature sit beneath the caller's.
  # @param cfgfeature [Hash, nil]
  # @param feature [Hash, nil]
  # @param layers [Array<Hash>]
  # @return [Hash, nil]
  def self.feature_defaults(cfgfeature, feature, layers)
    return nil unless feature.nil? || feature.is_a?(Hash)
    out = (feature || {}).dup
    (cfgfeature.is_a?(Hash) ? cfgfeature : {}).each do |name, fdef|
      dflt = fdef.is_a?(Hash) ? fdef["options"] : nil
      given = out[name]
      next unless dflt.is_a?(Hash)
      next if given.nil? && !starts?(name, dflt, layers)
      next unless given.nil? || given.is_a?(Hash)
      out[name] = out.key?(name) ? overlay(ProjectNameStruct.clone(dflt), given) : ProjectNameStruct.clone(dflt)
    end
    out
  end

  # The over values on base, which it changes: maps merge at every depth, and
  # anything else, a list among them, replaces what is beneath it.
  # @param base [Object]
  # @param over [Object]
  # @return [Object]
  def self.overlay(base, over)
    return over unless base.is_a?(Hash) && over.is_a?(Hash)
    over.each { |key, val| base[key] = overlay(base[key], val) }
    base
  end

  # The set the caller names, else the server in use's, else the first whose
  # every credential has a value, else the first; and which of those it was.
  # Named apart from option.rb's auth_set, the held set: one module holds both.
  # @return [Array(Hash, String), nil]
  def self.choose_auth_set(ctx, cleanctx, config, given, opts, cfgopts, sdkname)
    sets = config["sets"].is_a?(Array) ? config["sets"].select { |s| s.is_a?(Hash) } : []
    return nil if read(given, "auth.active") == false || sets.empty?

    servers = config["servers"].is_a?(Array) ? config["servers"].select { |s| s.is_a?(Hash) } : []
    named = read(given, "server.name")
    givenbase = read(given, "base")
    server = if named.is_a?(String)
      servers.find { |s| named == s["name"] }
    elsif !givenbase.is_a?(String) || givenbase.empty?
      servers[0]
    end
    asked = read(given, "auth.scheme")
    served = server || {}
    name = asked.is_a?(String) && !asked.empty? ? asked : (served["set"].nil? ? served["scheme"] : served["set"])
    return [named_set(ctx, cleanctx, sets, name, sdkname), "name"] if name.is_a?(String) && !name.empty?

    value = ->(id) {
      next false unless id.is_a?(String)
      val = walk(opts, option_path(id))
      val = walk(cfgopts, option_path(id)) if val.nil?
      val.is_a?(String) && !val.empty?
    }
    met = sets.find { |set| (set["scheme"] || []).all? { |scheme| scheme_met(scheme, value) } }
    met.nil? ? [sets[0], "first"] : [met, "met"]
  end

  # A scheme has what it sends with: every slot's credential, or for a kind
  # that refreshes its token, the token or what refreshes it.
  def self.scheme_met(scheme, value)
    slot = scheme["slot"].is_a?(Hash) ? scheme["slot"] : {}
    case scheme["kind"]
    when "client" then value.(slot["token"]) || (value.(slot["id"]) && value.(slot["secret"]))
    when "refresh" then value.(slot["token"]) || value.(slot["refresh"])
    else slot.values.all? { |id| value.(id) }
    end
  end

  # A set by its name, its schemes' names joined by + in any order, else the
  # set a declared scheme, or a kind only one scheme has, is sent alone in.
  def self.named_set(ctx, cleanctx, sets, name, sdkname)
    key = ->(n) { n.to_s.split("+", -1).sort.join("+") }
    found = sets.find { |set| key.(name) == key.(set["name"]) }
    return found unless found.nil?

    schemes = sets.flat_map { |set| set["scheme"] || [] }
    kinded = schemes.select { |s| name == s["kind"] }.map { |s| s["name"].to_s }.uniq
    scheme = schemes.any? { |s| name == s["name"] } ? name : (kinded.length == 1 ? kinded[0] : nil)
    holding = ->(names) {
      sets.select { |set| (set["scheme"] || []).any? { |s| names.include?(s["name"]) } }.map { |set| set["name"].to_s }
    }

    unless scheme.nil?
      alone = sets.find { |set| (set["scheme"] || []).length == 1 && scheme == set["scheme"][0]["name"] }
      return alone unless alone.nil?
      sending = holding.([scheme])
      raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_unknown",
        "#{sdkname}: no set sends the auth scheme '#{scheme}' alone: name " +
        (sending.length == 1 ? "the set " : "one of the sets ") +
        sending.map { |n| "'#{n}'" }.join(", "))), cause: nil
    end

    if 1 < kinded.length
      raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_ambiguous",
        "#{sdkname}: the API declares #{kinded.length} '#{name}' schemes: name one of " +
        holding.(kinded).join(", "))), cause: nil
    end

    names = sets.map { |set| set["name"].to_s }.reject(&:empty?)
    raise CleanSupport.clean(cleanctx, ctx.make_error("scheme_unknown",
      "#{sdkname}: no auth scheme is named '#{name}': the API declares " +
      (names.empty? ? "none" : names.join(", ")))), cause: nil
  end

  # The chosen set's exchange in the feature's options, where the model's hold
  # the primary's. A key bound to an option of its own goes to that option.
  # @return [Array(Hash, Hash)]
  def self.set_exchange(config, cfgopts, set)
    scheme = (set["scheme"] || []).find { |s| s["exchange"].is_a?(Hash) }
    exchange = scheme.nil? ? nil : scheme["exchange"]
    secrets = ProjectNameStruct.getprop(config["feature"], "secrets")
    fopts = ProjectNameStruct.getprop(secrets, "options")
    return [config, cfgopts] if exchange.nil? || !fopts.is_a?(Hash)
    block = feature_path("secrets", "exchange")
    own = {}
    placed = cfgopts
    exchange.each do |key, val|
      bound = "scope" == key ? ProjectNameStruct.getprop(scheme["slot"], "scope") : nil
      at = bound.is_a?(String) ? option_path(bound) : feature_path("secrets", "exchange.#{key}")
      if "#{block}.#{key}" == at
        own[key] = ProjectNameStruct.clone(val)
      else
        placed = ProjectNameStruct.clone(cfgopts) if placed.equal?(cfgopts)
        place(placed, at, ProjectNameStruct.clone(val))
      end
    end
    given = fopts["exchange"]
    options = fopts.merge("exchange" => overlay(ProjectNameStruct.clone(given.is_a?(Hash) ? given : {}), own))
    feature = config["feature"].merge("secrets" => secrets.merge("options" => options))
    [config.merge("feature" => feature), placed]
  end

  # Where a caller sets an option, by its id.
  def self.option_path(id)
    OPTION[id].nil? ? id : OPTION[id]["path"]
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

  # A value as a caller passes it at a path: `{ a: { b: value } }`.
  def self.passed(path, value)
    path.split(".").reverse.reduce(value) { |inner, key| "{ #{key}: #{inner} }" }
  end

  # Sets a value at a path, making the maps absent on the way. A value on the
  # way that is not a map is left for validation to refuse.
  def self.place(node, path, value)
    keys = path.split(".")
    keys[0...-1].each do |key|
      node[key] = {} if node[key].nil?
      return unless node[key].is_a?(Hash)
      node = node[key]
    end
    node[keys[-1]] = value
  end

  def self.drop(node, path)
    keys = path.split(".")
    keys[0...-1].each { |key| node = node.is_a?(Hash) ? node[key] : nil }
    node.delete(keys[-1]) if node.is_a?(Hash)
  end

  private_class_method :scheme_auth, :read, :walk, :add_secrets, :passed, :place, :drop,
                       :scheme_met, :named_set, :named_tree, :set_exchange, :option_path

  # @param ctx [ProjectNameContext]
  # @return [Hash]
  MakeOptions = ->(ctx) {
    options = named_options(ctx.options)
    options = {} unless options.is_a?(Hash)

    config = ctx.config || {}
    cfgopts = config["options"].is_a?(Hash) ? config["options"] : {}
    sdkname = ProjectNameStruct.getpath(config, "main.name")
    sdkname = "SDK" unless sdkname.is_a?(String) && !sdkname.empty?

    circular = ring_at(options)
    unless circular.nil?
      raise ctx.make_error("options_invalid", "#{sdkname}: the #{circular} option is a circular reference")
    end

    opts = ProjectNameStruct.clone(options)
    opts = {} unless opts.is_a?(Hash)
    given = options

    # Registered BEFORE validation, so refusing a mistyped credential is clean too.
    cleanopts = CleanSupport.defaults
    [cfgopts, opts].each do |layer|
      CleanSupport.defaults.each do |key, dflt|
        val = read(layer, "clean.#{key}")
        cleanopts[key] = val if !val.nil? && kind_of(val) == kind_of(dflt)
      end
    end
    cleancfg = CleanSupport.make_config(cleanopts)
    cleanctx = { "cleancfg" => cleancfg }
    CleanSupport.add_options(cleanctx, opts)
    (CleanSupport.clean_values(read(cfgopts, "clean.values")) +
      CleanSupport.clean_values(read(opts, "clean.values"))).each do |raw|
      CleanSupport.add(cleanctx, raw)
    end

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

    # Refused before validation: an option in a former form, at a former path,
    # retired, or a credential no scheme reads, saying why.
    refused = refused_option(opts)
    unless refused.nil?
      raise CleanSupport.clean(cleanctx, ctx.make_error(refused["code"],
        "#{sdkname}: the #{refused["at"]} option #{refused["text"]}")), cause: nil
    end

    cfgfeature = config["feature"]

    # Either switch puts the client in test mode; the mock transport is on
    # unless the caller switched the feature off itself.
    testpath = feature_path("test", "active")
    if read(opts, "test.active") == true && cfgfeature.is_a?(Hash) && !cfgfeature["test"].nil? &&
       !present?(opts, testpath)
      place(opts, testpath, true)
    end

    # The chosen set's auth options and exchange sit beneath the caller's, as
    # the primary's do. A set of several schemes places each where the API
    # declares it.
    set, chosenby = ProjectNameUtilities.choose_auth_set(ctx, cleanctx, config, given, opts, cfgopts, sdkname)
    unless set.nil?
      schemes = set["scheme"] || []
      lone = schemes.length == 1 ? schemes[0] : nil
      placed = lone.nil? ? SCHEME_AUTH.find { |key| ![nil, ""].include?(read(given, "auth.#{key}")) } : nil
      unless placed.nil?
        raise CleanSupport.clean(cleanctx, ctx.make_error("set_placement",
          "#{sdkname}: the auth set '#{set["name"]}' places each of its schemes where the API " \
          "declares it, so it takes no #{OPTION["auth.#{placed}"]["path"]} option")), cause: nil
      end
      secretname = walk(opts, feature_path("secrets", "name"))
      if lone.nil? && cfgfeature.is_a?(Hash) && !cfgfeature["secrets"].nil? &&
         secretname.is_a?(String) && !secretname.empty?
        raise CleanSupport.clean(cleanctx, ctx.make_error("secrets_name",
          "#{sdkname}: the auth set '#{set["name"]}' asks the secrets feature for each of its " \
          "credentials by its option's id, so it takes no #{feature_path("secrets", "name")} option")), cause: nil
      end
      if lone.nil? || lone["auth"].is_a?(Hash)
        cfgopts = scheme_auth(cfgopts, lone.nil? || !lone["auth"].is_a?(Hash) ? {} : lone["auth"])
      end
      config, cfgopts = set_exchange(config, cfgopts, set)
      cfgfeature = config["feature"]
    end

    fdefaults = ProjectNameUtilities.feature_defaults(cfgfeature, walk(opts, fpath), [opts, cfgopts])
    place(opts, fpath, fdefaults) unless fdefaults.nil?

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

    # Cloned: the process-wide config must not carry one client's options into the next.
    beneath = ProjectNameStruct.clone(cfgopts)
    # A header of the caller's replaces the default of its name in any case.
    own = read(opts, "headers")
    drop_headers(read(beneath, "headers"), own.keys.map { |name| name.to_s.downcase }) if own.is_a?(Hash)
    merged = overlay(beneath, opts)
    TYPED_OPTIONS.each do |entry|
      place(merged, entry["path"], ProjectNameStruct.clone(entry["default"])) unless present?(merged, entry["path"])
    end
    add_secrets(cleanctx, merged)
    begin
      validated = ProjectNameStruct.validate(merged, ProjectNameUtilities.given_optspec(optspec, merged))
    rescue StandardError => e
      # Not a cause: the raw error would print beneath the cleaned one.
      raise CleanSupport.clean(cleanctx, ctx.make_error("options_invalid", e.message)), cause: nil
    end
    opts = validated.is_a?(Hash) ? validated : {}

    place(opts, OPTION["system.fetch"]["path"], sys_fetch) unless sys_fetch.nil?

    authoff = read(opts, "auth.active") == false

    testmode = read(opts, "test.active") == true || read(opts, "feature.test.active") == true

    # A feature's option is required only where that feature is active.
    unset = testmode ? nil : OPTION_ENTRIES.find { |entry|
      entry["required"] == true && [nil, ""].include?(walk(opts, entry["path"])) &&
        (entry["feature"].nil? || feature_active?(opts, entry["feature"]))
    }
    unless unset.nil?
      raise CleanSupport.clean(cleanctx, ctx.make_error("option_required",
        "#{sdkname}: the #{unset["path"]} option is required")), cause: nil
    end

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its variables' defaults, beneath the caller's.
    basepath = OPTION["base"]["path"]
    named = read(given, "server.name")
    givenbase = read(given, "base")
    variables = read(opts, "server.variable")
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
      own = found["variables"]
      variables = ProjectNameStruct.clone(own.is_a?(Hash) ? own : {})
      caller = read(given, "server.variable")
      variables = overlay(variables, caller) unless caller.nil?
      place(opts, OPTION["server.variable"]["path"], variables)
    end

    # A templated base URL (e.g. https://{tenant_id}.hanko.io) takes each
    # variable from the caller, else the server's default. One left empty
    # refuses a live client; test mode fills "test-<name>".
    base = read(opts, "base")
    if base.is_a?(String) && base.include?("{")
      values = variables.is_a?(Hash) ? variables : {}
      place(opts, basepath, base.gsub(/\{([A-Za-z0-9_]+)\}/) do
        name = Regexp.last_match(1)
        val = values[name]
        val = "" unless val.is_a?(String)
        if val.empty?
          if testmode
            "test-#{name}"
          else
            raise CleanSupport.clean(cleanctx, ctx.make_error("server_var_required",
              "#{sdkname}: the server variable '#{name}' is required: " \
              "the API base URL is '#{base}' — pass " \
              "#{passed(OPTION["server.variable"]["path"], "{ #{name}: '...' }")} in the SDK options")), cause: nil
          end
        else
          val
        end
      end)
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    generated = cfgfeature.is_a?(Hash) ? cfgfeature.keys.map(&:to_s).sort : []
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

    # Where the project requires its credential, a client is refused without
    # the chosen set's, unless auth is off, the client is in test mode, or the
    # secrets or station feature supplies it later. With none chosen, every set
    # is named.
    required = (config["sets"].is_a?(Array) ? config["sets"] : [])
      .select { |s| s.is_a?(Hash) && s["credential"].is_a?(Array) && !s["credential"].empty? }
    credential = if set.nil?
      config["credential"].is_a?(Array) ? config["credential"] : []
    else
      (set["credential"] || []).map { |id| option_path(id) }
    end
    missing = credential.reject do |path|
      val = walk(opts, path)
      val.is_a?(String) && !val.empty?
    end
    if !missing.empty? && !authoff && !testmode && !secrets_active?(opts)
      words = if "first" == chosenby && 1 < required.length
        "set " + required.map { |s| s["credential"].map { |id| "`#{option_path(id)}`" }.join(" and ") }.join(", or ")
      else
        "set the #{missing.join(" and ")} option#{1 < missing.length ? "s" : ""}"
      end
      raise CleanSupport.clean(cleanctx, ctx.make_error("auth_required",
        "#{sdkname}: the API requires a credential: #{words}, or, for a client that calls only " \
        "endpoints needing no credential, set #{OPTION["auth.active"]["path"]} to false")), cause: nil
    end

    if !set.nil? && !authoff
      place(opts, OPTION["auth.scheme"]["path"], set["name"])
      signs = (set["scheme"] || []).find { |s| s["kind"] == "hmac" }
      if !(set["credential"] || []).empty? && !signs.nil? && !testmode &&
         read(opts, "feature.hmac.active") != true
        which = generated.include?("hmac") ?
          "is not active: set #{feature_path("hmac", "active")}, or" : "is not in this SDK:"
        raise CleanSupport.clean(cleanctx, ctx.make_error("hmac_inactive",
          "#{sdkname}: the auth scheme '#{signs["name"]}' signs every request, and the hmac " \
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

    # Beside the options, not in them: `options` hands them to callers.
    ctx.cleancfg = cleancfg

    # Again over the merged result: the config's own defaults can carry one.
    CleanSupport.add_options(cleanctx, opts)

    # Last, once the options are final: each is read here, once, by its path.
    ctx.optable = make_option_table(opts, {
      "featureorder" => featureorder, "testmode" => testmode,
      "set" => set.nil? || authoff ? nil : ProjectNameStruct.clone(set),
      "allowmethod" => allow_set(read(opts, "allow.method")),
      "allowop" => allow_set(read(opts, "allow.op")),
      "server" => { "base" => givenbase.is_a?(String) && !givenbase.empty?,
                    "variable" => ProjectNameStruct.clone(own_variables(given)) },
    })

    opts
  }

  # The caller's own variables, else the option's own default; never the base URL's.
  # @param given [Hash, nil]
  # @return [Object]
  def self.own_variables(given)
    own = read(given, "server.variable")
    entry = OPTION["server.variable"]
    own.nil? && !entry.nil? && entry["active"] == true ? entry["default"] : own
  end
end
