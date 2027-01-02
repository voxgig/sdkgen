# ProjectName SDK utility: prepare_body
require_relative 'struct/voxgig_struct'
require_relative 'media'
require_relative 'binary'
require_relative 'transfer'
require_relative 'option'
require_relative 'plain'
module ProjectNameUtilities
  # A refusal is answered as the body; make_spec raises it.
  # @param ctx [ProjectNameContext]
  # @return [Object]
  PrepareBody = ->(ctx) {
    kind = ProjectNameStruct.getpath(ctx.point, "body.kind")
    body = nil
    if ctx.op.input == "data"
      refused = ProjectNameUtilities.lift_sources(ctx)
      return refused unless refused.nil?
      return ProjectNameUtilities.raw_source(ctx) if ProjectNameUtilities.raw_request?(ctx.point)
      body = ctx.utility.transform_request.call(ctx)
      return ProjectNameUtilities.encode_body(ctx, kind, body) if kind == "form" || kind == "multipart"
    else
      fields = ctx.point ? ProjectNameStruct.getprop(ctx.point, "fields") : nil
      body = ProjectNameUtilities.match_body(ctx, fields) if fields.is_a?(Array) && !fields.empty?
    end
    kind == "none" ? ProjectNameUtilities.undeclared_body(body) : body
  }

  # The definition declares no body, so one goes out only where the call gives more
  # than the operation's arguments.
  # @param body [Object]
  # @return [Object]
  def self.undeclared_body(body)
    ProjectNameStruct.isempty(body) ? nil : body
  end

  # A source is sent as its bytes. An IO can be read once, so it is read
  # here, before the first attempt, and a retry sends the same bytes again.
  # @param ctx [ProjectNameContext]
  # @return [Object]
  def self.raw_source(ctx)
    raw = (ctx.sources || {})[RAW_BODY]
    raw = raw.data if raw.is_a?(ProjectNameBinarySource)
    return ProjectNameBodyPlan.new([raw], raw.type) if source?(raw)
    return bare_stream(ctx, raw) if stream_body?(raw) && !raw.is_a?(Hash) && !raw.is_a?(Array)
    raw
  end

  # A caller's bare stream is read into memory before the first attempt, so
  # that a retry sends the same bytes, and only within maxBuffer. The caller's
  # signal ends it between reads, as nothing interrupts one.
  # @param ctx [ProjectNameContext]
  # @param raw [IO, Enumerable]
  # @return [String, ProjectNameError]
  def self.bare_stream(ctx, raw)
    return raw.open("rb") { |file| bare_stream(ctx, file) } if pathname?(raw)
    max = Float(ProjectNameUtilities.option(ctx, OPTION["limit.buffer"]).to_s, exception: false)
    max = max.nil? || max.negative? ? 16777216 : max.floor
    out = "".b
    chunks = raw.respond_to?(:read) ? Enumerator.new { |y|
      while (piece = raw.read(65536)) && !piece.empty?
        y << piece
      end
    } : raw.each
    chunks.each do |chunk|
      if binary_cancelled?(ctx)
        raw.close if raw.respond_to?(:close)
        return ctx.make_error("request_aborted", "request aborted")
      end
      out << to_bytes(chunk)
      next if out.bytesize <= max
      raw.close if raw.respond_to?(:close)
      return ctx.make_error("binary_too_large", "A stream given as the body is read into memory " \
        "before it is sent, and this one is longer than #{OPTION["limit.buffer"]["path"]} (#{max} bytes): send it as " \
        "client.binary.stream(...), which the binary feature streams.")
    end
    out
  end

  # The encoded body, with its content type replacing any the headers carry:
  # a multipart boundary is the encoder's alone to choose.
  # @param ctx [ProjectNameContext]
  # @param kind [String]
  # @param data [Object]
  # @return [Object]
  def self.encode_body(ctx, kind, data)
    encode = ctx.utility.codec.is_a?(Hash) ? ctx.utility.codec[kind] : nil
    unless encode.respond_to?(:call)
      return ctx.make_error("body_codec_missing", "This SDK was generated without a #{kind} encoder.")
    end

    fields = form_data(data)
    files = form_data(ctx.sources || {}, true)
    refused = [fields, files].find { |held| held.is_a?(ArgumentError) }
    return ctx.make_error("request_body_encode", refused.message) unless refused.nil?

    encoded = encode.call(ctx, fields, files)
    return encoded if encoded.is_a?(ProjectNameError)

    headers = ctx.spec ? ctx.spec.headers : nil
    if headers.is_a?(Hash)
      headers.delete_if { |k, _| k.to_s.downcase == "content-type" }
      headers["content-type"] = encoded["type"]
    end
    encoded["body"]
  end

  # A list, load or remove routed to a method with a body sends the match
  # fields that body declares, never a path parameter, and never a header,
  # cookie or query argument the body does not also declare as a field.
  # @param ctx [ProjectNameContext]
  # @param fields [Array<String>]
  # @return [Hash]
  def self.match_body(ctx, fields)
    point = ctx.point
    params = ProjectNameStruct.getprop(point, "params")
    routed = params.is_a?(Array) ? params.dup : []
    ["params", "header", "cookie", "query"].each do |kind|
      defs = ProjectNameStruct.getpath(point, "args.#{kind}")
      next unless defs.is_a?(Array)
      defs.each do |ad|
        next unless kind == "params" || true != ProjectNameStruct.getprop(ad, "field")
        routed << ProjectNameStruct.getprop(ad, "name")
      end
    end
    body = {}
    fields.each do |name|
      val = ProjectNameStruct.getprop(ctx.reqmatch || {}, name)
      body[name] = val if !val.nil? && name != "$action" && !routed.include?(name)
    end
    body
  end
end
