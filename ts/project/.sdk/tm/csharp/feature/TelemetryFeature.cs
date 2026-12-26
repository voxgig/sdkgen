// Distributed-tracing telemetry. Opens a span per operation (PrePoint),
// propagates trace context to the server as W3C `traceparent` plus
// `X-Trace-Id` / `X-Span-Id` headers (PreRequest), and closes the span on
// completion (PreDone) or failure (PreUnexpected). Each span closes exactly
// once (the per-context marker in ctx.Out is consumed on close). Finished
// spans accumulate on the feature; an `exporter` callback, when provided,
// is invoked with each finished span. Trace/span id generation (`idgen`)
// and the clock (`now`) are injectable for deterministic tests.

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class TelemetryFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private readonly object _lock = new();

    // Activity tracking (mirrors the ts client._telemetry record).
    public List<Dictionary<string, object?>> Spans = new();
    public int ActiveSpans;

    private const string SpanKey = "telemetry_span";

    public TelemetryFeature()
    {
        Version = "0.0.1";
        Name = "telemetry";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);
    }

    public override void PrePoint(Context ctx)
    {
        if (!Active)
        {
            return;
        }

        var entity = ctx.Op?.Entity ?? "_";
        var opname = ctx.Op?.Name ?? "_";

        var span = new Dictionary<string, object?>
        {
            ["traceId"] = Id("trace"),
            ["spanId"] = Id("span"),
            ["correlationId"] = ctx.Id,
            ["name"] = entity + "." + opname,
            ["start"] = FoptNow(_options)(),
        };
        ctx.Out[SpanKey] = span;
        lock (_lock)
        {
            ActiveSpans++;
        }
    }

    public override void PreRequest(Context ctx)
    {
        if (!Active)
        {
            return;
        }

        var span = ctx.Out.TryGetValue(SpanKey, out var raw)
            ? raw as Dictionary<string, object?> : null;
        var spec = ctx.Spec;
        if (span == null || spec == null)
        {
            return;
        }
        spec.Headers ??= new Dictionary<string, object?>();

        var h = FoptMap(_options, "headers");
        var traceId = span["traceId"] as string ?? "";
        var spanId = span["spanId"] as string ?? "";
        var trace = FoptStr(h, "trace", "X-Trace-Id");
        var own = FoptStr(h, "span", "X-Span-Id");
        var parent = FoptStr(h, "parent", "traceparent");
        spec.Headers[trace] = traceId;
        spec.Headers[own] = spanId;
        spec.Headers[parent] = "00-" + traceId + "-" + spanId + "-01";
        Fpercall(ctx, trace, own, parent);
    }

    public override void PreDone(Context ctx)
    {
        Close(ctx, ctx.Result != null && ctx.Result.Ok && ctx.Result.Err == null);
    }

    public override void PreUnexpected(Context ctx)
    {
        Close(ctx, false);
    }

    private void Close(Context ctx, bool ok)
    {
        // Close once per operation; a PreDone followed by a pipeline failure
        // (non-2xx) fires PreUnexpected too, which then finds no open span.
        var span = ctx.Out.TryGetValue(SpanKey, out var raw)
            ? raw as Dictionary<string, object?> : null;
        if (span == null)
        {
            return;
        }
        ctx.Out.Remove(SpanKey);

        var end = FoptNow(_options)();
        var start = span["start"] is long ls ? ls : Helpers.ToLong(span["start"]);
        var dur = end - start;
        if (dur < 0)
        {
            dur = 0;
        }
        span["end"] = end;
        span["durationMs"] = dur;
        span["ok"] = ok;

        var finished = Fclean(ctx, span);

        var max = FoptInt(_options, "max", 1000);
        lock (_lock)
        {
            ActiveSpans--;
            Spans.Add(finished);
            while (Math.Max(0, max) < Spans.Count)
            {
                Spans.RemoveAt(0);
            }
        }

        if (Opt(_options, "exporter") is Action<Dictionary<string, object?>> exporter)
        {
            // A failing exporter never changes the operation's outcome.
            try
            {
                exporter(finished);
            }
            catch (System.Exception)
            {
            }
        }
    }

    private string Id(string kind)
    {
        if (Opt(_options, "idgen") is Func<string, string> idgen)
        {
            return idgen(kind);
        }
        return RandomHex(kind == "trace" ? 16 : 8);
    }

    // W3C trace context: lowercase hex from the platform's random source, never all zeros.
    private static string RandomHex(int bytes)
    {
        var buf = new byte[bytes];
        do
        {
            System.Security.Cryptography.RandomNumberGenerator.Fill(buf);
        }
        while (Array.TrueForAll(buf, (b) => b == 0));
        return Convert.ToHexString(buf).ToLowerInvariant();
    }
}
