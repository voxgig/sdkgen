// ProjectName SDK utility: transfer - what a file transfer is held to on the
// wire: the hop rule for a redirect, connect and idle limits instead of a
// deadline, a retry that never replays a spent stream, and the bytes it moved.

using System.Runtime.CompilerServices;
using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal const int TransferConnect = 10000;
    internal const int TransferIdle = 30000;

    private static readonly string[] Loopback = { "127.0.0.1", "[::1]", "::1", "localhost" };

    // The shortest texts, in a URL's query and in what a link states for itself,
    // that are taken for a secret by their length. A number never is.
    private const int SecretLength = 16;
    private const int StatedLength = 8;
    private static readonly Regex PlainNumber = new("^[0-9]+([.][0-9]+)?\\z", RegexOptions.CultureInvariant);

    private static readonly Regex MediaTypeStart = new(
        "^(application|audio|font|image|message|model|multipart|text|video)/", RegexOptions.CultureInvariant);

    private static readonly string[] Idempotent = { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" };

    private static readonly int[] NullBodyStatus = { 101, 103, 204, 205, 304 };

    private static readonly ConditionalWeakTable<Dictionary<string, object?>, TransferWatch> Timed = new();

    // The body that a mock answers beside a record: neither a text nor a file.
    internal static readonly byte[] StandIn = System.Text.Encoding.UTF8.GetBytes("not-used");

    // The transfer record a request carries: the fetch definition's mark, else
    // the call's own. A call by a link also sends the request that asks for the
    // link, which carries none: its record is the leg's, while one is on its way.
    internal static Dictionary<string, object?>? TransferOf(Context? ctx,
        Dictionary<string, object?>? fetchdef = null)
    {
        if (fetchdef?.GetValueOrDefault("transfer") is Dictionary<string, object?> mark)
        {
            return mark;
        }
        var own = CallTransfer(ctx);
        return "link".Equals(own?.GetValueOrDefault("via")) && own!.GetValueOrDefault("leg") is not true
            ? null : own;
    }

    internal static Dictionary<string, object?>? CallTransfer(Context? ctx)
    {
        return ctx?.Transfer ?? ctx?.Ctrl?.Transfer;
    }

    private static object? BinaryOption(Context? ctx, string name)
    {
        return SdkOption.FeatureOptions(ctx, "binary").GetValueOrDefault(name);
    }

    // A timer holds no more than int milliseconds.
    private static int Limit(object? value, int fallback)
    {
        var n = NumericOption(value, fallback);
        return n <= int.MaxValue ? (int)n : fallback;
    }

    // Zero switches a limit off.
    internal static (int Connect, int Idle) TransferLimits(Context? ctx)
    {
        return (Limit(BinaryOption(ctx, "connect"), TransferConnect),
            Limit(BinaryOption(ctx, "idle"), TransferIdle));
    }

    internal static List<string> TransferHosts(Context? ctx)
    {
        var hosts = new List<string>();
        if (BinaryOption(ctx, "hosts") is IEnumerable<object?> given)
        {
            foreach (var host in given)
            {
                if (host is string name && name.Trim() != "")
                {
                    hosts.Add(name.Trim().ToLowerInvariant());
                }
            }
        }
        return hosts;
    }

    internal static bool IsUpload(Dictionary<string, object?>? transfer, Dictionary<string, object?>? fetchdef)
    {
        return "write".Equals(transfer?.GetValueOrDefault("direction")) ||
            fetchdef?.GetValueOrDefault("body") != null;
    }

    // The largest whole number every target holds exactly: no length, offset
    // or range past it is taken.
    internal const long MaxSafeInteger = 9007199254740991L;

    private static readonly Regex DigitsOnly = new("^[0-9]+$");

    private static readonly Regex ContentRangeForm = new("^bytes ([0-9]+)-([0-9]+)/([0-9]+|\\*)$");

    // A whole number within MaxSafeInteger, at least min; anything else, a
    // string included, takes the default and never "no limit".
    internal static long NumericOption(object? value, long fallback, long min = 0)
    {
        long n;
        switch (value)
        {
            case int i:
                n = i;
                break;
            case long l:
                n = l;
                break;
            case short s:
                n = s;
                break;
            case double d when double.IsFinite(d) && d == Math.Truncate(d) && Math.Abs(d) <= MaxSafeInteger:
                n = (long)d;
                break;
            case float f when float.IsFinite(f) && f == MathF.Truncate(f) && Math.Abs(f) <= MaxSafeInteger:
                n = (long)f;
                break;
            case decimal m when m == decimal.Truncate(m) && Math.Abs(m) <= MaxSafeInteger:
                n = (long)m;
                break;
            default:
                return fallback;
        }
        return n < min || MaxSafeInteger < n ? fallback : n;
    }

    // A numeric header, digits only: Value null where it is absent or not all
    // digits; Fits false where it is digits past MaxSafeInteger.
    internal static (long? Value, bool Fits) HeaderInteger(object? headers, string name)
    {
        var text = Response.HeaderValue(headers, name).Trim();
        if (!DigitsOnly.IsMatch(text))
        {
            return (null, true);
        }
        return long.TryParse(text, System.Globalization.NumberStyles.None,
            System.Globalization.CultureInfo.InvariantCulture, out var n) && n <= MaxSafeInteger
            ? (n, true) : (null, false);
    }

    internal sealed record ContentRangeOf(long First, long Last, long? Total);

    // `bytes <first>-<last>/<total or *>`, digits only and within a safe
    // integer, first <= last < total; null for anything else.
    internal static ContentRangeOf? ContentRange(string header)
    {
        var m = ContentRangeForm.Match(header.Trim());
        if (!m.Success)
        {
            return null;
        }
        static long? Safe(string text) =>
            long.TryParse(text, System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out var n) && n <= MaxSafeInteger ? n : null;
        var first = Safe(m.Groups[1].Value);
        var last = Safe(m.Groups[2].Value);
        if (first == null || last == null || last < first)
        {
            return null;
        }
        if ("*" == m.Groups[3].Value)
        {
            return new ContentRangeOf(first.Value, last.Value, null);
        }
        var total = Safe(m.Groups[3].Value);
        return total == null || total <= last ? null : new ContentRangeOf(first.Value, last.Value, total);
    }

    // A 206's range is the one asked for: { start, length } from its start to
    // its end, or the file's end; { last } the file's last bytes, all of them.
    internal static bool RangeAnswered(Dictionary<string, object?>? asked, ContentRangeOf? answered)
    {
        if (asked == null || answered == null)
        {
            return false;
        }
        if (asked.GetValueOrDefault("last") is { } lastv)
        {
            var last = Convert.ToInt64(lastv);
            return answered.Total is long total && answered.Last == total - 1 &&
                answered.First == Math.Max(0, total - last);
        }
        var start = Convert.ToInt64(asked["start"]);
        var end = start + Convert.ToInt64(asked["length"]) - 1;
        if (answered.Total is long whole && whole - 1 < end)
        {
            end = whole - 1;
        }
        return answered.First == start && answered.Last == end;
    }

    // A failure while a body was read, as the SDK's own: one it already coded
    // stands; anything else is a truncated transfer, the cause kept unseen.
    internal static ProjectNameError BodyFailure(Context ctx, Exception err, long count, long? total)
    {
        if (err is ProjectNameError coded && (coded.Code.StartsWith("binary_", StringComparison.Ordinal) ||
            "timeout" == coded.Code || "request_aborted" == coded.Code))
        {
            return coded;
        }
        var failed = ctx.MakeError("binary_truncated", "The transfer stopped after " + count +
            (total == null ? "" : " of " + total) + " bytes.");
        failed.Cause = err;
        return failed;
    }

    internal static string Essence(string? type)
    {
        return (type ?? "").Split(';')[0].Trim().ToLowerInvariant();
    }

    // The codings an answer lists, "" where it lists none but identity.
    internal static string ContentCoding(object? headers)
    {
        return string.Join(", ", Response.HeaderValue(headers, "content-encoding").Split(',')
            .Select(coding => coding.Trim().ToLowerInvariant())
            .Where(coding => "" != coding && "identity" != coding));
    }

    // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
    internal static bool DeclaredType(object? point, string answered)
    {
        var res = StructUtils.GetProp(point, "response");
        var declared = new List<string> { Essence(StructUtils.GetProp(res, "media") as string) };
        if (StructUtils.GetProp(res, "alternatives") is List<object?> alts)
        {
            declared.AddRange(alts.Select(alt => Essence(StructUtils.GetProp(alt, "media") as string)));
        }
        return "" != answered && declared.Where(m => "" != m).Any(media => media == answered ||
            "*/*" == media || (media.EndsWith("/*", StringComparison.Ordinal) && answered.StartsWith(media.Substring(0, media.Length - 1), StringComparison.Ordinal)));
    }

    // What a file answer must be before a byte of it is taken: uncoded where
    // identity holds, and of a type the operation, or its link, declares. A link
    // that takes any type takes a file whose server states none. Its essence.
    internal static string AnsweredFile(Context ctx, object? headers, bool identity, string? linked = null)
    {
        var coding = ContentCoding(headers);
        if ("" != coding && identity)
        {
            throw ctx.MakeError("binary_type_unexpected", "The server answered a file compressed (" +
                "content-encoding " + coding + "), which a file transfer never decodes.");
        }
        var type = Essence(Response.HeaderValue(headers, "content-type"));
        var point = null == linked ? ctx.Point : new Dictionary<string, object?>
        {
            ["response"] = new Dictionary<string, object?> { ["media"] = linked },
        };
        if ("*/*" != linked && !DeclaredType(point, type))
        {
            throw ctx.MakeError("binary_type_unexpected", "The server answered " +
                ("" == type ? "no media type" : type) + " where the " + (null == linked ? "operation" : "link") +
                " declares " +
                Essence(StructUtils.GetProp(StructUtils.GetProp(point, "response"), "media") as string) + ".");
        }
        return type;
    }

    // A body's count against its declared length: past it as it arrives,
    // short of it at the end.
    internal static ProjectNameError? LengthFailure(Context ctx, long count, long? length, bool ended)
    {
        if (length == null)
        {
            return null;
        }
        if (length < count)
        {
            return ctx.MakeError("binary_truncated", "The server sent more than the " + length +
                " bytes it declared.");
        }
        return ended && count != length
            ? ctx.MakeError("binary_truncated", "The server sent " + count + " of the " + length +
                " bytes it declared.")
            : null;
    }

    // The longest prefix of text within max bytes of UTF-8, never inside a character.
    internal static string CutUtf8(string text, int max)
    {
        var out_ = new System.Text.StringBuilder();
        var size = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            size += rune.Utf8SequenceLength;
            if (max < size)
            {
                break;
            }
            out_.Append(rune.ToString());
        }
        return out_.ToString();
    }

    private static readonly Dictionary<int, string> Errnos = new()
    {
        [1] = "EPERM", [2] = "ENOENT", [5] = "EIO", [6] = "ENXIO", [13] = "EACCES", [16] = "EBUSY",
        [17] = "EEXIST", [18] = "EXDEV", [20] = "ENOTDIR", [21] = "EISDIR", [22] = "EINVAL",
        [24] = "EMFILE", [28] = "ENOSPC", [30] = "EROFS", [31] = "EMLINK",
    };

    // An errno by its name; ENAMETOOLONG and ELOOP differ between Linux and the BSDs.
    internal static string ErrnoName(int errno)
    {
        if (Errnos.TryGetValue(errno, out var name))
        {
            return name;
        }
        var linux = OperatingSystem.IsLinux();
        return errno == (linux ? 36 : 63) ? "ENAMETOOLONG" : errno == (linux ? 40 : 62) ? "ELOOP" : "E" + errno;
    }

    // A platform error named by its errno, else by its kind: never by its
    // text, which holds the path.
    internal static string ErrorName(Exception? err)
    {
        return err switch
        {
            null => "Error",
            FileNotFoundException or DirectoryNotFoundException => "ENOENT",
            PathTooLongException => "ENAMETOOLONG",
            UnauthorizedAccessException => "EACCES",
            IOException io when 0 < io.HResult && io.HResult < 256 => ErrnoName(io.HResult),
            _ => err.GetType().Name,
        };
    }

    // An error answer to a file point is read this far for its message.
    internal const int ErrorBodyMax = 65536;

    internal static bool IsBinaryPoint(Context? ctx)
    {
        var response = StructUtils.GetProp(ctx?.Point, "response");
        return "raw".Equals(StructUtils.GetProp(response, "kind")) && StructUtils.GetProp(response, "binary") is true;
    }

    // The bytes a transfer moved, for a record of it; never the bytes
    // themselves. A stream() hands the body over and counts nothing.
    internal static (string Slot, string Direction, string? Via, long? Bytes, bool Streamed)? TransferMoved(
        Context ctx)
    {
        var transfer = CallTransfer(ctx);
        if (transfer == null)
        {
            return null;
        }
        var slot = transfer.GetValueOrDefault("slot") as string ?? "";
        var direction = transfer.GetValueOrDefault("direction") as string ?? "";
        var via = transfer.GetValueOrDefault("via") as string;
        if (transfer.GetValueOrDefault("streamed") is true)
        {
            return (slot, direction, via, null, true);
        }
        long bytes;
        var count = transfer.GetValueOrDefault("count");
        if (count is long or int)
        {
            bytes = Convert.ToInt64(count);
        }
        else
        {
            var body = "read" == direction ? transfer.GetValueOrDefault("bytes") : ctx.Spec?.Body;
            bytes = body switch
            {
                string text => System.Text.Encoding.UTF8.GetByteCount(text),
                byte[] data => data.LongLength,
                ReadOnlyMemory<byte> data => data.Length,
                _ => 0,
            };
        }
        return (slot, direction, via, bytes, false);
    }

    // What a capability URL holds that is a secret: the whole of it, its query,
    // and each value there that may be one. Where System.Uri rewrote its text, as
    // it does a `%7E`, the text that came counts as well, and the other way about.
    internal static List<string> CapabilityForms(Context ctx, Uri url)
    {
        static string Said(string text) => Uri.UnescapeDataString(text.Replace('+', ' '));

        var forms = new List<string>();
        foreach (var form in new[] { url, new Uri(url.AbsoluteUri) })
        {
            var came = form.OriginalString;
            forms.AddRange(new[] { form.AbsoluteUri, form.Authority + form.AbsolutePath + form.Query, came });
            if (form.Query.Length > 1)
            {
                forms.Add(form.Query.Substring(1));
                forms.Add(came.Split('#')[0].Split('?', 2)[^1]);
            }
        }
        foreach (var pair in url.Query.TrimStart('?').Split('&'))
        {
            var field = pair.Split('=', 2);
            var value = field.Length < 2 ? "" : Said(field[1]);
            if (SecretValue(ctx, Said(field[0]), value, SecretLength))
            {
                forms.Add(value);
            }
        }
        return forms.Distinct().ToList();
    }

    // A capability URL on another origin is a secret of this call from the
    // moment it is seen.
    internal static void RegisterCapability(Context? ctx, Uri url)
    {
        if (ctx?.Utility?.CleanAddCall is not { } add)
        {
            return;
        }
        CapabilityForms(ctx, url).ForEach(form => add(ctx, form));
    }

    // What a link states as a header or a form field is a secret of its call too,
    // but for a media type, a short word, or a number whose name does not say so.
    internal static void RegisterStated(Context? ctx, Dictionary<string, object?>? stated)
    {
        if (ctx?.Utility?.CleanAddCall is not { } add || stated == null)
        {
            return;
        }
        foreach (var (name, given) in stated)
        {
            var value = HeaderText(name, given);
            var held = value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Where(part =>
                SecretValue(ctx, name, part, PlainNumber.IsMatch(part) ? int.MaxValue : StatedLength)).ToList();
            if (0 < held.Count)
            {
                held.Insert(0, value);
                held.ForEach(form => add(ctx, form));
            }
        }
    }

    // By its name, or as text too long for a word. A signed URL states plain
    // values too, such as `host` and `3600`, which a mask would hide wherever
    // they occur.
    private static bool SecretValue(Context ctx, string name, string value, int length)
    {
        return ctx.Utility!.CleanSecret(ctx, name, "") || (length <= value.Length &&
            !value.Any(char.IsWhiteSpace) && !MediaTypeStart.IsMatch(value));
    }

    // A Location an answer gives on another origin than the request's names a
    // resource there, such as an upload session: a capability from the moment
    // the answer arrives.
    internal static void RegisterLocation(Context? ctx, string requested, object? headers)
    {
        var location = Response.HeaderValue(headers, "location");
        if ("" != location && ReadUrl(null, requested) is { } from && ReadUrl(from, location) is { } to &&
            !SameOrigin(from, to))
        {
            RegisterCapability(ctx, to);
        }
    }

    private static bool IsLoopback(Uri url)
    {
        return Loopback.Contains(HostOf(url));
    }

    internal static bool HostListed(Context? ctx, Uri url)
    {
        var hosts = TransferHosts(ctx);
        var host = HostOf(url);
        return hosts.Contains(host) || (!url.IsDefaultPort && hosts.Contains(host + ":" + url.Port));
    }

    private static string? SchemeRefusal(Uri? from, Uri to)
    {
        if (to.Scheme != Uri.UriSchemeHttp && to.Scheme != Uri.UriSchemeHttps)
        {
            return "it leaves http and https";
        }
        return from?.Scheme == Uri.UriSchemeHttps && to.Scheme == Uri.UriSchemeHttp
            ? "it leaves https for http" : null;
    }

    // Why a file transfer may not reach a URL on another origin.
    private static string? HostRefusal(Context? ctx, Uri? from, Uri to)
    {
        var listed = HostListed(ctx, to);
        if (0 < TransferHosts(ctx).Count && !listed)
        {
            return "its host is not one the binary feature's hosts option names";
        }
        return to.Scheme == Uri.UriSchemeHttp && !listed && !(from != null && IsLoopback(from) && IsLoopback(to))
            ? "another origin is reached only over https" : null;
    }

    // Why a file transfer may not take a redirect hop, or null.
    internal static string? HopRefusal(Context? ctx, Dictionary<string, object?>? transfer,
        Dictionary<string, object?>? fetchdef, Uri from, Uri to)
    {
        var scheme = SchemeRefusal(from, to);
        if (scheme != null || SameOrigin(from, to))
        {
            return scheme;
        }
        return IsUpload(transfer, fetchdef) && !HostListed(ctx, to)
            ? "an upload never follows a redirect to another origin" : HostRefusal(ctx, from, to);
    }

    // Why a file transfer may not go to the URL a link states, or null. `from` is
    // the request that answered the link, where its URL can be read. An upload may
    // go to another origin: the API's own answer names it.
    internal static string? LinkRefusal(Context? ctx, Uri? from, Uri to)
    {
        return SchemeRefusal(from, to) ??
            (NamesUser(to) ? "it holds a user name or a password" : null) ??
            (from != null && SameOrigin(from, to) ? null : HostRefusal(ctx, from, to));
    }

    // A match as one text, whatever its keys' order and its numbers' types.
    private static void Sorted(System.Text.StringBuilder out_, object? value)
    {
        switch (value)
        {
            case System.Collections.IDictionary map:
                out_.Append('{');
                foreach (var key in map.Keys.Cast<object>().OrderBy(key => key.ToString(), StringComparer.Ordinal))
                {
                    Sorted(out_, key.ToString());
                    Sorted(out_, map[key]);
                }
                out_.Append('}');
                break;
            case string text:
                out_.Append(System.Text.Json.JsonSerializer.Serialize(text)).Append(',');
                break;
            case System.Collections.IEnumerable list:
                out_.Append('[');
                foreach (var item in list)
                {
                    Sorted(out_, item);
                }
                out_.Append(']');
                break;
            case double or float or decimal:
                out_.Append(Convert.ToDouble(value).ToString("R", System.Globalization.CultureInfo.InvariantCulture))
                    .Append(',');
                break;
            default:
                out_.Append(value == null ? "null"
                    : Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture)).Append(',');
                break;
        }
    }

    // Whether a token's match is the call's. The token that an error carries is a
    // cleaned copy, its match too.
    internal static bool SameMatch(Context ctx, object? held, object? match)
    {
        static string Text(object? value)
        {
            var text = new System.Text.StringBuilder();
            Sorted(text, value ?? new Dictionary<string, object?>());
            return text.ToString();
        }
        var theirs = Text(held);
        return theirs == Text(match) || theirs == Text(ctx.Utility!.Clean(ctx, match));
    }

    internal static ProjectNameError RedirectRefused(Context? ctx, int status, string why)
    {
        var message = "The file transfer was answered by a redirect (" + status +
            ") that it does not follow: " + why + ".";
        return ctx?.MakeError("binary_redirect_refused", message) ??
            new ProjectNameError("binary_redirect_refused", message, null);
    }

    // A method whose request may be sent again with the same effect, or one the
    // idempotency feature keyed.
    internal static bool IsIdempotent(Context? ctx, Dictionary<string, object?>? fetchdef)
    {
        var method = (fetchdef?.GetValueOrDefault("method") as string ?? "GET").ToUpperInvariant();
        if (Idempotent.Contains(method == "" ? "GET" : method))
        {
            return true;
        }
        var name = (SdkOption.FeatureOption(ctx, "idempotency", "header") as string
            is { Length: > 0 } header ? header : "idempotency-key").ToLowerInvariant();
        return fetchdef?.GetValueOrDefault("headers") is Dictionary<string, object?> headers &&
            headers.Keys.Any(key => name == key.ToLowerInvariant());
    }

    // The body for another attempt: a stream only from its reopen, never a
    // stream read twice and never one buffered to make it re-sendable.
    internal static (object? Body, bool Spent) ResendBody(Dictionary<string, object?>? fetchdef)
    {
        var body = fetchdef?.GetValueOrDefault("body");
        if (body is not Stream)
        {
            return (body, false);
        }
        if (fetchdef!.GetValueOrDefault("reopen") is Func<Stream> reopen)
        {
            return (reopen(), false);
        }
        return (null, true);
    }

    // A request that failed and cannot go again, with its failure as the cause.
    internal static ProjectNameError BodySpent(Context ctx, object? res, Exception? err, string again)
    {
        var failed = err != null ? err.Message :
            "status " + ((res as Dictionary<string, object?>)?.GetValueOrDefault("status") ?? 0);
        var spent = ctx.MakeError("binary_source_spent", "The request failed (" + failed +
            ") and is not " + again + ": its body is a stream, which cannot be sent again.");
        spent.Cause = (object?)err ?? res;
        return spent;
    }

    // A request that states no bytes is whole with its headers, so what its
    // body gives is read before they go.
    private static void CheckEmpty(Context ctx, Dictionary<string, object?> fetchdef)
    {
        if (fetchdef.GetValueOrDefault("body") is Stream body &&
            "0".Equals((fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?>)
                ?.GetValueOrDefault("content-length")))
        {
            ReadOut(ctx, body, fetchdef.GetValueOrDefault("signal") is CancellationToken signal
                ? signal : CancellationToken.None);
        }
    }

    // Reads a body that should hold nothing, until the caller's signal is cancelled.
    internal static void ReadOut(Context ctx, Stream body, CancellationToken signal)
    {
        try
        {
            Task.Run(body.ReadByte).WaitAsync(signal).GetAwaiter().GetResult();
        }
        catch (OperationCanceledException) when (signal.IsCancellationRequested)
        {
            throw ctx.MakeError("request_aborted", "request aborted");
        }
    }

    internal static ProjectNameError TransferTimeout(Context? ctx, string kind, int ms)
    {
        var message = "File transfer " + ("connect" == kind
            ? "did not start within its connect timeout"
            : "moved no byte within its idle timeout") + " of " + ms + "ms";
        var err = ctx?.MakeError("timeout", message) ?? new ProjectNameError("timeout", message, null);
        err.Timeout = new Dictionary<string, object?> { ["kind"] = kind, ["ms"] = ms };
        return err;
    }

    // What the SDK's own transport is given to tell as each piece goes of a body in memory.
    internal sealed class TransferClock
    {
        public Action? Moved;
    }

    // The bytes that such a body counts as one piece by.
    private const int Piece = 1 << 16;

    private static long UnseenPieces(object? body)
    {
        var size = body switch
        {
            byte[] bytes => bytes.LongLength,
            string text => System.Text.Encoding.UTF8.GetByteCount(text),
            _ => 0,
        };
        return (size + Piece - 1) / Piece;
    }

    // Runs one exchange of a file transfer under its connect and idle limits:
    // connect until the first byte moves either way (a request body chunk
    // pulled or the response headers read: HttpClient does not show the
    // connection itself), then idle between bytes, the response body
    // included. An expiry cancels the exchange and fails it with `timeout`.
    // HttpClient's own deadline is not used for a transfer. Without a clock
    // nothing tells how far a body held in memory has got, so its answer has the
    // time that its bytes may take.
    internal static object? TimedTransfer(Context ctx, Dictionary<string, object?> fetchdef,
        Func<Context, Dictionary<string, object?>, object?> send, TransferClock? clock = null)
    {
        var (connect, idle) = TransferLimits(ctx);
        var timed = Timed.TryGetValue(fetchdef, out var running);
        if (timed && clock != null)
        {
            running!.ToldBy(clock);
        }
        if (timed || (0 >= connect && 0 >= idle))
        {
            return send(ctx, fetchdef);
        }

        var watch = new TransferWatch(ctx, connect, idle,
            fetchdef.GetValueOrDefault("signal") is CancellationToken caller ? caller : CancellationToken.None);

        var def = new Dictionary<string, object?>(fetchdef)
        {
            ["signal"] = watch.Token,
        };
        if (def.GetValueOrDefault("body") is Stream body)
        {
            def["body"] = new TickingStream(body, watch, false);
        }
        if (fetchdef.GetValueOrDefault("reopen") is Func<Stream> reopen)
        {
            def["reopen"] = (Func<Stream>)(() => new TickingStream(reopen(), watch, false));
        }
        Timed.AddOrUpdate(def, watch);

        // Past a limit the exchange can go on beside its call, so what it writes
        // there is its own until the call takes its answer.
        var own = ctx.Copy();
        lock (ctx.Out)
        {
            own.Out = new Dictionary<string, object?>(ctx.Out, ctx.Out.Comparer);
        }
        own.Links = CleanCallLinks(ctx);

        var unseen = UnseenPieces(def.GetValueOrDefault("body"));
        if (clock != null)
        {
            watch.ToldBy(clock);
        }
        else if (0 < unseen)
        {
            watch.Arm("idle", unseen, connect);
        }
        else
        {
            watch.Arm("connect");
        }
        object? res;
        try
        {
            var task = Task.Run(() => send(own, def));
            Task.WaitAny(task, watch.Lapse);
            if (watch.Expired != null)
            {
                // An answer that lands once the timer has lapsed is let go.
                task.ContinueWith(t => Release(t.Result), TaskContinuationOptions.OnlyOnRanToCompletion);
                watch.Settle();
                throw watch.Expired;
            }
            lock (ctx.Out)
            {
                foreach (var (name, value) in own.Out)
                {
                    ctx.Out[name] = value;
                }
            }
            res = task.GetAwaiter().GetResult();
        }
        catch (Exception) when (watch.Expired != null)
        {
            watch.Settle();
            throw watch.Expired;
        }
        catch
        {
            watch.Settle();
            throw;
        }

        if (res is not Dictionary<string, object?> answer)
        {
            watch.Settle();
            return res;
        }
        watch.Answered();

        var key = answer.GetValueOrDefault("stream") is Stream ? "stream" : "body";
        if (answer.GetValueOrDefault(key) is not Stream raw ||
            (answer.GetValueOrDefault("status") is int status && NullBodyStatus.Contains(status)))
        {
            watch.Settle();
            return answer;
        }

        return new Dictionary<string, object?>(answer)
        {
            [key] = new TickingStream(raw, watch, true),
        };
    }

    // The timer behind one timed exchange.
    private sealed class TransferWatch
    {
        private readonly Context _ctx;
        private readonly int _connect;
        private readonly int _idle;
        private readonly CancellationTokenSource _cancel = new();
        private readonly CancellationTokenRegistration _follow;
        private readonly TaskCompletionSource<bool> _lapse =
            new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly object _lock = new();
        private Timer? _timer;
        private bool _answered;
        private bool _settled;

        public volatile ProjectNameError? Expired;

        public TransferWatch(Context ctx, int connect, int idle, CancellationToken caller)
        {
            _ctx = ctx;
            _connect = connect;
            _idle = idle;
            _follow = caller.Register(() => _cancel.Cancel());
        }

        public CancellationToken Token => _cancel.Token;

        public Task Lapse => _lapse.Task;

        public void Arm(string kind, long times = 1, long more = 0)
        {
            lock (_lock)
            {
                var ms = "connect" == kind ? _connect : _idle;
                _timer?.Dispose();
                _timer = null;
                if (Expired != null || _settled || 0 >= ms)
                {
                    return;
                }
                _timer = new Timer(_ => Expire(kind, ms), null,
                    (int)Math.Min((double)ms * times + more, int.MaxValue), Timeout.Infinite);
            }
        }

        // The transport is there, which begins its connection now.
        public void ToldBy(TransferClock clock)
        {
            clock.Moved = Moved;
            Arm("connect");
        }

        // A piece of the request's body went. One can go after its answer has come, which
        // begins no limit.
        public void Moved()
        {
            lock (_lock)
            {
                if (!_answered)
                {
                    Arm("idle");
                }
            }
        }

        // From the answer's headers on, the idle limit runs only while a read of its
        // body waits on the network.
        public void Answered()
        {
            lock (_lock)
            {
                _answered = true;
                Disarm();
            }
        }

        public void Disarm()
        {
            lock (_lock)
            {
                _timer?.Dispose();
                _timer = null;
            }
        }

        private void Expire(string kind, int ms)
        {
            lock (_lock)
            {
                if (Expired != null || _settled)
                {
                    return;
                }
                Expired = TransferTimeout(_ctx, kind, ms);
            }
            _cancel.Cancel();
            _lapse.TrySetResult(true);
        }

        public void Settle()
        {
            lock (_lock)
            {
                _settled = true;
                _timer?.Dispose();
                _timer = null;
            }
            _follow.Dispose();
        }
    }

    // A request body re-arms the idle limit on each chunk that passes; a
    // response body arms it for each read and clears it when the read
    // returns. A lapse fails the read waiting on it, and once lapsed the
    // stream reads nothing more.
    private sealed class TickingStream : Stream
    {
        private readonly Stream _inner;
        private readonly TransferWatch _watch;
        private readonly bool _settles;
        private bool _done;
        private int _released;

        public TickingStream(Stream inner, TransferWatch watch, bool settles)
        {
            _inner = inner;
            _watch = watch;
            _settles = settles;
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (_watch.Expired != null)
            {
                throw _watch.Expired;
            }
            if (_done)
            {
                return 0;
            }
            int n;
            try
            {
                if (_settles)
                {
                    _watch.Arm("idle");
                }
                var pending = _inner.ReadAsync(buffer, offset, count, _watch.Token);
                Task.WaitAny(pending, _watch.Lapse);
                if (_watch.Expired != null)
                {
                    throw _watch.Expired;
                }
                n = pending.GetAwaiter().GetResult();
            }
            catch (Exception) when (_watch.Expired != null)
            {
                Finish();
                throw _watch.Expired;
            }
            catch
            {
                Finish();
                throw;
            }
            if (0 == n)
            {
                if (_settles)
                {
                    _watch.Settle();
                }
                _done = true;
                return 0;
            }
            if (_settles)
            {
                _watch.Disarm();
            }
            else
            {
                _watch.Moved();
            }
            return n;
        }

        private void Finish()
        {
            _done = true;
            if (_settles)
            {
                _watch.Settle();
            }
            try
            {
                Release();
            }
            catch (Exception)
            {
            }
        }

        // The body is let go once, by a failed read or by this reader's dispose.
        private void Release()
        {
            if (0 == Interlocked.Exchange(ref _released, 1))
            {
                _inner.Dispose();
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_settles)
                {
                    _watch.Settle();
                }
                Release();
            }
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // Faults inside an answer's body, for a simulated network: the body fails
    // after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
    // applies to the next `times` answers (default 1) to a file transfer that
    // have a 2xx status and a body of bytes or a stream; any other answer passes
    // untouched and leaves the count as it was.
    internal static Func<Context, object?, Dictionary<string, object?>?, object?> BodyFaults(object? spec,
        Action<int> sleep)
    {
        var faults = spec as Dictionary<string, object?>;
        var left = new Dictionary<string, long>();
        foreach (var kind in new[] { "cut", "stall", "corrupt" })
        {
            left[kind] = faults?.GetValueOrDefault(kind) is Dictionary<string, object?> fault
                ? NumericOption(fault.GetValueOrDefault("times"), 1, 1) : 0;
        }

        return (ctx, res, fetchdef) =>
        {
            if (faults == null || TransferOf(ctx, fetchdef) == null || res is not Dictionary<string, object?> answer)
            {
                return res;
            }
            var key = answer.GetValueOrDefault("stream") != null ? "stream" : "body";
            var raw = answer.GetValueOrDefault(key);
            var status = answer.GetValueOrDefault("status") is int code ? code : -1;
            if (raw is not (Stream or byte[]) || ReferenceEquals(StandIn, raw) || status < 200 || 300 <= status)
            {
                return res;
            }
            var apply = new Dictionary<string, Dictionary<string, object?>>();
            lock (left)
            {
                foreach (var kind in left.Keys.ToList())
                {
                    if (0 < left[kind])
                    {
                        left[kind]--;
                        apply[kind] = (Dictionary<string, object?>)faults[kind]!;
                    }
                }
            }
            if (0 == apply.Count)
            {
                return res;
            }
            var body = new FaultyBody(ctx, raw as Stream ?? new MemoryStream((byte[])raw, false), apply, sleep);
            return new Dictionary<string, object?>(answer)
            {
                ["body"] = body,
                [key] = body,
            };
        };
    }

    // A body read up to each mark and no further in one read, so a cut or a
    // stall falls on its byte whatever the chunking.
    private sealed class FaultyBody : Stream
    {
        private readonly Context? _ctx;
        private readonly Stream _source;
        private readonly Action<int> _sleep;
        private readonly long? _cut;
        private readonly long? _stall;
        private readonly long _stallMs;
        private readonly long? _corrupt;
        private bool _stalled;
        private long _at;

        public FaultyBody(Context? ctx, Stream source, Dictionary<string, Dictionary<string, object?>> apply,
            Action<int> sleep)
        {
            _ctx = ctx;
            _source = source;
            _sleep = sleep;
            _cut = Mark(apply.GetValueOrDefault("cut"), "after");
            _stall = Mark(apply.GetValueOrDefault("stall"), "after");
            _stallMs = NumericOption(apply.GetValueOrDefault("stall")?.GetValueOrDefault("ms"), 0);
            _corrupt = Mark(apply.GetValueOrDefault("corrupt"), "at");
        }

        private static long? Mark(Dictionary<string, object?>? fault, string key)
        {
            return fault == null ? null : NumericOption(fault.GetValueOrDefault(key), 0);
        }

        private Exception Cut()
        {
            var msg = "Simulated connection cut after " + _cut + " bytes";
            return _ctx != null ? _ctx.MakeError("netsim_cut", msg) : new IOException(msg);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => _at;
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (0 == count)
            {
                return 0;
            }
            if (_cut <= _at)
            {
                throw Cut();
            }
            if (_stall <= _at && !_stalled)
            {
                _stalled = true;
                _sleep((int)Math.Min(int.MaxValue, _stallMs));
            }
            var limit = count;
            foreach (var mark in new[] { _cut, _stall })
            {
                if (mark is { } m && _at < m)
                {
                    limit = (int)Math.Min(limit, m - _at);
                }
            }
            var n = _source.Read(buffer, offset, limit);
            if (n <= 0)
            {
                if (_cut <= _at)
                {
                    throw Cut();
                }
                return 0;
            }
            if (_corrupt is { } c && _at <= c && c < _at + n)
            {
                buffer[offset + (int)(c - _at)] ^= 0xff;
            }
            _at += n;
            return n;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _source.Dispose();
            }
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
