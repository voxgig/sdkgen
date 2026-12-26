// ProjectName SDK utility: prepareBody.

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static object? PrepareBodyUtil(Context ctx)
    {
        var op = ctx.Op!;
        var kind = StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "body"), "kind") as string;
        object? body = null;

        if (op.Input == "data")
        {
            LiftSources(ctx);

            if (IsRawRequest(ctx.Point))
            {
                return RawBodyOf(ctx, ctx.Sources);
            }
            body = ctx.Utility!.TransformRequest(ctx);

            if ("form" == kind || "multipart" == kind)
            {
                return EncodeBody(ctx, kind, body);
            }
        }
        else if (StructUtils.GetProp(ctx.Point, "fields") is List<object?> fields && 0 < fields.Count)
        {
            body = MatchBody(ctx, fields);
        }

        return "none" == kind ? UndeclaredBody(ctx, body) : body;
    }

    // The definition declares no body, so one goes out only where the call gives
    // more than the operation's arguments. Without one, no content type is left to
    // declare it.
    private static object? UndeclaredBody(Context ctx, object? body)
    {
        if (!StructUtils.IsEmpty(body))
        {
            return body;
        }
        if (ctx.Spec?.Headers is { } headers && !OwnNames(ctx).Contains(Placed("header", "content-type")))
        {
            DropHeaders(headers, new[] { "content-type" });
        }
        return null;
    }

    // The encoded body, with its content type replacing any the headers carry:
    // a multipart boundary is the encoder's alone to choose.
    private static object EncodeBody(Context ctx, string kind, object? data)
    {
        if (ctx.Utility?.Codec?.GetValueOrDefault(kind) is not BodyEncoder encode)
        {
            throw ctx.MakeError("body_codec_missing", "This SDK was generated without a " + kind + " encoder.");
        }

        var encoded = encode(ctx, data, ctx.Sources ?? new Dictionary<string, object?>());

        var headers = ctx.Spec?.Headers;
        if (headers != null)
        {
            foreach (var key in headers.Keys.Where(k => "content-type" == k.ToLowerInvariant()).ToList())
            {
                headers.Remove(key);
            }
            headers["content-type"] = encoded.Type;
        }

        return encoded.Body;
    }

    // A list, load or remove routed to a method with a body sends the match
    // fields that body declares, never a path parameter, and never a header,
    // cookie or query argument the body does not also declare as a field.
    private static Dictionary<string, object?> MatchBody(Context ctx, List<object?> fields)
    {
        var routed = new List<object?>();
        if (StructUtils.GetProp(ctx.Point, "params") is List<object?> pl)
        {
            routed.AddRange(pl);
        }
        if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("args", "params")) is List<object?> apl)
        {
            routed.AddRange(apl.Select(pd => StructUtils.GetProp(pd, "name")));
        }
        foreach (var kind in new[] { "header", "cookie", "query" })
        {
            if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("args", kind)) is List<object?> defs)
            {
                routed.AddRange(defs.Where(ad => StructUtils.GetProp(ad, "field") is not true)
                    .Select(ad => StructUtils.GetProp(ad, "name")));
            }
        }

        var body = new Dictionary<string, object?>();
        foreach (var field in fields)
        {
            if (field is string name && "$action" != name && !routed.Contains(name) &&
                StructUtils.GetProp(ctx.Reqmatch, name) is { } val)
            {
                body[name] = val;
            }
        }
        return body;
    }
}
