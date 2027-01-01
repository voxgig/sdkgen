// ProjectName SDK binary feature plugin: stream - stream sources, stream and
// callback sinks, and Stream() of a download.

using System.Text;
using System.Text.Json.Serialization;

namespace ProjectNameSdk.Feature;

public sealed class BinaryStreamPlugin : IBinaryStreamPlugin
{
    public static readonly BinaryStreamPlugin Instance = new();

    public BinarySourceBase Source(Context ctx, object? stream, long? size, string? name, string? type)
    {
        return new BinaryStreamSource(ctx, stream, size, name, type);
    }

    public System.IO.Stream Readable(IEnumerator<byte[]> chunks, Dictionary<string, object?> transfer)
    {
        return new BinaryReadStream(chunks, transfer);
    }

    // Where Pipe() writes: a writable System.IO.Stream, or an Action<byte[]> per chunk.
    public IBinarySink Sink(Context ctx, object? target)
    {
        if (target is System.IO.Stream stream && stream.CanWrite)
        {
            return new StreamSink(stream);
        }
        if (target is Action<byte[]> each)
        {
            return new CallbackSink(each);
        }
        throw ctx.MakeError("binary_sink_required", "Pipe() takes a writable Stream or an Action<byte[]>.");
    }

    private sealed class StreamSink : IBinarySink
    {
        private readonly System.IO.Stream _stream;

        public StreamSink(System.IO.Stream stream)
        {
            _stream = stream;
        }

        public void Write(byte[] chunk) => _stream.Write(chunk, 0, chunk.Length);

        public void Commit() => _stream.Flush();

        public void Abort()
        {
        }
    }

    private sealed class CallbackSink : IBinarySink
    {
        private readonly Action<byte[]> _each;

        public CallbackSink(Action<byte[]> each)
        {
            _each = each;
        }

        public void Write(byte[] chunk) => _each(chunk);

        public void Commit()
        {
        }

        public void Abort()
        {
        }
    }
}

// Content read as it is sent, once: a readable System.IO.Stream, or an
// enumerable of byte arrays or strings. It is never buffered to be sent again.
[JsonConverter(typeof(BinarySourceJson))]
public sealed class BinaryStreamSource : BinarySourceBase
{
    private const int Chunk = 65536;

    private readonly object _stream;
    private readonly long? _size;
    private bool _spent;
    private bool _ended;

    public BinaryStreamSource(Context ctx, object? stream, long? size, string? name, string? type)
        : base("stream", name, type)
    {
        if (!(stream is System.IO.Stream readable && readable.CanRead) &&
            stream is not IEnumerable<byte[]> && stream is not IEnumerable<string>)
        {
            throw ctx.MakeError("binary_source_refused", "BinarySource.Stream() takes a readable Stream " +
                "or an enumerable of byte arrays or strings.");
        }
        if (size != null && size < 0)
        {
            throw ctx.MakeError("binary_source_refused", "The size given to BinarySource.Stream() is not " +
                "a whole number of bytes.");
        }
        _stream = stream;
        _size = size;
    }

    public override long? Size => _size;

    public override bool Replayable => false;

    public override bool Spent => _spent;

    public override IEnumerable<byte[]> Open(Context ctx)
    {
        if (_spent)
        {
            throw ctx.MakeError("binary_source_spent", "A stream source is read once, and this one " +
                "has been: build a new one to send it again.");
        }
        _spent = true;
        long count = 0;
        byte[]? last = null;
        using var chunks = Chunks().GetEnumerator();
        while (true)
        {
            try
            {
                if (!chunks.MoveNext())
                {
                    break;
                }
            }
            catch (Exception err) when (err is not ProjectNameError)
            {
                var failed = ctx.MakeError("binary_source_refused", "The stream source failed while it " +
                    "was sent (" + Util.SdkUtility.ErrorName(err) + ").");
                failed.Cause = err;
                throw failed;
            }
            var chunk = chunks.Current;
            count += chunk.LongLength;
            if (_size != null && _size < count)
            {
                throw ctx.MakeError("binary_source_refused", "A stream source gave more than the " +
                    _size + " bytes it declared.");
            }
            // A request is whole with the bytes declared, so the last go once the source has ended,
            // kept as they are: it may fill the same array again.
            if (count == _size)
            {
                last = last is { Length: > 0 } ? last : (byte[])chunk.Clone();
                continue;
            }
            yield return chunk;
        }
        if (last != null)
        {
            yield return last;
        }
        _ended = true;
        if (_size != null && count != _size)
        {
            throw ctx.MakeError("binary_source_refused", "A stream source gave " + count + " of the " +
                _size + " bytes it declared.");
        }
    }

    // The caller's stream, left part read or unread, is closed.
    public override void Release()
    {
        if (!_ended && _stream is System.IO.Stream stream)
        {
            _ended = true;
            stream.Dispose();
        }
    }

    private IEnumerable<byte[]> Chunks()
    {
        if (_stream is System.IO.Stream stream)
        {
            var buf = new byte[Chunk];
            for (var n = stream.Read(buf, 0, buf.Length); 0 < n; n = stream.Read(buf, 0, buf.Length))
            {
                yield return buf.AsSpan(0, n).ToArray();
            }
        }
        else if (_stream is IEnumerable<byte[]> bytes)
        {
            foreach (var chunk in bytes)
            {
                yield return chunk;
            }
        }
        else
        {
            foreach (var text in (IEnumerable<string>)_stream)
            {
                yield return Encoding.UTF8.GetBytes(text);
            }
        }
    }
}

// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume. Disposing it cancels the body.
public sealed class BinaryReadStream : System.IO.Stream, IBinaryInfo
{
    private readonly IEnumerator<byte[]> _chunks;
    private readonly Dictionary<string, object?> _transfer;
    private byte[] _chunk = Array.Empty<byte>();
    private int _at;
    private bool _done;

    public BinaryReadStream(IEnumerator<byte[]> chunks, Dictionary<string, object?> transfer)
    {
        _chunks = chunks;
        _transfer = transfer;
    }

    public Dictionary<string, object?>? Info => _transfer.GetValueOrDefault("info") as Dictionary<string, object?>;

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
        while (_at >= _chunk.Length)
        {
            if (_done || !_chunks.MoveNext())
            {
                if (!_done)
                {
                    _done = true;
                    (_transfer.GetValueOrDefault("tick") as Action<bool>)?.Invoke(true);
                }
                return 0;
            }
            _chunk = _chunks.Current;
            _at = 0;
        }
        var n = Math.Min(count, _chunk.Length - _at);
        Array.Copy(_chunk, _at, buffer, offset, n);
        _at += n;
        return n;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            _done = true;
            _chunks.Dispose();
            (_transfer.GetValueOrDefault("release") as Action)?.Invoke();
        }
        base.Dispose(disposing);
    }

    public override void Flush() { }
    public override long Seek(long offset, System.IO.SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
}
