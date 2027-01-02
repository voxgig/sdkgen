// What a server, the path or a caller's callback may do to a transfer, each
// case on a scripted system.fetch unless it names a listener.

using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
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
    private sealed record Call(string Url, Dictionary<string, object?> Def, int Size);

    private sealed class Script
    {
        private readonly Func<string, Dictionary<string, object?>, int, Dictionary<string, object?>> _reply;
        public readonly List<Call> Calls = new();
        public bool Drain;

        public Script(Func<string, Dictionary<string, object?>, int, Dictionary<string, object?>> reply)
        {
            _reply = reply;
        }

        public Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> def)
        {
            var size = 0;
            if (Drain)
            {
                size = def.GetValueOrDefault("body") switch
                {
                    Stream body => Drained(body),
                    byte[] bytes => bytes.Length,
                    string text => Encoding.UTF8.GetByteCount(text),
                    _ => 0,
                };
            }
            int n;
            lock (Calls)
            {
                Calls.Add(new Call(url, def, size));
                n = Calls.Count;
            }
            return _reply(url, def, n);
        }

        private static int Drained(Stream body)
        {
            var all = new MemoryStream();
            body.CopyTo(all);
            return (int)all.Length;
        }

        public int Count
        {
            get
            {
                lock (Calls)
                {
                    return Calls.Count;
                }
            }
        }
    }

    private static Dictionary<string, object?> Answer(int status, Dictionary<string, string>? headers, object? body)
    {
        var hm = new Dictionary<string, object?>();
        foreach (var kv in headers ?? new Dictionary<string, string>())
        {
            hm[kv.Key.ToLowerInvariant()] = kv.Value;
        }
        var res = new Dictionary<string, object?> { ["status"] = status, ["statusText"] = "S" + status, ["headers"] = hm };
        if (204 == status || 304 == status || body == null)
        {
            return res;
        }
        res["stream"] = body switch
        {
            byte[] bytes => new MemoryStream(bytes),
            string text => new MemoryStream(Encoding.UTF8.GetBytes(text)),
            _ => body,
        };
        return res;
    }

    private static Dictionary<string, object?> JsonAnswer(int status, string text, Dictionary<string, string>? headers = null)
    {
        var hm = new Dictionary<string, object?> { ["content-type"] = "application/json" };
        foreach (var kv in headers ?? new Dictionary<string, string>())
        {
            hm[kv.Key] = kv.Value;
        }
        return new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = "S" + status,
            ["headers"] = hm,
            ["json"] = (Func<object?>)(() => Map(("id", "p1"))),
            ["body"] = text,
        };
    }

    private static string MediaOf(Slot slot) =>
        (slot.Point.GetValueOrDefault("response") as Dictionary<string, object?>)?.GetValueOrDefault("media")
            as string ?? "application/octet-stream";

    private static Dictionary<string, string> Typed(string media, params (string, string)[] extra)
    {
        var out_ = new Dictionary<string, string> { ["content-type"] = media };
        foreach (var (k, v) in extra)
        {
            out_[k] = v;
        }
        return out_;
    }

    private static ProjectNameSDK Via(Script s, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? features = null, Dictionary<string, object?>? sdkopts = null)
    {
        var binary = new Dictionary<string, object?> { ["active"] = true };
        foreach (var kv in opts ?? new Dictionary<string, object?>())
        {
            binary[kv.Key] = kv.Value;
        }
        var feature = new Dictionary<string, object?> { ["binary"] = binary };
        foreach (var kv in features ?? new Dictionary<string, object?>())
        {
            feature[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(Merge(new Dictionary<string, object?>
        {
            ["base"] = "http://api.test",
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["feature"] = feature,
            ["system"] = Map(("fetch", (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)s.Fetch)),
        }, sdkopts ?? Map())));
    }

    // A body that counts what its reader pulled, and whether it was closed.
    private sealed class Counted : Stream
    {
        private readonly int _chunks;
        private readonly int _size;
        private int _pulls;
        private bool _closed;
        private int _closes;

        public Counted(int chunks, int size)
        {
            _chunks = chunks;
            _size = size;
        }

        public (int Pulls, bool Closed) Seen()
        {
            lock (this)
            {
                return (_pulls, _closed);
            }
        }

        public int Closes
        {
            get
            {
                lock (this)
                {
                    return _closes;
                }
            }
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            lock (this)
            {
                if (_closed)
                {
                    throw new ObjectDisposedException("counted");
                }
                _pulls++;
                if (_chunks < _pulls)
                {
                    return 0;
                }
                var n = Math.Min(_size, count);
                Array.Fill(buffer, (byte)_pulls, offset, n);
                return n;
            }
        }

        protected override void Dispose(bool disposing)
        {
            lock (this)
            {
                _closed = true;
                _closes++;
            }
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // A body that gives head, then fails with a platform error naming a path;
    // or, stalling, waits until it is closed.
    private sealed class Failing : Stream
    {
        private readonly byte[] _head;
        private readonly bool _stall;
        private readonly ManualResetEventSlim _closed = new();
        private bool _given;

        public Failing(byte[] head, bool stall = false)
        {
            _head = head;
            _stall = stall;
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (!_given)
            {
                _given = true;
                var n = Math.Min(count, _head.Length);
                Array.Copy(_head, 0, buffer, offset, n);
                return n;
            }
            if (_stall)
            {
                _closed.Wait(TimeSpan.FromSeconds(20));
                throw new ObjectDisposedException("stalled");
            }
            throw new IOException("read /local/x: connection reset by peer");
        }

        protected override void Dispose(bool disposing)
        {
            _closed.Set();
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // A body read from a script, one piece at a time, that counts each time it
    // is disposed; the script ends it with null.
    private sealed class Held : Stream
    {
        private readonly Func<int, byte[]?> _script;
        private byte[]? _piece = Array.Empty<byte>();
        private int _n;
        private int _at;
        private int _released;

        public Held(Func<int, byte[]?> script)
        {
            _script = script;
        }

        public int Released => Volatile.Read(ref _released);

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (_piece == null)
            {
                return 0;
            }
            if (_at == _piece.Length)
            {
                _piece = _script(++_n);
                _at = 0;
                if (_piece == null)
                {
                    return 0;
                }
            }
            var k = Math.Min(count, _piece.Length - _at);
            Array.Copy(_piece, _at, buffer, offset, k);
            _at += k;
            return k;
        }

        protected override void Dispose(bool disposing)
        {
            Interlocked.Increment(ref _released);
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // A caller's stream that yields forever and records being closed.
    private sealed class Endless : Stream
    {
        private int _produced;
        private bool _closed;

        public (int Produced, bool Closed) Seen()
        {
            lock (this)
            {
                return (_produced, _closed);
            }
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            lock (this)
            {
                if (_closed)
                {
                    throw new ObjectDisposedException("endless");
                }
                _produced++;
                return Math.Min(1024, count);
            }
        }

        protected override void Dispose(bool disposing)
        {
            lock (this)
            {
                _closed = true;
            }
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // An error's whole text: its message, its record and its string form.
    private static string ErrText(ProjectNameError err) =>
        err.Message + JsonSerializer.Serialize(err.ToRecord()) + err;

    // Hands a call a stream that gives nothing and never ends, and a signal set after 30 ms.
    private static void EndsAtOnce(Action<IEnumerable<byte[]>, Dictionary<string, object?>> run)
    {
        var never = new ManualResetEventSlim();
        IEnumerable<byte[]> Stalled()
        {
            never.Wait(30_000);
            yield break;
        }
        using var cts = new CancellationTokenSource(30);
        var began = System.Diagnostics.Stopwatch.StartNew();
        RefusedAs("request_aborted", () => run(Stalled(), Map(("signal", cts.Token))));
        never.Set();
        Check(began.ElapsedMilliseconds < 5000, "the call waited for its stream");
    }

    private static ProjectNameError RefusedAs(string code, Action what)
    {
        var err = Refused(what);
        Check(code == err.Code, "expected " + code + ", got " + err.Code + ": " + err.Message);
        return err;
    }

    private static Dictionary<string, object?>? DigestOf(IBinaryHandle h) =>
        h.Info()?.GetValueOrDefault("digest") as Dictionary<string, object?>;

    // A supplied fetch that answers when the transfer timer cancels its signal,
    // or 150 ms on, deaf to it.
    private static void Hold(Dictionary<string, object?> def, bool woken)
    {
        if (woken && def.GetValueOrDefault("signal") is CancellationToken signal)
        {
            signal.WaitHandle.WaitOne(5000);
            return;
        }
        Thread.Sleep(150);
    }

    private static void Settle(Func<bool> until)
    {
        for (var i = 0; i < 400 && !until(); i++)
        {
            Thread.Sleep(5);
        }
    }

    // Whether the fs plugin reads a file's type and identity here: never on
    // Windows, nor where the runtime's status layout fails its own check.
    private static bool Identity() => Plugins.OfType<IBinaryFsPlugin>().Any(p => p.FileIdentity);

    private static bool Links() => Plugins.OfType<IBinaryFsPlugin>().Any(p => p.FileLinks);

    // A second name for a file, where the platform makes one; .NET has no call
    // for it.
    private static bool HardLink(string path, string link)
    {
        if (OperatingSystem.IsWindows())
        {
            return false;
        }
        try
        {
            using var made = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ln")
            {
                ArgumentList = { path, link },
                UseShellExecute = false,
            });
            made?.WaitForExit();
            return 0 == made?.ExitCode && File.Exists(link);
        }
        catch (Exception)
        {
            return false;
        }
    }

    // A FIFO where the platform itself makes one; Windows has none, and an
    // emulated mkfifo there leaves a plain file.
    private static bool Mkfifo(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            return false;
        }
        try
        {
            using var made = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("mkfifo", path)
            {
                UseShellExecute = false,
            });
            made?.WaitForExit();
            return 0 == made?.ExitCode && File.Exists(path) && 0 == new FileInfo(path).Length;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private static bool Holds(string dir, string name)
    {
        try
        {
            var probe = Path.Combine(dir, name);
            File.WriteAllBytes(probe, Array.Empty<byte>());
            File.Delete(probe);
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private static Dictionary<string, object?> Progress(Action<Dictionary<string, object?>> each) =>
        Map(("progress", each));

    private static void Throws(Dictionary<string, object?> _) => throw new InvalidOperationException("CALLER-CALLBACK");

    private static bool Present(string feature)
    {
        // An unknown name makes the base feature, never an error.
        try
        {
            return feature == SdkConfig.MakeFeature(feature).Name;
        }
        catch (Exception)
        {
            return false;
        }
    }

    // The operation a write slot runs, with a source as its whole body.
    private static Dictionary<string, object?> RunOp(ProjectNameSDK sdk, Slot slot, Dictionary<string, object?> args)
    {
        var ent = (ProjectNameEntityBase)slot.Accessor.Invoke(sdk, new object?[] { null })!;
        var all = new Dictionary<string, object?>(Params(slot.Point));
        foreach (var kv in args)
        {
            all[kv.Key] = kv.Value;
        }
        if (ActionOf(slot.Point) is { } action)
        {
            all["$action"] = action;
        }
        switch (slot.Op)
        {
            case "create":
                ent.Create(all);
                break;
            case "patch":
                ent.Patch(all);
                break;
            default:
                ent.Update(all);
                break;
        }
        return all;
    }

    private static string MethodOf(Slot slot) =>
        (slot.Point.GetValueOrDefault("method") as string ?? "").ToUpperInvariant();

    private static List<Case> HardeningCases(List<Slot> reads, List<Slot> writes, List<Slot> multiparts)
    {
        var out_ = new List<Case>();
        void Add(string name, Action run) => out_.Add(new Case(name, _ => run()));
        var file = Encoding.ASCII.GetBytes("FILE-" + new string('x', 995));

        if (0 < reads.Count)
        {
            var read = reads[0];
            var media = MediaOf(read);
            Dictionary<string, string> T(params (string, string)[] extra) => Typed(media, extra);

            Add("H1: a 204, a 300 and a redirect past the hop limit are their status errors", () =>
            {
                foreach (var status in new[] { 204, 300 })
                {
                    var s = new Script((_, _, _) => Answer(status, T(), "CHOICES"));
                    var (_, h) = HandleOf(Via(s), read);
                    Check(status == RefusedAs("request_status", () => h.Bytes()).Status, "status " + status);
                }
                var loop = new Script((u, _, _) => Answer(302, T(("location", u)), "NOT-THE-FILE"));
                var (_, hl) = HandleOf(Via(loop), read);
                var err = RefusedAs("request_status", () => hl.Bytes());
                Check(302 == err.Status && 6 == loop.Count, "status " + err.Status + " after " + loop.Count);
            });

            Add("H2: a Content-Range other than the range asked, or unparsable, is refused", () =>
            {
                foreach (var (range, header) in new (Dictionary<string, object?>, string)[]
                {
                    (Map(("last", 10)), "bytes 0-9/*"),
                    (Map(("start", 0), ("length", 10)), "bytes 0-9/5"),
                    (Map(("start", 5), ("length", 3)), "bytes 7-5/*"),
                    (Map(("start", 0), ("length", 10)), "bytes 0-9/99999999999999999999"),
                    (Map(("start", 0), ("length", 10)), "bytes 99999999999999999999-9/10"),
                    (Map(("start", 0), ("length", 10)), "bytes +0-9/10"),
                    (Map(("start", 0), ("length", 10)), "bytes 0x0-9/10"),
                    (Map(("start", 0), ("length", 10)), "Bytes 0-9/10"),
                })
                {
                    var s = new Script((_, _, _) => Answer(206, T(("content-range", header), ("content-length", "10")),
                        file[..10]));
                    var (_, h) = HandleOf(Via(s), read);
                    RefusedAs("binary_truncated", () => h.Bytes(Map(("range", range))));
                }
                var ok = new Script((_, _, _) => Answer(206, T(("content-range", "bytes 0-9/1000"),
                    ("content-length", "10")), file[..10]));
                var (_, hk) = HandleOf(Via(ok), read);
                Check(hk.Bytes(Map(("range", Map(("start", 0), ("length", 10))))).SequenceEqual(file[..10]), "the range");
            });

            Add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", () =>
            {
                var hex = new Script((_, _, _) => Answer(200, T(("content-length", "0x10")), file));
                var (_, h) = HandleOf(Via(hex), read);
                Check(file.Length == h.Bytes().Length, "hex");
                foreach (var length in new[] { "99999999999999999999", "9007199254740993" })
                {
                    var big = new Script((_, _, _) => Answer(200, T(("content-length", length)), file));
                    var (_, hb) = HandleOf(Via(big), read);
                    var err = RefusedAs("binary_too_large", () => hb.Bytes());
                    Check(err.Message.Contains("does not fit a safe integer"), err.Message);
                }
            });

            Add("H4: a body that ends before its declared length is binary_truncated, its cause unseen", () =>
            {
                var s = new Script((_, _, _) => Answer(200, T(("content-length", "10")), new Failing(new byte[5])));
                var (_, h) = HandleOf(Via(s), read);
                var err = RefusedAs("binary_truncated", () => h.Bytes());
                Check(!ErrText(err).Contains("/local/x"), ErrText(err));
            });

            Add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", () =>
            {
                if (Has("stream"))
                {
                    foreach (var bad in new object[] { -1, -1.0, 1.5, double.NaN, double.PositiveInfinity })
                    {
                        var s = new Script((_, _, _) => Answer(200, T(), file));
                        var (_, h) = HandleOf(Via(s, Map(("size", Map(("max", bad))))), read);
                        using var all = new MemoryStream();
                        h.Stream().CopyTo(all);
                        Check(file.Length == all.Length, "size.max " + bad);
                    }
                }
                foreach (var bad in new object[] { -1, 1.5, long.MaxValue })
                {
                    var s = new Script((_, _, _) => Answer(200, T(), file));
                    var (_, h) = HandleOf(Via(s, Map(("idle", bad), ("connect", bad))), read);
                    Check(file.Length == h.Bytes().Length, "idle " + bad);
                }
                foreach (var range in new[]
                {
                    Map(("start", 9007199254740991L), ("length", 2)),
                    Map(("start", 10), ("length", long.MaxValue)),
                    Map(("last", 9007199254740992L)),
                })
                {
                    var none = new Script((_, _, _) => Answer(200, T(), file));
                    var (_, hn) = HandleOf(Via(none), read);
                    RefusedAs("binary_range_invalid", () => hn.Bytes(Map(("range", range))));
                    Check(0 == none.Count, "a request was sent");
                }
            });

            Add("H6: a digest that does not parse fails closed; of two, the last counts", () =>
            {
                var bad = new Script((_, _, _) => Answer(200, T(("repr-digest", "sha-256=:not base64!:")), file));
                var (_, h) = HandleOf(Via(bad), read);
                var err = RefusedAs("binary_digest_mismatch", () => h.Bytes());
                Check(err.Message.Contains("sha-256 digest is not a base64 value"), err.Message);
                var twice = new Script((_, _, _) => Answer(200, T(("repr-digest", Sha("sha-256", Encoding.UTF8.GetBytes("x")) +
                    ", " + Sha("sha-256", file))), file));
                var (_, h2) = HandleOf(Via(twice), read);
                Check(h2.Bytes().SequenceEqual(file), "the bytes");
                Check(Equals(Has("digest"), DigestOf(h2)?["verified"]), Text(h2.Info()));
            });

            Add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled", () =>
            {
                var body = new Counted(1024, 1024);
                var s = new Script((_, _, _) => Answer(500, new Dictionary<string, string>
                {
                    ["content-type"] = "application/json",
                }, body));
                var (_, h) = HandleOf(Via(s), read);
                Check(500 == Refused(() => h.Bytes()).Status, "status");
                Settle(() => body.Seen().Closed);
                var (pulls, closed) = body.Seen();
                Check(pulls <= 64 + 3 && closed, "pulled " + pulls + " chunks, closed " + closed);
            });

            Add("H13: the explain record never holds the transfer record", () =>
            {
                var canary = Encoding.ASCII.GetBytes("H13-CANARY-" + new string('z', 40));
                var s = new Script((_, _, _) => Answer(200, T(), canary));
                var (_, h) = HandleOf(Via(s), read);
                var explain = new Dictionary<string, object?>();
                h.Bytes(null, Map(("explain", explain)));
                var fetchdef = explain.GetValueOrDefault("fetchdef") as Dictionary<string, object?>;
                Check(fetchdef != null, "no explain record: " + string.Join(",", explain.Keys));
                Check(!fetchdef!.ContainsKey("transfer") && !fetchdef.ContainsKey("reopen"), "the transfer is shown");
                Check(!JsonSerializer.Serialize(explain).Contains("H13-CANARY"), "the content reached the record");
            });

            Add("H16: a refused or abandoned download releases its body", () =>
            {
                var wrong = new Counted(10, 100);
                var s = new Script((_, _, _) => Answer(200, new Dictionary<string, string>
                {
                    ["content-type"] = "text/html",
                }, wrong));
                var (_, h) = HandleOf(Via(s), read);
                RefusedAs("binary_type_unexpected", () => h.Bytes());
                Check(wrong.Seen().Closed, "the refused body was not closed");
                if (Has("stream"))
                {
                    var left = new Counted(10, 100);
                    var s2 = new Script((_, _, _) => Answer(200, T(), left));
                    var (_, h2) = HandleOf(Via(s2), read);
                    var reader = h2.Stream();
                    reader.Read(new byte[10], 0, 10);
                    reader.Dispose();
                    Check(left.Seen().Closed, "an abandoned Stream() did not close its body");
                }
            });

            Add("H47: an answer that comes once the transfer timer has lapsed is let go", () =>
            {
                var shapes = new Dictionary<string, int>();
                foreach (var shape in new[] { "after the lapse", "at the lapse" })
                {
                    var body = new Counted(10, 100);
                    var s = new Script((_, d, _) =>
                    {
                        Hold(d, "at the lapse" == shape);
                        return Answer(200, T(), body);
                    });
                    // A project may start retry for every client: one body serves one attempt.
                    var (_, h) = HandleOf(Via(s, Map(("connect", 20)), Map(("retry", Map(("active", false))))), read);
                    RefusedAs("timeout", () => h.Bytes());
                    Settle(() => 0 < body.Closes);
                    shapes[shape] = body.Closes;
                }
                Check(1 == shapes["after the lapse"] && 1 == shapes["at the lapse"],
                    "the answers were let go " + string.Join(", ", shapes.Select(kv => kv.Key + ": " + kv.Value)) +
                    " time(s)");
            });

            if (Has("stream"))
            {
                Add("H42: a stream() that was never read is let go by cancel()", () =>
                {
                    foreach (var times in new[] { 1, 2 })
                    {
                        var body = new Counted(64, 1024);
                        var s = new Script((_, _, _) => Answer(200, T(), body));
                        var (_, h) = HandleOf(Via(s), read);
                        var reader = h.Stream();
                        for (var i = 0; i < times; i++)
                        {
                            reader.Dispose();
                        }
                        var (pulls, closed) = body.Seen();
                        Check(closed && 0 == pulls, times + ": closed " + closed + " after " + pulls + " pulls");
                    }
                });

                Add("H19: a slow reader holds the download back", () =>
                {
                    var body = new Counted(64, 1024);
                    var s = new Script((_, _, _) => Answer(200, T(), body));
                    var (_, h) = HandleOf(Via(s), read);
                    using var reader = h.Stream();
                    var buf = new byte[1024];
                    for (var taken = 0; taken < 3; taken++)
                    {
                        reader.Read(buf, 0, buf.Length);
                        Thread.Sleep(1);
                    }
                    Check(body.Seen().Pulls <= 3 + 3, "pulled " + body.Seen().Pulls + " for 3 read");
                });
            }

            Add("H20: a supplied fetch is asked not to follow, and its own redirect is refused", () =>
            {
                var hop = new Script((_, _, _) => Answer(302, T(("location", "http://elsewhere.test/f")), ""));
                var (_, h) = HandleOf(Via(hop), read);
                RefusedAs("binary_redirect_refused", () => h.Bytes());
                Check("manual".Equals(hop.Calls[0].Def.GetValueOrDefault("redirect")),
                    "asked " + hop.Calls[0].Def.GetValueOrDefault("redirect"));
                var followed = new Script((_, _, _) =>
                {
                    var res = Answer(200, T(), file);
                    res["redirected"] = true;
                    res["url"] = "http://elsewhere.test/f";
                    return res;
                });
                var (_, h2) = HandleOf(Via(followed), read);
                RefusedAs("binary_redirect_refused", () => h2.Bytes());
                var moved = new Script((_, _, _) =>
                {
                    var res = Answer(200, T(), file);
                    res["url"] = "http://elsewhere.test/f";
                    return res;
                });
                var (_, h3) = HandleOf(Via(moved), read);
                RefusedAs("binary_redirect_refused", () => h3.Bytes());
            });

            Add("H22: a progress callback that throws never changes a read", () =>
            {
                var s = new Script((_, _, _) => Answer(200, T(), file));
                var (_, h) = HandleOf(Via(s), read);
                Check(h.Bytes(null, Progress(Throws)).SequenceEqual(file) && 1 == s.Count, "the read changed");
                if (Has("stream"))
                {
                    var s2 = new Script((_, _, _) => Answer(200, T(), file));
                    var (_, h2) = HandleOf(Via(s2), read);
                    using var all = new MemoryStream();
                    h2.Stream(null, Progress(Throws)).CopyTo(all);
                    Check(all.ToArray().SequenceEqual(file), "the stream changed");
                }
            });

            Add("H29: a coded answer is never digest-verified; identity listed twice is identity", () =>
            {
                var zipped = new MemoryStream();
                using (var gz = new GZipStream(zipped, CompressionLevel.Fastest, true))
                {
                    gz.Write(file);
                }
                var coded = T(("content-encoding", "gzip"), ("content-digest", Sha("sha-256", zipped.ToArray())),
                    ("repr-digest", Sha("sha-256", zipped.ToArray())));
                var s = new Script((_, _, _) => Answer(200, coded, file));
                var (_, h) = HandleOf(Via(s, Map(("identity", false))), read);
                Check(h.Bytes().SequenceEqual(file), "the bytes");
                var digest = DigestOf(h);
                Check(digest != null && 3 == digest.Count && "sha-256".Equals(digest["algorithm"]) &&
                    Equals(false, digest["verified"]) && "coded".Equals(digest["reason"]), Text(digest));
                var required = new Script((_, _, _) => Answer(200, coded, file));
                var (_, hr) = HandleOf(Via(required, Map(("identity", false), ("digest", Map(("required", true))))), read);
                RefusedAs("binary_digest_required", () => hr.Bytes());
                foreach (var listed in new[] { "identity, identity", " IDENTITY ,identity" })
                {
                    var one = new Script((_, _, _) => Answer(200, T(("content-encoding", listed),
                        ("repr-digest", Sha("sha-256", file))), file));
                    var (_, ho) = HandleOf(Via(one), read);
                    Check(ho.Bytes().SequenceEqual(file), listed);
                    Check(Equals(Has("digest"), DigestOf(ho)?["verified"]), listed + " " + Text(ho.Info()));
                }
            });

            Add("A11: a digest name is never a key of a plain table", () =>
            {
                var s = new Script((_, _, _) => Answer(200, T(("repr-digest", "__proto__=:AAAA:, constructor=x, " +
                    Sha("sha-256", file))), file));
                var (_, h) = HandleOf(Via(s), read);
                h.Bytes();
                Check(Equals(Has("digest"), DigestOf(h)?["verified"]), Text(h.Info()));
            });

            // Only an entity with named slots takes a slot name.
            var named = reads.FirstOrDefault(r => "" != r.Name);
            if (named != null)
            {
                Add("A11: an unknown slot is refused by Info(), never answered empty", () =>
                {
                    foreach (var name in new[] { "toString", "__proto__", "nope" })
                    {
                        var (_, h) = HandleOf(Via(new Script((_, _, _) => Answer(200, T(), file))),
                            named with { Name = name });
                        RefusedAs("binary_slot_unknown", () => h.Info());
                    }
                });
            }

            Add("A11: an unread body is closed, a 304 and a refusal alike", () =>
            {
                foreach (var status in new[] { 304, 200 })
                {
                    var body = new Counted(1, 10);
                    var s = new Script((_, _, _) =>
                    {
                        var res = Answer(200, new Dictionary<string, string>
                        {
                            ["content-type"] = 304 == status ? media : "text/html",
                        }, null);
                        res["status"] = status;
                        res["stream"] = body;
                        return res;
                    });
                    var (_, h) = HandleOf(Via(s), read);
                    Refused(() => h.Bytes());
                    Settle(() => body.Seen().Closed);
                    Check(body.Seen().Closed, "the body of a " + status + " was not closed");
                }
            });

            if (Has("stream") && Has("digest"))
            {
                Add("A6: a stream() that fails while it is read is the SDK's error, with its prefix", () =>
                {
                    var s = new Script((_, _, _) => Answer(200, T(("repr-digest", Sha("sha-256",
                        Encoding.UTF8.GetBytes("other")))), file));
                    var (_, h) = HandleOf(Via(s), read);
                    var reader = h.Stream();
                    var err = RefusedAs("binary_digest_mismatch", () => reader.CopyTo(Stream.Null));
                    Check(Regex.IsMatch(err.Message, "^\\w+SDK: \\w+: The file does not match"), err.Message);
                    Check(1 == Regex.Matches(err.Message, "SDK: ").Count, err.Message);
                });
            }

            if (Has("stream") && Present("metrics") && Present("audit"))
            {
                Add("A6: a stream() is recorded as handed over, with no byte count", () =>
                {
                    var counters = new List<Dictionary<string, object?>>();
                    var entries = new List<Dictionary<string, object?>>();
                    var s = new Script((_, _, _) => Answer(200, T(), file));
                    var (_, h) = HandleOf(Via(s, null, Map(
                        ("metrics", Map(("active", true), ("sink", (Action<Dictionary<string, object?>>)counters.Add))),
                        ("audit", Map(("active", true), ("sink", (Action<Dictionary<string, object?>>)entries.Add))))), read);
                    h.Stream().CopyTo(Stream.Null);
                    Check(0 < counters.Count && 0 < entries.Count, "the stream() was not recorded");
                    var total = counters[^1]["total"] as Dictionary<string, object?>;
                    Check(total != null && !total.ContainsKey("bytes"), Text(counters[^1]));
                    Check(Equals(true, entries[^1].GetValueOrDefault("streamed")) && !entries[^1].ContainsKey("bytes"),
                        Text(entries[^1]));
                    h.Bytes();
                    var bytes = (counters[^1]["total"] as Dictionary<string, object?>)?["bytes"] as Dictionary<string, object?>;
                    Check(bytes != null && Equals((long)file.Length, Convert.ToInt64(bytes["read"])) &&
                        Equals(0L, Convert.ToInt64(bytes["written"])), Text(counters[^1]));
                    Check(Equals((long)file.Length, entries[^1].GetValueOrDefault("bytes")) &&
                        !entries[^1].ContainsKey("streamed"), Text(entries[^1]));
                });
            }
        }

        if (0 < reads.Count && Has("fs"))
        {
            var read = reads[0];
            var media = MediaOf(read);
            Dictionary<string, string> T(params (string, string)[] extra) => Typed(media, extra);

            Add("H1: a 304 to a conditional save leaves the file and creates nothing", () =>
            {
                var dir = Tmpdir();
                var dest = Path.Combine(dir, "keep.wav");
                File.WriteAllText(dest, "PRECIOUS-LOCAL-COPY");
                var s = new Script((_, _, _) => Answer(304, T(("etag", "\"v1\"")), null));
                var (_, h) = HandleOf(Via(s), read);
                var err = RefusedAs("request_status", () => h.Save(dest, Map(("overwrite", true), ("ifNoneMatch", "\"v1\""))));
                Check(304 == err.Status, "status " + err.Status);
                Check("PRECIOUS-LOCAL-COPY" == File.ReadAllText(dest), "the file changed");
                Check(Entries(dir).SequenceEqual(new[] { "keep.wav" }), string.Join(",", Entries(dir)));
            });

            Add("H8 H9: a missing directory and a long name are refused before any request, naming no path", () =>
            {
                var dir = Tmpdir();
                var s = new Script((_, _, _) => Answer(200, T(), file));
                var (_, h) = HandleOf(Via(s), read);
                var missing = RefusedAs("binary_path_refused", () =>
                    h.Save(Path.Combine(dir, "missing-dir-q7", "x.bin")));
                Check(!ErrText(missing).Contains("missing-dir-q7") && !ErrText(missing).Contains(dir), ErrText(missing));
                var name = new string('n', 300) + ".bin";
                var longer = RefusedAs("binary_path_refused", () => h.Save(Path.Combine(dir, name)));
                Check(!ErrText(longer).Contains("nnnnnnnnnn") && !ErrText(longer).Contains(dir), ErrText(longer));
                var notdir = Path.Combine(dir, "plain");
                File.WriteAllText(notdir, "x");
                RefusedAs("binary_path_refused", () => h.Save(Path.Combine(notdir, "x.bin")));
                Check(0 == s.Count, s.Count + " request(s) sent");
            });

            Add("H9: a special file is never a destination, nor a source", () =>
            {
                var dir = Tmpdir();
                var s = new Script((_, _, _) => Answer(200, T(), file));
                var sdk = Via(s);
                var (_, h) = HandleOf(sdk, read);
                var fifo = Path.Combine(dir, "pipe");
                if (!Identity())
                {
                    Console.WriteLine("binary: hardening: this platform reports no file type; the special file case is not run");
                }
                else if (Mkfifo(fifo))
                {
                    var err = RefusedAs("binary_path_refused", () => h.Save(fifo, Map(("overwrite", true))));
                    Check(err.Message.Contains("special file"), err.Message);
                    RefusedAs("binary_source_refused", () => BinarySource.Path(sdk, fifo));
                }
                else
                {
                    Console.WriteLine("binary: hardening: this platform makes no FIFO; the FIFO half is not run");
                }
                if (File.Exists("/dev/null") && Identity())
                {
                    RefusedAs("binary_path_refused", () => h.Save("/dev/null", Map(("overwrite", true))));
                    RefusedAs("binary_source_refused", () => BinarySource.Path(sdk, "/dev/zero"));
                }
                Check(0 == s.Count, s.Count + " request(s) sent");
            });

            Add("H10: a server name of 250 bytes saves whole; of 300, cut at a character", () =>
            {
                foreach (var (name, expected) in new[]
                {
                    (new string('a', 246) + ".wav", new string('a', 246) + ".wav"),
                    (string.Concat(Enumerable.Repeat("é", 150)), string.Concat(Enumerable.Repeat("é", 127))),
                })
                {
                    var dir = Tmpdir();
                    if (!Holds(dir, expected))
                    {
                        Console.WriteLine("binary: hardening: this file system holds no name of " +
                            Encoding.UTF8.GetByteCount(expected) + " bytes here; that row is not run");
                        continue;
                    }
                    var s = new Script((_, _, _) => Answer(200, T(("content-disposition",
                        "attachment; filename*=UTF-8''" + Uri.EscapeDataString(name))), file));
                    var (_, h) = HandleOf(Via(s), read);
                    h.SaveInto(dir);
                    Check(Entries(dir).SequenceEqual(new[] { expected }), string.Join(",", Entries(dir)));
                }
            });

            Add("H11 A11: controls, format characters and dotfiles never reach a saved name; " +
                "the header is read parameter by parameter", () =>
            {
                foreach (var (header, expected) in new (string, string)[]
                {
                    ("attachment; filename=\".bashrc\"", "bashrc"),
                    ("attachment; filename*=UTF-8''invoice%E2%80%AEtxt.exe", "invoicetxt.exe"),
                    ("attachment; filename*=UTF-8''a%C2%85b%20c.wav", "ab c.wav"),
                    ("attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"),
                    ("attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%C3.wav", "plain.wav"),
                    ("attachment; filename*=UTF-8''%E3%80%80", "fallback.bin"),
                    ("attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe", "invoicetxt.exe"),
                    ("attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe", "paypal.exe"),
                    ("attachment; filename*=UTF-8''%EF%BB%BFreport.pdf", "report.pdf"),
                    ("attachment; filename*=UTF-8''%E2%80%8B", "fallback.bin"),
                    ("attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"),
                    ("attachment; xfilename=\"chosen.exe\"", "fallback.bin"),
                    ("attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"),
                })
                {
                    var dir = Tmpdir();
                    if (!Holds(dir, expected))
                    {
                        Console.WriteLine("binary: hardening: this file system holds no name " +
                            JsonSerializer.Serialize(expected) + "; that row is not run");
                        continue;
                    }
                    var s = new Script((_, _, _) => Answer(200, T(("content-disposition", header)), file));
                    var (_, h) = HandleOf(Via(s), read);
                    h.SaveInto(dir, Map(("name", "fallback.bin")));
                    Check(Entries(dir).SequenceEqual(new[] { expected }), header + ": " + string.Join(",", Entries(dir)));
                }
            });

            Add("H12 H22: a progress callback that throws is ignored; a body that breaks leaves no partial", () =>
            {
                var dir = Tmpdir();
                var s = new Script((_, _, _) => Answer(200, T(), file));
                var (_, h) = HandleOf(Via(s), read);
                h.Save(Path.Combine(dir, "ok.bin"), null, Progress(Throws));
                Check(File.ReadAllBytes(Path.Combine(dir, "ok.bin")).SequenceEqual(file), "the save changed");
                var broken = new Script((_, _, _) => Answer(200, T(("content-length", "10")), new Failing(new byte[5])));
                var (_, hb) = HandleOf(Via(broken), read);
                RefusedAs("binary_truncated", () => hb.Save(Path.Combine(dir, "x.bin")));
                Check(Entries(dir).SequenceEqual(new[] { "ok.bin" }), string.Join(",", Entries(dir)));
            });

            Add("H14: a cancel from another thread interrupts a stalled save, and leaves nothing", () =>
            {
                var dir = Tmpdir();
                var s = new Script((_, _, _) => Answer(200, T(("content-length", "100000")),
                    new Failing(new byte[1000], true)));
                var (_, h) = HandleOf(Via(s), read);
                using var cts = new CancellationTokenSource();
                var stalled = new ManualResetEventSlim();
                var cancel = Task.Run(() =>
                {
                    stalled.Wait(TimeSpan.FromSeconds(10));
                    Thread.Sleep(100);
                    cts.Cancel();
                });
                var err = RefusedAs("request_aborted", () => h.Save(Path.Combine(dir, "x.bin"), null,
                    Map(("signal", cts.Token), ("progress", (Action<Dictionary<string, object?>>)(_ => stalled.Set())))));
                cancel.Wait();
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("H27: a name the server gives never replaces a file, whatever overwrite says", () =>
            {
                var dir = Tmpdir();
                File.WriteAllText(Path.Combine(dir, "taken.bin"), "MINE");
                var s = new Script((_, _, _) => Answer(200, T(("content-disposition", "attachment; filename=\"taken.bin\"")), file));
                var (_, h) = HandleOf(Via(s), read);
                var err = RefusedAs("binary_exists", () => h.SaveInto(dir, Map(("overwrite", true))));
                Check(err.Message.Contains("a name the server gives never replaces a file"), err.Message);
                Check("MINE" == File.ReadAllText(Path.Combine(dir, "taken.bin")), "the file was replaced");
                Check(Entries(dir).SequenceEqual(new[] { "taken.bin" }), string.Join(",", Entries(dir)));
                var none = new Script((_, _, _) => Answer(200, T(), file));
                var (_, hn) = HandleOf(Via(none), read);
                hn.SaveInto(dir, Map(("overwrite", true), ("name", "taken.bin")));
                Check(File.ReadAllBytes(Path.Combine(dir, "taken.bin")).SequenceEqual(file), "the caller's own name");
            });

            if (Has("resume"))
            {
                const int rsize = 20000;
                var full = new byte[rsize];
                for (var i = 0; i < rsize; i++)
                {
                    full[i] = (byte)((i * 11 + 17) & 255);
                }
                // A first answer that breaks after `at` bytes.
                Dictionary<string, object?> Cut(int at, params (string, string)[] extra) =>
                    Answer(200, T(new[] { ("etag", "\"k1\""), ("content-length", rsize.ToString()) }.Concat(extra)
                        .ToArray()), new Failing(full[..at]));
                // A 206 for the rest of the file from `first`, each header
                // overridable, or left out when given as null.
                Dictionary<string, object?> Rest(int first, (string, string?)[]? over = null, object? body = null)
                {
                    var headers = T(("etag", "\"k1\""), ("content-range", "bytes " + first + "-" + (rsize - 1) + "/" + rsize),
                        ("content-length", (rsize - first).ToString()));
                    foreach (var (name, value) in over ?? Array.Empty<(string, string?)>())
                    {
                        if (value == null)
                        {
                            headers.Remove(name);
                        }
                        else
                        {
                            headers[name] = value;
                        }
                    }
                    return Answer(206, headers, body ?? full[first..]);
                }
                // A save broken at `at` bytes that kept its partial.
                (string Dir, string File, ProjectNameError Err, Dictionary<string, object?> Token, string Part,
                    Func<byte[]> Bytes) Kept(int at = 5000)
                {
                    var dir = Tmpdir();
                    var dest = Path.Combine(dir, "k.bin");
                    var (_, h) = HandleOf(Via(new Script((_, _, _) => Cut(at)), Map(("attempts", 1))), read);
                    var err = Refused(() => h.Save(dest, Map(("keepPartial", true))));
                    var token = h.Token() ?? throw new Failed("no token was kept: " + err.Code + " " + err.Message);
                    var part = Path.Combine(dir, (string)token["part"]!);
                    return (dir, dest, err, token, part, () => File.ReadAllBytes(part));
                }
                ProjectNameError Resumed(Script s, string file, Dictionary<string, object?> token,
                    Dictionary<string, object?>? opts = null) =>
                    Refused(() => HandleOf(Via(s, opts), read).H.Save(file, Map(("resume", token))));

                // Every answer the loop leaves behind is let go once: a cut one
                // before the rest is asked for, a refused continuation as it
                // fails, an aborted one where the signal stopped it.
                Add("every answer the loop leaves is let go once, a broken one before the rest is asked for", () =>
                {
                    const int head = 5000;
                    var problems = new List<string>();
                    void Expect(bool good, string what)
                    {
                        if (!good)
                        {
                            problems.Add(what);
                        }
                    }
                    Func<int, byte[]?> Pieces(params byte[][] parts) => n => n <= parts.Length ? parts[n - 1] : null;
                    Func<int, byte[]?> Breaking(byte[] part) => n => 1 < n ? throw new IOException("cut") : part;
                    Dictionary<string, object?> Opening(Held body) =>
                        Answer(200, T(("etag", "\"k1\""), ("content-length", rsize.ToString())), body);

                    var a = new Held(Breaking(full[..head]));
                    var b = new Held(Breaking(full[head..(2 * head)]));
                    var c = new Held(Pieces(full[(2 * head)..]));
                    var seenAtAsk = new List<int>();
                    var dest = Path.Combine(Tmpdir(), "r.bin");
                    HandleOf(Via(new Script((_, _, n) =>
                    {
                        if (1 == n)
                        {
                            return Opening(a);
                        }
                        if (2 == n)
                        {
                            seenAtAsk.Add(a.Released);
                            return Rest(head, null, b);
                        }
                        seenAtAsk.Add(b.Released);
                        return Rest(2 * head, null, c);
                    })), read).H.Save(dest);
                    Check(File.ReadAllBytes(dest).SequenceEqual(full), "the file is not the whole");
                    Expect(seenAtAsk.SequenceEqual(new[] { 1, 1 }),
                        "cut: released before each ask [" + string.Join(", ", seenAtAsk) + "]");
                    Expect(1 == a.Released && 1 == b.Released && 1 == c.Released,
                        "cut: released " + a.Released + ", " + b.Released + ", " + c.Released);

                    var d = new Held(Breaking(full[..head]));
                    var e = new Held(Pieces(full[(head + 1)..]));
                    var err = Refused(() => HandleOf(Via(new Script((_, _, n) => 1 == n ? Opening(d) :
                        Rest(head + 1, null, e))), read).H.Save(Path.Combine(Tmpdir(), "r.bin")));
                    Check("binary_truncated" == err.Code, err.Code + " " + err.Message);
                    Expect(1 == d.Released && 1 == e.Released, "refused: released " + d.Released + ", " + e.Released);

                    var f = new Held(Pieces(full[..head], full[head..]));
                    using var cts = new CancellationTokenSource();
                    var stop = Refused(() => HandleOf(Via(new Script((_, _, _) => Opening(f))), read).H.Save(
                        Path.Combine(Tmpdir(), "r.bin"), null, Map(("signal", cts.Token),
                            ("progress", (Action<Dictionary<string, object?>>)(_ => cts.Cancel())))));
                    Check("request_aborted" == stop.Code, stop.Code + " " + stop.Message);
                    Expect(1 == f.Released, "aborted: released " + f.Released);

                    var g = new Held(k =>
                    {
                        if (2 == k)
                        {
                            Thread.Sleep(800);
                            return full[head..];
                        }
                        return 1 == k ? full[..head] : null;
                    });
                    var h2 = new Held(Pieces(full[head..]));
                    var stallSeen = new List<int>();
                    var saved = Path.Combine(Tmpdir(), "r.bin");
                    HandleOf(Via(new Script((_, _, n) =>
                    {
                        if (1 == n)
                        {
                            return Opening(g);
                        }
                        stallSeen.Add(g.Released);
                        return Rest(head, null, h2);
                    }), Map(("idle", 200))), read).H.Save(saved);
                    Check(File.ReadAllBytes(saved).SequenceEqual(full), "the stalled file is not the whole");
                    Expect(stallSeen.SequenceEqual(new[] { 1 }) && 1 == g.Released && 1 == h2.Released,
                        "stall: at ask [" + string.Join(", ", stallSeen) + "], released " + g.Released + ", " + h2.Released);

                    var s1 = new Held(Pieces(full[..head]));
                    var s2 = new Held(Pieces(full[head..]));
                    var shortSeen = new List<int>();
                    var ended = Path.Combine(Tmpdir(), "r.bin");
                    HandleOf(Via(new Script((_, _, n) =>
                    {
                        if (1 == n)
                        {
                            return Opening(s1);
                        }
                        shortSeen.Add(s1.Released);
                        return Rest(head, null, s2);
                    })), read).H.Save(ended);
                    Check(File.ReadAllBytes(ended).SequenceEqual(full), "the short file is not the whole");
                    Expect(shortSeen.SequenceEqual(new[] { 1 }) && 1 == s1.Released && 1 == s2.Released,
                        "short: at ask [" + string.Join(", ", shortSeen) + "], released " + s1.Released + ", " + s2.Released);
                    Check(0 == problems.Count, string.Join("; ", problems));
                });

                Add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was", () =>
                {
                    var k = Kept();
                    Check("binary_truncated" == k.Err.Code, k.Err.Code);
                    var before = k.Bytes();
                    var others = new (string, Func<Dictionary<string, object?>>)[]
                    {
                        ("no etag", () => Rest(5000, new (string, string?)[] { ("etag", null) })),
                        ("a weak etag", () => Rest(5000, new (string, string?)[] { ("etag", "W/\"k1\"") })),
                        ("another etag", () => Rest(5000, new (string, string?)[] { ("etag", "\"k2\"") })),
                        ("another first byte", () => Rest(4000)),
                        ("another total", () => Rest(5000, new (string, string?)[] { ("content-range", "bytes 5000-19999/30000") })),
                        ("no total", () => Rest(5000, new (string, string?)[] { ("content-range", "bytes 5000-19999/*") })),
                    };
                    foreach (var (name, reply) in others)
                    {
                        var err = Resumed(new Script((_, _, _) => reply()), k.File, k.Token);
                        Check("binary_resume_invalid" == err.Code, name + ": " + err.Code + " " + err.Message);
                        Check(k.Bytes().SequenceEqual(before), name + ": the partial changed");
                        Check(!File.Exists(k.File), name + ": the destination was written");
                    }
                    var whole = new Script((_, _, _) => Answer(200, T(("etag", "\"k2\""), ("content-length", rsize.ToString())), full));
                    Check("binary_changed" == Resumed(whole, k.File, k.Token, Map(("restart", false))).Code, "restart: false");
                    Check(k.Bytes().SequenceEqual(before), "the partial changed");
                    var match = new Dictionary<string, object?>((Dictionary<string, object?>)k.Token["match"]!)
                    {
                        ["other"] = "p2",
                    };
                    var s = new Script((_, _, _) => Rest(5000));
                    Check("binary_resume_invalid" == Resumed(s, k.File, With(k.Token, "match", match)).Code, "another match");
                    Check(0 == s.Count, s.Count + " request(s) sent");
                    var t = new Script((_, _, _) => Rest(5000, new (string, string?)[] { ("content-digest", Sha("sha-256", full[5000..])) }));
                    var (_, h) = HandleOf(Via(t), read);
                    h.Save(k.File, Map(("resume", k.Token)));
                    Check(File.ReadAllBytes(k.File).SequenceEqual(full), "the file differs");
                    Check(!Equals(true, DigestOf(h)?["verified"]), "a digest of the part verified the file");
                    Check(0 == Partials(k.Dir).Length, string.Join(",", Entries(k.Dir)));
                });

                Add("H24: a continuation that sends more than it declared, or starts elsewhere, is final", () =>
                {
                    var k = Kept();
                    var more = new Script((_, _, _) => Rest(5000, null, full[5000..].Concat(new byte[100]).ToArray()));
                    Check("binary_truncated" == Resumed(more, k.File, k.Token).Code, "more than declared");
                    Check(1 == more.Count, more.Count + " requests");
                    Check(!File.Exists(k.File), "the destination was written");
                    var dir = Tmpdir();
                    var s = new Script((_, _, n) => 1 == n ? Cut(5000) : Rest(6000));
                    RefusedAs("binary_truncated", () => HandleOf(Via(s), read).H.Save(Path.Combine(dir, "g.bin")));
                    Check(2 == s.Count, s.Count + " requests");
                    Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
                });

                Add("H40: a continuation is checked as the first answer is: its media type and its coding", () =>
                {
                    foreach (var (name, over) in new[]
                    {
                        ("another media type", ("content-type", (string?)"text/html")),
                        ("a coded answer", ("content-encoding", (string?)"gzip")),
                    })
                    {
                        var overs = new[] { over };
                        var dir = Tmpdir();
                        var dest = Path.Combine(dir, "g.bin");
                        var s = new Script((_, _, n) => 1 == n ? Cut(5000) : Rest(5000, overs));
                        var err = Refused(() => HandleOf(Via(s), read).H.Save(dest, Map(("keepPartial", true))));
                        Check("binary_type_unexpected" == err.Code, name + ": " + err.Code + " " + err.Message);
                        Check(2 == s.Count, name + ": " + s.Count + " requests");
                        Check(!File.Exists(dest), name + ": the destination was written");
                        var part = Path.Combine(dir, err.Resume?.GetValueOrDefault("part") as string ?? "none");
                        Check(File.Exists(part) && File.ReadAllBytes(part).SequenceEqual(full[..5000]),
                            name + ": the continuation was written");

                        var bare = Tmpdir();
                        var t = new Script((_, _, n) => 1 == n ? Cut(5000) : Rest(5000, overs));
                        RefusedAs("binary_type_unexpected", () => HandleOf(Via(t), read).H.Save(Path.Combine(bare, "g.bin")));
                        Check(0 == Entries(bare).Length, name + ": " + string.Join(",", Entries(bare)));

                        var k = Kept();
                        var before = k.Bytes();
                        var u = new Script((_, _, _) => Rest(5000, overs));
                        Check("binary_type_unexpected" == Resumed(u, k.File, k.Token).Code, name + ": from a token");
                        Check(k.Bytes().SequenceEqual(before), name + ": the partial changed");
                        Check(!File.Exists(k.File), name + ": the destination was written");
                    }
                });

                if (Has("digest"))
                {
                    Add("H41: a digest on a resumed download is verified, or it does not count", () =>
                    {
                        string Part(string alg) => Sha(alg, full[5000..]);
                        var wrong = Sha("sha-256", Encoding.ASCII.GetBytes("another file"));
                        (ProjectNameError? Err, IBinaryHandle H, string File, Func<byte[]> Bytes, byte[] Before)
                            ResumedWith((string, string?) over, Dictionary<string, object?>? opts = null)
                        {
                            var k = Kept();
                            var before = k.Bytes();
                            var (_, h) = HandleOf(Via(new Script((_, _, _) => Rest(5000, new[] { over })), opts), read);
                            ProjectNameError? err = null;
                            try
                            {
                                h.Save(k.File, Map(("resume", k.Token)));
                            }
                            catch (ProjectNameError e)
                            {
                                err = e;
                            }
                            return (err, h, k.File, k.Bytes, before);
                        }

                        var r = ResumedWith(("content-digest", wrong));
                        Check("binary_digest_mismatch" == r.Err?.Code, "a wrong digest of the part passed: " + r.Err?.Code);
                        Check(!File.Exists(r.File), "the destination was written");

                        r = ResumedWith(("content-digest", Part("sha-256")), Map(("digest", Map(("required", true)))));
                        Check("binary_digest_required" == r.Err?.Code, "a digest of the part stood for the file: " + r.Err?.Code);
                        Check(!File.Exists(r.File), "the destination was written");
                        Check(r.Bytes().SequenceEqual(r.Before), "the partial changed");

                        r = ResumedWith(("content-digest", Part("sha-256")));
                        Check(r.Err == null, r.Err?.Code + " " + r.Err?.Message);
                        Check(!Equals(true, DigestOf(r.H)?["verified"]), "a digest of the part verified the file");

                        foreach (var alg in new[] { "sha-256", "sha-512" })
                        {
                            r = ResumedWith(("repr-digest", Sha(alg, full)), Map(("digest", Map(("required", true)))));
                            Check(r.Err == null, alg + ": " + r.Err?.Code + " " + r.Err?.Message);
                            Check(File.ReadAllBytes(r.File).SequenceEqual(full), alg + ": the file differs");
                            var d = DigestOf(r.H);
                            Check(2 == d?.Count && alg.Equals(d["algorithm"]) && Equals(true, d["verified"]), alg + ": " + Text(d));
                        }

                        r = ResumedWith(("repr-digest", wrong));
                        Check("binary_digest_mismatch" == r.Err?.Code, "a wrong digest of the file passed: " + r.Err?.Code);
                        Check(!File.Exists(r.File), "the destination was written");

                        var dir = Tmpdir();
                        var s = new Script((_, _, n) => 1 == n ? Cut(5000) :
                            Rest(5000, new (string, string?)[] { ("content-digest", wrong) }));
                        RefusedAs("binary_digest_mismatch", () => HandleOf(Via(s), read).H.Save(Path.Combine(dir, "g.bin")));
                        Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
                        var t = new Script((_, _, n) => 1 == n ? Cut(5000, ("repr-digest", Sha("sha-256", full))) :
                            Rest(5000, new (string, string?)[] { ("content-digest", Part("sha-256")) }));
                        var (_, h) = HandleOf(Via(t), read);
                        h.Save(Path.Combine(dir, "g.bin"));
                        Check(File.ReadAllBytes(Path.Combine(dir, "g.bin")).SequenceEqual(full), "the file differs");
                        Check(Equals(true, DigestOf(h)?["verified"]), Text(h.Info()));
                    });
                }

                Add("H25: a kept partial that is a link, has another name, or other content is refused", () =>
                {
                    var k = Kept();
                    Check(k.Token.GetValueOrDefault("sha256") is string, "the token binds no content");
                    var before = k.Bytes();
                    var victim = Path.Combine(Tmpdir(), "victim.bin");
                    string Resume(string? file = null, Dictionary<string, object?>? token = null)
                    {
                        var s = new Script((_, _, _) => Rest(5000));
                        var err = Resumed(s, file ?? k.File, token ?? k.Token);
                        Check(0 == s.Count, s.Count + " request(s) sent");
                        return err.Code;
                    }

                    File.WriteAllBytes(victim, before);
                    File.Move(k.Part, k.Part + ".away");
                    File.CreateSymbolicLink(k.Part, victim);
                    Check("binary_resume_invalid" == Resume(), "a link");
                    Check(File.ReadAllBytes(victim).SequenceEqual(before), "the victim changed");
                    File.Delete(k.Part);
                    File.Move(k.Part + ".away", k.Part);

                    if (!Links() || !HardLink(k.Part, victim + ".hard"))
                    {
                        Console.WriteLine("binary: hardening: this platform reports no link count here; the second link row is not run");
                    }
                    else
                    {
                        Check("binary_resume_invalid" == Resume(), "a second link");
                        File.Delete(victim + ".hard");
                    }

                    var other = (byte[])before.Clone();
                    other[100] ^= 0xff;
                    File.WriteAllBytes(k.Part, other);
                    Check("binary_resume_invalid" == Resume(), "other content");
                    Check(k.Bytes().SequenceEqual(other), "the partial changed");
                    File.WriteAllBytes(k.Part, before);

                    Check("binary_resume_invalid" == Resume(Path.Combine(k.Dir, "z.bin")), "another destination");
                    Check("binary_resume_invalid" == Resume(Path.Combine(k.Dir, "k")), "a destination it prefixes");
                    Check("binary_resume_invalid" == Resume(null, With(k.Token, "sha256", null)), "no hash");
                    Check(k.Bytes().SequenceEqual(before), "the partial changed");
                    Check(!File.Exists(k.File), "the destination was written");
                });

                Add("H25: a partial swapped for a link while it is written is never moved into place", () =>
                {
                    var k = Kept();
                    var victim = Path.Combine(Tmpdir(), "victim.bin");
                    File.WriteAllText(victim, "VICTIM");
                    var swapped = false;
                    var held = false;
                    var s = new Script((_, _, _) => Rest(5000));
                    ProjectNameError? err = null;
                    try
                    {
                        HandleOf(Via(s), read).H.Save(k.File, Map(("resume", k.Token)), Progress(_ =>
                        {
                            if (swapped)
                            {
                                return;
                            }
                            swapped = true;
                            // Windows renames no file a handle holds without sharing delete.
                            try
                            {
                                File.Move(k.Part, k.Part + ".away");
                            }
                            catch (IOException)
                            {
                                held = true;
                                return;
                            }
                            File.CreateSymbolicLink(k.Part, victim);
                        }));
                    }
                    catch (Exception e) when (Unwrapped(e) is ProjectNameError sdkErr)
                    {
                        err = sdkErr;
                    }
                    Check(swapped, "no progress was reported");
                    Check("VICTIM" == File.ReadAllText(victim), "the victim changed");
                    if (held)
                    {
                        Console.WriteLine("binary: hardening: this platform refuses to rename a partial the save holds open; the swap while written is not run");
                        Check(err == null, "a save whose partial could not be swapped failed: " + err?.Code + " " + err?.Message);
                        Check(File.ReadAllBytes(k.File).SequenceEqual(full), "the destination is not the whole file");
                        return;
                    }
                    Check(err != null, "expected a refusal");
                    Check("binary_resume_invalid" == err!.Code, err.Code + " " + err.Message);
                    Check(!File.Exists(k.File), "the destination was written");
                });

                Add("H26: a failed save's token is on its error, and a later save of the slot keeps it", () =>
                {
                    var dir = Tmpdir();
                    var s = new Script((_, def, n) => 1 == n ? Cut(7000) :
                        (def.GetValueOrDefault("headers") as Dictionary<string, object?>)?.Keys
                            .Any(key => "range" == key.ToLowerInvariant()) == true ? Rest(7000) :
                        Answer(200, T(("etag", "\"k1\"")), full));
                    var (_, h) = HandleOf(Via(s, Map(("attempts", 1))), read);
                    var err = Refused(() => h.Save(Path.Combine(dir, "a.bin"), Map(("keepPartial", true))));
                    Check(Equals(7000L, err.Resume?.GetValueOrDefault("offset")), Text(err.Resume));
                    Check(!ErrText(err).Contains(dir), "the error names a path");
                    // The error masks a credential that the token's match holds.
                    var token = h.Token()!;
                    var shown = new Dictionary<string, object?>(err.Resume!) { ["match"] = token["match"] };
                    Check(Text(token) == Text(shown), Text(token) + " " + Text(shown));
                    h.Save(Path.Combine(dir, "b.bin"));
                    Check(Text(h.Token()) == Text(token), "a later save dropped the token");
                    h.Save(Path.Combine(dir, "a.bin"), Map(("resume", err.Resume)));
                    Check(File.ReadAllBytes(Path.Combine(dir, "a.bin")).SequenceEqual(full), "the file differs");
                    Check(h.Token() == null, Text(h.Token()));
                    Check(Entries(dir).SequenceEqual(new[] { "a.bin", "b.bin" }), string.Join(",", Entries(dir)));
                });

                // The sink's file calls are faulted through the fs plugin's
                // own seam, reached from the plugin this SDK was made with and
                // put back by the action returned.
                Action Faulted(string seam, Delegate fault)
                {
                    var field = Plugins.OfType<IBinaryFsPlugin>().First().GetType().GetField(seam,
                        System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static)
                        ?? throw new Failed("the fs plugin has no " + seam);
                    var was = field.GetValue(null);
                    field.SetValue(null, fault);
                    return () => field.SetValue(null, was);
                }
                // A disk that fills: the first write passes, the second writes
                // half of what it is given before it fails, and every one after
                // fails.
                Action<FileStream, byte[], long> Filling()
                {
                    var calls = 0;
                    return (file, chunk, at) =>
                    {
                        if (1 == ++calls)
                        {
                            RandomAccess.Write(file.SafeFileHandle, chunk, at);
                            return;
                        }
                        if (2 == calls)
                        {
                            RandomAccess.Write(file.SafeFileHandle, chunk.AsSpan(0, chunk.Length / 2), at);
                        }
                        throw new IOException("No space left on device");
                    };
                }
                Action<FileStream, long> Stuck(List<long> calls) => (_, size) =>
                {
                    calls.Add(size);
                    throw new IOException("Input/output error");
                };
                // The whole file, with a strong validator, a quarter at a time.
                Dictionary<string, object?> Quarters() =>
                    Answer(200, T(("etag", "\"k1\""), ("content-length", rsize.ToString())),
                        new Held(n => n <= 4 ? full[((n - 1) * rsize / 4)..(n * rsize / 4)] : null));

                Add("H44: a write that fails partway through a chunk keeps the partial its token resumes", () =>
                {
                    var dir = Tmpdir();
                    var file = Path.Combine(dir, "w.bin");
                    var s = new Script((_, _, _) => Quarters());
                    var restore = Faulted("_pwrite", Filling());
                    ProjectNameError err;
                    try
                    {
                        err = Refused(() => HandleOf(Via(s), read).H.Save(file, Map(("keepPartial", true))));
                    }
                    finally
                    {
                        restore();
                    }
                    Check("binary_path_refused" == err.Code, err.Code + " " + err.Message);
                    Check(1 == s.Count, "a failed write was asked for again: " + s.Count + " request(s)");
                    var token = err.Resume;
                    var offset = Convert.ToInt64(token?.GetValueOrDefault("offset") ?? 0L);
                    Check(0 < offset, "the error carries no token");
                    var part = Path.Combine(dir, (string)token!["part"]!);
                    Check(File.Exists(part), "the token's partial is gone");
                    var held = new FileInfo(part).Length;
                    Check(held == offset, "the partial holds " + held + " bytes, its token " + offset);
                    HandleOf(Via(new Script((_, _, _) => Rest((int)offset))), read).H.Save(file,
                        Map(("resume", token)));
                    Check(File.ReadAllBytes(file).SequenceEqual(full), "the file differs");
                    Check(0 == Partials(dir).Length, string.Join(",", Partials(dir)));
                });

                Add("H44: a partial that cannot be rolled back is not kept", () =>
                {
                    var dir = Tmpdir();
                    var file = Path.Combine(dir, "w.bin");
                    var (_, h) = HandleOf(Via(new Script((_, _, _) => Quarters())), read);
                    var cutback = new List<long>();
                    var restoreWrite = Faulted("_pwrite", Filling());
                    var restoreTruncate = Faulted("_ftruncate", Stuck(cutback));
                    ProjectNameError err;
                    try
                    {
                        err = Refused(() => h.Save(file, Map(("keepPartial", true))));
                    }
                    finally
                    {
                        restoreWrite();
                        restoreTruncate();
                    }
                    Check("binary_path_refused" == err.Code, err.Code + " " + err.Message);
                    Check(err.Resume == null,
                        "the error carries a token from " + err.Resume?.GetValueOrDefault("offset"));
                    Check(h.Token() == null, "the client holds a token for the slot");
                    Check(0 == Partials(dir).Length,
                        "a partial is left beside the destination: " + string.Join(",", Partials(dir)));
                    Check(!File.Exists(file), "the destination was written");
                    Check(0 < cutback.Count, "the partial was never cut back");
                });

                Add("H44: a restart whose truncation fails lets its answer go", () =>
                {
                    var dir = Tmpdir();
                    var restarted = new Held(n => 1 == n ? full : null);
                    var s = new Script((_, _, n) => 1 == n ? Cut(5000) :
                        Answer(200, T(("etag", "\"k2\""), ("content-length", rsize.ToString())), restarted));
                    var (_, h) = HandleOf(Via(s), read);
                    var restore = Faulted("_ftruncate", Stuck(new List<long>()));
                    ProjectNameError err;
                    try
                    {
                        err = Refused(() => h.Save(Path.Combine(dir, "g.bin"), Map(("keepPartial", true))));
                    }
                    finally
                    {
                        restore();
                    }
                    Check(err.Message.Contains("Input/output error"), err.Code + " " + err.Message);
                    Check(2 == s.Count, s.Count + " request(s)");
                    Check(1 == restarted.Released,
                        "the restart's answer was let go " + restarted.Released + " time(s)");
                    Check(0 == Partials(dir).Length,
                        "a partial is left beside the destination: " + string.Join(",", Partials(dir)));
                    Check(h.Token() == null, "the client holds a token for the slot");
                });
            }
        }

        if (0 < writes.Count)
        {
            var write = writes[0];
            var content = Encoding.ASCII.GetBytes("WRITE-" + new string('w', 994));

            if (Has("fs"))
            {
                Add("H8: a path source removed after it was made fails naming no path", () =>
                {
                    var dir = Tmpdir();
                    var path = Path.Combine(dir, "secret-name-q1w2.bin");
                    File.WriteAllBytes(path, content);
                    var s = new Script((_, _, _) => JsonAnswer(200, "{}")) { Drain = true };
                    var sdk = Via(s);
                    var src = BinarySource.Path(sdk, path);
                    File.Delete(path);
                    var (_, h) = HandleOf(sdk, write);
                    var err = RefusedAs("binary_source_refused", () => h.Put(src));
                    Check(!ErrText(err).Contains("secret-name-q1w2") && !ErrText(err).Contains(dir), ErrText(err));
                });

                Add("H37: a path source replaced by a FIFO or another file is refused, without blocking", () =>
                {
                    if (!Identity())
                    {
                        Console.WriteLine("binary: hardening: this platform reports no file identity; the replaced-file case is not run");
                        return;
                    }
                    var dir = Tmpdir();
                    var path = Path.Combine(dir, "named.bin");
                    foreach (var fifo in new[] { false, true })
                    {
                        File.WriteAllBytes(path, content);
                        var s = new Script((_, _, _) => JsonAnswer(200, "{}")) { Drain = true };
                        var sdk = Via(s);
                        var src = BinarySource.Path(sdk, path);
                        if (fifo)
                        {
                            File.Delete(path);
                            if (!Mkfifo(path))
                            {
                                Console.WriteLine("binary: hardening: this platform makes no FIFO; the FIFO half is not run");
                                continue;
                            }
                        }
                        else
                        {
                            // Made before the named file goes, so it cannot take its inode.
                            var other = Path.Combine(dir, "other.bin");
                            File.WriteAllBytes(other, Encoding.ASCII.GetBytes(new string('o', content.Length)));
                            File.Move(other, path, true);
                        }
                        var (_, h) = HandleOf(sdk, write);
                        var put = Task.Run(() => Refused(() => h.Put(src)));
                        Check(put.Wait(TimeSpan.FromSeconds(20)), "the put blocked");
                        Check("binary_source_refused" == put.Result.Code, put.Result.Code + " " + put.Result.Message);
                        Check(s.Calls.All(c => 0 == c.Size), "a body was sent");
                        File.Delete(path);
                    }
                });

                Add("an empty file that has grown when it is sent again is refused", () =>
                {
                    var path = Path.Combine(Tmpdir(), "late.bin");
                    File.WriteAllBytes(path, Array.Empty<byte>());
                    var s = new Script((_, _, _) =>
                    {
                        File.WriteAllBytes(path, new byte[4]);
                        return Answer(307, new Dictionary<string, string> { ["location"] = "/moved" }, null);
                    });
                    var sdk = Via(s);
                    var src = BinarySource.Path(sdk, path);
                    var (_, h) = HandleOf(sdk, write);
                    RefusedAs("binary_source_refused", () => h.Put(src));
                    Check(1 == s.Calls.Count, s.Calls.Count + " request(s)");
                });
            }

            if (Has("stream"))
            {
                Add("a stream source declaring more bytes than it yields, or fewer, is refused", () =>
                {
                    foreach (var (size, words) in new[] { (10L, "gave 5 of the 10 bytes"), (3L, "more than the 3 bytes") })
                    {
                        var s = new Script((_, _, _) => JsonAnswer(200, "{}")) { Drain = true };
                        var sdk = Via(s);
                        var (_, h) = HandleOf(sdk, write);
                        var err = RefusedAs("binary_source_refused", () =>
                            h.Put(BinarySource.Stream(sdk, new List<byte[]> { content[..5] }, size)));
                        Check(err.Message.Contains(words), err.Message);
                    }
                });

                Add("a stream that declares no bytes and gives some sends nothing", () =>
                {
                    var s = new Script((_, _, _) => JsonAnswer(200, "{}"));
                    var sdk = Via(s);
                    var (_, h) = HandleOf(sdk, write);
                    RefusedAs("binary_source_refused", () =>
                        h.Put(BinarySource.Stream(sdk, new List<byte[]> { content[..3] }, 0L)));
                    Check(0 == s.Calls.Count, s.Calls.Count + " request(s)");
                });

                Add("a call given up on as its stream stalls ends at once", () =>
                {
                    var sdk = Via(new Script((_, _, _) => JsonAnswer(200, "{}")) { Drain = true });
                    var (_, h) = HandleOf(sdk, write);
                    EndsAtOnce((source, signal) => h.Put(BinarySource.Stream(sdk, source, 0L), null, signal));
                });

                Add("a stream longer than it declares gives no request the whole of that length", () =>
                {
                    var got = 0;
                    var s = new Script((_, def, _) =>
                    {
                        var buf = new byte[8];
                        for (int n; 0 < (n = ((Stream)def["body"]!).Read(buf));)
                        {
                            got += n;
                        }
                        return JsonAnswer(200, "{}");
                    });
                    var sdk = Via(s);
                    var (_, h) = HandleOf(sdk, write);
                    RefusedAs("binary_source_refused", () =>
                        h.Put(BinarySource.Stream(sdk, new List<byte[]> { content[..3], content[..2] }, 3L)));
                    Check(got < 3, got + " of the 3 bytes went");
                });

                Add("a source that fills one buffer again for each piece has every piece sent as it was given", () =>
                {
                    static IEnumerable<byte[]> Refill()
                    {
                        var piece = new byte[1000];
                        for (byte n = 1; n <= 3; n++)
                        {
                            Array.Fill(piece, n);
                            yield return piece;
                        }
                        Array.Clear(piece);
                    }
                    var want = Enumerable.Range(0, 3000).Select(at => (byte)(1 + at / 1000)).ToArray();
                    foreach (var size in new long?[] { 3000L, null })
                    {
                        var got = new MemoryStream();
                        var s = new Script((_, def, _) =>
                        {
                            ((Stream)def["body"]!).CopyTo(got);
                            return JsonAnswer(200, "{}");
                        });
                        var sdk = Via(s);
                        var (_, h) = HandleOf(sdk, write);
                        h.Put(BinarySource.Stream(sdk, Refill(), size));
                        Check(want.SequenceEqual(got.ToArray()), "size " + size);
                    }
                });

                Add("H15: an upload answered early releases its stream source", () =>
                {
                    var caller = new Endless();
                    var s = new Script((_, _, _) => JsonAnswer(412, "{\"error\":\"precondition\"}"));
                    var sdk = Via(s);
                    var (_, h) = HandleOf(sdk, write);
                    Check(412 == Refused(() => h.Put(BinarySource.Stream(sdk, caller, 10_000_000L))).Status, "412");
                    Settle(() => caller.Seen().Closed);
                    Check(caller.Seen().Closed, "the caller's stream was left open");
                });

                Add("a read that lands after its call has ended is not reported", () =>
                {
                    using var asked = new ManualResetEventSlim();
                    using var land = new ManualResetEventSlim();
                    IEnumerable<byte[]> Held()
                    {
                        yield return new byte[1024];
                        asked.Set();
                        land.Wait(30_000);
                        yield return new byte[1024];
                    }
                    Task? reading = null;
                    var s = new Script((_, def, _) =>
                    {
                        var body = (Stream)def["body"]!;
                        reading = Task.Run(() =>
                        {
                            var buf = new byte[1024];
                            body.Read(buf, 0, buf.Length);
                            try
                            {
                                body.Read(buf, 0, buf.Length);
                            }
                            catch (Exception)
                            {
                                // The call was over.
                            }
                        });
                        asked.Wait(30_000);
                        return JsonAnswer(413, "{}");
                    });
                    var sdk = Via(s);
                    var (_, h) = HandleOf(sdk, write);
                    var reports = 0;
                    Check(413 == Refused(() => h.Put(BinarySource.Stream(sdk, Held()), null,
                        Progress(_ => Interlocked.Increment(ref reports)))).Status, "413");
                    var during = Volatile.Read(ref reports);
                    // Reports come at most ten a second.
                    Thread.Sleep(150);
                    land.Set();
                    reading!.Wait(30_000);
                    Check(1 == during && 1 == Volatile.Read(ref reports),
                        during + " report(s) by the end of the call, " + reports + " in all");
                });

                Add("H19: a slow transport holds the upload back", () =>
                {
                    var caller = new Endless();
                    var s = new Script((_, def, _) =>
                    {
                        var body = (Stream)def["body"]!;
                        var buf = new byte[1024];
                        for (var i = 0; i < 3; i++)
                        {
                            body.Read(buf, 0, buf.Length);
                            Thread.Sleep(1);
                        }
                        return JsonAnswer(500, "{}");
                    });
                    var sdk = Via(s);
                    var (_, h) = HandleOf(sdk, write);
                    Refused(() => h.Put(BinarySource.Stream(sdk, caller)));
                    Check(caller.Seen().Produced <= 3 + 3, "produced " + caller.Seen().Produced + " for 3 taken");
                });
            }

            Add("H22 B10: a progress callback that throws never changes a put; Info() has the bytes sent", () =>
            {
                var s = new Script((_, _, _) => JsonAnswer(200, "{}", new Dictionary<string, string> { ["etag"] = "\"v2\"" }))
                {
                    Drain = true,
                };
                var (ent, h) = HandleOf(Via(s), write);
                Check(ReferenceEquals(ent, h.Put(content, null, Progress(Throws))), "the put changed");
                Check(1 == s.Count && content.Length == s.Calls[0].Size, "sent " + s.Count);
                Check(Equals((long)content.Length, h.Info()?["size"]), Text(h.Info()));
            });
        }

        var posted = multiparts.FirstOrDefault(m => "POST" == MethodOf(m));
        if (posted != null && (Has("fs") || Has("stream")))
        {
            var field = ((posted.Point["body"] as Dictionary<string, object?>)!["fields"] as List<object?>)!
                .OfType<Dictionary<string, object?>>().First(f => f.GetValueOrDefault("binary") is true);
            Add("H21: a multipart create answered 302 is refused; a 303 is followed", () =>
            {
                var s = new Script((_, _, _) => JsonAnswer(302, "{}", new Dictionary<string, string> { ["location"] = "/moved" }))
                {
                    Drain = true,
                };
                var sdk = Via(s);
                var err = RefusedAs("binary_redirect_refused", () =>
                    RunOp(sdk, posted, Map(((string)field["name"]!, BinarySource.Bytes(Encoding.ASCII.GetBytes("PART"), "p.bin")))));
                Check(err.Message.Contains("without its file") && 1 == s.Count, err.Message);
                var see = new Script((_, _, n) => 1 == n
                    ? JsonAnswer(303, "{}", new Dictionary<string, string> { ["location"] = "/done" })
                    : JsonAnswer(200, "{\"id\":\"p1\"}"))
                {
                    Drain = true,
                };
                var sdk2 = Via(see);
                RunOp(sdk2, posted, Map(((string)field["name"]!, BinarySource.Bytes(Encoding.ASCII.GetBytes("PART"), "p.bin"))));
                Check(2 == see.Count && "GET".Equals(see.Calls[1].Def.GetValueOrDefault("method")), "303 " + see.Count);
            });
        }
        return out_;
    }

    // A raw socket: on a request, the head of a file, part of its bytes, and
    // then the connection closed.
    private sealed class Cutting : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly byte[] _file;
        private readonly string _media;
        private readonly int _cut;
        public readonly string Base;
        public int Requests;
        // The first byte each request asked for, "" for the whole file.
        public readonly List<string> Asked = new();

        public Cutting(byte[] file, string media, int cut)
        {
            _file = file;
            _media = media;
            _cut = cut;
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Task.Run(Serve);
        }

        private void Serve()
        {
            while (true)
            {
                TcpClient conn;
                try
                {
                    conn = _listener.AcceptTcpClient();
                }
                catch (Exception)
                {
                    return;
                }
                Interlocked.Increment(ref Requests);
                Task.Run(() =>
                {
                    using (conn)
                    {
                        try
                        {
                            var stream = conn.GetStream();
                            var head = new StringBuilder();
                            while (!head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
                            {
                                var b = stream.ReadByte();
                                if (b < 0)
                                {
                                    return;
                                }
                                head.Append((char)b);
                            }
                            var range = Regex.Match(head.ToString(), "\r\nrange: *bytes=(\\d+)-", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
                            lock (Asked)
                            {
                                Asked.Add(range.Success ? range.Groups[1].Value : "");
                            }
                            if (range.Success)
                            {
                                var start = int.Parse(range.Groups[1].Value);
                                stream.Write(Encoding.ASCII.GetBytes("HTTP/1.1 206 Partial Content\r\ncontent-type: " +
                                    _media + "\r\ncontent-length: " + (_file.Length - start) + "\r\ncontent-range: bytes " +
                                    start + "-" + (_file.Length - 1) + "/" + _file.Length +
                                    "\r\netag: \"cut1\"\r\nconnection: close\r\n\r\n"));
                                stream.Write(_file, start, _file.Length - start);
                                stream.Flush();
                                conn.Client.Shutdown(SocketShutdown.Send);
                                stream.ReadByte();
                                return;
                            }
                            var answer = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\ncontent-type: " + _media +
                                "\r\ncontent-length: " + _file.Length + "\r\netag: \"cut1\"\r\nconnection: close\r\n\r\n");
                            stream.Write(answer);
                            stream.Write(_file, 0, _cut);
                            stream.Flush();
                            conn.Client.Shutdown(SocketShutdown.Both);
                        }
                        catch (Exception)
                        {
                        }
                    }
                });
            }
        }

        public void Dispose() => _listener.Stop();
    }

    // A raw socket answering the whole of a file at once.
    private sealed class Whole : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        public readonly string Base;

        public Whole(byte[] file, string media)
        {
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Task.Run(() =>
            {
                while (true)
                {
                    TcpClient conn;
                    try
                    {
                        conn = _listener.AcceptTcpClient();
                    }
                    catch (Exception)
                    {
                        return;
                    }
                    Task.Run(() =>
                    {
                        using (conn)
                        {
                            try
                            {
                                var stream = conn.GetStream();
                                var head = new StringBuilder();
                                while (!head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
                                {
                                    var b = stream.ReadByte();
                                    if (b < 0)
                                    {
                                        return;
                                    }
                                    head.Append((char)b);
                                }
                                stream.Write(Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\ncontent-type: " + media +
                                    "\r\ncontent-length: " + file.Length + "\r\nconnection: close\r\n\r\n"));
                                stream.Write(file);
                                stream.Flush();
                                conn.Client.Shutdown(SocketShutdown.Send);
                                stream.ReadByte();
                            }
                            catch (Exception)
                            {
                            }
                        }
                    });
                }
            });
        }

        public void Dispose() => _listener.Stop();
    }

    // A raw socket that writes what a callback has for a request's path, and then
    // holds the connection.
    private sealed class Odd : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly List<TcpClient> _held = new();
        public readonly string Base;

        public Odd(Func<string, byte[]> says, Func<string, bool> ends)
        {
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Task.Run(() =>
            {
                while (true)
                {
                    try
                    {
                        var conn = _listener.AcceptTcpClient();
                        lock (_held)
                        {
                            _held.Add(conn);
                        }
                        Task.Run(() =>
                        {
                            var head = new byte[65536];
                            var n = conn.GetStream().Read(head, 0, head.Length);
                            var path = Encoding.Latin1.GetString(head, 0, n).Split(' ')[1];
                            conn.GetStream().Write(says(path));
                            if (ends(path))
                            {
                                conn.Client.Shutdown(SocketShutdown.Send);
                            }
                        });
                    }
                    catch (Exception)
                    {
                        return;
                    }
                }
            });
        }

        public void Dispose()
        {
            _listener.Stop();
            lock (_held)
            {
                _held.ForEach(conn => conn.Dispose());
            }
        }
    }

    private static ProjectNameSDK Live(string base_, Dictionary<string, object?>? opts = null)
    {
        var binary = new Dictionary<string, object?> { ["active"] = true };
        foreach (var kv in opts ?? new Dictionary<string, object?>())
        {
            binary[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(Map(("base", base_), ("auth", Map(("active", false))), ("feature", Map(("binary", binary))))));
    }

    private static List<Case> TransportCases(List<Slot> reads, List<Slot> writes, List<Slot> multiparts)
    {
        var out_ = new List<Case>();
        void Add(string name, Action run) => out_.Add(new Case(name, _ => run()));
        var file = Encoding.ASCII.GetBytes("FILE-" + new string('x', 995));

        if (0 < reads.Count)
        {
            var read = reads[0];
            var media = MediaOf(read);
            Dictionary<string, string> T(params (string, string)[] extra) => Typed(media, extra);
            var big = new byte[1048576];
            for (var i = 0; i < big.Length; i++)
            {
                big[i] = (byte)((i * 31) & 255);
            }

            if (Has("stream"))
            {
                Add("H23: a body closed early under a slow reader fails the call, not the process", () =>
                {
                    using var cut = new Cutting(big, media, 200000);
                    var (_, h) = HandleOf(Live(cut.Base), read);
                    long taken = 0;
                    var err = RefusedAs("binary_truncated", () => h.Pipe((Action<byte[]>)(chunk =>
                    {
                        taken += chunk.Length;
                        Thread.Sleep(15);
                    })));
                    Check(taken < big.Length, "took " + taken);
                });
            }

            if (Has("fs"))
            {
                Add("H23: a body closed early fails a save and leaves nothing behind", () =>
                {
                    using var cut = new Cutting(big, media, 200000);
                    var dir = Tmpdir();
                    var (_, h) = HandleOf(Live(cut.Base, Map(("attempts", 1))), read);
                    RefusedAs("binary_truncated", () => h.Save(Path.Combine(dir, "x.bin")));
                    Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
                });
            }

            if (Has("fs") && Has("resume"))
            {
                Add("H23: a body closed early is asked again from where it stopped, and completes", () =>
                {
                    using var cut = new Cutting(big, media, 200000);
                    var dest = Path.Combine(Tmpdir(), "resumed.bin");
                    var (_, h) = HandleOf(Live(cut.Base), read);
                    h.Save(dest);
                    List<string> asked;
                    lock (cut.Asked)
                    {
                        asked = cut.Asked.ToList();
                    }
                    Check(2 == asked.Count && "" == asked[0], Text(asked));
                    Check(0 < long.Parse(asked[1]) && long.Parse(asked[1]) <= 200000, Text(asked));
                    Check(Sha("sha-256", File.ReadAllBytes(dest)) == Sha("sha-256", big), "the file differs");
                });
            }

            if (Present("netsim"))
            {
                Add("H38: a simulated body fault touches a transfer and nothing else", () =>
                {
                    var s = new Script((url, _, _) => url.EndsWith("/json", StringComparison.Ordinal)
                        ? Map(("status", 200), ("statusText", "OK"),
                            ("headers", Map(("content-type", "application/json"))),
                            ("json", (Func<object?>)(() => Map(("name", "whole")))),
                            ("body", Encoding.UTF8.GetBytes("{\"name\":\"whole\"}")))
                        : Answer(200, T(), file));
                    var sdk = Via(s, null, Map(("netsim", Map(("active", true), ("body", Map(
                        ("cut", Map(("after", 10))), ("corrupt", Map(("at", 2)))))))));
                    var res = sdk.Direct(Map(("path", "json")));
                    Check(Equals(true, res["ok"]) && Text(res["data"]) == "{\"name\":\"whole\"}", Text(res));
                    var (_, h) = HandleOf(sdk, read);
                    RefusedAs("binary_truncated", () => h.Bytes());
                    Check(h.Bytes().SequenceEqual(file), "the next read is not whole");
                });
            }

            Add("H28: a suffix range is answered whole, or refused", () =>
            {
                var near = new Script((_, _, _) => Answer(206, T(("content-range", "bytes 998-999/1000"),
                    ("content-length", "2")), file[..2]));
                var (_, h) = HandleOf(Via(near), read);
                RefusedAs("binary_truncated", () => h.Bytes(Map(("range", Map(("last", 100))))));
                var shorter = new Script((_, _, _) => Answer(206, T(("content-range", "bytes 0-69/70"),
                    ("content-length", "70")), file[..70]));
                var (_, h2) = HandleOf(Via(shorter), read);
                Check(h2.Bytes(Map(("range", Map(("last", 100))))).SequenceEqual(file[..70]), "the whole shorter file");
            });

            Add("H30: the idle limit times the network, not a reader that waits", () =>
            {
                var body = new byte[200000];
                using var whole = new Whole(body, media);
                var opts = Map(("idle", 1000));
                if (Has("stream"))
                {
                    // Each reader waits once, half as long again as the limit;
                    // the three run side by side.
                    const int wait = 1500;
                    var hs = Enumerable.Range(0, 3).Select(_ => HandleOf(Live(whole.Base, opts), read).H).ToArray();
                    void Streamed()
                    {
                        using var reader = hs[0].Stream();
                        var buf = new byte[65536];
                        long got = 0;
                        while (true)
                        {
                            var n = reader.Read(buf, 0, buf.Length);
                            if (0 == n)
                            {
                                break;
                            }
                            if (0 == got)
                            {
                                Thread.Sleep(wait);
                            }
                            got += n;
                        }
                        Check(body.Length == got, "stream took " + got);
                    }
                    void Piped()
                    {
                        long took = 0;
                        hs[1].Pipe((Action<byte[]>)(chunk =>
                        {
                            if (0 == took)
                            {
                                Thread.Sleep(wait);
                            }
                            took += chunk.Length;
                        }));
                        Check(body.Length == took, "pipe took " + took);
                    }
                    void Unread()
                    {
                        using var reader = hs[2].Stream();
                        Thread.Sleep(wait);
                        using var all = new MemoryStream();
                        reader.CopyTo(all);
                        Check(body.Length == all.Length, "unread stream took " + all.Length);
                    }
                    var runs = new Action[] { Streamed, Piped, Unread }
                        .Select(run => Task.Factory.StartNew(run, CancellationToken.None,
                            TaskCreationOptions.LongRunning, TaskScheduler.Default))
                        .ToArray();
                    try
                    {
                        Task.WaitAll(runs);
                    }
                    catch (AggregateException)
                    {
                    }
                    foreach (var run in runs)
                    {
                        run.GetAwaiter().GetResult();
                    }
                }
                else
                {
                    var (_, h) = HandleOf(Live(whole.Base, opts), read);
                    Check(body.Length == h.Bytes().Length, "bytes");
                }
            });

            Add("a refusal keeps its status and a redirect is followed, whatever becomes of their text", () =>
            {
                static byte[] Say(string status, string headers, byte[] text) => Encoding.ASCII.GetBytes(
                    "HTTP/1.1 " + status + "\r\nconnection: close\r\ncontent-type: " + headers + "\r\n\r\n").Concat(text).ToArray();
                static string Coded(byte[] text) =>
                    "application/json\r\ncontent-encoding: gzip\r\ncontent-length: " + text.Length;
                var why = Encoding.ASCII.GetBytes("{\"why\":\"held\"}");
                using var zipped = new MemoryStream();
                using (var zip = new GZipStream(zipped, CompressionMode.Compress, true))
                {
                    zip.Write(why);
                }
                // What states no length has no end either.
                using var odd = new Odd(path => path.Split('/')[1] switch
                {
                    "open" => Say("403 Forbidden", "application/json", why),
                    "cut" => Say("403 Forbidden", "application/json\r\ncontent-length: 99", why),
                    "coded" => Say("403 Forbidden", Coded(zipped.ToArray()), zipped.ToArray()),
                    "false" => Say("403 Forbidden", Coded(why), why),
                    "moved" => Say("302 Found", "application/json\r\nlocation: /file", why),
                    _ => Say("200 OK", media + "\r\ncontent-length: 4", Encoding.ASCII.GetBytes("FILE")),
                }, path => path.StartsWith("/cut", StringComparison.Ordinal));
                byte[] Reads(string path, int limit) =>
                    HandleOf(Live(odd.Base + path, Map(("connect", limit), ("idle", limit))), read).H.Bytes();
                void Refuses(string what, string body, Func<byte[]> reads)
                {
                    var err = RefusedAs("request_status", () => reads());
                    var said = Text((err.ResultVal as Dictionary<string, object?>)?.GetValueOrDefault("body"));
                    Check(403 == err.Status && body == said, what + ": " + err.Status + " " + said);
                }
                var held = Encoding.ASCII.GetString(why);
                foreach (var (path, body) in new[] { ("/open", held), ("/cut", held), ("/coded", held), ("/false", "null") })
                {
                    Refuses(path, body, () => Reads(path, 1000));
                }
                var broken = new Script((_, _, _) =>
                    Answer(403, new() { ["content-type"] = "application/json" }, new Failing(why)));
                Refuses("a supplied fetch", held, () => HandleOf(Via(broken), read).H.Bytes());
                var began = System.Diagnostics.Stopwatch.StartNew();
                Check("FILE" == Encoding.ASCII.GetString(Reads("/moved", 20000)), "the redirect");
                Check(began.ElapsedMilliseconds < 10000, "followed after " + began.ElapsedMilliseconds + " ms");
            });

            Add("A11: a redirect's body is closed, followed or refused", () =>
            {
                var hopped = new Counted(10, 100);
                var s = new Script((_, _, n) => 1 == n
                    ? Answer(302, T(("location", "/next")), hopped)
                    : Answer(200, T(), file));
                var (_, h) = HandleOf(Via(s), read);
                Check(h.Bytes().SequenceEqual(file), "the followed answer");
                Check(hopped.Seen().Closed, "a followed redirect's body was left open");
                var refused = new Counted(10, 100);
                var r = new Script((_, _, _) => Answer(302, T(("location", "http://elsewhere.test/x")), refused));
                var (_, hr) = HandleOf(Via(r), read);
                RefusedAs("binary_redirect_refused", () => hr.Bytes());
                Check(refused.Seen().Closed, "a refused redirect's body was left open");
            });
        }

        var posted = multiparts.FirstOrDefault(m => "POST" == MethodOf(m));
        if (posted != null)
        {
            var field = ((posted.Point["body"] as Dictionary<string, object?>)!["fields"] as List<object?>)!
                .OfType<Dictionary<string, object?>>().First(f => f.GetValueOrDefault("binary") is true);
            Add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", () =>
            {
                var part = Encoding.ASCII.GetBytes("PART-" + new string('p', 95));
                foreach (var status in new[] { 307, 308 })
                {
                    var s = new Script((_, _, n) => 1 == n
                        ? JsonAnswer(status, "{}", new Dictionary<string, string> { ["location"] = "/moved" })
                        : JsonAnswer(200, "{\"id\":\"p1\"}"))
                    {
                        Drain = true,
                    };
                    RunOp(Via(s), posted, Map(((string)field["name"]!, BinarySource.Bytes(part, "p.bin"))));
                    Check(2 == s.Count && s.Calls[1].Url.EndsWith("/moved", StringComparison.Ordinal) && 0 < s.Calls[1].Size &&
                        s.Calls[0].Size == s.Calls[1].Size, status + ": " + s.Count + " request(s)");
                    foreach (var location in new string?[] { "https://elsewhere.test/moved", null })
                    {
                        var r = new Script((_, _, _) => JsonAnswer(status, "{}", location == null
                            ? null : new Dictionary<string, string> { ["location"] = location }))
                        {
                            Drain = true,
                        };
                        RefusedAs("binary_redirect_refused", () =>
                            RunOp(Via(r), posted, Map(((string)field["name"]!, BinarySource.Bytes(part, "p.bin")))));
                        Check(1 == r.Count, status + " " + location + ": " + r.Count + " request(s)");
                    }
                }
            });
        }

        if (0 < writes.Count)
        {
            var write = writes[0];
            Add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails", () =>
            {
                var content = Encoding.ASCII.GetBytes("BODY-" + new string('b', 95));
                foreach (var status in new[] { 307, 308 })
                {
                    var s = new Script((_, _, n) => 1 == n
                        ? JsonAnswer(status, "{}", new Dictionary<string, string> { ["location"] = "/moved" })
                        : JsonAnswer(200, "{\"id\":\"p1\"}"))
                    {
                        Drain = true,
                    };
                    RunOp(Via(s), write, Map(("$body", BinarySource.Bytes(content))));
                    Check(2 == s.Count && content.Length == s.Calls[1].Size, status + ": " + s.Count + " request(s)");
                    foreach (var location in new string?[] { "https://elsewhere.test/moved", null })
                    {
                        var r = new Script((_, _, _) => JsonAnswer(status, "{}", location == null
                            ? null : new Dictionary<string, string> { ["location"] = location }))
                        {
                            Drain = true,
                        };
                        RefusedAs("binary_redirect_refused", () =>
                            RunOp(Via(r), write, Map(("$body", BinarySource.Bytes(content)))));
                        Check(1 == r.Count, status + " " + location + ": " + r.Count + " request(s)");
                    }
                }
            });
        }
        return out_;
    }

    private void RunBlock(string block, List<Case> cases)
    {
        var failures = new List<string>();
        var uncaught = new List<string>();
        UnhandledExceptionEventHandler watch = (_, e) =>
        {
            lock (uncaught)
            {
                uncaught.Add(e.ExceptionObject.ToString() ?? "");
            }
        };
        AppDomain.CurrentDomain.UnhandledException += watch;
        try
        {
            foreach (var kase in cases)
            {
                try
                {
                    kase.Run(null!);
                    _out.WriteLine("ok " + kase.Name);
                }
                catch (Exception err)
                {
                    failures.Add(kase.Name + ": " + Unwrapped(err));
                }
            }
        }
        finally
        {
            AppDomain.CurrentDomain.UnhandledException -= watch;
            Sweep();
        }
        lock (uncaught)
        {
            failures.AddRange(uncaught.Select(u => "uncaught: " + u));
        }

        var line = "binary: " + block + " ran " + cases.Count + " case(s), " + failures.Count + " failed";
        Console.WriteLine(line);
        _out.WriteLine(line);
        foreach (var failure in failures)
        {
            Console.WriteLine("FAILED " + failure);
            _out.WriteLine("FAILED " + failure);
        }
        Assert.Empty(failures);
    }

    [Fact]
    public void TheHardeningRulesHold()
    {
        if (Nothing() || Lacking("hardening", NoSlotButSessions()))
        {
            return;
        }
        var (read, write, multipart) = Slots();
        RunBlock("hardening", HardeningCases(read, write, multipart));
    }

    [Fact]
    public void TheTransportRulesHold()
    {
        if (Nothing() || Lacking("transport", NoSlotButSessions()))
        {
            return;
        }
        var (read, write, multipart) = Slots();
        RunBlock("transport", TransportCases(read, write, multipart));
    }
}
