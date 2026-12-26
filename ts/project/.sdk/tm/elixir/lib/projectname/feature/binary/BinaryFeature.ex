# ProjectName SDK binary feature: the checks a download passes, in order,
# and the copy of its body into a sink.
#
# A sink is %{state, write: fn state, chunk -> state, commit: fn state,
# abort: fn state}: each chunk is handed on as it arrives, at constant memory.

defmodule ProjectName.BinaryFeature do
  alias Voxgig.Struct, as: S
  alias ProjectName.Context
  alias ProjectName.Transfer

  @digests ["sha-512", "sha-256"]

  # Controls, line and paragraph separators, format characters (the
  # bidirectional ones among them) and the characters a file system reserves.
  @unsafe_name ~r/[\x{0}-\x{1f}\x{7f}-\x{9f}\x{2028}\x{2029}\p{Cf}:*?"<>|]/u

  # The name a server gives a file, made safe to join to a directory: its
  # base name, without unsafe characters or leading dots, never `.` or `..`,
  # at most 255 bytes cut at a character.
  def safe_name(name) when is_binary(name) do
    if not String.valid?(name) do
      nil
    else
      base =
        name
        |> String.split(["/", "\\"])
        |> List.last()
        |> String.replace(@unsafe_name, "")
        |> String.replace(~r/^\.+/u, "")
        |> String.replace(~r/[. ]+$/u, "")

      if String.replace(base, ~r/[\s.]/u, "") == "" do
        nil
      else
        base = if Regex.match?(~r/^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i, base), do: "_" <> base, else: base
        cut_utf8(base, 255)
      end
    end
  end

  def safe_name(_name), do: nil

  # At most `max` bytes, cut at a character boundary.
  def cut_utf8(text, max) when byte_size(text) <= max, do: text

  def cut_utf8(text, max) do
    text
    |> String.codepoints()
    |> Enum.reduce_while({[], 0}, fn c, {out, n} ->
      if n + byte_size(c) > max, do: {:halt, {out, n}}, else: {:cont, {[out, c], n + byte_size(c)}}
    end)
    |> elem(0)
    |> IO.iodata_to_binary()
  end

  # The parameters after the type, each a token or a quoted string; the
  # first of a name wins.
  def disposition_params(header) do
    rest =
      case :binary.match(to_string(header), ";") do
        {at, _} -> binary_part(to_string(header), at, byte_size(to_string(header)) - at)
        :nomatch -> ""
      end

    params(rest, %{})
  end

  defp params(text, acc) do
    case Regex.run(~r/^\s*;\s*([^=;\s]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))/s, text) do
      [whole | groups] ->
        name = String.downcase(Enum.at(groups, 0))
        value =
          case groups do
            [_, quoted] -> Regex.replace(~r/\\(.)/s, quoted, "\\1")
            [_, "", plain] -> String.trim(plain)
          end

        acc = Map.put_new(acc, name, value)
        params(binary_part(text, byte_size(whole), byte_size(text) - byte_size(whole)), acc)

      nil ->
        case :binary.match(text, ";") do
          {0, _} -> params(binary_part(text, 1, byte_size(text) - 1), acc)
          {at, _} -> params(binary_part(text, at, byte_size(text) - at), acc)
          :nomatch -> acc
        end
    end
  end

  # RFC 6266: an extended `filename*` in UTF-8 wins over a plain `filename`;
  # one that does not decode falls back to it.
  def disposition_name(header) do
    p = disposition_params(header)

    ext =
      case Regex.run(~r/^utf-8'[^']*'(.*)$/is, p["filename*"] || "") do
        [_, value] ->
          if Regex.match?(~r/^(?:[^%]|%[0-9A-Fa-f]{2})*$/s, value), do: safe_name(URI.decode(value)), else: nil

        _ ->
          nil
      end

    ext || if(p["filename"] != nil, do: safe_name(p["filename"]), else: nil)
  end

  @digest_value ~r/^:(?:[A-Za-z0-9+\/]{4})*(?:[A-Za-z0-9+\/]{2}==|[A-Za-z0-9+\/]{3}=)?:$/

  # Digest fields: the strongest SHA-2 digest offered, the last of an
  # algorithm counting; one whose value does not parse is %{"invalid" => alg}.
  def offered_digest(header) do
    found =
      header
      |> to_string()
      |> String.split(",")
      |> Enum.flat_map(fn item ->
        case String.split(item, "=", parts: 2) do
          [alg, value] -> [{String.downcase(String.trim(alg)), String.trim(value)}]
          _ -> []
        end
      end)
      |> Map.new()

    case Enum.find(@digests, &Map.has_key?(found, &1)) do
      nil ->
        nil

      alg ->
        if Regex.match?(@digest_value, found[alg]),
          do: %{"algorithm" => alg, "value" => String.slice(found[alg], 1..-2//1)},
          else: %{"algorithm" => alg, "invalid" => true}
    end
  end

  def range_header(%{"last" => last}) when last != nil, do: "bytes=-#{last}"
  def range_header(%{"start" => start, "length" => length}), do: "bytes=#{start}-#{start + length - 1}"

  def valid_range?(range) when is_map(range) do
    whole = fn n, min -> is_integer(n) and n >= min and n <= Transfer.safe() end

    (whole.(range["last"], 1) and range["start"] == nil and range["length"] == nil) or
      (whole.(range["start"], 0) and whole.(range["length"], 1) and range["last"] == nil and
         range["start"] + range["length"] - 1 <= Transfer.safe())
  end

  def valid_range?(_range), do: false

  def header(headers, name), do: Transfer.header(headers, name)

  # Every chunk of a response body, as bytes: from its reader where it has one.
  def body_chunks(response) do
    stream = S.getprop(response, "stream")
    read = S.getprop(response, "bytes_func")
    body = S.getprop(response, "body")

    cond do
      stream != nil -> stream
      is_function(read, 0) -> [read.()]
      is_binary(body) -> [body]
      body != nil and Enumerable.impl_for(body) != nil -> body
      true -> []
    end
  end

  def cancel(response), do: Transfer.cancel_body(response)

  defp fail(ctx, code, msg), do: raise(Context.make_error(ctx, code, msg))

  # The checks an answer must pass before a byte of it is taken, and what its
  # body must then add up to.
  def expect(f, ctx, response, transfer, mode) do
    opts = S.getprop(f, "options")
    plugins = S.getprop(f, "plugins") || %{}
    headers = S.getprop(response, "headers")
    status = S.getprop(response, "status")
    info = %{"status" => status}
    S.setprop(transfer, "status", status)

    Transfer.answered_status(ctx, response)
    type = Transfer.answered_file(ctx, headers, S.getprop(opts, "identity") != false)
    encoded = Transfer.content_coding(headers) != ""

    info = Map.put(info, "type", type)
    etag = header(headers, "etag")
    info = if etag != "", do: Map.put(info, "etag", etag), else: info
    name = disposition_name(header(headers, "content-disposition"))
    info = if name != nil, do: Map.put(info, "name", name), else: info

    declared = Transfer.header_integer(headers, "content-length")

    if declared == :unfit and not encoded do
      fail(ctx, "binary_too_large", "response: body declares a length that does not fit a safe integer")
    end

    declared = if is_integer(declared) and not encoded, do: declared, else: nil
    range = S.getprop(transfer, "range")

    {length, info} =
      cond do
        status == 206 ->
          answered = Transfer.content_range(header(headers, "content-range"))

          if not Transfer.range_answered?(range, answered) do
            if S.getprop(transfer, "resumeFrom") != nil do
              fail(ctx, "binary_resume_invalid", "The resume token does not fit this download: the server " <>
                "answered a range other than the rest of the file.")
            end

            fail(ctx, "binary_truncated", if(range == nil,
              do: "The server answered part of a file where the whole was asked for.",
              else: "The server answered a range other than the one asked for (" <>
                String.replace(range_header(range), "bytes=", "") <> ")."))
          end

          r = %{"start" => answered.first, "end" => answered.last}
          r = if answered.total != nil, do: Map.put(r, "total", answered.total), else: r
          info = Map.put(info, "range", r)
          {answered.last - answered.first + 1, if(answered.total != nil, do: Map.put(info, "size", answered.total), else: info)}

        range != nil and S.getprop(transfer, "acceptWhole") != true ->
          fail(ctx, "binary_range_ignored", "The server answered the whole file where a range was " <>
            "asked for; pass acceptWhole: true to take it.")

        declared != nil ->
          {declared, Map.put(info, "size", declared)}

        true ->
          {nil, info}
      end

    S.setprop(transfer, "total", length)
    memory = mode == "memory"
    max = ProjectName.Transfer.max_buffer(ctx)

    if memory and length != nil and length > max do
      fail(ctx, "binary_too_large",
        "response: body of #{length} bytes exceeds #{ProjectName.Option.path("limit.buffer")} (#{trunc(max)} bytes)")
    end

    offered = if status == 206, do: "", else: header(headers, "repr-digest")
    digest = offered_digest(header(headers, "content-digest")) || offered_digest(offered)
    # A resume's partial answer: the plugin asks for a digest of the whole file.
    require = S.getprop(opts, "requireDigest") == true and
      not (status == 206 and S.getprop(transfer, "resumeFrom") != nil)

    if digest != nil and digest["invalid"] == true and not encoded do
      fail(ctx, "binary_digest_mismatch", "The server's " <> digest["algorithm"] <> " digest is not a base64 value.")
    end

    cond do
      encoded and require ->
        fail(ctx, "binary_digest_required", "The server answered a coded file, whose digest cannot be verified, " <>
          "and this SDK requires one (option " <> ProjectName.Option.feature_path("binary", "requireDigest") <> ").")

      digest == nil and require ->
        fail(ctx, "binary_digest_required", "The server offered no SHA-256 or SHA-512 digest, and this " <>
          "SDK requires one (option " <> ProjectName.Option.feature_path("binary", "requireDigest") <> ").")

      digest != nil and plugins["digest"] == nil and require ->
        fail(ctx, "binary_feature_inactive", "A digest cannot be verified without the binary feature's " <>
          "digest plugin, which this SDK does not have active.")

      true ->
        :ok
    end

    # RFC 9530 digests are of the coded bytes, which a decoded body is not.
    info =
      cond do
        digest == nil or digest["invalid"] == true -> info
        encoded -> Map.put(info, "digest", %{"algorithm" => digest["algorithm"], "verified" => false, "reason" => "coded"})
        true -> Map.put(info, "digest", %{"algorithm" => digest["algorithm"], "verified" => false})
      end

    digest = if encoded or (digest != nil and digest["invalid"] == true), do: nil, else: digest

    S.setprop(transfer, "info", info)

    %{
      coded: encoded,
      length: length,
      cap: cond do
        memory -> max
        length == nil -> Transfer.numeric_option(S.getprop(opts, "maxBytes"), 1_073_741_824)
        true -> nil
      end,
      cap_name:
        if(memory,
          do: ProjectName.Option.path("limit.buffer"),
          else: ProjectName.Option.feature_path("binary", "maxBytes")),
      digest: if(plugins["digest"] == nil, do: nil, else: digest)
    }
  end

  # The body's chunks, counted and hashed as they pass; the last read fails
  # when the count or the digest is not what the answer declared.
  def verified(f, ctx, response, transfer, expect) do
    plugins = S.getprop(f, "plugins") || %{}
    hasher = if expect.digest == nil, do: nil, else: plugins["digest"].hasher.(expect.digest["algorithm"])
    S.setprop(transfer, "attempt", (S.getprop(transfer, "attempt") || 0) + 1)
    S.setprop(transfer, "count", 0)
    tick = S.getprop(transfer, "tick")

    failed = fn e -> raise Transfer.body_failure(ctx, e, S.getprop(transfer, "count"), expect.length) end

    Stream.transform(
      Transfer.guarded(body_chunks(response), failed),
      fn -> hasher end,
      fn chunk, h ->
        chunk = if is_binary(chunk), do: chunk, else: to_string(chunk)
        count = S.getprop(transfer, "count") + byte_size(chunk)
        S.setprop(transfer, "count", count)

        if (err = Transfer.length_failure(ctx, count, expect.length, false)) != nil, do: raise(err)

        if is_number(expect.cap) and count > expect.cap do
          fail(ctx, "binary_too_large", "response: body is longer than " <> expect.cap_name <>
            " (#{trunc(expect.cap)} bytes)")
        end

        if is_function(tick, 1), do: tick.(false)
        {[chunk], if(h == nil, do: nil, else: h.update.(h, chunk))}
      end,
      fn h ->
        count = S.getprop(transfer, "count")
        if (err = Transfer.length_failure(ctx, count, expect.length, true)) != nil, do: raise(err)

        if h != nil do
          if h.final.(h) != expect.digest["value"] do
            fail(ctx, "binary_digest_mismatch", "The file does not match its " <>
              expect.digest["algorithm"] <> " digest.")
          end

          info = S.getprop(transfer, "info")
          S.setprop(transfer, "info", put_in(info, ["digest", "verified"], true))
        end

        {[], h}
      end,
      # A body left unfinished is let go.
      fn _h -> cancel(response) end
    )
  end

  # Takes a checked answer: into the sink a mode names, or, deferred, as the
  # transfer's chunks for a reader. :ok, or {:error, err}.
  def receive_body(f, ctx, response, transfer, sink, mode, call) do
    try do
      expect = expect(f, ctx, response, transfer, mode)
      resume = (S.getprop(f, "plugins") || %{})["resume"]

      cond do
        mode == "defer" or sink == nil ->
          S.setprop(transfer, "chunks", verified(f, ctx, response, transfer, expect))
          S.setprop(transfer, "cancel", fn -> cancel(response) end)
          :ok

        true ->
          out =
            try do
              sink.(ctx, transfer)
            rescue
              e ->
                cancel(response)
                reraise e, __STACKTRACE__
            end

          # A sink that can be kept is resumed through, where the plugin is.
          if resume != nil and Map.has_key?(out, :keep) do
            resume.receive.(resume_env(f, call), ctx, response, transfer, expect, out)
            :ok
          else
            copy(ctx, response, verified(f, ctx, response, transfer, expect), out)
          end
      end
    rescue
      e ->
        cancel(response)
        {:error, e}
    catch
      kind, value ->
        cancel(response)
        :erlang.raise(kind, value, __STACKTRACE__)
    end
  end

  # What the resume plugin's loop needs of this module and of the call.
  defp resume_env(f, call) do
    opts = S.getprop(f, "options")
    digest = (S.getprop(f, "plugins") || %{})["digest"]

    %{
      body_chunks: &body_chunks/1,
      cancel: &cancel/1,
      offered_digest: &offered_digest/1,
      header: &header/2,
      option: fn name -> S.getprop(opts, name) end,
      hasher: if(digest == nil, do: nil, else: digest.hasher),
      expect: fn ctx, response, transfer -> expect(f, ctx, response, transfer, "sink") end,
      entity: call.name,
      match: call.match,
      keep_token: fn slot, token -> ProjectName.Feature.Binary.keep_token(call.entity, slot, token) end,
      drop_token: fn slot, part -> ProjectName.Feature.Binary.drop_token(call.entity, slot, part) end
    }
  end

  defp copy(ctx, response, chunks, out) do
    signal = S.getprop(S.getprop(ctx, "ctrl"), "signal")
    key = {__MODULE__, make_ref()}
    Process.put(key, out.state)

    try do
      Enum.each(chunks, fn chunk ->
        if is_function(signal, 0) and signal.() == true, do: raise(ProjectName.Utility.aborted(ctx))
        Process.put(key, out.write.(Process.get(key), chunk))
      end)

      out.commit.(Process.get(key))
      :ok
    rescue
      e ->
        out.abort.(Process.get(key))
        cancel(response)
        {:error, e}
    catch
      kind, value ->
        out.abort.(Process.get(key))
        cancel(response)
        :erlang.raise(kind, value, __STACKTRACE__)
    after
      Process.delete(key)
    end
  end
end
