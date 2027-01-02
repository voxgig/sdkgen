// Every upload session entity this SDK has, sent through the binary feature
// against a listener that serves each dialect by its path and breaks an append
// when a case asks it to, and against sessions scripted on system.fetch.

using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;

namespace ProjectNameSdk.Test;

public partial class BinaryTest
{
    private const int SessionSize = 5000;

    private const string SessionSigned = "q8Zt4LmW2xYb";

    private sealed record SessionRef(string Entity, MethodInfo Accessor, string Path, string Dialect);

    private sealed class Kept
    {
        public required string Id;
        public required long Size;
        public byte[] Bytes = Array.Empty<byte>();
        public required string Dialect;
        public required string Location;
    }

    private static byte[] SessionContent(int seed)
    {
        var buf = new byte[SessionSize];
        for (var i = 0; i < SessionSize; i++)
        {
            buf[i] = (byte)((i * 13 + seed) & 255);
        }
        return buf;
    }

    // The session entities: an entity whose instance is an upload session,
    // with the dialect its token names and the path its create posts to. An
    // upload in parts has a suite of its own.
    private static List<SessionRef> Sessions()
    {
        var out_ = new List<SessionRef>();
        var probe = new ProjectNameSDK(TestRunner.AtPath(Map(("base", "http://127.0.0.1:1"), ("auth", Map(("active", false))))));
        var active = SessionClient("http://127.0.0.1:1");
        var entities = SdkConfig.SharedConfig().GetValueOrDefault("entity") as Dictionary<string, object?> ??
            new Dictionary<string, object?>();
        foreach (var (ename, accessor) in Accessors(probe).OrderBy(kv => kv.Key, StringComparer.Ordinal)
            .Select(kv => (kv.Key, kv.Value)))
        {
            if (accessor.Invoke(probe, new object?[] { null }) is not IBinarySession)
            {
                continue;
            }
            var dialect = "";
            try
            {
                dialect = ((IBinarySession)accessor.Invoke(active, new object?[] { null })!).Token()
                    .GetValueOrDefault("dialect") as string ?? "";
            }
            catch (Exception)
            {
            }
            var create = (((entities.GetValueOrDefault(ename) as Dictionary<string, object?>)?.GetValueOrDefault("op")
                as Dictionary<string, object?>)?.GetValueOrDefault("create") as Dictionary<string, object?>)?
                .GetValueOrDefault("points") as List<object?>;
            if (create?.FirstOrDefault() is not Dictionary<string, object?> point || dialect is "" or "parts")
            {
                continue;
            }
            out_.Add(new SessionRef(ename, accessor, "/" + string.Join("/",
                (point.GetValueOrDefault("parts") as List<object?> ?? new List<object?>()).Select(p => p as string)),
                dialect));
        }
        return out_;
    }

