# ProjectName SDK raw codec: a success body read whole, to the maxBuffer bound.

defmodule ProjectName.Codec.Raw do
  alias Voxgig.Struct, as: S
  alias ProjectName.Context

  @default_max 16_777_216

  def max_buffer(ctx) do
    dflt = ProjectName.Transfer.numeric_option(S.getprop(ProjectName.Schema.optspec(), "maxBuffer"), @default_max)
    ProjectName.Transfer.numeric_option(S.getprop(S.getprop(ctx, "options"), "maxBuffer"), dflt)
  end

  defp too_large(ctx, code, max, declared) do
    Context.make_error(ctx, code, "response: body " <>
      if(declared == nil, do: "is longer than", else: "of #{declared} bytes exceeds") <>
      " maxBuffer (#{max} bytes)")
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
    alias ProjectName.Transfer
    declared = Transfer.header_integer(S.getprop(response, "headers"), "content-length")

    cond do
      declared == :unfit ->
        cancel(response)
        {:error, Context.make_error(ctx, code, "response: body declares a length that does not fit a safe integer")}

      declared != nil and declared > max ->
        cancel(response)
        {:error, too_large(ctx, code, max, declared)}

      true ->
        length = if strict, do: declared, else: nil
        body = body_of(response)
        chunks = if is_binary(body) or body == nil, do: [body || ""], else: body
        counted = :counters.new(1, [])
        failed = fn e -> raise Transfer.body_failure(ctx, e, :counters.get(counted, 1), length) end

        try do
          Enum.reduce_while(Transfer.guarded(chunks, failed), {:ok, [], 0}, fn chunk, {:ok, acc, count} ->
            bytes = if is_binary(chunk), do: chunk, else: to_string(chunk)
            count = count + byte_size(bytes)
            :counters.put(counted, 1, count)

            cond do
              (err = Transfer.length_failure(ctx, count, length, false)) != nil -> {:halt, {:error, err}}
              count > max -> {:halt, {:error, too_large(ctx, code, max, nil)}}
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

  # Releases a body left unread.
  def cancel(response), do: ProjectName.Transfer.cancel_body(response)

  # Text into the record under `$body`, and as the result's text; bytes only
  # into a binary handle's read, never into the record.
  def read(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")
    transfer = S.getprop(S.getprop(ctx, "ctrl"), "transfer")
    max = max_buffer(ctx)
    take = S.getprop(transfer, "receive")

    cond do
      # The binary feature's sink copy, when a transfer of its own asks.
      is_function(take, 2) ->
        case take.(ctx, response) do
          {:error, err} -> S.setprop(result, "err", err)
          _ -> :ok
        end

      true ->
        read_phase1(ctx, response, result, transfer, max)
    end

    result
  end

  defp read_phase1(ctx, response, result, transfer, max) do
    if S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "binary") == true do
      S.setprop(result, "body", nil)

      if S.getprop(transfer, "direction") == "read" do
        # The rules the binary feature holds a file to, by the same functions.
        checked =
          try do
            ProjectName.Transfer.answered_status(ctx, response)
            ProjectName.Transfer.answered_file(ctx, S.getprop(response, "headers"), true)
            read_bounded(ctx, response, max, "binary_too_large", true)
          rescue
            e in ProjectName.Error ->
              cancel(response)
              {:error, e}
          end

        case checked do
          {:ok, bytes} -> S.setprop(transfer, "bytes", bytes)
          {:error, err} -> S.setprop(result, "err", err)
        end
      end
    else
      case read_bounded(ctx, response, max, "response_too_large") do
        {:ok, bytes} ->
          text = ProjectName.Utility.lossy_text(bytes)
          S.setprop(result, "body", S.jm(["$body", text]))
          S.setprop(result, "text", text)
        {:error, err} -> S.setprop(result, "err", err)
      end
    end
  end
end
