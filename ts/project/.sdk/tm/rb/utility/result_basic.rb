# ProjectName SDK utility: result_basic
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [ProjectNameResult, nil]
  ResultBasic = ->(ctx) {
    response = ctx.response
    result = ctx.result
    if result && response
      result.status = response.status
      result.status_text = response.status_text
      if result.status >= 400
        msg = "request: #{result.status}: #{result.status_text}" +
          ProjectNameUtilities.credential_hint(ctx, result.status)
        if result.err
          prev = result.err.is_a?(ProjectNameError) ? result.err.msg : result.err.to_s
          result.err = ctx.make_error("request_status", "#{prev}: #{msg}")
        else
          result.err = ctx.make_error("request_status", msg)
        end
      elsif response.err
        result.err = response.err
      end
    end
    result
  }

  # A 401 or 403 to a request the auth step marked as sent without a
  # credential says so, and names the options that set one. No mark, no hint.
  def self.credential_hint(ctx, status)
    mark = ctx.respond_to?(:out) && ctx.out.is_a?(Hash) ? ctx.out["credential"] : nil
    mark = {} unless mark.is_a?(Hash)
    needs = mark["needs"].is_a?(Array) ? mark["needs"] : []
    return "" if (401 != status && 403 != status) || false != mark["sent"] || needs.empty?
    ": no credential was sent: " + (true == mark["off"] ? "auth is switched off for this client" :
      "set the #{needs.join(" and ")} option#{1 < needs.length ? "s" : ""} to send one")
  end
end
