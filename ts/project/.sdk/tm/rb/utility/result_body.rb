# ProjectName SDK utility: result_body
require 'json'
require_relative 'struct/voxgig_struct'
require_relative '../schema'
require_relative 'binary'
require_relative 'media'
require_relative 'option'
require_relative 'transfer'

module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [ProjectNameResult, nil]
  ResultBody = ->(ctx) {
    response = ctx.response
    result = ctx.result
    raw = ctx.utility.codec.is_a?(Hash) ? ctx.utility.codec["raw"] : nil
    if result && response && raw && ProjectNameStruct.getpath(ctx.point, "response.kind") == "raw" &&
        result.err.nil? && response.err.nil? && result.status < 400
      raw.call(ctx)
      return result
    end
    if result && response && true == ProjectNameStruct.getpath(ctx.point, "response.binary") && 400 <= result.status
      text = BoundedText.call(response, ERROR_BODY_MAX)
      begin
        result.body = text.strip.empty? ? nil : JSON.parse(json_text(text))
      rescue JSON::ParserError
        nil
      end
      return result
    end
    if result && response && result.err.nil? && !(response.body || response.stream).nil? &&
        ProjectNameUtilities.event_answer?(ctx, result.status, response.headers)
      begin
        result.err = ProjectNameUtilities.read_events(ctx, response, result)
      rescue StandardError => e
        result.err = ProjectNameUtilities.read_error(ctx, result.status, result.headers, e)
      end
      return result
    end
    sent = ctx.spec ? ctx.spec.headers : nil
    raised = nil
    if result && response && response.json_func && (response.body || response.json_only)
      begin
        result.body = response.json_func.call
      rescue StandardError => e
        raised = e
        result.err = BodyError.call(ctx, result.status, result.headers, sent, result.err, e)
      end
    elsif result && response && !result.err.nil?
      ProjectNameUtilities.cancel_body(response)
    end
    result.text = response.body if result && response && response.body.is_a?(String)
    if result && response && response.unreadable && raised.nil?
      result.err = UnreadableBody.call(ctx, result.status, result.headers, response.body,
                                       sent, result.err)
    end
    result
  }

  # An event stream where the model gives JSON. A list keeps its error: a
  # stream is no list of records.
  # @param ctx [ProjectNameContext]
  # @param status [Integer]
  # @param headers [Hash, nil]
  # @return [Boolean]
  def self.event_answer?(ctx, status, headers)
    ctx.op&.name != "list" && ProjectNameStruct.getpath(ctx.point, "response.kind") != "raw" &&
      event_stream?(status, headers)
  end

  # An event stream's text as the record. JSON sent under this type is read as
  # JSON. A stream is read once, so its text comes first. Answers the refusal.
  # @param ctx [ProjectNameContext]
  # @param response [ProjectNameResponse]
  # @param result [ProjectNameResult]
  # @return [ProjectNameError, nil]
  def self.read_events(ctx, response, result)
    parsed = ->(read) {
      begin
        read.call
      rescue JSON::ParserError
        nil
      end
    }
    result.body = parsed.call(response.json_func) if response.stream.nil? && response.json_func
    unless result.body.nil?
      result.text = response.body if response.body.is_a?(String)
      return nil
    end
    text = read_text(ctx, response)
    return text if text.is_a?(ProjectNameError)
    result.text = text
    result.body = parsed.call(-> { JSON.parse(json_text(text)) })
    result.body = { RAW_BODY => text } if result.body.nil?
    nil
  end

  # Whether the record is an event stream's text, which no response transform reads.
  # @param ctx [ProjectNameContext]
  # @return [Boolean]
  def self.event_record?(ctx)
    ctx.result.body.is_a?(Hash) && ctx.result.body[RAW_BODY].is_a?(String) && !ctx.response.nil? &&
      event_answer?(ctx, ctx.result.status, ctx.response.headers)
  end

  # The whole body as text, within the bound; or the refusal.
  # @param ctx [ProjectNameContext]
  # @param response [ProjectNameResponse]
  # @return [String, ProjectNameError]
  def self.read_text(ctx, response)
    bytes = begin
      read_bounded(ctx, response, max_buffer(ctx), "response_too_large")
    rescue StandardError => e
      read_error(ctx, response.status, response.headers, e)
    end
    bytes.is_a?(ProjectNameError) ? bytes : body_text(bytes)
  end

  # @param bytes [String]
  # @return [String]
  def self.body_text(bytes)
    bytes.dup.force_encoding(Encoding::UTF_8).scrub("�")
  end

  RAW_DEFAULT_MAX = 16777216
  RAW_CHUNK = 65536

  # @param ctx [ProjectNameContext]
  # @return [Integer]
  def self.max_buffer(ctx)
    entry = OPTION["limit.buffer"]
    numeric_option(option(ctx, entry),
      numeric_option(ProjectNameStruct.getpath(ProjectNameSchema::OPTSPEC, entry["path"]), RAW_DEFAULT_MAX))
  end

  # The most bytes a transport reads of an answer that is text: one past the
  # bound, by which it is refused, and none where it states a length past it.
  # Nil for an answer that is read whole, as each one to a raw request is.
  # @param ctx [ProjectNameContext]
  # @param status [Integer]
  # @param headers [Hash]
  # @return [Integer, nil]
  def self.text_bound(ctx, status, headers)
    declared = ProjectNameStruct.getprop(ctx.point, "response")
    text = if ProjectNameStruct.getprop(declared, "kind") == "raw"
             status < 400 && ProjectNameStruct.getprop(declared, "binary") != true
           else
             ctx.out["direct"].nil? && event_answer?(ctx, status, headers)
           end
    return nil unless text
    stated = header_integer(headers, "content-length")
    max = max_buffer(ctx)
    stated == UNFIT || (!stated.nil? && max < stated) ? 0 : max + 1
  end

  # @param body [Object]
  # @return [void]
  def self.raw_cancel(body)
    body.close if !body.is_a?(String) && body.respond_to?(:close)
  rescue StandardError
    nil
  end

  # @param ctx [ProjectNameContext]
  # @param code [String]
  # @param max [Integer]
  # @param declared [Integer, nil]
  # @return [ProjectNameError]
  def self.raw_too_large(ctx, code, max, declared = nil)
    ctx.make_error(code, "response: body " +
      (declared.nil? ? "is longer than" : "of #{declared} bytes exceeds") +
      " #{OPTION["limit.buffer"]["path"]} (#{max} bytes)")
  end

  # Each chunk of a body as it arrives: a String is one chunk, an IO is read
  # in pieces, and a list of Strings is its items.
  # @param body [Object]
  # @return [Enumerable<String>]
  def self.raw_chunks(body)
    return [body] if body.is_a?(String)
    return body if body.is_a?(ProjectNameResponseStream)
    if body.respond_to?(:read)
      return Enumerator.new do |out|
        loop do
          piece = body.read(RAW_CHUNK)
          break if piece.nil? || piece.empty?
          out << piece
        end
      end
    end
    return body if body.is_a?(Array) && body.all? { |c| c.is_a?(String) }
    return body if body.is_a?(Enumerator)
    [body.is_a?(Hash) || body.is_a?(Array) ? JSON.generate(body) : body.to_s]
  end

  # The whole body, refused past the bound: by its declared length before a
  # byte is read, else by the count as it arrives. A file is held to its
  # declared length as well, and a failed read of it is the SDK's. Answers
  # bytes or the refusal.
  # @param ctx [ProjectNameContext]
  # @param response [ProjectNameResponse]
  # @param max [Integer]
  # @param code [String]
  # @param file [Boolean]
  # @return [String]
  def self.read_bounded(ctx, response, max, code, file = false)
    body = response.stream.nil? ? response.body : response.stream
    stated = header_integer(response.headers, "content-length")

    if stated == UNFIT || (!stated.nil? && max < stated)
      raw_cancel(body)
      return raw_too_large(ctx, code, max, stated == UNFIT ? nil : stated)
    end

    out = "".b
    return out if body.nil? && !file
    chunks = body.nil? ? [].each : raw_chunks(body).to_enum(:each)
    loop do
      chunk = begin
        chunks.next
      rescue StopIteration
        break
      rescue StandardError => e
        raise e unless file
        raw_cancel(body)
        return body_failure(ctx, e, out.bytesize, stated)
      end
      bytes = to_bytes(chunk)
      if max < out.bytesize + bytes.bytesize
        raw_cancel(body)
        return raw_too_large(ctx, code, max)
      end
      out << bytes
      over = file ? length_failure(ctx, out.bytesize, stated, false) : nil
      unless over.nil?
        raw_cancel(body)
        return over
      end
    end
    short = file ? length_failure(ctx, out.bytesize, stated, true) : nil
    short.nil? ? out : short
  end

  BODY_PREVIEW_LENGTH = 160

  # A body's first `max` bytes as text; the rest is never read, nor anything
  # after a read that fails.
  BoundedText = ->(response, max) {
    source = response.stream.nil? ? response.body : response.stream
    return source.b.byteslice(0, max) if source.is_a?(String)
    out = "".b
    unless source.nil?
      each = source.respond_to?(:each) ? source.to_enum(:each) : nil
      if each.nil? && source.respond_to?(:read)
        out << (source.read(max) rescue nil).to_s.b
      elsif !each.nil?
        loop do
          break if max <= out.bytesize
          chunk = begin
            each.next
          rescue StandardError
            break
          end
          out << ProjectNameUtilities.to_bytes(chunk)
        end
      end
      begin
        source.close if source.respond_to?(:close)
      rescue StandardError
        nil
      end
    end
    out.byteslice(0, max).force_encoding(Encoding::UTF_8).scrub("?")
  }

  # A body that is not JSON. An HTTP failure keeps its own error, with the
  # response described; otherwise the code tells a wrong content type from
  # malformed JSON.
  # @param ctx [ProjectNameContext]
  # @param status [Integer]
  # @param headers [Hash, nil]
  # @param text [String, nil]
  # @param sent [Hash, nil]
  # @param failed [Exception, String, nil]
  # @return [Exception, String]
  UnreadableBody = ->(ctx, status, headers, text, sent, failed) {
    ctype = ProjectNameUtilities.header_value(headers, "content-type")
    agent = ctx.utility.clean.call(ctx, ProjectNameUtilities.header_value(sent, "user-agent")).to_s
    agent = "transport default" if agent.empty?
    detail = "HTTP #{status}, content-type #{ctype.empty? ? 'none' : ctype}, user-agent #{agent}"
    # Only text is quoted: bytes are a file's, by the model or by their type.
    quoted = !text.nil? && !ProjectNameUtilities.binary_response?(ctx.point, ctype)
    detail += ", body: " + BodyPreview.call(ctx, text) if quoted

    if failed
      return "#{failed} (#{detail})" if failed.is_a?(String)
      message = "#{failed.message} (#{detail})"
      return RuntimeError.new(message) unless failed.is_a?(ProjectNameError)
      failed.msg = message
      return failed
    end

    if ctype.empty? || ctype.downcase.include?("json")
      ctx.make_error("response_json_invalid", "response: body is not valid JSON (#{detail})")
    else
      ctx.make_error("response_content_type", "response: expected JSON, got #{ctype} (#{detail})")
    end
  }

  # What an answer that carries no file says of it: the start of a text body,
  # and none of any other.
  # @param ctx [ProjectNameContext]
  # @param response [ProjectNameResponse]
  # @return [String]
  def self.answer_detail(ctx, response)
    type = header_value(response.headers, "content-type")
    quoted = !binary_response?(nil, type)
    text = quoted ? BoundedText.call(response, ERROR_BODY_MAX) : ""
    cancel_body(response) unless quoted
    shown = BodyPreview.call(ctx, text)
    "HTTP #{response.status}, content-type #{type.empty? ? 'none' : type}#{shown.empty? ? '' : ", body: #{shown}"}"
  end

  # What a transport's json raised, as a call reports it.
  # @param ctx [ProjectNameContext]
  # @param status [Integer]
  # @param headers [Hash, nil]
  # @param sent [Hash, nil]
  # @param failed [Exception, String, nil]
  # @param err [StandardError]
  # @return [Exception, String]
  BodyError = ->(ctx, status, headers, sent, failed, err) {
    if err.is_a?(JSON::ParserError) || err.is_a?(EncodingError)
      UnreadableBody.call(ctx, status, headers, nil, sent, failed)
    else
      failed || ProjectNameUtilities.read_error(ctx, status, headers, err)
    end
  }

  # A body that stopped before its end, named by the failure's kind alone: its
  # message can carry a value.
  # @param ctx [ProjectNameContext]
  # @param status [Integer]
  # @param headers [Hash, nil]
  # @param err [StandardError]
  # @return [ProjectNameError]
  def self.read_error(ctx, status, headers, err)
    return err if err.is_a?(ProjectNameError)
    if ProjectNameControl.cancelled?(ctx.ctrl&.signal)
      return ctx.make_error("request_aborted", "request: aborted by the caller's signal")
    end
    ctype = header_value(headers, "content-type")
    out = ctx.make_error("response_body_read", "response: body could not be read (#{err.class.name}) " \
      "(HTTP #{status}, content-type #{ctype.empty? ? 'none' : ctype})")
    out.failure = err
    out
  end

  # Cleaned whole: a secret the bound would split could leave its prefix.
  # @param ctx [ProjectNameContext]
  # @param text [Object]
  # @return [String]
  BodyPreview = ->(ctx, text) {
    raw = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?")
    flat = ctx.utility.clean.call(ctx, raw.gsub(/\s+/, " ").strip).to_s
    flat.length > BODY_PREVIEW_LENGTH ? flat[0, BODY_PREVIEW_LENGTH] + "..." : flat
  }
end
