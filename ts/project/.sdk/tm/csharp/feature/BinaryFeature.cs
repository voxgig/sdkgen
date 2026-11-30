// ProjectName SDK feature: binary - an entity's bytes moved through its
// binary handle: ranges, conditional requests, verified downloads into memory
// or a plugin's sink, uploads from any source, progress and cancellation.
// Each call is one run of the entity's own operation.

using System.Runtime.CompilerServices;
using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

// Where a download is copied: committed whole, or aborted and removed.
public interface IBinarySink
{
    void Write(byte[] chunk);
    void Commit();
    void Abort();
}

public interface IBinaryHasher
{
    void Update(byte[] chunk);
    string Digest();
}

// The plugins, reached through the generated feature-plugin table only, so a
// trimmed plugin leaves nothing behind.
public interface IBinaryStreamPlugin
{
    BinarySourceBase Source(Context ctx, object? stream, long? size, string? name, string? type);
    System.IO.Stream Readable(IEnumerator<byte[]> chunks, Dictionary<string, object?> transfer);
    IBinarySink Sink(Context ctx, object? target);
}

public interface IBinaryFsPlugin
{
    BinarySourceBase Source(Context ctx, object? path, string? name, string? type);
    string Target(Context ctx, string? path, bool overwrite);
    string Folder(Context ctx, string? dir);
    string Inside(Context ctx, string dir, string name);
    IBinarySink Sink(Context ctx, string file, bool overwrite);
}

public interface IBinaryDigestPlugin
{
    IBinaryHasher Hasher(string algorithm);
}

public class BinaryFeature : BaseFeature, IBinaryTransfers
{
    private const long ProgressInterval = 100;
    private const int Chunk = 65536;

    private static readonly string[] Digests = { "sha-512", "sha-256" };

    private static readonly Regex ReservedStem =
        new("^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\.|$)", RegexOptions.IgnoreCase);
    private static readonly Regex NameUnsafe = new("[\\u0000-\\u001f\\u007f:*?\"<>|]");
    private static readonly Regex ExtName = new("filename\\*\\s*=\\s*[^']*'[^']*'([^;]*)", RegexOptions.IgnoreCase);
    private static readonly Regex PlainName =
        new("filename\\s*=\\s*(?:\"((?:[^\"\\\\]|\\\\.)*)\"|([^;]*))", RegexOptions.IgnoreCase);
    private static readonly Regex DigestItem =
        new("^\\s*([a-z0-9-]+)\\s*=\\s*:([A-Za-z0-9+/=]*):\\s*$", RegexOptions.IgnoreCase);
    private static readonly Regex ContentRange =
        new("^bytes\\s+(\\d+)-(\\d+)/(\\d+|\\*)$", RegexOptions.IgnoreCase);
    private static readonly Regex Digits = new("^[0-9]+$");

    private sealed record Expected(long? Length, long? Cap, string CapName, string? Algorithm, string? Value);

    private Dictionary<string, object?> _options = new();
    private IBinaryStreamPlugin? _stream;
    private IBinaryFsPlugin? _fs;
    private IBinaryDigestPlugin? _digest;
    private readonly ConditionalWeakTable<Dictionary<string, object?>, object> _mine = new();
    private readonly ConditionalWeakTable<object, Dictionary<string, Dictionary<string, object?>>> _info = new();

    public BinaryFeature()
    {
        Version = "0.1.0";
        Name = "binary";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _options = options ?? new Dictionary<string, object?>();
        Active = FoptBool(_options, "active", false);
        foreach (var plugin in SdkConfig.FeaturePlugins(Name))
        {
            _stream = plugin as IBinaryStreamPlugin ?? _stream;
            _fs = plugin as IBinaryFsPlugin ?? _fs;
            _digest = plugin as IBinaryDigestPlugin ?? _digest;
        }
        if (Active && ctx.Client != null)
        {
            ctx.Client._binary = this;
        }
    }

    public bool Has(string plugin)
    {
        return plugin switch
        {
            "stream" => _stream != null,
            "fs" => _fs != null,
            "digest" => _digest != null,
            _ => false,
        };
    }

