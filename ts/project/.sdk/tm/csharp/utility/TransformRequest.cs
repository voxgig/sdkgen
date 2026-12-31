// ProjectName SDK utility: transformRequest - apply the point's request
// transform (when defined) to the request data.

using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static object? TransformRequestUtil(Context ctx)
    {
        var spec = ctx.Spec;
        var point = ctx.Point;

        if (spec != null)
        {
            spec.Step = "reqform";
        }

        // A hook may have set it.
        ctx.Reqdata = Helpers.ToMapAny(DataForm(ctx.Reqdata)) ?? new();
        var data = OmitKeys(ctx.Reqdata, RoutedArgNames(ctx));

        var transform = Helpers.ToMapAny(StructUtils.GetProp(point, "transform"));
        if (transform == null)
        {
            return StripAction(data);
        }

        var reqform = StructUtils.GetProp(transform, "req");
        if (reqform == null)
        {
            return StripAction(data);
        }

        var path = FormPath(reqform);
        if (path != null)
        {
            // A copy, since a step or a hook may write into the body.
            return StripAction(StructUtils.Clone(
                StructUtils.GetPath(new Dictionary<string, object?> { ["reqdata"] = data }, path)));
        }

        var fields = BodyFields(reqform);

        var reqdata = StructUtils.Transform(new Dictionary<string, object?>
        {
            ["reqdata"] = CanonicalData(data, fields),
        }, reqform);

        return StripAction(PassThrough(ctx, data, reqdata, fields));
    }

    private static readonly Regex FieldRef = new Regex("^`reqdata\\.([A-Za-z_][A-Za-z0-9_]*)`$");

    // The (original, canonical) name pairs of a request transform that maps
    // each top-level body field to one request data field; null otherwise.
    private static List<(string Orig, string Canon)>? BodyFields(object? reqform)
    {
        if (reqform is not IDictionary<string, object?> form || form.Count == 0)
        {
            return null;
        }
        var fields = new List<(string, string)>();
        foreach (var kv in form)
        {
            var m = kv.Value is string s ? FieldRef.Match(s) : null;
            if (m == null || !m.Success)
            {
                return null;
            }
            fields.Add((kv.Key, m.Groups[1].Value));
        }
        return fields;
    }

    // The request data with each field given only under its original name
    // copied to its canonical name, which the transform reads.
    private static object? CanonicalData(object? data, List<(string Orig, string Canon)>? fields)
    {
        if (fields == null || data is not IDictionary<string, object?> src)
        {
            return data;
        }
        Dictionary<string, object?>? output = null;
        foreach (var (orig, canon) in fields)
        {
            src.TryGetValue(canon, out var given);
            if (orig != canon && given == null && src.TryGetValue(orig, out var value) && value != null)
            {
                output ??= new Dictionary<string, object?>(src);
                output[canon] = value;
            }
        }
        return output ?? data;
    }

    // The request data read the way the transform reads it, as a copy holding
    // each field of a flat transform under its canonical name only.
    internal static Dictionary<string, object?> CanonicalRequest(object? point, Dictionary<string, object?> data)
    {
        var transform = point == null ? null : Helpers.ToMapAny(StructUtils.GetProp(point, "transform"));
        var fields = transform == null ? null : BodyFields(StructUtils.GetProp(transform, "req"));
        if (fields == null)
        {
            return data;
        }
        var output = new Dictionary<string, object?>((IDictionary<string, object?>)CanonicalData(data, fields)!);
        var canons = new HashSet<string>(fields.Select(f => f.Canon));
        foreach (var (orig, _) in fields)
        {
            if (!canons.Contains(orig))
            {
                output.Remove(orig);
            }
        }
        return output;
    }

    // A field the point neither sends nor routes keeps the name the caller gave.
    private static object? PassThrough(Context ctx, object? data, object? body,
        List<(string Orig, string Canon)>? fields)
    {
        var kind = ctx.Point == null ? null : StructUtils.GetPath(ctx.Point, StructUtils.Jt("body", "kind")) as string;
        if (fields == null || data is not IDictionary<string, object?> src ||
            body is not IDictionary<string, object?> output || kind == "form" || kind == "multipart")
        {
            return body;
        }
        var known = PointNames(ctx.Point);
        foreach (var (orig, canon) in fields)
        {
            known.Add(orig);
            known.Add(canon);
        }
        foreach (var kv in src)
        {
            if (!output.ContainsKey(kv.Key) && !known.Contains(kv.Key) && !kv.Key.StartsWith('$'))
            {
                output[kv.Key] = kv.Value;
            }
        }
        return body;
    }

    // Every name, in either spelling, of a point's arguments and its id alias.
    private static HashSet<string> PointNames(object? point)
    {
        var names = new HashSet<string>();
        if (point == null)
        {
            return names;
        }
        foreach (var kind in new[] { "params", "header", "cookie", "query" })
        {
            if (StructUtils.GetPath(point, StructUtils.Jt("args", kind)) is List<object?> defs)
            {
                foreach (var ad in defs)
                {
                    foreach (var key in new[] { "name", "orig" })
                    {
                        if (StructUtils.GetProp(ad, key) is string n)
                        {
                            names.Add(n);
                        }
                    }
                }
            }
        }
        if (StructUtils.GetProp(point, "alias") is IDictionary<string, object?> alias)
        {
            foreach (var kv in alias)
            {
                names.Add(kv.Key);
                if (kv.Value is string n)
                {
                    names.Add(n);
                }
            }
        }
        return names;
    }

    // `$action` selects the point (see MakePointUtil); it is never an API
    // field, so the body is a copy without it. The caller's map is left
    // untouched.
    private static object? StripAction(object? reqdata)
    {
        return OmitKeys(reqdata, new List<string> { "$action" });
    }

    // A header, cookie or query argument travels where PrepareHeadersUtil or
    // PrepareQueryUtil sends it, and a `path` one in the URL, so the body is
    // built from the request data without it, unless the point marks it as a
    // field the body keeps.
    private static List<string> RoutedArgNames(Context ctx)
    {
        return new[] { "header", "cookie", "query", "path" }.SelectMany(kind => CallArgs(ctx, kind))
            .Select(arg => arg.Name).Where(name => !FieldArg(ctx, name)).ToList();
    }

    private static bool FieldArg(Context ctx, string name)
    {
        if (ctx.Point == null)
        {
            return false;
        }
        foreach (var kind in new[] { "header", "cookie", "query" })
        {
            if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("args", kind)) is List<object?> defs &&
                defs.Any(ad => name == StructUtils.GetProp(ad, "name") as string &&
                    StructUtils.GetProp(ad, "field") is true))
            {
                return true;
            }
        }
        return false;
    }

    private static object? OmitKeys(object? reqdata, List<string> names)
    {
        if (reqdata is not IDictionary<string, object?> src || !names.Exists(src.ContainsKey))
        {
            return reqdata;
        }
        var body = new Dictionary<string, object?>();
        foreach (var kv in src)
        {
            if (!names.Contains(kv.Key))
            {
                body[kv.Key] = kv.Value;
            }
        }
        return body;
    }
}
