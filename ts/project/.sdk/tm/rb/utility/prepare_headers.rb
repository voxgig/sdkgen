# ProjectName SDK utility: prepare_headers
require 'uri'
require_relative 'struct/voxgig_struct'
require_relative 'param'
require_relative 'media'
require_relative 'clean'
require_relative 'option'
require_relative 'make_url'
require_relative 'plain'
module ProjectNameUtilities
  # The form style of a cookie parameter: a list repeats the name, a map sends
  # its own keys, and every value is percent-encoded.
  # @param wire [String]
  # @param val [Object]
  # @return [String]
  def self.cookie_pair(wire, val)
    esc = ->(v) { ProjectNameStruct.escurl(ProjectNameUtilities.utf8(ProjectNameUtilities.wire_text(v))) }
    pairs = if ProjectNameStruct.islist(val)
      val.map { |item| "#{wire}=#{esc.call(item)}" }
    elsif ProjectNameStruct.ismap(val)
      ProjectNameStruct.keysof(val).map { |key| "#{esc.call(key)}=#{esc.call(val[key])}" }
    else
      ["#{wire}=#{esc.call(val)}"]
    end
    pairs.join("; ")
  end
  # @param ctx [ProjectNameContext]
  # @return [Hash]
  PrepareHeaders = ->(ctx) {
    out = ProjectNameUtilities.header_map(ProjectNameUtilities.option(ctx, OPTION["headers"])) || {}
    # A call's own headers replace the client's of the same name, whatever its case.
    call = ProjectNameUtilities.call_headers(ctx)
    if call.is_a?(Hash)
      CleanSupport.add_sensitive(ctx, { "headers" => call })
      call.each do |name, val|
        ProjectNameUtilities.drop_headers(out, [name.to_s.downcase])
        out[name] = val unless val.nil?
      end
    end
    out = ProjectNameUtilities.media_headers(ctx.point, out)
    # A header argument replaces a default of the same name, whatever its case.
    ProjectNameUtilities.carried_args(ctx, "header").each do |_name, orig, val|
      wire = orig.downcase
      ProjectNameUtilities.drop_headers(out, [wire])
      out[wire] = ProjectNameUtilities.header_text(wire, val)
    end
    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a same-named cookie the caller's headers send.
    sent = ProjectNameUtilities.carried_args(ctx, "cookie")
    unless sent.empty?
      names = sent.flat_map do |_name, orig, val|
        ProjectNameStruct.ismap(val) ? ProjectNameStruct.keysof(val).map { |k| ProjectNameStruct.escurl(ProjectNameUtilities.utf8(k)) } : [orig]
      end
      pairs = sent.map { |_name, orig, val| ProjectNameUtilities.cookie_pair(orig, val) }.reject(&:empty?)
      ProjectNameUtilities.set_cookies(out, ProjectNameUtilities.sent_cookies(out, names) + pairs)
    end
    # One cookie header goes out, however often the caller spells its name.
    if 1 < out.keys.count { |key| "cookie" == key.to_s.downcase }
      ProjectNameUtilities.set_cookies(out, ProjectNameUtilities.sent_cookies(out, []))
    end
    out
  }

  # The headers a call passes itself, each value as the text that goes out.
  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  def self.call_headers(ctx)
    header_map(ctx.respond_to?(:ctrl) && ctx.ctrl.respond_to?(:headers) ? ctx.ctrl.headers : nil)
  end

  # The arguments a call gives in its headers or cookies, each with its wire name.
  # One that the entity's match holds gives way to the call's own headers.
  # @param ctx [ProjectNameContext]
  # @param kind [String]
  # @return [Array<Array(String, String, Object)>]
  def self.carried_args(ctx, kind)
    call = call_headers(ctx)
    own = cookie_names(sent_cookies(call, []))
    own += call.keys.map { |name| placed("header", name) } if call.is_a?(Hash)
    call_args(ctx, kind)
      .reject { |_name, wire, val, held| val.nil? || held && own.include?(placed(kind, wire)) }
      .map { |arg| arg.first(3) }
  end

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

  # The cookies these headers send, however the header is spelled, less the named ones.
  # @param headers [Hash, nil]
  # @param names [Array<String>]
  # @return [Array<String>]
  def self.sent_cookies(headers, names)
    return [] unless headers.is_a?(Hash)
    headers.select { |key, val| "cookie" == key.to_s.downcase && val.is_a?(String) }
      .values.flat_map { |val| cookie_keep(val, names) }
  end

  # @param headers [Hash]
  # @param cookies [Array<String>]
  def self.set_cookies(headers, cookies)
    drop_headers(headers, ["cookie"])
    headers["cookie"] = cookies.join("; ") unless cookies.empty?
  end

  # @param headers [Hash, nil]
  # @param names [Array<String>] in lower case
  def self.drop_headers(headers, names)
    headers.delete_if { |key, _| names.include?(key.to_s.downcase) } if headers.is_a?(Hash)
  end

  # The control of a direct call, with the headers it passes beside it over the control's own.
  # @param fetchargs [Hash, ArgumentError]
  # @return [Hash]
  def self.direct_ctrl(fetchargs)
    return {} unless fetchargs.is_a?(Hash)
    ctrl = (fetchargs["ctrl"] || {}).dup
    own = fetchargs["headers"]
    if own.is_a?(Hash)
      headers = header_map(ctrl["headers"]) || {}
      drop_headers(headers, own.keys.map { |name| name.to_s.downcase })
      ctrl["headers"] = headers.merge(own)
    end
    ctrl
  end

  # A name after the place it is sent in. A header's has no case; a cookie's
  # and a query parameter's have one.
  # @param where [String]
  # @param name [Object]
  # @return [String]
  def self.placed(where, name)
    "#{where}:#{"header" == where ? name.to_s.downcase : name}"
  end

  # @param pair [String]
  # @return [Array(String, String)]
  def self.parted(pair)
    name, value = pair.split("=", 2)
    [name.to_s.strip, value.to_s.strip]
  end

  # @param text [String]
  # @return [String]
  def self.unescaped(text)
    URI.decode_www_form_component(text.gsub("+", "%2B"))
  rescue ArgumentError
    text
  end

  # @param path [Object]
  # @return [Array<Array(String, String)>]
  def self.path_query(path)
    query = path.is_a?(String) ? PartUrl.call(path)[1].delete_prefix("?") : ""
    query.split("&").reject(&:empty?).map do |pair|
      name, value = parted(pair)
      [unescaped(name), value]
    end
  end

  # @param cookies [Array<String>]
  # @return [Array<String>]
  def self.cookie_names(cookies)
    cookies.map { |cookie| placed("cookie", parted(cookie)[0]) }
  end

  # @param headers [Hash, nil]
  # @param query [Hash, nil]
  # @param path [Object]
  # @return [Array<String>]
  def self.names_in(headers, query, path)
    given = ->(bag) { bag.is_a?(Hash) ? bag.compact.keys : [] }
    given.call(headers).map { |name| placed("header", name) } +
      cookie_names(sent_cookies(headers, [])) +
      (given.call(query) + path_query(path).map(&:first)).map { |name| placed("query", name) }
  end

  # The names a call passes itself: in its headers, its declared header and
  # cookie arguments, the query of a direct call or of the path, and the headers
  # that its link states. A query argument gives way to the client's credential:
  # the types name it, so a call may pass a placeholder there.
  # @param ctx [ProjectNameContext]
  # @return [Array<String>]
  def self.own_names(ctx)
    cookies = carried_args(ctx, "cookie").map { |_name, wire, val| cookie_pair(wire, val) }
    direct = (ctx.respond_to?(:out) && ctx.out.is_a?(Hash) ? ctx.out["direct"] : nil) || {}
    carried_args(ctx, "header").map { |_name, wire, _val| placed("header", wire) } +
      cookie_names(cookie_keep(cookies.join(";"), [])) +
      names_in(call_headers(ctx), direct["query"], direct["path"] || ProjectNameStruct.getprop(ctx.point, "orig")) +
      names_in(direct["headers"], nil, nil)
  end

  # @param ctx [ProjectNameContext]
  # @return [Array<String>]
  def self.sent_names(ctx)
    names_in(ctx.spec.headers, ctx.spec.query, ctx.spec.path)
  end

  # @param ctx [ProjectNameContext]
  # @param schemes [Array<Hash>]
  # @param lone [Boolean]
  # @return [Array<String>]
  def self.scheme_names(ctx, schemes, lone)
    asked = lone ? option(ctx, OPTION["auth.name"]) : nil
    schemes.flat_map do |scheme|
      auth = ProjectNameStruct.getprop(scheme, "auth")
      where = ProjectNameStruct.getprop(auth, "in") || "header"
      names = [ProjectNameStruct.getprop(auth, "name"), asked]
      if "hmac" == ProjectNameStruct.getprop(scheme, "kind")
        where, names = "header", [ProjectNameStruct.getpath(scheme, "hmac.header")]
      end
      names.select { |name| name.is_a?(String) && !name.empty? }.map { |name| placed(where, name) }
    end
  end

  # @param set [Hash, nil]
  # @return [Array<Hash>]
  def self.set_schemes(set)
    schemes = ProjectNameStruct.getprop(set, "scheme")
    schemes.is_a?(Array) ? schemes : []
  end

  # @param ctx [ProjectNameContext]
  # @return [Array<Hash>]
  def self.config_sets(ctx)
    sets = ProjectNameStruct.getprop(ctx.config, "sets")
    sets.is_a?(Array) ? sets : []
  end

  # The names these sets and the client's own send a credential under.
  # @param ctx [ProjectNameContext]
  # @param sets [Array<Hash>]
  # @return [Array<String>]
  def self.credential_names(ctx, sets)
    schemes = set_schemes(declared_set(ctx))
    scheme_names(ctx, schemes, 1 == schemes.length) +
      scheme_names(ctx, sets.flat_map { |set| set_schemes(set) }, false)
  end

  # Takes these names out of the headers, and returns those of query parameters.
  # @param headers [Hash, nil]
  # @param names [Array<String>]
  # @return [Array<String>]
  def self.take_out(headers, names)
    sent_in = ->(where) { names.filter_map { |name| name.delete_prefix("#{where}:") if name.start_with?("#{where}:") } }
    drop_headers(headers, sent_in.call("header"))
    cookies = sent_cookies(headers, sent_in.call("cookie"))
    set_cookies(headers, cookies) if cookies.length < sent_cookies(headers, []).length
    sent_in.call("query")
  end

  # Beside a credential of the client's, what the caller set under a scheme's
  # name stays only where the call passes it or its scheme lacks a credential.
  # @param ctx [ProjectNameContext]
  # @param headers [Hash, nil]
  # @param own [Array<String>]
  # @param lacking [Array<Hash>]
  # @return [Array<String>] the query parameters that go
  def self.drop_caller(ctx, headers, own, lacking)
    lone = 1 == set_schemes(declared_set(ctx)).length
    take_out(headers, credential_names(ctx, config_sets(ctx).first(1)) - own - scheme_names(ctx, lacking, lone))
  end

  # @param ctx [ProjectNameContext]
  # @param names [Array<String>]
  # @param where [String]
  # @param name [String]
  # @param values [Array<Object>]
  def self.register_named(ctx, names, where, name, *values)
    return unless names.include?(placed(where, name))
    values.compact.each { |val| ctx.utility.clean_add.call(ctx, ProjectNameUtilities.wire_text(val)) }
  end

  # A value the caller sends under a scheme's name is a credential: a redirect
  # to another origin and a cleaned copy drop only what the registry knows. A
  # parameter the call does not pass itself may yet give way to what the
  # secrets feature resolves, so that feature registers those it leaves.
  # @param ctx [ProjectNameContext]
  # @param own [Array<String>]
  def self.register_caller(ctx, own)
    names = credential_names(ctx, config_sets(ctx))
    spec = ctx.spec
    (spec.headers || {}).each { |name, val| register_named(ctx, names, "header", name, val) }
    sent_cookies(spec.headers, []).each do |cookie|
      name, value = parted(cookie)
      register_named(ctx, names, "cookie", name, value, unescaped(value))
    end
    resolves = true == feature_option(ctx, "secrets", "active")
    (spec.query || {}).each do |name, val|
      register_named(ctx, names, "query", name, val) if !resolves || own.include?(placed("query", name))
    end
    register_query(ctx, spec.path, spec.params)
  end

  # Registers what the query of a URL or a path carries under a scheme's name.
  # @param ctx [ProjectNameContext]
  # @param url [String]
  # @param params [Hash, nil]
  def self.register_query(ctx, url, params = nil)
    names = credential_names(ctx, config_sets(ctx))
    path_query(url).each do |name, value|
      param = value[/\A\{(.*)\}\z/, 1]
      if param.nil?
        register_named(ctx, names, "query", name, value, unescaped(value))
      else
        register_named(ctx, names, "query", name, ProjectNameStruct.getprop(params, param))
      end
    end
  end
end
