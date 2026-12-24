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
  # credential names the options the set takes that the client has not set,
  # and the feature it needed and lacked, or says auth is switched off. No
  # mark, no hint.
  def self.credential_hint(ctx, status)
    mark = ctx.respond_to?(:out) && ctx.out.is_a?(Hash) ? ctx.out["credential"] : nil
    mark = {} unless mark.is_a?(Hash)
    needs = mark["needs"].is_a?(Array) ? mark["needs"] : []
    unset = mark["unset"].is_a?(Array) ? mark["unset"] : []
    return "" if (401 != status && 403 != status) || false != mark["sent"] || needs.empty?
    return ": auth is switched off for this client" if true == mark["off"]
    last = unset.length - 1
    named = 1 < last ? unset[0...last].join(", ") + " and " + unset[last].to_s : unset.join(" and ")
    missing = []
    missing << "the #{named} #{1 < unset.length ? "options are" : "option is"} not set" unless unset.empty?
    missing << "the #{mark["feature"]} feature is not active" if mark["feature"].is_a?(String)
    missing.empty? ? "" : ": " + missing.join(1 < unset.length ? ", and " : " and ")
  end
end