    private static ProjectNameSDK SessionClient(string base_, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? sdkopts = null)
    {
        var binary = Map(("active", true));
        foreach (var kv in opts ?? new Dictionary<string, object?>())
        {
            binary[kv.Key] = kv.Value;
        }
        var options = Map(("base", base_), ("auth", Map(("active", false))), ("feature", Map(("binary", binary))));
        foreach (var kv in sdkopts ?? new Dictionary<string, object?>())
        {
            options[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(options));
    }

    private static Dictionary<string, object?> Chunked(long chunk, long? attempts = null)
    {
        var session = Map(("chunk", chunk));
        if (attempts != null)
        {
            session["attempts"] = attempts;
        }
        return Map(("session", session));
    }

    private static ProjectNameEntityBase SessionEntity(ProjectNameSDK sdk, SessionRef ref_) =>
        (ProjectNameEntityBase)ref_.Accessor.Invoke(sdk, new object?[] { null })!;

    private static IBinarySession Sess(object ent) => (IBinarySession)ent;

    private static string IdOf(ProjectNameEntityBase ent) =>
        (ent.Data() as Dictionary<string, object?>)?.GetValueOrDefault("id") as string ?? "";

    private static Dictionary<string, object?> ThroughJson(Dictionary<string, object?> token) =>
        (Dictionary<string, object?>)Util.SdkUtility.JsonToNative(
            JsonSerializer.Deserialize<JsonElement>(JsonSerializer.Serialize(token)))!;

    private static string SessionPlugin(SessionRef ref_) => "tus" == ref_.Dialect ? "session-tus" : "session-rufh";

    private const string HeldArguments = "Send() takes the arguments its entity's match holds";

    // The arguments outside their path that both endpoints Send() calls declare.
    private static List<Arg> SessionArgs(SessionRef ref_)
    {
        var read = EntityPoints(ref_.Entity, "load").FirstOrDefault();
        var append = new[] { "update", "patch", "create" }.SelectMany(op => EntityPoints(ref_.Entity, op))
            .FirstOrDefault(p => RawBinary(p, "body"));
        if (null == read || null == append)
        {
            return new List<Arg>();
        }
        var others = SlotArgs(append);
        return SlotArgs(read).Where(arg => others.Exists(arg.Same)).ToList();
    }

    // One listener for every dialect, served one connection at a time: a
    // request's fault is taken whole when it arrives, and the next request is
    // not accepted before this one is answered and closed.
    private sealed class SessionServer : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly TcpListener _elsewhere = new(IPAddress.Loopback, 0);
        private readonly object _lock = new();
        private readonly List<SessionRef> _found;
        private string? _fault;

        public readonly string Base;
        public readonly string Other;
        public readonly Dictionary<string, Kept> Kept = new();
        public readonly List<(Dictionary<string, string> Headers, int Length)> Patches = new();
        public readonly List<string> Reads = new();

        public SessionServer(List<SessionRef> found)
        {
            _found = found;
            _listener.Start();
            _elsewhere.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Other = "http://localhost:" + ((IPEndPoint)_elsewhere.LocalEndpoint).Port;
            new Thread(() => Serve(_listener, Handle)) { IsBackground = true }.Start();
            new Thread(() => Serve(_elsewhere, (conn, stream, _, _, _) =>
                Answer(stream, 500, new List<(string, string)>(), null))) { IsBackground = true }.Start();
        }

        public string? Fault
        {
            set
            {
                lock (_lock)
                {
                    _fault = value;
                }
            }
        }

        public void Reset()
        {
            lock (_lock)
            {
                _fault = null;
                Patches.Clear();
                Reads.Clear();
            }
        }

        public int PatchCount
        {
            get
            {
                lock (_lock)
                {
                    return Patches.Count;
                }
            }
        }

        public int ReadCount
        {
            get
            {
                lock (_lock)
                {
                    return Reads.Count;
                }
            }
        }

        public byte[]? Stored(string id)
        {
            lock (_lock)
            {
                return Kept.TryGetValue(id, out var k) ? k.Bytes : null;
            }
        }

        public string Location(string id)
        {
            lock (_lock)
            {
                return Kept[id].Location;
            }
        }

        public void Dispose()
        {
            _listener.Stop();
            _elsewhere.Stop();
        }

        private delegate void Handler(TcpClient conn, NetworkStream stream, string method, string url,
            Dictionary<string, string> headers);

        private static void Serve(TcpListener listener, Handler handle)
        {
            while (true)
            {
                TcpClient conn;
                try
                {
                    conn = listener.AcceptTcpClient();
                }
                catch (Exception)
                {
                    return;
                }
                using (conn)
                {
                    try
                    {
                        var stream = conn.GetStream();
                        var first = HeadLine(stream).Split(' ');
                        var headers = new Dictionary<string, string>();
                        for (var line = HeadLine(stream); "" != line; line = HeadLine(stream))
                        {
                            var colon = line.IndexOf(':');
                            if (0 < colon)
                            {
                                headers[line.Substring(0, colon).Trim().ToLowerInvariant()] =
                                    line.Substring(colon + 1).Trim();
                            }
                        }
                        handle(conn, stream, first[0], (1 < first.Length ? first[1] : "").Split('?')[0], headers);
                    }
                    catch (Exception)
                    {
                    }
                }
            }
        }

        private static string HeadLine(NetworkStream stream)
        {
            var bytes = new List<byte>();
            while (true)
            {
                var b = stream.ReadByte();
                if (b < 0)
                {
                    throw new IOException("the client went before its request was whole");
                }
                if (b == '\n')
                {
                    break;
                }
                if (b != '\r')
                {
                    bytes.Add((byte)b);
                }
            }
            return Latin1.GetString(bytes.ToArray());
        }

        // The body as it arrives; null once `stop` says enough has, with what
        // had arrived in `got`.
        private static byte[]? Body(NetworkStream stream, Dictionary<string, string> headers, Func<long, bool> stop,
            MemoryStream got)
        {
            var buf = new byte[4096];
            bool Take(int want)
            {
                for (var left = want; 0 < left;)
                {
                    var n = stream.Read(buf, 0, Math.Min(buf.Length, left));
                    if (n <= 0)
                    {
                        return true;
                    }
                    got.Write(buf, 0, n);
                    left -= n;
                    if (stop(got.Length))
                    {
                        return false;
                    }
                }
                return true;
            }
            if ("chunked" == headers.GetValueOrDefault("transfer-encoding"))
            {
                for (var size = Convert.ToInt32(HeadLine(stream), 16); 0 < size;
                    size = Convert.ToInt32(HeadLine(stream), 16))
                {
                    if (!Take(size))
                    {
                        return null;
                    }
                    HeadLine(stream);
                }
                HeadLine(stream);
            }
            else if (int.TryParse(headers.GetValueOrDefault("content-length"), out var length) && !Take(length))
            {
                return null;
            }
            return got.ToArray();
        }

        private string? DialectOf(string url) => _found.FirstOrDefault(f => url.StartsWith(f.Path, StringComparison.Ordinal))?.Dialect;

        private static void Answer(NetworkStream stream, int status, List<(string, string)> headers, object? body)
        {
            var bytes = body == null ? Array.Empty<byte>() : Encoding.UTF8.GetBytes(JsonSerializer.Serialize(body));
            var head = new StringBuilder("HTTP/1.1 " + status + " X\r\n");
            foreach (var (k, v) in headers)
            {
                head.Append(k).Append(": ").Append(v).Append("\r\n");
            }
            if (204 != status)
            {
                head.Append("content-length: ").Append(bytes.Length).Append("\r\n");
            }
            head.Append("connection: close\r\n\r\n");
            stream.Write(Latin1.GetBytes(head.ToString()));
            stream.Write(bytes);
            stream.Flush();
        }

        private void Handle(TcpClient conn, NetworkStream stream, string method, string url,
            Dictionary<string, string> headers)
        {
            var dialect = DialectOf(url);
            var own = new List<(string, string)>();
            if ("tus" == dialect)
            {
                own.Add(("tus-resumable", "1.0.0"));
            }
            var json = ("content-type", "application/json");
            string? fault;
            lock (_lock)
            {
                fault = _fault;
                if ("PATCH" == method && ("drop" == fault || "advance" == fault))
                {
                    _fault = null;
                }
            }

            var id = Regex.Match(url, "/([^/]+)$").Groups[1].Value;
            var got = new MemoryStream();
            var body = Body(stream, headers, n => "drop" == fault && "PATCH" == method && 1000 <= n, got);
            if (body == null)
            {
                lock (_lock)
                {
                    if (Kept.TryGetValue(id, out var cut))
                    {
                        cut.Bytes = cut.Bytes.Concat(got.ToArray().Take(600)).ToArray();
                    }
                }
                conn.Client.LingerState = new LingerOption(true, 0);
                return;
            }

            lock (_lock)
            {
                if ("POST" == method)
                {
                    var size = JsonDocument.Parse(0 == body.Length ? "{}" : Encoding.UTF8.GetString(body)).RootElement
                        .GetProperty("size").GetInt64();
                    var made = "s" + Kept.Count;
                    var location = "elsewhere" == fault
                        ? Other + url + "/" + made + "?signature=" + SessionSigned : url + "/" + made;
                    Kept[made] = new Kept { Id = made, Size = size, Dialect = dialect ?? "", Location = location };
                    Answer(stream, 201, new List<(string, string)> { json, ("location", location) }.Concat(own).ToList(),
                        Map(("id", made), ("size", size), ("offset", 0)));
                    return;
                }
                if (!Kept.TryGetValue(id, out var k) || "expire" == fault || ("lapse" == fault && "PATCH" == method))
                {
                    Answer(stream, 404, new List<(string, string)> { json }, Map(("error", "gone")));
                    return;
                }
                if ("GET" == method)
                {
                    Reads.Add(id);
                    var out_ = new List<(string, string)> { json };
                    out_.AddRange(own);
                    if ("ietf" == k.Dialect)
                    {
                        out_.Add(("upload-offset", k.Bytes.Length.ToString()));
                    }
                    if ("limit" == fault)
                    {
                        out_.Add(("upload-limit", "max-append-size=1024"));
                    }
                    Answer(stream, 200, out_, Map(("id", id), ("size", k.Size), ("offset", k.Bytes.Length)));
                    return;
                }
                Patches.Add((headers, body.Length));
                var type = headers.GetValueOrDefault("content-type") ?? "";
                var offset = long.TryParse(headers.GetValueOrDefault("upload-offset"), out var o) ? o : -1;
                if ("tus" == k.Dialect && ("1.0.0" != headers.GetValueOrDefault("tus-resumable") ||
                    "application/offset+octet-stream" != type))
                {
                    Answer(stream, 412, own, null);
                    return;
                }
                if ("ietf" == k.Dialect && ("11" != headers.GetValueOrDefault("upload-draft-interop-version") ||
                    "application/partial-upload" != type))
                {
                    Answer(stream, 400, new List<(string, string)>(), null);
                    return;
                }
                if ("advance" == fault)
                {
                    k.Bytes = k.Bytes.Concat(body.Take(100)).ToArray();
                }
                var ietf = "ietf" == k.Dialect;
                if (offset != k.Bytes.Length)
                {
                    var conflict = own.Concat(new[] { ("upload-offset", k.Bytes.Length.ToString()) }).ToList();
                    if (ietf)
                    {
                        conflict.Add(("upload-complete", "?0"));
                    }
                    Answer(stream, 409, conflict, null);
                    return;
                }
                k.Bytes = k.Bytes.Concat(body).ToArray();
                var complete = k.Bytes.Length == k.Size;
                if (ietf && complete != ("?1" == headers.GetValueOrDefault("upload-complete")))
                {
                    Answer(stream, 400, new List<(string, string)>(), null);
                    return;
                }
                var done = own.Concat(new[] { ("upload-offset", k.Bytes.Length.ToString()) }).ToList();
                if (ietf)
                {
                    done.Add(("upload-complete", complete ? "?1" : "?0"));
                }
                Answer(stream, 204, done, null);
            }
        }
    }

    private sealed record Said(int Status, Dictionary<string, object?>? Headers = null, object? Body = null);

    // A session server that keeps one upload and answers as its dialect does,
    // unless the case's script answers first.
    private sealed class Scripted
    {
        public long Size;
        public byte[] Bytes = Array.Empty<byte>();
        public int Patches;
        public int Reads;
        public readonly List<string> Puts = new();
        public bool Complete;
        public string? Location;
        public string Asked = "";
        public Func<Scripted, Said?>? OnRead;
        public Func<Scripted, long, byte[], bool, Said?>? OnAppend;
        private readonly SessionRef _ref;

        public Scripted(SessionRef ref_)
        {
            _ref = ref_;
        }

