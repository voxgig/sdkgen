# ProjectName SDK utility: option
require 'set'
require_relative 'struct/voxgig_struct'
require_relative '../schema'

module ProjectNameUtilities
  OPTION = ProjectNameSchema::OPTION

  # The names an allow option lists, upper-cased.
  # @param names [Object]
  # @return [Set<String>]
  def self.allow_set(names)
    return Set.new unless names.is_a?(Array)
    Set.new(names.select { |name| name.is_a?(String) }.map { |name| name.strip.upcase }
      .reject(&:empty?))
  end

  # @param names [Set<String>, nil]
  # @param item [Object]
  # @return [Boolean]
  def self.allows(names, item)
    item.is_a?(String) && !names.nil? && names.include?(item.upcase)
  end

  # An allow option as a message quotes it: its names joined by commas.
  # @param value [Object]
  # @return [String]
  def self.listed(value)
    value.is_a?(Array) ? value.map { |name| listed(name) }.join(",") : value.to_s
  end

  # Each option in slot order, then what make_options derives, in the slots after.
  OPTION_ENTRIES = OPTION.values.sort_by { |entry| entry["slot"].to_i }.freeze
  OPTION_SIZE = OPTION_ENTRIES.length

  DERIVED = {
    "featureorder" => { "slot" => OPTION_SIZE },
    "testmode" => { "slot" => OPTION_SIZE + 1 },
    "set" => { "slot" => OPTION_SIZE + 2 },
    "allowmethod" => { "slot" => OPTION_SIZE + 3,
                       "derive" => ->(options) { allow_set(given(options, OPTION["allow.method"])) } },
    "allowop" => { "slot" => OPTION_SIZE + 4,
                   "derive" => ->(options) { allow_set(given(options, OPTION["allow.op"])) } },
    # A base the caller gave wins over a point's servers; its variables fill theirs.
    "server" => { "slot" => OPTION_SIZE + 5,
                  "derive" => ->(options) { { "base" => true, "variable" => given(options, OPTION["server.variable"]) } } },
  }.freeze

  # The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
  CREDENTIAL_SLOT = { "apikey" => "key", "bearer" => "token", "basic" => "user", "hmac" => "id",
                      "client" => "token", "refresh" => "token" }.freeze

  # Each feature's options by the key its source reads.
  OPTION_FEATURE = OPTION_ENTRIES.each_with_object({}) do |entry, out|
    next if entry["feature"].nil? || entry["key"].nil?
    (out[entry["feature"]] ||= {})[entry["key"]] = entry
  end.freeze

  # The active options by the path a caller sets them at.
  OPTION_AT = OPTION_ENTRIES.select { |entry| entry["active"] == true }
    .to_h { |entry| [entry["path"], entry] }.freeze

  # An option's value, from the table the client's context carries.
  # @param ctx [ProjectNameContext, nil]
  # @param entry [Hash, nil]
  # @return [Object]
  def self.option(ctx, entry)
    return nil if entry.nil?
    table = ctx.respond_to?(:optable) ? ctx.optable : nil
    table.nil? ? untabled(ctx, entry) : table[entry["slot"]]
  end

  # A context built by hand has no table: its options map is read as
  # make_options would read it, else its client's table, else its client's options.
  def self.untabled(ctx, entry)
    client = ctx.respond_to?(:client) ? ctx.client : nil
    options = ctx.respond_to?(:options) ? ctx.options : nil
    root = client.respond_to?(:get_root_ctx) ? client.get_root_ctx : nil
    table = root.respond_to?(:optable) ? root.optable : nil
    return table[entry["slot"]] if options.nil? && !table.nil?
    options = client.options if options.nil? && client.respond_to?(:options)
    return entry["derive"].call(options) unless entry["derive"].nil?
    return entry["default"] if entry["active"] == false
    given(options, entry)
  end

  # The value at an option's path, else the default make_options fills there.
  # @param options [Hash, nil]
  # @param entry [Hash, nil]
  # @return [Object]
  def self.given(options, entry)
    return nil if entry.nil? || entry["path"].nil?
    if !present?(options, entry["path"]) && entry["active"] == true
      return ProjectNameStruct.clone(entry["default"])
    end
    ProjectNameStruct.getpath(options, entry["path"])
  end

  # @param ctx [ProjectNameContext]
  # @param entry [Hash]
  # @return [Object]
  def self.config_option(ctx, entry)
    config = ctx.respond_to?(:config) ? ctx.config : nil
    ProjectNameStruct.getpath(ProjectNameStruct.getprop(config, "options"), entry["path"])
  end

  # The option a caller sets at a path, as the config's `needs` names it.
  # @param ctx [ProjectNameContext]
  # @param path [String]
  # @return [Object]
  def self.option_at(ctx, path)
    option(ctx, OPTION_AT[path])
  end

  # A feature's option by the key its source reads. The feature need not be in
  # this SDK: one supplied by `extend` has only its place in the feature map.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param key [String]
  # @return [Object]
  def self.feature_option(ctx, name, key)
    entry = OPTION_FEATURE.dig(name, key)
    return option(ctx, entry) unless entry.nil?
    ProjectNameStruct.getprop(ProjectNameStruct.getprop(option(ctx, OPTION["feature"]), name), key)
  end

  # @param name [String]
  # @param key [String]
  # @return [String]
  def self.feature_path(name, key)
    entry = OPTION_FEATURE.dig(name, key)
    entry.nil? ? "#{OPTION["feature"]["path"]}.#{name}.#{key}" : entry["path"]
  end

  # One predicate for the constructor's credential check and the mark a call
  # carries. Given an options map, it reads that map as make_options does.
  # @param ctx [ProjectNameContext, Hash]
  # @return [Boolean]
  def self.secrets_active?(ctx)
    ctx = OptionsOnly.new(ctx) unless ctx.respond_to?(:options)
    feature_option(ctx, "secrets", "active") == true ||
      feature_option(ctx, "station", "active") == true
  end

  # A context holding an options map and nothing else.
  OptionsOnly = Struct.new(:options)

  # A feature's options by the keys its source reads, a dotted key as a member.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @return [Hash]
  def self.feature_options(ctx, name)
    fopts = ProjectNameStruct.getprop(option(ctx, OPTION["feature"]), name)
    out = fopts.is_a?(Hash) ? fopts.dup : {}
    own = OPTION_FEATURE[name]
    unless own.nil?
      prefix = "#{OPTION["feature"]["path"]}.#{name}."
      # Every path a key replaces goes before any key is placed: a key may be another's path.
      own.each do |key, entry|
        path = entry["path"]
        out = without(out, path[prefix.length..].split(".")) if path.start_with?(prefix) && path != prefix + key
      end
      own.each do |key, entry|
        val = option(ctx, entry)
        out = within(out, key.split("."), val) unless val.nil?
      end
    end
    out
  end

  # A copy of a map without the value at a path, and without a map that held only it.
  def self.without(node, keys)
    return node unless node.is_a?(Hash) && node.key?(keys[0])
    out = node.dup
    inner = keys.length == 1 ? nil : without(node[keys[0]], keys[1..])
    if inner.nil? || (inner.is_a?(Hash) && inner.empty?)
      out.delete(keys[0])
    else
      out[keys[0]] = inner
    end
    out
  end

  # A copy of a map with a value at a path, making the maps on the way.
  def self.within(node, keys, val)
    out = node.is_a?(Hash) ? node.dup : {}
    out[keys[0]] = keys.length == 1 ? val : within(out[keys[0]], keys[1..], val)
    out
  end

  # Each option read once at its path, or its default where it is off, then the derived values.
  # @param opts [Hash]
  # @param derived [Hash]
  # @return [Array]
  def self.make_option_table(opts, derived)
    table = OPTION_ENTRIES.map do |entry|
      entry["active"] == true ? ProjectNameStruct.getpath(opts, entry["path"]) :
        ProjectNameStruct.clone(entry["default"])
    end
    table.concat(derived.values_at("featureorder", "testmode", "set", "allowmethod", "allowop", "server"))
  end

  # The refusal for the deepest path a caller set in a former form or path,
  # at all where retired, or as a credential no scheme reads, the first by id
  # of paths as deep. A path an active option took over is refused as moved.
  # @param opts [Hash]
  # @return [Hash, nil]
  def self.refused_option(opts)
    refused = nil
    deeper = ->(at) { refused.nil? || depth(refused["at"]) < depth(at) }
    OPTION_ENTRIES.each do |entry|
      earlier = entry["earlier"]
      if earlier.is_a?(Hash) && deeper.(earlier["at"]) && former?(opts, earlier["at"], earlier["from"])
        refused = { "code" => earlier["code"], "at" => earlier["at"], "text" => earlier["text"] }
      end
      (entry["active"] == true ? entry["was"] || [] : []).each do |at|
        if deeper.(at) && present?(opts, at)
          refused = { "code" => "option_moved", "at" => at, "text" => "has moved: set #{moved_to(at)} instead" }
        end
      end
      if !entry["retired"].nil? && deeper.(entry["path"]) && present?(opts, entry["path"])
        refused = { "code" => "option_retired", "at" => entry["path"],
                    "text" => "is retired: #{entry["retired"]}" }
      end
      unused = entry["unused"]
      (unused.nil? ? [] : [entry["path"], *(entry["was"] || [])]).each do |at|
        if deeper.(at) && present?(opts, at) && moved_to(at).empty?
          refused = { "code" => "option_unused", "at" => at, "text" => "is not used: #{unused}" }
        end
      end
    end
    refused
  end

  def self.depth(path)
    path.split(".").length
  end

  # A value of the kind an option's former form took. A map where the options
  # now sit beneath the same path is the former form only with a key of its own.
  def self.former?(opts, at, kind)
    return false unless present?(opts, at)
    val = ProjectNameStruct.getpath(opts, at)
    return false unless kind_of(val) == kind
    return true unless kind == "map"
    keys = OPTION_ENTRIES.select { |entry| entry["active"] == true && entry["path"].start_with?("#{at}.") }
      .map { |entry| entry["path"][(at.length + 1)..].split(".")[0] }
    keys.empty? || val.keys.any? { |key| !keys.include?(key) }
  end

  # Where an option set at a former path is set now: each option that names it.
  def self.moved_to(at)
    OPTION_ENTRIES.select { |entry| entry["active"] == true && (entry["was"] || []).include?(at) }
      .map { |entry| entry["path"] }.sort.join(" or ")
  end

  # A value's kind as the table's former forms name it.
  # @param val [Object]
  # @return [String]
  def self.kind_of(val)
    case val
    when nil then "null"
    when Array then "list"
    when Hash then "map"
    when String then "string"
    when true, false then "boolean"
    when Numeric then "number"
    else "other"
    end
  end

  # The client's set of schemes, none where auth is off; `declared_set` either way.
  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  def self.auth_set(ctx)
    return nil if option(ctx, OPTION["auth.active"]) == false
    declared_set(ctx)
  end

  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  def self.declared_set(ctx)
    chosen = option(ctx, DERIVED["set"])
    return chosen unless chosen.nil?
    config = ctx.respond_to?(:config) ? ctx.config : nil
    sets = ProjectNameStruct.getprop(config, "sets")
    sets.is_a?(Array) && !sets.empty? ? sets[0] : nil
  end

  # A credential's value: what the secrets feature resolved, else the option's.
  # @param ctx [ProjectNameContext]
  # @param id [String, nil]
  # @return [Object]
  def self.held_option(ctx, id)
    return nil if id.nil?
    client = ctx.respond_to?(:client) ? ctx.client : nil
    secrets = client.nil? ? nil : client.instance_variable_get(:@_secrets)
    held = secrets.respond_to?(:credential) ? secrets.credential(id) : nil
    held.is_a?(String) && !held.empty? ? held : option(ctx, OPTION[id])
  end

  # Unused here, kept for a project's own code: the set's first scheme, a slot's option.
  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  def self.auth_scheme_of(ctx)
    return nil if option(ctx, OPTION["auth.active"]) == false
    declared_scheme_of(ctx)
  end

  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  def self.declared_scheme_of(ctx)
    first = (ProjectNameStruct.getprop(declared_set(ctx), "scheme") || [])[0]
    config = ctx.respond_to?(:config) ? ctx.config : nil
    schemes = ProjectNameStruct.getprop(config, "schemes")
    found = schemes.is_a?(Array) ?
      schemes.find { |s| ProjectNameStruct.getprop(first, "name") == ProjectNameStruct.getprop(s, "name") } : nil
    found.nil? ? first : found
  end

  # The id of the option a slot of a scheme reads; the credential's slot by default.
  # @param scheme [Hash, nil]
  # @param slot [String, nil]
  # @return [String, nil]
  def self.slot_id(scheme, slot = nil)
    slots = ProjectNameStruct.getprop(scheme, "slot")
    name = slot.nil? ? CREDENTIAL_SLOT[ProjectNameStruct.getprop(scheme, "kind").to_s] : slot
    id = slots.is_a?(Hash) && !name.nil? ? slots[name] : nil
    id.is_a?(String) ? id : nil
  end

  # @param ctx [ProjectNameContext]
  # @param scheme [Hash, nil]
  # @param slot [String, nil]
  # @return [Object]
  def self.slot_option(ctx, scheme, slot = nil)
    id = slot_id(scheme, slot)
    id.nil? ? nil : option(ctx, OPTION[id])
  end

  # Set at a path, even to nil.
  # @param node [Object]
  # @param path [String]
  # @return [Boolean]
  def self.present?(node, path)
    path.split(".").each do |key|
      return false unless node.is_a?(Hash) && node.key?(key)
      node = node[key]
    end
    true
  end
end
