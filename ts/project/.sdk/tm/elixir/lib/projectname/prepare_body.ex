# ProjectName SDK utility: prepare_body

defmodule ProjectName.PrepareBody do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Media, PreparePath, Utility}
  alias ProjectName.PrepareHeaders, as: P

  @spec prepare_body_impl(Utility.vmap()) :: term()
  def prepare_body_impl(ctx) do
    op = S.getprop(ctx, "op")
    kind = S.getprop(S.getprop(S.getprop(ctx, "point"), "body"), "kind")

    body =
      if S.getprop(op, "input") != "data" do
        match_body(ctx)
      else
        refused = ProjectName.Binary.lift_sources(ctx)

        cond do
          refused != nil ->
            refused

          kind == "raw" ->
            case Map.get(S.getprop(ctx, "sources") || %{}, Media.raw_body_key()) do
              %ProjectName.BinarySource{kind: "bytes", data: data} -> data
              %ProjectName.BinarySource{} = src -> ProjectName.BodyPlan.new([src], src.type)
              raw -> if ProjectName.Transfer.streamed?(raw), do: read_within(ctx, raw), else: raw
            end

          kind in ["form", "multipart"] ->
            encode_body(ctx, kind, Utility.transform_request(ctx))

          true ->
            Utility.transform_request(ctx)
        end
      end

    if kind == "none", do: undeclared_body(ctx, body), else: body
  end

  # The definition declares no body, so one goes out only where the call gives
  # more than the operation's arguments. Without one, no content type is left to
  # declare it.
  defp undeclared_body(ctx, body) do
    if S.isempty(body) do
      headers = S.getprop(S.getprop(ctx, "spec"), "headers")
      own = P.placed("header", "content-type") in P.own_names(ctx)
      if not own, do: P.drop_headers(headers, ["content-type"])
      nil
    else
      body
    end
  end

  # A caller's bare stream as the body is read into memory before the first
  # attempt, so a retry sends the same bytes; past maxBuffer the read stops
  # there and the call fails before any request.
  defp read_within(ctx, stream) do
    max = ProjectName.Transfer.max_buffer(ctx)

    stream
    |> Enum.reduce_while({[], 0}, fn chunk, {acc, n} ->
      chunk = if is_binary(chunk), do: chunk, else: IO.iodata_to_binary(chunk)
      n = n + byte_size(chunk)
      if n > max, do: {:halt, :over}, else: {:cont, {[acc, chunk], n}}
    end)
    |> case do
      :over ->
        Context.make_error(ctx, "binary_too_large", "A stream given as the body is read into memory before " <>
          "it is sent, and this one is longer than #{ProjectName.Option.path("limit.buffer")} (#{max} bytes): send it as " <>
          "ProjectName.Binary.stream(client, stream), which the binary feature streams.")

      {acc, _} ->
        IO.iodata_to_binary(acc)
    end
  end

  # The encoded body, with its content type replacing any the headers carry:
  # a multipart boundary is the encoder's alone to choose.
  defp encode_body(ctx, kind, data) do
    encode = S.getprop(S.getprop(S.getprop(ctx, "utility"), "codec"), kind)

    encoded =
      if is_function(encode, 3),
        do: encode.(ctx, data, S.getprop(ctx, "sources") || %{}),
        else: Context.make_error(ctx, "body_codec_missing", "This SDK was generated without a " <> kind <> " encoder.")

    headers = S.getprop(S.getprop(ctx, "spec"), "headers")

    cond do
      H.is_error(encoded) ->
        encoded

      true ->
        if S.ismap(headers) do
          Enum.each(H.entries(headers), fn {k, _} ->
            if is_binary(k) and String.downcase(k) == "content-type", do: S.delprop(headers, k)
          end)

          S.setprop(headers, "content-type", encoded["type"])
        end

        encoded["body"]
    end
  end

  # A list, load or remove routed to a method with a body sends the match
  # fields that body declares, never a path parameter, and never a header,
  # cookie or query argument the body does not also declare as a field.
  defp match_body(ctx) do
    point = S.getprop(ctx, "point")

    case PreparePath.point_names(point, "fields") do
      [] ->
        nil

      fields ->
        reqmatch = S.getprop(ctx, "reqmatch")

        routed =
          PreparePath.point_names(point, "params") ++
            PreparePath.arg_names(point, "args.params") ++
            Enum.flat_map(["header", "cookie", "query"], &unkept_arg_names(point, &1))

        body = S.jm([])

        Enum.each(fields, fn name ->
          val = S.getprop(reqmatch, name)
          if val != nil and name != "$action" and name not in routed, do: S.setprop(body, name, val)
        end)

        body
    end
  end

  defp unkept_arg_names(point, kind) do
    defs = S.getpath(point, "args." <> kind)

    if S.islist(defs) and S.size(defs) > 0 do
      0..(S.size(defs) - 1)
      |> Enum.map(&S.getelem(defs, &1))
      |> Enum.reject(&(true == S.getprop(&1, "field")))
      |> Enum.map(&S.getprop(&1, "name"))
    else
      []
    end
  end
end
