# ProjectName SDK debug feature
#
# Request/response capture for debugging: a bounded ring buffer (`max`) of
# per-operation traces on `client._debug["entries"]`, cleaned whole, with
# header names in `redact` masked on top. With `trace` on, each entry also
# holds the context, the spec and the fetch definition, by step.

defmodule ProjectName.Feature.Debug do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Feature, as: F

  def new do
    f = F.base("debug")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    F.install(f, "PrePoint", fn ctx -> pre_point(f, ctx) end)
    F.install(f, "PreRequest", fn ctx -> pre_request(f, ctx) end)
    F.install(f, "PreResponse", fn ctx -> pre_response(f, ctx) end)
    F.install(f, "PreDone", fn ctx -> pre_done(f, ctx) end)
    F.install(f, "PreUnexpected", fn ctx -> pre_unexpected(f, ctx) end)
    f
  end

  def init(f, ctx, options) do
    F.init_common(f, ctx, options)

    client = S.getprop(f, "client")

    if S.getprop(client, "_debug") == nil do
      S.setprop(client, "_debug", S.jm(["entries", S.jt([])]))
    end

    nil
  end

  # A trace opens the entry with the call, so a call that stops before its
  # request is recorded too.
  defp pre_point(f, ctx) do
    if F.active?(f) and tracing?(f) do
      trace = S.getprop(open(f, ctx), "trace")
      if trace != nil, do: S.setprop(trace, "context", context_summary(ctx))
    end

    nil
  end

  defp pre_request(f, ctx) do
    if not F.active?(f) do
      nil
    else
      spec = S.getprop(ctx, "spec")
      entry = open(f, ctx)
      headers = redact(f, ctx, if(spec != nil, do: S.getprop(spec, "headers"), else: nil))

      if spec != nil do
        S.setprop(entry, "method", S.getprop(spec, "method"))
        S.setprop(entry, "url", H.or_(S.getprop(spec, "url"), S.getprop(spec, "path")))
      end

      S.setprop(entry, "headers", headers)

      # Copied now: a later hook adds to the live spec.
      trace = S.getprop(entry, "trace")

      if trace != nil and spec != nil do
        snap =
          S.jm([
            "method", S.getprop(spec, "method"),
            "path", S.getprop(spec, "path"),
            "params", copy_map(S.getprop(spec, "params")),
            "query", copy_map(S.getprop(spec, "query")),
            "headers", headers
          ])

        url = S.getprop(spec, "url")
        if url != nil and url != "", do: S.setprop(snap, "url", url)
        body = S.getprop(spec, "body")
        if body != nil, do: S.setprop(snap, "body", body)
        S.setprop(trace, "spec", snap)
      end

      nil
    end
  end

  defp pre_response(f, ctx) do
    if not F.active?(f) do
      nil
    else
      entry = S.getprop(ctx, "_debug_entry")

      if entry == nil do
        nil
      else
        response = S.getprop(ctx, "response")

        if response != nil do
          S.setprop(entry, "status", S.getprop(response, "status"))

          url = S.getprop(entry, "url")
          spec = S.getprop(ctx, "spec")

          if (url == nil or url == "") and spec != nil do
            S.setprop(entry, "url", S.getprop(spec, "url"))
          end
        end

        # The body is serialised here, where clean cannot mask a field by its
        # name, so only its size is kept; trace.spec.body holds the payload.
        trace = S.getprop(entry, "trace")
        fetchdef = S.getprop(S.getprop(ctx, "out"), "fetchdef")

        if trace != nil and S.ismap(fetchdef) do
          sent =
            S.jm([
              "url", S.getprop(fetchdef, "url"),
              "method", S.getprop(fetchdef, "method"),
              "headers", redact(f, ctx, S.getprop(fetchdef, "headers"))
            ])

          body = S.getprop(fetchdef, "body")
          if is_binary(body), do: S.setprop(sent, "bodySize", byte_size(body))
          S.setprop(trace, "fetchdef", sent)
        end

        nil
      end
    end
  end

  defp tracing?(f), do: S.getprop(F.opts(f), "trace") == true

  defp open(f, ctx) do
    case S.getprop(ctx, "_debug_entry") do
      nil ->
        op = S.getprop(ctx, "op")

        opname =
          if op != nil do
            por(S.getprop(op, "entity"), "_") <> "." <> por(S.getprop(op, "name"), "_")
          else
            "_._"
          end

        entry =
          S.jm([
            "op", opname,
            "correlationId", S.getprop(ctx, "id"),
            "method", nil,
            "url", nil,
            "headers", nil,
            "start", F.now(f),
            "status", nil,
            "ok", nil,
            "durationMs", nil,
            "error", nil
          ])

        if tracing?(f), do: S.setprop(entry, "trace", S.jm([]))
        S.setprop(ctx, "_debug_entry", entry)
        entry

      entry ->
        entry
    end
  end

  # Names, never values: bounded whatever the call carries.
  defp context_summary(ctx) do
    op = S.getprop(ctx, "op")

    S.jm([
      "op", if(op != nil, do: S.getprop(op, "name"), else: nil),
      "entity", if(op != nil, do: S.getprop(op, "entity"), else: nil),
      "match", key_names(S.getprop(ctx, "match")),
      "data", key_names(S.getprop(ctx, "data")),
      "reqmatch", key_names(S.getprop(ctx, "reqmatch")),
      "reqdata", key_names(S.getprop(ctx, "reqdata"))
    ])
  end

  defp key_names(node) do
    names =
      if S.ismap(node) do
        H.entries(node) |> Enum.map(fn {k, _} -> to_string(k) end) |> Enum.sort()
      else
        []
      end

    S.jt(names)
  end

  defp copy_map(node) do
    out = S.jm([])

    if S.ismap(node) do
      Enum.each(H.entries(node), fn {k, v} -> S.setprop(out, k, v) end)
    end

    out
  end

  defp pre_done(f, ctx) do
    if not F.active?(f) do
      nil
    else
      finish(f, ctx, true)
    end
  end

  defp pre_unexpected(f, ctx) do
    if not F.active?(f) do
      nil
    else
      entry = S.getprop(ctx, "_debug_entry")
      ctrl = S.getprop(ctx, "ctrl")

      if entry != nil and ctrl != nil do
        err = S.getprop(ctrl, "err")

        if err != nil do
          S.setprop(entry, "error", err_msg(err))
        end
      end

      finish(f, ctx, false)
    end
  end

  defp finish(f, ctx, ok) do
    entry = S.getprop(ctx, "_debug_entry")

    if entry == nil do
      nil
    else
      S.delprop(ctx, "_debug_entry")

      result = S.getprop(ctx, "result")
      S.setprop(entry, "ok", ok and (result == nil or S.getprop(result, "ok") != false))
      S.setprop(entry, "durationMs", max(0, F.now(f) - S.getprop(entry, "start")))

      if S.getprop(entry, "status") == nil and result != nil do
        S.setprop(entry, "status", S.getprop(result, "status"))
      end

      # The whole entry leaves through the buffer and the callback: the url
      # and the error message can carry a query credential the header mask
      # never saw.
      entry = F.clean(ctx, entry)

      client = S.getprop(f, "client")
      buf = S.getprop(S.getprop(client, "_debug"), "entries")
      mx = case S.getprop(F.opts(f), "max") do nil -> 100; v -> v end

      F.locked(f, fn ->
        F.list_push(buf, entry)
        trim_front(buf, mx)
      end)

      on_entry = S.getprop(F.opts(f), "onEntry")

      if S.isfunc(on_entry) do
        try do
          on_entry.(entry)
        rescue
          _ -> nil
        end
      end

      nil
    end
  end

  # The core clean rules apply (clean.keys, every registered value); the
  # feature's own `redact` list ADDS header names on top of them.
  defp redact(f, ctx, headers) do
    if headers == nil do
      S.jm([])
    else
      patterns =
        opt_list(S.getprop(F.opts(f), "redact"), [])
        |> Enum.map(fn p -> String.downcase(to_string(p)) end)

      out = S.jm([])

      Enum.each(H.entries(headers), fn {k, v} ->
        if String.downcase(to_string(k)) in patterns do
          S.setprop(out, k, "[redacted]")
        else
          S.setprop(out, k, v)
        end
      end)

      F.clean(ctx, out)
    end
  end

  # Python `getattr(err, "msg", None) or str(err)`.
  defp err_msg(err) do
    if match?(%ProjectName.Error{}, err) do
      por(err.msg, err_str(err))
    else
      err_str(err)
    end
  end

  defp err_str(e) do
    cond do
      is_exception(e) -> Exception.message(e)
      is_binary(e) -> e
      true -> S.stringify(e)
    end
  end

  # Python `while len(buf) > mx: buf.pop(0)` — drop from the front in place
  # (delprop on a list re-indexes, so the entries node reference is stable).
  defp trim_front(buf, mx) do
    if S.size(buf) > mx and S.size(buf) > 0 do
      S.delprop(buf, 0)
      trim_front(buf, mx)
    end

    nil
  end

  # Python `v or default`: falsy = nil, false, "".
  defp por(v, d) do
    if v == nil or v == false or v == "", do: d, else: v
  end

  # Struct list node -> plain Elixir list; nil/empty -> default.
  defp opt_list(v, default) do
    cond do
      v == nil -> default
      S.islist(v) and S.isempty(v) -> default
      S.islist(v) -> Enum.map(0..(S.size(v) - 1), fn i -> S.getelem(v, i) end)
      true -> default
    end
  end
end
