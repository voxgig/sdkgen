# ProjectName SDK utility: origin
require 'uri'
require_relative 'option'

module ProjectNameUtilities
  # Scheme, host and port; a URL that does not parse names none.
  # @param url [String]
  # @return [Array, nil]
  def self.origin_of(url)
    uri = URI.parse(url)
    [uri.scheme.to_s.downcase, uri.host.to_s.downcase, uri.port]
  rescue URI::Error, ArgumentError, TypeError
    nil
  end

  # An absolute http or https URL's origin; nil for any other text.
  # @param url [Object]
  # @return [Array, nil]
  def self.url_origin(url)
    return nil unless url.is_a?(String)
    origin = origin_of(url)
    return nil if origin.nil? || !%w[http https].include?(origin[0]) || origin[1].empty?
    origin[2].is_a?(Integer) && origin[2] <= 65535 ? origin : nil
  end

  # The origins a link declares for itself; the model's bn.link.origins.
  # @param link [Hash, nil]
  # @return [Array]
  def self.link_origins(link = nil)
    origins = link.is_a?(Hash) ? link["origins"] : nil
    origins.is_a?(Array) ? origins : []
  end

  # The API's origins: the client's base, a server the context's point
  # declares, and an origin the link declares, compared by exact origin. A URL
  # that does not parse, and a server still naming a variable, name none.
  # @param ctx [ProjectNameContext, nil]
  # @param url [Object]
  # @param link [Hash, nil]
  # @return [Boolean]
  def self.api_origin?(ctx, url, link = nil)
    origin = url_origin(url)
    return false if origin.nil?
    point = ctx.respond_to?(:point) ? ctx.point : nil
    servers = point.is_a?(Hash) ? point["servers"] : nil
    declared = [option(ctx, OPTION["base"])] +
      (servers.is_a?(Array) ? servers : []).map { |server| server.is_a?(Hash) ? server["url"] : nil } +
      link_origins(link)
    declared.any? { |one| one.is_a?(String) && !one.match?(/[{}]/) && origin == url_origin(one) }
  end

  # A bare request is a fetch definition whose "bare" key holds its headers as
  # the transport sends them. No wrapper adds to it, signs it or answers its
  # refusal with a credential; the base transport refuses it unless its
  # headers still read the same, and sends that record.
  # @param fetchdef [Hash]
  # @return [Hash]
  def self.mark_bare(fetchdef)
    fetchdef["bare"] = (header_record(fetchdef["headers"]) || {}).freeze
    fetchdef
  end

  # @param fetchdef [Object]
  # @return [Boolean]
  def self.bare?(fetchdef)
    fetchdef.is_a?(Hash) && fetchdef["bare"].is_a?(Hash)
  end

  # The transport sends each string value its headers yield, under the name
  # lower-cased, so a name spelled twice is read joined, in the order given.
  # @param headers [Object]
  # @return [Hash, nil]
  def self.header_record(headers)
    return {} if headers.nil? || headers == false
    return nil unless headers.respond_to?(:each)
    out = {}
    headers.each do |name, value|
      next unless value.is_a?(String)
      return nil unless name.is_a?(String) || name.is_a?(Symbol)
      name = name.to_s.downcase
      out[name] = out.key?(name) ? "#{out[name]}, #{value}" : value
    end
    out
  rescue StandardError
    nil
  end

  # @param ctx [ProjectNameContext]
  # @param fetchdef [Hash]
  # @return [ProjectNameError, nil]
  def self.bare_refusal(ctx, fetchdef)
    built = fetchdef["bare"]
    now = header_record(fetchdef["headers"])
    if now.nil?
      return ctx.make_error("binary_link_refused",
        "a request to another origin carries headers that cannot be read")
    end
    names = (built.keys | now.keys).reject { |name| built[name] == now[name] }.sort
    return nil if names.empty?
    ctx.make_error("binary_link_refused",
      "a request to another origin had its headers changed after it was built: " + names.join(", "))
  end
end
