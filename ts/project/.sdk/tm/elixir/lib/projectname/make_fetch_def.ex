# ProjectName SDK utility: make_fetch_def

defmodule ProjectName.MakeFetchDef do
  alias Voxgig.Struct, as: S
  alias ProjectName.{Context, Media, Result, Utility}

  @spec make_fetch_def_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_fetch_def_impl(ctx) do
    spec = S.getprop(ctx, "spec")

    if spec == nil do
      {nil, Context.make_error(ctx, "fetchdef_no_spec", "Expected context spec property to be defined.")}
    else
      if S.getprop(ctx, "result") == nil, do: S.setprop(ctx, "result", Result.new(nil))
      S.setprop(spec, "step", "prepare")

      {url, err} = Utility.make_url(ctx)

      if err != nil do
        {nil, err}
      else
        S.setprop(spec, "url", url)

        fetchdef =
          S.jm([
            "url", url,
            "method", S.getprop(spec, "method"),
            "headers", S.getprop(spec, "headers")
          ])

        signal = S.getprop(S.getprop(ctx, "ctrl"), "signal")
        if is_function(signal, 0), do: S.setprop(fetchdef, "signal", signal)

        body = S.getprop(spec, "body")
        scalar = is_binary(body) or is_number(body) or is_boolean(body)

        # A map or a list is JSON, and so is a scalar on a point that declares
        # a JSON body. Anything else goes as given.
        cond do
          body == nil ->
            :ok

          S.isnode(body) or (scalar and Media.json_request?(S.getprop(ctx, "point"))) ->
            S.setprop(fetchdef, "body", S.jsonify(body))

          true ->
            S.setprop(fetchdef, "body", body)
        end

        {fetchdef, nil}
      end
    end
  end
end
