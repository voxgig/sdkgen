# ProjectName SDK utility: make_request
require_relative '../core/response'
require_relative '../core/result'
require_relative 'binary'
require_relative 'transfer'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(ProjectNameResponse, nil), Array(nil, ProjectNameError)]
  MakeRequest = ->(ctx) {
    # A PreRequest hook refuses the operation by placing its error here.
    return nil, ctx.out["request"] if ctx.out["request"].is_a?(ProjectNameError)
    return ctx.out["request"], nil if ctx.out["request"]

    spec = ctx.spec
    utility = ctx.utility
    response = ProjectNameResponse.new({})
    result = ProjectNameResult.new({})
    ctx.result = result

    return nil, ctx.make_error("request_no_spec", "Expected context spec property to be defined.") unless spec

    fetchdef, err = utility.make_fetch_def.call(ctx)
    if err
      response.err = err
      ctx.response = response
      spec.step = "postrequest"
      return response, nil
    end

    # The transfer record can come to hold the bytes it read: never shown.
    ctx.ctrl.explain["fetchdef"] = fetchdef.reject { |k, _| k == "transfer" || k == "reopen" } if ctx.ctrl.explain

    # What the transport is handed, for the hooks after this step.
    ctx.out["fetchdef"] = fetchdef

    spec.step = "prerequest"
    url = fetchdef["url"] || ""
    signal = ctx.ctrl&.signal
    plan = spec.body if spec.body.is_a?(ProjectNameBodyPlan)
    fetched = nil
    fetch_err = ProjectNameControl.cancelled?(signal) || plan&.check_empty(fetchdef["body"])
    unless fetch_err
      ask = -> { utility.fetcher.call(ctx, url, fetchdef) }
      ready = (ProjectNameUtilities.call_transfer(ctx) || {})["ready"]
      fetched, fetch_err = ready.respond_to?(:call) ? ready.call(ctx, fetchdef["method"], ask) : ask.call
    end

    # The transport runs to its end: a request whose signal cancelled
    # meanwhile is cancelled, whatever the transport returned for it.
    if ProjectNameControl.cancelled?(signal)
      ProjectNameUtilities.cancel_body(fetched)
      response.err = ctx.make_error("request_aborted", "request aborted")
    elsif fetch_err
      ProjectNameUtilities.cancel_body(fetched)
      response.err = fetch_err
    elsif fetched.nil?
      response = ProjectNameResponse.new({ "err" => ctx.make_error("request_no_response", "response: undefined") })
    elsif fetched.is_a?(Hash)
      answered = fetched["url"]
      ctx.out["answerUrl"] = answered.is_a?(String) && !answered.empty? ? answered : url
      ProjectNameUtilities.register_location(ctx, url, fetched)
      response = ProjectNameResponse.new(fetched)
    else
      response.err = ctx.make_error("request_invalid_response", "response: invalid type")
    end

    # A source that failed while the transport read it says why; the
    # transport's own report names only itself.
    failure = plan&.failure
    response.err = failure if !failure.nil? && !response.err.nil?
    plan&.release

    spec.step = "postrequest"
    ctx.response = response
    return response, nil
  }
end
