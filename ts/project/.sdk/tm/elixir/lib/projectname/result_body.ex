# ProjectName SDK utility: result_body

defmodule ProjectName.ResultBody do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Fetcher, Media, ResultBasic, Transfer, Utility}

  @spec result_body_impl(Utility.vmap()) :: Utility.vmap() | nil
  def result_body_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")
    raw = S.getprop(S.getprop(S.getprop(ctx, "utility"), "codec"), "raw")
    status = S.getprop(result, "status")

    cond do
      result != nil and response != nil and is_function(raw, 1) and
        S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "kind") == "raw" and
        S.getprop(result, "err") == nil and S.getprop(response, "err") == nil and
        is_integer(status) and status < 400 ->
        raw.(ctx)

      result != nil and response != nil and S.getprop(result, "err") == nil and
        (S.getprop(response, "stream") != nil or S.getprop(response, "body") != nil) and
          event_answer?(ctx, status, S.getprop(response, "headers")) ->
        read_events(ctx, response, result)

      true ->
        previewed =
          is_integer(status) and status >= 400 and S.getprop(response, "stream") != nil and
            Media.binary_response?(S.getprop(ctx, "point"), body_header(S.getprop(response, "headers"), "content-type"))

        if previewed, do: error_preview(response)

        json_body(ctx, response, result, previewed)
    end

    result
  end

  # An event stream where the model gives JSON. A list keeps its error: a
  # stream is no list of records.
  defp event_answer?(ctx, status, headers) do
    S.getprop(S.getprop(ctx, "op"), "name") != "list" and
      S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "kind") != "raw" and
      Media.event_stream?(status, headers)
  end

  # The most bytes a transport reads of an answer that is text: one past the
  # bound, by which it is refused, and none where it states a length past it.
  # nil for an answer that is read whole, as each one to a raw request is.
  @spec text_bound(Utility.vmap(), integer(), term()) :: non_neg_integer() | nil
  def text_bound(ctx, status, headers) do
    declared = S.getprop(S.getprop(ctx, "point"), "response")

    text =
      if S.getprop(declared, "kind") == "raw",
        do: status < 400 and S.getprop(declared, "binary") != true,
        else: S.getprop(S.getprop(ctx, "out"), "direct") == nil and event_answer?(ctx, status, headers)

    if text do
      stated = Transfer.header_integer(headers, "content-length")
      max = Transfer.max_buffer(ctx)
      if stated == :unfit or (stated != nil and stated > max), do: 0, else: max + 1
    end
  end

  # An event stream's text as the record. JSON sent under this type is read as
  # JSON. A stream is read once, so its text comes first.
  defp read_events(ctx, response, result) do
    streamed = S.getprop(response, "stream") != nil
    {given, failed} = if streamed, do: {nil, nil}, else: events_json(ctx, response)

    if given != nil do
      body = S.getprop(response, "body")
      S.setprop(result, "body", given)
      if is_binary(body), do: S.setprop(result, "text", body)
    else
      case if(failed == nil, do: read_text(ctx, response), else: {:error, failed}) do
        {:ok, text} ->
          # The reader takes a word for the literal it starts like: only a map
          # or a list is JSON here.
          json =
            case streamed and Fetcher.safe_json(Media.json_text(text)) do
              {:ok, v} -> if S.ismap(v) or S.islist(v), do: v
              _ -> nil
            end

          S.setprop(result, "body", json || text_record(text))
          S.setprop(result, "text", text)

        {:error, err} ->
          S.setprop(result, "err", err)
      end
    end
  end

  # What the transport's json gives, nil where its text is no JSON, and any other
  # failure of it.
  defp events_json(ctx, response) do
    jf = S.getprop(response, "json_func")
    {if(is_function(jf, 0), do: jf.()), nil}
  rescue
    err ->
      if json_failure?(err),
        do: {nil, nil},
        else: {nil, read_error(ctx, S.getprop(response, "status"), S.getprop(response, "headers"), err)}
  end

  # Whether the record is an event stream's text, which no response transform
  # reads.
  @spec event_record?(Utility.vmap()) :: boolean()
  def event_record?(ctx) do
    result = S.getprop(ctx, "result")

    is_binary(S.getprop(S.getprop(result, "body"), Media.raw_body_key())) and
      event_answer?(ctx, S.getprop(result, "status"), S.getprop(S.getprop(ctx, "response"), "headers"))
  end

  # The whole body as text, within the bound.
  def read_text(ctx, response) do
    case read_bounded(ctx, response, Transfer.max_buffer(ctx), "response_too_large") do
      {:ok, bytes} -> {:ok, Fetcher.lossy_text(bytes)}
      failed -> failed
    end
  end

  def text_record(text), do: S.jm([Media.raw_body_key(), text])

  defp body_too_large(ctx, code, max, declared) do
    Context.make_error(ctx, code, "response: body " <>
      if(declared == nil, do: "is longer than", else: "of #{declared} bytes exceeds") <>
      " " <> ProjectName.Option.path("limit.buffer") <> " (#{max} bytes)")
  end

  # The transport's bytes where it kept them apart from the text it decoded;
  # a body that arrives in chunks is an enumerable of binaries.
  defp body_of(response) do
    read = S.getprop(response, "bytes_func")
    stream = S.getprop(response, "stream")

    cond do
      stream != nil -> stream
      is_function(read, 0) -> read.()
      true -> S.getprop(response, "body")
    end
  end

  # {:ok, bytes} or {:error, err}: refused by the declared length before a
  # byte is pulled, else by the count as it arrives. A file (`strict`) is
  # also held to its declared length, and a read that fails is truncated.
  def read_bounded(ctx, response, max, code, strict \\ false) do
    declared = Transfer.header_integer(S.getprop(response, "headers"), "content-length")

    cond do
      declared == :unfit ->
        Transfer.cancel_body(response)
        {:error, Context.make_error(ctx, code, "response: body declares a length that does not fit a safe integer")}

      declared != nil and declared > max ->
        Transfer.cancel_body(response)
        {:error, body_too_large(ctx, code, max, declared)}

      true ->
        length = if strict, do: declared, else: nil
        body = body_of(response)
        chunks = if is_binary(body) or body == nil, do: [body || ""], else: body
        counted = :counters.new(1, [])

        failed = fn e ->
          raise if(strict,
                  do: Transfer.body_failure(ctx, e, :counters.get(counted, 1), length),
                  else: read_error(ctx, S.getprop(response, "status"), S.getprop(response, "headers"), e)
                )
        end

        try do
          Enum.reduce_while(Transfer.guarded(chunks, failed), {:ok, [], 0}, fn chunk, {:ok, acc, count} ->
            bytes = if is_binary(chunk), do: chunk, else: to_string(chunk)
            count = count + byte_size(bytes)
            :counters.put(counted, 1, count)

            cond do
              (err = Transfer.length_failure(ctx, count, length, false)) != nil -> {:halt, {:error, err}}
              count > max -> {:halt, {:error, body_too_large(ctx, code, max, nil)}}
              true -> {:cont, {:ok, [acc, bytes], count}}
            end
          end)
          |> case do
            {:ok, acc, count} ->
              case Transfer.length_failure(ctx, count, length, true) do
                nil -> {:ok, IO.iodata_to_binary(acc)}
                err -> {:error, err}
              end

            err ->
              err
          end
        rescue
          e in ProjectName.Error -> {:error, e}
        end
    end
  end

  @error_body_max 65536

  # An error answer to a file point, read to a small bound for its preview
  # and the rest let go. A body the transport read whole (:httpc gives any
  # status but a 200 or a 206 whole) is bounded by maxBuffer alone.
  defp error_preview(response) do
    taken =
      try do
        Enum.reduce_while(response |> S.getprop("stream") |> Transfer.guarded(& raise(&1)), {[], 0}, fn chunk, {acc, n} ->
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

    Transfer.cancel_body(response)
    text = Fetcher.lossy_text(taken)
    S.setprop(response, "body", text)

    case text |> Media.json_text() |> Fetcher.safe_json() do
      {:ok, v} -> S.setprop(response, "json_func", fn -> v end)
      _ -> :ok
    end
  end

  defp json_body(ctx, response, result, previewed) do
    if result != nil and response != nil do
      jf = S.getprop(response, "json_func")
      body = S.getprop(response, "body")
      read = body != nil or S.getprop(response, "json_only") == true

      raised =
        cond do
          read and S.isfunc(jf) ->
            try do
              S.setprop(result, "body", jf.())
              nil
            rescue
              err -> err
            end

          not previewed and S.getprop(result, "err") != nil ->
            ProjectName.Transfer.cancel_body(response)
            nil

          true ->
            nil
        end

      if is_binary(body), do: S.setprop(result, "text", body)

      if raised != nil or S.getprop(response, "unreadable") == true do
        spec = S.getprop(ctx, "spec")
        sent = if spec != nil, do: S.getprop(spec, "headers")
        {status, headers, failed} = {S.getprop(result, "status"), S.getprop(result, "headers"), S.getprop(result, "err")}

        S.setprop(result, "err",
          if(raised == nil,
            do: unreadable_body(ctx, status, headers, body, sent, failed),
            else: body_error(ctx, status, headers, sent, failed, raised)
          ))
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

  # What a transport's json raised, as a call reports it.
  @spec body_error(Utility.vmap(), integer(), term(), term(), term(), Exception.t()) :: term()
  def body_error(ctx, status, headers, sent, failed, err) do
    cond do
      json_failure?(err) -> unreadable_body(ctx, status, headers, nil, sent, failed)
      failed != nil -> failed
      true -> read_error(ctx, status, headers, err)
    end
  end

  # Erlang's own parser gives these reasons; a library's failure is named for it.
  defp json_failure?(%ErlangError{original: reason}) do
    reason == :unexpected_end or match?({kind, _} when kind in [:invalid_byte, :unexpected_sequence], reason)
  end

  defp json_failure?(%ProjectName.Error{}), do: false
  defp json_failure?(%name{}), do: inspect(name) =~ ~r/json|jason|poison/i

  # A body that stopped before its end, named by the failure's kind alone: its
  # message can carry a value.
  defp read_error(_ctx, _status, _headers, %ProjectName.Error{} = err), do: err

  defp read_error(ctx, status, headers, %name{} = err) do
    if ProjectName.Feature.cancelled?(S.getprop(S.getprop(ctx, "ctrl"), "signal")) do
      Context.make_error(ctx, "request_aborted", "request aborted")
    else
      type = body_header(headers, "content-type")

      e =
        Context.make_error(ctx, "response_body_read",
          "response: body could not be read (" <> inspect(name) <> ") (HTTP " <> to_string(status) <>
            ", content-type " <> if(type == "", do: "none", else: type) <> ")")

      %{e | cause: err}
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