    public BinarySourceBase Source(Context ctx, string kind, object? from, long? size, string? name,
        string? type)
    {
        return "stream" == kind ? _stream!.Source(ctx, from, size, name, type) : _fs!.Source(ctx, from, name, type);
    }

    public Dictionary<string, object?>? Info(object entity, string slot)
    {
        return _info.TryGetValue(entity, out var slots) && slots.TryGetValue(slot, out var info)
            ? StructUtils.Clone(info) as Dictionary<string, object?> : null;
    }

    // A plain operation that moves bytes is held to the switches too; a
    // transfer of this feature's also gets its headers.
    public override void PreRequest(Context ctx)
    {
        var way = Moves(ctx);
        if (way != null && Equals(Opt(_options, way), false))
        {
            ctx.Out["request"] = Denied(ctx, way);
            return;
        }

        var transfer = ctx.Transfer;
        if (transfer == null || !_mine.TryGetValue(transfer, out _) || ctx.Spec == null)
        {
            return;
        }

        var headers = ctx.Spec.Headers;
        void Set(string name, object value)
        {
            foreach (var key in headers.Keys.Where(k => name == k.ToLowerInvariant()).ToList())
            {
                headers.Remove(key);
            }
            headers[name] = Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture);
        }

        if ("read".Equals(transfer.GetValueOrDefault("direction")))
        {
            if (transfer.GetValueOrDefault("range") is Dictionary<string, object?> range)
            {
                Set("range", RangeHeader(range));
            }
            if (!Equals(Opt(_options, "identity"), false))
            {
                Set("accept-encoding", "identity");
            }
        }
        else if (transfer.GetValueOrDefault("reprDigest") is string repr)
        {
            Set("repr-digest", repr);
        }

