# ProjectName SDK utility: result_body

defmodule ProjectName.ResultBody do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Fetcher, Media, ResultBasic, Utility}

  @spec result_body_impl(Utility.vmap()) :: Utility.vmap() | nil
  def result_body_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")
    raw = S.getprop(S.getprop(S.getprop(ctx, "utility"), "codec"), "raw")
    status = S.getprop(result, "status")

    if result != nil and response != nil and is_function(raw, 1) and
         S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "kind") == "raw" and
         S.getprop(result, "err") == nil and S.getprop(response, "err") == nil and
         is_integer(status) and status < 400 do
      raw.(ctx)
    else
      previewed =
        is_integer(status) and status >= 400 and S.getprop(response, "stream") != nil and
          Media.binary_response?(S.getprop(ctx, "point"), body_header(S.getprop(response, "headers"), "content-type"))

      if previewed, do: error_preview(response)

      json_body(ctx, response, result, previewed)
    end

    result
  end

  @error_body_max 65536

  # An error answer to a file point, read to a small bound for its preview
  # and the rest let go. A body the transport read whole (:httpc gives any
  # status but a 200 or a 206 whole) is bounded by maxBuffer alone.
  defp error_preview(response) do
    taken =
      try do
        Enum.reduce_while(response |> S.getprop("stream") |> ProjectName.Transfer.guarded(& raise(&1)), {[], 0}, fn chunk, {acc, n} ->
          chunk = if is_binary(chunk), do: chunk, else: to_string(chunk)
          room = @error_body_max - n

          if byte_size(chunk) >= room,
            do: {:halt, {[acc, binary_part(chunk, 0, room)], @error_body_max}},
            else: {:cont, {[acc, chunk], n + byte_size(chunk)}}
        end)
        |> elem(0)
        |> IO.iodata_to_binary()
      rescue
        _ -> ""
      end

    ProjectName.Transfer.cancel_body(response)
    text = Fetcher.lossy_text(taken)
    S.setprop(response, "body", text)

    case Fetcher.safe_json(text) do
      {:ok, v} -> S.setprop(response, "json_func", fn -> v end)
      _ -> :ok
    end
  end

  defp json_body(ctx, response, result, previewed) do
    if result != nil and response != nil do
      jf = S.getprop(response, "json_func")
      body = S.getprop(response, "body")

      cond do
        jf != nil and body != nil and S.isfunc(jf) -> S.setprop(result, "body", jf.())
        not previewed and S.getprop(result, "err") != nil -> ProjectName.Transfer.cancel_body(response)
        true -> :ok
      end

      if is_binary(body), do: S.setprop(result, "text", body)

      if S.getprop(response, "unreadable") == true do
        spec = S.getprop(ctx, "spec")
        sent = if spec != nil, do: S.getprop(spec, "headers")

        S.setprop(result, "err",
          unreadable_body(ctx, S.getprop(result, "status"), S.getprop(result, "headers"), body, sent,
            S.getprop(result, "err")))
      end
    end

    result
  end

  @body_preview_length 160

  # A body that is not JSON. An HTTP failure keeps its own error, with the
  # response described; otherwise the code tells a wrong content type from
  # malformed JSON.
  @spec unreadable_body(Utility.vmap(), integer(), term(), term(), term(), term()) :: term()
  def unreadable_body(ctx, status, headers, text, sent, failed) do
    type = body_header(headers, "content-type")
    agent = to_string(Utility.clean(ctx, body_header(sent, "user-agent")))

    # Only text is quoted: bytes are a file's, by the model or by their type.
    quoted = text != nil and not Media.binary_response?(S.getprop(ctx, "point"), type)

    detail =
      "HTTP " <> to_string(status) <> ", content-type " <> if(type == "", do: "none", else: type) <>
        ", user-agent " <> if(agent == "", do: "transport default", else: agent) <>
        if(quoted, do: ", body: " <> body_preview(ctx, text), else: "")

    cond do
      match?(%ProjectName.Error{}, failed) ->
        %{failed | msg: failed.msg <> " (" <> detail <> ")"}

      failed != nil ->
        %RuntimeError{message: ResultBasic.err_msg(failed) <> " (" <> detail <> ")"}

      type == "" or String.contains?(String.downcase(type), "json") ->
        Context.make_error(ctx, "response_json_invalid", "response: body is not valid JSON (" <> detail <> ")")

      true ->
        Context.make_error(ctx, "response_content_type",
          "response: expected JSON, got " <> type <> " (" <> detail <> ")")
    end
  end

  def body_header(headers, name) do
    if S.ismap(headers) do
      case Enum.find(H.entries(headers), fn {k, _v} -> String.downcase(to_string(k)) == name end) do
        {_k, v} -> to_string(v)
        nil -> ""
      end
    else
      ""
    end
  end

  # Cleaned whole: a secret the bound would split could leave its prefix.
  defp body_preview(ctx, text) do
    flat = to_string(Utility.clean(ctx, String.trim(Regex.replace(~r/\s+/, to_string(text), " "))))
    points = String.codepoints(flat)

    if length(points) > @body_preview_length,
      do: Enum.join(Enum.take(points, @body_preview_length)) <> "...",
      else: flat
  end
end
