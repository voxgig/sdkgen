// A file transfer over raw sockets: an answer that comes before the upload is read, a far
// end that is slow or says nothing, and the limits and the signal that end a transfer.

using System.Collections.Concurrent;
using System.Globalization;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

public partial class BinaryTest
{
    // Answers each connection on a thread of its own.
    private sealed class Raw : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        internal readonly string Base;

        internal Raw(Action<TcpClient> answer)
        {
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Apart(() =>
            {
                while (true)
                {
                    var conn = _listener.AcceptTcpClient();
                    Apart(() =>
                    {
                        using (conn)
                        {
                            answer(conn);
                        }
                    });
                }
            });
        }

        // On a thread of its own: one that waits for a socket holds it, and the pool,
        // which reads the client's answers, is slow to make another.
        internal static void Apart(Action run) => new Thread(() =>
        {
            try
            {
                run();
            }
            catch (Exception err) when (err is IOException or SocketException or InvalidOperationException)
            {
                // The client went first, or the case is over.
            }
        }) { IsBackground = true }.Start();

        public void Dispose() => _listener.Stop();

        // The head of a request, which is one only once its empty line has come.
        internal static string Head(TcpClient conn)
        {
            var head = new StringBuilder();
            while (!head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
            {
                var one = conn.GetStream().ReadByte();
                head.Append(one < 0 ? throw new IOException("the client went first") : (char)one);
            }
            return head.ToString();
        }

        internal static byte[] Body(TcpClient conn, string head)
        {
            var body = new byte[int.Parse(Regex.Match(head, "\r\ncontent-length: *([0-9]+)",
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant).Groups[1].Value, CultureInfo.InvariantCulture)];
            conn.GetStream().ReadExactly(body);
            return body;
        }

        // Reads what comes, and never says a word.
        internal static void Mute(TcpClient conn) => conn.GetStream().CopyTo(Stream.Null);

        internal static void Say(TcpClient conn, string status, string headers, byte[] body) =>
            conn.GetStream().Write(Encoding.ASCII.GetBytes("HTTP/1.1 " + status + "\r\nconnection: close\r\ncontent-length: " +
                body.Length + "\r\ncontent-type: " + headers + "\r\n\r\n").Concat(body).ToArray());
    }

    private static readonly byte[] Little = Encoding.ASCII.GetBytes("{}");

    private static byte[] Packed(byte[] text)
    {
        var packed = new MemoryStream();
        using (var zip = new GZipStream(packed, CompressionMode.Compress, true))
        {
            zip.Write(text);
        }
        return packed.ToArray();
    }

    // A client with these features on. A project can have retry on for every client, which
    // would send a stream again.
    private static ProjectNameSDK Limited(string base_, int connect, int idle, params string[] on)
    {
        var features = on.ToDictionary(name => name, _ => (object?)Map(("active", true)));
        if (Present("retry"))
        {
            features.TryAdd("retry", Map(("active", false)));
        }
        features["binary"] = Map(("active", true), ("connect", connect), ("idle", idle));
        return new ProjectNameSDK(TestRunner.AtPath(Map(("base", base_), ("auth", Map(("active", false))), ("feature", features))));
    }

    // Runs a transfer that is to end by this limit of its own.
    private static void Lapses(string kind, int ms, Action run)
    {
        var said = RefusedAs("timeout", run).Timeout;
        Check(kind.Equals(said?["kind"]) && ms == Convert.ToInt64(said["ms"], CultureInfo.InvariantCulture), Text(said));
    }

    // The ways to hold a file: as bytes, and as a stream that states its size or does not.
    private static List<Func<ProjectNameSDK, object>> Holding(byte[] file, bool unsized)
    {
        var ways = new List<Func<ProjectNameSDK, object>> { _ => file };
        if (Has("stream"))
        {
            ways.Add(sdk => BinarySource.Stream(sdk, new MemoryStream(file), file.Length));
        }
        if (Has("stream") && unsized)
        {
            ways.Add(sdk => BinarySource.Stream(sdk, new MemoryStream(file)));
        }
        return ways;
    }

