// ProjectName SDK utility: makeFetchDef.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Dictionary<string, object?> MakeFetchDefUtil(Context ctx)
    {
        var spec = ctx.Spec ?? throw ctx.MakeError("fetchdef_no_spec",
            "Expected context spec property to be defined.");

        ctx.Result ??= new Result(new Dictionary<string, object?>());

        spec.Step = "prepare";

        // A hook may have set these.
        spec.Params = Helpers.ToMapAny(Plain(spec.Params)) ?? new();
        spec.Query = Helpers.ToMapAny(Plain(spec.Query)) ?? new();

        var url = ctx.Utility!.MakeUrl(ctx);

        spec.Url = url;
        DropUnusedType(ctx, spec);

        var fetchdef = new Dictionary<string, object?>
        {
            ["url"] = url,
            ["method"] = spec.Method,
            ["headers"] = spec.Headers,
        };

        if (ctx.Ctrl.Signal is CancellationToken signal)
        {
            fetchdef["signal"] = signal;
        }

        if (ctx.Transfer != null)
        {
            fetchdef["transfer"] = ctx.Transfer;
        }

        // The core read of a file asks for the bytes as stored.
        if (TransferOf(ctx) is { } transfer && "read".Equals(transfer.GetValueOrDefault("direction")) &&
            transfer.GetValueOrDefault("receive") == null)
        {
            foreach (var key in spec.Headers.Keys.Where(k =>
                string.Equals(k, "accept-encoding", StringComparison.OrdinalIgnoreCase)).ToList())
            {
                spec.Headers.Remove(key);
            }
            spec.Headers["accept-encoding"] = "identity";
        }

        if (spec.Body is BodyPlan plan)
        {
            if (plan.Spent)
            {
                throw ctx.MakeError("binary_source_spent", "A stream source is read once, and this one " +
                    "has been: build a new one to send it again.");
            }
            PlanBody(ctx, plan, fetchdef);
        }
        else if (spec.Body != null)
        {
            try
            {
                fetchdef["body"] = RequestBody(ctx.Point, spec.Body);
            }
            catch (ArgumentException err)
            {
                // The error holds a copy of the body, which one that holds itself would never end.
                spec.Body = Plain(spec.Body);
                throw ctx.MakeError("request_body_encode", err.Message);
            }
        }

        return fetchdef;
    }

    // A server may refuse a content type without a body. None does for a GET or a
    // HEAD, which keep the client's, and a call that passes a type itself keeps it.
    private static void DropUnusedType(Context ctx, Spec spec)
    {
        var bare = spec.Body == null && spec.Method is not ("GET" or "HEAD");
        if (bare && !OwnNames(ctx).Contains(Placed("header", "content-type")))
        {
            DropHeaders(spec.Headers, new[] { "content-type" });
        }
    }

    // A body streamed from its sources: sized where every part is, and opened
    // again for another attempt only where every source can be read again.
    private static void PlanBody(Context ctx, BodyPlan plan, Dictionary<string, object?> fetchdef)
    {
        fetchdef["body"] = plan.Open(ctx);
        var headers = new Dictionary<string, object?>();
        if (fetchdef.GetValueOrDefault("headers") is Dictionary<string, object?> given)
        {
            foreach (var kv in given)
            {
                if (!string.Equals(kv.Key, "content-length", StringComparison.OrdinalIgnoreCase))
                {
                    headers[kv.Key] = kv.Value;
                }
            }
        }
        if (plan.Size is long size)
        {
            headers["content-length"] = size.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }
        fetchdef["headers"] = headers;
        if (plan.Replayable)
        {
            fetchdef["reopen"] = (Func<Stream>)(() => plan.Open(ctx));
        }
    }
}
