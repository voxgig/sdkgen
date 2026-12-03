# ProjectName SDK utility: param
require_relative 'struct/voxgig_struct'
require_relative '../core/helpers'
module ProjectNameUtilities
  Param = ->(ctx, paramdef) {
    pt = ProjectNameStruct.typify(paramdef)
    key = if (ProjectNameStruct::T_string & pt) > 0
            paramdef
          else
            k = ProjectNameStruct.getprop(paramdef, "name")
            k.is_a?(String) ? k : ""
          end

    akey = ProjectNameUtilities.param_alias(ctx.point, key)
    if ctx.spec && !akey.empty? &&
       ProjectNameStruct.getprop(ctx.reqmatch, key).nil? && ProjectNameStruct.getprop(ctx.match, key).nil?
      ctx.spec.alias_map[akey] = key
    end

    ProjectNameUtilities.param_value(ctx, ctx.point, key)
  }

  # The name a point gives a parameter in the call, if it renames it.
  def self.param_alias(point, key)
    return "" unless point
    alias_map = ProjectNameHelpers.to_map(ProjectNameStruct.getprop(point, "alias"))
    ak = alias_map ? ProjectNameStruct.getprop(alias_map, key) : nil
    ak.is_a?(String) ? ak : ""
  end

  # The value the call or its entity gives a point's parameter, under its name
  # or the point's alias for it, else the client's default for a declared one.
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

    val
  end

  # The client's params option for a parameter, under the model's name for it,
  # else the API's.
  def self.param_default(ctx, name, orig = nil)
    params = ProjectNameStruct.getprop(ctx.options, "params")

    val = ProjectNameStruct.getprop(params, name)
    val = ProjectNameStruct.getprop(params, orig) if val.nil? && orig.is_a?(String) && !orig.empty?

    val
  end

  # A direct call's path parameters: the call's own, and the client's params
  # option for each other placeholder its path names.
  def self.direct_params(ctx, path, params)
    out = (params || {}).dup

    path.to_s.scan(/\{([^{}\/]+)\}/).each do |(name)|
      next unless out[name].nil?
      val = param_default(ctx, name)
      out[name] = val unless val.nil?
    end

    out
  end

  # The arguments a point declares in one location, query or header, each
  # with the name it travels under and the value this call passes in its
  # match or else its data. Unlike a path parameter, the entity's stored match
  # and data never supply one.
  def self.call_args(ctx, kind)
    defs = ctx.point ? ProjectNameStruct.getpath(ctx.point, "args.#{kind}") : nil
    return [] unless defs.is_a?(Array)
    defs.each_with_object([]) do |ad, out|
      name = ProjectNameStruct.getprop(ad, "name")
      next unless name.is_a?(String) && !name.empty?
      wire = ProjectNameStruct.getprop(ad, "orig")
      wire = name unless wire.is_a?(String) && !wire.empty?
      val = ProjectNameStruct.getprop(ctx.reqmatch || {}, name)
      val = ProjectNameStruct.getprop(ctx.reqdata || {}, name) if val.nil?
      out << [name, wire, val]
    end
  end
end
