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
        // percent-encoded, replacing a cookie of the same name among those the
        // caller's headers already send.
        var sent = CallArgs(ctx, "cookie").Where(arg => arg.Val != null).ToList();
        if (0 < sent.Count)
        {
            var names = sent.SelectMany(arg => arg.Val is IDictionary map
                ? CookieKeys(map).Select(key => StructUtils.EscUrl(key))
                : new List<string> { arg.Wire }).ToList();
            var kept = new List<string>();
            foreach (var k in new List<string>(result.Keys))
            {
                if (k.ToLowerInvariant() != "cookie")
                {
                    continue;
                }
                if (result[k] is string given)
                {
                    kept.AddRange(CookieKeep(given, names));
                }
                result.Remove(k);
            }
            foreach (var arg in sent)
            {
                var pair = CookiePair(arg.Wire, arg.Val);
                if ("" != pair)
                {
                    kept.Add(pair);
                }
            }
            if (0 < kept.Count)
            {
                result["cookie"] = string.Join("; ", kept);
            }
        }

        return result;
    }

    // The caller's cookie pieces with the named cookies removed: a cookie is
    // one ;-delimited piece, whatever its value holds.
    internal static List<string> CookieKeep(string header, List<string> names)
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

    private static Dictionary<string, object?> Copied(object? val)
        => new(Helpers.ToMapAny(val) ?? new Dictionary<string, object?>());

    // The lower-case names of the headers a call passes itself.
    internal static List<string> OwnHeaders(Context ctx)
    {
        var call = ctx.Ctrl?.Headers ?? new Dictionary<string, object?>();
        return CallArgs(ctx, "header").Where(arg => null != arg.Val).Select(arg => arg.Wire)
            .Concat(call.Where(kv => null != kv.Value).Select(kv => kv.Key))
            .Select(name => name.ToLowerInvariant()).ToList();
    }

    // The lower-case names of the headers the schemes send a credential in.
    internal static List<string> SchemeHeaders(Context? ctx, IEnumerable<Dictionary<string, object?>> schemes,
        bool lone)
    {
        var asked = lone ? SdkOption.Option(ctx, SdkOption.OPTION["auth.name"]) : null;
        var names = new List<object?>();
        foreach (var scheme in schemes)
        {
            var auth = StructUtils.GetProp(scheme, "auth");
            if ("hmac".Equals(StructUtils.GetProp(scheme, "kind")))
            {
                names.Add(StructUtils.GetPath(scheme, StructUtils.Jt("hmac", "header")));
            }
            else if ("header" == (StructUtils.GetProp(auth, "in") as string ?? "header"))
            {
                names.Add(StructUtils.GetProp(auth, "name"));
                names.Add(asked);
            }
        }
        return names.OfType<string>().Where(name => "" != name).Select(name => name.ToLowerInvariant()).ToList();
    }

    // Beside a credential of the client's, a caller's header under a scheme's name
    // stays only where the call passes it or its scheme lacks a credential.
    internal static void DropCallerHeaders(Context? ctx, Dictionary<string, object?> headers, List<string> own,
        List<Dictionary<string, object?>> lacking)
    {
        var set = SdkOption.SetSchemes(SdkOption.DeclaredSet(ctx));
        var lone = 1 == set.Count;
        var kept = own.Concat(SchemeHeaders(ctx, lacking, lone)).ToList();
        DropHeaders(headers, SchemeHeaders(ctx, FirstSchemes(ctx), false).Concat(SchemeHeaders(ctx, set, lone))
            .Where(name => !kept.Contains(name)).ToList());
    }

    // A redirect to another origin drops only the headers the registry knows.
    internal static void RegisterHeaders(Context ctx)
    {
        var set = SdkOption.SetSchemes(SdkOption.DeclaredSet(ctx));
        var names = ConfigSets(ctx).SelectMany(each => SchemeHeaders(ctx, SdkOption.SetSchemes(each), false))
            .Concat(SchemeHeaders(ctx, set, 1 == set.Count)).ToList();
        foreach (var kv in ctx.Spec!.Headers)
        {
            if (null != kv.Value && names.Contains(kv.Key.ToLowerInvariant()))
            {
                ctx.Utility!.CleanAdd(ctx, StructUtils.Stringify(kv.Value));
            }
        }
    }

    // The schemes of the API's first set.
    internal static List<Dictionary<string, object?>> FirstSchemes(Context? ctx) =>
        SdkOption.SetSchemes(ConfigSets(ctx).FirstOrDefault());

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
