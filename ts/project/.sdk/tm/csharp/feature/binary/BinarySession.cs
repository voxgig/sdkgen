// ProjectName SDK binary feature: upload sessions - Send() is a loop that reads
// the offset and appends from it in chunks, whichever way the session is
// reached. An entity's own operations reach one, each request one run of the
// pipeline; the dialect's plugin says what goes on the wire.

using System.Globalization;
using System.Runtime.CompilerServices;
using System.Runtime.ExceptionServices;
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

    // Of an upload in parts: its record's key, the arguments that found the record, and
    // what of the body that opened it another operation requires as well.
    public string? Of;
    public Dictionary<string, object?>? Given;
    public Dictionary<string, object?>? Sent;

    // The size of each part but the last, and what the completion lists of each.
    public long? Part;
    public List<object?>? Parts;

    // What Send() resolved to, once the upload is complete.
    public ProjectNameEntityBase? Answer;
}

// Where a session says it is. An offset is `Own` where the SDK counted it,
// which says nothing of a lost answer.
internal sealed record BinaryRead(long Offset, long? Size = null, long? Limit = null, bool? Complete = null,
    bool Own = false);

// What an append's answer says of the session: its offset, as a dialect reads
// it; its refusal as `Err`, and as `After` the time that the refusal asks to wait.
internal sealed record BinarySaid((long? Value, bool Fits) Offset, bool? Complete = null, Exception? Err = null,
    string? After = null);

// How the loop reaches a session.
internal interface IBinarySessionWay
{
    Context Ctx { get; }

    // The call that the loop runs for, as its messages name it.
    string Call { get; }

    // Whether the dialect says when an upload is complete.
    bool Signals { get; }

    // Each append but the last is a multiple of this, and none is over Most.
    long Grain => 1;
    long Most => long.MaxValue;

    // False where the dialect has no empty append.
    bool Empty => true;

    // The size of each append but the last, or null where the way has no say in it.
    long? Cut(long size, long chunk) => null;

    BinaryRead Offset();

    BinarySaid Append(SourceCursor cursor, long offset, long length, bool last);

    // Told of each offset that the loop goes on from.
    void Keep(BinarySessionState state)
    {
    }
}

internal sealed class BinarySessions
{
    private const long Chunk = 8388608;
    internal const long Attempts = 5;
    internal const string TokenKind = "session";

    // The dialect of an upload whose session is an entity of numbered parts.
    internal const string PartsDialect = "parts";
    private const string PartsPlugin = "session-parts";

    // What the path of a value holds before a name, where the value is a header's.
    internal const string Header = "header:";

    // The least a server may hold an append to while more than that is left.
    private const long AppendFloor = 1024;

    internal static readonly Regex DigestForm = new("^[A-Za-z0-9+/]{43}=\\z");

    // The codes of what the SDK itself refuses, which no second try mends.
    private static readonly Regex RefusalCode = new("^(?:binary|cost|fetch|hmac|spec|url)_");

    private static readonly Dictionary<string, string> Plugins = new()
    {
        ["tus"] = "session-tus",
        ["ietf"] = "session-rufh",
        ["graph"] = "session-graph",
        ["google"] = "session-google",
    };

    private readonly BinaryFeature _feature;
    private readonly ConditionalWeakTable<object, BinarySessionState> _state = new();

    public BinarySessions(BinaryFeature feature)
    {
        _feature = feature;
    }

    // The plugin that speaks a dialect, null for one that this SDK does not know.
    internal static string? Plugin(object? dialect) =>
        dialect is string name ? Plugins.GetValueOrDefault(name) : null;

    public BinarySessionState State(object entity) => _state.GetValue(entity, _ => new BinarySessionState());

    private BinarySessionState Keep(object entity, BinarySessionState state)
    {
        _state.AddOrUpdate(entity, state);
        return state;
    }

