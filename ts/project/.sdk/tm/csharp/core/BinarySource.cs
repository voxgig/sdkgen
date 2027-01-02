// ProjectName SDK - file content a caller hands the SDK, and the body a
// request streams from it.

using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ProjectNameSdk;

// What every source answers: its size when known, whether it can be read
// again for another attempt, and a fresh reader of its content. A source
// serialised anywhere is described, never copied, and never names a path.
public abstract class BinarySourceBase
{
    public readonly string Kind;
    public readonly string? Name;
    public readonly string? Type;

    protected BinarySourceBase(string kind, string? name, string? type)
    {
        Kind = kind;
        Name = name;
        Type = string.IsNullOrEmpty(type) ? null : type;
    }

    public abstract long? Size { get; }

    public abstract bool Replayable { get; }

    // A source that is not replayable and has been read.
    public virtual bool Spent => false;

    public abstract IEnumerable<byte[]> Open(Context ctx);

    // The content from an offset, for one attempt: read and dropped up to it,
    // unless the source can seek.
    public virtual IEnumerable<byte[]> OpenAt(Context ctx, long offset)
    {
        var skip = offset;
        foreach (var chunk in Open(ctx))
        {
            if (skip >= chunk.LongLength)
            {
                skip -= chunk.LongLength;
                continue;
            }
            yield return 0 == skip ? chunk : chunk.AsSpan((int)skip).ToArray();
            skip = 0;
        }
    }

    // What the source holds of the caller's, let go when a request ends
    // before the source is read to its end.
    public virtual void Release()
    {
    }

    public Dictionary<string, object?> Describe()
    {
        var desc = new Dictionary<string, object?> { ["binary$"] = Kind };
        if (Size != null)
        {
            desc["size"] = Size;
        }
        if (Type != null)
        {
            desc["type"] = Type;
        }
        return desc;
    }

    public override string ToString()
    {
        return JsonSerializer.Serialize(Describe());
    }
}

// Held as given. A string is content, sent as its UTF-8: nothing here reads a path.
[JsonConverter(typeof(BinarySourceJson))]
public sealed class BinarySource : BinarySourceBase
{
    private const int Chunk = 65536;

    public readonly byte[] Data;

    private BinarySource(byte[] data, string? name, string? type)
        : base("bytes", name, type)
    {
        Data = data;
    }

    public override long? Size => Data.LongLength;

    public override bool Replayable => true;

    public override IEnumerable<byte[]> Open(Context ctx)
    {
        yield return Data;
    }

    public override IEnumerable<byte[]> OpenAt(Context ctx, long offset)
    {
        for (var at = offset; at < Data.LongLength; at += Chunk)
        {
            yield return Data.AsSpan((int)at, (int)Math.Min(Chunk, Data.LongLength - at)).ToArray();
        }
    }

    // Static, not a client member: an entity named binary owns the client's Binary.
    public static BinarySource Bytes(byte[] data, string? name = null, string? type = null)
    {
        return new BinarySource(data, name, type);
    }

    public static BinarySource Bytes(ReadOnlyMemory<byte> data, string? name = null, string? type = null)
    {
        return new BinarySource(data.ToArray(), name, type);
    }

    public static BinarySource Bytes(string data, string? name = null, string? type = null)
    {
        return new BinarySource(Encoding.UTF8.GetBytes(data), name, type);
    }

    // Content read as it is sent, once: a readable System.IO.Stream, or an
    // enumerable of byte arrays or strings. The stream plugin's.
    public static BinarySourceBase Stream(ProjectNameSDK client, object stream, long? size = null,
        string? name = null, string? type = null)
    {
        return Plugin(client, "stream", "Stream").Source(client.GetRootCtx(), "stream", stream,
            size, name, type);
    }

    // A file named in code, the only path the SDK reads. The fs plugin's.
    public static BinarySourceBase Path(ProjectNameSDK client, string path, string? name = null,
        string? type = null)
    {
        return Plugin(client, "fs", "Path").Source(client.GetRootCtx(), "path", path, null, name, type);
    }

