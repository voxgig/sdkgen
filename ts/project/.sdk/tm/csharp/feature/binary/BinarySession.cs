// ProjectName SDK binary feature: upload sessions - Send() is a loop over the
// entity's own operations, reading the offset and appending from it in
// chunks, each one run of the pipeline; the dialect's plugin says what goes
// on the wire.

using System.Globalization;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

// What the SDK knows of one session, kept for as long as its entity instance
// lives: where the create said it is, and how far it has gone.
internal sealed class BinarySessionState
{
    public string? Location;
    public string? Origin;
    public long? Size;
    public long? Offset;
    public string? Sha256;
    public bool Resumed;
    public int? Refused;
}

internal sealed class BinarySessions
{
    private const long Chunk = 8388608;
    private const long Attempts = 5;
    private const long ProgressInterval = 100;
    private const string TokenKind = "session";

    // The least a server may hold an append to while more than that is left.
    private const long AppendFloor = 1024;

    private static readonly Regex DigestForm = new("^[A-Za-z0-9+/]{43}=$");

    private static readonly Dictionary<string, string> Plugin = new()
    {
        ["tus"] = "session-tus",
        ["ietf"] = "session-rufh",
    };

    private readonly BinaryFeature _feature;
    private readonly ConditionalWeakTable<object, BinarySessionState> _state = new();

    public BinarySessions(BinaryFeature feature)
    {
        _feature = feature;
    }

    public BinarySessionState State(object entity) => _state.GetValue(entity, _ => new BinarySessionState());

    // Built per call: it holds the entity only as long as the call does.
    public IBinarySessionDriver Driver(ProjectNameEntityBase entity, BinarySessionDef def) =>
        new Driver_(this, entity, def);

    private sealed class Driver_ : IBinarySessionDriver
    {
        private readonly BinarySessions _sessions;
        private readonly ProjectNameEntityBase _entity;
        private readonly BinarySessionDef _def;

        public Driver_(BinarySessions sessions, ProjectNameEntityBase entity, BinarySessionDef def)
        {
            _sessions = sessions;
            _entity = entity;
            _def = def;
        }

        public IEntity Send(object? source, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl) =>
            _sessions.Send(_entity, _def, source, opts, ctrl);

        public Dictionary<string, object?> Token() => _sessions.Token(_entity, _def);

        public IEntity Resume(object? token) => _sessions.Resume(_entity, _def, token);
    }

    // A create of a session entity says where the session is.
    public void Done(Context ctx)
    {
        if ("create" != ctx.Op?.Name || ctx.Entity is not IBinarySession || ctx.Result == null ||
            !ctx.Result.Ok)
        {
            return;
        }
        var state = State(ctx.Entity);
        var url = ctx.Spec?.Url ?? "";
        var location = Response.HeaderValue(ctx.Result.Headers, "location");
        if (Uri.TryCreate(url, UriKind.Absolute, out var from))
        {
            state.Origin = OriginOf(from);
            if ("" != location && Uri.TryCreate(from, location, out var to))
            {
                state.Location = to.AbsoluteUri;
                // The session keeps this URL, so its mask outlives the call that met it.
                if (OriginOf(to) != state.Origin)
                {
                    Capability(ctx, new() { ["url"] = state.Location });
                }
            }
        }
    }

    private static bool Whole(object? n, out long value)
    {
        value = n switch
        {
            int i => i,
            long l => l,
            double d when double.IsFinite(d) && d == Math.Truncate(d) && Math.Abs(d) <= SdkUtility.MaxSafeInteger =>
                (long)d,
            decimal m when m == decimal.Truncate(m) && Math.Abs(m) <= SdkUtility.MaxSafeInteger => (long)m,
            _ => -1,
        };
        return 0 <= value && value <= SdkUtility.MaxSafeInteger && n is int or long or double or decimal;
    }

    private static long? WholeOf(object? n) => Whole(n, out var v) ? v : null;

    private static bool Scalar(object? val) => val is null or IConvertible;

    private static string OriginOf(Uri url) => url.Scheme + "://" + url.Authority;

