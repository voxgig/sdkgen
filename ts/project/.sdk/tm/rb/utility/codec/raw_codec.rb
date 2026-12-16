# ProjectName SDK utility: raw codec
require 'json'
require_relative '../../schema'
require_relative '../binary'
require_relative '../media'
require_relative '../transfer'
require_relative '../option'

module ProjectNameUtilities
  RAW_DEFAULT_MAX = 16777216
  RAW_CHUNK = 65536

  # @param ctx [ProjectNameContext]
  # @return [Integer]
  def self.max_buffer(ctx)
    entry = OPTION["limit.buffer"]
    numeric_option(option(ctx, entry),
      numeric_option(ProjectNameStruct.getpath(ProjectNameSchema::OPTSPEC, entry["path"]), RAW_DEFAULT_MAX))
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

  # A raw success body: text into the record under `$body`, and as the result's
  # text; bytes only into a binary handle's read, never into the record. A
  # refusal is the result's error.
  ReadRaw = ->(ctx) {
    response = ctx.response
    result = ctx.result
    transfer = ctx.ctrl.transfer
    max = ProjectNameUtilities.max_buffer(ctx)

    if true == ProjectNameStruct.getpath(ctx.point, "response.binary")
      result.body = nil
      receive = transfer.is_a?(Hash) ? transfer["receive"] : nil
      if receive.respond_to?(:call)
        begin
          receive.call(ctx, response)
        rescue ProjectNameError => e
          result.err = e
        end
      elsif transfer.is_a?(Hash) && transfer["direction"] == "read"
        body = response.stream.nil? ? response.body : response.stream
        # A file is a 200's body; any other answer is its status's error.
        if response.status != 200
          ProjectNameUtilities.raw_cancel(body)
          return result.err = ctx.make_error("request_status", "request: #{response.status}: #{response.status_text}")
        end
        begin
          ProjectNameUtilities.answered_file(ctx, response.headers, true)
        rescue ProjectNameError => e
          ProjectNameUtilities.raw_cancel(body)
          return result.err = e
        end
        bytes = ProjectNameUtilities.read_bounded(ctx, response, max, "binary_too_large", true)
        return result.err = bytes if bytes.is_a?(ProjectNameError)
        transfer["bytes"] = bytes
      else
        ProjectNameUtilities.raw_cancel(response.stream.nil? ? response.body : response.stream)
      end
      return nil
    end

    bytes = ProjectNameUtilities.read_bounded(ctx, response, max, "response_too_large")
    return result.err = bytes if bytes.is_a?(ProjectNameError)
    text = bytes.force_encoding(Encoding::UTF_8).scrub("�")
    result.body = { RAW_BODY => text }
    result.text = text
    nil
  }
end