    // The file at a URL the caller holds, a string or a Uri.
    public static IBinaryFar Link(ProjectNameSDK client, object? url,
        Dictionary<string, object?>? opts = null)
    {
        return Plugin(client, "indirect", "Link").Links!.Source(client.GetRootCtx(), url, opts);
    }

    // Ends the upload session that a slot's token names, with what it holds.
    public static void Abort(ProjectNameSDK client, object? token, Dictionary<string, object?>? ctrl = null)
    {
        Plugin(client, "indirect", "Abort").Links!.Abort(client.GetRootCtx(), token, ctrl);
    }

    private static IBinaryTransfers Plugin(ProjectNameSDK client, string plugin, string method)
    {
        var feature = client._binary;
        if (feature == null || !feature.Has(plugin))
        {
            throw client.GetRootCtx().MakeError("binary_feature_inactive", "BinarySource." + method +
                "() needs the binary feature's " + plugin + " plugin, which this SDK does not have active.");
        }
        return feature;
    }
}

// Any source serialises as its description.
internal sealed class BinarySourceJson : JsonConverter<BinarySourceBase>
{
    public override bool CanConvert(System.Type typeToConvert)
    {
        return typeof(BinarySourceBase).IsAssignableFrom(typeToConvert);
    }

    public override BinarySourceBase Read(ref Utf8JsonReader reader, System.Type typeToConvert,
        JsonSerializerOptions options)
    {
        throw new JsonException("A binary source is not read from JSON.");
    }

    public override void Write(Utf8JsonWriter writer, BinarySourceBase value, JsonSerializerOptions options)
    {
        JsonSerializer.Serialize(writer, value.Describe(), options);
    }
}

internal sealed class BodyPlanJson : JsonConverter<BodyPlan>
{
    public override BodyPlan Read(ref Utf8JsonReader reader, System.Type typeToConvert,
        JsonSerializerOptions options)
    {
        throw new JsonException("A body plan is not read from JSON.");
    }

    public override void Write(Utf8JsonWriter writer, BodyPlan value, JsonSerializerOptions options)
    {
        JsonSerializer.Serialize(writer, value.Describe(), options);
    }
}

// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
[JsonConverter(typeof(BodyPlanJson))]
public sealed class BodyPlan
{
    public readonly List<object> Parts;
    public readonly string? Type;

    // What a source threw while the transport read it, which the transport
    // reports as its own failure.
    public Exception? Failure;

    public BodyPlan(List<object> parts, string? type)
    {
        Parts = parts;
        Type = type;
    }

    public long? Size
    {
        get
        {
            long size = 0;
            foreach (var part in Parts)
            {
                var n = part is BinarySourceBase source ? source.Size : ((byte[])part).LongLength;
                if (n == null)
                {
                    return null;
                }
                size += n.Value;
            }
            return size;
        }
    }

    public bool Replayable => Parts.All(part => part is not BinarySourceBase source || source.Replayable);

    public bool Spent => Parts.Any(part => part is BinarySourceBase source && source.Spent);

    private readonly List<System.IO.Stream> _opened = new();

    // The attempt whose reads count: one that lands after its request is over
    // changes nothing.
    private int _attempt;

    public System.IO.Stream Open(Context ctx) => Open(ctx, ctx.Transfer);

    // Counts the bytes of the plan's sources into the transfer, not those of a
    // form around them.
    internal System.IO.Stream Open(Context ctx, Dictionary<string, object?>? transfer)
    {
        lock (_opened)
        {
            if (transfer != null)
            {
                transfer["attempt"] = Convert.ToInt64(transfer.GetValueOrDefault("attempt") ?? 0L) + 1;
                transfer["count"] = 0L;
            }
            var stream = new PlanStream(this, ++_attempt, ctx, transfer);
            _opened.Add(stream);
            return stream;
        }
    }

    // Every reader the plan opened, then every source it holds.
    public void Release()
    {
        List<System.IO.Stream> opened;
        lock (_opened)
        {
            _attempt++;
            opened = _opened.ToList();
            _opened.Clear();
        }
        foreach (var stream in opened)
        {
            try
            {
                stream.Dispose();
            }
            catch (Exception)
            {
            }
        }
        foreach (var part in Parts.OfType<BinarySourceBase>())
        {
            try
            {
                part.Release();
            }
            catch (Exception)
            {
            }
        }
    }

