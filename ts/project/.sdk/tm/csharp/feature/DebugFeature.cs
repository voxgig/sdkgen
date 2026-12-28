// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces on Entries, cleaned whole, with header names in
// `redact` masked on top. With `trace` on, each entry also holds the context,
// the spec and the fetch definition, by step. `onEntry` receives each entry.

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class DebugFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private readonly object _lock = new();

    // Activity tracking (mirrors the ts client._debug record).
    public List<Dictionary<string, object?>> Entries = new();

    private const string EntryKey = "debug_entry";

    public DebugFeature()
    {
        Version = "0.0.1";
        Name = "debug";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);
    }

    // A trace opens the entry with the call, so a call that stops before its
    // request is recorded too.
    public override void PrePoint(Context ctx)
    {
        if (!Active || !Tracing())
        {
            return;
        }
        if (Open(ctx).TryGetValue("trace", out var t) && t is Dictionary<string, object?> trace)
        {
            trace["context"] = ContextSummary(ctx);
        }
    }

    public override void PreRequest(Context ctx)
    {
        if (!Active)
        {
            return;
        }

        var entry = Open(ctx);
        if (ctx.Spec != null)
        {
            entry["method"] = ctx.Spec.Method;
            entry["url"] = ctx.Spec.Url != "" ? ctx.Spec.Url : ctx.Spec.Path;
            var headers = Redact(ctx, ctx.Spec.Headers);
            entry["headers"] = headers;

            // Copied now: a later hook adds to the live spec.
            if (entry.TryGetValue("trace", out var t) && t is Dictionary<string, object?> trace)
            {
                var spec = new Dictionary<string, object?>
                {
                    ["method"] = ctx.Spec.Method,
                };
                if (ctx.Spec.Url != "")
                {
                    spec["url"] = ctx.Spec.Url;
                }
                spec["path"] = ctx.Spec.Path;
                spec["params"] = new Dictionary<string, object?>(ctx.Spec.Params);
                spec["query"] = new Dictionary<string, object?>(ctx.Spec.Query);
                spec["headers"] = headers;
                if (ctx.Spec.Body != null)
                {
                    spec["body"] = ctx.Spec.Body;
                }
                trace["spec"] = spec;
            }
        }
    }

    public override void PreResponse(Context ctx)
    {
        if (!Active)
        {
            return;
        }

        var entry = ctx.Out.TryGetValue(EntryKey, out var raw)
            ? raw as Dictionary<string, object?> : null;
        if (entry == null)
        {
            return;
        }
        if (ctx.Response != null)
        {
            entry["status"] = ctx.Response.Status;
            if ((entry.TryGetValue("url", out var u) ? u as string : "") == "" && ctx.Spec != null)
            {
                entry["url"] = ctx.Spec.Url;
            }
        }

        // The body is serialised here, where clean cannot mask a field by its
        // name, so only its size is kept; trace.spec.body holds the payload.
        if (entry.TryGetValue("trace", out var t) && t is Dictionary<string, object?> trace &&
            ctx.Out.TryGetValue("fetchdef", out var fd) && fd is Dictionary<string, object?> fetchdef)
        {
            var sent = new Dictionary<string, object?>
            {
                ["url"] = fetchdef.TryGetValue("url", out var fu) ? fu : null,
                ["method"] = fetchdef.TryGetValue("method", out var fm) ? fm : null,
                ["headers"] = Redact(ctx,
                    fetchdef.TryGetValue("headers", out var fh) ? fh as Dictionary<string, object?> : null),
            };
            var body = fetchdef.TryGetValue("body", out var fb) ? fb : null;
            if (body is string text)
            {
                sent["bodySize"] = text.Length;
            }
            else if (body is byte[] bytes)
            {
                sent["bodySize"] = bytes.Length;
            }
            trace["fetchdef"] = sent;
        }
    }

    private bool Tracing() => FoptBool(_options, "trace", false);

    private Dictionary<string, object?> Open(Context ctx)
    {
        if (ctx.Out.TryGetValue(EntryKey, out var raw) && raw is Dictionary<string, object?> prior)
        {
            return prior;
        }

        var entity = ctx.Op?.Entity ?? "_";
        var opname = ctx.Op?.Name ?? "_";

        var entry = new Dictionary<string, object?>
        {
            ["op"] = entity + "." + opname,
            ["correlationId"] = ctx.Id,
            ["start"] = FoptNow(_options)(),
        };
        if (Tracing())
        {
            entry["trace"] = new Dictionary<string, object?>();
        }
        ctx.Out[EntryKey] = entry;
        return entry;
    }

    // Names, never values: bounded whatever the call carries.
    private static Dictionary<string, object?> ContextSummary(Context ctx)
    {
        static List<object?> Keys(Dictionary<string, object?>? m) =>
            (m?.Keys ?? Enumerable.Empty<string>())
                .OrderBy(k => k, StringComparer.Ordinal).Cast<object?>().ToList();

        return new Dictionary<string, object?>
        {
            ["op"] = ctx.Op?.Name,
            ["entity"] = ctx.Op?.Entity,
            ["match"] = Keys(ctx.Match),
            ["data"] = Keys(ctx.Data),
            ["reqmatch"] = Keys(ctx.Reqmatch),
            ["reqdata"] = Keys(ctx.Reqdata),
        };
    }

    public override void PreDone(Context ctx)
    {
        Finish(ctx, true);
    }

    public override void PreUnexpected(Context ctx)
    {
        if (ctx.Out.TryGetValue(EntryKey, out var raw) &&
            raw is Dictionary<string, object?> entry &&
            ctx.Ctrl?.Err != null)
        {
            entry["error"] = ctx.Ctrl.Err.Message;
        }
        Finish(ctx, false);
    }

    private void Finish(Context ctx, bool ok)
    {
        // Finish once per operation: the marker in ctx.Out is consumed here.
        var entry = ctx.Out.TryGetValue(EntryKey, out var raw)
            ? raw as Dictionary<string, object?> : null;
        if (entry == null)
        {
            return;
        }
        ctx.Out.Remove(EntryKey);

        entry["ok"] = ok && (ctx.Result == null || ctx.Result.Ok);
        var start = entry.TryGetValue("start", out var sraw) ? Helpers.ToLong(sraw) : 0;
        var dur = FoptNow(_options)() - start;
        if (dur < 0)
        {
            dur = 0;
        }
        entry["durationMs"] = dur;
        if ((!entry.TryGetValue("status", out var st) || st == null) && ctx.Result != null)
        {
            entry["status"] = ctx.Result.Status;
        }

        // The whole entry leaves through the buffer and the callback: the url
        // and the error message can carry a query credential the header mask
        // above never saw.
        entry = Fclean(ctx, entry);

        var max = FoptInt(_options, "max", 100);
        lock (_lock)
        {
            Entries.Add(entry);
            while (Math.Max(0, max) < Entries.Count)
            {
                Entries.RemoveAt(0);
            }
        }

        if (Opt(_options, "onEntry") is Action<Dictionary<string, object?>> onEntry)
        {
            // A failing callback never changes the operation's outcome.
            try
            {
                onEntry(entry);
            }
            catch (System.Exception)
            {
            }
        }
    }

    // The core clean rules apply (clean.keys, every registered value); the
    // feature's own `redact` list ADDS header names on top of them.
    private Dictionary<string, object?> Redact(Context ctx, Dictionary<string, object?>? headers)
    {
        var redacted = new Dictionary<string, object?>();
        if (headers == null)
        {
            return redacted;
        }
        var patterns = (FoptStrList(_options, "redact") ?? new List<string>())
            .Select(p => p.ToLowerInvariant()).ToList();
        foreach (var kv in headers)
        {
            var masked = patterns.Contains(kv.Key.ToLowerInvariant());
            redacted[kv.Key] = masked ? "[redacted]" : kv.Value;
        }
        return Fclean(ctx, redacted);
    }
}