    // An upload in parts counts for itself, and its plugin says of which record.
    private BinarySessionState StateOf(ProjectNameEntityBase entity, BinarySessionDef def, string what)
    {
        var state = State(entity);
        return PartsDialect != def.Dialect ? state : Keep(entity, Parts(entity, what).Counted(entity, state));
    }

    private static ProjectNameError Inactive(ProjectNameEntityBase entity, string what, string? name) =>
        entity.SessionContext().MakeError("binary_feature_inactive", what + " needs the binary feature's " +
            (name ?? "session") + " plugin, which this SDK does not have active.");

    private IBinaryPartsPlugin Parts(ProjectNameEntityBase entity, string what) =>
        _feature.PartsPlugin ?? throw Inactive(entity, what, PartsPlugin);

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

    // The value at a path of an answer: in its record, or among its headers.
    internal static object? ValueAt(object? path, object? record, object? headers)
    {
        if (path is not string text || "" == text)
        {
            return null;
        }
        if (text.StartsWith(Header, StringComparison.Ordinal))
        {
            var value = Response.HeaderValue(headers, text.Substring(Header.Length));
            return "" == value ? null : value;
        }
        return text.Split('.').Aggregate(record, (at, name) => StructUtils.GetProp(at, name));
    }

    internal static string KeyHeader(Context ctx) =>
        SdkOption.FeatureOption(ctx, "idempotency", "header") is string { Length: > 0 } name ? name : "Idempotency-Key";

    // What the caller's control says to a call that the SDK makes for another one:
    // all but what is that one's own, such as its idempotency key.
    internal static Dictionary<string, object?> InnerCtrl(Context ctx, Dictionary<string, object?>? ctrl)
    {
        var passed = ctrl == null ? new Dictionary<string, object?>() : new Dictionary<string, object?>(ctrl);
        foreach (var own in new[] { "accept", "explain", "progress", "transfer", "heard" })
        {
            passed.Remove(own);
        }
        if (SdkUtility.HeaderMap(passed.GetValueOrDefault("headers")) is { } named)
        {
            var headers = new Dictionary<string, object?>(named);
            SdkUtility.DropHeaders(headers, new List<string> { KeyHeader(ctx) });
            passed["headers"] = headers;
        }
        return passed;
    }

    // An instance with an entity's record and match, which a call changes in its place.
    internal static ProjectNameEntityBase CopyOf(ProjectNameEntityBase entity)
    {
        var copy = (ProjectNameEntityBase)entity.Make();
        IEntity from = entity;
        ((IEntity)copy).Hold(StructUtils.Clone(from.HeldData()), StructUtils.Clone(from.HeldMatch()));
        return copy;
    }

    // Whether an error is a refusal of the SDK's own.
    internal static bool Refusal(Exception err) => err is ProjectNameError sdk && RefusalCode.IsMatch(sdk.Code);

    // A call that is one of a loop's says what it was answered, and a create of a
    // session entity where the session is.
    public void Done(Context ctx)
    {
        if (ctx.Ctrl?.Heard is { } heard)
        {
            heard.Sent = ctx.Out.GetValueOrDefault("fetchdef") != null;
            heard.Status = ctx.Result?.Status ?? -1;
            heard.Record = ctx.Result?.Resdata;
            heard.Headers = ctx.Response?.Headers;
        }
        if (ctx.Entity is not IBinarySession || ctx.Result == null || !ctx.Result.Ok)
        {
            return;
        }
        if (PartsDialect.Equals(StructUtils.GetPath(ctx.Config,
            new List<object?> { "entity", ctx.Entity.GetName(), "session", "dialect" })))
        {
            if (_feature.PartsPlugin is { } parts)
            {
                Keep(ctx.Entity, parts.Found(ctx, State(ctx.Entity)));
            }
            return;
        }
        if ("create" != ctx.Op?.Name || SdkUtility.ReadUrl(null, ctx.Spec?.Url) is not { } from)
        {
            return;
        }
        var state = State(ctx.Entity);
        state.Origin = SdkUtility.OriginOf(from.AbsoluteUri);
        var location = Response.HeaderValue(ctx.Result.Headers, "location");
        if ("" != location && SdkUtility.ReadUrl(from, location) is { } to)
        {
            state.Location = to.AbsoluteUri;
            // The session keeps this URL, so its mask outlives the call that met it.
            if (!SdkUtility.SameOrigin(from, to))
            {
                Capability(ctx, new() { ["url"] = state.Location });
            }
        }
    }

