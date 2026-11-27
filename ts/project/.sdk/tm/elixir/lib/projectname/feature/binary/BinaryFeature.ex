# ProjectName SDK binary feature: the checks a download passes, in order,
# and the copy of its body into a sink.
#
# A sink is %{state, write: fn state, chunk -> state, commit: fn state,
# abort: fn state}: each chunk is handed on as it arrives, at constant memory.

defmodule ProjectName.BinaryFeature do
  alias Voxgig.Struct, as: S
  alias ProjectName.Context
  alias ProjectName.Helpers, as: H

  @digests ["sha-512", "sha-256"]

  # The name a server gives a file, made safe to join to a directory: its
  # base name, without control or reserved characters, never `.` or `..`.
  def safe_name(name) when is_binary(name) do
    if not String.valid?(name) do
      nil
    else
      base =
        name
        |> String.split(["/", "\\"])
        |> List.last()
        |> String.replace(~r/[\x{0}-\x{1f}\x{7f}:*?"<>|]/u, "")
        |> String.replace(~r/[. ]+$/u, "")

      if String.trim(String.replace(base, ".", "")) == "" do
        nil
      else
        base = if Regex.match?(~r/^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i, base), do: "_" <> base, else: base
        cut(base)
      end
    end
  end

  def safe_name(_name), do: nil

  defp cut(base) when byte_size(base) <= 255, do: base
  defp cut(base), do: cut(String.slice(base, 0..-2//1))

  # RFC 6266: an extended `filename*` wins over a plain `filename`.
  def disposition_name(header) do
    header = to_string(header)

    ext =
      case Regex.run(~r/filename\*\s*=\s*[^']*'[^']*'([^;]*)/i, header) do
        [_, value] ->
          try do
            safe_name(URI.decode(String.trim(value)))
          rescue
            _ -> nil
          end

        _ ->
          nil
      end

    ext ||
      case Regex.run(~r/filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))/i, header) do
        [_, quoted] -> safe_name(Regex.replace(~r/\\(.)/, quoted, "\\1"))
        [_, "", plain] -> safe_name(String.trim(plain))
        _ -> nil
      end
  end

  # Digest fields: the strongest SHA-2 digest offered, if any.
  def offered_digest(header) do
    found =
      header
      |> to_string()
      |> String.split(",")
      |> Enum.flat_map(fn item ->
        case Regex.run(~r/^\s*([a-z0-9-]+)\s*=\s*:([A-Za-z0-9+\/=]*):\s*$/i, item) do
          [_, alg, value] -> [{String.downcase(alg), value}]
          _ -> []
        end
      end)
      |> Map.new()

    case Enum.find(@digests, &Map.has_key?(found, &1)) do
      nil -> nil
      alg -> %{"algorithm" => alg, "value" => found[alg]}
    end
  end

  def essence(type), do: (type || "") |> to_string() |> String.split(";") |> hd() |> String.trim() |> String.downcase()

  # A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
  def declared_type?(point, answered) do
    res = S.getprop(point, "response")
    alts = S.getprop(res, "alternatives")
    others = if S.islist(alts), do: Enum.map(H.entries(alts), fn {_, a} -> S.getprop(a, "media") end), else: []
    declared = [S.getprop(res, "media") | others] |> Enum.map(&essence/1) |> Enum.reject(&(&1 == ""))

    answered != "" and
      Enum.any?(declared, fn media ->
        media == answered or media == "*/*" or
          (String.ends_with?(media, "/*") and String.starts_with?(answered, String.slice(media, 0..-2//1)))
      end)
  end

  def range_header(%{"last" => last}) when last != nil, do: "bytes=-#{last}"
  def range_header(%{"start" => start, "length" => length}), do: "bytes=#{start}-#{start + length - 1}"

  def valid_range?(range) when is_map(range) do
    whole = fn n, min -> is_integer(n) and n >= min end

    (whole.(range["last"], 1) and range["start"] == nil and range["length"] == nil) or
      (whole.(range["start"], 0) and whole.(range["length"], 1) and range["last"] == nil)
  end

  def valid_range?(_range), do: false

  def header(headers, name) do
    if S.ismap(headers) do
      Enum.find_value(H.entries(headers), "", fn {k, v} ->
        if String.downcase(to_string(k)) == name, do: to_string(v)
      end)
    else
      ""
    end
  end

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

  def cancel(response) do
    cancel = S.getprop(response, "cancel")
    if is_function(cancel, 0), do: cancel.()
    :ok
  end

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

    encoding = essence(header(headers, "content-encoding"))
    encoded = encoding != "" and encoding != "identity"

    if encoded and S.getprop(opts, "identity") != false do
      fail(ctx, "binary_type_unexpected", "The server answered a file compressed (content-encoding " <>
        encoding <> "), which a file transfer never decodes.")
    end

    type = essence(header(headers, "content-type"))

    if not declared_type?(S.getprop(ctx, "point"), type) do
      fail(ctx, "binary_type_unexpected", "The server answered " <>
        if(type == "", do: "no media type", else: type) <> " where the operation declares " <>
        essence(S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "media")) <> ".")
    end

    info = Map.put(info, "type", type)
    etag = header(headers, "etag")
    info = if etag != "", do: Map.put(info, "etag", etag), else: info
    name = disposition_name(header(headers, "content-disposition"))
    info = if name != nil, do: Map.put(info, "name", name), else: info

    cl = String.trim(header(headers, "content-length"))
    declared = if Regex.match?(~r/^\d+$/, cl) and not encoded, do: String.to_integer(cl), else: nil
    range = S.getprop(transfer, "range")

    {length, info} =
      cond do
        status == 206 ->
          m = Regex.run(~r/^bytes\s+(\d+)-(\d+)\/(\d+|\*)$/i, String.trim(header(headers, "content-range")))
          {first, last, total} =
            case m do
              [_, a, b, t] -> {String.to_integer(a), String.to_integer(b), if(t == "*", do: nil, else: String.to_integer(t))}
              _ -> {nil, nil, nil}
            end

          if not range_asked?(range, first, last, total) do
            fail(ctx, "binary_truncated", if(range == nil,
              do: "The server answered part of a file where the whole was asked for.",
              else: "The server answered a range other than the one asked for (" <>
                String.replace(range_header(range), "bytes=", "") <> ")."))
          end

          r = %{"start" => first, "end" => last}
          r = if total != nil, do: Map.put(r, "total", total), else: r
          info = Map.put(info, "range", r)
          {last - first + 1, if(total != nil, do: Map.put(info, "size", total), else: info)}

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
    max = S.getprop(S.getprop(ctx, "options"), "maxBuffer")

    if memory and length != nil and is_number(max) and length > max do
      fail(ctx, "binary_too_large", "response: body of #{length} bytes exceeds maxBuffer (#{trunc(max)} bytes)")
    end

    offered = if status == 206, do: "", else: header(headers, "repr-digest")
    digest = offered_digest(header(headers, "content-digest")) || offered_digest(offered)
    require = S.getprop(opts, "requireDigest") == true

    if digest == nil and require do
      fail(ctx, "binary_digest_required", "The server offered no SHA-256 or SHA-512 digest, and this " <>
        "SDK requires one (option requireDigest).")
    end

    if digest != nil and plugins["digest"] == nil and require do
      fail(ctx, "binary_feature_inactive", "A digest cannot be verified without the binary feature's " <>
        "digest plugin, which this SDK does not have active.")
    end

    info =
      if digest != nil,
        do: Map.put(info, "digest", %{"algorithm" => digest["algorithm"], "verified" => false}),
        else: info

    S.setprop(transfer, "info", info)

    %{
      length: length,
      cap: cond do
        memory -> max
        length == nil -> S.getprop(opts, "maxBytes")
        true -> nil
      end,
      cap_name: if(memory, do: "maxBuffer", else: "maxBytes"),
      digest: if(plugins["digest"] == nil, do: nil, else: digest)
    }
  end

  defp range_asked?(nil, _first, _last, _total), do: false
  defp range_asked?(_range, nil, _last, _total), do: false

  defp range_asked?(%{"last" => n}, first, last, total) when n != nil do
    if total == nil,
      do: last - first + 1 <= n,
      else: last == total - 1 and last - first + 1 == min(n, total)
  end

  defp range_asked?(%{"start" => start, "length" => length}, first, last, total) do
    first == start and first <= last and
      (last == start + length - 1 or (total != nil and last == total - 1 and last < start + length - 1))
  end

  # The body's chunks, counted and hashed as they pass; the last read fails
  # when the count or the digest is not what the answer declared.
  def verified(f, ctx, response, transfer, expect) do
    plugins = S.getprop(f, "plugins") || %{}
    hasher = if expect.digest == nil, do: nil, else: plugins["digest"].hasher.(expect.digest["algorithm"])
    S.setprop(transfer, "attempt", (S.getprop(transfer, "attempt") || 0) + 1)
    S.setprop(transfer, "count", 0)
    tick = S.getprop(transfer, "tick")

    Stream.transform(
      body_chunks(response),
      fn -> hasher end,
      fn chunk, h ->
        chunk = if is_binary(chunk), do: chunk, else: to_string(chunk)
        count = S.getprop(transfer, "count") + byte_size(chunk)
        S.setprop(transfer, "count", count)

        if expect.length != nil and count > expect.length do
          fail(ctx, "binary_truncated", "The server sent more than the #{expect.length} bytes it declared.")
        end

        if is_number(expect.cap) and count > expect.cap do
          fail(ctx, "binary_too_large", "response: body is longer than " <> expect.cap_name <>
            " (#{trunc(expect.cap)} bytes)")
        end

        if is_function(tick, 1), do: tick.(false)
        {[chunk], if(h == nil, do: nil, else: h.update.(h, chunk))}
      end,
      fn h ->
        count = S.getprop(transfer, "count")

        if expect.length != nil and count != expect.length do
          fail(ctx, "binary_truncated", "The server sent #{count} of the #{expect.length} bytes it declared.")
        end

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
      fn _h -> :ok end
    )
  end

  # Takes a checked answer: into the sink a mode names, or, deferred, as the
  # transfer's chunks for a reader. :ok, or {:error, err}.
  def receive_body(f, ctx, response, transfer, sink, mode) do
    try do
      expect = expect(f, ctx, response, transfer, mode)
      chunks = verified(f, ctx, response, transfer, expect)

      if mode == "defer" or sink == nil do
        S.setprop(transfer, "chunks", chunks)
        S.setprop(transfer, "cancel", fn -> cancel(response) end)
        :ok
      else
        copy(ctx, response, chunks, sink.(ctx, transfer))
      end
    rescue
      e ->
        cancel(response)
        {:error, e}
    end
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
    after
      Process.delete(key)
    end
  end
end