    // The URL is on an origin the entity's operations go to: the client's base,
    // or a server that one of them declares.
    private static bool OwnOrigin(Context ctx, string entity, Uri url)
    {
        var ops = StructUtils.GetPath(ctx.Config, new List<object?> { "entity", entity, "op" })
            as Dictionary<string, object?>;
        var servers = (ops ?? new Dictionary<string, object?>()).Values
            .SelectMany(op => StructUtils.GetProp(op, "points") as List<object?> ?? new List<object?>())
            .SelectMany(point => StructUtils.GetProp(point, "servers") as List<object?> ?? new List<object?>());
        return SdkUtility.ApiOrigin(ctx, url.AbsoluteUri, new Dictionary<string, object?>
        {
            ["origins"] = servers.Select(server => (object?)SdkUtility.ServerUrl(ctx, server).Url).ToList(),
        });
    }

    // The API's own origin, or a host the hosts option names.
    private static bool Reachable(Context ctx, bool own, Uri url)
    {
        if (own)
        {
            return true;
        }
        var hosts = SdkUtility.TransferHosts(ctx);
        return hosts.Contains(url.Host.ToLowerInvariant()) || hosts.Contains(url.Authority.ToLowerInvariant());
    }

    private static ProjectNameError Coded(Context ctx, string code, string message, int status)
    {
        var err = ctx.MakeError(code, message);
        err.Status = status;
        return err;
    }

    private static ProjectNameError Gone(Context ctx, int status) => Coded(ctx, "binary_session_expired",
        "The upload session is gone (HTTP " + status + "): it expired or was abandoned; open a new one.", status);

    private static ProjectNameError Unfit(Context ctx) => Coded(ctx, "binary_session_conflict",
        "The session answered an offset or a length that does not fit a safe integer.", 409);

    private static ProjectNameError Conflict(Context ctx, string why) =>
        Coded(ctx, "binary_session_conflict", "The session " + why + ".", 409);

    internal static ProjectNameError Spent(Context ctx) => ctx.MakeError("binary_source_spent",
        "A stream source is read once: an append that failed after its bytes left cannot be sent again. " +
        "Send a source that can be read again (bytes or a file) to resume.");

    private static int StatusOf(Exception err) => err is ProjectNameError sdk ? sdk.Status : -1;

    private static string? CodeOf(Exception err) => (err as ProjectNameError)?.Code;

    // An answer with the whole size and no Upload-Complete is taken as
    // complete, as an answer of ?1 is.
    private static bool CompletesLast(bool signals, bool? confirms) => !signals || false != confirms;

    public Dictionary<string, object?> Token(ProjectNameEntityBase entity, BinarySessionDef def)
    {
        var state = State(entity);
        var record = entity.Data() as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        var match = new Dictionary<string, object?>();
        if (record.GetValueOrDefault("id") is { } id)
        {
            match["id"] = id;
        }
        // Resume() takes no list and no map in a token's match.
        foreach (var kv in entity.Match() as Dictionary<string, object?> ?? new Dictionary<string, object?>())
        {
            if (Scalar(kv.Value))
            {
                match[kv.Key] = kv.Value;
            }
        }
        var token = new Dictionary<string, object?>
        {
            ["binary$"] = TokenKind,
            ["entity"] = entity.GetName(),
            ["dialect"] = def.Dialect,
            ["match"] = match,
            ["offset"] = state.Offset is { } at && 0 <= at ? at : 0L,
        };
        var size = state.Size ?? WholeOf(record.GetValueOrDefault("size"));
        if (size != null)
        {
            token["size"] = size;
        }
        if (state.Location != null)
        {
            token["url"] = state.Location;
        }
        if (state.Sha256 != null && state.Offset != null)
        {
            token["sha256"] = state.Sha256;
        }
        if (state.Refused != null)
        {
            token["refused"] = state.Refused;
        }
        Capability(entity.SessionContext(), token);
        return token;
    }