    public Dictionary<string, object?> Describe()
    {
        var desc = new Dictionary<string, object?> { ["binary$"] = "stream" };
        if (Size != null)
        {
            desc["size"] = Size;
        }
        if (Type != null)
        {
            desc["type"] = Type;
        }
        return desc;
    }

    public override string ToString()
    {
        return JsonSerializer.Serialize(Describe());
    }

    // One attempt's body, at constant memory: each chunk counted into the
    // transfer as the transport reads it.
    private sealed class PlanStream : System.IO.Stream
    {
        private readonly BodyPlan _plan;
        private readonly int _mine;
        private readonly Context _ctx;
        private readonly Dictionary<string, object?>? _transfer;
        private readonly IEnumerator<object> _parts;
        private IEnumerator<byte[]>? _reader;
        private byte[] _chunk = Array.Empty<byte>();
        private int _at;
        private volatile bool _closed;

        public PlanStream(BodyPlan plan, int mine, Context ctx, Dictionary<string, object?>? transfer)
        {
            _plan = plan;
            _mine = mine;
            _ctx = ctx;
            _transfer = transfer;
            _parts = plan.Parts.ToList().GetEnumerator();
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
            if (0 == count)
            {
                return 0;
            }
            // A transport may read on after its answer, when the source is let go.
            if (_closed)
            {
                throw new System.IO.IOException("closed");
            }
            try
            {
                while (_at >= _chunk.Length)
                {
                    var next = Next();
                    if (next == null)
                    {
                        return 0;
                    }
                    _chunk = next;
                    _at = 0;
                    Counted(_parts.Current is BinarySourceBase ? next.LongLength : 0);
                }
                var n = Math.Min(count, _chunk.Length - _at);
                Array.Copy(_chunk, _at, buffer, offset, n);
                _at += n;
                return n;
            }
            catch (Exception err)
            {
                lock (_plan._opened)
                {
                    if (_mine == _plan._attempt)
                    {
                        _plan.Failure = err;
                    }
                }
                throw;
            }
        }

        private void Counted(long size)
        {
            Action? report = null;
            lock (_plan._opened)
            {
                if (_transfer != null && _mine == _plan._attempt)
                {
                    _transfer["count"] = Convert.ToInt64(_transfer.GetValueOrDefault("count") ?? 0L) + size;
                    report = (_transfer.GetValueOrDefault("due") as Func<bool, Action>)?.Invoke(false);
                }
            }
            // The caller's callback runs outside the lock: one that waits
            // never holds up the call.
            report?.Invoke();
        }

