# ProjectName SDK binary feature, session-tus plugin: tus 1.0.0, the core
# protocol. The client sends Tus-Resumable on every request, appends with
# Upload-Offset, and reads the offset back from the answer. No extension is
# asked for.

defmodule ProjectName.Feature.Binary.Plugin.SessionTus do
  alias ProjectName.Transfer

  @version "1.0.0"

  @append_type "application/offset+octet-stream"

  def plugin do
    %{
      name: "session-tus",
      dialect: "tus",
      revision: "tus 1.0.0",
      offset_headers: fn -> %{"tus-resumable" => @version} end,
      append_headers: fn offset, _length, _last ->
        %{"tus-resumable" => @version, "upload-offset" => Integer.to_string(offset), "content-type" => @append_type}
      end,
      offset_of: &offset_of/1,
      size_of: &size_of/1
    }
  end

  # Digits only: nil where absent, :unfit where it does not fit a safe integer.
  def offset_of(headers), do: Transfer.header_integer(headers, "upload-offset")

  def size_of(headers), do: Transfer.header_integer(headers, "upload-length")
end
