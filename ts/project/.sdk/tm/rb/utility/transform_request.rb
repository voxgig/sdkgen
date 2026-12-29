# ProjectName SDK utility: transform_request
require_relative 'struct/voxgig_struct'
require_relative '../core/helpers'
require_relative 'param'
require_relative 'plain'
require_relative 'transform_response'
module ProjectNameUtilities
  # `$action` selects the point (see MakePoint); it is never an API field, so
  # the body is a copy without it. The caller's hash is left untouched.
  # @param reqdata [Object]
  # @return [Object]
  def self.strip_action(reqdata)
    omit_keys(reqdata, ["$action"])
  end

  # A header, cookie or query argument travels where PrepareHeaders or
  # PrepareQuery sends it, and a `path` one in the URL, so the body is built
  # from the request data without it, unless the point marks it as a field the
  # body keeps.
  # @param ctx [ProjectNameContext]
  # @return [Array<String>]
  def self.routed_arg_names(ctx)
    ["header", "cookie", "query", "path"].flat_map { |kind| call_args(ctx, kind) }.map(&:first)
      .reject { |name| field_arg?(ctx, name) }
  end

  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @return [Boolean]
  def self.field_arg?(ctx, name)
    ["header", "cookie", "query"].any? do |kind|
      defs = ctx.point ? ProjectNameStruct.getpath(ctx.point, "args.#{kind}") : nil
      defs.is_a?(Array) && defs.any? do |ad|
        ProjectNameStruct.getprop(ad, "name") == name && true == ProjectNameStruct.getprop(ad, "field")
      end
    end
  end

  # @param reqdata [Object]
  # @param names [Array<String>]
  # @return [Object]
  def self.omit_keys(reqdata, names)
    return reqdata unless reqdata.is_a?(Hash) && names.any? { |n| reqdata.key?(n) }
    reqdata.reject { |k, _| names.include?(k) }
  end

  FIELD_REF = /\A`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`\z/

  # The [original, canonical] name pairs of a request transform that maps each
  # top-level body field to one request data field; nil for any other shape.
  # @param reqform [Object]
  # @return [Array<Array(String, String)>, nil]
  def self.body_fields(reqform)
    return nil unless reqform.is_a?(Hash) && !reqform.empty?
    reqform.map do |key, val|
      ref = val.is_a?(String) ? FIELD_REF.match(val) : nil
      return nil if ref.nil?
      [key.to_s, ref[1]]
    end
  end

  # The request data with each field given only under its original name copied
  # to its canonical name, which the transform reads.
  # @param data [Object]
  # @param fields [Array<Array(String, String)>, nil]
  # @return [Object]
  def self.canonical_data(data, fields)
    return data unless fields && data.is_a?(Hash)
    out = data
    fields.each do |orig, canon|
      next unless orig != canon && data[canon].nil? && !data[orig].nil?
      out = data.dup if out.equal?(data)
      out[canon] = data[orig]
    end
    out
  end

  # The request data read the way the transform reads it, as a copy holding
  # each field of a flat transform under its canonical name only.
  # @param point [Hash, nil]
  # @param data [Object]
  # @return [Object]
  def self.canonical_request(point, data)
    fields = point ? body_fields(ProjectNameStruct.getpath(point, "transform.req")) : nil
    return data unless fields && data.is_a?(Hash)
    out = canonical_data(data, fields).dup
    canons = fields.map(&:last)
    fields.each { |orig, _| out.delete(orig) unless canons.include?(orig) }
    out
  end

  # A field the point neither sends nor routes keeps the name the caller gave.
  # @param ctx [ProjectNameContext]
  # @param data [Object]
  # @param body [Object]
  # @param fields [Array<Array(String, String)>, nil]
  # @return [Object]
  def self.pass_through(ctx, data, body, fields)
    kind = ctx.point ? ProjectNameStruct.getpath(ctx.point, "body.kind") : nil
    return body unless fields && data.is_a?(Hash) && body.is_a?(Hash) && !["form", "multipart"].include?(kind)
    known = point_names(ctx.point) + fields.flatten
    data.each do |key, val|
      next if body.key?(key) || known.include?(key) || key.to_s.start_with?("$")
      body[key] = val
    end
    body
  end

  # Every name, in either spelling, of a point's arguments and its id alias.
  # @param point [Hash, nil]
  # @return [Array<String>]
  def self.point_names(point)
    return [] unless point
    names = ["params", "header", "cookie", "query"].flat_map do |kind|
      defs = ProjectNameStruct.getpath(point, "args.#{kind}")
      defs.is_a?(Array) ? defs.flat_map { |ad| [ProjectNameStruct.getprop(ad, "name"), ProjectNameStruct.getprop(ad, "orig")] } : []
    end
    alias_map = ProjectNameStruct.getprop(point, "alias")
    names += alias_map.flat_map { |k, v| [k, v] } if alias_map.is_a?(Hash)
    names.select { |n| n.is_a?(String) }
  end

  # @param ctx [ProjectNameContext]
  # @return [Object]
  TransformRequest = ->(ctx) {
    spec = ctx.spec
    point = ctx.point
    spec.step = "reqform" if spec
    data = ProjectNameUtilities.omit_keys(ctx.reqdata, ProjectNameUtilities.routed_arg_names(ctx))
    # A hook may have set it.
    data = ProjectNameUtilities.record(data) || data
    transform = ProjectNameHelpers.to_map(ProjectNameStruct.getprop(point, "transform"))
    return ProjectNameUtilities.strip_action(data) unless transform
    reqform = ProjectNameStruct.getprop(transform, "req")
    return ProjectNameUtilities.strip_action(data) unless reqform
    path = ProjectNameUtilities.form_path(reqform)
    unless path.nil?
      # A copy, since a step or a hook may write into the body.
      return ProjectNameUtilities.strip_action(ProjectNameStruct.clone(ProjectNameStruct.getpath({ "reqdata" => data }, path)))
    end
    fields = ProjectNameUtilities.body_fields(reqform)
    body = ProjectNameStruct.transform({ "reqdata" => ProjectNameUtilities.canonical_data(data, fields) }, reqform)
    ProjectNameUtilities.strip_action(ProjectNameUtilities.pass_through(ctx, data, body, fields))
  }
end