    public IEntity Resume(ProjectNameEntityBase entity, BinarySessionDef def, object? given)
    {
        var ctx = entity.SessionContext();
        ProjectNameError Invalid(string why) => ctx.MakeError("binary_resume_invalid", "The resume token " + why + ".");
        if (given is not IDictionary<string, object?> map ||
            new Dictionary<string, object?>(map) is not { } token || !TokenKind.Equals(token.GetValueOrDefault("binary$")))
        {
            throw Invalid("is not an upload session's");
        }
        if (!entity.GetName().Equals(token.GetValueOrDefault("entity")) ||
            !def.Dialect.Equals(token.GetValueOrDefault("dialect")))
        {
            throw Invalid("is for another entity or dialect");
        }
        if (token.GetValueOrDefault("match") is not IDictionary<string, object?> match ||
            !match.Values.All(Scalar))
        {
            throw Invalid("names no record");
        }
        var sized = token.TryGetValue("size", out var rawSize) && rawSize != null;
        if (!Whole(token.GetValueOrDefault("offset"), out var offset) || (sized && !Whole(rawSize, out _)))
        {
            throw Invalid("holds no whole offset and size");
        }
        long? size = sized ? WholeOf(rawSize) : null;
        if (size != null && size < offset)
        {
            throw Invalid("holds an offset past its size");
        }
        var sha = token.GetValueOrDefault("sha256");
        if (sha != null && !(sha is string text && DigestForm.IsMatch(text)))
        {
            throw Invalid("holds a digest that is not a SHA-256 value");
        }
        if (token.GetValueOrDefault("refused") != null)
        {
            throw Invalid("is of an upload that was refused: open a new one");
        }
        Uri? url = null;
        if (token.GetValueOrDefault("url") is { } rawUrl)
        {
            if (rawUrl is not string urlText || !Uri.TryCreate(urlText, UriKind.Absolute, out url) ||
                ("http" != url.Scheme && "https" != url.Scheme))
            {
                throw Invalid("holds a session URL that is not http or https");
            }
            if ("" != url.UserInfo)
            {
                throw Invalid("holds a session URL with credentials in it");
            }
            if (!Reachable(ctx, OwnOrigin(ctx, entity.GetName(), url), url))
            {
                throw Invalid("holds a session URL on an origin this client does not reach");
            }
        }
        var copy = new Dictionary<string, object?>(token);
        Capability(ctx, copy);

        var next = (ProjectNameEntityBase)entity.Make();
        next.Match(new Dictionary<string, object?>(match));
        next.Data(new Dictionary<string, object?>(match));
        var state = State(next);
        state.Offset = offset;
        state.Size = size;
        state.Sha256 = sha as string;
        state.Location = url?.AbsoluteUri;
        state.Origin = url == null ? null : OriginOf(url);
        state.Resumed = true;
        return next;
    }

    public IEntity Send(ProjectNameEntityBase entity, BinarySessionDef def, object? source,
        Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        var ctx = entity.SessionContext();
        var name = Plugin.GetValueOrDefault(def.Dialect);
        var dialect = name == null ? null : _feature.Dialect(name);
        if (dialect == null)
        {
            throw ctx.MakeError("binary_feature_inactive", "Send() needs the binary feature's " +
                (name ?? "session") + " plugin, which this SDK does not have active.");
        }
        _feature.AllowedWrite(ctx);

        var state = State(entity);
        Origins(ctx, state);

        var src = source switch
        {
            BinarySourceBase given => given,
            byte[] bytes => BinarySource.Bytes(bytes),
            ReadOnlyMemory<byte> memory => BinarySource.Bytes(memory),
            string text => BinarySource.Bytes(text),
            _ => null,
        };
        if (src == null)
        {
            throw ctx.MakeError("binary_source_refused", "Send() takes bytes, a string or a source built " +
                "by BinarySource.");
        }
        var cursor = new SourceCursor(src);
        try
        {
            return Loop(entity, def, dialect, state, cursor, opts, ctrl);
        }
        finally
        {
            cursor.Release();
        }
    }

