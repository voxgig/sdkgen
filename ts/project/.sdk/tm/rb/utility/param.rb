# ProjectName SDK utility: param
require_relative 'struct/voxgig_struct'
require_relative '../core/helpers'
require_relative 'option'
require_relative 'plain'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @param paramdef [Hash{String=>Object}] a ParamDef: one entry of a point's
  #   `args.params`, as the model declares it
  # @option paramdef [String] "name"
  # @option paramdef [String] "orig"
  # @option paramdef [String] "type"
  # @option paramdef [String] "kind"
  # @option paramdef [Boolean] "reqd"
  # @option paramdef [Object] "example" (optional)
  # @return [Object]
  Param = ->(ctx, paramdef) {
    key = paramdef["name"]

    akey = ProjectNameUtilities.param_alias(ctx.point, key)
    if ctx.spec && !akey.empty? &&
       ProjectNameStruct.getprop(ctx.reqmatch, key).nil? && ProjectNameStruct.getprop(ctx.match, key).nil?
      ctx.spec.alias_map[akey] = key
    end

    ProjectNameUtilities.param_value(ctx, ctx.point, key)
  }

  # The name a point gives a parameter in the call, if it renames it.
  # @param point [Hash, nil]
  # @param key [String]
  # @return [String]
  def self.param_alias(point, key)
    return "" unless point
    alias_map = ProjectNameHelpers.to_map(ProjectNameStruct.getprop(point, "alias"))
    ak = alias_map ? ProjectNameStruct.getprop(alias_map, key) : nil
    ak.is_a?(String) ? ak : ""
  end

  # The value the call or its entity gives a point's parameter, under its name
  # or the point's alias for it, else the client's default for a declared one.
  # @param ctx [ProjectNameContext]
  # @param point [Hash, nil]
  # @param key [String]
  # @return [Object]
  def self.param_value(ctx, point, key)
    akey = param_alias(point, key)

    val = ProjectNameStruct.getprop(ctx.reqmatch, key)
    val = ProjectNameStruct.getprop(ctx.match, key) if val.nil?
    val = ProjectNameStruct.getprop(ctx.reqmatch, akey) if val.nil? && !akey.empty?
    val = ProjectNameStruct.getprop(ctx.reqdata, key) if val.nil?
    val = ProjectNameStruct.getprop(ctx.data, key) if val.nil?

    if val.nil? && !akey.empty?
      val = ProjectNameStruct.getprop(ctx.reqdata, akey)
      val = ProjectNameStruct.getprop(ctx.data, akey) if val.nil?
    end

    if val.nil? && point
      pl = ProjectNameStruct.getpath(point, "args.params")
      pd = pl.is_a?(Array) ? pl.find { |p| key == ProjectNameStruct.getprop(p, "name") } : nil
      val = param_default(ctx, key, ProjectNameStruct.getprop(pd, "orig")) if pd
    end

    plain(val)
  end

  # The name a call gives an argument: the model's, unless only the other is given.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param other [String]
  # @return [String]
  def self.given_name(ctx, name, other)
    gives = lambda do |key|
      [ctx.reqmatch, ctx.reqdata, ctx.match, ctx.data].any? { |bag| !ProjectNameStruct.getprop(bag, key).nil? }
    end
    other.empty? || gives.call(name) || !gives.call(other) ? name : other
  end

  # The client's params option for a parameter, under the model's name for it,
  # else the API's.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param orig [String, nil]
  # @return [Object]
  def self.param_default(ctx, name, orig = nil)
    params = ProjectNameUtilities.option(ctx, OPTION["params"])

    val = ProjectNameStruct.getprop(params, name)
    val = ProjectNameStruct.getprop(params, orig) if val.nil? && orig.is_a?(String) && !orig.empty?

    val
  end

  # The model's names for each name the API gives a path parameter, sorted,
  # from every point the config declares. Derived once per config.
  # @param config [Hash, nil]
  # @return [Hash{String=>Array<String>}]
  def self.model_names(config)
    memo = @model_names_memo
    return memo[1] if !config.nil? && memo && memo[0].equal?(config)

    found = {}
    entities = ProjectNameStruct.getprop(config, "entity")
    (entities.is_a?(Hash) ? entities.values : []).each do |entity|
      ops = ProjectNameStruct.getprop(entity, "op")
      (ops.is_a?(Hash) ? ops.values : []).each do |op|
        points = ProjectNameStruct.getprop(op, "points")
        (points.is_a?(Array) ? points : []).each do |point|
          pl = ProjectNameStruct.getpath(point, "args.params")
          (pl.is_a?(Array) ? pl : []).each do |pd|
            name = ProjectNameStruct.getprop(pd, "name")
            orig = ProjectNameStruct.getprop(pd, "orig")
            next unless name.is_a?(String) && !name.empty? && orig.is_a?(String) && !orig.empty?
            (found[orig] ||= {})[name] = true
          end
        end
      end
    end

    names = found.transform_values { |named| named.keys.sort }
    @model_names_memo = [config, names].freeze
    names
  end

  # The client's params option for a placeholder of a direct call's path,
  # which has no point to name its parameter: under the first model name the
  # API's name stands for, in sorted order, that the option holds, else the
  # API's.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @return [Object]
  def self.direct_default(ctx, name)
    (model_names(ctx.config)[name] || []).each do |model|
      val = param_default(ctx, model)
      return val unless val.nil?
    end
    param_default(ctx, name)
  end

  # A direct call's path parameters: the call's own, and the client's params
  # option for each other placeholder its path names.
  # @param ctx [ProjectNameContext]
  # @param path [String]
  # @param params [Hash, nil]
  # @return [Hash]
  def self.direct_params(ctx, path, params)
    out = (params || {}).dup

    path.to_s.scan(/\{([^{}\/]+)\}/).each do |(name)|
      next unless out[name].nil?
      val = direct_default(ctx, name)
      out[name] = val unless val.nil?
    end

    out
  end

  # The arguments a point declares in one location, query or header, each
  # with the name it travels under, the value this call passes in its match or
  # else its data, and whether the entity's match holds that. It gives one only
  # to a call through a binary handle, which takes none of its own; no stored
  # data gives one.
  # @param ctx [ProjectNameContext]
  # @param kind [String]
  # @return [Array<Array(String, String, Object, Boolean)>]
  def self.call_args(ctx, kind)
    declared_args(ctx.point, kind).each_with_object([]) do |ad, out|
      name = ProjectNameStruct.getprop(ad, "name")
      next unless name.is_a?(String) && !name.empty?
      wire = ProjectNameStruct.getprop(ad, "orig")
      wire = name unless wire.is_a?(String) && !wire.empty?
      val = ProjectNameStruct.getprop(ctx.reqmatch || {}, name)
      val = ProjectNameStruct.getprop(ctx.reqdata || {}, name) if val.nil?
      val = plain(val)
      own = !val.nil?
      val = held_arg(ctx, ctx.point, ad) unless own
      out << [name, wire, val, !own && !val.nil?]
    end
  end

  # @param point [Hash, nil]
  # @param kind [String]
  # @return [Array<Hash>]
  def self.declared_args(point, kind)
    defs = point ? ProjectNameStruct.getpath(point, "args.#{kind}") : nil
    defs.is_a?(Array) ? defs : []
  end

  # The query parameter of a name: the one sent under it, else the one the model calls so.
  # @param point [Hash, nil]
  # @param name [String]
  # @return [Hash, nil]
  def self.query_arg(point, name)
    args = declared_args(point, "query")
    %w[orig name].each do |field|
      arg = args.find { |one| name == ProjectNameStruct.getprop(one, field) }
      return arg unless arg.nil?
    end
    nil
  end

  # Whether a binary handle, or an upload session, makes the call.
  # @param ctx [ProjectNameContext]
  # @return [Boolean]
  def self.through_handle?(ctx)
    ctx.respond_to?(:ctrl) && ctx.ctrl.respond_to?(:transfer) && !ctx.ctrl.transfer.nil?
  end

  # Whether a handle's read sends the entity's match as its data: any but a load.
  # @param ctx [ProjectNameContext]
  # @return [Boolean]
  def self.sends_match?(ctx)
    through_handle?(ctx) && ctx.ctrl.transfer["direction"] == "read" && ctx.op.name != "load"
  end

  # What the entity's match holds for an argument of a call through a handle,
  # by its name or the name it is sent by, unless that is another argument's
  # name.
  # @param ctx [ProjectNameContext]
  # @param point [Hash, nil]
  # @param arg [Hash]
  # @return [Object]
  def self.held_arg(ctx, point, arg)
    return nil unless through_handle?(ctx)
    held = ProjectNameStruct.getprop(ctx.match, ProjectNameStruct.getprop(arg, "name"))
    orig = ProjectNameStruct.getprop(arg, "orig")
    return plain(held) if !held.nil? || !orig.is_a?(String)
    taken = %w[params query header cookie].any? do |kind|
      declared_args(point, kind).any? { |one| orig == ProjectNameStruct.getprop(one, "name") }
    end
    taken ? nil : plain(ProjectNameStruct.getprop(ctx.match, orig))
  end

  # That or, for a query argument, what the client's params option gives.
  # @param ctx [ProjectNameContext]
  # @param point [Hash, nil]
  # @param kind [String]
  # @param arg [Hash]
  # @return [Object]
  def self.handle_arg(ctx, point, kind, arg)
    held = held_arg(ctx, point, arg)
    return held unless held.nil? && "query" == kind && through_handle?(ctx)
    param_default(ctx, ProjectNameStruct.getprop(arg, "name"), ProjectNameStruct.getprop(arg, "orig"))
  end
end
