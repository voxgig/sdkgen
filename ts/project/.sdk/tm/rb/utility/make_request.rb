# ProjectName SDK utility: make_request
require_relative '../core/response'
require_relative '../core/result'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(ProjectNameResponse, nil), Array(nil, ProjectNameError)]
  MakeRequest = ->(ctx) {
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

    ctx.ctrl.explain["fetchdef"] = fetchdef if ctx.ctrl.explain

    # What the transport is handed, for the hooks after this step.
    ctx.out["fetchdef"] = fetchdef

    spec.step = "prerequest"
    url = fetchdef["url"] || ""
    signal = ctx.ctrl&.signal
    if ProjectNameControl.cancelled?(signal)
      fetched, fetch_err = nil, true
    else
      fetched, fetch_err = utility.fetcher.call(ctx, url, fetchdef)
    end

    # The transport runs to its end: a request whose signal cancelled
    # meanwhile is cancelled, whatever the transport returned for it.
    if ProjectNameControl.cancelled?(signal)
      response.err = ctx.make_error("request_aborted", "request aborted")
    elsif fetch_err
      response.err = fetch_err
    elsif fetched.nil?
      response = ProjectNameResponse.new({ "err" => ctx.make_error("request_no_response", "response: undefined") })
    elsif fetched.is_a?(Hash)
      response = ProjectNameResponse.new(fetched)
    else
      response.err = ctx.make_error("request_invalid_response", "response: invalid type")
    end

    spec.step = "postrequest"
    ctx.response = response
    return response, nil
  }
end
