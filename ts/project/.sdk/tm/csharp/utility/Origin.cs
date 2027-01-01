// ProjectName SDK utility: origin - the API's origins, and the bare request
// sent to any other.

using System.Collections;
using System.Collections.ObjectModel;
using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    private static readonly Dictionary<string, int> DefaultPort = new()
    {
        ["http"] = 80, ["https"] = 443, ["ws"] = 80, ["wss"] = 443, ["ftp"] = 21,
    };

    // As a URL's origin is written: the scheme and host in lower case, and the
    // port where it is not the scheme's own. A URL that does not parse, and one
    // of a scheme that has no origin, name none.
    public static string OriginOf(string? url)
    {
        if (null == url || !Uri.TryCreate(url.Trim(), UriKind.Absolute, out var uri) ||
            !DefaultPort.TryGetValue(uri.Scheme.ToLowerInvariant(), out var own) || "" == uri.Host)
        {
            return "";
        }
        return uri.Scheme.ToLowerInvariant() + "://" + HostOf(uri) +
            (uri.Port < 0 || uri.Port == own ? "" : ":" + uri.Port);
    }

    // The origins a link declares for itself; the model's bn.link.origins.
    public static List<object?> LinkOrigins(object? link) =>
        StructUtils.GetProp(link, "origins") as List<object?> ?? new List<object?>();

    private static readonly Regex ServerVariable = new(@"\{([^{}]+)\}", RegexOptions.CultureInvariant);
    // A variable that opens the URL stands for its origin, as apidef reads it.
    private static readonly Regex OriginVariable = new(@"^\{[^{}]+\}($|[/?#])", RegexOptions.CultureInvariant);
    private static readonly Regex NetworkPath =
        new(@"^([a-z][a-z0-9+.-]*:)?//", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex SchemePrefix =
        new(@"^[a-z][a-z0-9+.-]*:", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static string OwnText(object? map, string name) =>
        map is IDictionary held && held.Contains(name) && held[name] is string text ? text : "";

    // A point's server as the client reaches it: each variable at the caller's
    // value by its name, else its default, else, in test mode, a stand-in.
    public static (string Url, List<string> Missing) ServerUrl(Context? ctx, object? server)
    {
        var given = StructUtils.GetProp(SdkOption.Option(ctx, SdkOption.DERIVED.Server), "variable");
        var testmode = SdkOption.Option(ctx, SdkOption.DERIVED.TestMode) is true;
        var missing = new List<string>();
        var template = StructUtils.GetProp(server, "template") as string;
        var declared = !string.IsNullOrEmpty(template) ? template
            : StructUtils.GetProp(server, "url") as string ?? "";
        var url = ServerVariable.Replace(declared, found =>
        {
            var name = found.Groups[1].Value;
            var value = OwnText(given, name);
            if ("" == value)
            {
                value = OwnText(StructUtils.GetProp(server, "variables"), name);
            }
            if ("" == value && testmode)
            {
                value = "test-" + name;
            }
            if ("" == value)
            {
                missing.Add(name);
                return found.Value;
            }
            return value;
        });
        if (0 < missing.Count)
        {
            return (url, missing);
        }
        if (OriginVariable.IsMatch(declared) && !NetworkPath.IsMatch(url) && !url.StartsWith('/'))
        {
            url = "https://" + url;
        }
        var basev = SdkOption.Option(ctx, SdkOption.OPTION["base"]) as string ?? "";
        if ("" != url && !SchemePrefix.IsMatch(url) && ReadUrl(ReadUrl(null, basev), url) is { } resolved)
        {
            url = resolved.AbsoluteUri;
        }
        return (url, missing);
    }

    // The API's origins: the client's base, a server the point declares, an
    // origin the link declares, and, without a base, a direct() call's URL. A
    // server with a variable left names none.
    public static bool ApiOrigin(Context? ctx, object? url, object? link = null)
    {
        var origin = url is string text ? OriginOf(text) : "";
        if ("" == origin)
        {
            return false;
        }
        var basev = null == ctx ? null : SdkOption.Option(ctx, SdkOption.OPTION["base"]);
        var declared = new List<object?> { basev };
        if (StructUtils.GetProp(ctx?.Point, "servers") is List<object?> servers)
        {
            foreach (var server in servers)
            {
                var filled = ServerUrl(ctx, server);
                if (0 == filled.Missing.Count)
                {
                    declared.Add(filled.Url);
                }
            }
        }
        declared.AddRange(LinkOrigins(link));
        if (basev is not string { Length: > 0 } && null != ctx)
        {
            declared.Add(StructUtils.GetProp(ctx.Out.GetValueOrDefault("direct"), "path"));
        }
        return declared.Any(one => one is string named && named.IndexOfAny(new[] { '{', '}' }) < 0 &&
            origin == OriginOf(named));
    }

    // The link whose URL a transfer is at: its definition's, else its call's.
    public static object? LinkOf(Context? ctx, Dictionary<string, object?>? fetchdef = null) =>
        StructUtils.GetProp(fetchdef?.GetValueOrDefault("transfer") ?? CallTransfer(ctx), "link");

    // A bare request's "bare" key holds its URL, method and headers as built,
    // and BareRequest records the same on its call, so a wrapper that rebuilds
    // the definition does not lose it. No wrapper signs it or adds to it, and it
    // is refused unless all three still read as built.
    public static Dictionary<string, object?> MarkBare(string url, Dictionary<string, object?> fetchdef)
    {
        fetchdef["bare"] = new ReadOnlyDictionary<string, object?>(new Dictionary<string, object?>
        {
            ["url"] = url,
            ["method"] = MethodOf(fetchdef),
            ["headers"] = new ReadOnlyDictionary<string, object?>(
                HeaderRecord(fetchdef.GetValueOrDefault("headers")) ?? new Dictionary<string, object?>()),
        });
        return fetchdef;
    }

    public static bool IsBare(Dictionary<string, object?>? fetchdef) =>
        fetchdef?.GetValueOrDefault("bare") is IReadOnlyDictionary<string, object?>;

    // The client's own tls trust judges the API's origins, and where a request
    // that is not bare began, as its credentials went there.
    public static bool TrustHolds(Context? ctx, string url, string first, Dictionary<string, object?>? fetchdef) =>
        (!IsBare(fetchdef) && OriginOf(first) == OriginOf(url)) || ApiOrigin(ctx, url, LinkOf(ctx, fetchdef));

    private static List<object?> BareCalls(Context? ctx, string name)
    {
        if (null == ctx)
        {
            return new List<object?>();
        }
        lock (ctx.Out)
        {
            return ctx.Out.GetValueOrDefault(name) is List<object?> held ? new List<object?>(held)
                : new List<object?>();
        }
    }

    // The call's bare requests under way, and the last that went to each URL, in
    // lists made anew on each change: a copy of the call's context may hold them.
    private static void BareSent(Context ctx, IReadOnlyDictionary<string, object?> record, bool over)
    {
        static object? At(object? one) => (one as IReadOnlyDictionary<string, object?>)?.GetValueOrDefault("url");

        lock (ctx.Out)
        {
            var live = BareCalls(ctx, "bare").Where(one => !ReferenceEquals(one, record)).ToList();
            if (!over)
            {
                live.Add(record);
                ctx.Out["bared"] = BareCalls(ctx, "bared").Where(one => !Equals(At(one), At(record)))
                    .Append(record).ToList();
            }
            ctx.Out["bare"] = live;
        }
    }

    // The record of a bare request: its definition's, else its call's latest for
    // the URL, an ended one too: an attempt given up on can still come. One to
    // neither such a URL nor one of the API's origins is bare with its URL changed.
    public static IReadOnlyDictionary<string, object?>? BareOf(Context? ctx, string? url,
        Dictionary<string, object?>? fetchdef)
    {
        if (fetchdef?.GetValueOrDefault("bare") is IReadOnlyDictionary<string, object?> own)
        {
            return own;
        }
        var live = BareCalls(ctx, "bare");
        var calls = BareCalls(ctx, "bared").Concat(live).Reverse()
            .OfType<IReadOnlyDictionary<string, object?>>().ToList();
        if (calls.Find(record => Equals(url, record.GetValueOrDefault("url"))) is { } same)
        {
            return same;
        }
        return 0 == calls.Count || ApiOrigin(ctx, url, LinkOf(ctx, fetchdef)) ||
            (0 == live.Count && "" == OriginOf(url)) ? null : calls[0];
    }

    private static string MethodOf(Dictionary<string, object?> fetchdef) =>
        (fetchdef.GetValueOrDefault("method") is string { Length: > 0 } method ? method : "GET")
            .ToUpperInvariant();

    // As the transport reads headers: a Dictionary<string, object?>, each name in
    // lower case with the values of its spellings joined, a null value left
    // unsent, any other as the text that goes out. Headers in any other
    // container cannot be read.
    internal static Dictionary<string, object?>? HeaderRecord(object? headers)
    {
        var record = new Dictionary<string, object?>();
        if (null == headers)
        {
            return record;
        }
        if (headers is not Dictionary<string, object?> held)
        {
            return null;
        }
        foreach (var kv in held)
        {
            if (null == kv.Value)
            {
                continue;
            }
            var name = kv.Key.ToLowerInvariant();
            var value = HeaderText(name, kv.Value);
            record[name] = record.GetValueOrDefault(name) is string first ? first + ", " + value : value;
        }
        return record;
    }

    public static ProjectNameError? BareRefusal(Context ctx, string url, Dictionary<string, object?> fetchdef,
        IReadOnlyDictionary<string, object?> built)
    {
        var changed = !Equals(url, built.GetValueOrDefault("url")) ? "URL"
            : !Equals(MethodOf(fetchdef), built.GetValueOrDefault("method")) ? "method" : null;
        if (null != changed)
        {
            return ctx.MakeError("binary_link_refused",
                "a request to another origin had its " + changed + " changed after it was built");
        }
        var was = (IReadOnlyDictionary<string, object?>)built["headers"]!;
        var now = HeaderRecord(fetchdef.GetValueOrDefault("headers"));
        if (null == now)
        {
            return ctx.MakeError("binary_link_refused",
                "a request to another origin carries headers that cannot be read");
        }
        var names = was.Keys.Union(now.Keys)
            .Where(name => !Equals(was.GetValueOrDefault(name), now.GetValueOrDefault(name)))
            .OrderBy(name => name, StringComparer.Ordinal).ToList();
        return 0 == names.Count ? null : ctx.MakeError("binary_link_refused",
            "a request to another origin had its headers changed after it was built: " +
            string.Join(", ", names));
    }

    // A bare request as sent, with its own headers, else refused; any other
    // request as it is. No handler keeps a cookie or a credential of its own,
    // so there is nothing further to leave out.
    public static Dictionary<string, object?> BareChecked(Context ctx, string url,
        Dictionary<string, object?> fetchdef)
    {
        var bare = BareOf(ctx, url, fetchdef);
        if (null == bare)
        {
            return fetchdef;
        }
        var refused = BareRefusal(ctx, url, fetchdef, bare);
        if (null != refused)
        {
            throw refused;
        }
        return new Dictionary<string, object?>(fetchdef)
        {
            ["headers"] = new Dictionary<string, object?>((IReadOnlyDictionary<string, object?>)bare["headers"]!),
            ["bare"] = bare,
        };
    }

    // The check in front of the transport the client installed: its own, the
    // test feature's mock or a caller's fetcher.
    public static FetcherFunc BareGuard(FetcherFunc inner) =>
        (ctx, url, fetchdef) => inner(ctx, url, BareChecked(ctx, url, fetchdef));
}
