# ProjectName SDK utility: raw codec
require_relative '../media'
require_relative '../result_body'
require_relative '../transfer'

module ProjectNameUtilities
  # A raw success body: text into the record under `$body`, and as the result's
  # text; bytes only into a binary handle's read, never into the record. A
  # refusal is the result's error.
  ReadRaw = ->(ctx) {
    response = ctx.response
    result = ctx.result
    transfer = ctx.ctrl.transfer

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
        bytes = ProjectNameUtilities.read_bounded(ctx, response, ProjectNameUtilities.max_buffer(ctx),
          "binary_too_large", true)
        return result.err = bytes if bytes.is_a?(ProjectNameError)
        transfer["bytes"] = bytes
      else
        ProjectNameUtilities.raw_cancel(response.stream.nil? ? response.body : response.stream)
      end
      return nil
    end

    text = ProjectNameUtilities.read_text(ctx, response)
    return result.err = text if text.is_a?(ProjectNameError)
    result.body = { RAW_BODY => text }
    result.text = text
    nil
  }
end
