// ProjectName SDK utility: media.

using System.Text;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.
public static partial class SdkUtility
{
    // The data key holding a raw request body. Like `$action`, it can never
    // be a declared argument name.
    internal const string RawBody = "$body";

    internal static bool IsJsonMedia(object? media)
    {
        var m = (media as string ?? "").Split(';', 2)[0].Trim().ToLowerInvariant();
        return m == "application/json" || m == "text/json" || m.EndsWith("+json", StringComparison.Ordinal);
    }

    // The json of an answer whose text its transport has read already.
    internal sealed class TextJson
    {
        private readonly string _text;
        private readonly object? _value;
        private volatile bool _taken;

        private TextJson(string text, object? value)
        {
            _text = text;
            _value = value;
        }

        private object? Take()
        {
            _taken = true;
            return _value;
        }

        internal static Func<object?> Of(string text, object? value) => new TextJson(text, value).Take;

        // Whether a reading of the answer's text would give what its json is to
        // give. One who took that value may have changed it, so not once it is taken.
        internal static bool Unread(Dictionary<string, object?> answer)
        {
            return answer.GetValueOrDefault("json") is Func<object?> { Target: TextJson json } && !json._taken &&
                json._text == answer.GetValueOrDefault("body") as string;
        }
    }

    // A server's event stream: text, and no record. A 204 or a 304 has no body.
    internal static bool IsEventStream(int status, object? headers)
    {
        return status < 400 && 204 != status && 304 != status &&
            "text/event-stream" == Essence(Response.HeaderValue(headers, "content-type"));
    }

    // Every response type a point declares, in model order.
    internal static List<string> DeclaredMedia(object? point)
    {
        var res = StructUtils.GetProp(point, "response");
        var types = new List<string>();
        if (StructUtils.GetProp(res, "media") is string media && "" != media)
        {
            types.Add(media);
        }
        if (StructUtils.GetProp(res, "alternatives") is List<object?> alts)
        {
            foreach (var alt in alts)
            {
                if (StructUtils.GetProp(alt, "media") is string m && "" != m)
                {
                    types.Add(m);
                }
            }
        }
        return types;
    }

    // The declared type a call names with ctrl.accept, in its declared spelling.
    internal static string? ChosenMedia(object? point, string accept)
    {
        var want = accept.Trim().ToLowerInvariant();
        return DeclaredMedia(point).FirstOrDefault(media => want == media.ToLowerInvariant());
    }

    // The declared JSON type alone, else every declared type in the model's
    // order; null when no success response declares a body.
    internal static string? AcceptOf(object? point)
    {
        var res = StructUtils.GetProp(point, "response");
        if (StructUtils.GetProp(res, "media") is not string media || media == "")
        {
            return null;
        }
        if ("json".Equals(StructUtils.GetProp(res, "kind")))
        {
            return media;
        }
        var types = new List<string> { media };
        if (StructUtils.GetProp(res, "alternatives") is List<object?> alts)
        {
            foreach (var alt in alts)
            {
                if (StructUtils.GetProp(alt, "media") is string m && m != "")
                {
                    types.Add(m);
                }
            }
        }
        return string.Join(", ", types);
    }

    internal static bool IsRawRequest(object? point)
    {
        return "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(point, "body"), "kind"));
    }

    internal static bool IsJsonRequest(object? point)
    {
        return "json".Equals(StructUtils.GetProp(StructUtils.GetProp(point, "body"), "kind"));
    }

    // Bytes, a stream and a text go as given, but a text on a point that
    // declares a JSON body is JSON, as every other value is. Where it declares
    // none, a body JSON has no form for is the transport's to send, but not a
    // file source.
    internal static object RequestBody(object? point, object body)
    {
        var json = IsJsonRequest(point);
        if (body is byte[] or Stream || !json && body is IEnumerable<byte>)
        {
            return body;
        }
        if (body is string or StringBuilder && !json)
        {
            return body.ToString()!;
        }
        var value = Plain(body);
        return json || HasForm(value) || value is BinarySourceBase ? JsonBody(value) : value!;
    }

    private static bool HasHeader(Dictionary<string, object?> headers, string name)
    {
        return headers.Keys.Any(k => k.ToLowerInvariant() == name);
    }

    // A caller's accept wins. A declared request type replaces each JSON
    // content-type, the SDK default, and leaves any other the caller set.
    internal static Dictionary<string, object?> MediaHeaders(object? point,
        Dictionary<string, object?> headers)
    {
        var accept = AcceptOf(point);
        if (accept != null && !HasHeader(headers, "accept"))
        {
            headers["accept"] = accept;
        }

        var body = StructUtils.GetProp(point, "body");
        var kind = StructUtils.GetProp(body, "kind");
        if (("raw".Equals(kind) || "json".Equals(kind)) &&
            StructUtils.GetProp(body, "media") is string media && media != "")
        {
            foreach (var k in new List<string>(headers.Keys))
            {
                if (k.ToLowerInvariant() == "content-type" && IsJsonMedia(headers[k]))
                {
                    headers.Remove(k);
                }
            }
            if (!HasHeader(headers, "content-type"))
            {
                headers["content-type"] = media;
            }
        }

        return headers;
    }

    // Bytes, a Stream, a source or a string, sent as they are. A caller's bare
    // Stream, or enumerable of byte arrays, can be read once, so it is read
    // here, within maxBuffer, before the first attempt, and a retry sends the
    // same bytes again. A source's stream is never buffered.
    internal static object? RawBodyOf(Context ctx, Dictionary<string, object?>? sources)
    {
        var body = sources != null && sources.TryGetValue(RawBody, out var found) ? found : null;
        if (body is BinarySource source)
        {
            return source.Data;
        }
        if (body is BinarySourceBase streamed)
        {
            return new BodyPlan(new List<object> { streamed }, streamed.Type);
        }
        if (body is Stream || body is IEnumerable<byte[]>)
        {
            var max = MaxBuffer(ctx);
            return ReadWithin(body, max) ?? throw ctx.MakeError("binary_too_large",
                "A stream given as the body is read into memory before it is sent, and this one " +
                "is longer than " + SdkOption.Path("limit.buffer") + " (" + max + " bytes): " +
                "send it as BinarySource.Stream(...), " +
                "which the binary feature streams.");
        }
        return body;
    }

    private const long RawMaxBuffer = 16777216;

    // The bound on a body held in memory: the client's limit.buffer option, else the schema's.
    internal static long MaxBuffer(Context ctx)
    {
        var fallback = NumericOption(SdkOption.Walk(SdkSchema.Optspec, SdkOption.Path("limit.buffer")), RawMaxBuffer);
        return NumericOption(SdkOption.Option(ctx, SdkOption.OPTION["limit.buffer"]), fallback);
    }

    // The whole of a bare stream, or null once past `max` bytes, read no further.
    private static byte[]? ReadWithin(object body, long max)
    {
        using var buffer = new MemoryStream();
        if (body is Stream stream)
        {
            var chunk = new byte[65536];
            try
            {
                int n;
                while (0 < (n = stream.Read(chunk, 0, chunk.Length)))
                {
                    if (max < buffer.Length + n)
                    {
                        return null;
                    }
                    buffer.Write(chunk, 0, n);
                }
            }
            finally
            {
                stream.Dispose();
            }
            return buffer.ToArray();
        }
        using var parts = ((IEnumerable<byte[]>)body).GetEnumerator();
        while (parts.MoveNext())
        {
            if (max < buffer.Length + parts.Current.Length)
            {
                return null;
            }
            buffer.Write(parts.Current, 0, parts.Current.Length);
        }
        return buffer.ToArray();
    }
}
