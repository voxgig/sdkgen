// ProjectName SDK utility: makeUrl - substitute params and append the
// query string.

using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    private static readonly Regex PlaceholderRe = new Regex("\\{[^{}/]+\\}");

    internal static string MakeUrlUtil(Context ctx)
    {
        var spec = ctx.Spec ?? throw ctx.MakeError("url_no_spec",
            "Expected context spec property to be defined.");
        var result = ctx.Result ?? throw ctx.MakeError("url_no_result",
            "Expected context result property to be defined.");

        // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
        var path = spec.Path ?? "";
        var route = PartUrl(path).Route;
        var tail = path.Substring(route.Length);
        var url = StructUtils.Join(
            StructUtils.Jt(spec.Base, spec.Prefix, route, spec.Suffix), "/", true);
        if (spec.Followed)
        {
            var rest = route.StartsWith('/') ? route.Substring(1) : route;
            url = spec.Base + "/" + ("" == spec.Base ? rest.TrimStart('/') : rest);
        }
        var handled = ThroughHandle(ctx);
        var resmatch = handled
            ? new Dictionary<string, object?>(ctx.Match)
            : new Dictionary<string, object?>();

        // Sent with the request, never recorded as the entity's match.
        var authquery = spec.AuthQuery;

        // A route ending in a slash keeps it, as defined or as passed to direct(), for
        // Django, and a host with no path takes /, or luasocket reads a query as the host.
        // A followed link keeps its own ending, whatever the route's.
        var slashed = (!spec.Followed && ctx.Point != null &&
            StructUtils.GetProp(ctx.Point, "orig") is string orig &&
            PartUrl(orig).Route.EndsWith('/')) || route.EndsWith('/');
        if (slashed && string.IsNullOrEmpty(spec.Suffix) && !url.EndsWith('/'))
        {
            url += "/";
        }
        var authority = url.IndexOf("://", System.StringComparison.Ordinal);
        if (0 < authority && url.IndexOfAny(new[] { '/', '?', '#' }, authority + 3) < 0)
        {
            url += "/";
        }

        foreach (var item in StructUtils.Items(spec.Params))
        {
            var key = item[0] as string ?? "";
            var val = item[1];
            var sent = SimpleItems(val);
            if (0 < sent.Count)
            {
                // A whole . or .. in the route is a dot segment, which moves the request to another one.
                var text = string.Join(",", sent.Select(EscText));
                if (url.Contains("{" + key + "}") && (text == "." || text == ".."))
                {
                    throw ctx.MakeError("url_param_invalid",
                        "URL path parameter " + key + " cannot be \"" + text + "\".");
                }
                var re = new Regex("\\{" + StructUtils.EscRe(key) + "\\}");
                url = re.Replace(url, text);
                tail = re.Replace(tail, text);
                resmatch[key] = SentForm(val);
            }
        }

        // A placeholder left in the route would send the request to the wrong
        // route. The base's own placeholders are server variables, resolved
        // with the options.
        var baseUrl = (spec.Base ?? "").TrimEnd('/');
        var filled = url.StartsWith(baseUrl, System.StringComparison.Ordinal) ? url.Substring(baseUrl.Length) : url;
        var unfilled = PlaceholderRe.Matches(filled + tail).Select(m => m.Value).ToList();
        if (unfilled.Count > 0)
        {
            throw ctx.MakeError("url_param_missing",
                "URL path has no value for " + string.Join(", ", unfilled) + ".");
        }

        // Append query string from spec.Query.
        var (_, own, fragment) = PartUrl(tail);
        url += own;
        var qsep = "" == own ? "?" : own.EndsWith('?') || own.EndsWith('&') ? "" : "&";
        foreach (var item in StructUtils.Items(spec.Query))
        {
            var key = item[0] as string ?? "";
            var val = item[1];
            if (val != null)
            {
                foreach (var pair in QueryPairs(ctx, key, val))
                {
                    url += qsep + pair;
                    qsep = "&";
                }
                if (!handled && !authquery.Contains(key))
                {
                    resmatch[key] = val;
                }
            }
        }

        result.Resmatch = resmatch;

        return url + fragment;
    }

    // A URL's or a path's route, its query with the ?, and its fragment with the #.
    internal static (string Route, string Query, string Fragment) PartUrl(string url)
    {
        var bare = url.Split('#')[0];
        var route = bare.Split('?')[0];
        return (route, bare.Substring(route.Length), url.Substring(bare.Length));
    }

    private static readonly Dictionary<string, string> QueryDelimiter = new()
    {
        ["spaceDelimited"] = "%20", ["pipeDelimited"] = "%7C", ["tabDelimited"] = "%09",
    };

    // The simple style of a path or a header: a list's items, or a map's names and values in turn.
    internal static List<object?> SimpleItems(object? val)
    {
        var items = val switch
        {
            List<object?> list => list,
            Dictionary<string, object?> =>
                StructUtils.Items(val).Where(pair => pair[1] != null).SelectMany(pair => pair),
            _ => new List<object?> { val },
        };
        return items.Where(item => item != null).ToList();
    }

    private static string EscText(object? val) =>
        val == null ? "" : StructUtils.EscUrl(WireText(val));

    // What a name of a deepObject's map holds: a list of plain values is one
    // text, with commas, and a null an empty one.
    private static object? DeepHeld(object? val)
    {
        if (!IsFlat(val))
        {
            return val ?? "";
        }
        var items = SimpleItems(val);
        return 0 == items.Count ? null : string.Join(",", items.Select(WireText));
    }

    // A query value as its parameter's style and explode send it, where
    // OpenAPI's default is form and exploded. An empty list or map sends nothing.
    private static List<string> QueryPairs(Context ctx, string key, object val)
    {
        var isList = StructUtils.IsList(val);
        var isMap = StructUtils.IsMap(val);
        if (!isList && !isMap)
        {
            return new List<string> { EscText(key) + "=" + EscText(val) };
        }
        // A name that a followed link repeats goes out as the link has it.
        var arg = true == ctx.Spec?.Followed ? null : QueryArg(ctx.Point, key);
        var style = StructUtils.GetProp(arg, "style") as string ?? "form";
        var explode = StructUtils.GetProp(arg, "explode") is bool flag ? flag : "form" == style;
        if ("deepObject" == style)
        {
            var sent = isList ? DeepPairs(key, val) : StructUtils.Items(val)
                .SelectMany(item => DeepPairs(key + "[" + item[0] + "]", DeepHeld(item[1]))).ToList();
            return sent.Select(pair => EscText(pair.Name) + "=" + EscText(pair.Held)).ToList();
        }
        var pairs = new List<string>();
        var parts = new List<string>();
        foreach (var item in StructUtils.Items(val))
        {
            var k = item[0] as string ?? "";
            var v = item[1];
            if (explode)
            {
                pairs.Add(EscText(isList ? key : k) + "=" + EscText(v));
            }
            else if (isList)
            {
                parts.Add(EscText(v));
            }
            else
            {
                parts.Add(EscText(k));
                parts.Add(EscText(v));
            }
        }
        if (0 < parts.Count)
        {
            pairs.Add(EscText(key) + "=" +
                string.Join(QueryDelimiter.TryGetValue(style, out var delim) ? delim : ",", parts));
        }
        return pairs;
    }
}
