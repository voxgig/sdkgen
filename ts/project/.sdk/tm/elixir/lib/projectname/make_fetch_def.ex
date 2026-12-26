# ProjectName SDK utility: make_fetch_def

defmodule ProjectName.MakeFetchDef do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Media, Result, Utility}
  alias ProjectName.PrepareHeaders, as: P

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
        drop_unused_type(ctx, spec)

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

        transfer = S.getprop(ctx, "transfer")
        if S.ismap(transfer), do: S.setprop(fetchdef, "transfer", transfer)

        # The core read of a file asks for the bytes as stored.
        if S.ismap(transfer) and S.getprop(transfer, "direction") == "read" and S.getprop(transfer, "receive") == nil do
          headers = S.jm([])

          Enum.each(H.entries(H.or_(S.getprop(fetchdef, "headers"), S.jm([]))), fn {k, v} ->
            if String.downcase(to_string(k)) != "accept-encoding", do: S.setprop(headers, k, v)
          end)

          S.setprop(headers, "accept-encoding", "identity")
          S.setprop(fetchdef, "headers", headers)
        end
        signal = S.getprop(S.getprop(ctx, "ctrl"), "signal")
        if is_function(signal, 0), do: S.setprop(fetchdef, "signal", signal)

        # A map or a list is JSON, and so is a scalar on a point that declares
        # a JSON body. Anything else goes as given.
        cond do
          body == nil ->
            {fetchdef, nil}

          is_struct(body, ProjectName.BodyPlan) and ProjectName.BodyPlan.spent?(body) ->
            {nil, Context.make_error(ctx, "binary_source_spent",
              "A stream source is read once, and this one has been: build a new one to send it again.")}

          is_struct(body, ProjectName.BodyPlan) ->
            plan_body(ctx, body, fetchdef)
            {fetchdef, nil}

          S.isnode(body) or (scalar and Media.json_request?(S.getprop(ctx, "point"))) ->
            S.setprop(fetchdef, "body", S.jsonify(body, S.jm(["indent", 0])))
            {fetchdef, nil}

          true ->
            S.setprop(fetchdef, "body", body)
            {fetchdef, nil}
        end
      end
    end
  end

  # A server may refuse a content type without a body. A GET, where none does,
  # keeps the client's, and a call that passes a type itself keeps its own.
  defp drop_unused_type(ctx, spec) do
    kind = S.getprop(S.getprop(S.getprop(ctx, "point"), "body"), "kind")
    bare = S.getprop(spec, "body") == nil and ("DELETE" == S.getprop(spec, "method") or "none" == kind)

    if bare and P.placed("header", "content-type") not in P.own_names(ctx),
      do: P.drop_headers(S.getprop(spec, "headers"), ["content-type"])
  end

  # A body streamed from its sources: sized where every part is, and opened
  # again for another attempt only where every source can be read again.
  defp plan_body(ctx, plan, fetchdef) do
    S.setprop(fetchdef, "body", ProjectName.BodyPlan.open(plan, ctx))
    headers = S.jm([])

    Enum.each(H.entries(H.or_(S.getprop(fetchdef, "headers"), S.jm([]))), fn {k, v} ->
      if String.downcase(to_string(k)) != "content-length", do: S.setprop(headers, k, v)
    end)

    size = ProjectName.BodyPlan.size(plan)
    if size != nil, do: S.setprop(headers, "content-length", Integer.to_string(size))
    S.setprop(fetchdef, "headers", headers)

    if ProjectName.BodyPlan.replayable?(plan),
      do: S.setprop(fetchdef, "reopen", fn -> ProjectName.BodyPlan.open(plan, ctx) end)
  end
end
