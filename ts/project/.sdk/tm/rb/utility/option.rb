# ProjectName SDK utility: option
require 'set'
require_relative 'struct/voxgig_struct'
require_relative '../schema'

module ProjectNameUtilities
  OPTION = ProjectNameSchema::OPTION

  # The names a comma-separated allow option lists, upper-cased.
  # @param names [Object]
  # @return [Set<String>]
  def self.allow_set(names)
    return Set.new unless names.is_a?(String)
    Set.new(names.split(",").map { |name| name.strip.upcase }.reject(&:empty?))
  end

  # @param names [Set<String>, nil]
  # @param item [Object]
  # @return [Boolean]
  def self.allows(names, item)
    item.is_a?(String) && !names.nil? && names.include?(item.upcase)
  end

  # Each option in slot order, then what make_options derives, in the slots after.
  OPTION_ENTRIES = OPTION.values.sort_by { |entry| entry["slot"].to_i }.freeze
  OPTION_SIZE = OPTION_ENTRIES.length

  DERIVED = {
    "featureorder" => { "slot" => OPTION_SIZE },
    "testmode" => { "slot" => OPTION_SIZE + 1 },
    "scheme" => { "slot" => OPTION_SIZE + 2 },
    "allowmethod" => { "slot" => OPTION_SIZE + 3,
                       "derive" => ->(options) { allow_set(ProjectNameStruct.getpath(options, OPTION["allow.method"]["path"])) } },
    "allowop" => { "slot" => OPTION_SIZE + 4,
                   "derive" => ->(options) { allow_set(ProjectNameStruct.getpath(options, OPTION["allow.op"]["path"])) } },
  }.freeze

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
    options = client.options_map if options.nil? && client.respond_to?(:options_map)
    return entry["derive"].call(options) unless entry["derive"].nil?
    return entry["default"] if entry["active"] == false
    entry["path"].nil? ? nil : ProjectNameStruct.getpath(options, entry["path"])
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
    feature_option(ctx, "secrets", "active") == true
  end

  # A context holding an options map and nothing else.
  OptionsOnly = Struct.new(:options)

  # A feature's options in the shape its own model declares, wherever a project sets them.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @return [Hash]
  def self.feature_options(ctx, name)
    given = ProjectNameStruct.getprop(option(ctx, OPTION["feature"]), name)
    out = given.is_a?(Hash) ? given.dup : {}
    own = OPTION_FEATURE[name]
    unless own.nil?
      prefix = "#{OPTION["feature"]["path"]}.#{name}."
      # Every moved key goes before any is restored, since options may swap paths.
      own.each do |key, entry|
        path = entry["path"]
        out.delete(path[prefix.length..].split(".")[0]) if path.start_with?(prefix) && path != prefix + key
      end
      own.each do |key, entry|
        val = option(ctx, entry)
        out[key] = val unless val.nil?
      end
    end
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
    table.concat(derived.values_at("featureorder", "testmode", "scheme", "allowmethod", "allowop"))
  end

  # Where a caller set a moved or retired option: the first, by id.
  # @param opts [Hash]
  # @return [Array(Hash, String, Boolean), nil]
  def self.refused_option(opts)
    OPTION_ENTRIES.each do |entry|
      entry["was"].each do |at|
        return [entry, at, true] if present?(opts, at)
      end
      return [entry, entry["path"], false] if !entry["retired"].nil? && present?(opts, entry["path"])
    end
    nil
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
