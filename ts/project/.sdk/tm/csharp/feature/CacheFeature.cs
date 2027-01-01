// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.

using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class CacheFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private byte[] _secret = Array.Empty<byte>();

    private static readonly string[] SafeMethods = { "GET", "HEAD" };
    private static readonly string[] Unstored = { "no-store", "private", "no-cache" };
    private static readonly Regex MaxAge = new("^max-age\\s*=\\s*\"?(\\d+)\"?$");

    // The store, its order, the total of its entries' sizes and the activity
    // tracking (mirrors the ts client._cache record) change under _lock.
    private readonly object _lock = new();
    private Dictionary<string, CacheEntry> _store = new();
    private List<string> _order = new();
    public long Size;
    public int Hit;
    public int Miss;
    public int Bypass;

    private class CacheEntry
    {
        public long Expiry;
        public string Scope = "";
        public long Size;
        public CacheSnapshot Snapshot = new();
    }

    private class CacheSnapshot
    {
        public int Status;
        public string StatusText = "";
        public Dictionary<string, object?> Headers = new();
        public string? Text;
        public string? Url;
        public bool Empty;
        // Whether the body is these values rather than the text.
        public bool Valued;
        public object? Data;
    }

    public CacheFeature()
    {
        Version = "0.0.1";
        Name = "cache";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);

        if (!Active)
        {
            return;
        }

        _store = new Dictionary<string, CacheEntry>();
        _order = new List<string>();
        Size = 0;
        _secret = RandomNumberGenerator.GetBytes(32);

        var inner = ctx.Utility!.Fetcher;

        // A request to another origin is not the API's to keep.
        ctx.Utility.Fetcher = (ctx2, url, fetchdef) => null != SdkUtility.BareOf(ctx2, url, fetchdef)
            ? inner(ctx2, url, fetchdef) : Through(ctx2, url, fetchdef, inner);
    }

    private object? Through(Context ctx, string url, Dictionary<string, object?> fetchdef,
        FetcherFunc inner)
    {
        var method = "GET";
        if (fetchdef.TryGetValue("method", out var mraw) && mraw is string m && m != "")
        {
            method = m.ToUpperInvariant();
        }

        var methods = FoptStrList(_options, "methods") ?? new List<string> { "GET" };
        var cacheable = methods.Any(x => x.ToUpperInvariant() == method);
        if (!cacheable)
        {
            if (SafeMethods.Contains(method))
            {
                return inner(ctx, url, fetchdef);
            }
            try
            {
                return inner(ctx, url, fetchdef);
            }
            finally
            {
                Invalidate(url);
            }
        }

        // A link to a file is good for a while, and may be good once: a stored one
        // would answer the call that asks for a fresh one.
        if (ctx.Point?.GetValueOrDefault("links") != null)
        {
            lock (_lock)
            {
                Bypass++;
            }
            return inner(ctx, url, fetchdef);
        }

        fetchdef.TryGetValue("headers", out var headers);
        var key = method + " " + url + " " + Digest(ctx, headers);
        var now = FoptNow(_options)();

        CacheSnapshot? found = null;
        lock (_lock)
        {
            if (_store.TryGetValue(key, out var held) && held.Expiry > now)
            {
                Hit++;
                found = held.Snapshot;
            }
            else
            {
                Drop(key);
            }
        }
        if (found != null)
        {
            return Replay(found, Body(found));
        }

        object? res = null;
        Exception? err = null;
        try
        {
            res = inner(ctx, url, fetchdef);
        }
        catch (Exception ex)
        {
            err = ex;
        }

        var ttl = 0L;
        if (err == null && Storable(res))
        {
            ttl = Lifetime(((Dictionary<string, object?>)res!).GetValueOrDefault("headers"),
                FoptInt(_options, "ttl", 5000));
        }

        if (0 < ttl)
        {
            var rm = (Dictionary<string, object?>)res!;
            var told = SdkUtility.TextJson.Unread(rm);
            object? given;
            try
            {
                given = Response.HasBody(rm) && rm.GetValueOrDefault("json") is Func<object?> read ? read() : null;
            }
            catch (Exception failed)
            {
                // Not stored: the operation meets the failure.
                lock (_lock)
                {
                    Bypass++;
                }
                return new Dictionary<string, object?>(rm) { ["json"] = (Func<object?>)(() => throw failed) };
            }
            var snapshot = Snapshot(rm);
            var data = told ? given : Keep(snapshot, given);
            var entry = new CacheEntry
            {
                Expiry = now + ttl,
                Scope = UrlScope(url),
                Size = SizeOf(snapshot),
                Snapshot = snapshot,
            };
            lock (_lock)
            {
                if (SizeMax() < entry.Size)
                {
                    Bypass++;
                }
                else
                {
                    Put(key, entry);
                    Miss++;
                }
            }
            return Replay(snapshot, data);
        }

        lock (_lock)
        {
            Bypass++;
        }
        if (err != null)
        {
            throw err;
        }
        return res;
    }

    // A header that a feature writes anew for each call is no part of the request.
    private string Digest(Context ctx, object? headers)
    {
        var percall = ctx.Out.TryGetValue("percall", out var names) ? names as List<string> : null;
        var pairs = new List<(string Name, string Value)>();
        if (headers is IDictionary<string, object?> hm)
        {
            foreach (var kv in hm)
            {
                if (kv.Value != null && percall?.Contains(kv.Key) != true)
                {
                    pairs.Add((kv.Key.ToLowerInvariant(), SdkUtility.HeaderText(kv.Key, kv.Value)));
                }
            }
        }
        var text = new StringBuilder();
        foreach (var (name, value) in pairs.OrderBy(p => p.Name, StringComparer.Ordinal).ThenBy(p => p.Value, StringComparer.Ordinal))
        {
            text.Append(name).Append(':').Append(value).Append('\n');
        }
        return Convert.ToHexString(HMACSHA256.HashData(_secret, Encoding.UTF8.GetBytes(text.ToString()))).ToLowerInvariant();
    }

    private void Invalidate(string url)
    {
        var path = UrlScope(url);
        var collection = UrlParent(path);
        lock (_lock)
        {
            foreach (var key in _store.Where(kv => Under(kv.Value.Scope, path) || kv.Value.Scope == collection)
                .Select(kv => kv.Key).ToList())
            {
                Drop(key);
            }
        }
    }

    // Put and Drop run under _lock. The oldest entries go first.
    private void Put(string key, CacheEntry entry)
    {
        Drop(key);
        var max = FoptInt(_options, "max", 256);
        while (_order.Count > 0 && (_store.Count >= max || SizeMax() < Size + entry.Size))
        {
            Drop(_order[0]);
        }
        _store[key] = entry;
        _order.Add(key);
        Size += entry.Size;
    }

    private void Drop(string key)
    {
        if (_store.Remove(key, out var entry))
        {
            _order.Remove(key);
            Size -= entry.Size;
        }
    }

    // No text where the store may hold no entry.
    private double SizeMax()
    {
        return FoptInt(_options, "max", 256) < 1 ? -1 : FoptNum(FoptMap(_options, "size"), "max", 33554432);
    }

    // The configured ttl capped by the response's Cache-Control; zero when the
    // response may not be stored.
    private static long Lifetime(object? headers, long ttl)
    {
        var control = "";
        foreach (var kv in headers as Dictionary<string, object?> ?? new Dictionary<string, object?>())
        {
            if (kv.Key.ToLowerInvariant() == "cache-control")
            {
                control = (Convert.ToString(kv.Value, System.Globalization.CultureInfo.InvariantCulture) ?? "").ToLowerInvariant();
            }
        }
        var life = ttl;
        foreach (var part in control.Split(','))
        {
            var directive = part.Trim();
            if (Unstored.Contains(directive))
            {
                return 0;
            }
            var age = MaxAge.Match(directive);
            if (age.Success && long.TryParse(age.Groups[1].Value, out var secs))
            {
                life = Math.Min(life, secs * 1000);
            }
        }
        return life;
    }

    private static string UrlScope(string url)
    {
        var cut = url.IndexOfAny(new[] { '?', '#' });
        return (cut < 0 ? url : url[..cut]).TrimEnd('/');
    }

    private static string UrlParent(string scope)
    {
        var scheme = scope.IndexOf("://", StringComparison.Ordinal);
        var root = scheme < 0 ? 0 : scope.IndexOf('/', scheme + 3);
        if (root < 0)
        {
            return scope;
        }
        return scope[..Math.Max(scope.LastIndexOf('/'), root)];
    }

    private static bool Under(string scope, string prefix)
    {
        return scope == prefix || scope.StartsWith(prefix + "/", StringComparison.Ordinal);
    }

    // A body the transport could not read as JSON passes through, for the operation to report.
    // A body that declares another type than JSON, or is too long, passes by unread.
    private bool Storable(object? res)
    {
        var (status, has) = FresStatus(res);
        // An answer that says when to ask again is none for the request that does.
        if (!has || status < 200 || status >= 300 || (202 == status && FresHeader(res, "retry-after").Item2))
        {
            return false;
        }
        var rm = (Dictionary<string, object?>)res!;
        return rm.GetValueOrDefault("unreadable") is not true && Json(rm) &&
            !(rm.GetValueOrDefault("body") is string text && SizeMax() < text.Length);
    }

    private static bool Json(Dictionary<string, object?> res)
    {
        var type = Response.HeaderValue(res.GetValueOrDefault("headers"), "content-type");
        return type == "" || SdkUtility.IsJsonMedia(type);
    }

    private static CacheSnapshot Snapshot(Dictionary<string, object?> res)
    {
        var snap = new CacheSnapshot
        {
            Status = FresStatus(res).status,
            StatusText = res.GetValueOrDefault("statusText") as string ?? "",
            Text = res.GetValueOrDefault("body") as string,
            Url = res.GetValueOrDefault("url") as string,
            Empty = !Response.HasBody(res),
        };
        if (snap.Text == null && (snap.Empty || res.GetValueOrDefault("json") is not Func<object?>))
        {
            SdkUtility.Release(res);
        }
        if (res.GetValueOrDefault("headers") is Dictionary<string, object?> headers)
        {
            foreach (var kv in headers)
            {
                snap.Headers[kv.Key.ToLowerInvariant()] = kv.Value;
            }
        }
        return snap;
    }

    // The body of this answer, once the snapshot has it too. It keeps the text
    // where reading it gives what the answer's json gave, else a copy of those
    // values.
    private static object? Keep(CacheSnapshot snap, object? given)
    {
        if (snap.Text != null)
        {
            var data = Body(snap);
            if (Same(data, given))
            {
                return data;
            }
        }
        snap.Valued = true;
        snap.Data = Helpers.Copy(given);
        return Body(snap);
    }

    // A body of one answer's own.
    private static object? Body(CacheSnapshot snap)
    {
        if (snap.Valued)
        {
            return Helpers.Copy(snap.Data);
        }
        try
        {
            return SdkUtility.ReadJson(snap.Text ?? "");
        }
        catch (Exception)
        {
            return null;
        }
    }

    // Whether two bodies are the same in kind, in value and in order. What the
    // reader never makes is not the same.
    private static bool Same(object? a, object? b)
    {
        if (a == null || b == null)
        {
            return a == null && b == null;
        }
        if (a.GetType() != b.GetType())
        {
            return false;
        }
        switch (a)
        {
            case Dictionary<string, object?> map:
                var other = (Dictionary<string, object?>)b;
                return map.Comparer == other.Comparer && map.Keys.SequenceEqual(other.Keys) &&
                    map.Values.Zip(other.Values).All(p => Same(p.First, p.Second));
            case List<object?> list:
                var items = (List<object?>)b;
                return list.Count == items.Count && list.Zip(items).All(p => Same(p.First, p.Second));
            case double number:
                return BitConverter.DoubleToInt64Bits(number) == BitConverter.DoubleToInt64Bits((double)b);
            default:
                return a is string or long or bool && a.Equals(b);
        }
    }

    private static long SizeOf(CacheSnapshot snap)
    {
        long size = snap.Text?.Length ?? 0;
        return snap.Valued ? size + StructUtils.Jsonify(snap.Data, 0).Length : size;
    }

    // Replay builds a fresh transport-shaped response. Its body is the text the
    // transport read, or bytes when it read none, so a replay offers no text the
    // original did not.
    private static Dictionary<string, object?> Replay(CacheSnapshot snap, object? data)
    {
        var headers = new Dictionary<string, object?>(snap.Headers);
        var replayed = new Dictionary<string, object?>
        {
            ["status"] = snap.Status,
            ["statusText"] = snap.StatusText,
            ["body"] = snap.Empty ? null : (object?)snap.Text ?? SdkUtility.StandIn,
            ["json"] = (Func<object?>)(() => data),
            ["headers"] = headers,
        };
        // Where the answer came from, which the cost feature checks before it reads a price.
        if (null != snap.Url)
        {
            replayed["url"] = snap.Url;
        }
        return replayed;
    }
}