    private IEntity Loop(ProjectNameEntityBase entity, BinarySessionDef def, IBinarySessionDialect dialect,
        BinarySessionState state, SourceCursor cursor, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl)
    {
        var ctx = entity.SessionContext();
        if (state.Refused != null)
        {
            throw Conflict(ctx, "ended with HTTP " + state.Refused + " and takes no more bytes: open a new one");
        }
        var options = _feature.Options().GetValueOrDefault("session") as Dictionary<string, object?>;
        var attempts = SdkUtility.NumericOption(options?.GetValueOrDefault("attempts"), Attempts, 1);
        var chunk = SdkUtility.NumericOption(opts?.GetValueOrDefault("chunk"),
            SdkUtility.NumericOption(options?.GetValueOrDefault("chunk"), Chunk, 1), 1);
        var signals = dialect.Signals;

        var progress = ctrl?.GetValueOrDefault("progress") as Action<Dictionary<string, object?>>;
        long last = 0;
        long attempt = 1;
        void Report(long offset, long size, bool final = false)
        {
            var now = Environment.TickCount64;
            if (progress != null && (final || ProgressInterval <= now - last))
            {
                last = now;
                // A report to the caller never changes the upload it reports on.
                try
                {
                    progress(new Dictionary<string, object?>
                    {
                        ["slot"] = "",
                        ["direction"] = "write",
                        ["count"] = offset,
                        ["total"] = size,
                        ["attempt"] = attempt,
                        ["restarted"] = 1 < attempt,
                    });
                }
                catch (Exception)
                {
                }
            }
        }

        var first = ReadOffset(entity, def, dialect, ctrl);
        var known = new[] { WholeOf(opts?.GetValueOrDefault("size")), cursor.Source.Size, state.Size, first.Size }
            .Where(n => n != null && 0 <= n).Select(n => n!.Value).ToList();
        if (0 == known.Count)
        {
            throw ctx.MakeError("binary_source_refused", "Send() needs the size of what it sends: give a " +
                "source that knows it, or the size option.");
        }
        var size = known[0];
        if (known.Any(n => n != size))
        {
            throw state.Resumed
                ? ctx.MakeError("binary_resume_invalid", "The source is not the file the session holds: " +
                    "their sizes differ.")
                : ctx.MakeError("binary_source_refused", "The source's size, the size option and the " +
                    "session's size do not agree.");
        }
        if (size < first.Offset)
        {
            throw Conflict(ctx, "answered an offset past the size of the upload");
        }
        if (first.Limit is { } limit)
        {
            if (limit < AppendFloor && limit < size - first.Offset)
            {
                throw Conflict(ctx, "limits an append to " + limit + " bytes, below the least this SDK sends (" +
                    AppendFloor + ")");
            }
            chunk = Math.Min(chunk, limit);
        }
        state.Size = size;

        Verify(ctx, state, cursor, first.Offset);
        cursor.CheckEmpty(ctx, ctrl?.GetValueOrDefault("signal") as CancellationToken? ?? CancellationToken.None);

        var offset = first.Offset;
        var acked = offset;
        var sent = offset;
        long failures = 0;
        long rewinds = 0;
        var complete = false;

        // An offset the server states: whole, within what was sent and the
        // size; one behind what it acknowledged is a rewind, which no later
        // success forgives.
        long Stated((long? Value, bool Fits) told)
        {
            if (!told.Fits)
            {
                throw Unfit(ctx);
            }
            if (told.Value is not { } at || size < at || Math.Max(sent, acked) < at)
            {
                throw Conflict(ctx, "answered an offset past the bytes sent or the size of the upload");
            }
            if (at < acked)
            {
                rewinds++;
                if (attempts <= rewinds)
                {
                    throw Conflict(ctx, "moved its offset back behind bytes it had acknowledged, more often " +
                        "than the attempts option allows");
                }
            }
            acked = Math.Max(acked, at);
            return at;
        }
        // The server's word completes an upload at its last byte, and refuses one before it.
        void Judge(bool? said)
        {
            if (true == said && offset < size)
            {
                throw Conflict(ctx, "marked the upload complete before its last byte");
            }
            complete = offset == size && (!signals || true == said);
        }
        void Settle(long at)
        {
            offset = at;
            state.Offset = at;
            state.Sha256 = cursor.Prefix != null && cursor.Prefix.Settle(ctx, cursor, at) ? cursor.Prefix.Digest() : null;
            if (state.Sha256 == null)
            {
                cursor.Prefix = null;
            }
        }
        void Reread()
        {
            var read = ReadOffset(entity, def, dialect, ctrl);
            Settle(Stated((read.Offset, true)));
            Judge(read.Complete);
        }
        Judge(signals ? first.Complete : null);

        while (!complete)
        {
            var length = Math.Min(chunk, size - offset);
            var end = offset + length;
            var final = end == size;
            sent = Math.Max(sent, end);
            var transfer = _feature.SessionTransfer(dialect.Dialect, "append",
                dialect.AppendHeaders(offset, length, final));
            try
            {
                Append(entity, def, transfer, cursor, offset, length, ctrl);
            }
            catch (Exception err)
            {
                if ("request_aborted" == CodeOf(err) ||
                    (ctrl?.GetValueOrDefault("signal") is CancellationToken signal && signal.IsCancellationRequested))
                {
                    throw;
                }
                var status = StatusOf(err);
                // The upload is whole, and what it was for refused it: no append changes that.
                if (400 <= status && signals && true == dialect.CompleteOf(Answer(transfer)))
                {
                    state.Refused = status;
                    throw;
                }
                if (404 == status || 410 == status)
                {
                    throw Gone(ctx, status);
                }
                if (!cursor.Replayable)
                {
                    cursor.Failed = true;
                    if ("binary_source_spent" == CodeOf(err))
                    {
                        throw;
                    }
                    throw Spent(ctx);
                }
                failures++;
                attempt++;
                if (attempts <= failures)
                {
                    throw;
                }
                Reread();
                continue;
            }

            var answer = Answer(transfer);
            var moved = dialect.OffsetOf(answer);
            var confirms = signals ? dialect.CompleteOf(answer) : null;
            // An answer that says only whether the upload is complete took the whole append.
            if (moved.Fits && moved.Value == null && !final && confirms != null)
            {
                moved = (end, true);
            }
            if (moved.Fits && moved.Value == null)
            {
                if (!(signals && final))
                {
                    throw Conflict(ctx, "answered an append without the offset it reached");
                }
                if (true != confirms)
                {
                    Reread();
                    if (!complete)
                    {
                        throw Conflict(ctx, "did not confirm the upload complete");
                    }
                    break;
                }
                moved = (size, true);
            }
            var was = offset;
            Settle(Stated(moved));
            if (true == confirms)
            {
                Judge(confirms);
            }
            if (final && offset == size)
            {
                if (CompletesLast(signals, confirms))
                {
                    complete = true;
                }
                else
                {
                    Reread();
                    if (!complete)
                    {
                        throw Conflict(ctx, "did not confirm the upload complete");
                    }
                }
            }
            else if (offset <= was)
            {
                failures++;
                attempt++;
                if (attempts <= failures)
                {
                    throw Conflict(ctx, "took no bytes of an append, more often than the attempts option allows");
                }
                continue;
            }
            else
            {
                failures = 0;
            }
            Report(offset, size);
        }

        Report(offset, size, true);
        return entity;
    }