    internal static bool Whole(object? n, out long value)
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

    internal static long? WholeOf(object? n) => Whole(n, out var v) ? v : null;

    private static bool Scalar(object? val) => val is null or IConvertible;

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
    private static bool Reachable(Context ctx, bool own, Uri url) => own || SdkUtility.HostListed(ctx, url);

    private static ProjectNameError Coded(Context ctx, string code, string message, int status)
    {
        var err = ctx.MakeError(code, message);
        err.Status = status;
        return err;
    }

    // `sent` says that the file's last bytes went to the session before.
    private static ProjectNameError Gone(Context ctx, int status, bool sent) => Coded(ctx, "binary_session_expired",
        "The upload session is gone (HTTP " + status + "): it expired or was abandoned; open a new one." +
        (!sent ? "" : " The last bytes of the file had been sent to it, so the file may have arrived."), status);

    internal static ProjectNameError Unfit(Context ctx) => Conflict(ctx, "answered no offset that can be read, " +
        "or an offset or a length that does not fit a safe integer");

    internal static ProjectNameError Conflict(Context ctx, string why) =>
        Coded(ctx, "binary_session_conflict", "The session " + why + ".", 409);

    internal static ProjectNameError Spent(Context ctx) => ctx.MakeError("binary_source_spent",
        "A stream source is read once: an append that failed after its bytes left cannot be sent again. " +
        "Send a source that can be read again (bytes or a file) to resume.");

    private static int StatusOf(Exception err) => err is ProjectNameError sdk ? sdk.Status : -1;

    private static string? CodeOf(Exception err) => (err as ProjectNameError)?.Code;

    private static CancellationToken SignalOf(Dictionary<string, object?>? ctrl) =>
        ctrl?.GetValueOrDefault("signal") as CancellationToken? ?? CancellationToken.None;

    // An offset and the digest of the bytes before it, which belong together.
    private static (long? Offset, string? Sha256) Told(BinarySessionState state)
    {
        lock (state)
        {
            return (state.Offset, state.Sha256);
        }
    }

