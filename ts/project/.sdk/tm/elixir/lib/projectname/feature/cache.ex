# ProjectName SDK cache feature
#
# Response caching for safe (read) requests, per client: see the features
# reference for the key, the write invalidation and the Cache-Control rules.

defmodule ProjectName.Feature.Cache do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Feature, as: F
  alias ProjectName.Json

  def new do
    f = F.base("cache")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)

    if active do
      # The entries, oldest first, are one plain term: the struct heap keeps
      # each node that a long-lived one drops.
      S.setprop(f, "store", S.jm(["entries", []]))
      # The total of the entries' sizes.
      S.setprop(f, "size", 0)
      S.setprop(f, "secret", :crypto.strong_rand_bytes(32))

      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")
      S.setprop(utility, "fetcher", fn fctx, url, fd -> through(f, fctx, url, fd, inner) end)
    end

    nil
  end

  defp through(f, ctx, url, fetchdef, inner) do
    opts = F.opts(f)

    method =
      if S.ismap(fetchdef) and S.getprop(fetchdef, "method") != nil do
        String.upcase(to_string(S.getprop(fetchdef, "method")))
      else
        "GET"
      end

    methods = opt_list(S.getprop(opts, "methods"), ["GET"])

    cond do
      method in methods ->
        lookup(f, opts, method, ctx, url, fetchdef, inner)

      method in ["GET", "HEAD"] ->
        inner.(ctx, url, fetchdef)

      true ->
        try do
          inner.(ctx, url, fetchdef)
        after
          invalidate(f, url)
        end
    end
  end

  defp lookup(f, opts, method, ctx, url, fetchdef, inner) do
    headers = if S.ismap(fetchdef), do: S.getprop(fetchdef, "headers"), else: nil
    key = method <> " " <> url <> " " <> digest(S.getprop(f, "secret"), ctx, headers)
    now = F.now(f)

    case F.locked(f, fn -> live(f, key, now) end) do
      nil ->
        {res, err} = inner.(ctx, url, fetchdef)

        ttl =
          if err == nil and storable?(res, opts),
            do: lifetime(S.getprop(res, "headers"), option(opts, "ttl", 5000)),
            else: 0

        # Asked before the json is read.
        told = ProjectName.Media.unread_text?(res)

        case if(ttl > 0, do: call_json(res)) do
          nil ->
            track(f, "bypass")
            {res, err}

          # Not stored: the operation meets the failure.
          {:error, failed} ->
            track(f, "bypass")
            given = Enum.flat_map(H.entries(res), fn {k, v} -> [k, v] end)
            {S.setprop(S.jm(given), "json", fn -> raise failed end), nil}

          {:ok, given} ->
            {snap, data} = keep(snapshot(res), given, told)
            size = size_of(snap)

            # keep/1, as a value handed on as it came may hold a node.
            entry = %{expiry: now + ttl, scope: scope(url), size: size,
                      snapshot: :erlang.term_to_binary(S.keep(snap))}

            F.locked(f, fn ->
              if size > size_max(opts) do
                track(f, "bypass")
              else
                put(f, opts, key, entry)
                track(f, "miss")
              end
            end)

            {replay(snap, data), nil}
        end

      entry ->
        snap = :erlang.binary_to_term(entry.snapshot)
        {replay(snap, body(snap)), nil}
    end
  end

  # The entry that answers a read, counted as a hit. An expired one goes.
  defp live(f, key, now) do
    case List.keyfind(elem(store(f), 0), key, 0) do
      nil ->
        nil

      {_, %{expiry: expiry} = entry} when expiry > now ->
        track(f, "hit")
        entry

      _ ->
        store(f, drop(store(f), key))
        nil
    end
  end

  defp store(f), do: {S.getprop(S.getprop(f, "store"), "entries"), S.getprop(f, "size")}

  defp store(f, {entries, size}) do
    S.setprop(S.getprop(f, "store"), "entries", entries)
    S.setprop(f, "size", size)
  end

  # Runs under the lock. The oldest entries go first.
  defp put(f, opts, key, entry) do
    {entries, size} =
      evict(drop(store(f), key), option(opts, "max", 256), size_max(opts) - entry.size)

    store(f, {entries ++ [{key, entry}], size + entry.size})
  end

  defp evict({[{_, oldest} | rest] = entries, size}, max, room)
       when size > room or length(entries) >= max,
       do: evict({rest, size - oldest.size}, max, room)

  defp evict(store, _max, _room), do: store

  defp drop({entries, size}, key) do
    case List.keytake(entries, key, 0) do
      {{_, entry}, rest} -> {rest, size - entry.size}
      nil -> {entries, size}
    end
  end

  defp option(opts, name, default) do
    case S.getprop(opts, name) do
      nil -> default
      v -> v
    end
  end

  # No text where the store may hold no entry.
  defp size_max(opts) do
    if option(opts, "max", 256) < 1,
      do: -1,
      else: option(S.getprop(opts, "size"), "max", 33_554_432)
  end

  defp header_text(nil), do: nil
  defp header_text(v) when is_binary(v), do: v
  defp header_text(v) when is_float(v) and v == trunc(v), do: Integer.to_string(trunc(v))
  defp header_text(v), do: to_string(v)

  # A header that a feature writes anew for each call is no part of the request.
  defp digest(secret, ctx, headers) do
    percall = F.percall(ctx)

    pairs =
      if S.ismap(headers) do
        H.entries(headers)
        |> Enum.reject(fn {k, _v} -> k in percall end)
        |> Enum.flat_map(fn {k, v} ->
          case header_text(v) do
            nil -> []
            text -> [{String.downcase(to_string(k)), text}]
          end
        end)
        |> Enum.sort()
      else
        []
      end

    text = Enum.map_join(pairs, "", fn {k, v} -> k <> ":" <> v <> "\n" end)
    Base.encode16(:crypto.mac(:hmac, :sha256, secret, text), case: :lower)
  end

  defp invalidate(f, url) do
    path = scope(url)
    collection = parent(path)

    F.locked(f, fn ->
      {entries, size} = store(f)

      {gone, kept} =
        Enum.split_with(entries, fn {_, e} -> under?(e.scope, path) or e.scope == collection end)

      if gone != [], do: store(f, {kept, Enum.reduce(gone, size, fn {_, e}, n -> n - e.size end)})
    end)
  end

  # The configured ttl capped by the response's Cache-Control; zero when the
  # response may not be stored.
  defp lifetime(headers, ttl) do
    control =
      if S.ismap(headers) do
        Enum.find_value(H.entries(headers), "", fn {k, v} ->
          if String.downcase(to_string(k)) == "cache-control", do: String.downcase(header_text(v) || "")
        end)
      else
        ""
      end

    directives = control |> String.split(",") |> Enum.map(&String.trim/1)

    if Enum.any?(directives, &(&1 in ["no-store", "private", "no-cache"])) do
      0
    else
      Enum.reduce(directives, ttl, fn d, life ->
        case Regex.run(~r/^max-age\s*=\s*"?(\d+)"?$/, d) do
          [_, secs] -> min(life, String.to_integer(secs) * 1000)
          _ -> life
        end
      end)
    end
  end

  defp scope(url) do
    [base | _] = String.split(to_string(url), ["?", "#"], parts: 2)
    String.replace(base, ~r{/+$}, "")
  end

  defp parent(scope) do
    root =
      case :binary.match(scope, "://") do
        :nomatch ->
          0

        {at, 3} ->
          case :binary.match(scope, "/", scope: {at + 3, byte_size(scope) - at - 3}) do
            :nomatch -> nil
            {slash, 1} -> slash
          end
      end

    case root do
      nil ->
        scope

      root ->
        cut =
          case :binary.matches(scope, "/") do
            [] -> 0
            found -> found |> List.last() |> elem(0)
          end

        binary_part(scope, 0, max(cut, root))
    end
  end

  defp under?(scope, prefix) do
    scope == prefix or String.starts_with?(scope, prefix <> "/")
  end

  # A body the transport could not read as JSON passes through, for the operation to report.
  # A body that declares another type than JSON, or is too long, passes by unread.
  defp storable?(res, opts) do
    status = if S.ismap(res), do: S.getprop(res, "status"), else: nil

    is_number(status) and status >= 200 and status < 300 and S.getprop(res, "unreadable") != true and
      json?(res) and byte_size(text(res) || "") <= size_max(opts)
  end

  defp text(res) do
    body = S.getprop(res, "body")
    if is_binary(body), do: body, else: nil
  end

  defp json?(res) do
    headers = S.getprop(res, "headers")

    type =
      if S.ismap(headers) do
        Enum.find_value(H.entries(headers), "", fn {k, v} ->
          if String.downcase(to_string(k)) == "content-type", do: to_string(v)
        end)
      else
        ""
      end

    type == "" or ProjectName.Utility.json_media?(type)
  end

  defp snapshot(res) do
    full = ProjectName.Response.has_body?(res)
    unless full and S.isfunc(S.getprop(res, "json")), do: ProjectName.Transfer.cancel_body(res)
    headers = S.jm([])
    raw = S.getprop(res, "headers")

    if S.ismap(raw) do
      Enum.each(H.entries(raw), fn {k, v} ->
        S.setprop(headers, String.downcase(to_string(k)), v)
      end)
    end

    %{
      status: S.getprop(res, "status"),
      status_text: S.getprop(res, "statusText"),
      headers: values(headers),
      text: text(res),
      empty: not full
    }
  end

  # What the answer's json gave, or what it raised.
  defp call_json(res) do
    jf = S.getprop(res, "json")

    try do
      {:ok, if(S.isfunc(jf) and ProjectName.Response.has_body?(res), do: jf.())}
    rescue
      failed -> {:error, failed}
    end
  end

  # The snapshot with its body, and the body of this answer. It keeps the text
  # where reading it gives what the answer's json gave, else a copy of those
  # values.
  defp keep(snap, given, true), do: {snap, given}

  defp keep(snap, given, false) do
    given = values(given)
    texted = snap.text != nil and read(snap.text) === given
    {if(texted, do: snap, else: Map.put(snap, :values, given)), Json.build(given)}
  end

  # A body of one answer's own.
  defp body(%{values: given}), do: Json.build(given)
  defp body(%{text: text}), do: Json.build(read(text))

  # The text as the transport reads it: a blank one gives no value.
  defp read(text) do
    text = ProjectName.Media.json_text(text)
    if String.trim(text) == "", do: nil, else: Json.read(text)
  rescue
    _ -> :unread
  end

  # A value in the terms Json.read gives, each leaf as it is. Of struct's calls
  # only jsonify shows the order of a map's keys.
  defp values(v), do: values(v, Json.read(compact(v)))

  defp values(v, {:map, pairs}),
    do: {:map, Enum.map(pairs, fn {k, x} -> {k, values(S.getprop(v, k), x)} end)}

  defp values(v, {:list, items}), do: {:list, elements(v, items, length(items))}
  defp values(v, _), do: v

  # Each read copies the whole list it reads from, so a long one is halved first.
  defp elements(v, items, n) when n > 32 do
    half = div(n, 2)
    {first, rest} = Enum.split(items, half)
    elements(S.slice(v, 0, half), first, half) ++ elements(S.slice(v, half, n), rest, n - half)
  end

  defp elements(v, items, _n),
    do: items |> Enum.with_index() |> Enum.map(fn {x, i} -> values(S.getelem(v, i), x) end)

  # What jsonify cannot write, as a string of raw bytes, stays the leaf it is.
  defp compact(v) do
    S.jsonify(v, S.jm(["indent", 0]))
  rescue
    _ -> "null"
  end

  defp size_of(snap) do
    kept = if Map.has_key?(snap, :values), do: byte_size(compact(body(snap))), else: 0
    byte_size(snap.text || "") + kept
  end

  # The text the transport read, or chunks when it read none: a replay offers
  # no text the original did not.
  defp replay(snap, data) do
    S.jm([
      "status", snap.status,
      "statusText", snap.status_text,
      "body", if(snap.empty, do: nil, else: snap.text || ["not-used"]),
      "json", fn -> data end,
      "headers", Json.build(snap.headers)
    ])
  end

  defp track(f, kind) do
    client = S.getprop(f, "client")

    F.locked(f, fn ->
      track = F.track_node(client, "_cache", S.jm(["hit", 0, "miss", 0, "bypass", 0]))
      S.setprop(track, kind, S.getprop(track, kind) + 1)
    end)
  end

  # Struct list node -> plain Elixir list; anything else -> default.
  defp opt_list(v, default) do
    cond do
      S.islist(v) and S.isempty(v) -> []
      S.islist(v) -> Enum.map(0..(S.size(v) - 1), fn i -> S.getelem(v, i) end)
      true -> default
    end
  end
end
