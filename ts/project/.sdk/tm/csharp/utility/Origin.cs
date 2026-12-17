// ProjectName SDK utility: origin - the API's origins, and the bare request
// sent to any other.

using System.Collections.ObjectModel;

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
        return uri.Scheme.ToLowerInvariant() + "://" + uri.Host.ToLowerInvariant() +
            (uri.Port < 0 || uri.Port == own ? "" : ":" + uri.Port);
    }

    // The origins a link declares for itself; the model's bn.link.origins.
    public static List<object?> LinkOrigins(object? link) =>
        StructUtils.GetProp(link, "origins") as List<object?> ?? new List<object?>();

    // The API's origins: the client's base, a server the context's point
    // declares, and an origin the link declares, compared by exact origin. A URL
    // that does not parse, and a server still naming a variable, name none.
    public static bool ApiOrigin(Context? ctx, object? url, object? link = null)
    {
        var origin = url is string text ? OriginOf(text) : "";
        if ("" == origin)
        {
            return false;
        }
        var declared = new List<object?> { null == ctx ? null : SdkOption.Option(ctx, SdkOption.OPTION["base"]) };
        if (StructUtils.GetProp(ctx?.Point, "servers") is List<object?> servers)
        {
            declared.AddRange(servers.Select(server => StructUtils.GetProp(server, "url")));
        }
        declared.AddRange(LinkOrigins(link));
        return declared.Any(one => one is string given && given.IndexOfAny(new[] { '{', '}' }) < 0 &&
            origin == OriginOf(given));
    }

    // A bare request is a fetch definition whose "bare" key holds its headers as
    // the transport reads them. No wrapper adds to it, signs it or answers its
    // refusal with a credential; the base transport refuses it unless its
    // headers still read the same, and sends that record.
    public static Dictionary<string, object?> MarkBare(Dictionary<string, object?> fetchdef)
    {
        fetchdef["bare"] = new ReadOnlyDictionary<string, object?>(
            HeaderRecord(fetchdef.GetValueOrDefault("headers")) ?? new Dictionary<string, object?>());
        return fetchdef;
    }

    public static bool IsBare(Dictionary<string, object?>? fetchdef) =>
        fetchdef?.GetValueOrDefault("bare") is IReadOnlyDictionary<string, object?>;

    // As the transport reads headers: a Dictionary<string, object?>, each name in
    // lower case with the values of its spellings joined, a null value left
    // unsent. A value that is not text, or headers in any other container,
    // cannot be read.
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
            if (kv.Value is not string value)
            {
                return null;
            }
            var name = kv.Key.ToLowerInvariant();
            record[name] = record.GetValueOrDefault(name) is string first ? first + ", " + value : value;
        }
        return record;
    }

    public static ProjectNameError? BareRefusal(Context ctx, Dictionary<string, object?> fetchdef)
    {
        var built = (IReadOnlyDictionary<string, object?>)fetchdef["bare"]!;
        var now = HeaderRecord(fetchdef.GetValueOrDefault("headers"));
        if (null == now)
        {
            return ctx.MakeError("binary_link_refused",
                "a request to another origin carries headers that cannot be read");
        }
        var names = built.Keys.Union(now.Keys)
            .Where(name => !Equals(built.GetValueOrDefault(name), now.GetValueOrDefault(name)))
            .OrderBy(name => name, StringComparer.Ordinal).ToList();
        return 0 == names.Count ? null : ctx.MakeError("binary_link_refused",
            "a request to another origin had its headers changed after it was built: " +
            string.Join(", ", names));
    }
}
