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

// A sink whose partial file can be kept for a later resume.
public interface IBinaryPartSink : IBinarySink
{
    // The partial's base name.
    string Part { get; }
    long Size { get; }
    void Truncate();
    // The partial's bytes so far.
    IEnumerable<byte[]> Read();
    // Closed, the file left in place.
    void Keep();
    // The SHA-256 of what the partial holds, base64.
    string Sha256();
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
    // The partial a resume token names, opened and checked before any request.
    IDisposable ResumePart(Context ctx, string file, Dictionary<string, object?> token);
    // A fresh partial beside the file, or the kept one ResumePart opened.
    IBinarySink Sink(Context ctx, string file, bool overwrite, IDisposable? kept = null);

    // Whether this platform reports a file's type and identity, so that a
    // FIFO, a special file or a replaced file is told apart by them.
    bool FileIdentity { get; }

    // Whether this platform reports an open file's link count and owner, so
    // that a partial with a second name is refused.
    bool FileLinks { get; }
}

public interface IBinaryDigestPlugin
{
    IBinaryHasher Hasher(string algorithm);
}

// The resume plugin: the token check and the loop of a Save() that survives a
// broken body.
public interface IBinaryResumePlugin
{
    Dictionary<string, object?> Check(Context ctx, object? token, string entity, object? match, string slot);
    void Receive(BinaryResumeEnv env, Context ctx, Response response, Dictionary<string, object?> transfer,
        BinaryExpect expect, IBinaryPartSink out_);
}

// An upload session's wire dialect, over an answer's headers by lowercase
// name. A number the server states is digits only: Value null where it is
// absent, Fits false where it is past the safe integer.
public interface IBinarySessionDialect
{
    string Name { get; }
    string Dialect { get; }
    string Revision { get; }
    Dictionary<string, string> OffsetHeaders();
    Dictionary<string, string> AppendHeaders(long offset, long length, bool last);
    (long? Value, bool Fits) OffsetOf(Dictionary<string, object?> headers);
    (long? Value, bool Fits) SizeOf(Dictionary<string, object?> headers);
    // The most an append may carry, where the dialect says; null where not.
    long? LimitOf(Dictionary<string, object?> headers);
    // Whether the dialect says an upload is complete at all.
    bool Signals { get; }
    bool? CompleteOf(Dictionary<string, object?> headers);
}

// What a body must add up to: its declared length, else a bound named by the
// option that sets it; the digest to verify; whether it is coded.
public sealed record BinaryExpect(long? Length, long? Cap, string CapName, string? Algorithm, string? Value,
    bool Coded);

// What the resume plugin's loop needs of this feature for one call, as plain
// values, so the plugin never names the feature's own methods. Built from the
// call's context, so nothing a transfer record keeps holds the entity.
public sealed record BinaryResumeEnv(
    Dictionary<string, object?> Options,
    Func<string, IBinaryHasher>? Hasher,
    Func<Context, Response, Dictionary<string, object?>, BinaryExpect> Expect,
    Func<string, (string Algorithm, string Value, bool Invalid)?> OfferedDigest,
    Func<Context, Response, IEnumerable<byte[]>> BodyChunks,
    Action<Response> CancelBody,
    string Entity,
    object? Match,
    Action<Dictionary<string, object?>> KeepToken,
    Action<string> DropToken);

public class BinaryFeature : BaseFeature, IBinaryTransfers
{
    private const long ProgressInterval = 100;
    private const int Chunk = 65536;

    private static readonly string[] Digests = { "sha-512", "sha-256" };

