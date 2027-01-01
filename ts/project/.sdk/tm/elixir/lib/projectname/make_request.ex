# ProjectName SDK utility: make_request

defmodule ProjectName.MakeRequest do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Response, Result, Utility}

  @spec make_request_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_request_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "request")

    if pre != nil do
      if H.is_error(pre), do: {nil, pre}, else: {pre, nil}
    else
      spec = S.getprop(ctx, "spec")
      response = Response.new(S.jm([]))
      result = Result.new(S.jm([]))
      S.setprop(ctx, "result", result)

      if spec == nil do
        {nil, Context.make_error(ctx, "request_no_spec", "Expected context spec property to be defined.")}
      else
        {fetchdef, err} = Utility.make_fetch_def(ctx)

        if err != nil do
          S.setprop(response, "err", err)
          S.setprop(ctx, "response", response)
          S.setprop(spec, "step", "postrequest")
          {response, nil}
        else
          ctrl = S.getprop(ctx, "ctrl")
          explain = S.getprop(ctrl, "explain")

          # The transfer record later holds a download's bytes: never shown.
          if explain != nil do
            shown = S.jm([])
            Enum.each(H.entries(fetchdef), fn {k, v} -> if k not in ["transfer", "reopen"], do: S.setprop(shown, k, v) end)
            S.setprop(explain, "fetchdef", shown)
          end

          # What the transport is handed, for the hooks after this step.
          S.setprop(out, "fetchdef", fetchdef)

          S.setprop(spec, "step", "prerequest")
          url = H.or_(S.getprop(fetchdef, "url"), "")
          signal = S.getprop(ctrl, "signal")
          plan = S.getprop(spec, "body")

          {fetched, fetch_err} =
            if ProjectName.Feature.cancelled?(signal) do
              ProjectName.Feature.aborted(ctx)
            else
              case ProjectName.BodyPlan.check_empty(plan, fetchdef) do
                nil -> Utility.fetcher(ctx, url, fetchdef)
                err -> {nil, err}
              end
            end

          # The transport runs to its end: a request whose signal cancelled
          # meanwhile is cancelled, whatever the transport returned for it.
          fetch_err =
            if ProjectName.Feature.cancelled?(signal),
              do: Context.make_error(ctx, "request_aborted", "request aborted"),
              else: fetch_err

          # A source that failed while the transport read it says why; the
          # transport's own report names only itself.
          fetch_err =
            if fetch_err != nil and is_struct(plan, ProjectName.BodyPlan) and
                 ProjectName.BodyPlan.failure(plan) != nil and not ProjectName.Feature.cancelled?(signal),
               do: ProjectName.BodyPlan.failure(plan),
               else: fetch_err

          response2 =
            cond do
              fetch_err != nil ->
                # A transport may return an answer beside its error.
                ProjectName.Transfer.cancel_body(fetched)
                S.setprop(response, "err", fetch_err)
                response

              fetched == nil ->
                Response.new(S.jm(["err", Context.make_error(ctx, "request_no_response", "response: undefined")]))

              S.ismap(fetched) ->
                ProjectName.Transfer.register_location(ctx, url, fetched)
                Response.new(fetched)

              true ->
                S.setprop(response, "err", Context.make_error(ctx, "request_invalid_response", "response: invalid type"))
                response
            end

          S.setprop(spec, "step", "postrequest")
          S.setprop(ctx, "response", response2)
          {response2, nil}
        end
      end
    end
  end
end
