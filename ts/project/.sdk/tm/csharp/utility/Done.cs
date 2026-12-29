// ProjectName SDK utility: done - final result extraction.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static object? DoneUtil(Context ctx)
    {
        CleanExplainUtil(ctx);

        if (ctx.Result != null && ctx.Result.Ok)
        {
            return ctx.Result.Resdata;
        }

        return MakeErrorUtil(ctx, null);
    }

    // Refilled in place: the caller holds this very dictionary (the Context
    // copied it out of the ctrl map), so a replacement would leave them
    // reading the raw one. err is pruned from the cleaned copy of result only.
    internal static void CleanExplainUtil(Context ctx)
    {
        var explain = ctx.Ctrl.Explain;
        if (explain == null)
        {
            return;
        }
        if (CleanUtil(ctx, explain) is Dictionary<string, object?> cleaned &&
            !ReferenceEquals(cleaned, explain))
        {
            if (explain.TryGetValue("fetchdef", out var lf) && lf is Dictionary<string, object?> live &&
                cleaned.TryGetValue("fetchdef", out var cf) && cf is Dictionary<string, object?> copied)
            {
                cleaned["fetchdef"] = SentFetchdef(copied, live);
            }
            explain.Clear();
            foreach (var kv in cleaned)
            {
                explain[kv.Key] = kv.Value;
            }
        }
        if (explain.TryGetValue("result", out var explainResult) &&
            explainResult is Dictionary<string, object?> rm)
        {
            rm.Remove("err");
        }
        // With clean off it is the live result, whose data the entity holds.
        if (explainResult is Result result)
        {
            explain["result"] = result.Detached();
        }
    }

    // The body is serialised here, where clean cannot mask a field by its name,
    // so only its size is kept; explain.spec.body holds the payload. A record
    // cleaned before has no body left, and keeps the size it was given.
    private static Dictionary<string, object?> SentFetchdef(
        Dictionary<string, object?> cleaned, Dictionary<string, object?> live)
    {
        var fetchdef = new Dictionary<string, object?>();
        foreach (var key in new[] { "url", "method", "headers" })
        {
            if (cleaned.TryGetValue(key, out var val))
            {
                fetchdef[key] = val;
            }
        }
        live.TryGetValue("body", out var body);
        if (body is string text)
        {
            fetchdef["bodySize"] = text.Length;
        }
        else if (body is byte[] bytes)
        {
            fetchdef["bodySize"] = bytes.Length;
        }
        else if (live.TryGetValue("bodySize", out var size))
        {
            fetchdef["bodySize"] = size;
        }
        return fetchdef;
    }
}
