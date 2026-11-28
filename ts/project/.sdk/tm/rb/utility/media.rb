# ProjectName SDK utility: media
require_relative 'struct/voxgig_struct'

# The media types a point declares: `response` (the model's `rs`) for the
# Accept header, and `body` (the model's `rb`) for the request body.
module ProjectNameUtilities
  # The data key holding a raw request body. Like `$action`, it can never be
  # a declared argument name.
  RAW_BODY = "$body"

  def self.json_media?(media)
    m = media.to_s.split(";").first.to_s.strip.downcase
    m == "application/json" || m == "text/json" || m.end_with?("+json")
  end

  TEXT_MEDIA = /json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/.freeze

  # Text is no declared type, text/*, or a structured text format.
  def self.text_media?(type)
    media = type.to_s.split(";").first.to_s.strip.downcase
    media.empty? || media.start_with?("text/") || TEXT_MEDIA.match?(media)
  end

  # A response whose body is bytes: by the model, or by the type it declares.
  def self.binary_response?(point, type)
    response = point.is_a?(Hash) ? point["response"] : nil
    (response.is_a?(Hash) && true == response["binary"]) || !text_media?(type)
  end

  # A header's value, from a map in any spelling.
  def self.header_value(headers, name)
    return "" unless headers.is_a?(Hash)
    pair = headers.find { |key, _| key.to_s.downcase == name }
    pair ? pair[1].to_s : ""
  end

  # The declared JSON type alone, else every declared type in the model's
  # order; nil when no success response declares a body.
  # Every response type a point declares, in model order.
  def self.declared_media(point)
    res = ProjectNameStruct.getprop(point, "response")
    media = ProjectNameStruct.getprop(res, "media")
    types = media.is_a?(String) && !media.empty? ? [media] : []
    alts = ProjectNameStruct.getprop(res, "alternatives")
    (alts.is_a?(Array) ? alts : []).each do |alt|
      m = ProjectNameStruct.getprop(alt, "media")
      types << m if m.is_a?(String) && !m.empty?
    end
    types
  end

  # The declared type a call names with ctrl.accept, in its declared spelling.
  def self.chosen_media(point, accept)
    want = accept.to_s.strip.downcase
    declared_media(point).find { |media| want == media.downcase }
  end

  def self.accept_of(point)
    res = ProjectNameStruct.getprop(point, "response")
    media = ProjectNameStruct.getprop(res, "media")
    return nil unless media.is_a?(String) && !media.empty?
    return media if ProjectNameStruct.getprop(res, "kind") == "json"
    alts = ProjectNameStruct.getprop(res, "alternatives")
    types = [media]
    (alts.is_a?(Array) ? alts : []).each do |alt|
      m = ProjectNameStruct.getprop(alt, "media")
      types << m if m.is_a?(String) && !m.empty?
    end
    types.join(", ")
  end

  def self.raw_request?(point)
    ProjectNameStruct.getpath(point, "body.kind") == "raw"
  end

  def self.json_request?(point)
    ProjectNameStruct.getpath(point, "body.kind") == "json"
  end

  # Bytes or a stream go as given. A hash or an array is JSON, and so is a
  # scalar on a point that declares a JSON body.
  def self.request_body(point, body)
    return body if body.respond_to?(:read) || (body.is_a?(String) && body.encoding == Encoding::BINARY)
    return ProjectNameStruct.jsonify(body) if ProjectNameStruct.isnode(body) || json_request?(point)
    body
  end

  def self.header?(headers, name)
    headers.keys.any? { |k| k.is_a?(String) && k.downcase == name }
  end

  # A caller's accept wins. A declared request type replaces each JSON
  # content-type, the SDK default, and leaves any other the caller set.
  def self.media_headers(point, headers)
    accept = accept_of(point)
    headers["accept"] = accept if accept && !header?(headers, "accept")

    body = ProjectNameStruct.getprop(point, "body")
    kind = ProjectNameStruct.getprop(body, "kind")
    media = ProjectNameStruct.getprop(body, "media")
    if (kind == "raw" || kind == "json") && media.is_a?(String) && !media.empty?
      headers.delete_if { |k, v| k.is_a?(String) && k.downcase == "content-type" && json_media?(v) }
      headers["content-type"] = media unless header?(headers, "content-type")
    end
    headers
  end

  # A String, of bytes or text, or an IO, sent as it is. An IO can be read
  # once, so it is read here, before the first attempt, and a retry sends the
  # same bytes again.
  def self.raw_body(reqdata)
    body = reqdata.is_a?(Hash) ? reqdata[RAW_BODY] : nil
    body.respond_to?(:read) ? body.read : body
  end
end
