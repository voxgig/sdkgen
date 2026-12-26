# ProjectName SDK utility: prepare_headers
require_relative 'struct/voxgig_struct'
require_relative 'param'
require_relative 'media'
require_relative 'clean'
require_relative 'option'
module ProjectNameUtilities
  # The form style of a cookie parameter: a list repeats the name, a map sends
  # its own keys, and every value is percent-encoded.
  # @param wire [String]
  # @param val [Object]
  # @return [String]
  def self.cookie_pair(wire, val)
    esc = ->(v) { ProjectNameStruct.escurl(ProjectNameStruct.stringify(v)) }
    pairs = if ProjectNameStruct.islist(val)
      val.map { |item| "#{wire}=#{esc.call(item)}" }
    elsif ProjectNameStruct.ismap(val)
      ProjectNameStruct.keysof(val).map { |key| "#{ProjectNameStruct.escurl(key)}=#{esc.call(val[key])}" }
    else
      ["#{wire}=#{esc.call(val)}"]
    end
    pairs.join("; ")
  end
  # @param ctx [ProjectNameContext]
  # @return [Hash]
  PrepareHeaders = ->(ctx) {
    headers = ProjectNameUtilities.option(ctx, OPTION["headers"])
    out = headers ? ProjectNameStruct.clone(headers) : {}
    out = {} unless out.is_a?(Hash)
    # A call's own headers replace the client's of the same name, whatever its case.
    call = ctx.ctrl.respond_to?(:headers) ? ctx.ctrl.headers : nil
    if call.is_a?(Hash)
      CleanSupport.add_sensitive(ctx, { "headers" => call })
      call.each do |name, val|
        ProjectNameUtilities.drop_headers(out, [name.to_s.downcase])
        out[name] = val unless val.nil?
      end
    end
    out = ProjectNameUtilities.media_headers(ctx.point, out)
    # A header argument replaces a default of the same name, whatever its case.
    ProjectNameUtilities.call_args(ctx, "header").each do |_name, orig, val|
      next if val.nil?
      wire = orig.downcase
      ProjectNameUtilities.drop_headers(out, [wire])
      out[wire] = ProjectNameStruct.stringify(val)
    end
    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a cookie of the same name among those the
    # caller's headers already send.
    sent = ProjectNameUtilities.call_args(ctx, "cookie").reject { |_name, _orig, val| val.nil? }
    unless sent.empty?
      names = sent.flat_map do |_name, orig, val|
        ProjectNameStruct.ismap(val) ? ProjectNameStruct.keysof(val).map { |k| ProjectNameStruct.escurl(k) } : [orig]
      end
      kept = []
      out.keys.select { |k| k.is_a?(String) && k.downcase == "cookie" }.each do |k|
        given = out.delete(k)
        next unless given.is_a?(String)
        kept.concat(ProjectNameUtilities.cookie_keep(given, names))
      end
      sent.each do |_name, orig, val|
        pair = ProjectNameUtilities.cookie_pair(orig, val)
        kept << pair unless pair.empty?
      end
      out["cookie"] = kept.join("; ") unless kept.empty?
    end
    out
  }

  # The caller's cookie pieces with the named cookies removed: a cookie is one
  # ;-delimited piece, whatever its value holds.
  # @param header [String]
  # @param names [Array<String>]
  # @return [Array<String>]
  def self.cookie_keep(header, names)
    header.split(";").each_with_object([]) do |piece, kept|
      cookie = piece.strip
      kept << cookie unless cookie.empty? || names.include?(cookie.split("=", 2)[0].to_s.strip)
    end
  end

  # @param headers [Hash, nil]
  # @param names [Array<String>] in lower case
  def self.drop_headers(headers, names)
    headers.delete_if { |key, _| names.include?(key.to_s.downcase) } if headers.is_a?(Hash)
  end

  # The control of a direct call, with the headers it passes beside it over the control's own.
  # @param fetchargs [Hash, nil]
  # @return [Hash]
  def self.direct_ctrl(fetchargs)
    ctrl = (ProjectNameHelpers.to_map(ProjectNameStruct.getprop(fetchargs, "ctrl")) || {}).dup
    own = ProjectNameStruct.getprop(fetchargs, "headers")
    if own.is_a?(Hash)
      headers = (ProjectNameHelpers.to_map(ctrl["headers"]) || {}).dup
      drop_headers(headers, own.keys.map { |name| name.to_s.downcase })
      ctrl["headers"] = headers.merge(own)
    end
    ctrl
  end

  # The lower-case names of the headers a call passes itself.
  # @param ctx [ProjectNameContext]
  # @return [Array<String>]
  def self.own_headers(ctx)
    args = call_args(ctx, "header").reject { |arg| arg[2].nil? }.map { |arg| arg[1] }
    call = ctx.respond_to?(:ctrl) && ctx.ctrl.respond_to?(:headers) ? ctx.ctrl.headers : nil
    (args + (call.is_a?(Hash) ? call.compact.keys : [])).map { |name| name.to_s.downcase }
  end

  # The lower-case names of the headers the schemes send a credential in.
  # @param ctx [ProjectNameContext]
  # @param schemes [Array<Hash>]
  # @param lone [Boolean]
  # @return [Array<String>]
  def self.scheme_headers(ctx, schemes, lone)
    asked = lone ? option(ctx, OPTION["auth.name"]) : nil
    names = schemes.flat_map do |scheme|
      next [ProjectNameStruct.getpath(scheme, "hmac.header")] if "hmac" == ProjectNameStruct.getprop(scheme, "kind")
      auth = ProjectNameStruct.getprop(scheme, "auth")
      "header" == (ProjectNameStruct.getprop(auth, "in") || "header") ?
        [ProjectNameStruct.getprop(auth, "name"), asked] : []
    end
    names.select { |name| name.is_a?(String) && !name.empty? }.map(&:downcase)
  end

  # Beside a credential of the client's, a caller's header under a scheme's
  # name stays only where the call passes it or its scheme lacks a credential.
  # @param ctx [ProjectNameContext]
  # @param headers [Hash, nil]
  # @param own [Array<String>]
  # @param lacking [Array<Hash>]
  def self.drop_caller_headers(ctx, headers, own, lacking)
    lone = 1 == set_schemes(declared_set(ctx)).length
    drop_headers(headers, set_headers(ctx) - own - scheme_headers(ctx, lacking, lone))
  end

  # The lower-case names the API's first set and the client's set send under.
  # @param ctx [ProjectNameContext]
  # @return [Array<String>]
  def self.set_headers(ctx)
    schemes = set_schemes(declared_set(ctx))
    first = set_schemes(ProjectNameStruct.getpath(ctx.config, "sets.0"))
    scheme_headers(ctx, first, false) + scheme_headers(ctx, schemes, 1 == schemes.length)
  end

  # A redirect to another origin drops only the headers the registry knows.
  # @param ctx [ProjectNameContext]
  def self.register_headers(ctx)
    sets = ProjectNameStruct.getprop(ctx.config, "sets")
    names = set_headers(ctx) +
      scheme_headers(ctx, sets.is_a?(Array) ? sets.flat_map { |set| set_schemes(set) } : [], false)
    headers = ctx.spec&.headers
    return unless headers.is_a?(Hash)
    headers.each do |name, val|
      next if val.nil? || !names.include?(name.to_s.downcase)
      ctx.utility.clean_add.call(ctx, ProjectNameStruct.stringify(val))
    end
  end

  # @param set [Hash, nil]
  # @return [Array<Hash>]
  def self.set_schemes(set)
    schemes = ProjectNameStruct.getprop(set, "scheme")
    schemes.is_a?(Array) ? schemes : []
  end
end
