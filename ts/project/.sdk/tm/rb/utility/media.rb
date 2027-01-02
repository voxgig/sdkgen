# ProjectName SDK utility: media
require_relative 'struct/voxgig_struct'
require_relative 'plain'

# The media types a point declares: `response` (the model's `rs`) for the
# Accept header, and `body` (the model's `rb`) for the request body.
module ProjectNameUtilities
  # The data key holding a raw request body. Like `$action`, it can never be
  # a declared argument name.
  RAW_BODY = "$body"

  MONTHS = %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec].freeze

  IMF_FIXDATE = /\A(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), (\d{2}) ([A-Z][a-z]{2}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT\z/

  # A body's text as the JSON parser takes it, without a byte-order mark at
  # its start.
  # @param text [String]
  # @return [String]
  def self.json_text(text)
    "\xEF\xBB\xBF".b == text.byteslice(0, 3).b ? text.byteslice(3..) : text
  end

  # The json of an answer whose text its transport has read already. It is
  # unread until the value is taken, which its taker may write into.
  class TextJson < Proc
    # The block sets the mark, as every way to call a proc runs it.
    # @param text [String, nil]
    # @return [TextJson]
    def self.new(text, &value)
      unread = [true]
      super(text, unread) { unread.clear; value.call }
    end

    # @param text [String, nil]
    # @param unread [Array<Boolean>]
    def initialize(text, unread)
      super()
      @text = text.dup
      @unread = unread
    end

    # Whether to read this text would give what a call gives.
    # @param text [Object]
    # @return [Boolean]
    def reads?(text)
      @unread.any? && text == @text
    end
  end

  # @param media [String, nil]
  # @return [Boolean]
  def self.json_media?(media)
    m = media.to_s.split(";").first.to_s.strip.downcase
    m == "application/json" || m == "text/json" || m.end_with?("+json")
  end

  TEXT_MEDIA = /json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/.freeze

  # Text is no declared type, text/*, or a structured text format.
  # @param type [String]
  # @return [Boolean]
  def self.text_media?(type)
    media = type.to_s.split(";").first.to_s.strip.downcase
    media.empty? || media.start_with?("text/") || TEXT_MEDIA.match?(media)
  end

  # A response whose body is bytes: by the model, or by the type it declares.
  # @param point [Hash, nil]
  # @param type [String, nil]
  # @return [Boolean]
  def self.binary_response?(point, type)
    response = point.is_a?(Hash) ? point["response"] : nil
    (response.is_a?(Hash) && true == response["binary"]) || !text_media?(type)
  end

  # Whether an answer has a body to read. A nil one is no content; one left out
  # is read by the answer's json, unless its status or its length says none.
  # @param res [Hash]
  # @return [Boolean]
  def self.body?(res)
    return !res["body"].nil? if res.key?("body")
    ![204, 304].include?(res["status"]) && header_value(res["headers"], "content-length") != "0"
  end

  # A header's value, from a map in any spelling.
  # @param headers [Hash, nil]
  # @param name [String]
  # @return [String]
  def self.header_value(headers, name)
    return "" unless headers.is_a?(Hash)
    pair = headers.find { |key, _| key.to_s.downcase == name }
    pair ? pair[1].to_s : ""
  end

  # RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else nil.
  # @param value [String]
  # @param now [Integer]
  # @return [Integer, nil]
  def self.retry_after_ms(value, now)
    s = value.gsub(/\A[ \t]+|[ \t]+\z/, "")
    return s.to_i * 1000 if s.match?(/\A[0-9]+\z/)
    m = IMF_FIXDATE.match(s)
    return nil if m.nil? || !MONTHS.include?(m[2])
    day, year, hour, min, sec = [1, 3, 4, 5, 6].map { |i| m[i].to_i }
    return nil if day < 1 || day > 31 || hour > 23 || min > 59 || sec > 60
    at = Time.utc(year, MONTHS.index(m[2]) + 1, day, hour, min, [sec, 59].min).to_i * 1000
    at += 1000 if sec == 60
    [0, at - now].max
  end

  # A server's event stream: text, and no record. A 204 or a 304 has no body.
  # @param status [Integer]
  # @param headers [Hash, nil]
  # @return [Boolean]
  def self.event_stream?(status, headers)
    status < 400 && ![204, 304].include?(status) &&
      "text/event-stream" == header_value(headers, "content-type").split(";").first.to_s.strip.downcase
  end

  # Every response type a point declares, in model order.
  # @param point [Hash, nil]
  # @return [Array<String>]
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
  # @param point [Hash, nil]
  # @param accept [String]
  # @return [String, nil]
  def self.chosen_media(point, accept)
    want = accept.to_s.strip.downcase
    declared_media(point).find { |media| want == media.downcase }
  end

  # The declared JSON type alone, else every declared type in the model's
  # order; nil when no success response declares a body.
  # @param point [Hash, nil]
  # @return [String, nil]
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

  # @param point [Hash, nil]
  # @return [Boolean]
  def self.raw_request?(point)
    ProjectNameStruct.getpath(point, "body.kind") == "raw"
  end

  # @param point [Hash, nil]
  # @return [Boolean]
  def self.json_request?(point)
    ProjectNameStruct.getpath(point, "body.kind") == "json"
  end

  # Bytes, a stream or a body in pieces go as given. So do text and a body of a
  # type JSON has no form for, on a point that declares no JSON body: the
  # transport decides. Anything else is JSON; an ArgumentError says what cannot
  # be.
  # @param point [Hash, nil]
  # @param body [Object]
  # @return [Object]
  def self.request_body(point, body)
    return json_body(body) if source?(body)
    return body if bytes?(body) || stream?(body) || pieces?(body)
    return body if !json_request?(point) && (body.is_a?(String) || unknown_body?(body))
    json_body(body)
  end

  # @param headers [Hash]
  # @param name [String]
  # @return [Boolean]
  def self.header?(headers, name)
    headers.keys.any? { |k| k.is_a?(String) && k.downcase == name }
  end

  # A caller's accept wins. A declared request type replaces each JSON
  # content-type, the SDK default, and leaves any other the caller set.
  # @param point [Hash, nil]
  # @param headers [Hash]
  # @return [Hash]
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
end
