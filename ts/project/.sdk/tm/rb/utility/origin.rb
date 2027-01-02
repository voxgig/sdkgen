# ProjectName SDK utility: origin
require 'uri'
require_relative 'struct/voxgig_struct'
require_relative 'option'
require_relative 'plain'
require_relative 'transfer'

module ProjectNameUtilities
  DEFAULT_PORT = { "http" => 80, "https" => 443 }.freeze

  SERVER_VARIABLE = /\{([^{}]+)\}/
  # A variable that opens the URL stands for its origin, as apidef reads it.
  ORIGIN_VARIABLE = %r{\A\{[^{}]+\}(\z|[/?#])}

  # Scheme, host and port, a scheme's own port left out; empty for text that
  # names no host.
  # @param url [Object]
  # @return [String]
  def self.origin_of(url)
    return "" unless url.is_a?(String)
    uri = URI.parse(url)
    scheme = uri.scheme.to_s.downcase
    host = uri.host.to_s.downcase
    return "" if scheme.empty? || host.empty?
    port = uri.port
    return "" if port.is_a?(Integer) && 65535 < port
    shown = port.nil? || port == DEFAULT_PORT[scheme] ? "" : ":#{port}"
    "#{scheme}://#{host}#{shown}"
  rescue URI::Error, ArgumentError, TypeError
    ""
  end

  # A reference against the URL it was read at, by RFC 3986. Ruby's own join can keep the
  # base's port, user name and password for one that names a host of its own.
  # @param base [String, URI::Generic]
  # @param reference [String]
  # @return [URI::Generic]
  def self.joined(base, reference)
    from = URI(base)
    from.merge(reference.match?(%r{\A//[^/?#]}) ? "#{from.scheme}:#{reference}" : reference)
  end

  # The origins a link declares for itself; the model's bn.link.origins.
  # @param link [Hash, nil]
  # @return [Array]
  def self.link_origins(link = nil)
    origins = link.is_a?(Hash) ? link["origins"] : nil
    origins.is_a?(Array) ? origins : []
  end

  # @param value [Object]
  # @return [String]
  def self.origin_text(value)
    value.is_a?(String) ? value : ""
  end

  # @param map [Object]
  # @param name [String]
  # @return [String]
  def self.origin_own(map, name)
    map.is_a?(Hash) && map.key?(name) ? origin_text(map[name]) : ""
  end

  # A point's server as the client reaches it: each variable at the caller's
  # value by its name, else its default, else, in test mode, a stand-in.
  # @param ctx [ProjectNameContext, nil]
  # @param server [Hash]
  # @return [Hash] "url" and the names left "missing"
  def self.server_url(ctx, server)
    given = ProjectNameStruct.getprop(option(ctx, DERIVED["server"]), "variable")
    testmode = option(ctx, DERIVED["testmode"]) == true
    variables = ProjectNameStruct.getprop(server, "variables")
    missing = []
    declared = origin_text(ProjectNameStruct.getprop(server, "template"))
    declared = origin_text(ProjectNameStruct.getprop(server, "url")) if declared.empty?
    url = declared.gsub(SERVER_VARIABLE) do |whole|
      name = Regexp.last_match(1)
      value = origin_own(given, name)
      value = origin_own(variables, name) if value.empty?
      if !value.empty?
        value
      elsif testmode
        "test-#{name}"
      else
        missing << name
        whole
      end
    end
    return { "url" => url, "missing" => missing } unless missing.empty?
    if declared.match?(ORIGIN_VARIABLE) && !url.match?(%r{\A([a-z][a-z0-9+.-]*:)?//}i) && !url.start_with?("/")
      url = "https://#{url}"
    end
    base = origin_text(option(ctx, OPTION["base"]))
    if !url.empty? && !url.match?(/\A[a-z][a-z0-9+.-]*:/i) && !base.empty?
      begin
        url = joined(base, url).to_s
      rescue URI::Error, ArgumentError
        nil
      end
    end
    { "url" => url, "missing" => missing }
  end

  # The API's origins: the client's base, a server the point declares, an
  # origin the link declares, and, without a base, a direct() call's URL. A
  # server with a variable left names none.
  # @param ctx [ProjectNameContext, nil]
  # @param url [Object]
  # @param link [Hash, nil]
  # @return [Boolean]
  def self.api_origin?(ctx, url, link = nil)
    origin = origin_of(url)
    return false if origin.empty?
    base = option(ctx, OPTION["base"])
    point = ctx.respond_to?(:point) ? ctx.point : nil
    servers = ProjectNameStruct.getprop(point, "servers")
    filled = (servers.is_a?(Array) ? servers : []).map { |server| server_url(ctx, server) }
      .select { |server| server["missing"].empty? }.map { |server| server["url"] }
    out = ctx.respond_to?(:out) && ctx.out.is_a?(Hash) ? ctx.out : {}
    direct = origin_text(base).empty? ? ProjectNameStruct.getprop(out["direct"], "path") : nil
    ([base] + filled + link_origins(link) + [direct]).any? do |declared|
      declared.is_a?(String) && !declared.match?(/[{}]/) && origin == origin_of(declared)
    end
  end

  # The link whose URL a transfer is at: its definition's, else its call's.
  # @param ctx [ProjectNameContext, nil]
  # @param fetchdef [Object]
  # @return [Hash, nil]
  def self.link_of(ctx, fetchdef = nil)
    transfer = (fetchdef.is_a?(Hash) ? fetchdef["transfer"] : nil) || call_transfer(ctx)
    transfer.is_a?(Hash) ? transfer["link"] : nil
  end

  # A bare request's "bare" key holds its URL, method and headers as built,
  # and bare_request records the same on its call, so a wrapper that rebuilds
  # the definition does not lose it. No wrapper signs it or adds to it, and it
  # is refused unless all three still read as built.
  # @param url [String]
  # @param fetchdef [Hash]
  # @return [Hash]
  def self.mark_bare(url, fetchdef)
    fetchdef["bare"] = {
      "url" => url,
      "method" => bare_method(fetchdef),
      "headers" => (header_record(fetchdef["headers"]) || {}).freeze,
    }.freeze
    fetchdef
  end

  # @param fetchdef [Object]
  # @return [Boolean]
  def self.bare?(fetchdef)
    fetchdef.is_a?(Hash) && fetchdef["bare"].is_a?(Hash)
  end

  # The client's own tls trust judges the API's origins, and where a request
  # that is not bare began.
  # @param ctx [ProjectNameContext, nil]
  # @param url [String]
  # @param first [String]
  # @param fetchdef [Object]
  # @return [Boolean]
  def self.trust_holds?(ctx, url, first, fetchdef)
    (!bare?(fetchdef) && origin_of(first) == origin_of(url)) || api_origin?(ctx, url, link_of(ctx, fetchdef))
  end

  # The record of a bare request: its definition's, else its call's latest for
  # the URL, an ended one too: an attempt given up on can still come. One to
  # neither such a URL nor one of the API's origins is bare with its URL changed.
  # @param ctx [ProjectNameContext, nil]
  # @param url [String]
  # @param fetchdef [Object]
  # @return [Hash, nil]
  def self.bare_of(ctx, url, fetchdef)
    return fetchdef["bare"] if bare?(fetchdef)
    out = ctx.respond_to?(:out) && ctx.out.is_a?(Hash) ? ctx.out : {}
    live, ended = [out["bare"], out["bared"]].map { |list| list.is_a?(Array) ? list : [] }
    calls = (ended + live).reverse
    same = calls.find { |record| url == record["url"] }
    return same if !same.nil? || calls.empty?
    ours = api_origin?(ctx, url, link_of(ctx, fetchdef)) || (live.empty? && origin_of(url).empty?)
    ours ? nil : calls[0]
  end

  # @param fetchdef [Hash]
  # @return [String]
  def self.bare_method(fetchdef)
    method = fetchdef["method"].to_s.upcase
    method.empty? ? "GET" : method
  end

  # The transport sends the text of each value its headers yield that is not
  # nil, under the name lower-cased, so a name spelled twice is read joined,
  # in the order given.
  # @param headers [Object]
  # @return [Hash, nil]
  def self.header_record(headers)
    return {} if headers.nil? || headers == false
    return nil unless headers.respond_to?(:each)
    out = {}
    headers.each do |name, value|
      next if value.nil?
      return nil unless name.is_a?(String) || name.is_a?(Symbol)
      value = header_text(name, value)
      name = name.to_s.downcase
      out[name] = out.key?(name) ? "#{out[name]}, #{value}" : value
    end
    out
  rescue StandardError
    nil
  end

  # @param ctx [ProjectNameContext]
  # @param url [String]
  # @param fetchdef [Hash]
  # @param built [Hash]
  # @return [ProjectNameError, nil]
  def self.bare_refusal(ctx, url, fetchdef, built)
    changed = if url != built["url"] then "URL"
              elsif bare_method(fetchdef) != built["method"] then "method"
              end
    unless changed.nil?
      return ctx.make_error("binary_link_refused",
        "a request to another origin had its #{changed} changed after it was built")
    end
    now = header_record(fetchdef["headers"])
    if now.nil?
      return ctx.make_error("binary_link_refused",
        "a request to another origin carries headers that cannot be read")
    end
    names = (built["headers"].keys | now.keys).reject { |name| built["headers"][name] == now[name] }.sort
    return nil if names.empty?
    ctx.make_error("binary_link_refused",
      "a request to another origin had its headers changed after it was built: " + names.join(", "))
  end

  # A bare request as sent, with its own headers and none of the platform's
  # credentials, else refused; any other request as it is.
  # @param ctx [ProjectNameContext]
  # @param url [String]
  # @param fetchdef [Hash]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  def self.bare_checked(ctx, url, fetchdef)
    bare = bare_of(ctx, url, fetchdef)
    return fetchdef, nil if bare.nil?
    refused = bare_refusal(ctx, url, fetchdef, bare)
    return nil, refused unless refused.nil?
    [fetchdef.merge("headers" => bare["headers"].dup, "credentials" => "omit", "bare" => bare), nil]
  end

  # The check in front of the transport the client installed: its own, the
  # test feature's mock or a caller's fetcher.
  # @param inner [Proc]
  # @return [Proc]
  def self.bare_guard(inner)
    lambda do |ctx, url, fetchdef|
      checked, refused = bare_checked(ctx, url, fetchdef)
      checked.nil? ? [nil, refused] : inner.call(ctx, url, checked)
    end
  end
end
