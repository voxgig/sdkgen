# ProjectName SDK telemetry feature
#
# Distributed-tracing telemetry. Opens a span per operation (PrePoint),
# propagates trace context to the server as W3C `traceparent` plus
# `X-Trace-Id` / `X-Span-Id` headers (PreRequest), and closes the span on
# completion (PreDone) or failure (PreUnexpected). Finished spans are kept
# on `client._telemetry["spans"]`; an `exporter` callback, when provided,
# is invoked with each finished span. Trace/span id generation (`idgen`)
# and the clock (`now`) are injectable for deterministic tests.

defmodule ProjectName.Feature.Telemetry do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Feature, as: F

  def new do
    f = F.base("telemetry")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    F.install(f, "PrePoint", fn ctx -> pre_point(f, ctx) end)
    F.install(f, "PreRequest", fn ctx -> pre_request(f, ctx) end)
    F.install(f, "PreDone", fn ctx -> pre_done(f, ctx) end)
    F.install(f, "PreUnexpected", fn ctx -> pre_unexpected(f, ctx) end)
    f
  end

  def init(f, ctx, options) do
    F.init_common(f, ctx, options)

    client = S.getprop(f, "client")

    if S.getprop(client, "_telemetry") == nil do
      S.setprop(client, "_telemetry", S.jm(["spans", S.jt([]), "active", 0]))
    end

    nil
  end

  defp pre_point(f, ctx) do
    if not F.active?(f) do
      nil
    else
      op = S.getprop(ctx, "op")

      {entity, opname} =
        if op != nil do
          {por(S.getprop(op, "entity"), "_"), por(S.getprop(op, "name"), "_")}
        else
          {"_", "_"}
        end

      span =
        S.jm([
          "traceId", gen_id(f, "trace"),
          "spanId", gen_id(f, "span"),
          "correlationId", S.getprop(ctx, "id"),
          "name", entity <> "." <> opname,
          "start", F.now(f),
          "end", nil,
          "durationMs", nil,
          "ok", nil
        ])

      S.setprop(ctx, "_telemetry_span", span)

      telemetry = S.getprop(S.getprop(f, "client"), "_telemetry")
      F.locked(f, fn -> S.setprop(telemetry, "active", S.getprop(telemetry, "active") + 1) end)
      nil
    end
  end

  defp pre_request(f, ctx) do
    if not F.active?(f) do
      nil
    else
      span = S.getprop(ctx, "_telemetry_span")
      spec = S.getprop(ctx, "spec")

      if span == nil or spec == nil do
        nil
      else
        if S.getprop(spec, "headers") == nil do
          S.setprop(spec, "headers", S.jm([]))
        end

        headers = S.getprop(spec, "headers")
        hopt = H.or_(H.to_map(S.getprop(F.opts(f), "headers")), S.jm([]))

        trace = por(S.getprop(hopt, "trace"), "X-Trace-Id")
        own = por(S.getprop(hopt, "span"), "X-Span-Id")
        parent = por(S.getprop(hopt, "parent"), "traceparent")
        S.setprop(headers, trace, S.getprop(span, "traceId"))
        S.setprop(headers, own, S.getprop(span, "spanId"))

        S.setprop(
          headers,
          parent,
          "00-" <> S.getprop(span, "traceId") <> "-" <> S.getprop(span, "spanId") <> "-01"
        )

        F.add_percall(ctx, [trace, own, parent])
        nil
      end
    end
  end

  defp pre_done(f, ctx) do
    if not F.active?(f) do
      nil
    else
      result = S.getprop(ctx, "result")
      ok = result != nil and S.getprop(result, "ok") != false and S.getprop(result, "err") == nil
      close(f, ctx, ok)
    end
  end

  defp pre_unexpected(f, ctx) do
    if not F.active?(f) do
      nil
    else
      close(f, ctx, false)
    end
  end

  # Close once per operation; a PreDone followed by a pipeline raise (non-2xx)
  # fires PreUnexpected too, which then finds no open span.
  defp close(f, ctx, ok) do
    span = S.getprop(ctx, "_telemetry_span")

    if span == nil do
      nil
    else
      S.delprop(ctx, "_telemetry_span")

      fin = F.now(f)
      S.setprop(span, "end", fin)
      S.setprop(span, "durationMs", max(0, fin - S.getprop(span, "start")))
      S.setprop(span, "ok", ok)

      out = F.clean(ctx, span)

      telemetry = S.getprop(S.getprop(f, "client"), "_telemetry")

      F.locked(f, fn ->
        S.setprop(telemetry, "active", S.getprop(telemetry, "active") - 1)
        F.push_record(f, S.getprop(telemetry, "spans"), out)
      end)

      exporter = S.getprop(F.opts(f), "exporter")

      if S.isfunc(exporter) do
        try do
          exporter.(out)
        rescue
          _ -> nil
        end
      end

      nil
    end
  end

  defp gen_id(f, kind) do
    idgen = S.getprop(F.opts(f), "idgen")

    if S.isfunc(idgen) do
      idgen.(kind)
    else
      random_hex(if kind == "trace", do: 16, else: 8)
    end
  end

  # W3C trace context: lowercase hex from the platform's random source, never all zeros.
  defp random_hex(nbytes) do
    hex = :crypto.strong_rand_bytes(nbytes) |> Base.encode16(case: :lower)
    if String.trim(hex, "0") == "", do: random_hex(nbytes), else: hex
  end

  # Python `v or default`: falsy = nil, false, "".
  defp por(v, d) do
    if v == nil or v == false or v == "", do: d, else: v
  end
end
