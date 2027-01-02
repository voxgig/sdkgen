// The far ends of a file that goes by a link, on sockets of their own: the API that hands
// links out, and the storage that they lead to, which is another origin by its port.

using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal sealed class LinkFar : IDisposable
{
    internal const int Size = 70000;
    internal const int Huge = 64 << 20;
    internal const string Etag = "\"v1\"";

    private const int Piece = 1 << 16;
    // Of a body, what is kept beside its length and its digest.
    private const int Kept = 1 << 17;
    // How far a long body goes between two looks at what the program holds.
    private const int Stride = 16 << 20;

    private static long _most;

    // What an end does with a request that has come to it.
    internal delegate void Answer(Req req);

    // What ends the answer to a request that was taken, in place of the answer itself.
    internal delegate void Ends(Req req, int status, Dictionary<string, object?> headers, byte[] body);

    internal static readonly Answer Cut = req => req.Partial();
    internal static readonly Answer Wait = req => req.Hold();

    internal static readonly Answer Lose = _ =>
    {
    };

    internal static readonly Answer Stall = req =>
    {
        req.Partial();
        req.Hold();
    };

    internal static readonly Answer HugeFile = req =>
    {
        req.Begin(200, Map(("content-length", Huge)));
        var piece = Content(Piece);
        for (var at = 0; at < Huge; at += Piece)
        {
            if (0 == at % Stride)
            {
                Look();
            }
            req.Send(piece);
        }
        Look();
    };

    internal readonly string Api;
    internal readonly string Far;

    private readonly List<TcpListener> _listens = new();
    private readonly object _lock = new();
    // What has come to each end since the plan, and what the plan has it do with the nth of that.
    private readonly List<Req> _asked = new();
    private readonly List<Req> _took = new();
    private Dictionary<int, Answer> _hands = new();
    private Dictionary<int, Answer> _holds = new();
    private readonly Answer _hand;
    private readonly Answer _store;
    // How many connections that were held have been let go by their client.
    private int _left;
    private readonly List<string> _wrong = new();

    internal LinkFar(Answer hand, Answer store)
    {
        _hand = hand;
        _store = store;
        Api = Listen(false);
        Far = Listen(true);
    }

    private string Listen(bool stores)
    {
        var server = new TcpListener(IPAddress.Loopback, 0);
        server.Start();
        _listens.Add(server);
        Spawn(() =>
        {
            while (true)
            {
                var sock = server.AcceptTcpClient();
                Spawn(() => Take(sock, stores));
            }
        });
        return "http://127.0.0.1:" + ((IPEndPoint)server.LocalEndpoint).Port;
    }

    // An end that is closed, or whose client has gone, is no fault.
    private static void Spawn(Action run) => new Thread(() =>
    {
        try
        {
            run();
        }
        catch (Exception err) when (err is IOException or SocketException or ObjectDisposedException or InvalidOperationException)
        {
        }
    }) { IsBackground = true }.Start();

    private void Take(TcpClient sock, bool stores)
    {
        using var held = sock;
        var req = new Req(this, sock);
        var file = stores || req.Url.StartsWith("/files/", StringComparison.Ordinal);
        Answer own;
        lock (_lock)
        {
            var came = file ? _took : _asked;
            came.Add(req);
            var rules = file ? _holds : _hands;
            own = rules.GetValueOrDefault(came.Count) ?? rules.GetValueOrDefault(0) ?? (file ? _store : _hand);
        }
        if (req.Headers.ContainsKey("content-length") && req.Headers.ContainsKey("transfer-encoding"))
        {
            Wrong(req.Method + " " + req.Url + " states its length twice");
        }
        try
        {
            own(req);
        }
        catch (Exception err) when (err is not (IOException or SocketException or ObjectDisposedException))
        {
            Wrong("an end failed: " + err);
        }
    }

    internal void Wrong(string what)
    {
        lock (_lock)
        {
            _wrong.Add(what);
        }
    }

    internal List<string> Wrong()
    {
        lock (_lock)
        {
            return _wrong.ToList();
        }
    }

    internal void Plan()
    {
        lock (_lock)
        {
            _asked.Clear();
            _took.Clear();
            _left = 0;
            _hands = new();
            _holds = new();
        }
    }

    // Runs what is no part of a case: it gets the usual answers, and counts for nothing.
    internal T Aside<T>(Func<T> run)
    {
        var (hands, holds) = (_hands, _holds);
        Plan();
        var got = run();
        Plan();
        (_hands, _holds) = (hands, holds);
        return got;
    }

    internal void Rule(bool stores, int nth, Answer answer)
    {
        lock (_lock)
        {
            (stores ? _holds : _hands)[nth] = answer;
        }
    }

    internal List<Req> Asked()
    {
        lock (_lock)
        {
            return _asked.ToList();
        }
    }

    internal List<Req> Took()
    {
        lock (_lock)
        {
            return _took.ToList();
        }
    }

    internal bool LetGo(int many) => FarSite.Until(() => many <= Volatile.Read(ref _left));

    public void Dispose()
    {
        foreach (var server in _listens)
        {
            server.Stop();
        }
    }

    internal static Answer Say(int status, params (string, object?)[] headers) => Says(status, Map(headers), "");

    internal static Answer Says(int status, Dictionary<string, object?> headers, string body) =>
        req => req.Reply(status, headers, body);

    // Each of these comes before another answer.
    internal static Answer Read(Answer next) => req =>
    {
        req.Read();
        next(req);
    };

    internal static Answer Bite(Answer next) => req =>
    {
        req.Next();
        next(req);
    };

    internal static Answer After(int ms, Answer next) => req =>
    {
        Thread.Sleep(ms);
        next(req);
    };

    internal static byte[] Content(int size = Size) => BytesOf(new(), Map(("size", size)));

    // The same bytes, made as they are read.
    internal static Stream Pieces(long size) => new Made(size);

    private sealed class Made : Stream
    {
        private readonly byte[] _block = Content(Piece);
        private readonly long _size;
        private long _at;

        internal Made(long size) => _size = size;

        public override int Read(byte[] buffer, int offset, int count)
        {
            var from = (int)(_at % Piece);
            var n = (int)Math.Min(Math.Min(count, Piece - from), _size - _at);
            Array.Copy(_block, from, buffer, offset, n);
            _at += n;
            return n;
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

        public override void Flush()
        {
        }

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // A file by its length and digest, which a failure shows in place of it.
    internal static string Sum(Stream stream)
    {
        using var in_ = stream;
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var size = 0L;
        var buf = new byte[Piece];
        for (var n = in_.Read(buf); 0 < n; n = in_.Read(buf))
        {
            hash.AppendData(buf, 0, n);
            size += n;
        }
        return size + " " + Convert.ToHexString(hash.GetHashAndReset());
    }

    internal static string Sum(byte[] file) => file.Length + " " + Convert.ToHexString(SHA256.HashData(file));

    // What outlived a collection, since the total counts what other threads drop meanwhile.
    private static long Held()
    {
        GC.Collect();
        return GC.GetGCMemoryInfo(GCKind.FullBlocking).PromotedBytes;
    }

    private static void Look()
    {
        var held = Held();
        for (var most = Volatile.Read(ref _most); most < held; most = Volatile.Read(ref _most))
        {
            Interlocked.CompareExchange(ref _most, held, most);
        }
    }

    // A long body has come from one place to another: looks where it is time to.
    internal static void Passed(long from, long to)
    {
        if (from / Stride < to / Stride)
        {
            Look();
        }
    }

    // The most that was held while it ran, at each place of a long body where an end looked.
    internal static long HeldBy(Action run)
    {
        Volatile.Write(ref _most, 0);
        var from = Held();
        run();
        var most = Volatile.Read(ref _most);
        return 0 == most ? throw new InvalidOperationException("no end had a body long enough to look at") : most - from;
    }

    // A request as it came by its connection, whose body is read by what answers it.
    internal sealed class Req
    {
        internal readonly string Method;
        internal readonly string Url;
        // Each header's name as often as it came, in lower case, and its value.
        internal readonly List<string> Names = new();
        internal readonly Dictionary<string, string> Headers = new();
        internal volatile byte[] Body = Array.Empty<byte>();
        internal volatile string Sum = "";
        internal volatile bool Whole;
        // Of the kind that a suite gives it, and how its answer ends where that is not usual.
        internal volatile string Role = "";
        internal volatile Ends? Ends;

        private long _size = -1;
        private readonly LinkFar _far;
        private readonly TcpClient _sock;
        private readonly NetworkStream _stream;
        private readonly bool _chunked;
        // What is left of its body, or of a chunk of that.
        private long _rest;
        // Small, as it stays for as long as its request is kept.
        private readonly byte[] _held = new byte[Piece / 8];
        private int _at;
        private int _have;

        internal Req(LinkFar far, TcpClient sock)
        {
            _far = far;
            _sock = sock;
            _sock.NoDelay = true;
            _stream = sock.GetStream();
            var first = Line().Split(' ');
            Method = first[0];
            Url = 1 < first.Length ? first[1] : "";
            for (var line = Line(); "" != line; line = Line())
            {
                var name = line[..line.IndexOf(':')].ToLowerInvariant();
                Names.Add(name);
                Headers[name] = line[(name.Length + 1)..].Trim();
            }
            _chunked = "chunked" == Headers.GetValueOrDefault("transfer-encoding")?.ToLowerInvariant();
            _rest = long.Parse(Headers.GetValueOrDefault("content-length", "0"), CultureInfo.InvariantCulture);
        }

        // How long its body was, or -1 where that is not read.
        internal long Size => Volatile.Read(ref _size);

        internal string Text => Encoding.Latin1.GetString(Body);

        private bool Fill()
        {
            if (_at == _have)
            {
                _at = 0;
                _have = _stream.Read(_held);
            }
            return _at < _have;
        }

        // A line, which the end of the connection is not.
        private string Line()
        {
            var out_ = new StringBuilder();
            while (Fill())
            {
                var one = (char)_held[_at++];
                if ('\n' == one)
                {
                    return out_.ToString().TrimEnd('\r');
                }
                out_.Append(one);
            }
            throw new IOException("the client has gone");
        }

        // The next piece of its body, or null at the end of that, and where its client has gone.
        internal byte[]? Next()
        {
            if (_chunked && 0 == _rest && !Whole)
            {
                _rest = long.Parse(Line(), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
                if (0 == _rest)
                {
                    Line();
                }
            }
            if (_rest <= 0)
            {
                Whole = 0 == _rest;
                return null;
            }
            if (!Fill())
            {
                _rest = -1;
                return null;
            }
            var n = (int)Math.Min(_have - _at, _rest);
            var piece = _held[_at..(_at + n)];
            _at += n;
            _rest -= n;
            if (_chunked && 0 == _rest)
            {
                Line();
            }
            return piece;
        }

        internal void Read(Action<byte[]>? came = null)
        {
            if (0 <= Size)
            {
                return;
            }
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var kept = new MemoryStream();
            var size = 0L;
            try
            {
                for (var piece = Next(); piece != null; piece = Next())
                {
                    hash.AppendData(piece);
                    came?.Invoke(piece);
                    if (kept.Length < Kept)
                    {
                        kept.Write(piece);
                    }
                    Passed(size, size + piece.Length);
                    size += piece.Length;
                }
            }
            catch (IOException)
            {
                Whole = false;
            }
            Body = size <= Kept ? kept.ToArray() : Array.Empty<byte>();
            Sum = size + " " + Convert.ToHexString(hash.GetHashAndReset());
            Volatile.Write(ref _size, size);
        }

        internal void Begin(int status, Dictionary<string, object?> headers)
        {
            var head = new StringBuilder("HTTP/1.1 " + status + " X\r\n");
            foreach (var (name, value) in Merged(headers, Map(("connection", "close"))))
            {
                head.Append(name).Append(": ").Append(value).Append("\r\n");
            }
            Send(Encoding.Latin1.GetBytes(head.Append("\r\n").ToString()));
        }

        internal void Send(byte[] bytes) => _stream.Write(bytes);

        internal void Reply(int status, Dictionary<string, object?> headers, byte[] body)
        {
            Read();
            if (Ends != null)
            {
                Ends(this, status, headers, body);
                return;
            }
            Begin(status, Merged(204 == status ? null : Map(("content-length", body.Length)), headers));
            Send(body);
        }

        internal void Reply(int status, Dictionary<string, object?> headers, string body) =>
            Reply(status, headers, Encoding.UTF8.GetBytes(body));

        internal void Partial()
        {
            Begin(200, Map(("content-length", LinkFar.Size), ("etag", Etag)));
            Send(Content()[..1000]);
        }

        internal void Hold()
        {
            _sock.ReceiveTimeout = 30000;
            try
            {
                while (0 < _stream.Read(_held))
                {
                }
            }
            catch (IOException err) when (err.InnerException is SocketException
                { SocketErrorCode: SocketError.TimedOut or SocketError.WouldBlock })
            {
                return;
            }
            catch (IOException)
            {
                // Let go of as an end is.
            }
            Interlocked.Increment(ref _far._left);
        }
    }
}