        private byte[]? Next()
        {
            while (true)
            {
                // Held here, as the end of the request clears the field under a
                // read in progress.
                var reader = _reader;
                if (reader != null)
                {
                    if (reader.MoveNext())
                    {
                        if (0 < reader.Current.Length)
                        {
                            return reader.Current;
                        }
                        continue;
                    }
                    reader.Dispose();
                    _reader = null;
                }
                if (!_parts.MoveNext())
                {
                    return null;
                }
                if (_parts.Current is BinarySourceBase source)
                {
                    _reader = source.Open(_ctx).GetEnumerator();
                }
                else if (_parts.Current is byte[] bytes && 0 < bytes.Length)
                {
                    return bytes;
                }
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _closed = true;
                _reader?.Dispose();
                _reader = null;
            }
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override long Seek(long offset, System.IO.SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}

// The run of an entity's own operation a binary handle asks the feature for.
public sealed record BinaryCall(IEntity? Entity, Context Ctx, string Slot, string Direction,
    Dictionary<string, object?> Select,
    Func<Dictionary<string, object?>, Dictionary<string, object?>, object?> Run)
{
    // The operation that the call runs.
    internal string Op { get; init; } = "";

    // The file at a link of the caller's own, in place of an entity.
    internal IBinaryFar? Far { get; init; }

    // The call that would move the bytes directly, where a link moves them.
    internal Filed? Filed { get; init; }

    // Whether an upload in parts makes the call.
    internal bool Parts { get; init; }

    // Whose bytes the call moves, and what is kept of them is kept for.
    internal object Owner => (object?)Far ?? Entity!;

    internal string Name => Entity?.GetName() ?? "link";

    internal Dictionary<string, object?> Match =>
        Helpers.ToMapAny(Entity?.Match()) ?? new Dictionary<string, object?>();
}

// An operation as it is looked up and filed: its name, and its action or null.
internal sealed record Filed(string Op, string? Action)
{
    public string? Action { get; } = string.IsNullOrEmpty(Action) ? null : Action;
}

// The active binary feature, as the client and the handle reach it.
public interface IBinaryTransfers
{
    bool Has(string plugin);
    BinarySourceBase Source(Context ctx, string kind, object? from, long? size, string? name, string? type);
    byte[] Bytes(BinaryCall call, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    System.IO.Stream Stream(BinaryCall call, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    void Pipe(BinaryCall call, object? sink, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    void Save(BinaryCall call, string? path, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    void SaveInto(BinaryCall call, string? dir, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    void Put(BinaryCall call, object? source, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    Dictionary<string, object?>? Info(object entity, string slot);
    Dictionary<string, object?>? Token(object entity, string slot);
    // An upload session entity's driver, for one call.
    IBinarySessionDriver Session(ProjectNameEntityBase entity, BinarySessionDef def);

    // Where a slot's bytes move, as its link states it; none of them moves.
    internal Dictionary<string, object?> Link(BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl) => throw new NotSupportedException();

    // The active plugin that moves files by links, or null.
    internal IBinaryLinks? Links => null;

    // What plays a session dialect's far end in the mock, or null where none
    // speaks it at a link.
    internal ISessionFar? Spoken(object? dialect) => null;

    // What plays the far end of uploads in parts there, or null.
    internal IPartsFar? PartsFar => null;
}

// Files at a caller's own links, and the end of an upload session.
internal interface IBinaryLinks
{
    IBinaryFar Source(Context ctx, object? url, Dictionary<string, object?>? opts);
    void Abort(Context ctx, object? token, Dictionary<string, object?>? ctrl);
}

// A file at a URL the caller holds, moved as a slot handle moves an entity's.
public interface IBinaryFar
{
    byte[] Bytes(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IBinaryFar Put(object? source, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    System.IO.Stream Stream(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    System.IO.Stream Open(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IBinaryFar Pipe(object? sink, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IBinaryFar Save(string path, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IBinaryFar SaveInto(string dir, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    Dictionary<string, object?>? Info();
    Dictionary<string, object?>? Token();

    internal string? Url => null;
}

// What the model says of an upload session entity: its dialect, and the
// operations that append to it and read its offset.
public sealed record BinarySessionDef(string Dialect, string Append = "", string Offset = "");

public interface IBinarySessionDriver
{
    IEntity Send(object? source, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl);
    Dictionary<string, object?> Token();
    IEntity Resume(object? token);
}

// An upload session entity: Send() moves a whole source, from the offset the
// server holds; Token() is plain data that Resume() takes in another process.
public interface IBinarySession
{
    // A new instance of another entity whose operation the upload runs, or null.
    internal ProjectNameEntityBase? SessionEntity(string name) => null;

    IEntity Send(object? source, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    Dictionary<string, object?> Token();
    IEntity Resume(object? token);
}

// A download stream()'s reader: what the server said of the file.
public interface IBinaryInfo
{
    Dictionary<string, object?>? Info { get; }
}

// An entity's binary slot, whatever the entity's class.
public interface IBinaryHandle
{
    string Name { get; }
    byte[] Bytes(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IEntity Put(object? source, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    System.IO.Stream Stream(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    System.IO.Stream Open(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IEntity Pipe(object? sink, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IEntity Save(string path, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    IEntity SaveInto(string dir, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null);
    Dictionary<string, object?>? Info();
    Dictionary<string, object?>? Token();

    // Where the slot's bytes move, for a caller that moves them itself: a secret.
    Dictionary<string, object?> Link(string way, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null) => throw new NotSupportedException();
}

// An encoded request body and the content type it must be sent with.
public sealed record BodyEncoded(string Type, object Body);

// A form or multipart encoder of the codec registry.
public delegate BodyEncoded BodyEncoder(Context ctx, object? data, Dictionary<string, object?> sources);
