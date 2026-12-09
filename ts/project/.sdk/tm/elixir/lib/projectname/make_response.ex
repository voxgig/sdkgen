# ProjectName SDK utility: make_response

defmodule ProjectName.MakeResponse do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Utility}

  @spec make_response_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_response_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "response")

    if pre != nil do
      if H.is_error(pre), do: {nil, pre}, else: {pre, nil}
    else
      spec = S.getprop(ctx, "spec")
      result = S.getprop(ctx, "result")
      response = S.getprop(ctx, "response")

      cond do
        spec == nil ->
          {nil, Context.make_error(ctx, "response_no_spec", "Expected context spec property to be defined.")}

        response == nil ->
          {nil, Context.make_error(ctx, "response_no_response", "Expected context response property to be defined.")}

        result == nil ->
          {nil, Context.make_error(ctx, "response_no_result", "Expected context result property to be defined.")}

        true ->
          S.setprop(spec, "step", "response")

          # A body reader that raises (a non-JSON body) fails the result, as
          # in ts; it must not escape the pipeline with the raw spec still on
          # the explain record.
          try do
            Utility.result_basic(ctx)
            Utility.result_headers(ctx)
            Utility.result_body(ctx)

            # GraphQL reports failures as a top-level `errors` array under
            # HTTP 200, so result_basic's status check never sees them. Lift
            # them here, before the response transform tries to unwrap data
            # that is not there.
            Utility.graphql_errors(ctx)

            Utility.transform_response(ctx)

            if S.getprop(result, "err") == nil, do: S.setprop(result, "ok", true)
          rescue
            e -> S.setprop(result, "err", e)
          end

          ctrl = S.getprop(ctx, "ctrl")
          explain = S.getprop(ctrl, "explain")
          if explain != nil, do: S.setprop(explain, "result", result)

          {response, nil}
      end
    end
  end
end