    // A source that can be read from its start must begin with the bytes the
    // session already holds, as far as a digest of them was kept.
    private static void Verify(Context ctx, BinarySessionState state, SourceCursor cursor, long offset)
    {
        cursor.Prefix = new Prefix();
        if (state.Sha256 != null && state.Offset is { } kept && cursor.Replayable)
        {
            if (!cursor.Prefix.Settle(ctx, cursor, kept) || state.Sha256 != cursor.Prefix.Digest())
            {
                throw ctx.MakeError("binary_resume_invalid", "The source is not the file the session holds: " +
                    "its first " + kept + " bytes differ.");
            }
        }
        state.Offset = offset;
        state.Sha256 = cursor.Prefix.Settle(ctx, cursor, offset) ? cursor.Prefix.Digest() : null;
        if (state.Sha256 == null)
        {
            cursor.Prefix = null;
        }
    }

    // A session URL is a capability and no request follows it. One on another
    // origin refuses the session unless the hosts option names its host.
    private static void Origins(Context ctx, BinarySessionState state)
    {
        if (state.Location == null || !Uri.TryCreate(state.Location, UriKind.Absolute, out var url))
        {
            return;
        }
        if (!Reachable(ctx, OriginOf(url) == state.Origin, url))
        {
            throw ctx.MakeError("binary_redirect_refused", "The upload session is on another origin, which no " +
                "append reaches unless the binary feature's hosts option names it.");
        }
    }

    private static void Capability(Context ctx, Dictionary<string, object?> token)
    {
        if (ctx.Utility?.CleanAdd is not { } add)
        {
            return;
        }
        if (token.GetValueOrDefault("url") is string url)
        {
            SdkUtility.CapabilityForms(ctx, new Uri(url)).ForEach(form => add(ctx, form));
        }
        if (token.GetValueOrDefault("match") is IDictionary<string, object?> match)
        {
            foreach (var value in match.Values.OfType<string>())
            {
                add(ctx, value);
            }
        }
    }

    private sealed record Read_(long Offset, long? Size, long? Limit, bool? Complete);

