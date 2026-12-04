# ProjectName SDK utility: result_body
require_relative 'struct/voxgig_struct'
require_relative 'media'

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
    if result && response && response.json_func && response.body
      result.body = response.json_func.call
    end
    result.text = response.body if result && response && response.body.is_a?(String)
    if result && response && response.unreadable
      sent = ctx.spec ? ctx.spec.headers : nil
      result.err = UnreadableBody.call(ctx, result.status, result.headers, response.body,
                                       sent, result.err)
    end
    result
  }

  BODY_PREVIEW_LENGTH = 160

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
