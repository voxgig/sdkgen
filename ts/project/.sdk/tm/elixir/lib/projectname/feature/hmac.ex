# ProjectName SDK hmac feature
#
# Each attempt that reaches the base transport is signed afresh, with a new
# nonce and timestamp, so a retry is never a replay; a response that never
# reaches the transport is never signed.

defmodule ProjectName.Feature.Hmac do
  alias Voxgig.Struct, as: S
  alias ProjectName.Feature, as: F
  alias ProjectName.Option, as: O

  def new do
    f = F.base("hmac")
    S.setprop(f, "active", false)
    S.setprop(f, "signed", 0)
    S.setprop(f, "refused", 0)
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)
    format = if active, do: signing_format(ctx), else: nil

    if format != nil do
      S.setprop(f, "format", format)

      # The signature's header is masked by its name, as a credential header is.
      header = to_string(S.getprop(format, "header"))
      cfg = S.getprop(ctx, "cleancfg")

      if S.ismap(cfg) and not ProjectName.Utility.clean_secret(ctx, header, "") do
        F.list_push(S.getprop(cfg, "keys"), String.replace(header, ~r/[-_]/, ""))
      end

      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")

      S.setprop(utility, "fetcher", fn fctx, url, fd ->
        case sign(f, fctx, url, fd) do
          {nil, err} -> {nil, err}
          {signed, _} -> inner.(fctx, url, signed)
        end
      end)

      # The base transport asks it to sign each redirect hop it follows itself.
      S.setprop(S.getprop(ctx, "client"), "_signer", fn sctx, url, fd -> sign(f, sctx, url, fd) end)
    end

    nil
  end

  # The chosen scheme's format; none where the client authenticates some other way.
  def signing_format(ctx) do
    scheme = O.scheme(ctx)
    if S.ismap(scheme) and S.getprop(scheme, "kind") == "hmac", do: S.getprop(scheme, "hmac"), else: nil
  end

  # Where a caller sets the option a slot of the scheme reads.
  defp slot_path(scheme, slot), do: O.path(O.slot_id(scheme, slot) || slot)

  defp sign(f, ctx, url, fetchdef) do
    format = S.getprop(f, "format")
    testmode = O.option(ctx, O.derived("testmode")) == true
    scheme = O.scheme(ctx)
    held = held(f)
    id = if filled?(held), do: held, else: str(O.slot_option(ctx, scheme, "id"))
    secret = str(O.slot_option(ctx, scheme, "secret"))
    sign_parts = list(S.getprop(format, "sign"))
    value_parts = list(S.getprop(format, "value"))
    hashed = "bodyhash" in sign_parts or "bodyhash" in value_parts

    cond do
      ("" == id or "" == secret) and testmode ->
        {fetchdef, nil}

      "" == id or "" == secret ->
        refuse(f, ctx, "hmac_credential",
          "the hmac scheme signs with the #{slot_path(scheme, "id")} and #{slot_path(scheme, "secret")} " <>
            "options, and " <> slot_path(scheme, if("" != id, do: "secret", else: "id")) <> " is not set")

      nil == key_bytes(secret, S.getprop(format, "decode")) ->
        refuse(f, ctx, "hmac_secret", "the #{slot_path(scheme, "secret")} option is not #{S.getprop(format, "decode")}")

      hashed and is_atom(body_bytes(ctx, fetchdef)) ->
        refuse(f, ctx, "hmac_body",
          "the hmac scheme hashes the body it signs, and a #{body_bytes(ctx, fetchdef)} " <>
            "body cannot be hashed without buffering it")

      true ->
        fetchdef =
          if "contenttype" in sign_parts or "contenttype" in value_parts,
            do: with_body_type(fetchdef),
            else: fetchdef

        key = key_bytes(secret, S.getprop(format, "decode"))
        body = if hashed, do: body_bytes(ctx, fetchdef), else: ""
        nonce = S.getprop(format, "nonce")
        bodyformat = S.getprop(format, "body")
        at = URI.parse(url)
        query = at.query || ""
        seam_nonce = if testmode, do: O.option(ctx, O.entry("system.nonce"))
        seam_now = if testmode, do: O.option(ctx, O.entry("system.now"))

        values = %{
          "method" => String.upcase(str(S.getprop(fetchdef, "method")) |> default("GET")),
          "path" =>
            (at.path || "") <>
              if("path+query" == S.getprop(format, "path") and "" != query, do: "?" <> query, else: ""),
          "query" => query,
          "host" => host(at),
          "contenttype" => header_value(S.getprop(fetchdef, "headers"), "content-type"),
          "nonce" =>
            if(is_binary(seam_nonce),
              do: seam_nonce,
              else:
                encode(:crypto.strong_rand_bytes(trunc(S.getprop(nonce, "bytes"))), S.getprop(nonce, "output"))
            ),
          "timestamp" =>
            stamp(
              if(is_number(seam_now), do: trunc(seam_now * 1000), else: System.system_time(:millisecond)),
              S.getprop(format, "time")
            ),
          "bodyhash" =>
            if(hashed,
              do: encode(digest(S.getprop(bodyformat, "digest"), body), S.getprop(bodyformat, "output")),
              else: ""
            ),
          "id" => id
        }

        signature =
          encode(hmac(S.getprop(format, "digest"), key, fill(sign_parts, values)), S.getprop(format, "output"))

        values = Map.put(values, "signature", signature)
        count(f, "signed")

        out = S.jm([])
        Enum.each(S.keysof(fetchdef), fn k -> S.setprop(out, k, S.getprop(fetchdef, k)) end)

        S.setprop(
          out,
          "headers",
          with_header(S.getprop(fetchdef, "headers"), to_string(S.getprop(format, "header")),
            fill(value_parts, values))
        )

        {out, nil}
    end
  end

  defp refuse(f, ctx, code, why) do
    count(f, "refused")
    {nil, ProjectName.Context.make_error(ctx, code, why)}
  end

  defp count(f, key), do: F.locked(f, fn -> S.setprop(f, key, S.getprop(f, key) + 1) end)

  # The secrets feature, where this SDK carries it, holds what it resolved or
  # bought; it is reached by name because a trimmed SDK has no such module.
  defp held(f) do
    secrets = ProjectName.Feature.Secrets

    if Code.ensure_loaded?(secrets) and function_exported?(secrets, :credential, 1),
      do: apply(secrets, :credential, [S.getprop(f, "client")]),
      else: nil
  end

  defp filled?(v), do: is_binary(v) and v != ""
  defp str(v), do: if(is_binary(v), do: v, else: "")
  defp default("", d), do: d
  defp default(v, _), do: v

  defp list(v) do
    if S.islist(v) and S.size(v) > 0,
      do: Enum.map(0..(S.size(v) - 1), &to_string(S.getelem(v, &1))),
      else: []
  end

  # The bytes the transport sends, or the kind of a body it would have to buffer.
  def body_bytes(ctx, fetchdef) do
    body = S.getprop(fetchdef, "body")
    spec = S.getprop(ctx, "spec")

    cond do
      ProjectName.Transfer.streamed?(body) or ProjectName.Binary.stream?(S.getprop(spec, "body")) ->
        :stream

      "multipart" == S.getpath(S.getprop(ctx, "point"), "body.kind") or
          String.starts_with?(String.downcase(header_value(S.getprop(fetchdef, "headers"), "content-type")),
            "multipart/") ->
        :multipart

      nil == body ->
        ""

      is_binary(body) ->
        body

      true ->
        to_string(body)
    end
  end

  def key_bytes(secret, "hex") do
    case Base.decode16(secret, case: :mixed) do
      {:ok, bytes} when bytes != "" -> bytes
      _ -> nil
    end
  end

  def key_bytes(secret, "base64") do
    case Base.decode64(secret) do
      {:ok, bytes} -> bytes
      _ -> nil
    end
  end

  def key_bytes(secret, _), do: secret

  def fill(parts, values) do
    parts
    |> Enum.with_index()
    |> Enum.map_join(fn {part, i} -> if rem(i, 2) == 0, do: part, else: Map.get(values, part, "") end)
  end

  def encode(bytes, "hex"), do: Base.encode16(bytes, case: :lower)
  def encode(bytes, "base64url"), do: Base.url_encode64(bytes, padding: false)
  def encode(bytes, _), do: Base.encode64(bytes)

  def stamp(ms, "unixms"), do: Integer.to_string(ms)

  # toISOString's form: milliseconds always shown.
  def stamp(ms, "iso") do
    ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()
  end

  def stamp(ms, _), do: Integer.to_string(Integer.floor_div(ms, 1000))

  def digest("sha512", data), do: :crypto.hash(:sha512, data)
  def digest(_, data), do: :crypto.hash(:sha256, data)

  def hmac("sha512", key, data), do: :crypto.mac(:hmac, :sha512, key, data)
  def hmac(_, key, data), do: :crypto.mac(:hmac, :sha256, key, data)

  # The URL's host, its port shown only where it is not the scheme's default.
  defp host(%URI{host: nil}), do: ""

  defp host(%URI{host: h, port: port, scheme: scheme}) do
    if port == nil or port == URI.default_port(scheme || ""), do: h, else: "#{h}:#{port}"
  end

  defp header_value(headers, name) do
    if S.ismap(headers) do
      Enum.find_value(S.keysof(headers), "", fn k ->
        if String.downcase(to_string(k)) == name, do: to_string(S.getprop(headers, k) || "")
      end)
    else
      ""
    end
  end

  # The type the transport gives a body it sends without one.
  defp with_body_type(fetchdef) do
    method = String.upcase(str(S.getprop(fetchdef, "method")))
    headers = S.getprop(fetchdef, "headers")

    if method in ["POST", "PUT", "PATCH", "DELETE"] and is_binary(S.getprop(fetchdef, "body")) and
         "" == header_value(headers, "content-type") do
      out = S.jm([])
      Enum.each(S.keysof(fetchdef), fn k -> S.setprop(out, k, S.getprop(fetchdef, k)) end)
      S.setprop(out, "headers", with_header(headers, "content-type", "application/json"))
      out
    else
      fetchdef
    end
  end

  # A copy, so the signature never lands in the spec a later attempt starts from.
  defp with_header(headers, name, value) do
    out = S.jm([])

    if S.ismap(headers) do
      Enum.each(S.keysof(headers), fn k ->
        if String.downcase(to_string(k)) != name, do: S.setprop(out, k, S.getprop(headers, k))
      end)
    end

    S.setprop(out, name, value)
    out
  end
end
