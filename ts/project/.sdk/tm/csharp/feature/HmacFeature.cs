// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.

using System.Collections;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class HmacFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    // Public, so a suite can sign as another format.
    public Dictionary<string, object?>? Format;

    // Activity tracking (mirrors the ts client._hmac record).
    public int Signed;
    public int Refused;

    private static readonly Regex Hex = new("^(?:[0-9a-fA-F]{2})+\\z", RegexOptions.Compiled);

    public HmacFeature()
    {
        Version = "0.0.1";
        Name = "hmac";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        Active = FoptBool(options, "active", false);

        if (!Active)
        {
            return;
        }

        Format = SigningFormat(ctx);
        if (null == Format)
        {
            return;
        }

        // The signature's header is masked by its name, as a credential header is.
        var header = Str(Format, "header");
        var cfg = ctx.CleanCfg;
        if (null != cfg && !ctx.Utility!.CleanSecret(ctx, header, ""))
        {
            cfg.Keys.Add(header.Replace("-", "").Replace("_", ""));
        }

        var inner = ctx.Utility!.Fetcher;
        ctx.Utility.Fetcher = (ctx2, url, fetchdef) => inner(ctx2, url, Sign(ctx2, url, fetchdef));

        // The base transport asks it to sign each redirect hop it follows itself.
        if (null != _client)
        {
            _client.Signer = Sign;
        }
    }

    private Dictionary<string, object?> Sign(Context ctx, string url, Dictionary<string, object?> fetchdef)
    {
        if (null != SdkUtility.BareOf(ctx, url, fetchdef))
        {
            return fetchdef;
        }
        var format = Format!;
        var testmode = SdkOption.Option(ctx, SdkOption.DERIVED.TestMode) is true;

        var scheme = SigningScheme(ctx);
        // Each read as the secrets feature resolved it, where it is on.
        var secret = SdkOption.HeldOption(ctx, SdkOption.SlotId(scheme, "secret")) as string ?? "";
        var id = SdkOption.HeldOption(ctx, SdkOption.SlotId(scheme, "id")) as string ?? "";
        if (!Filled(id) || !Filled(secret))
        {
            if (testmode)
            {
                return fetchdef;
            }
            throw Refuse(ctx, "hmac_credential", "the hmac scheme signs with the " + SlotPath(scheme, "id") +
                " and " + SlotPath(scheme, "secret") + " options, and " +
                SlotPath(scheme, Filled(id) ? "secret" : "id") + " is not set");
        }

        var key = KeyBytes(secret, Str(format, "decode")) ??
            throw Refuse(ctx, "hmac_secret",
                "the " + SlotPath(scheme, "secret") + " option is not " + Str(format, "decode"));

        var signParts = Parts(format, "sign");
        var valueParts = Parts(format, "value");
        var hashed = signParts.Contains("bodyhash") || valueParts.Contains("bodyhash");
        var body = hashed ? BodyBytes(ctx, fetchdef) : Array.Empty<byte>();
        if (body is string kind)
        {
            throw Refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a " +
                kind + " body cannot be hashed without buffering it");
        }

        if (signParts.Contains("contenttype") || valueParts.Contains("contenttype"))
        {
            fetchdef = WithBodyType(fetchdef);
        }

        var seam = testmode ? new Dictionary<string, object?>
        {
            ["now"] = SdkOption.Option(ctx, SdkOption.OPTION["system.now"]),
            ["nonce"] = SdkOption.Option(ctx, SdkOption.OPTION["system.nonce"]),
        } : null;
        var nonce = StructUtils.GetProp(format, "nonce");
        var bodyFormat = StructUtils.GetProp(format, "body");
        // The path and the query as the transport sends them.
        var at = SdkUtility.ReadUrl(null, url) ?? new Uri(new Uri("file:///"), url);
        var path = at.IsAbsoluteUri ? at.AbsolutePath : url;
        var query = at.Query.TrimStart('?');
        var seamNow = StructUtils.GetProp(seam, "now");
        var values = new Dictionary<string, string>
        {
            ["method"] = (StructUtils.GetProp(fetchdef, "method") as string ?? "GET").ToUpperInvariant(),
            ["path"] = path + ("path+query" == Str(format, "path") && "" != query ? "?" + query : ""),
            ["query"] = query,
            ["host"] = at.IsDefaultPort || "file" == at.Scheme ? at.Host : at.Host + ":" + at.Port,
            ["contenttype"] = HeaderValue(StructUtils.GetProp(fetchdef, "headers"), "content-type"),
            ["nonce"] = StructUtils.GetProp(seam, "nonce") as string ??
                Encode(RandomNumberGenerator.GetBytes(Convert.ToInt32(StructUtils.GetProp(nonce, "bytes"))),
                    Str(nonce, "output")),
            ["timestamp"] = Stamp(seamNow is IConvertible && seamNow is not string && seamNow is not bool
                ? (long)(Convert.ToDouble(seamNow) * 1000)
                : DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Str(format, "time")),
            ["bodyhash"] = hashed ? Encode(Digest(Str(bodyFormat, "digest"), (byte[])body),
                Str(bodyFormat, "output")) : "",
            ["id"] = id,
        };
        values["signature"] = Encode(Hmac(Str(format, "digest"), key,
            Encoding.UTF8.GetBytes(Fill(signParts, values))), Str(format, "output"));

        Interlocked.Increment(ref Signed);
        var output = new Dictionary<string, object?>(fetchdef)
        {
            ["headers"] = WithHeader(StructUtils.GetProp(fetchdef, "headers"), Str(format, "header"),
                Fill(valueParts, values)),
        };
        return output;
    }

    private ProjectNameError Refuse(Context ctx, string code, string why)
    {
        Interlocked.Increment(ref Refused);
        return ctx.MakeError(code, why);
    }

    // The chosen set's signing scheme; none where the client authenticates some other way.
    private static Dictionary<string, object?>? SigningScheme(Context ctx) =>
        SdkOption.SetSchemes(SdkOption.AuthSet(ctx)).FirstOrDefault(s => "hmac".Equals(StructUtils.GetProp(s, "kind")));

    public static Dictionary<string, object?>? SigningFormat(Context ctx) =>
        StructUtils.GetProp(SigningScheme(ctx), "hmac") as Dictionary<string, object?>;

    // Where a caller sets the option a slot of the scheme reads.
    private static string SlotPath(Dictionary<string, object?>? scheme, string slot) =>
        SdkOption.Path(SdkOption.SlotId(scheme, slot) ?? slot);

    private static bool Filled(object? value) => value is string s && "" != s;

    private static string Str(object? map, string key) => StructUtils.GetProp(map, key)?.ToString() ?? "";

    private static List<string> Parts(object? map, string key) =>
        (StructUtils.GetProp(map, key) as IList)?.Cast<object?>().Select(p => p?.ToString() ?? "").ToList()
        ?? new List<string>();

    // The bytes the transport sends, or the kind of a body it would have to buffer.
    public static object BodyBytes(Context ctx, Dictionary<string, object?> fetchdef)
    {
        var body = StructUtils.GetProp(fetchdef, "body");
        if (body is Stream || ctx.Spec?.Body is Stream)
        {
            return "stream";
        }
        if ("multipart".Equals(StructUtils.GetPath(ctx.Point, StructUtils.Jt("body", "kind"))) ||
            HeaderValue(StructUtils.GetProp(fetchdef, "headers"), "content-type")
                .StartsWith("multipart/", StringComparison.OrdinalIgnoreCase))
        {
            return "multipart";
        }
        return body switch
        {
            null => Array.Empty<byte>(),
            byte[] bytes => bytes,
            _ => Encoding.UTF8.GetBytes(Convert.ToString(body, System.Globalization.CultureInfo.InvariantCulture) ?? ""),
        };
    }

    public static byte[]? KeyBytes(string secret, string decode)
    {
        if ("hex" == decode)
        {
            return Hex.IsMatch(secret) ? Convert.FromHexString(secret) : null;
        }
        if ("base64" == decode)
        {
            try
            {
                return Convert.FromBase64String(secret);
            }
            catch (FormatException)
            {
                return null;
            }
        }
        return Encoding.UTF8.GetBytes(secret);
    }

    public static string Fill(List<string> parts, Dictionary<string, string> values) =>
        string.Concat(parts.Select((part, i) => 0 == i % 2 ? part : values.GetValueOrDefault(part, "")));

    public static string Encode(byte[] bytes, string output)
    {
        if ("hex" == output)
        {
            return Convert.ToHexString(bytes).ToLowerInvariant();
        }
        var b64 = Convert.ToBase64String(bytes);
        return "base64url" == output ? b64.Replace('+', '-').Replace('/', '_').TrimEnd('=') : b64;
    }

    public static string Stamp(long ms, string time) => time switch
    {
        "unixms" => ms.ToString(),
        "iso" => DateTimeOffset.FromUnixTimeMilliseconds(ms).UtcDateTime
            .ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", System.Globalization.CultureInfo.InvariantCulture),
        _ => Math.Floor(ms / 1000.0).ToString(System.Globalization.CultureInfo.InvariantCulture),
    };

    public static byte[] Digest(string name, byte[] data) =>
        "sha512" == name ? SHA512.HashData(data) : SHA256.HashData(data);

    public static byte[] Hmac(string name, byte[] key, byte[] data) =>
        "sha512" == name ? HMACSHA512.HashData(key, data) : HMACSHA256.HashData(key, data);

    // The type the base transport gives a body sent without one: a string goes
    // as StringContent typed application/json in UTF-8; bytes and a stream untyped.
    private static Dictionary<string, object?> WithBodyType(Dictionary<string, object?> fetchdef)
    {
        if (StructUtils.GetProp(fetchdef, "body") is not string body || "" == body ||
            "" != HeaderValue(StructUtils.GetProp(fetchdef, "headers"), "content-type"))
        {
            return fetchdef;
        }
        return new Dictionary<string, object?>(fetchdef)
        {
            ["headers"] = WithHeader(StructUtils.GetProp(fetchdef, "headers"), "content-type",
                "application/json; charset=utf-8"),
        };
    }

    private static string HeaderValue(object? headers, string name)
    {
        if (headers is IDictionary map)
        {
            foreach (DictionaryEntry e in map)
            {
                if (name == e.Key.ToString()?.ToLowerInvariant())
                {
                    return Convert.ToString(e.Value, System.Globalization.CultureInfo.InvariantCulture) ?? "";
                }
            }
        }
        return "";
    }

    // A copy, so the signature never lands in the spec a later attempt starts from.
    private static Dictionary<string, object?> WithHeader(object? headers, string name, string value)
    {
        var output = new Dictionary<string, object?>();
        if (headers is IDictionary map)
        {
            foreach (DictionaryEntry e in map)
            {
                var k = e.Key.ToString() ?? "";
                if (name != k.ToLowerInvariant())
                {
                    output[k] = e.Value;
                }
            }
        }
        output[name] = value;
        return output;
    }
}
