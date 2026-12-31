# ProjectName SDK binary feature, session-rufh plugin: "Resumable Uploads for
# HTTP", pinned to draft-ietf-httpbis-resumable-upload-16 (interop version
# 11). Appends carry Upload-Offset and Upload-Complete, the last one true, and
# a server's Upload-Limit max-append-size bounds each.

defmodule ProjectName.Feature.Binary.Plugin.SessionRufh do
  alias ProjectName.Transfer

  @revision "draft-ietf-httpbis-resumable-upload-16"

  @interop "11"

  @append_type "application/partial-upload"

  def plugin do
    %{
      name: "session-rufh",
      dialect: "ietf",
      revision: @revision,
      offset_headers: fn -> %{"upload-draft-interop-version" => @interop} end,
      append_headers: fn offset, _length, last ->
        %{"upload-draft-interop-version" => @interop, "upload-offset" => Integer.to_string(offset),
          "upload-complete" => if(last, do: "?1", else: "?0"), "content-type" => @append_type}
      end,
      offset_of: &offset_of/1,
      size_of: &size_of/1,
      limit_of: &limit_of/1,
      complete_of: &complete_of/1
    }
  end

  # A value without the parameters a structured field may carry.
  defp bare_item(text), do: text |> String.split(";", parts: 2) |> hd() |> String.trim()

  # Digits only: nil where absent, :unfit where it does not fit a safe integer.
  def offset_of(headers), do: Transfer.integer_text(bare_item(Transfer.header(headers, "upload-offset")))

  def size_of(headers), do: Transfer.integer_text(bare_item(Transfer.header(headers, "upload-length")))

  # Upload-Complete is a structured boolean; anything else says nothing.
  def complete_of(headers) do
    case bare_item(Transfer.header(headers, "upload-complete")) do
      "?1" -> true
      "?0" -> false
      _ -> nil
    end
  end

  # Upload-Limit is a structured dictionary; only max-append-size bounds an
  # append, and zero is no bound.
  def limit_of(headers) do
    headers
    |> Transfer.header("upload-limit")
    |> String.split(",")
    |> Enum.find_value(fn item ->
      case Regex.run(~r/^\s*max-append-size\s*=\s*(\d+)\s*$/, bare_item(item)) do
        [_, digits] ->
          n = String.to_integer(digits)
          if n > 0 and n <= Transfer.safe(), do: n

        _ ->
          nil
      end
    end)
  end
end