    // A body without an end, which reads as ended once it is closed.
    private sealed class EndsClosed : MemoryStream
    {
        private readonly ManualResetEventSlim _closed = new();
        private readonly Action _waits;

        internal EndsClosed(byte[] held, Action waits) : base(held)
        {
            _waits = waits;
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = _closed.IsSet ? 0 : base.Read(buffer, offset, count);
            if (0 == n)
            {
                _waits();
                _closed.Wait(20000);
            }
            return n;
        }

        public override int Read(Span<byte> buffer)
        {
            var held = new byte[buffer.Length];
            var n = Read(held, 0, held.Length);
            held.AsSpan(0, n).CopyTo(buffer);
            return n;
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken token) =>
            Task.Run(() => Read(buffer, offset, count), CancellationToken.None);

        protected override void Dispose(bool disposing) => _closed.Set();
    }

    private sealed class Opened : BinarySourceBase
    {
        internal int Count;

        internal Opened() : base("bytes", null, null)
        {
        }

        public override long? Size => 1;

        public override bool Replayable => true;

        public override IEnumerable<byte[]> Open(Context ctx)
        {
            Count++;
            yield return new byte[1];
        }
    }

    private static List<Case> WireCases(List<Slot> reads, List<Slot> writes)
    {
        var out_ = new List<Case>();
        void Add(string name, Action run) => out_.Add(new Case(name, _ => run()));
        var file = Encoding.ASCII.GetBytes("FILE-" + new string('x', 995));

        if (0 < reads.Count)
        {
            var read = reads[0];
            var media = MediaOf(read);

            Add("coded refusal: an error answer keeps its status, compressed or without an end", () =>
            {
                var said = "refused: " + string.Concat(Enumerable.Range(0, 20000).Select(n => Sha("sha-256",
                    BitConverter.GetBytes(n))[^9..^1]));
                var packed = Packed(Encoding.ASCII.GetBytes(said));
                Check(65536 < packed.Length, "packed to " + packed.Length);
                var start = said[..65536];
                foreach (var (kind, text, want) in new[]
                {
                    ("gzip", packed, start), ("gzip", Encoding.ASCII.GetBytes("plain text"), ""),
                    ("identity", Encoding.ASCII.GetBytes(start), start),
                })
                {
                    // What is not coded has no end.
                    using var far = new Raw(conn =>
                    {
                        Raw.Head(conn);
                        conn.GetStream().Write(Encoding.ASCII.GetBytes("HTTP/1.1 503 Unavailable\r\nconnection: close\r\n" +
                            "content-type: text/plain\r\n" + ("gzip" == kind ? "content-encoding: gzip\r\ncontent-length: " +
                                text.Length + "\r\n\r\n" : "\r\n")).Concat(text).ToArray());
                        Raw.Mute(conn);
                    });
                    var sdk = Limited(far.Base, 2000, 2000);
                    var err = RefusedAs("request_status", () => HandleOf(sdk, read).H.Bytes());
                    Check(503 == err.Status, want.Length + ": " + err.Status);

                    var utility = sdk.GetUtility();
                    var ctx = utility.MakeContext(Map(("opname", "load")), sdk.GetRootCtx());
                    ctx.Point = read.Point;
                    var res = utility.Fetcher(ctx, far.Base + "/file", Map(("method", "GET"), ("headers", Map())));
                    var shown = SdkUtility.BoundedText(new Response((Dictionary<string, object?>)res!), 65536);
                    Check(want == shown, want.Length + ": " + shown?.Length);
                }
            });

            Add("a refusal keeps its status and a redirect is followed, whatever becomes of their text", () =>
            {
                static byte[] Says(string status, string headers, byte[] text) => Encoding.ASCII.GetBytes("HTTP/1.1 " +
                    status + "\r\nconnection: close\r\ncontent-type: " + headers + "\r\n\r\n").Concat(text).ToArray();
                static string Coded(byte[] text) =>
                    "application/json\r\ncontent-encoding: gzip\r\ncontent-length: " + text.Length;
                var why = Encoding.ASCII.GetBytes("{\"why\":\"held\"}");
                var packed = Packed(why);
                // What states no length has no end either.
                using var far = new Raw(conn =>
                {
                    var kind = Raw.Head(conn).Split('/')[1];
                    conn.GetStream().Write(kind switch
                    {
                        "open" => Says("403 Forbidden", "application/json", why),
                        "part" => Says("403 Forbidden", "application/json", why[..8]),
                        "cut" => Says("403 Forbidden", "application/json\r\ncontent-length: 99", why),
                        "coded" => Says("403 Forbidden", Coded(packed), packed),
                        "false" => Says("403 Forbidden", Coded(why), why),
                        "moved" => Says("302 Found", "application/json\r\nlocation: /file", why),
                        _ => Says("200 OK", media + "\r\ncontent-length: 4", Encoding.ASCII.GetBytes("FILE")),
                    });
                    if ("cut" == kind)
                    {
                        conn.Client.Shutdown(SocketShutdown.Send);
                    }
                    Raw.Mute(conn);
                });
                void Refuses(string kind, string body, ProjectNameSDK sdk, Dictionary<string, object?>? ctrl = null)
                {
                    var err = RefusedAs("request_status", () => HandleOf(sdk, read).H.Bytes(null, ctrl));
                    var said = Text((err.ResultVal as Dictionary<string, object?>)?.GetValueOrDefault("body"));
                    Check(403 == err.Status && body == said, kind + ": " + err.Status + " " + said);
                }
                var held = Encoding.ASCII.GetString(why);
                foreach (var (kind, body) in new[]
                {
                    ("open", held), ("cut", held), ("coded", held), ("part", "null"), ("false", "null"),
                })
                {
                    Refuses(kind, body, Limited(far.Base + "/" + kind, 1000, 1000));
                }
                var broken = new Script((_, _, _) =>
                    Answer(403, new() { ["content-type"] = "application/json" }, new Failing(why)));
                Refuses("a supplied fetch", held, Via(broken));

                // The caller gives up once the status has come.
                using var signal = new CancellationTokenSource();
                Refuses("given up", "null", FarSite.Hooked(Limited(far.Base + "/open", 20000, 20000), (stage, _) =>
                {
                    if ("PreResponse" == stage)
                    {
                        signal.Cancel();
                    }
                }), Map(("signal", signal.Token)));

                var began = System.Diagnostics.Stopwatch.StartNew();
                var file_ = HandleOf(Limited(far.Base + "/moved", 20000, 20000), read).H.Bytes();
                Check("FILE" == Encoding.ASCII.GetString(file_), "the redirect");
                Check(began.ElapsedMilliseconds < 10000, "followed after " + began.ElapsedMilliseconds + " ms");
            });

            Add("a file that is not ready is asked for again by the same request, and no cache keeps that answer", () =>
            {
                foreach (var on in new[] { Map(), Map(("cache", Map(("active", true)))) }.Where(on => on.Keys.All(Present)))
                {
                    var asked = new List<string>();
                    var s = new Script((url, def, n) =>
                    {
                        asked.Add(url + " " + def["method"] + " " + Text(def["headers"]));
                        return 2 < n ? Answer(200, Typed(media), file)
                            : JsonAnswer(202, "{}", new Dictionary<string, string> { ["retry-after"] = "0" });
                    });
                    Check(HandleOf(Via(s, null, on), read).H.Bytes().SequenceEqual(file), "the file");
                    Check(3 == asked.Count && 1 == asked.Distinct().Count(), string.Join("\n", asked));
                }
            });

            Add("a file that comes coded, as the client allows, is given decoded", () =>
            {
                using var far = new Raw(conn =>
                {
                    Raw.Head(conn);
                    Raw.Say(conn, "200 OK", media + "\r\ncontent-encoding: gzip", Packed(file));
                });
                Check(HandleOf(Live(far.Base, Map(("identity", false))), read).H.Bytes().SequenceEqual(file), "the file");
            });

            Add("a body that ends because its call is given up on is no whole file", () =>
            {
                using var signal = new CancellationTokenSource();
                var s = new Script((_, _, _) => Answer(200, Typed(media), new EndsClosed(file, signal.Cancel)));
                var (_, h) = HandleOf(Via(s), read);
                RefusedAs("request_aborted", () => h.Bytes(null, Map(("signal", signal.Token))));
            });
        }

        Add("a byte that goes after the answer begins no limit", () =>
        {
            var sdk = Limited("http://api.test", 20000, 100);
            var ctx = sdk.GetUtility().MakeContext(Map(("opname", "create")), sdk.GetRootCtx());
            Stream? sent = null;
            var def = Map(("method", "PUT"), ("headers", Map()), ("body", new MemoryStream(new byte[9])));
            var res = SdkUtility.TimedTransfer(ctx, def, (_, timed) =>
            {
                sent = (Stream)timed["body"]!;
                return Map(("status", 200), ("body", new MemoryStream(file)));
            });
            Check(0 == sent!.ReadByte(), "the byte");
            Thread.Sleep(400);
            var got = new MemoryStream();
            ((Stream)((Dictionary<string, object?>)res!)["body"]!).CopyTo(got);
            Check(got.ToArray().SequenceEqual(file), "the answer's body");
        });

        Add("a body whose request has ended opens its source no more", () =>
        {
            var source = new Opened();
            var plan = new BodyPlan(new List<object> { source }, null);
            var body = plan.Open(new Context(Map(), null));
            plan.Release();
            try
            {
                body.ReadByte();
                throw new Failed("it was read");
            }
            catch (IOException)
            {
                Check(0 == source.Count, "opened " + source.Count + " time(s)");
            }
        });

        // Takes a file of any size at its own endpoint, by no link.
        if (writes.FirstOrDefault(write => !LinkSupport.Linked(write)) is not { } own)
        {
            return out_;
        }

        Add("an upload answered before it was read whole ends with that answer", () =>
        {
            // More than the sockets take at once.
            var large = new byte[1 << 24];
            using var early = new Raw(conn =>
            {
                var done = Raw.Head(conn).Contains(" /done/", StringComparison.Ordinal);
                Raw.Say(conn, done ? "200 OK" : "413 Content Too Large", "application/json", Little);
                conn.Client.Shutdown(SocketShutdown.Send);
                Thread.Sleep(300);
            });
            foreach (var (path, status) in new[] { ("", 413), ("/done", 200) })
            {
                foreach (var way in Holding(large, true))
                {
                    var sdk = Limited(early.Base + path, 10000, 10000);
                    var got = 200;
                    try
                    {
                        HandleOf(sdk, own).H.Put(way(sdk));
                    }
                    catch (ProjectNameError err)
                    {
                        got = err.Status;
                    }
                    // Elsewhere than on Linux a reset can take the answer with it before it is read.
                    Check(status == got || (-1 == got && !OperatingSystem.IsLinux()), status + " came as " + got);
                }
            }
        });

        Add("an upload that is never answered fails at once, as its connection did", () =>
        {
            using var gone = new Raw(conn => Raw.Head(conn));
            foreach (var way in Holding(new byte[1 << 24], true))
            {
                var sdk = Limited(gone.Base, 20000, 20000);
                var began = System.Diagnostics.Stopwatch.StartNew();
                var err = Refused(() => HandleOf(sdk, own).H.Put(way(sdk)));
                Check(-1 == err.Status && "timeout" != err.Code && began.ElapsedMilliseconds < 10000,
                    err.Status + " after " + began.ElapsedMilliseconds + " ms: " + err.Message);
            }
        });

        Add("an upload from memory runs on past the connect limit while it moves", () =>
        {
            var content = Enumerable.Range(0, 200000).Select(n => (byte)(n * 31)).ToArray();
            var sent = new ConcurrentQueue<string>();
            using var slow = new Raw(conn =>
            {
                var head = Raw.Head(conn);
                var body = Raw.Body(conn, head);
                if (head.Contains(" /never/", StringComparison.Ordinal))
                {
                    Raw.Mute(conn);
                    return;
                }
                sent.Enqueue(Sha("sha-256", body));
                Thread.Sleep(2000);
                Raw.Say(conn, "200 OK", "application/json", Little);
            });
            HandleOf(Limited(slow.Base, 1000, 20000), own).H.Put(content);
            Check(sent.SequenceEqual(new[] { Sha("sha-256", content) }), string.Join(" ", sent));
            Lapses("idle", 300, () => HandleOf(Limited(slow.Base + "/never", 20000, 300), own).H.Put(content));
        });

        Add("an upload from memory ends with its caller's signal", () =>
        {
            var large = new byte[1 << 24];
            using var signal = new CancellationTokenSource();
            var took = new TaskCompletionSource<long>();
            // Reads bit by bit, and has the call given up on by the first of them.
            using var slow = new Raw(conn =>
            {
                var buf = new byte[1 << 16];
                long all = 0;
                try
                {
                    for (int n; 0 < (n = conn.GetStream().Read(buf)); Thread.Sleep(10))
                    {
                        all += n;
                        signal.Cancel();
                    }
                }
                finally
                {
                    took.TrySetResult(all);
                }
            });
            RefusedAs("request_aborted", () =>
                HandleOf(Limited(slow.Base, 20000, 20000), own).H.Put(large, null, Map(("signal", signal.Token))));
            Check(took.Task.Wait(20000) && took.Task.Result < large.Length, took.Task.Status + " bytes arrived");
        });

        Add("a connection that is never made ends at the connect limit", () =>
        {
            using var mute = new Raw(Raw.Mute);
            var dead = mute.Base.Replace("http:", "https:", StringComparison.Ordinal);
            foreach (var on in new[] { Array.Empty<string>(), new[] { "timeout" }, new[] { "retry", "timeout" } }
                .Where(on => on.All(Present)))
            {
                var sdk = Limited(dead, 300, 20000, on);
                foreach (var way in Holding(file, false))
                {
                    Lapses("connect", 300, () => HandleOf(sdk, own).H.Put(way(sdk)));
                }
            }
        });

        Add("a supplied fetch has the time that an upload from memory may take", () =>
        {
            var late = new Script((_, _, _) =>
            {
                Thread.Sleep(400);
                return JsonAnswer(200, "{\"id\":\"p1\"}");
            });
            foreach (var idle in new[] { 20000, 0 })
            {
                HandleOf(Via(late, Map(("connect", 100), ("idle", idle))), own).H.Put(file);
            }
            using var over = new ManualResetEventSlim();
            var never = new Script((_, _, _) =>
            {
                over.Wait(20000);
                return JsonAnswer(200, "{}");
            });
            Lapses("idle", 200, () => HandleOf(Via(never, Map(("connect", 100), ("idle", 200))), own).H.Put(file));
            if (0 < reads.Count)
            {
                Lapses("connect", 100, () => HandleOf(Via(never, Map(("connect", 100), ("idle", 20000))), reads[0]).H.Bytes());
            }
            over.Set();
        });

        Add("a call that a limit ends lets its connection go, with a signal or without", () =>
        {
            using var given = new CancellationTokenSource();
            foreach (var ctrl in new[] { null, Map(("signal", given.Token)) })
            {
                using var gone = new ManualResetEventSlim();
                using var mute = new Raw(conn =>
                {
                    try
                    {
                        Raw.Mute(conn);
                    }
                    finally
                    {
                        gone.Set();
                    }
                });
                Lapses("idle", 300, () => HandleOf(Limited(mute.Base, 300, 300), own).H.Put(file, null, ctrl));
                Check(gone.Wait(20000), "its connection is held" + (ctrl == null ? "" : ", with a signal"));
            }
        });
        return out_;
    }
}