    private static Dictionary<string, object?> Ctrl(Dictionary<string, object?>? ctrl,
        Dictionary<string, object?> transfer)
    {
        var merged = ctrl == null ? new Dictionary<string, object?>() : new Dictionary<string, object?>(ctrl);
        merged.Remove("progress");
        merged["transfer"] = transfer;
        return merged;
    }

    private static Dictionary<string, object?> Answer(Dictionary<string, object?> transfer) =>
        (transfer.GetValueOrDefault("session") as Dictionary<string, object?>)?.GetValueOrDefault("answer")
            as Dictionary<string, object?> ?? new Dictionary<string, object?>();

    private Read_ ReadOffset(ProjectNameEntityBase entity, BinarySessionDef def, IBinarySessionDialect dialect,
        Dictionary<string, object?>? ctrl)
    {
        var transfer = _feature.SessionTransfer(dialect.Dialect, "offset", dialect.OffsetHeaders());
        try
        {
            Run(entity, def.Offset, new Dictionary<string, object?>(), Ctrl(ctrl, transfer));
        }
        catch (Exception err) when (StatusOf(err) is 404 or 410)
        {
            throw Gone(entity.SessionContext(), StatusOf(err));
        }
        var answer = Answer(transfer);
        var record = entity.Data() as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        var told = dialect.OffsetOf(answer);
        var stated = dialect.SizeOf(answer);
        if (!told.Fits || !stated.Fits)
        {
            throw Unfit(entity.SessionContext());
        }
        return new Read_(told.Value ?? WholeOf(record.GetValueOrDefault("offset")) ?? 0L,
            stated.Value ?? WholeOf(record.GetValueOrDefault("size")),
            dialect.LimitOf(answer), dialect.CompleteOf(answer));
    }

    private static void Append(ProjectNameEntityBase entity, BinarySessionDef def,
        Dictionary<string, object?> transfer, SourceCursor cursor, long offset, long length,
        Dictionary<string, object?>? ctrl)
    {
        transfer["total"] = length;
        var body = new SliceSource(cursor, offset, length);
        Run(entity, def.Append, new Dictionary<string, object?> { ["$body"] = body }, Ctrl(ctrl, transfer));
    }

    private static object? Run(ProjectNameEntityBase entity, string op, Dictionary<string, object?> args,
        Dictionary<string, object?> ctrl) => op switch
    {
        "load" => entity.Load(args, ctrl),
        "create" => entity.Create(args, ctrl),
        "update" => entity.Update(args, ctrl),
        "patch" => entity.Patch(args, ctrl),
        _ => throw Helpers.UnsupportedOp(op, entity.GetName()),
    };

    // The record a session transfer's answer leaves for the driver.
    public static void SessionAnswer(Dictionary<string, object?>? transfer, object? headers)
    {
        if (transfer?.GetValueOrDefault("session") is not Dictionary<string, object?> session)
        {
            return;
        }
        var plain = new Dictionary<string, object?>();
        if (headers is IDictionary<string, object?> map)
        {
            foreach (var kv in map)
            {
                plain[kv.Key.ToLowerInvariant()] = Convert.ToString(kv.Value, CultureInfo.InvariantCulture);
            }
        }
        session["answer"] = plain;
    }
}

// A running SHA-256 of a source's bytes from its start: the digest at the
// last offset the server stated, and the bytes read in order beyond it. A
// running hash cannot be copied here, so an offset behind what was read is
// hashed again from the start.
internal sealed class Prefix
{
    private readonly object _lock = new();
    private IncrementalHash _run = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
    private long _runAt;
    private string _digest = Convert.ToBase64String(SHA256.HashData(Array.Empty<byte>()));

    public void Feed(long at, byte[] chunk)
    {
        lock (_lock)
        {
            if (at <= _runAt && _runAt < at + chunk.LongLength)
            {
                _run.AppendData(chunk, (int)(_runAt - at), (int)(at + chunk.LongLength - _runAt));
                _runAt = at + chunk.LongLength;
            }
        }
    }

