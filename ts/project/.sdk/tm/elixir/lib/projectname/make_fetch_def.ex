# ProjectName SDK utility: make_fetch_def

defmodule ProjectName.MakeFetchDef do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Media, Plain, Result, Utility}
  alias ProjectName.PrepareHeaders, as: P

  @spec make_fetch_def_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_fetch_def_impl(ctx) do
    spec = S.getprop(ctx, "spec")

    if spec == nil do
      {nil, Context.make_error(ctx, "fetchdef_no_spec", "Expected context spec property to be defined.")}
    else
      if S.getprop(ctx, "result") == nil, do: S.setprop(ctx, "result", Result.new(nil))
      S.setprop(spec, "step", "prepare")

      # A hook may have set these.
      for part <- ["params", "query"],
          do: S.setprop(spec, part, Plain.name_map(S.getprop(spec, part)) || S.jm([]))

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

        json = Media.json_request?(S.getprop(ctx, "point"))

        # A text goes as given, but on a point that declares a JSON body, and so
        # does a body in pieces, whole where they are a list. Anything else is
        # JSON, but where the point declares none, a body JSON has no form for is
        # the transport's to send.
        cond do
          body == nil ->
            {fetchdef, nil}

          is_struct(body, ProjectName.BodyPlan) and ProjectName.BodyPlan.spent?(body) ->
            {nil, Context.make_error(ctx, "binary_source_spent",
              "A stream source is read once, and this one has been: build a new one to send it again.")}

          is_struct(body, ProjectName.BodyPlan) ->
            plan_body(ctx, body, fetchdef)
            {fetchdef, nil}

          Plain.chunks?(body) or (is_binary(body) and not json) ->
            S.setprop(fetchdef, "body", if(is_list(body), do: IO.iodata_to_binary(body), else: body))
            {fetchdef, nil}

          not json and Plain.formless?(body) ->
            S.setprop(fetchdef, "body", body)
            {fetchdef, nil}

          true ->
            json_text(ctx, body, fetchdef)
        end
      end
    end
  end

  defp json_text(ctx, body, fetchdef) do
    S.setprop(fetchdef, "body", Plain.json_body(body))
    {fetchdef, nil}
  rescue
    err in ArgumentError ->
      # The error holds a copy of the body, which one that holds itself would never end.
      S.setprop(S.getprop(ctx, "spec"), "body", Plain.plain(body))
      {nil, Context.make_error(ctx, "request_body_encode", Exception.message(err))}
  end

  # A server may refuse a content type without a body. None does for a GET or a
  # HEAD, which keep the client's, and a call that passes a type itself keeps it.
  defp drop_unused_type(ctx, spec) do
    bare = S.getprop(spec, "body") == nil and S.getprop(spec, "method") not in ["GET", "HEAD"]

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
