# ProjectName SDK raw codec: a success body the model declares raw.

defmodule ProjectName.Codec.Raw do
  alias Voxgig.Struct, as: S
  alias ProjectName.{ResultBody, Transfer}

  # Text into the record under `$body`, and as the result's text; bytes only
  # into a binary handle's read, never into the record.
  def read(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")
    transfer = S.getprop(S.getprop(ctx, "ctrl"), "transfer")
    take = S.getprop(transfer, "receive")

    cond do
      # The binary feature's sink copy, when a transfer of its own asks.
      is_function(take, 2) ->
        case take.(ctx, response) do
          {:error, err} -> S.setprop(result, "err", err)
          _ -> :ok
        end

      true ->
        read_phase1(ctx, response, result, transfer)
    end

    result
  end

  defp read_phase1(ctx, response, result, transfer) do
    if S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "binary") == true do
      S.setprop(result, "body", nil)

      if S.getprop(transfer, "direction") == "read" do
        # The rules the binary feature holds a file to, by the same functions.
        checked =
          try do
            Transfer.answered_status(ctx, response)
            Transfer.answered_file(ctx, S.getprop(response, "headers"), true)
            ResultBody.read_bounded(ctx, response, Transfer.max_buffer(ctx), "binary_too_large", true)
          rescue
            e in ProjectName.Error ->
              Transfer.cancel_body(response)
              {:error, e}
          end

        case checked do
          {:ok, bytes} -> S.setprop(transfer, "bytes", bytes)
          {:error, err} -> S.setprop(result, "err", err)
        end
      end
    else
      case ResultBody.read_text(ctx, response) do
        {:ok, text} ->
          S.setprop(result, "body", ResultBody.text_record(text))
          S.setprop(result, "text", text)

        {:error, err} ->
          S.setprop(result, "err", err)
      end
    end
  end
end