    // The digest moves to a stated offset; false when the bytes up to it
    // cannot be read again.
    public bool Settle(Context ctx, SourceCursor cursor, long offset)
    {
        lock (_lock)
        {
            if (offset != _runAt)
            {
                if (!cursor.Replayable)
                {
                    return false;
                }
                _run.Dispose();
                _run = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                _runAt = 0;
                foreach (var chunk in cursor.Source.OpenAt(ctx, 0))
                {
                    var n = (int)Math.Min(chunk.LongLength, Math.Max(0, offset - _runAt));
                    _run.AppendData(chunk, 0, n);
                    _runAt += n;
                    if (offset <= _runAt)
                    {
                        break;
                    }
                }
                if (offset != _runAt)
                {
                    return false;
                }
            }
            _digest = Convert.ToBase64String(_run.GetCurrentHash());
            return true;
        }
    }

    public string Digest()
    {
        lock (_lock)
        {
            return _digest;
        }
    }
}

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails. The transport may read
// a body on another thread, so the cursor's place is held under a lock.
internal sealed class SourceCursor
{
    public readonly BinarySourceBase Source;
    public Prefix? Prefix;
    public bool Failed;
    private readonly object _lock = new();
    private IEnumerator<byte[]>? _reader;
    private byte[]? _pending;
    private long _at;

    public SourceCursor(BinarySourceBase source)
    {
        Source = source;
    }

    public bool Replayable => Source.Replayable;

    public IEnumerable<byte[]> Read(Context ctx, long start, long length)
    {
        var left = length;
        if (Replayable)
        {
            foreach (var chunk in Source.OpenAt(ctx, start))
            {
                if (left <= 0)
                {
                    break;
                }
                var part = chunk.LongLength > left ? chunk.AsSpan(0, (int)left).ToArray() : chunk;
                Prefix?.Feed(start + length - left, part);
                left -= part.LongLength;
                yield return part;
            }
        }
        else
        {
            while (0 < left)
            {
                byte[]? chunk;
                lock (_lock)
                {
                    if (_reader == null && !Failed)
                    {
                        _reader = Source.OpenAt(ctx, start).GetEnumerator();
                        _at = start;
                    }
                    if (Failed || start + length - left != _at)
                    {
                        throw BinarySessions.Spent(ctx);
                    }
                    chunk = _pending;
                    _pending = null;
                    if (chunk == null)
                    {
                        chunk = _reader!.MoveNext() ? _reader.Current : null;
                    }
                    if (chunk != null)
                    {
                        if (chunk.LongLength > left)
                        {
                            _pending = chunk.AsSpan((int)left).ToArray();
                            chunk = chunk.AsSpan(0, (int)left).ToArray();
                        }
                        Prefix?.Feed(_at, chunk);
                        _at += chunk.LongLength;
                    }
                }
                if (chunk == null)
                {
                    break;
                }
                left -= chunk.LongLength;
                yield return chunk;
            }
        }
        if (0 < left)
        {
            throw ctx.MakeError("binary_source_refused", "The source ended " + left +
                " bytes before the size the session was given.");
        }
    }

    // No append reads a source that declares no bytes: what it gives is seen here.
    public void CheckEmpty(Context ctx, CancellationToken signal)
    {
        if (0 != Source.Size)
        {
            return;
        }
        var plan = new BodyPlan(new List<object> { Source }, null);
        try
        {
            SdkUtility.ReadOut(ctx, plan.Open(ctx), signal);
        }
        finally
        {
            plan.Release();
        }
    }

    // The caller's source is let go: its reader closed, a stream disposed.
    public void Release()
    {
        IEnumerator<byte[]>? reader;
        lock (_lock)
        {
            reader = _reader;
            _reader = null;
            Failed = true;
        }
        try
        {
            reader?.Dispose();
        }
        catch (Exception)
        {
        }
        try
        {
            Source.Release();
        }
        catch (Exception)
        {
        }
    }
}

// One append's share of a source. It releases nothing of its own, so a
// request that ends never lets the caller's stream go between appends.
internal sealed class SliceSource : BinarySourceBase
{
    private readonly SourceCursor _cursor;
    private readonly long _start;
    private readonly long _length;

    public SliceSource(SourceCursor cursor, long start, long length)
        : base("bytes", null, cursor.Source.Type)
    {
        _cursor = cursor;
        _start = start;
        _length = length;
    }

    public override long? Size => _length;

    public override bool Replayable => _cursor.Replayable;

    public override IEnumerable<byte[]> Open(Context ctx) => _cursor.Read(ctx, _start, _length);
}