    private static readonly Regex ReservedStem =
        new("^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\.|$)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex DigestItem = new("^\\s*([a-z0-9-]+)\\s*=\\s*(.*?)\\s*$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex DigestValue = new("^:(?:[A-Za-z0-9+/]{4})*" +
        "(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$");
    private static readonly Regex ExtValue = new("^utf-8'[^']*'(.*)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private const long MaxBuffer = 16777216L;
    private const long MaxBytes = 1073741824L;

    private Dictionary<string, object?> _options = new();
    private IBinaryStreamPlugin? _stream;
    private IBinaryFsPlugin? _fs;
    private IBinaryDigestPlugin? _digest;
    private IBinaryResumePlugin? _resume;
    private readonly Dictionary<string, IBinarySessionDialect> _dialects = new();
    private readonly BinarySessions _sessions;
    private readonly ConditionalWeakTable<Dictionary<string, object?>, object> _mine = new();
    private readonly ConditionalWeakTable<object, Dictionary<string, Dictionary<string, object?>>> _info = new();
    private readonly ConditionalWeakTable<object, Dictionary<string, Dictionary<string, object?>>> _tokens = new();

    public BinaryFeature()
    {
        Version = "0.1.0";
        Name = "binary";
        Active = true;
        _sessions = new BinarySessions(this);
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
            _resume = plugin as IBinaryResumePlugin ?? _resume;
            if (plugin is IBinarySessionDialect dialect)
            {
                _dialects[dialect.Name] = dialect;
            }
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
            "resume" => _resume != null,
            _ => _dialects.ContainsKey(plugin),
        };
    }

    public BinarySourceBase Source(Context ctx, string kind, object? from, long? size, string? name,
        string? type)
    {
        return "stream" == kind ? _stream!.Source(ctx, from, size, name, type) : _fs!.Source(ctx, from, name, type);
    }

    // An upload session entity's driver: Send(), Token() and Resume().
    public IBinarySessionDriver Session(ProjectNameEntityBase entity, BinarySessionDef def)
    {
        return _sessions.Driver(entity, def);
    }

    internal IBinarySessionDialect? Dialect(string name) => _dialects.GetValueOrDefault(name);

    internal Dictionary<string, object?> Options() => _options;

    internal void AllowedWrite(Context ctx)
    {
        if (Equals(Opt(_options, "write"), false))
        {
            throw Denied(ctx, "write");
        }
    }

    // A session's offset read or append: its headers ride on the transfer.
    internal Dictionary<string, object?> SessionTransfer(string dialect, string phase,
        Dictionary<string, string> headers)
    {
        var transfer = new Dictionary<string, object?>
        {
            ["slot"] = "",
            ["direction"] = "write",
            ["count"] = 0L,
            ["attempt"] = 0L,
            ["session"] = new Dictionary<string, object?>
            {
                ["dialect"] = dialect,
                ["phase"] = phase,
                ["headers"] = headers,
            },
        };
        _mine.AddOrUpdate(transfer, true);
        return transfer;
    }

    public Dictionary<string, object?>? Info(object entity, string slot)
    {
        if (!_info.TryGetValue(entity, out var slots))
        {
            return null;
        }
        lock (slots)
        {
            return slots.TryGetValue(slot, out var info) ? StructUtils.Clone(info) as Dictionary<string, object?> : null;
        }
    }

    public Dictionary<string, object?>? Token(object entity, string slot)
    {
        if (!_tokens.TryGetValue(entity, out var slots))
        {
            return null;
        }
        lock (slots)
        {
            return slots.TryGetValue(slot, out var token) ? StructUtils.Clone(token) as Dictionary<string, object?> : null;
        }
    }

    // The slot's last kept partial, a convenience: the call that kept it also
    // has it on its error.
    private void KeepToken(object entity, string slot, Dictionary<string, object?> token)
    {
        var slots = _tokens.GetValue(entity, _ => new Dictionary<string, Dictionary<string, object?>>());
        lock (slots)
        {
            slots[slot] = token;
        }
    }

    // A call forgets the slot's token only when it is that call's own partial.
    private void DropToken(object entity, string slot, string part)
    {
        if (!_tokens.TryGetValue(entity, out var slots))
        {
            return;
        }
        lock (slots)
        {
            if (slots.TryGetValue(slot, out var token) && Equals(token.GetValueOrDefault("part"), part))
            {
                slots.Remove(slot);
            }
        }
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

        if ((transfer.GetValueOrDefault("session") as Dictionary<string, object?>)?
            .GetValueOrDefault("headers") is Dictionary<string, string> own)
        {
            foreach (var kv in own)
            {
                Set(kv.Key, kv.Value);
            }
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
            if (transfer.GetValueOrDefault("ifRange") is string ifRange)
            {
                Set("if-range", ifRange);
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
        BinarySessions.SessionAnswer(transfer, ctx.Result?.Headers);
        _sessions.Done(ctx);
        if (transfer == null || !_mine.TryGetValue(transfer, out _) ||
            !"write".Equals(transfer.GetValueOrDefault("direction")))
        {
            return;
        }
        Sent(transfer);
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
        var token = ResumeFrom(call, opts);
        var overwrite = Equals(Opt(opts, "overwrite"), true);
        var file = plugin.Target(call.Ctx, path, overwrite);
        using var kept = token == null ? null : plugin.ResumePart(call.Ctx, file, token);
        var asked = opts;
        Dictionary<string, object?>? resuming = null;
        if (token != null)
        {
            var offset = Convert.ToInt64(token["offset"]);
            asked = new Dictionary<string, object?>(opts!)
            {
                ["range"] = new Dictionary<string, object?>
                {
                    ["start"] = offset,
                    ["length"] = Convert.ToInt64(token["size"]) - offset,
                },
                ["acceptWhole"] = true,
            };
            resuming = new Dictionary<string, object?> { ["ifRange"] = token["etag"], ["resumeFrom"] = token };
        }
        Read(call, asked, ctrl, (ctx, _) => plugin.Sink(ctx, file, overwrite, kept), "sink", resuming);
    }

    // A save asked to continue a kept partial: its token checked against this
    // call, before any file is touched or request made.
    private Dictionary<string, object?>? ResumeFrom(BinaryCall call, Dictionary<string, object?>? opts)
    {
        if (Opt(opts, "resume") is not { } given)
        {
            return null;
        }
        var plugin = Plugin(call, _resume, "resume", "Save() with a resume token");
        return plugin.Check(call.Ctx, given, call.Entity.GetName(), call.Entity.Match(), call.Slot);
    }

    public void SaveInto(BinaryCall call, string? dir, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var plugin = Plugin(call, _fs, "fs", "SaveInto()");
        Allowed(call);
        if (Opt(opts, "resume") != null)
        {
            throw call.Ctx.MakeError("binary_resume_invalid", "SaveInto() takes no resume token: resume " +
                "with Save() and the path the partial belongs to.");
        }
        var overwrite = Equals(Opt(opts, "overwrite"), true);
        var into = plugin.Folder(call.Ctx, dir);
        Read(call, opts, ctrl, (ctx, transfer) =>
        {
            var info = transfer.GetValueOrDefault("info") as Dictionary<string, object?>;
            var given = info?.GetValueOrDefault("name") as string;
            var name = given ?? SafeName(Opt(opts, "name") as string);
            if (name == null)
            {
                throw ctx.MakeError("binary_path_refused", "The server gave no usable file name, and " +
                    "SaveInto() was given none in its name option.");
            }
            // overwrite is the caller's say over the caller's own name only.
            var own = given == null && overwrite;
            string file;
            try
            {
                file = plugin.Target(ctx, plugin.Inside(ctx, into, name), own);
            }
            catch (ProjectNameError err) when (given != null && "binary_exists" == err.Code)
            {
                throw ctx.MakeError("binary_exists", "The server named the file \"" + name + "\", and a " +
                    "file of that name exists: a name the server gives never replaces a file.");
            }
            return plugin.Sink(ctx, file, own);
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

        Sent(transfer);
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
        // The progress report due now: its numbers are taken at once, and
        // running it calls the caller.
        Action Due(bool final)
        {
            var now = Environment.TickCount64;
            if (progress == null || !(final || ProgressInterval <= now - last))
            {
                return () => { };
            }
            last = now;
            var state = new Dictionary<string, object?>
            {
                ["slot"] = transfer["slot"],
                ["direction"] = transfer["direction"],
                ["count"] = Long(transfer, "count"),
                ["total"] = transfer.GetValueOrDefault("total"),
                ["attempt"] = Long(transfer, "attempt"),
                ["restarted"] = transfer.GetValueOrDefault("restarted") is bool restarted
                    ? restarted : 1 < Long(transfer, "attempt"),
            };
            return () =>
            {
                // A report to the caller never changes the transfer it reports on.
                try
                {
                    progress(state);
                }
                catch (Exception)
                {
                }
            };
        }
        transfer["due"] = (Func<bool, Action>)Due;
        transfer["tick"] = (Action<bool>)(final => Due(final)());
        _mine.AddOrUpdate(transfer, true);
        return transfer;
    }

    private Dictionary<string, object?> Read(BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl, Func<Context, Dictionary<string, object?>, IBinarySink>? sink,
        string mode, Dictionary<string, object?>? resuming = null)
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
        foreach (var kv in resuming ?? new Dictionary<string, object?>())
        {
            transfer[kv.Key] = kv.Value;
        }
        transfer["acceptWhole"] = Equals(Opt(opts, "acceptWhole"), true);
        transfer["keepPartial"] = Equals(Opt(opts, "keepPartial"), true);
        if ("defer" == mode)
        {
            transfer["streamed"] = true;
        }
        transfer["receive"] = (Action<Context, Response>)((ctx, response) =>
            Receive(ctx, response, transfer, sink, mode));

        call.Run(call.Select, WithTransfer(ctrl, transfer));

        if ("defer" != mode)
        {
            Finish(call, transfer);
        }
        return transfer;
    }

    // The record is written before the last report, which may read it.
    private void Finish(BinaryCall call, Dictionary<string, object?> transfer)
    {
        Record(call, transfer);
        (transfer["tick"] as Action<bool>)?.Invoke(true);
    }

    // A body from memory went whole in one request.
    private static void Sent(Dictionary<string, object?> transfer)
    {
        if (0L == Long(transfer, "attempt"))
        {
            transfer["attempt"] = 1L;
            transfer["count"] = transfer.GetValueOrDefault("total") as long? ?? 0L;
        }
    }

    private void Record(BinaryCall call, Dictionary<string, object?> transfer)
    {
        if (transfer.GetValueOrDefault("info") is Dictionary<string, object?> info)
        {
            var slots = _info.GetValue(call.Entity, _ => new Dictionary<string, Dictionary<string, object?>>());
            lock (slots)
            {
                slots[call.Slot] = info;
            }
        }
    }

    private void Receive(Context ctx, Response response, Dictionary<string, object?> transfer,
        Func<Context, Dictionary<string, object?>, IBinarySink>? sink, string mode)
    {
        BinaryExpect expect;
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
            transfer["chunks"] = Reported(ctx, chunks).GetEnumerator();
            // An enumerator never started runs no finally of its own.
            transfer["release"] = (Action)(() => CancelBody(response));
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

        // A sink that can be kept is resumed through, where the plugin is.
        if (_resume != null && out_ is IBinaryPartSink part)
        {
            chunks.Dispose();
            _resume.Receive(ResumeEnv(ctx, transfer), ctx, response, transfer, expect, part);
            return;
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

    private BinaryResumeEnv ResumeEnv(Context ctx, Dictionary<string, object?> transfer)
    {
        var digest = _digest;
        object entity = ctx.Entity!;
        var slot = transfer.GetValueOrDefault("slot") as string ?? "";
        return new BinaryResumeEnv(_options,
            digest == null ? null : digest.Hasher,
            (c, response, t) => ExpectOf(c, response, t, "sink"),
            OfferedDigest, BodyChunks, CancelBody,
            ctx.Entity?.GetName() ?? "",
            StructUtils.Clone(ctx.Entity?.Match()),
            token => KeepToken(entity, slot, token),
            part => DropToken(entity, slot, part));
    }

    // A coded error raised while the caller reads a stream() carries the
    // operation's prefix, as one raised by the operation does.
    private static IEnumerable<byte[]> Reported(Context ctx, IEnumerator<byte[]> chunks)
    {
        var prefix = "ProjectNameSDK: " + (string.IsNullOrEmpty(ctx.Op?.Name) ? "unknown operation"
            : ctx.Op!.Name) + ": ";
        using (chunks)
        {
            while (true)
            {
                try
                {
                    if (!chunks.MoveNext())
                    {
                        yield break;
                    }
                }
                catch (ProjectNameError err) when (!err.Message.StartsWith(prefix, StringComparison.Ordinal))
                {
                    err.SetMessage(prefix + err.Message);
                    throw;
                }
                yield return chunks.Current;
            }
        }
    }

    // A response's body is let go once, whoever asks first.
    private static readonly ConditionalWeakTable<Response, object> Released = new();

    private static void CancelBody(Response response)
    {
        if (!Released.TryAdd(response, true))
        {
            return;
        }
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
    private BinaryExpect ExpectOf(Context ctx, Response response, Dictionary<string, object?> transfer, string mode)
    {
        var headers = response.Headers;
        var status = response.Status;
        var info = new Dictionary<string, object?> { ["status"] = status };
        transfer["status"] = status;
        transfer["info"] = info;

        // Only a 200, or a 206 to a range, carries the file; any other answer is
        // its status's error, before a sink exists.
        if (200 != status && 206 != status)
        {
            throw ctx.MakeError("request_status", "request: " + status + ": " + response.StatusText);
        }

        var type = Util.SdkUtility.AnsweredFile(ctx, headers, !Equals(Opt(_options, "identity"), false));
        var encoded = "" != Util.SdkUtility.ContentCoding(headers);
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

        long? declared = null;
        if (!encoded)
        {
            var (stated, fits) = Util.SdkUtility.HeaderInteger(headers, "content-length");
            if (!fits)
            {
                throw ctx.MakeError("binary_too_large", "response: body declares a length that does not fit " +
                    "a safe integer");
            }
            declared = stated;
        }
        var length = declared;
        var range = transfer.GetValueOrDefault("range") as Dictionary<string, object?>;

        if (206 == status)
        {
            var answered = Util.SdkUtility.ContentRange(Response.HeaderValue(headers, "content-range"));
            if (!Util.SdkUtility.RangeAnswered(range, answered))
            {
                throw transfer.GetValueOrDefault("resumeFrom") != null ? ctx.MakeError("binary_resume_invalid",
                    "The resume token does not fit this download: the server answered a range other than the " +
                    "rest of the file.") : ctx.MakeError("binary_truncated", range == null
                    ? "The server answered part of a file where the whole was asked for."
                    : "The server answered a range other than the one asked for (" +
                    RangeHeader(range).Replace("bytes=", "") + ").");
            }
            length = answered!.Last - answered.First + 1;
            var span = new Dictionary<string, object?> { ["start"] = answered.First, ["end"] = answered.Last };
            if (answered.Total != null)
            {
                span["total"] = answered.Total;
                info["size"] = answered.Total;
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
        var max = Util.SdkUtility.NumericOption(
            Util.SdkOption.Option(ctx, Util.SdkOption.OPTION["limit.buffer"]), MaxBuffer);
        if (memory && length != null && length > max)
        {
            throw ctx.MakeError("binary_too_large", "response: body of " + length +
                " bytes exceeds " + Util.SdkOption.Path("limit.buffer") + " (" + max + " bytes)");
        }

        var named = OfferedDigest(Response.HeaderValue(headers, "content-digest")) ??
            (206 == status ? null : OfferedDigest(Response.HeaderValue(headers, "repr-digest")));
        // Both digest fields cover the coded bytes (RFC 9530), and a coded
        // answer is read as the transport decoded it: neither can be compared.
        var digest = encoded ? null : named;
        if (digest is { Invalid: true })
        {
            throw ctx.MakeError("binary_digest_mismatch", "The server's " + digest.Value.Algorithm +
                " digest is not a base64 value.");
        }
        var requireDigest = Equals(Opt(_options, "requireDigest"), true);
        // A resume's partial answer: the plugin asks for a digest of the whole file.
        var resuming = 206 == status && transfer.GetValueOrDefault("resumeFrom") != null;
        if (digest == null && requireDigest && !resuming)
        {
            throw ctx.MakeError("binary_digest_required", encoded ? "The server answered a coded file, " +
                "whose digest cannot be verified, and this SDK requires one (option " +
                Util.SdkOption.FeaturePath("binary", "requireDigest") + ")." :
                "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one " +
                "(option " + Util.SdkOption.FeaturePath("binary", "requireDigest") + ").");
        }
        if (encoded && named is { Invalid: false })
        {
            info["digest"] = new Dictionary<string, object?>
            {
                ["algorithm"] = named.Value.Algorithm,
                ["verified"] = false,
                ["reason"] = "coded",
            };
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

        return new BinaryExpect(length,
            memory ? max : length == null ? Util.SdkUtility.NumericOption(Opt(_options, "maxBytes"), MaxBytes) : null,
            memory ? Util.SdkOption.Path("limit.buffer") : Util.SdkOption.FeaturePath("binary", "maxBytes"),
            _digest == null ? null : digest?.Algorithm,
            _digest == null ? null : digest?.Value,
            encoded);
    }

    // The body's chunks, counted and hashed as they pass; the last read fails
    // when the count or the digest is not what the answer declared.
    private IEnumerable<byte[]> Verified(Context ctx, Response response, Dictionary<string, object?> transfer,
        BinaryExpect expect)
    {
        var hasher = expect.Algorithm == null ? null : _digest!.Hasher(expect.Algorithm);
        var tick = transfer.GetValueOrDefault("tick") as Action<bool>;
        transfer["attempt"] = Long(transfer, "attempt") + 1;
        transfer["count"] = 0L;
        long count = 0;

        using (var body = BodyChunks(ctx, response).GetEnumerator())
        {
            while (true)
            {
                try
                {
                    if (!body.MoveNext())
                    {
                        break;
                    }
                }
                catch (Exception err)
                {
                    throw Util.SdkUtility.BodyFailure(ctx, err, count, expect.Length);
                }
                var chunk = body.Current;
                count += chunk.LongLength;
                transfer["count"] = count;
                if (Util.SdkUtility.LengthFailure(ctx, count, expect.Length, false) is { } more)
                {
                    throw more;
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
        }

        if (Util.SdkUtility.LengthFailure(ctx, count, expect.Length, true) is { } shorter)
        {
            throw shorter;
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
            CancelBody(response);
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

    // The name a server gives a file, made safe to join to a directory: its
    // base name, without controls (C0, C1), line and paragraph separators,
    // format characters or the characters a file system reserves; never a
    // dotfile, `.` or `..`.
    public static string? SafeName(string? name)
    {
        if (name == null)
        {
            return null;
        }
        var kept = new StringBuilder();
        foreach (var rune in name.Split('/', '\\')[^1].EnumerateRunes())
        {
            var v = rune.Value;
            if (v <= 0x1f || (0x7f <= v && v <= 0x9f) || 0x2028 == v || 0x2029 == v ||
                System.Globalization.UnicodeCategory.Format == Rune.GetUnicodeCategory(rune) ||
                (v < 0x80 && ":*?\"<>|".Contains((char)v)))
            {
                continue;
            }
            kept.Append(rune.ToString());
        }
        var base_ = kept.ToString().TrimStart('.').TrimEnd('.', ' ');
        if (base_.EnumerateRunes().All(r => '.' == r.Value || Rune.IsWhiteSpace(r)))
        {
            return null;
        }
        if (ReservedStem.IsMatch(base_))
        {
            base_ = "_" + base_;
        }
        return Util.SdkUtility.CutUtf8(base_, 255);
    }

    // The parameters after a Content-Disposition type, by lowercased name:
    // each value a token or a quoted string, so a quoted value never holds a
    // parameter. The first of a repeated name counts.
    public static Dictionary<string, string> DispositionParams(string header)
    {
        var found = new Dictionary<string, string>(StringComparer.Ordinal);
        var at = header.IndexOf(';');
        while (0 <= at)
        {
            var eq = header.IndexOf('=', at + 1);
            var semi = header.IndexOf(';', at + 1);
            if (eq < 0)
            {
                break;
            }
            if (0 <= semi && semi < eq)
            {
                at = semi;
                continue;
            }
            var key = header.Substring(at + 1, eq - at - 1).Trim().ToLowerInvariant();
            var i = eq + 1;
            while (i < header.Length && (' ' == header[i] || '\t' == header[i]))
            {
                i++;
            }
            var value = new StringBuilder();
            if (i < header.Length && '"' == header[i])
            {
                for (i++; i < header.Length && '"' != header[i]; i++)
                {
                    if ('\\' == header[i] && i + 1 < header.Length)
                    {
                        i++;
                    }
                    value.Append(header[i]);
                }
                at = header.IndexOf(';', Math.Min(i, header.Length));
            }
            else
            {
                at = header.IndexOf(';', i);
                value.Append((at < 0 ? header.Substring(i) : header.Substring(i, at - i)).Trim());
            }
            found.TryAdd(key, value.ToString());
        }
        return found;
    }

    // RFC 6266: an extended `filename*` wins over a plain `filename`; one that
    // does not decode as UTF-8 falls back to it.
    public static string? DispositionName(string header)
    {
        var given = DispositionParams(header);
        var ext = ExtValue.Match(given.GetValueOrDefault("filename*") ?? "");
        if (ext.Success && Decoded(ext.Groups[1].Value) is { } decoded)
        {
            return SafeName(decoded);
        }
        return SafeName(given.GetValueOrDefault("filename"));
    }

    // Percent-decoding that refuses a bad escape or bad UTF-8.
    private static string? Decoded(string text)
    {
        var bytes = new List<byte>();
        for (var i = 0; i < text.Length; i++)
        {
            if ('%' != text[i])
            {
                if (0x80 <= text[i])
                {
                    bytes.AddRange(Encoding.UTF8.GetBytes(text[i].ToString()));
                    continue;
                }
                bytes.Add((byte)text[i]);
                continue;
            }
            if (text.Length < i + 3 || !byte.TryParse(text.AsSpan(i + 1, 2),
                System.Globalization.NumberStyles.AllowHexSpecifier, null, out var b))
            {
                return null;
            }
            bytes.Add(b);
            i += 2;
        }
        try
        {
            return new UTF8Encoding(false, true).GetString(bytes.ToArray());
        }
        catch (ArgumentException)
        {
            return null;
        }
    }

    // Digest fields: the strongest SHA-2 digest offered, if any. An offered
    // SHA-2 value that is not `:<base64>:` fails closed: it is answered as
    // invalid, never as no digest. The last of a repeated key counts.
    public static (string Algorithm, string Value, bool Invalid)? OfferedDigest(string header)
    {
        var found = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var item in header.Split(','))
        {
            var m = DigestItem.Match(item);
            if (m.Success)
            {
                found[m.Groups[1].Value.ToLowerInvariant()] = m.Groups[2].Value;
            }
        }
        var offered = Digests.Where(found.ContainsKey).ToList();
        var bad = offered.FirstOrDefault(alg => !DigestValue.IsMatch(found[alg]));
        if (bad != null)
        {
            return (bad, "", true);
        }
        return 0 == offered.Count ? null : (offered[0], found[offered[0]][1..^1], false);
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
        static long? Whole(object? n, long min) => n switch
        {
            int i when min <= i => i,
            long l when min <= l && l <= Util.SdkUtility.MaxSafeInteger => l,
            _ => null,
        };
        var start = r.GetValueOrDefault("start");
        var length = r.GetValueOrDefault("length");
        var last = r.GetValueOrDefault("last");
        return (Whole(last, 1) != null && start == null && length == null) ||
            (Whole(start, 0) is long s && Whole(length, 1) is long n && last == null &&
                s <= Util.SdkUtility.MaxSafeInteger - n + 1);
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
