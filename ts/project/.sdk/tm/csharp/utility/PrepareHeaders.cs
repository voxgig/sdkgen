// ProjectName SDK utility: prepareHeaders.

using System.Collections;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Dictionary<string, object?> PrepareHeadersUtil(Context ctx)
    {
        // A call's own headers replace the client's of the same name, whatever its case.
        var headers = SdkOption.Option(ctx, SdkOption.OPTION["headers"]);
        var own = (headers == null ? null : StructUtils.Clone(headers) as Dictionary<string, object?>)
            ?? new Dictionary<string, object?>();
        var call = ctx.Ctrl?.Headers;
        if (call != null)
        {
            CleanAddSensitive(ctx, new Dictionary<string, object?> { ["headers"] = call });
            foreach (var kv in call)
            {
                DropHeaders(own, new[] { kv.Key });
                if (kv.Value != null)
                {
                    own[kv.Key] = kv.Value;
                }
            }
        }

        var result = MediaHeaders(ctx.Point, own);

        // A header argument replaces a default of the same name, whatever its
        // case.
        foreach (var arg in CallArgs(ctx, "header"))
        {
            if (arg.Val != null)
            {
                DropHeaders(result, new[] { arg.Wire });
                result[arg.Wire.ToLowerInvariant()] = StructUtils.Stringify(arg.Val);
            }
        }

        // A cookie argument travels in the cookie header, form serialized and
        // percent-encoded, replacing a same-named cookie the caller's headers send.
        var args = CallArgs(ctx, "cookie").Where(arg => arg.Val != null).ToList();
        var names = args.SelectMany(arg => arg.Val is IDictionary map
            ? CookieKeys(map).Select(key => StructUtils.EscUrl(key))
            : new List<string> { arg.Wire }).ToList();
        // One cookie header goes out, however often the caller spells its name.
        if (0 < names.Count || 1 < result.Keys.Count(key => "cookie" == key.ToLowerInvariant()))
        {
            var pairs = args.Select(arg => CookiePair(arg.Wire, arg.Val)).Where(pair => "" != pair);
            SetCookies(result, SentCookies(result, names).Concat(pairs).ToList());
        }

        return result;
    }

    // The caller's cookie pieces with the named cookies removed: a cookie is
    // one ;-delimited piece, whatever its value holds.
    private static List<string> CookieKeep(string header, List<string> names)
    {
        var kept = new List<string>();
        foreach (var piece in header.Split(';'))
        {
            var cookie = piece.Trim();
            if ("" != cookie && !names.Contains(cookie.Split('=', 2)[0].Trim()))
            {
                kept.Add(cookie);
            }
        }
        return kept;
    }

    // The cookies these headers send, however the header is spelled, less the named ones.
    internal static List<string> SentCookies(Dictionary<string, object?> headers, List<string> names) =>
        headers.Where(kv => "cookie" == kv.Key.ToLowerInvariant()).Select(kv => kv.Value).OfType<string>()
            .SelectMany(header => CookieKeep(header, names)).ToList();

    internal static void SetCookies(Dictionary<string, object?> headers, List<string> cookies)
    {
        DropHeaders(headers, new[] { "cookie" });
        if (0 < cookies.Count)
        {
            headers["cookie"] = string.Join("; ", cookies);
        }
    }

    // Removes every header of these names, whatever its case.
    internal static void DropHeaders(Dictionary<string, object?> headers, IEnumerable<string> names)
    {
        var drop = names.Select(name => name.ToLowerInvariant()).ToList();
        foreach (var key in headers.Keys.Where(held => drop.Contains(held.ToLowerInvariant())).ToList())
        {
            headers.Remove(key);
        }
    }

    // The control of a direct call, with the headers it passes beside it over the control's own.
    internal static Dictionary<string, object?> DirectCtrl(Dictionary<string, object?>? fetchargs)
    {
        var ctrl = Copied(StructUtils.GetProp(fetchargs, "ctrl"));
        if (Helpers.ToMapAny(StructUtils.GetProp(fetchargs, "headers")) is { } own)
        {
            var headers = Copied(StructUtils.GetProp(ctrl, "headers"));
            DropHeaders(headers, own.Keys);
            foreach (var kv in own)
            {
                headers[kv.Key] = kv.Value;
            }
            ctrl["headers"] = headers;
        }
        return ctrl;
    }

    internal static Dictionary<string, object?> Copied(object? val)
        => new(Helpers.ToMapAny(val) ?? new Dictionary<string, object?>());

    // A name after the place it is sent in. A header's has no case; a cookie's
    // and a query parameter's have one.
    private static string Placed(string place, string name) =>
        place + ":" + ("header" == place ? name.ToLowerInvariant() : name);

    private static (string Name, string Value) Parted(string pair)
    {
        var at = pair.Split('=', 2);
        return (at[0].Trim(), 1 < at.Length ? at[1].Trim() : "");
    }

    // The names, decoded, and the values of the query a path holds.
    private static List<(string Name, string Value)> PathQuery(object? path)
    {
        var query = path is string text ? PartUrl(text).Query : "";
        return query.Substring(Math.Min(1, query.Length)).Split('&').Where(piece => "" != piece)
            .Select(piece => Parted(piece)).Select(pair => (Uri.UnescapeDataString(pair.Name), pair.Value)).ToList();
    }

    private static List<string> NamesIn(Dictionary<string, object?> headers, Dictionary<string, object?> query,
        object? path)
    {
        var names = headers.Where(kv => null != kv.Value).Select(kv => Placed("header", kv.Key)).ToList();
        names.AddRange(query.Where(kv => null != kv.Value).Select(kv => Placed("query", kv.Key)));
        names.AddRange(SentCookies(headers, new List<string>()).Select(cookie => Placed("cookie", Parted(cookie).Name)));
        names.AddRange(PathQuery(path).Select(pair => Placed("query", pair.Name)));
        return names;
    }

    // The names a call passes itself: in its headers, in the arguments its
    // operation declares, and in the query of a direct call or of the path.
    internal static List<string> OwnNames(Context ctx)
    {
        ctx.Out.TryGetValue("direct", out var direct);
        var own = NamesIn(ctx.Ctrl?.Headers ?? new Dictionary<string, object?>(),
            Copied(StructUtils.GetProp(direct, "query")),
            StructUtils.GetProp(direct, "path") ?? StructUtils.GetProp(ctx.Point, "orig"));
        // The arguments of a GraphQL operation are variables of its body.
        var graphql = "graphql".Equals(StructUtils.GetProp(ctx.Point, "kind"));
        foreach (var place in new[] { "header", "cookie", "query" })
        {
            foreach (var arg in CallArgs(ctx, place))
            {
                if (null == arg.Val || (graphql && "query" == place))
                {
                    continue;
                }
                var names = "cookie" != place ? new List<string> { arg.Wire }
                    : CookieKeep(CookiePair(arg.Wire, arg.Val), new List<string>())
                        .Select(cookie => Parted(cookie).Name).ToList();
                own.AddRange(names.Select(name => Placed(place, name)));
            }
        }
        return own;
    }

    // The names what the request carries is sent under.
    private static List<string> SentNames(Context ctx) =>
        NamesIn(ctx.Spec!.Headers, ctx.Spec.Query, ctx.Spec.Path);

    internal static List<string> SchemeNames(Context? ctx, IEnumerable<Dictionary<string, object?>> schemes,
        bool lone)
    {
        var asked = lone ? SdkOption.Option(ctx, SdkOption.OPTION["auth.name"]) : null;
        var names = new List<string>();
        foreach (var scheme in schemes)
        {
            var auth = StructUtils.GetProp(scheme, "auth");
            var place = StructUtils.GetProp(auth, "in") as string ?? "header";
            var held = new List<object?> { StructUtils.GetProp(auth, "name"), asked };
            if ("hmac".Equals(StructUtils.GetProp(scheme, "kind")))
            {
                place = "header";
                held = new List<object?> { StructUtils.GetPath(scheme, StructUtils.Jt("hmac", "header")) };
            }
            names.AddRange(held.OfType<string>().Where(name => "" != name).Select(name => Placed(place, name)));
        }
        return names;
    }

    // The names these sets and the client's own send a credential under.
    private static List<string> CredentialNames(Context? ctx, IEnumerable<object?> sets)
    {
        var set = SdkOption.SetSchemes(SdkOption.DeclaredSet(ctx));
        return SchemeNames(ctx, set, 1 == set.Count)
            .Concat(sets.SelectMany(each => SchemeNames(ctx, SdkOption.SetSchemes(each), false))).ToList();
    }

    // Beside a credential of the client's, what the caller set under a scheme's
    // name stays only where the call passes it or its scheme lacks a credential.
    // Takes the rest out of the headers, and returns the query parameters that go.
    internal static List<string> DropCaller(Context? ctx, Dictionary<string, object?> headers, List<string> own,
        List<Dictionary<string, object?>> lacking)
    {
        var lone = 1 == SdkOption.SetSchemes(SdkOption.DeclaredSet(ctx)).Count;
        var kept = own.Concat(SchemeNames(ctx, lacking, lone)).ToList();
        var gone = CredentialNames(ctx, ConfigSets(ctx).Take(1)).Where(name => !kept.Contains(name)).ToList();
        List<string> GoneFrom(string place) => gone
            .Where(name => name.StartsWith(place + ":", StringComparison.Ordinal))
            .Select(name => name.Substring(place.Length + 1)).ToList();
        DropHeaders(headers, GoneFrom("header"));
        var cookies = SentCookies(headers, GoneFrom("cookie"));
        if (cookies.Count < SentCookies(headers, new List<string>()).Count)
        {
            SetCookies(headers, cookies);
        }
        return GoneFrom("query");
    }

    // A value the caller sends under a scheme's name is a credential: a redirect
    // to another origin and a cleaned copy drop only what the registry knows.
    private static void RegisterCaller(Context ctx)
    {
        var spec = ctx.Spec!;
        var names = CredentialNames(ctx, ConfigSets(ctx));
        void Add(string place, string name, object? value)
        {
            if (null != value && names.Contains(Placed(place, name)))
            {
                ctx.Utility!.CleanAdd(ctx, StructUtils.Stringify(value));
            }
        }
        foreach (var kv in spec.Headers)
        {
            Add("header", kv.Key, kv.Value);
        }
        foreach (var kv in spec.Query)
        {
            Add("query", kv.Key, kv.Value);
        }
        foreach (var cookie in SentCookies(spec.Headers, new List<string>()))
        {
            var (name, value) = Parted(cookie);
            Add("cookie", name, value);
            Add("cookie", name, Uri.UnescapeDataString(value));
        }
        foreach (var (name, value) in PathQuery(spec.Path))
        {
            if (value.StartsWith("{", StringComparison.Ordinal) && value.EndsWith("}", StringComparison.Ordinal))
            {
                Add("query", name, StructUtils.GetProp(spec.Params, value.Substring(1, value.Length - 2)));
                continue;
            }
            Add("query", name, value);
            Add("query", name, Uri.UnescapeDataString(value));
        }
    }

    private static IEnumerable<object?> ConfigSets(Context? ctx) =>
        (StructUtils.GetProp(ctx?.Config, "sets") as IList)?.Cast<object?>() ?? Enumerable.Empty<object?>();

    // The form style of a cookie parameter: a list repeats the name, a map
    // sends its own keys, and every value is percent-encoded.
    private static string CookiePair(string wire, object? val)
    {
        string Esc(object? v) => StructUtils.EscUrl(StructUtils.Stringify(v));
        var pairs = new List<string>();
        if (val is IList items)
        {
            foreach (var item in items)
            {
                pairs.Add(wire + "=" + Esc(item));
            }
        }
        else if (val is IDictionary map)
        {
            foreach (var key in CookieKeys(map))
            {
                pairs.Add(StructUtils.EscUrl(key) + "=" + Esc(map[key]));
            }
        }
        else
        {
            pairs.Add(wire + "=" + Esc(val));
        }
        return string.Join("; ", pairs);
    }

    // A map's keys as the struct port orders them, whatever the map's type.
    private static List<string> CookieKeys(IDictionary map)
    {
        var keys = new List<string>();
        foreach (var key in map.Keys)
        {
            keys.Add(Convert.ToString(key, System.Globalization.CultureInfo.InvariantCulture) ?? "");
        }
        keys.Sort(StringComparer.Ordinal);
        return keys;
    }
}
