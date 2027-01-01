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
        var call = HeaderMap(ctx.Ctrl?.Headers);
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
        foreach (var arg in CarriedArgs(ctx, "header"))
        {
            DropHeaders(result, new[] { arg.Wire });
            result[arg.Wire.ToLowerInvariant()] = HeaderText(arg.Wire, arg.Val);
        }

        // A cookie argument travels in the cookie header, form serialized and
        // percent-encoded, replacing a same-named cookie the caller's headers send.
        var args = CarriedArgs(ctx, "cookie");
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

    // The arguments a call gives in its headers or cookies. One that the
    // entity's match holds gives way to the call's own headers.
    private static List<(string Name, string Wire, object? Val, bool Held)> CarriedArgs(Context ctx, string kind)
    {
        var headers = HeaderMap(ctx.Ctrl?.Headers) ?? new();
        var own = headers.Keys.Select(name => Placed("header", name))
            .Concat(SentCookies(headers, new List<string>()).Select(cookie => Placed("cookie", Parted(cookie).Name)))
            .ToList();
        return CallArgs(ctx, kind)
            .Where(arg => arg.Val != null && !(arg.Held && own.Contains(Placed(kind, arg.Wire)))).ToList();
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
            var headers = HeaderMap(StructUtils.GetProp(ctrl, "headers")) ?? new();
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

    // The names a call passes itself: in its headers, its declared header and
    // cookie arguments, the query of a direct call or of the path, and the headers
    // that its link states. A query argument gives way to the client's credential:
    // the types name it, so a call may pass a placeholder there.
    internal static List<string> OwnNames(Context ctx)
    {
        ctx.Out.TryGetValue("direct", out var direct);
        var own = NamesIn(HeaderMap(ctx.Ctrl?.Headers) ?? new(),
            Copied(StructUtils.GetProp(direct, "query")),
            StructUtils.GetProp(direct, "path") ?? StructUtils.GetProp(ctx.Point, "orig"));
        foreach (var place in new[] { "header", "cookie" })
        {
            foreach (var arg in CarriedArgs(ctx, place))
            {
                var names = "cookie" != place ? new List<string> { arg.Wire }
                    : CookieKeep(CookiePair(arg.Wire, arg.Val), new List<string>())
                        .Select(cookie => Parted(cookie).Name).ToList();
                own.AddRange(names.Select(name => Placed(place, name)));
            }
        }
        own.AddRange(NamesIn(Copied(StructUtils.GetProp(direct, "headers")), new(), null));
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

    private static void RegisterNamed(Context ctx, List<string> names, string place, string name,
        params object?[] values)
    {
        if (!names.Contains(Placed(place, name)))
        {
            return;
        }
        foreach (var value in values)
        {
            if (null != value)
            {
                ctx.Utility!.CleanAdd(ctx, WireText(value));
            }
        }
    }

    // A value the caller sends under a scheme's name is a credential: a redirect
    // to another origin and a cleaned copy drop only what the registry knows. A
    // parameter the call does not pass itself may yet give way to what the secrets
    // feature resolves, so that feature registers those it leaves.
    private static void RegisterCaller(Context ctx, List<string> own)
    {
        var spec = ctx.Spec!;
        var names = CredentialNames(ctx, ConfigSets(ctx));
        foreach (var kv in spec.Headers)
        {
            RegisterNamed(ctx, names, "header", kv.Key, kv.Value);
        }
        foreach (var cookie in SentCookies(spec.Headers, new List<string>()))
        {
            var (name, value) = Parted(cookie);
            RegisterNamed(ctx, names, "cookie", name, value, Uri.UnescapeDataString(value));
        }
        var resolves = SdkOption.FeatureOption(ctx, "secrets", "active") is true;
        foreach (var kv in spec.Query)
        {
            if (!resolves || own.Contains(Placed("query", kv.Key)))
            {
                RegisterNamed(ctx, names, "query", kv.Key, kv.Value);
            }
        }
        RegisterQuery(ctx, spec.Path, spec.Params);
    }

    // Registers what the query of a URL or a path carries under a scheme's name.
    internal static void RegisterQuery(Context ctx, string url, Dictionary<string, object?>? args = null)
    {
        var names = CredentialNames(ctx, ConfigSets(ctx));
        foreach (var (name, value) in PathQuery(url))
        {
            if (value.StartsWith("{", StringComparison.Ordinal) && value.EndsWith("}", StringComparison.Ordinal))
            {
                RegisterNamed(ctx, names, "query", name,
                    StructUtils.GetProp(args, value.Substring(1, value.Length - 2)));
                continue;
            }
            RegisterNamed(ctx, names, "query", name, value, Uri.UnescapeDataString(value));
        }
    }

    private static IEnumerable<object?> ConfigSets(Context? ctx) =>
        (StructUtils.GetProp(ctx?.Config, "sets") as IList)?.Cast<object?>() ?? Enumerable.Empty<object?>();

    // The form style of a cookie parameter: a list repeats the name, a map
    // sends its own keys, and every value is percent-encoded.
    private static string CookiePair(string wire, object? val)
    {
        string Esc(object? v) => StructUtils.EscUrl(WireText(v));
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