        public Dictionary<string, object?> Done(bool done) =>
            "ietf" == _ref.Dialect ? Map(("upload-complete", done ? "?1" : "?0")) : new Dictionary<string, object?>();

        public Dictionary<string, object?> Say(Said said)
        {
            var headers = Map(("content-type", "application/json"));
            if ("tus" == _ref.Dialect)
            {
                headers["tus-resumable"] = "1.0.0";
            }
            foreach (var kv in said.Headers ?? new Dictionary<string, object?>())
            {
                headers[kv.Key] = kv.Value;
            }
            return Map(("status", said.Status), ("statusText", "X"), ("headers", headers),
                ("json", (Func<object?>)(() => said.Body)),
                ("body", said.Body == null ? "" : JsonSerializer.Serialize(said.Body)));
        }

        public Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> def)
        {
            var method = (def.GetValueOrDefault("method") as string ?? "GET").ToUpperInvariant();
            var body = BodyOf(def.GetValueOrDefault("body"));
            var headers = def.GetValueOrDefault("headers") as Dictionary<string, object?> ??
                new Dictionary<string, object?>();
            if ("POST" == method)
            {
                Size = JsonDocument.Parse(0 == body.Length ? "{}" : Encoding.UTF8.GetString(body)).RootElement
                    .GetProperty("size").GetInt64();
                Complete = "tus" == _ref.Dialect && 0 == Size;
                Asked = url;
                return Say(new Said(201, Map(("location", Location ?? new Uri(url).AbsolutePath + "/s1")),
                    Map(("id", "s1"), ("size", Size), ("offset", 0))));
            }
            if ("GET" == method)
            {
                Reads++;
                var read = OnRead?.Invoke(this);
                if (read != null)
                {
                    return Say(read);
                }
                var at = Map(("upload-offset", Bytes.Length.ToString()));
                foreach (var kv in Done(Complete))
                {
                    at[kv.Key] = kv.Value;
                }
                return Say(new Said(200, at, Map(("id", "s1"), ("size", Size), ("offset", Bytes.Length))));
            }
            Patches++;
            Puts.Add(Header(headers, "upload-complete"));
            var offset = long.TryParse(Header(headers, "upload-offset"), out var o) ? o : -1;
            var last = "?1" == Header(headers, "upload-complete");
            var scripted = OnAppend?.Invoke(this, offset, body, last);
            if (scripted != null)
            {
                return Say(scripted);
            }
            if (offset != Bytes.Length)
            {
                return Say(new Said(409, Map(("upload-offset", Bytes.Length.ToString()))));
            }
            Bytes = Bytes.Concat(body).ToArray();
            Complete = Bytes.Length == Size && ("tus" == _ref.Dialect || last);
            var answer = Map(("upload-offset", Bytes.Length.ToString()));
            foreach (var kv in Done(Complete))
            {
                answer[kv.Key] = kv.Value;
            }
            return Say(new Said(204, answer));
        }
    }

    private static byte[] BodyOf(object? body)
    {
        switch (body)
        {
            case null:
                return Array.Empty<byte>();
            case string text:
                return Encoding.UTF8.GetBytes(text);
            case byte[] bytes:
                return bytes;
            case Stream stream:
                var into = new MemoryStream();
                stream.CopyTo(into);
                return into.ToArray();
            default:
                return Encoding.UTF8.GetBytes(body.ToString() ?? "");
        }
    }

    private static string Header(Dictionary<string, object?> headers, string name) =>
        headers.FirstOrDefault(kv => string.Equals(kv.Key, name, StringComparison.OrdinalIgnoreCase)).Value as string ?? "";

    private static (ProjectNameSDK Sdk, ProjectNameEntityBase Ent) ScriptedOpen(SessionRef ref_, Scripted s,
        Dictionary<string, object?>? opts = null, long size = SessionSize, Dictionary<string, object?>? sdkopts = null)
    {
        var options = new Dictionary<string, object?>(sdkopts ?? new Dictionary<string, object?>())
        {
            ["system"] = Map(("fetch", (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)s.Fetch)),
        };
        var sdk = SessionClient("http://api.test", opts, options);
        var ent = SessionEntity(sdk, ref_);
        ent.Create(Map(("size", size)));
        return (sdk, ent);
    }

    // A caller's stream that says whether it was let go.
    private sealed class CallerStream : Stream
    {
        private readonly long _total;
        public long Given;
        public bool Disposed;

        public CallerStream(long total)
        {
            _total = total;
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
            if (_total <= Given || 0 == count)
            {
                return 0;
            }
            var n = (int)Math.Min(Math.Min(500, count), _total - Given);
            Array.Fill(buffer, (byte)(Given & 255), offset, n);
            Given += n;
            return n;
        }

        protected override void Dispose(bool disposing)
        {
            Disposed = true;
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // A file whose first reader waits for the second, as the reader of a transport
    // that goes on with a request after its answer may.
    private sealed class Overlapped : BinarySourceBase
    {
        public readonly byte[] Content;
        public readonly ManualResetEventSlim Inside = new();
        public Thread? Late;
        private readonly ManualResetEventSlim _second = new();
        private int _opened;

        public Overlapped(byte[] content) : base("bytes", null, null)
        {
            Content = content;
        }

        public override long? Size => Content.Length;

        public override bool Replayable => true;

        public override IEnumerable<byte[]> Open(Context ctx) => OpenAt(ctx, 0);

        public override IEnumerable<byte[]> OpenAt(Context ctx, long offset)
        {
            switch (Interlocked.Increment(ref _opened))
            {
                case 1:
                    Inside.Set();
                    _second.Wait(10000);
                    break;
                case 2:
                    _second.Set();
                    Late!.Join(200);
                    break;
            }
            yield return Content.AsSpan((int)offset).ToArray();
        }
    }

    private static IEnumerable<byte[]> Pieces(byte[] content, int size)
    {
        for (var i = 0; i < content.Length; i += size)
        {
            yield return content.AsSpan(i, Math.Min(size, content.Length - i)).ToArray();
        }
    }

    private static string Sha256Of(byte[] bytes) => Convert.ToBase64String(SHA256.HashData(bytes));

    private static ProjectNameError Conflicted(Action what, string why)
    {
        var err = Refused(what);
        Check("binary_session_conflict" == err.Code, why + ": " + err.Code + ": " + err.Message);
        Check(409 == err.Status, why + ": status " + err.Status);
        return err;
    }

    private static bool Same(byte[]? a, byte[] b) => a != null && a.SequenceEqual(b);

    private static List<(string Name, Action<SessionRef> Run)> SessionCases(SessionServer net, List<SessionRef> found)
    {
        var out_ = new List<(string, Action<SessionRef>)>();
        void Add(string name, Action<SessionRef> run) => out_.Add((name, run));

        ProjectNameEntityBase Opened(ProjectNameSDK sdk, SessionRef ref_)
        {
            var ent = SessionEntity(sdk, ref_);
            ent.Create(Map(("size", SessionSize)));
            return ent;
        }

        Add("Send() moves the whole source in chunks, with the dialect's own headers", ref_ =>
        {
            var ent = Opened(SessionClient(net.Base, Chunked(1000)), ref_);
            var seen = new List<Dictionary<string, object?>>();
            Check(ReferenceEquals(Sess(ent).Send(SessionContent(1), null, Progress(seen.Add)), ent), "not the entity");
            Check(Same(net.Stored(IdOf(ent)), SessionContent(1)), "the stored bytes differ");
            Check(5 == net.PatchCount, net.PatchCount + " appends");
            var last = net.Patches[^1].Headers;
            if ("tus" == ref_.Dialect)
            {
                Check("1.0.0" == last.GetValueOrDefault("tus-resumable"), Text(last));
            }
            else
            {
                Check("?1" == last.GetValueOrDefault("upload-complete"), Text(last));
                Check("?0" == net.Patches[0].Headers.GetValueOrDefault("upload-complete"), Text(net.Patches[0].Headers));
            }
            Check(Equals((long)SessionSize, seen[^1]["count"]), Text(seen[^1]));
        });

        Add(HeldArguments, ref_ =>
        {
            var args = SessionArgs(ref_);
            var sent = new List<List<string>>();
            var s = new Scripted(ref_);
            Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> def)
            {
                if ("POST" != def.GetValueOrDefault("method") as string)
                {
                    sent.Add(CarriedArgs(url, def, args));
                }
                return s.Fetch(url, def);
            }
            var ent = Opened(SessionClient("http://api.test", Chunked(2000), Map(("system", Map(("fetch",
                (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)Fetch))))), ref_);
            ent.Match(Merge((Dictionary<string, object?>)ent.Match()!, NamedArgs(args)));
            Sess(ent).Send(SessionContent(16));
            Check(Same(s.Bytes, SessionContent(16)), "the stored bytes differ");
            Check(0 < s.Patches && 0 < s.Reads && s.Patches + s.Reads == sent.Count,
                s.Patches + " append(s), " + s.Reads + " read(s), " + sent.Count + " request(s)");
            Check(sent.TrueForAll(one => one.SequenceEqual(ExpectedArgs(args))), Text(sent));
        });

        Add("a dropped append resumes from the offset the server holds", ref_ =>
        {
            if (!Has("fs"))
            {
                return;
            }
            var file = Path.Combine(Tmpdir(), "up.bin");
            File.WriteAllBytes(file, SessionContent(2));
            var sdk = SessionClient(net.Base, Chunked(2000));
            var ent = Opened(sdk, ref_);
            net.Fault = "drop";
            Sess(ent).Send(BinarySource.Path(sdk, file));
            Check(Same(net.Stored(IdOf(ent)), SessionContent(2)), "the stored bytes differ");
        });

        Add("a stream source that failed after bytes left is spent, never buffered", ref_ =>
        {
            if (!Has("stream"))
            {
                return;
            }
            var sdk = SessionClient(net.Base, Chunked(2000));
            var ent = Opened(sdk, ref_);
            net.Fault = "drop";
            var src = BinarySource.Stream(sdk, Pieces(SessionContent(3), 500), SessionSize);
            var err = Refused(() => Sess(ent).Send(src));
            Check("binary_source_spent" == err.Code, err.Code + ": " + err.Message);
            Check(1 == net.ReadCount, net.ReadCount + " offset reads");
        });

        Add("a 409 moves the append to the offset read after it", ref_ =>
        {
            var ent = Opened(SessionClient(net.Base, Chunked(1000)), ref_);
            net.Fault = "advance";
            Sess(ent).Send(SessionContent(4));
            Check(Same(net.Stored(IdOf(ent)), SessionContent(4)), "the stored bytes differ");
            Check(2 == net.ReadCount, net.ReadCount + " offset reads");
        });

        Add("an expired session is final, with its status", ref_ =>
        {
            foreach (var lapse in new[] { "expire", "lapse" })
            {
                var ent = Opened(SessionClient(net.Base), ref_);
                net.Fault = lapse;
                var err = Refused(() => Sess(ent).Send(SessionContent(5)));
                Check("binary_session_expired" == err.Code, lapse + ": " + err.Code);
                Check(404 == err.Status, lapse + ": status " + err.Status);
                net.Fault = null;
            }
        });

        Add("a token resumes the session in another client", ref_ =>
        {
            var ent = Opened(SessionClient(net.Base, Chunked(2000, 1)), ref_);
            net.Fault = "drop";
            Refused(() => Sess(ent).Send(SessionContent(6)));
            var token = ThroughJson(Sess(ent).Token());
            Check("session".Equals(token["binary$"]) && ref_.Entity.Equals(token["entity"]), Text(token));
            var again = Sess(SessionEntity(SessionClient(net.Base, Chunked(2000)), ref_)).Resume(token);
            Sess(again).Send(SessionContent(6));
            var id = (token["match"] as Dictionary<string, object?>)!["id"] as string ?? "";
            Check(Same(net.Stored(id), SessionContent(6)), "the stored bytes differ");
        });

        Add("a token on the server its operations declare resumes there", ref_ =>
        {
            var points = Sub(Sub(Sub(SdkConfig.SharedConfig(), "entity"), ref_.Entity), "op").Values
                .SelectMany(op => (List<object?>)((Dictionary<string, object?>)op!)["points"]!)
                .Select(point => (Dictionary<string, object?>)point!).ToList();
            var held = points.Select(point => point.GetValueOrDefault("servers")).ToList();
            points.ForEach(point => point["servers"] = new List<object?> { Map(("url", net.Base)) });
            try
            {
                var own = () => SessionClient("", Chunked(2000, 1));
                var ent = Opened(own(), ref_);
                net.Fault = "drop";
                Refused(() => Sess(ent).Send(SessionContent(10)));
                var token = ThroughJson(Sess(ent).Token());
                Check(((string)token["url"]!).StartsWith(net.Base, StringComparison.Ordinal), Text(token));
                Sess(Sess(SessionEntity(own(), ref_)).Resume(token)).Send(SessionContent(10));
                var id = (token["match"] as Dictionary<string, object?>)!["id"] as string ?? "";
                Check(Same(net.Stored(id), SessionContent(10)), "the stored bytes differ");
                token["url"] = net.Other + "/x";
                var err = Refused(() => Sess(SessionEntity(own(), ref_)).Resume(token));
                Check("binary_resume_invalid" == err.Code, err.Code);
            }
            finally
            {
                for (var i = 0; i < points.Count; i++)
                {
                    if (null == held[i])
                    {
                        points[i].Remove("servers");
                    }
                    else
                    {
                        points[i]["servers"] = held[i];
                    }
                }
            }
        });

        Add("a token for another entity, or none, is refused", ref_ =>
        {
            var ent = Sess(SessionEntity(SessionClient(net.Base), ref_));
            foreach (var token in new object?[]
            {
                null,
                Map(("binary$", "session"), ("entity", "other"), ("dialect", ref_.Dialect), ("match", Map()),
                    ("offset", 0L)),
                Map(("binary$", "session"), ("entity", ref_.Entity), ("dialect", ref_.Dialect),
                    ("match", Map(("id", Map()))), ("offset", 0L)),
                Map(("binary$", "session"), ("entity", ref_.Entity), ("dialect", ref_.Dialect), ("match", Map()),
                    ("offset", -1L)),
            })
            {
                var err = Refused(() => ent.Resume(token));
                Check("binary_resume_invalid" == err.Code, Text(token) + ": " + err.Code);
            }
        });

        Add("a session on another origin is refused, and its URL is a secret", ref_ =>
        {
            var sdk = SessionClient(net.Base);
            net.Fault = "elsewhere";
            var ent = Opened(sdk, ref_);
            net.Fault = null;
            var told = net.Location(IdOf(ent));
            Check(!Text(sdk.GetUtility().Clean(sdk.GetRootCtx(), Map(("told", told)))).Contains(told),
                "the create's Location was not a secret before Token()");
            var forms = new List<object?>
            {
                told, told.Substring("http://".Length), "signature=" + SessionSigned, SessionSigned,
            };
            var hidden = Text(forms.Select(_ => "[redacted]"));
            string Shown(ProjectNameSDK client) => Text(client.GetUtility().Clean(client.GetRootCtx(), forms));
            Check(hidden == Shown(sdk), Shown(sdk));
            var err = Refused(() => Sess(ent).Send(SessionContent(7)));
            Check("binary_redirect_refused" == err.Code, err.Code);
            var url = Sess(ent).Token()["url"] as string ?? "";
            Check(url.StartsWith(net.Other, StringComparison.Ordinal), url);
            Check(!Text(sdk.GetUtility().Clean(sdk.GetRootCtx(), Map(("url", url)))).Contains(url), "the URL was kept");
            var later = SessionClient(net.Base, Map(("hosts", new List<object?> { "localhost" })));
            Sess(SessionEntity(later, ref_)).Resume(Sess(ent).Token());
            Check(hidden == Shown(later), Shown(later));
        });

        Add("write: false refuses before any request", ref_ =>
        {
            var ent = Opened(SessionClient(net.Base, Map(("write", false))), ref_);
            var err = Refused(() => Sess(ent).Send(SessionContent(8)));
            Check("binary_denied" == err.Code, err.Code);
            Check(0 == net.PatchCount, net.PatchCount + " appends");
        });

        Add("a server's max-append-size bounds each append", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            var ent = Opened(SessionClient(net.Base, Chunked(4000)), ref_);
            net.Fault = "limit";
            Sess(ent).Send(SessionContent(9));
            Check(net.Patches.All(p => p.Length <= 1024), Text(net.Patches.Select(p => p.Length)));
            Check(Same(net.Stored(IdOf(ent)), SessionContent(9)), "the stored bytes differ");
        });

        Add("Send() names the dialect's plugin when the SDK lacks it", ref_ =>
        {
            if (Has(SessionPlugin(ref_)))
            {
                return;
            }
            var ent = Opened(SessionClient(net.Base), ref_);
            var err = Refused(() => Sess(ent).Send(SessionContent(10)));
            Check("binary_feature_inactive" == err.Code, err.Code);
            Check(err.Message.Contains(SessionPlugin(ref_) + " plugin"), err.Message);
        });

        // What a session server, a token or the caller's own code may not do
        // to a Send(): each case scripts the server on system.fetch, so none
        // depends on the listener above or on a clock.

        Add("H32: an append answered with an offset past what it sent is refused for good", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnAppend = (s, _, body, _) =>
                {
                    s.Bytes = s.Bytes.Concat(body).ToArray();
                    return new Said(204, Map(("upload-offset", SessionSize.ToString())));
                },
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
            Conflicted(() => Sess(ent).Send(SessionContent(11)), "offset past the bytes sent");
            Check(1 == s.Patches, s.Patches + " appends");
            Check(1000 == s.Bytes.Length, s.Bytes.Length + " bytes held");
        });

        Add("H32: an offset read past the size is refused before any append", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnRead = s => new Said(200, Map(("upload-offset", "999999")),
                    Map(("id", "s1"), ("size", s.Size), ("offset", 999999))),
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
            Conflicted(() => Sess(ent).Send(SessionContent(12)), "read past the size");
            Check(0 == s.Patches, s.Patches + " appends");
        });

        Add("H32: an offset that does not fit a safe integer is refused, read or answered", ref_ =>
        {
            const string huge = "99999999999999999999";
            var read = new Scripted(ref_)
            {
                OnRead = s => new Said(200, Map(("upload-offset", huge)), Map(("id", "s1"), ("size", s.Size))),
            };
            var first = ScriptedOpen(ref_, read);
            Conflicted(() => Sess(first.Ent).Send(SessionContent(13)), "read");
            Check(0 == read.Patches, read.Patches + " appends");
            var answered = new Scripted(ref_)
            {
                OnAppend = (_, _, _, _) => new Said(204, Map(("upload-offset", huge))),
            };
            var second = ScriptedOpen(ref_, answered, Chunked(1000));
            var err = Conflicted(() => Sess(second.Ent).Send(SessionContent(13)), "answered");
            Check(err.Message.Contains("safe integer"), err.Message);
            Check(1 == answered.Patches, answered.Patches + " appends");
        });

        Add("H32: a 409 is judged by the offset read after it, never by its own header", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnAppend = (_, _, _, _) => new Said(409, Map(("upload-offset", SessionSize.ToString()))),
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000, 3));
            Refused(() => Sess(ent).Send(SessionContent(14)));
            Check(0 == s.Bytes.Length, s.Bytes.Length + " bytes held");
            Check(3 == s.Patches, s.Patches + " appends");
            Check(3 == s.Reads, s.Reads + " offset reads");
        });

        Add("H32: an append answered without the offset it reached is refused", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnAppend = (s, _, body, _) =>
                {
                    s.Bytes = s.Bytes.Concat(body).ToArray();
                    return new Said(204);
                },
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
            var err = Conflicted(() => Sess(ent).Send(SessionContent(15)), "no offset");
            Check(err.Message.Contains("without the offset"), err.Message);
            Check(1 == s.Patches, s.Patches + " appends");
        });

        Add("H32: an offset short of what was sent is continued from", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnAppend = (s, offset, body, last) =>
                {
                    if (offset != s.Bytes.Length)
                    {
                        return null;
                    }
                    var taken = body.Length <= 100 ? body : body.AsSpan(0, body.Length - 100).ToArray();
                    s.Bytes = s.Bytes.Concat(taken).ToArray();
                    s.Complete = s.Bytes.Length == s.Size && ("tus" == ref_.Dialect || last);
                    var answer = Map(("upload-offset", s.Bytes.Length.ToString()));
                    foreach (var kv in s.Done(s.Complete))
                    {
                        answer[kv.Key] = kv.Value;
                    }
                    return new Said(204, answer);
                },
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
            Sess(ent).Send(SessionContent(16));
            Check(s.Bytes.SequenceEqual(SessionContent(16)), "the stored bytes differ");
        });

        Add("bytes that a transport reads after its answer leave the digest of the session as it is", ref_ =>
        {
            var s = new Scripted(ref_);
            var source = new Overlapped(SessionContent(18));
            Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> def)
            {
                if ("PATCH" != def.GetValueOrDefault("method") as string || source.Late != null)
                {
                    return s.Fetch(url, def);
                }
                source.Late = new Thread(() =>
                {
                    try
                    {
                        BodyOf(def.GetValueOrDefault("body"));
                    }
                    catch (Exception)
                    {
                    }
                });
                source.Late.Start();
                Check(source.Inside.Wait(10000), "the body was not read");
                s.Bytes = source.Content.AsSpan(0, 300).ToArray();
                return s.Say(new Said(500));
            }
            var ent = Opened(SessionClient("http://api.test", Chunked(1000), Map(("system", Map(("fetch",
                (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)Fetch))))), ref_);
            Sess(ent).Send(source);
            Check(Same(s.Bytes, source.Content), "the stored bytes differ");
            Check(Sha256Of(source.Content).Equals(Sess(ent).Token()["sha256"]), Text(Sess(ent).Token()));
        });

        Add("H32: an append the server takes no bytes of is a failure", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnAppend = (s, _, _, _) => 20 < s.Patches ? new Said(410, null, Map()) :
                    new Said(204, Merge(Map(("upload-offset", s.Bytes.Length.ToString())), s.Done(false))),
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000, 3));
            Conflicted(() => Sess(ent).Send(SessionContent(17)), "no advance");
            Check(3 == s.Patches, s.Patches + " appends");
        });

        Add("H32: an empty source completes the session the dialect's way", ref_ =>
        {
            foreach (var streamed in Has("stream") ? new[] { false, true } : new[] { false })
            {
                var s = new Scripted(ref_);
                var (sdk, ent) = ScriptedOpen(ref_, s, null, 0);
                object source = streamed
                    ? BinarySource.Stream(sdk, new List<byte[]>(), 0L) : Array.Empty<byte>();
                Check(ReferenceEquals(Sess(ent).Send(source), ent), "not the entity");
                Check(s.Puts.SequenceEqual("ietf" == ref_.Dialect ? new[] { "?1" } : Array.Empty<string>()), Text(s.Puts));
                Check(s.Complete, "the server does not hold the upload complete");
            }
        });

        if (Has("stream"))
        {
            Add("a stream that declares no bytes and gives some is refused by send()", ref_ =>
            {
                var s = new Scripted(ref_);
                var (sdk, ent) = ScriptedOpen(ref_, s, null, 0);
                RefusedAs("binary_source_refused", () =>
                    Sess(ent).Send(BinarySource.Stream(sdk, new List<byte[]> { new byte[3] }, 0L)));
                Check(0 == s.Patches, s.Patches + " appends");
            });

            Add("a send given up on as its stream stalls ends at once", ref_ =>
            {
                var (sdk, ent) = ScriptedOpen(ref_, new Scripted(ref_), null, 0);
                EndsAtOnce((source, signal) => Sess(ent).Send(BinarySource.Stream(sdk, source, 0L), null, signal));
            });
        }

        Add("H32: the IETF upload ends only when the server says it is complete", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            var unconfirmed = new Scripted(ref_)
            {
                OnAppend = (s, offset, body, last) =>
                {
                    if (offset != s.Bytes.Length)
                    {
                        return null;
                    }
                    s.Bytes = s.Bytes.Concat(body).ToArray();
                    var answer = Map(("upload-offset", s.Bytes.Length.ToString()));
                    if (last)
                    {
                        answer["upload-complete"] = "?0";
                    }
                    return new Said(204, answer);
                },
            };
            var first = ScriptedOpen(ref_, unconfirmed, Chunked(1000));
            Conflicted(() => Sess(first.Ent).Send(SessionContent(18)), "unconfirmed");
            Check(2 == unconfirmed.Reads, unconfirmed.Reads + " offset reads");

            var confirmed = new Scripted(ref_)
            {
                OnAppend = (s, offset, body, last) =>
                {
                    if (offset != s.Bytes.Length)
                    {
                        return null;
                    }
                    s.Bytes = s.Bytes.Concat(body).ToArray();
                    s.Complete = last;
                    return last ? new Said(200, Map(("upload-complete", "?1")), Map(("id", "s1"))) :
                        new Said(204, Map(("upload-offset", s.Bytes.Length.ToString())));
                },
            };
            var second = ScriptedOpen(ref_, confirmed, Chunked(1000));
            Check(ReferenceEquals(Sess(second.Ent).Send(SessionContent(18)), second.Ent), "not the entity");
            Check(confirmed.Bytes.SequenceEqual(SessionContent(18)), "the stored bytes differ");
        });

        Add("H32: an IETF append answered with Upload-Complete alone took all it was sent", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            var s = new Scripted(ref_)
            {
                OnAppend = (s, offset, body, last) =>
                {
                    if (offset != s.Bytes.Length)
                    {
                        return null;
                    }
                    s.Bytes = s.Bytes.Concat(body).ToArray();
                    s.Complete = last;
                    return new Said(204, s.Done(last));
                },
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
            Check(ReferenceEquals(Sess(ent).Send(SessionContent(18)), ent), "not the entity");
            Check(s.Bytes.SequenceEqual(SessionContent(18)), "the stored bytes differ");
            Check(5 == s.Patches && 1 == s.Reads, s.Patches + " appends, " + s.Reads + " offset reads");
        });

        Add("H32: an IETF upload whose target refuses it is over", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            foreach (var (status, nth) in new[] { (403, 1), (422, 5) })
            {
                var s = new Scripted(ref_)
                {
                    OnAppend = (s, _, body, _) =>
                    {
                        if (nth != s.Patches)
                        {
                            return null;
                        }
                        s.Bytes = s.Bytes.Concat(body).ToArray();
                        s.Complete = true;
                        return new Said(status, s.Done(true), Map(("message", "refused")));
                    },
                };
                var (sdk, ent) = ScriptedOpen(ref_, s, Chunked(1000));
                var err = Refused(() => Sess(ent).Send(SessionContent(18)));
                Check(status == err.Status, status + ": " + err.Status + " " + err.Message);
                var again = Conflicted(() => Sess(ent).Send(SessionContent(18)), "sent again");
                Check(again.Message.Contains("ended with HTTP " + status), again.Message);
                Check(nth == s.Patches && 1 == s.Reads, s.Patches + " appends, " + s.Reads + " offset reads");
                var token = ThroughJson(Sess(ent).Token());
                Check(status.ToString() == token["refused"]?.ToString(), Text(token));
                var resumed = Refused(() => Sess(SessionEntity(sdk, ref_)).Resume(token));
                Check("binary_resume_invalid" == resumed.Code, resumed.Code);
            }
        });

        Add("H32: an IETF upload that is complete before its last byte is refused", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            void Early(int patches, Scripted s)
            {
                var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
                var err = Conflicted(() => Sess(ent).Send(SessionContent(18)), "complete early");
                Check(err.Message.Contains("before its last byte"), err.Message);
                Check(patches == s.Patches && 1 == s.Reads, s.Patches + " appends, " + s.Reads + " offset reads");
            }
            foreach (var stated in new[] { Map(("upload-offset", "1000")), Map() })
            {
                Early(1, new Scripted(ref_) { OnAppend = (s, _, _, _) => new Said(204, Merge(stated, s.Done(true))) });
            }
            Early(0, new Scripted(ref_)
            {
                OnRead = s => new Said(200, Merge(Map(("upload-offset", "1000")), s.Done(true)),
                    Map(("id", "s1"), ("size", s.Size), ("offset", 1000))),
            });
        });

        Add("H32: a parameter on a header of the IETF dialect changes nothing", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            Dictionary<string, object?> Stated(Scripted s) => Map(("upload-offset", s.Bytes.Length + ";a=1"),
                ("upload-length", s.Size + ";a"), ("upload-complete", (s.Complete ? "?1" : "?0") + ";a=\"b;c\""),
                ("upload-limit", "max-size=9000;a, max-append-size=2000;a=\"b\""));
            var s = new Scripted(ref_)
            {
                OnRead = s => new Said(200, Stated(s), Map(("id", "s1"), ("offset", s.Bytes.Length))),
                OnAppend = (s, offset, body, last) =>
                {
                    if (offset != s.Bytes.Length)
                    {
                        return null;
                    }
                    s.Bytes = s.Bytes.Concat(body).ToArray();
                    s.Complete = last;
                    return new Said(204, Stated(s));
                },
            };
            var (_, ent) = ScriptedOpen(ref_, s);
            Check(ReferenceEquals(Sess(ent).Send(SessionContent(18)), ent), "not the entity");
            Check(s.Bytes.SequenceEqual(SessionContent(18)), "the stored bytes differ");
            Check(3 == s.Patches && 1 == s.Reads, s.Patches + " appends, " + s.Reads + " offset reads");
        });

        Add("H33: a server that rewinds after every success fails within attempts", ref_ =>
        {
            var s = new Scripted(ref_)
            {
                OnAppend = (s, offset, body, _) =>
                {
                    if (50 < s.Patches)
                    {
                        return null;
                    }
                    if (0 != offset)
                    {
                        s.Bytes = Array.Empty<byte>();
                        return new Said(409, Map(("upload-offset", "0")));
                    }
                    s.Bytes = body;
                    return new Said(204, Merge(Map(("upload-offset", s.Bytes.Length.ToString())), s.Done(false)));
                },
            };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000, 3));
            Conflicted(() => Sess(ent).Send(SessionContent(19)), "rewinds");
            Check(s.Patches <= 6, "appends sent: " + s.Patches);
        });

        // A progress callback is an Action here, so it fails by throwing: an
        // exception of its own, or a coded error of the SDK's.
        Add("H22: a progress callback that throws, or rejects, changes nothing in Send()", ref_ =>
        {
            var sources = new List<(string Kind, Func<ProjectNameSDK, object> Make)>
            {
                ("bytes", _ => SessionContent(20)),
            };
            if (Has("stream"))
            {
                sources.Add(("stream", sdk => BinarySource.Stream(sdk, Pieces(SessionContent(20), 500), SessionSize)));
            }
            foreach (var (kind, make) in sources)
            {
                foreach (var coded in new[] { false, true })
                {
                    var s = new Scripted(ref_);
                    var (sdk, ent) = ScriptedOpen(ref_, s, Chunked(1000));
                    var calls = 0;
                    var progress = Progress(_ =>
                    {
                        calls++;
                        throw coded ? sdk.GetRootCtx().MakeError("caller_bug", "caller bug")
                            : new InvalidOperationException("caller bug");
                    });
                    Check(ReferenceEquals(Sess(ent).Send(make(sdk), null, progress), ent), kind + ": not the entity");
                    Check(s.Bytes.SequenceEqual(SessionContent(20)), kind + ": the stored bytes differ");
                    Check(1 == s.Reads, kind + ": " + s.Reads + " offset reads");
                    Check(0 < calls, kind + ": the callback was not called");
                }
            }
        });

        Add("H22: a progress callback that throws does not cut a Put()'s body", ref_ =>
        {
            var write = Slots().Write.FirstOrDefault();
            if (!ReferenceEquals(ref_, found[0]) || write == null)
            {
                return;
            }
            var content = new byte[70000];
            Array.Fill(content, (byte)7);
            var file = Path.Combine(Tmpdir(), "up.bin");
            File.WriteAllBytes(file, content);
            var sources = new List<(string Kind, Func<ProjectNameSDK, object> Make)>();
            if (Has("stream"))
            {
                sources.Add(("stream", sdk => BinarySource.Stream(sdk, Pieces(content, 7000), content.Length)));
            }
            if (Has("fs"))
            {
                sources.Add(("path", sdk => BinarySource.Path(sdk, file)));
            }
            foreach (var (kind, make) in sources)
            {
                var arrived = new List<int>();
                var sdk = SessionClient("http://api.test", null, Map(("system", Map(("fetch",
                    (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)((_, def) =>
                    {
                        arrived.Add(BodyOf(def.GetValueOrDefault("body")).Length);
                        return Map(("status", 200), ("statusText", "OK"),
                            ("headers", Map(("content-type", "application/json"))),
                            ("json", (Func<object?>)(() => Map())), ("body", "{}"));
                    }))))));
                var (ent, h) = HandleOf(sdk, write);
                Check(ReferenceEquals(h.Put(make(sdk), null, Progress(_ => throw new InvalidOperationException("caller bug"))),
                    ent), kind + ": not the entity");
                Check(arrived.SequenceEqual(new[] { content.Length }), kind + ": " + Text(arrived));
            }
        });

        Add("H35: Send() lets the caller's stream go, whatever the end", ref_ =>
        {
            if (!Has("stream"))
            {
                return;
            }
            foreach (var status in new[] { 410, 413 })
            {
                var s = new Scripted(ref_) { OnAppend = (_, _, _, _) => new Said(status, null, Map()) };
                var (sdk, ent) = ScriptedOpen(ref_, s, Chunked(1000));
                var caller = new CallerStream(SessionSize);
                Refused(() => Sess(ent).Send(BinarySource.Stream(sdk, caller, SessionSize)));
                Check(caller.Disposed, status + ": the caller's stream was kept");
            }
            var unread = new Scripted(ref_) { OnRead = _ => new Said(410, null, Map()) };
            var early = ScriptedOpen(ref_, unread);
            var kept = new CallerStream(SessionSize);
            var err = Refused(() => Sess(early.Ent).Send(BinarySource.Stream(early.Sdk, kept, SessionSize)));
            Check("binary_session_expired" == err.Code, err.Code);
            Check(kept.Disposed, "the unread stream was kept");

            var whole = new Scripted(ref_);
            var opened = ScriptedOpen(ref_, whole, Chunked(1000), 3000);
            var longer = new CallerStream(SessionSize);
            Check(ReferenceEquals(Sess(opened.Ent).Send(BinarySource.Stream(opened.Sdk, longer), Map(("size", 3000L))),
                opened.Ent), "not the entity");
            Check(3000 == whole.Bytes.Length, whole.Bytes.Length + " bytes held");
            Check(longer.Disposed, "the longer stream was kept after the send");
        });

        // A session the server dropped after its first append, and its token.
        (Scripted S, Dictionary<string, object?> Token) Dropped(SessionRef ref_, byte[] content)
        {
            var s = new Scripted(ref_) { OnAppend = (s, _, _, _) => 2 == s.Patches ? new Said(500, null, Map()) : null };
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000, 1));
            Refused(() => Sess(ent).Send(content));
            return (s, ThroughJson(Sess(ent).Token()));
        }

        Add("H36: a resumed session refuses a source of another size", ref_ =>
        {
            var (s, token) = Dropped(ref_, SessionContent(21));
            Check(1000 == Convert.ToInt64(token["offset"]), Text(token));
            var fetch = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)s.Fetch;
            var again = Sess(SessionEntity(SessionClient("http://api.test", null, Map(("system", Map(("fetch", fetch))))),
                ref_));
            var patches = s.Patches;
            var bigger = SessionContent(21).Concat(SessionContent(21)).ToArray();
            Check("binary_resume_invalid" == Refused(() => Sess(again.Resume(token)).Send(bigger)).Code, "bigger");
            Check("binary_resume_invalid" == Refused(() => Sess(again.Resume(token)).Send(SessionContent(21),
                Map(("size", 6000L)))).Code, "size option");
            Check(patches == s.Patches, "an append was sent");

            var fresh = new Scripted(ref_);
            var (_, ent) = ScriptedOpen(ref_, fresh);
            Check("binary_source_refused" == Refused(() => Sess(ent).Send(SessionContent(21), Map(("size", 6000L)))).Code,
                "fresh size option");
            var told = new Scripted(ref_)
            {
                OnRead = s => new Said(200, Map(("upload-offset", "0"), ("upload-length", "6000")),
                    Map(("id", "s1"), ("size", s.Size), ("offset", 0))),
            };
            var opened = ScriptedOpen(ref_, told);
            Check("binary_source_refused" == Refused(() => Sess(opened.Ent).Send(SessionContent(21))).Code,
                "a stated length");
            Check(0 == fresh.Patches + told.Patches, "an append was sent");
        });

        Add("H36: a resumed session refuses a source of other content, and takes its own", ref_ =>
        {
            var (s, token) = Dropped(ref_, SessionContent(22));
            Check(Sha256Of(SessionContent(22).AsSpan(0, 1000).ToArray()).Equals(token["sha256"]), Text(token));
            var fetch = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)s.Fetch;
            var again = Sess(SessionEntity(SessionClient("http://api.test", Chunked(1000),
                Map(("system", Map(("fetch", fetch))))), ref_));
            var patches = s.Patches;
            Check("binary_resume_invalid" == Refused(() => Sess(again.Resume(token)).Send(SessionContent(23))).Code,
                "other content");
            Check(patches == s.Patches, "an append was sent");
            var resumed = Sess(again.Resume(token));
            Check(ReferenceEquals(resumed.Send(SessionContent(22)), resumed), "not the entity");
            Check(s.Bytes.SequenceEqual(SessionContent(22)), "the stored bytes differ");
            Check(Sha256Of(SessionContent(22)).Equals(resumed.Token()["sha256"]), Text(resumed.Token()));
        });

        Add("H39: a token naming credentials, another scheme or an unlisted origin is refused", ref_ =>
        {
            Dictionary<string, object?> Token(params (string, object?)[] extra) => Merge(Map(("binary$", "session"),
                ("entity", ref_.Entity), ("dialect", ref_.Dialect), ("match", Map(("id", "s1"))), ("offset", 0L),
                ("size", 10L)), Map(extra));
            var ent = Sess(SessionEntity(SessionClient("http://api.test", Map(("hosts", new List<object?> { "cdn.test" }))),
                ref_));
            foreach (var extra in new[]
            {
                Token(("url", "http://user:pw@api.test/upload/s1")),
                Token(("url", "ftp://api.test/upload/s1")),
                Token(("url", "ftp://cdn.test/upload/s1")),
                Token(("url", "javascript:alert(1)")),
                Token(("url", "http://elsewhere.test/upload/s1")),
                Token(("offset", 11L)),
                Token(("sha256", "not a digest")),
            })
            {
                var err = Refused(() => ent.Resume(extra));
                Check("binary_resume_invalid" == err.Code, Text(extra) + ": " + err.Code);
            }
            foreach (var url in new[] { "http://api.test/upload/s1", "https://cdn.test/upload/s1" })
            {
                Check(url.Equals(Sess(ent.Resume(Token(("url", url)))).Token()["url"]), url);
            }
        });

        Add("H39: a session whose Location is a query alone keeps the path of its create", ref_ =>
        {
            var s = new Scripted(ref_) { Location = "?upload_id=s1" };
            var (_, ent) = ScriptedOpen(ref_, s);
            var url = Sess(ent).Token()["url"] as string ?? "";
            Check(url == s.Asked.Split('?')[0] + s.Location, url + ", asked at " + s.Asked);
        });

        Add("H39: Resume() makes the token's URL and record a secret of the client", ref_ =>
        {
            var sdk = SessionClient("http://api.test");
            const string url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9";
            const string id = "CAPID-o9i8u7y6t5";
            Sess(SessionEntity(sdk, ref_)).Resume(Map(("binary$", "session"), ("entity", ref_.Entity),
                ("dialect", ref_.Dialect), ("match", Map(("id", id))), ("offset", 0L), ("url", url)));
            var seen = Text(sdk.GetUtility().Clean(sdk.GetRootCtx(), Map(("url", url), ("id", id))));
            Check(!seen.Contains("CAPSIG") && !seen.Contains(id), seen);
        });

        Add("H39: an append limit below the floor is refused; a limit of zero is none", ref_ =>
        {
            if ("ietf" != ref_.Dialect)
            {
                return;
            }
            foreach (var (limit, patches) in new[] { ("500", 0), ("0", 5) })
            {
                var s = new Scripted(ref_)
                {
                    OnRead = s => new Said(200, Merge(Map(("upload-offset", s.Bytes.Length.ToString()),
                        ("upload-limit", "max-append-size=" + limit)), s.Done(s.Complete)),
                        Map(("id", "s1"), ("size", s.Size), ("offset", s.Bytes.Length))),
                };
                var (_, ent) = ScriptedOpen(ref_, s, Chunked(1000));
                if ("500" == limit)
                {
                    Check(Conflicted(() => Sess(ent).Send(SessionContent(24)), "limit").Message.Contains("500"), "limit");
                }
                else
                {
                    Sess(ent).Send(SessionContent(24));
                }
                Check(patches == s.Patches, "max-append-size=" + limit + ": " + s.Patches + " appends");
            }
        });

        Add("a chunk option of 0 takes the default chunk", ref_ =>
        {
            var s = new Scripted(ref_);
            var (_, ent) = ScriptedOpen(ref_, s, Chunked(0));
            Sess(ent).Send(SessionContent(25));
            Check(1 == s.Patches, s.Patches + " appends");
            Check(s.Bytes.SequenceEqual(SessionContent(25)), "the stored bytes differ");
        });

        Add("a source in a field the operation does not declare binary is refused, unsent", ref_ =>
        {
            var s = new Scripted(ref_);
            var fetch = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)s.Fetch;
            var sdk = SessionClient("http://api.test", null, Map(("system", Map(("fetch", fetch)))));
            var err = Refused(() => SessionEntity(sdk, ref_).Create(Map(("size", 5), ("note", BinarySource.Bytes("x")))));
            Check("binary_source_refused" == err.Code, err.Code);
            Check(0 == s.Size, "the create was sent");
        });

        Add("a source that changes, says more than it has, or is spent is refused", ref_ =>
        {
            var write = Slots().Write.FirstOrDefault();
            if (!ReferenceEquals(ref_, found[0]) || write == null)
            {
                return;
            }
            var calls = new List<int>();
            var sdk = SessionClient("http://api.test", null, Map(("system", Map(("fetch",
                (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)((_, def) =>
                {
                    calls.Add(BodyOf(def.GetValueOrDefault("body")).Length);
                    return Map(("status", 200), ("statusText", "OK"),
                        ("headers", Map(("content-type", "application/json"))),
                        ("json", (Func<object?>)(() => Map())), ("body", "{}"));
                }))))));
            if (Has("stream"))
            {
                var more = BinarySource.Stream(sdk, new List<byte[]> { new byte[4000] }, 3000);
                var err = Refused(() => HandleOf(sdk, write).H.Put(more));
                Check("binary_source_refused" == err.Code, err.Code);
                Check(err.Message.Contains("more than the 3000 bytes"), err.Message);

                calls.Clear();
                var once = BinarySource.Stream(sdk, new List<byte[]> { new byte[100] }, 100);
                HandleOf(sdk, write).H.Put(once);
                Check("binary_source_spent" == Refused(() => HandleOf(sdk, write).H.Put(once)).Code, "spent");
                Check(calls.SequenceEqual(new[] { 100 }), Text(calls));
            }
            if (Has("fs"))
            {
                var file = Path.Combine(Tmpdir(), "grows.bin");
                File.WriteAllBytes(file, Enumerable.Repeat((byte)1, 3000).ToArray());
                var named = BinarySource.Path(sdk, file);
                using (var grow = new FileStream(file, FileMode.Append))
                {
                    grow.Write(Enumerable.Repeat((byte)2, 10).ToArray());
                }
                var err = Refused(() => HandleOf(sdk, write).H.Put(named));
                Check("binary_source_refused" == err.Code, err.Code);
                Check(err.Message.Contains("changed size"), err.Message);
            }
        });

        return out_;
    }

    private static Dictionary<string, object?> Merge(Dictionary<string, object?> a, Dictionary<string, object?> b)
    {
        var out_ = new Dictionary<string, object?>(a);
        foreach (var kv in b)
        {
            out_[kv.Key] = kv.Value;
        }
        return out_;
    }

    [Fact]
    public void TheSessionRulesHold()
    {
        var found = Sessions();
        if (Nothing() || Lacking("session", 0 < found.Count ? null : "this SDK declares no upload session"))
        {
            return;
        }
        using var net = new SessionServer(found);
        var cases = SessionCases(net, found);
        var ran = 0;
        var failures = new List<string>();
        try
        {
            foreach (var ref_ in found)
            {
                foreach (var (name, run) in cases)
                {
                    var named = name.StartsWith("Send() names", StringComparison.Ordinal);
                    if (named == Has(SessionPlugin(ref_)) ||
                        (HeldArguments == name && 0 == SessionArgs(ref_).Count))
                    {
                        continue;
                    }
                    ran++;
                    net.Reset();
                    var label = ref_.Entity + " (" + ref_.Dialect + "): " + name;
                    try
                    {
                        run(ref_);
                        _out.WriteLine("ok " + label);
                    }
                    catch (Exception err)
                    {
                        failures.Add(label + ": " + Unwrapped(err));
                    }
                }
            }
        }
        finally
        {
            Sweep();
        }

        var line = "binary: session ran " + ran + " case(s), " + failures.Count + " failed";
        Console.WriteLine(line);
        _out.WriteLine(line);
        foreach (var failure in failures)
        {
            Console.WriteLine("FAILED " + failure);
            _out.WriteLine("FAILED " + failure);
        }
        Assert.Empty(failures);
    }
}