    public Dictionary<string, object?> Token(ProjectNameEntityBase entity, BinarySessionDef def)
    {
        var state = StateOf(entity, def, "Token()");
        if (PartsDialect == def.Dialect)
        {
            var (kept, key) = Parts(entity, "Token()").Token(entity, state);
            RegisterKey(entity.SessionContext(), key);
            return new Dictionary<string, object?>(kept)
            {
                ["binary$"] = TokenKind,
                ["entity"] = entity.GetName(),
                ["dialect"] = PartsDialect,
            };
        }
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
        var size = state.Size ?? WholeOf(record.GetValueOrDefault("size"));
        var (offset, sha256) = Told(state);
        var token = new Dictionary<string, object?>
        {
            ["binary$"] = TokenKind,
            ["entity"] = entity.GetName(),
            ["dialect"] = def.Dialect,
            ["match"] = match,
            ["offset"] = offset ?? 0L,
        };
        if (size != null)
        {
            token["size"] = size;
        }
        if (state.Location != null)
        {
            token["url"] = state.Location;
        }
        if (sha256 != null && offset != null)
        {
            token["sha256"] = sha256;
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
        if (SdkUtility.NameMap(given) is not { } token || !TokenKind.Equals(token.GetValueOrDefault("binary$")))
        {
            throw Invalid("is not an upload session's");
        }
        if (token.ContainsKey("slot"))
        {
            throw Invalid("is a binary slot's: give it to the slot's Put() as its resume option");
        }
        if (!entity.GetName().Equals(token.GetValueOrDefault("entity")) ||
            !def.Dialect.Equals(token.GetValueOrDefault("dialect")))
        {
            throw Invalid("is for another entity or dialect");
        }
        if (token.GetValueOrDefault("match") is not Dictionary<string, object?> match || !match.Values.All(Scalar))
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
        if (PartsDialect == def.Dialect)
        {
            var found = Parts(entity, "Resume()").Resume(entity, token, Invalid);
            RegisterKey(ctx, found.Key);
            Keep(found.Next, found.State);
            return found.Next;
        }
        Uri? url = null;
        if (token.GetValueOrDefault("url") is { } rawUrl)
        {
            url = SdkUtility.ReadUrl(null, rawUrl as string);
            if (url == null || ("http" != url.Scheme && "https" != url.Scheme))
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
        state.Origin = url == null ? null : SdkUtility.OriginOf(url.AbsoluteUri);
        state.Resumed = true;
        return next;
    }

    public IEntity Send(ProjectNameEntityBase entity, BinarySessionDef def, object? source,
        Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        var ctx = entity.SessionContext();
        var parts = PartsDialect == def.Dialect ? Parts(entity, "Send()") : null;
        var name = Plugin(def.Dialect);
        var dialect = name == null ? null : _feature.Dialect(name);
        if (parts == null && dialect == null)
        {
            throw Inactive(entity, "Send()", name);
        }
        _feature.AllowedWrite(ctx);

        var state = StateOf(entity, def, "Send()");
        Origins(ctx, state);

        var src = SdkUtility.AsSource(source);
        if (src == null)
        {
            throw ctx.MakeError("binary_source_refused", "Send() takes bytes, a string or a source built " +
                "by BinarySource.");
        }
        if (state.Answer != null)
        {
            new SourceCursor(src).Release();
            return state.Answer;
        }
        var transfer = _feature.NewTransfer("", "write", null, ctrl);
        Drive(parts != null ? parts.Way(new BinarySending(_feature, entity, state, src, transfer, ctrl))
            : new EntityWay(_feature, entity, def, dialect!, ctrl), state, src, transfer, opts, ctrl);
        (transfer["tick"] as Action<bool>)!(true);
        return state.Answer ?? entity;
    }

    // Sends a source to a session, however it is reached, and lets the source go.
    internal void Drive(IBinarySessionWay way, BinarySessionState state, BinarySourceBase source,
        Dictionary<string, object?> transfer, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        var cursor = new SourceCursor(source);
        try
        {
            Loop(way, state, cursor, transfer, opts, ctrl);
        }
        finally
        {
            cursor.Release();
        }
    }

    // The offset it holds, the furthest it sent, the furthest the server
    // acknowledged, and the failures and rewinds counted. The transfer is the whole
    // upload's: what it has moved is what was acknowledged.
    private void Loop(IBinarySessionWay way, BinarySessionState state, SourceCursor cursor,
        Dictionary<string, object?> transfer, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        var ctx = way.Ctx;
        if (state.Refused != null)
        {
            throw Conflict(ctx, "ended with HTTP " + state.Refused + " and takes no more bytes: open a new one");
        }
        var options = _feature.Options().GetValueOrDefault("session") as Dictionary<string, object?>;
        var attempts = SdkUtility.NumericOption(options?.GetValueOrDefault("attempts"), Attempts, 1);
        var chunk = SdkUtility.NumericOption(opts?.GetValueOrDefault("chunk"),
            SdkUtility.NumericOption(options?.GetValueOrDefault("chunk"), Chunk, 1), 1);
        var signals = way.Signals;
        var signal = SignalOf(ctrl);
        // Whether the session may hold the file's last bytes: they were sent to it.
        var tail = 1 <= state.Size && state.Size == state.Offset;

        BinaryRead ReadOffset()
        {
            try
            {
                return way.Offset();
            }
            catch (Exception err) when (StatusOf(err) is 404 or 410)
            {
                throw Gone(ctx, StatusOf(err), tail);
            }
        }

        var first = ReadOffset();
        var known = new[] { WholeOf(opts?.GetValueOrDefault("size")), cursor.Source.Size, state.Size, first.Size }
            .Where(n => n != null && 0 <= n).Select(n => n!.Value).ToList();
        if (0 == known.Count)
        {
            throw ctx.MakeError("binary_source_refused", way.Call + " needs the size of what it sends: give a " +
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
        chunk = Math.Min(chunk, way.Most);
        chunk = way.Cut(size, chunk) ?? Math.Max(way.Grain, chunk - chunk % way.Grain);
        state.Size = size;

        Verify(ctx, state, cursor, first.Offset);
        cursor.CheckEmpty(ctx, signal);
        way.Keep(state);

        var offset = first.Offset;
        var acked = offset;
        var sent = offset;
        long attempt = 1;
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
            var digest = cursor.Settled(ctx, at);
            offset = at;
            lock (state)
            {
                state.Offset = at;
                state.Sha256 = digest;
            }
            way.Keep(state);
        }
        void Reread()
        {
            var read = ReadOffset();
            Settle(Stated((read.Offset, true)));
            Judge(read.Complete);
            tail = offset == size || (read.Own && tail);
        }
        void Confirmed()
        {
            Reread();
            if (!complete)
            {
                throw Conflict(ctx, "did not confirm the upload complete");
            }
        }
        // The time that a refusal names passes before the session is asked again, by
        // a request that fails at once where the call was given up on.
        void Pause(int status, string? after)
        {
            var ms = status is 429 or 503
                ? SdkUtility.RetryAfterMs(after ?? "", DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()) : -1;
            if (ms < 0)
            {
                return;
            }
            try
            {
                _feature.Pause(ctx, ms, signal);
            }
            catch (ProjectNameError)
            {
                // The request that comes next says so.
            }
        }
        // After a refused append: the error it ends with, or the offset is read
        // again and what is left goes on from there. Returns the server's refusal,
        // null for a failure of another kind.
        Exception? Refused(Exception err, BinarySaid said, bool before)
        {
            if ("request_aborted" == CodeOf(err) || signal.IsCancellationRequested)
            {
                ExceptionDispatchInfo.Throw(err);
            }
            var status = StatusOf(err);
            // The upload is whole, and what it was for refused it: no append changes that.
            if (400 <= status && true == said.Complete)
            {
                state.Refused = status;
                ExceptionDispatchInfo.Throw(err);
            }
            if (404 == status || 410 == status)
            {
                throw Gone(ctx, status, before);
            }
            if (!cursor.Again(offset))
            {
                cursor.Failed = true;
                if ("binary_source_spent" == CodeOf(err))
                {
                    ExceptionDispatchInfo.Throw(err);
                }
                throw Spent(ctx);
            }
            failures++;
            attempt++;
            if (attempts <= failures)
            {
                ExceptionDispatchInfo.Throw(err);
            }
            Pause(status, said.After);
            Reread();
            return 400 <= status ? err : null;
        }
        void Counted()
        {
            transfer["count"] = offset;
            transfer["total"] = size;
            transfer["attempt"] = attempt;
        }
        Judge(first.Complete);

        Exception? refusal = null;
        while (!complete)
        {
            var length = Math.Min(chunk, size - offset);
            if (0 == length && !way.Empty)
            {
                if (refusal != null)
                {
                    ExceptionDispatchInfo.Throw(refusal);
                }
                throw Conflict(ctx, "holds the whole file and has not completed it");
            }
            var end = offset + length;
            var final = end == size;
            var before = tail;
            tail = tail || final;
            sent = Math.Max(sent, end);
            var said = way.Append(cursor, offset, length, final);
            if (said.Err != null)
            {
                refusal = Refused(said.Err, said, before);
                continue;
            }

            var moved = said.Offset;
            var confirms = said.Complete;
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
                    Confirmed();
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
                if (!signals || false != confirms)
                {
                    complete = true;
                }
                else
                {
                    Confirmed();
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
            Counted();
            (transfer["tick"] as Action<bool>)!(false);
        }
        Counted();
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
        var digest = cursor.Settled(ctx, offset);
        lock (state)
        {
            state.Offset = offset;
            state.Sha256 = digest;
        }
    }

    // A session URL is a capability and no request follows it. One on another
    // origin refuses the session unless the hosts option names its host.
    private static void Origins(Context ctx, BinarySessionState state)
    {
        if (state.Location == null || SdkUtility.ReadUrl(null, state.Location) is not { } url)
        {
            return;
        }
        if (!Reachable(ctx, SdkUtility.OriginOf(url.AbsoluteUri) == state.Origin, url))
        {
            throw ctx.MakeError("binary_redirect_refused", "The upload session is on another origin, which no " +
                "append reaches unless the binary feature's hosts option names it.");
        }
    }

    private static void RegisterKey(Context ctx, object? key) => Capability(ctx, new()
    {
        ["match"] = new Dictionary<string, object?> { ["key"] = key },
    });

    private static void Capability(Context ctx, Dictionary<string, object?> token)
    {
        if (ctx.Utility?.CleanAdd is not { } add)
        {
            return;
        }
        if (token.GetValueOrDefault("url") is string url)
        {
            SdkUtility.CapabilityForms(ctx, SdkUtility.ReadUrl(null, url)!).ForEach(form => add(ctx, form));
        }
        if (token.GetValueOrDefault("match") is IDictionary<string, object?> match)
        {
            foreach (var value in match.Values.OfType<string>())
            {
                add(ctx, value);
            }
        }
    }

    // A session reached by its entity's own operations, each request one run of
    // the pipeline; the dialect's plugin says what goes on the wire.
    private sealed class EntityWay : IBinarySessionWay
    {
        private readonly BinaryFeature _feature;
        private readonly ProjectNameEntityBase _entity;
        private readonly BinarySessionDef _def;
        private readonly IBinarySessionDialect _dialect;
        private readonly Dictionary<string, object?>? _ctrl;

        public EntityWay(BinaryFeature feature, ProjectNameEntityBase entity, BinarySessionDef def,
            IBinarySessionDialect dialect, Dictionary<string, object?>? ctrl)
        {
            _feature = feature;
            _entity = entity;
            _def = def;
            _dialect = dialect;
            _ctrl = ctrl;
        }

        public Context Ctx => _entity.SessionContext();

        public string Call => "Send()";

        public bool Signals => _dialect.Signals;

        public BinaryRead Offset()
        {
            var transfer = Transfer("offset", _dialect.OffsetHeaders());
            Run(_entity, _def.Offset, new Dictionary<string, object?>(), Passed(transfer));
            var answer = AnswerOf(transfer);
            var record = _entity.Data() as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            var told = _dialect.OffsetOf(answer);
            var stated = _dialect.SizeOf(answer);
            if (!told.Fits || !stated.Fits)
            {
                throw Unfit(Ctx);
            }
            return new BinaryRead(told.Value ?? WholeOf(record.GetValueOrDefault("offset")) ?? 0L,
                stated.Value ?? WholeOf(record.GetValueOrDefault("size")),
                _dialect.LimitOf(answer), _dialect.CompleteOf(answer));
        }

        public BinarySaid Append(SourceCursor cursor, long offset, long length, bool last)
        {
            var transfer = Transfer("append", _dialect.AppendHeaders(offset, length, last));
            transfer["total"] = length;
            Exception? failed = null;
            try
            {
                Run(_entity, _def.Append, new Dictionary<string, object?>
                {
                    [SdkUtility.RawBody] = new SliceSource(cursor, offset, length),
                }, Passed(transfer));
            }
            catch (Exception err)
            {
                failed = err;
            }
            var answer = AnswerOf(transfer);
            return new BinarySaid(_dialect.OffsetOf(answer), _dialect.CompleteOf(answer), failed,
                answer.GetValueOrDefault("retry-after") as string);
        }

        // The caller's control for one run of an operation, less its progress,
        // which only Send() reports to.
        private Dictionary<string, object?> Passed(Dictionary<string, object?> transfer)
        {
            var passed = _ctrl == null ? new Dictionary<string, object?>() : new Dictionary<string, object?>(_ctrl);
            passed.Remove("progress");
            passed["transfer"] = transfer;
            return passed;
        }

        private Dictionary<string, object?> Transfer(string phase, Dictionary<string, string> headers)
        {
            var transfer = _feature.NewTransfer("", "write", null, null);
            transfer["session"] = new Dictionary<string, object?>
            {
                ["dialect"] = _dialect.Dialect,
                ["phase"] = phase,
                ["headers"] = headers,
            };
            return transfer;
        }

        private static Dictionary<string, object?> AnswerOf(Dictionary<string, object?> transfer) =>
            (transfer.GetValueOrDefault("session") as Dictionary<string, object?>)?.GetValueOrDefault("answer")
                as Dictionary<string, object?> ?? new Dictionary<string, object?>();
    }

    internal static object? Run(ProjectNameEntityBase entity, string op, Dictionary<string, object?> args,
        Dictionary<string, object?> ctrl) => op switch
    {
        "load" => entity.Load(args, ctrl),
        "list" => entity.List(args, ctrl),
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

    // Each takes every byte once and in order, however often it is read.
    public readonly List<IBinaryHasher> Taps = new();
    public Prefix? Prefix;
    public bool Failed;
    private readonly object _lock = new();
    private IEnumerator<byte[]>? _reader;
    private byte[]? _pending;
    private long _at;
    private long _tapped;
    private byte[]? _held;
    private long _heldAt;

    public SourceCursor(BinarySourceBase source)
    {
        Source = source;
    }

    public bool Replayable => Source.Replayable;

    // The bytes of one append, which are kept until those of another are asked for.
    public byte[] Hold(Context ctx, long start, long length)
    {
        if (_held == null || start != _heldAt || length != _held.LongLength)
        {
            _held = null;
            var bytes = new byte[length];
            long at = 0;
            foreach (var chunk in Read(ctx, start, length, true))
            {
                chunk.CopyTo(bytes, at);
                at += chunk.LongLength;
            }
            _held = bytes;
            _heldAt = start;
        }
        return _held;
    }

    // Whether an append from this offset can be made again.
    public bool Again(long at) => Replayable || (_held != null && (at == _heldAt || at == _heldAt + _held.LongLength));

    // The digest of the bytes before an offset, for as long as one can be kept.
    public string? Settled(Context ctx, long at)
    {
        // Held bytes may be sent again, so they count once they are acknowledged.
        if (_held != null && _heldAt <= at && at <= _heldAt + _held.LongLength)
        {
            Prefix?.Feed(_heldAt, _held.AsSpan(0, (int)(at - _heldAt)).ToArray());
        }
        if (Prefix != null && !Prefix.Settle(ctx, this, at))
        {
            Prefix = null;
        }
        return Prefix?.Digest();
    }

    private void Feed(long at, byte[] chunk)
    {
        lock (Taps)
        {
            if (at <= _tapped && _tapped < at + chunk.LongLength)
            {
                var fresh = _tapped == at ? chunk : chunk.AsSpan((int)(_tapped - at)).ToArray();
                Taps.ForEach(tap => tap.Update(fresh));
                _tapped = at + chunk.LongLength;
            }
        }
    }

    public IEnumerable<byte[]> Read(Context ctx, long start, long length, bool held = false)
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
                Feed(start + length - left, part);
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
                        if (!held)
                        {
                            Prefix?.Feed(_at, chunk);
                        }
                        Feed(_at, chunk);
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
        : base("bytes", cursor.Source.Name, cursor.Source.Type)
    {
        _cursor = cursor;
        _start = start;
        _length = length;
    }

    public override long? Size => _length;

    public override bool Replayable => _cursor.Replayable;

    public override IEnumerable<byte[]> Open(Context ctx) => _cursor.Read(ctx, _start, _length);
}