        if (transfer.GetValueOrDefault("ifMatch") is string ifMatch)
        {
            Set("if-match", ifMatch);
        }
        if (transfer.GetValueOrDefault("ifNoneMatch") is string ifNoneMatch)
        {
            Set("if-none-match", ifNoneMatch);
        }
    }

    // What an upload's answer says of the stored version.
    public override void PreDone(Context ctx)
    {
        var transfer = ctx.Transfer;
        if (transfer == null || !_mine.TryGetValue(transfer, out _) ||
            !"write".Equals(transfer.GetValueOrDefault("direction")))
        {
            return;
        }
        var info = new Dictionary<string, object?>
        {
            ["status"] = ctx.Result?.Status,
            ["size"] = transfer.GetValueOrDefault("count"),
        };
        var etag = Response.HeaderValue(ctx.Result?.Headers, "etag");
        if ("" != etag)
        {
            info["etag"] = etag;
        }
        transfer["status"] = info["status"];
        transfer["info"] = info;
    }

    public byte[] Bytes(BinaryCall call, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        var transfer = Read(call, opts, ctrl, (_, into) => new MemorySink(into), "memory");
        return transfer.GetValueOrDefault("bytes") as byte[] ?? Array.Empty<byte>();
    }

    public System.IO.Stream Stream(BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var plugin = Plugin(call, _stream, "stream", "Stream()");
        var transfer = Read(call, opts, ctrl, null, "defer");
        Record(call, transfer);
        var chunks = transfer.GetValueOrDefault("chunks") as IEnumerator<byte[]> ??
            Enumerable.Empty<byte[]>().GetEnumerator();
        return plugin.Readable(chunks, transfer);
    }

    public void Pipe(BinaryCall call, object? sink, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var plugin = Plugin(call, _stream, "stream", "Pipe()");
        var target = plugin.Sink(call.Ctx, sink);
        Read(call, opts, ctrl, (_, _) => target, "sink");
    }

    public void Save(BinaryCall call, string? path, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var plugin = Plugin(call, _fs, "fs", "Save()");
        Allowed(call);
        var overwrite = Equals(Opt(opts, "overwrite"), true);
        var file = plugin.Target(call.Ctx, path, overwrite);
        Read(call, opts, ctrl, (ctx, _) => plugin.Sink(ctx, file, overwrite), "sink");
    }

    public void SaveInto(BinaryCall call, string? dir, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var plugin = Plugin(call, _fs, "fs", "SaveInto()");
        Allowed(call);
        var overwrite = Equals(Opt(opts, "overwrite"), true);
        var into = plugin.Folder(call.Ctx, dir);
        Read(call, opts, ctrl, (ctx, transfer) =>
        {
            var info = transfer.GetValueOrDefault("info") as Dictionary<string, object?>;
            var name = info?.GetValueOrDefault("name") as string ?? SafeName(Opt(opts, "name") as string);
            if (name == null)
            {
                throw ctx.MakeError("binary_path_refused", "The server gave no usable file name, and " +
                    "SaveInto() was given none in its name option.");
            }
            return plugin.Sink(ctx, plugin.Target(ctx, plugin.Inside(ctx, into, name), overwrite), overwrite);
        }, "sink");
    }

    public void Put(BinaryCall call, object? source, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        Allowed(call);
        var transfer = NewTransfer(call, opts, ctrl);
        transfer["total"] = source switch
        {
            BinarySourceBase src => src.Size,
            byte[] bytes => bytes.LongLength,
            _ => null,
        };

        if (Opt(opts, "digest") is { } algorithm)
        {
            transfer["reprDigest"] = UploadDigest(call, source, algorithm);
        }

        var reqdata = new Dictionary<string, object?>(call.Select) { ["$body"] = source };
        call.Run(reqdata, WithTransfer(ctrl, transfer));

        if (0L == Long(transfer, "attempt"))
        {
            transfer["attempt"] = 1L;
            transfer["count"] = transfer.GetValueOrDefault("total") as long? ?? 0L;
        }
        Finish(call, transfer);
    }

    private string? Moves(Context ctx)
    {
        var response = StructUtils.GetProp(ctx.Point, "response");
        if ("raw".Equals(StructUtils.GetProp(response, "kind")) &&
            StructUtils.GetProp(response, "binary") is true && ctx.Transfer != null)
        {
            return "read";
        }
        var body = StructUtils.GetProp(ctx.Point, "body");
        if (("raw".Equals(StructUtils.GetProp(body, "kind")) && StructUtils.GetProp(body, "binary") is true) ||
            0 < (ctx.Sources?.Count ?? 0))
        {
            return "write";
        }
        return null;
    }

    private static ProjectNameError Denied(Context ctx, string way)
    {
        return ctx.MakeError("binary_denied", "This SDK's binary feature is set not to " +
            ("read" == way ? "download" : "upload") + " bytes (option " + way + ": false).");
    }

    private void Allowed(BinaryCall call)
    {
        if (Equals(Opt(_options, call.Direction), false))
        {
            throw Denied(call.Ctx, call.Direction);
        }
    }

    private static T Plugin<T>(BinaryCall call, T? plugin, string name, string what) where T : class
    {
        return plugin ?? throw call.Ctx.MakeError("binary_feature_inactive", what + " needs the binary " +
            "feature's " + name + " plugin, which this SDK does not have active.");
    }

    private static long Long(Dictionary<string, object?> map, string key)
    {
        return map.GetValueOrDefault(key) is { } value ? Convert.ToInt64(value) : 0L;
    }

    private static Dictionary<string, object?> WithTransfer(Dictionary<string, object?>? ctrl,
        Dictionary<string, object?> transfer)
    {
        var merged = ctrl == null
            ? new Dictionary<string, object?>()
            : new Dictionary<string, object?>(ctrl);
        merged["transfer"] = transfer;
        return merged;
    }

    private Dictionary<string, object?> NewTransfer(BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var transfer = new Dictionary<string, object?>
        {
            ["slot"] = call.Slot,
            ["direction"] = call.Direction,
            ["count"] = 0L,
            ["attempt"] = 0L,
        };
        foreach (var key in new[] { "ifMatch", "ifNoneMatch" })
        {
            if (Opt(opts, key) is string given)
            {
                transfer[key] = given;
            }
        }
        long last = 0;
        var progress = ctrl?.GetValueOrDefault("progress") as Action<Dictionary<string, object?>>;
        transfer["tick"] = (Action<bool>)(final =>
        {
            var now = Environment.TickCount64;
            if (progress != null && (final || ProgressInterval <= now - last))
            {
                last = now;
                progress(new Dictionary<string, object?>
                {
                    ["slot"] = transfer["slot"],
                    ["direction"] = transfer["direction"],
                    ["count"] = Long(transfer, "count"),
                    ["total"] = transfer.GetValueOrDefault("total"),
                    ["attempt"] = Long(transfer, "attempt"),
                    ["restarted"] = 1 < Long(transfer, "attempt"),
                });
            }
        });
        _mine.AddOrUpdate(transfer, true);
        return transfer;
    }

    private Dictionary<string, object?> Read(BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl, Func<Context, Dictionary<string, object?>, IBinarySink>? sink,
        string mode)
    {
        Allowed(call);
        var range = Opt(opts, "range");
        if (range != null && !ValidRange(range))
        {
            throw call.Ctx.MakeError("binary_range_invalid", "A range is { start, length } or " +
                "{ last }, in whole bytes, with length and last at least 1.");
        }
        var transfer = NewTransfer(call, opts, ctrl);
        if (range is Dictionary<string, object?> asked)
        {
            transfer["range"] = new Dictionary<string, object?>(asked);
        }
        transfer["acceptWhole"] = Equals(Opt(opts, "acceptWhole"), true);
        transfer["receive"] = (Action<Context, Response>)((ctx, response) =>
            Receive(ctx, response, transfer, sink, mode));

        call.Run(call.Select, WithTransfer(ctrl, transfer));

        if ("defer" != mode)
        {
            Finish(call, transfer);
        }
        return transfer;
    }

    private void Finish(BinaryCall call, Dictionary<string, object?> transfer)
    {
        (transfer["tick"] as Action<bool>)?.Invoke(true);
        Record(call, transfer);
    }

    private void Record(BinaryCall call, Dictionary<string, object?> transfer)
    {
        if (transfer.GetValueOrDefault("info") is Dictionary<string, object?> info)
        {
            var slots = _info.GetValue(call.Entity, _ => new Dictionary<string, Dictionary<string, object?>>());
            slots[call.Slot] = info;
        }
    }

    private void Receive(Context ctx, Response response, Dictionary<string, object?> transfer,
        Func<Context, Dictionary<string, object?>, IBinarySink>? sink, string mode)
    {
        Expected expect;
        try
        {
            expect = ExpectOf(ctx, response, transfer, mode);
        }
        catch (Exception)
        {
            CancelBody(response);
            throw;
        }

        var chunks = Verified(ctx, response, transfer, expect).GetEnumerator();
        if ("defer" == mode || sink == null)
        {
            transfer["chunks"] = chunks;
            return;
        }

        IBinarySink out_;
        try
        {
            out_ = sink(ctx, transfer);
        }
        catch (Exception)
        {
            CancelBody(response);
            throw;
        }

        try
        {
            while (chunks.MoveNext())
            {
                out_.Write(chunks.Current);
            }
            out_.Commit();
        }
        catch (Exception)
        {
            try
            {
                out_.Abort();
            }
            catch (Exception)
            {
            }
            chunks.Dispose();
            CancelBody(response);
            throw;
        }
    }

    private static void CancelBody(Response response)
    {
        try
        {
            (response.Stream ?? response.Body as IDisposable)?.Dispose();
        }
        catch (Exception)
        {
        }
    }

    // The checks an answer must pass before a byte of it is taken, and what its
    // body must then add up to.
    private Expected ExpectOf(Context ctx, Response response, Dictionary<string, object?> transfer, string mode)
    {
        var headers = response.Headers;
        var status = response.Status;
        var info = new Dictionary<string, object?> { ["status"] = status };
        transfer["status"] = status;
        transfer["info"] = info;

        var encoding = Essence(Response.HeaderValue(headers, "content-encoding"));
        var encoded = "" != encoding && "identity" != encoding;
        if (encoded && !Equals(Opt(_options, "identity"), false))
        {
            throw ctx.MakeError("binary_type_unexpected", "The server answered a file compressed (" +
                "content-encoding " + encoding + "), which a file transfer never decodes.");
        }

        var type = Essence(Response.HeaderValue(headers, "content-type"));
        if (!DeclaredType(ctx.Point, type))
        {
            throw ctx.MakeError("binary_type_unexpected", "The server answered " +
                ("" == type ? "no media type" : type) + " where the operation declares " +
                Essence(StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "media") as string) + ".");
        }
        info["type"] = type;

        var etag = Response.HeaderValue(headers, "etag");
        if ("" != etag)
        {
            info["etag"] = etag;
        }
        var name = DispositionName(Response.HeaderValue(headers, "content-disposition"));
        if (name != null)
        {
            info["name"] = name;
        }

        var lengthText = Response.HeaderValue(headers, "content-length").Trim();
        long? declared = Digits.IsMatch(lengthText) && !encoded && long.TryParse(lengthText, out var n) ? n : null;
        var length = declared;
        var range = transfer.GetValueOrDefault("range") as Dictionary<string, object?>;

        if (206 == status)
        {
            var m = ContentRange.Match(Response.HeaderValue(headers, "content-range").Trim());
            long first = m.Success ? long.Parse(m.Groups[1].Value) : -1;
            long lastbyte = m.Success ? long.Parse(m.Groups[2].Value) : -2;
            long? total = !m.Success || "*" == m.Groups[3].Value ? null : long.Parse(m.Groups[3].Value);
            var asked = false;
            if (m.Success && range != null)
            {
                if (range.GetValueOrDefault("last") is { } lastv)
                {
                    var last = Convert.ToInt64(lastv);
                    asked = total == null ? lastbyte - first + 1 <= last :
                        lastbyte == total - 1 && lastbyte - first + 1 == Math.Min(last, total.Value);
                }
                else
                {
                    var start = Convert.ToInt64(range["start"]);
                    var end = start + Convert.ToInt64(range["length"]) - 1;
                    asked = first == start && first <= lastbyte &&
                        (lastbyte == end || (total != null && lastbyte == total - 1 && lastbyte < end));
                }
            }
            if (!asked)
            {
                throw ctx.MakeError("binary_truncated", range == null
                    ? "The server answered part of a file where the whole was asked for."
                    : "The server answered a range other than the one asked for (" +
                    RangeHeader(range).Replace("bytes=", "") + ").");
            }
            length = lastbyte - first + 1;
            var span = new Dictionary<string, object?> { ["start"] = first, ["end"] = lastbyte };
            if (total != null)
            {
                span["total"] = total;
                info["size"] = total;
            }
            info["range"] = span;
        }
        else if (range != null && !Equals(transfer.GetValueOrDefault("acceptWhole"), true))
        {
            throw ctx.MakeError("binary_range_ignored", "The server answered the whole file where a " +
                "range was asked for; pass acceptWhole: true to take it.");
        }
        else if (declared != null)
        {
            info["size"] = declared;
        }

        transfer["total"] = length;

        var memory = "memory" == mode;
        var max = Convert.ToInt64(StructUtils.GetProp(ctx.Options, "maxBuffer") ?? 16777216L);
        if (memory && length != null && length > max)
        {
            throw ctx.MakeError("binary_too_large", "response: body of " + length +
                " bytes exceeds maxBuffer (" + max + " bytes)");
        }

        var digest = OfferedDigest(Response.HeaderValue(headers, "content-digest")) ??
            (206 == status ? null : OfferedDigest(Response.HeaderValue(headers, "repr-digest")));
        var requireDigest = Equals(Opt(_options, "requireDigest"), true);
        if (digest == null && requireDigest)
        {
            throw ctx.MakeError("binary_digest_required", "The server offered no SHA-256 or SHA-512 " +
                "digest, and this SDK requires one (option requireDigest).");
        }
        if (digest != null)
        {
            if (_digest == null && requireDigest)
            {
                throw ctx.MakeError("binary_feature_inactive", "A digest cannot be verified without the " +
                    "binary feature's digest plugin, which this SDK does not have active.");
            }
            info["digest"] = new Dictionary<string, object?>
            {
                ["algorithm"] = digest.Value.Algorithm,
                ["verified"] = false,
            };
        }

        var maxBytes = Convert.ToInt64(Opt(_options, "maxBytes") ?? 1073741824L);
        return new Expected(length,
            memory ? max : length == null ? maxBytes : null,
            memory ? "maxBuffer" : "maxBytes",
            _digest == null ? null : digest?.Algorithm,
            _digest == null ? null : digest?.Value);
    }

    // The body's chunks, counted and hashed as they pass; the last read fails
    // when the count or the digest is not what the answer declared.
    private IEnumerable<byte[]> Verified(Context ctx, Response response, Dictionary<string, object?> transfer,
        Expected expect)
    {
        var hasher = expect.Algorithm == null ? null : _digest!.Hasher(expect.Algorithm);
        var tick = transfer.GetValueOrDefault("tick") as Action<bool>;
        transfer["attempt"] = Long(transfer, "attempt") + 1;
        transfer["count"] = 0L;
        long count = 0;

        foreach (var chunk in BodyChunks(ctx, response))
        {
            count += chunk.LongLength;
            transfer["count"] = count;
            if (expect.Length != null && expect.Length < count)
            {
                throw ctx.MakeError("binary_truncated", "The server sent more than the " +
                    expect.Length + " bytes it declared.");
            }
            if (expect.Cap != null && expect.Cap < count)
            {
                throw ctx.MakeError("binary_too_large", "response: body is longer than " +
                    expect.CapName + " (" + expect.Cap + " bytes)");
            }
            hasher?.Update(chunk);
            tick?.Invoke(false);
            yield return chunk;
        }

        if (expect.Length != null && count != expect.Length)
        {
            throw ctx.MakeError("binary_truncated", "The server sent " + count + " of the " +
                expect.Length + " bytes it declared.");
        }

        if (hasher != null)
        {
            if (hasher.Digest() != expect.Value)
            {
                throw ctx.MakeError("binary_digest_mismatch", "The file does not match its " +
                    expect.Algorithm + " digest.");
            }
            if ((transfer.GetValueOrDefault("info") as Dictionary<string, object?>)?
                .GetValueOrDefault("digest") is Dictionary<string, object?> verified)
            {
                verified["verified"] = true;
            }
        }
    }

    // Every chunk of a response body: from its reader where it has one, which a
    // cancelled control closes so that a stalled read ends.
    private static IEnumerable<byte[]> BodyChunks(Context ctx, Response response)
    {
        var stream = response.Stream;
        if (stream == null)
        {
            var body = response.Body;
            if (body is byte[] bytes)
            {
                yield return bytes;
            }
            else if (body is string text)
            {
                yield return Encoding.UTF8.GetBytes(text);
            }
            else if (body != null)
            {
                yield return Encoding.UTF8.GetBytes(StructUtils.Jsonify(body, 0));
            }
            yield break;
        }

        var signal = ctx.Ctrl.Signal ?? CancellationToken.None;
        using var closer = signal.Register(() => CancelBody(response));
        try
        {
            var buf = new byte[Chunk];
            while (true)
            {
                int n;
                try
                {
                    signal.ThrowIfCancellationRequested();
                    n = stream.Read(buf, 0, buf.Length);
                }
                catch (Exception) when (signal.IsCancellationRequested)
                {
                    throw Util.SdkUtility.AbortError(ctx);
                }
                if (n <= 0)
                {
                    yield break;
                }
                yield return buf.AsSpan(0, n).ToArray();
            }
        }
        finally
        {
            stream.Dispose();
        }
    }

    private string UploadDigest(BinaryCall call, object? source, object algorithm)
    {
        var plugin = Plugin(call, _digest, "digest", "Put() with a digest");
        var ctx = call.Ctx;
        if (algorithm is not string alg || !Digests.Contains(alg))
        {
            throw ctx.MakeError("binary_source_refused", "A digest is sha-256 or sha-512.");
        }
        var src = source switch
        {
            BinarySourceBase given => given,
            byte[] bytes => BinarySource.Bytes(bytes),
            string text => BinarySource.Bytes(text),
            _ => null,
        };
        if (src == null || !src.Replayable)
        {
            throw ctx.MakeError("binary_source_refused", "A digest is sent only for a source that can " +
                "be read twice: bytes or a file.");
        }
        var hasher = plugin.Hasher(alg);
        foreach (var chunk in src.Open(ctx))
        {
            hasher.Update(chunk);
        }
        return alg + "=:" + hasher.Digest() + ":";
    }

    // The name a server gives a file, made safe to join to a directory: its base
    // name, without control or reserved characters, never `.` or `..`.
    public static string? SafeName(string? name)
    {
        if (name == null)
        {
            return null;
        }
        var parts = name.Split('/', '\\');
        var base_ = NameUnsafe.Replace(parts[^1], "").TrimEnd('.', ' ');
        if ("" == base_.Replace(".", "").Trim())
        {
            return null;
        }
        if (ReservedStem.IsMatch(base_))
        {
            base_ = "_" + base_;
        }
        while (255 < Encoding.UTF8.GetByteCount(base_))
        {
            base_ = base_.Substring(0, base_.Length - 1);
        }
        return base_;
    }

    // RFC 6266: an extended `filename*` wins over a plain `filename`.
    public static string? DispositionName(string header)
    {
        var ext = ExtName.Match(header);
        if (ext.Success)
        {
            var decoded = SafeName(Uri.UnescapeDataString(ext.Groups[1].Value.Trim()));
            if (decoded != null)
            {
                return decoded;
            }
        }
        var plain = PlainName.Match(header);
        if (!plain.Success)
        {
            return null;
        }
        return SafeName(plain.Groups[1].Success
            ? Regex.Replace(plain.Groups[1].Value, "\\\\(.)", "$1")
            : plain.Groups[2].Value.Trim());
    }

    // Digest fields: the strongest SHA-2 digest offered, if any.
    public static (string Algorithm, string Value)? OfferedDigest(string header)
    {
        var found = new Dictionary<string, string>();
        foreach (var item in header.Split(','))
        {
            var m = DigestItem.Match(item);
            if (m.Success)
            {
                found[m.Groups[1].Value.ToLowerInvariant()] = m.Groups[2].Value;
            }
        }
        foreach (var alg in Digests)
        {
            if (found.TryGetValue(alg, out var value))
            {
                return (alg, value);
            }
        }
        return null;
    }

    private static string Essence(string? type)
    {
        return (type ?? "").Split(';')[0].Trim().ToLowerInvariant();
    }

    // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
    private static bool DeclaredType(object? point, string answered)
    {
        var res = StructUtils.GetProp(point, "response");
        var declared = new List<string> { Essence(StructUtils.GetProp(res, "media") as string) };
        if (StructUtils.GetProp(res, "alternatives") is List<object?> alts)
        {
            declared.AddRange(alts.Select(alt => Essence(StructUtils.GetProp(alt, "media") as string)));
        }
        return "" != answered && declared.Where(m => "" != m).Any(media => media == answered ||
            "*/*" == media || (media.EndsWith("/*") && answered.StartsWith(media.Substring(0, media.Length - 1))));
    }

    private static string RangeHeader(Dictionary<string, object?> range)
    {
        if (range.GetValueOrDefault("last") is { } last)
        {
            return "bytes=-" + Convert.ToInt64(last);
        }
        var start = Convert.ToInt64(range["start"]);
        return "bytes=" + start + "-" + (start + Convert.ToInt64(range["length"]) - 1);
    }

    private static bool ValidRange(object? range)
    {
        if (range is not Dictionary<string, object?> r)
        {
            return false;
        }
        static bool Whole(object? n, long min) => n switch
        {
            int i => min <= i,
            long l => min <= l,
            _ => false,
        };
        var start = r.GetValueOrDefault("start");
        var length = r.GetValueOrDefault("length");
        var last = r.GetValueOrDefault("last");
        return (Whole(last, 1) && start == null && length == null) ||
            (Whole(start, 0) && Whole(length, 1) && last == null);
    }

    // A download kept in memory, joined when it completes.
    private sealed class MemorySink : IBinarySink
    {
        private readonly Dictionary<string, object?> _into;
        private readonly MemoryStream _chunks = new();

        public MemorySink(Dictionary<string, object?> into)
        {
            _into = into;
        }

        public void Write(byte[] chunk) => _chunks.Write(chunk, 0, chunk.Length);

        public void Commit() => _into["bytes"] = _chunks.ToArray();

        public void Abort() => _chunks.SetLength(0);
    }
}
