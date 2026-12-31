// A Save() that survives a broken body, against a listener that cuts its
// answers, changes the file between attempts or lies about a range, and
// against the test feature's store and its simulated body faults.

using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;

using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;

namespace ProjectNameSdk.Test;

public partial class BinaryTest
{
    private const int ResumeSize = 70000;

    private sealed class ResumePlan
    {
        public Queue<int> Cuts = new();
        public int Version = 1;
        public bool Weak;
        public bool NoRange;
        public bool Lie;
        public int? RetagAfter;
        public bool Unsized;
        public int ShortRange;
        public int? StarShort;
        public bool NoDigest;
    }

    private static byte[] Version(int v)
    {
        var buf = new byte[ResumeSize];
        for (var i = 0; i < ResumeSize; i++)
        {
            buf[i] = (byte)((i * 7 + v * 31) & 255);
        }
        return buf;
    }

    // One file per version, served one connection at a time: a request's
    // plan is read whole when it arrives, and the next request is not
    // accepted before this one is answered and closed.
    private sealed class Resumable : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly string _media;
        private readonly object _lock = new();
        private ResumePlan _plan = new();
        private readonly List<Dictionary<string, string>> _gets = new();
        public readonly string Base;

        public Resumable(string media)
        {
            _media = media;
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            new Thread(Serve) { IsBackground = true }.Start();
        }

        public void Reset(ResumePlan plan)
        {
            lock (_lock)
            {
                _plan = plan;
                _gets.Clear();
            }
        }

        public List<Dictionary<string, string>> Gets
        {
            get
            {
                lock (_lock)
                {
                    return _gets.ToList();
                }
            }
        }

        public void Dispose() => _listener.Stop();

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
                using (conn)
                {
                    try
                    {
                        Handle(conn);
                    }
                    catch (Exception)
                    {
                    }
                }
            }
        }

        private void Handle(TcpClient conn)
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
            var headers = new Dictionary<string, string>();
            foreach (var line in head.ToString().Split("\r\n").Skip(1))
            {
                var colon = line.IndexOf(':');
                if (0 < colon)
                {
                    headers[line.Substring(0, colon).Trim().ToLowerInvariant()] = line.Substring(colon + 1).Trim();
                }
            }

            int version;
            bool weak, norange, lie, unsized, nodigest;
            int shortRange;
            int? starShort, cut;
            lock (_lock)
            {
                _gets.Add(headers);
                if (_plan.RetagAfter is { } after && after < _gets.Count)
                {
                    _plan.Version = 2;
                }
                version = _plan.Version;
                weak = _plan.Weak;
                norange = _plan.NoRange;
                lie = _plan.Lie;
                unsized = _plan.Unsized;
                nodigest = _plan.NoDigest;
                shortRange = _plan.ShortRange;
                starShort = _plan.StarShort;
                cut = 0 < _plan.Cuts.Count ? _plan.Cuts.Dequeue() : null;
            }

            var body = Version(version);
            var tag = (weak ? "W/" : "") + "\"r" + version + "\"";
            var lines = new List<string>
            {
                "content-type: " + _media, "etag: " + tag, "accept-ranges: bytes", "connection: close",
            };
            if (!nodigest)
            {
                lines.Add("repr-digest: " + Sha("sha-256", body));
            }
            var range = Regex.Match(headers.GetValueOrDefault("range") ?? "", "^bytes=(\\d+)-(\\d*)$");
            var ifRange = headers.GetValueOrDefault("if-range");
            var honour = range.Success && !norange && (ifRange == null || ifRange == tag);
            var status = "200 OK";
            var part = body;
            var star = false;
            if (honour || (lie && range.Success))
            {
                var start = int.Parse(range.Groups[1].Value);
                var end = ("" == range.Groups[2].Value ? ResumeSize - 1 : int.Parse(range.Groups[2].Value)) - shortRange;
                part = body[start..(end + 1)];
                status = "206 Partial Content";
                star = starShort != null;
                if (star)
                {
                    lock (_lock)
                    {
                        _plan.StarShort = null;
                    }
                }
                lines.Add("content-range: bytes " + start + "-" + end + "/" + (star ? "*" : ResumeSize.ToString()));
                if (starShort is { } short_)
                {
                    part = part[..(part.Length - short_)];
                }
            }
            // A body of no declared length is chunked, as Node sends one: a
            // reset ends a close-delimited body as if it were whole in .NET.
            var chunked = star || (unsized && "200 OK" == status);
            lines.Add(chunked ? "transfer-encoding: chunked" : "content-length: " + part.Length);
            stream.Write(Encoding.ASCII.GetBytes("HTTP/1.1 " + status + "\r\n" + string.Join("\r\n", lines) +
                "\r\n\r\n"));
            if (chunked && 0 < part.Length)
            {
                stream.Write(Encoding.ASCII.GetBytes(part.Length.ToString("x") + "\r\n"));
            }
            if (cut is { } n)
            {
                stream.Write(part, 0, Math.Min(n, part.Length));
                stream.Flush();
                Thread.Sleep(20);
                conn.Client.LingerState = new LingerOption(true, 0);
                return;
            }
            stream.Write(part);
            if (chunked)
            {
                stream.Write(Encoding.ASCII.GetBytes((0 < part.Length ? "\r\n" : "") + "0\r\n\r\n"));
            }
            stream.Flush();
            conn.Client.Shutdown(SocketShutdown.Send);
            stream.ReadByte();
        }
    }

    private static string[] Partials(string dir) => Entries(dir).Where(f => f.EndsWith(".part", StringComparison.Ordinal)).ToArray();

    private static Dictionary<string, object?> With(Dictionary<string, object?> token, string key, object? value)
    {
        var out_ = new Dictionary<string, object?>(token)
        {
            [key] = value,
        };
        return out_;
    }

    private static Dictionary<string, object?> ProgressInto(List<Dictionary<string, object?>> seen) =>
        Progress(p =>
        {
            lock (seen)
            {
                seen.Add(p);
            }
        });

    private static List<(string Name, Action<Resumable> Run)> ResumeCases(Slot read)
    {
        var out_ = new List<(string, Action<Resumable>)>();
        void Add(string name, Action<Resumable> run) => out_.Add((name, run));
        string Range(Dictionary<string, string> get) => get.GetValueOrDefault("range") ?? "";

        if (Has("fs") && Has("resume"))
        {
            Add("a cut body is asked again from where it stopped, If-Range on its validator", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 1000 }) });
                var (_, h) = HandleOf(Live(net.Base), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                var seen = new List<Dictionary<string, object?>>();
                h.Save(file, null, ProgressInto(seen));
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
                var gets = net.Gets;
                Check(2 == gets.Count, gets.Count + " requests");
                Check("bytes=1000-" + (ResumeSize - 1) == Range(gets[1]), Range(gets[1]));
                Check("\"r1\"" == gets[1].GetValueOrDefault("if-range"), Text(gets[1]));
                var last = seen[^1];
                Check(Equals(70000L, last["count"]) && Equals(2L, last["attempt"]) && Equals(false, last["restarted"]),
                    Text(last));
                Check(0 == Partials(Path.GetDirectoryName(file)!).Length, "a partial was left");
            });

            Add("three cuts at different offsets still make one whole file", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 500, 20000, 9000 }) });
                var (_, h) = HandleOf(Live(net.Base), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                h.Save(file);
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
                var gets = net.Gets;
                Check(4 == gets.Count, gets.Count + " requests");
                Check(gets.Skip(1).Select(Range).SequenceEqual(new[]
                    { "bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999" }), Text(gets));
            });

            Add("a server that ignores the range restarts the file from zero, and says so", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 4000 }), NoRange = true });
                var (_, h) = HandleOf(Live(net.Base), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                var seen = new List<Dictionary<string, object?>>();
                h.Save(file, null, ProgressInto(seen));
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
                Check(Equals(true, seen[^1]["restarted"]), Text(seen[^1]));
            });

            Add("a file that changes between attempts is never joined: it restarts whole", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 30000 }), RetagAfter = 1 });
                var (_, h) = HandleOf(Live(net.Base), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                h.Save(file);
                Check(File.ReadAllBytes(file).SequenceEqual(Version(2)), "the file is not version 2");
                Check("\"r1\"" == net.Gets[1].GetValueOrDefault("if-range"), Text(net.Gets[1]));
            });

            Add("with restart: false a changed file fails binary_changed, and leaves nothing", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 30000 }), RetagAfter = 1 });
                var (_, h) = HandleOf(Live(net.Base, Map(("restart", false))), read);
                var dir = Tmpdir();
                RefusedAs("binary_changed", () => h.Save(Path.Combine(dir, "r.bin")));
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("a server that answers a resume with another version is refused", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 30000 }), RetagAfter = 1, Lie = true });
                var (_, h) = HandleOf(Live(net.Base), read);
                var dir = Tmpdir();
                RefusedAs("binary_truncated", () => h.Save(Path.Combine(dir, "r.bin")));
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("a cut body of no declared length takes its length from the resume", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 1000 }), Unsized = true });
                var (_, h) = HandleOf(Live(net.Base), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                var seen = new List<Dictionary<string, object?>>();
                h.Save(file, null, ProgressInto(seen));
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
                Check("bytes=1000-" == Range(net.Gets[1]), Range(net.Gets[1]));
                Check(Equals((long)ResumeSize, seen[^1]["total"]), Text(seen[^1]));
            });

            Add("a resume of no declared length that stops short of the file is refused", net =>
            {
                net.Reset(new ResumePlan
                {
                    Cuts = new Queue<int>(new[] { 1000 }), Unsized = true, ShortRange = 100, NoDigest = true,
                });
                var (_, h) = HandleOf(Live(net.Base), read);
                var dir = Tmpdir();
                RefusedAs("binary_truncated", () => h.Save(Path.Combine(dir, "r.bin")));
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("a resume of unknown total is held to its own range, and asked again", net =>
            {
                net.Reset(new ResumePlan
                {
                    Cuts = new Queue<int>(new[] { 1000 }), Unsized = true, StarShort = 2000, NoDigest = true,
                });
                var (_, h) = HandleOf(Live(net.Base), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                h.Save(file);
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
                Check(net.Gets.Skip(1).Select(Range).SequenceEqual(new[]
                    { "bytes=1000-", "bytes=" + (ResumeSize - 2000) + "-" + (ResumeSize - 1) }), Text(net.Gets));
            });

            Add("a weak validator means no resume: one request, and the failure is final", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 1000 }), Weak = true });
                var (_, h) = HandleOf(Live(net.Base), read);
                var dir = Tmpdir();
                Refused(() => h.Save(Path.Combine(dir, "r.bin"), Map(("keepPartial", true))));
                Check(1 == net.Gets.Count, net.Gets.Count + " requests");
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
                Check(h.Token() == null, Text(h.Token()));
            });

            Add("the attempts option bounds the loop", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 100, 100, 100, 100 }) });
                var (_, h) = HandleOf(Live(net.Base, Map(("attempts", 3))), read);
                var dir = Tmpdir();
                Refused(() => h.Save(Path.Combine(dir, "r.bin")));
                Check(3 == net.Gets.Count, net.Gets.Count + " requests");
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            if (Has("digest"))
            {
                Add("the digest is verified over the whole resumed file", net =>
                {
                    net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 33333 }) });
                    var (_, h) = HandleOf(Live(net.Base), read);
                    h.Save(Path.Combine(Tmpdir(), "r.bin"));
                    var digest = DigestOf(h);
                    Check("sha-256".Equals(digest?["algorithm"]) && Equals(true, digest?["verified"]), Text(h.Info()));
                });
            }

            Add("a kept partial resumes in another client from its token", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 5000 }) });
                var dir = Tmpdir();
                var file = Path.Combine(dir, "r.bin");
                var (_, first) = HandleOf(Live(net.Base, Map(("attempts", 1))), read);
                Refused(() => first.Save(file, Map(("keepPartial", true))));
                var token = first.Token()!;
                Check(Equals(5000L, token["offset"]) && Equals(70000L, token["size"]) && "\"r1\"".Equals(token["etag"]),
                    Text(token));
                Check(!Text(token).Contains(dir), "the token names a path");
                Check(1 == Partials(dir).Length, string.Join(",", Entries(dir)));

                var (_, other) = HandleOf(Live(net.Base), read);
                foreach (var bad in new[] { With(token, "slot", "other"), With(token, "offset", 4000L),
                    With(token, "etag", "W/\"r1\""), With(token, "part", "../x.part") })
                {
                    RefusedAs("binary_resume_invalid", () => other.Save(file, Map(("resume", bad))));
                }
                Check(1 == net.Gets.Count, net.Gets.Count + " requests");
                other.Save(file, Map(("resume", token)));
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
                Check("bytes=5000-69999" == Range(net.Gets[1]), Range(net.Gets[1]));
                Check("\"r1\"" == net.Gets[1].GetValueOrDefault("if-range"), Text(net.Gets[1]));
                Check(0 == Partials(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("a token leaves out what of the match holds itself", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 5000 }) });
                IBinaryHandle Ringed(Dictionary<string, object?>? opts)
                {
                    var (ent, h) = HandleOf(Live(net.Base, opts), read);
                    var match = (Dictionary<string, object?>)ent.Match()!;
                    var ring = new Dictionary<string, object?>();
                    ring["self"] = ring;
                    match["ring"] = ring;
                    ent.Match(match);
                    return h;
                }
                var file = Path.Combine(Tmpdir(), "r.bin");
                var first = Ringed(Map(("attempts", 1)));
                Refused(() => first.Save(file, Map(("keepPartial", true))));
                var token = first.Token()!;
                Check(token["match"] is Dictionary<string, object?> kept && !kept.ContainsKey("ring"), "the token holds it");
                Ringed(null).Save(file, Map(("resume", token)));
                Check(File.ReadAllBytes(file).SequenceEqual(Version(1)), "the file differs");
            });

            if (Has("stream"))
            {
                Add("Stream() is not resumed: a cut stream fails once", net =>
                {
                    net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 1000 }) });
                    var (_, h) = HandleOf(Live(net.Base), read);
                    Refused(() =>
                    {
                        using var reader = h.Stream();
                        reader.CopyTo(Stream.Null);
                    });
                    Check(1 == net.Gets.Count, net.Gets.Count + " requests");
                });
            }
        }
        else if (Has("fs"))
        {
            Add("without the resume plugin a cut save fails once, and a token is refused", net =>
            {
                net.Reset(new ResumePlan { Cuts = new Queue<int>(new[] { 1000 }) });
                var (_, h) = HandleOf(Live(net.Base), read);
                var dir = Tmpdir();
                Refused(() => h.Save(Path.Combine(dir, "r.bin"), Map(("keepPartial", true))));
                Check(1 == net.Gets.Count, net.Gets.Count + " requests");
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
                var err = RefusedAs("binary_feature_inactive", () => h.Save(Path.Combine(dir, "r.bin"),
                    Map(("resume", Map(("binary$", "resume"))))));
                Check(err.Message.Contains("resume plugin"), err.Message);
            });
        }

        // The same loop against the store and its simulated faults: no socket.
        if (Has("fs") && Has("resume"))
        {
            var seed = Version(3);
            var media = MediaOf(read);
            // The seed is handed over as memory, never as a list the options
            // merge would walk byte by byte.
            ProjectNameSDK Stored(Dictionary<string, object?> net) => ProjectNameSDK.TestSDK(Map(
                ("entity", Map((read.Entity, Map(("p1", Params(read.Point)))))),
                ("binary", Map((read.Entity, Map(("p1", Map(("" == read.Name ? "$body" : read.Name,
                    Map(("data", new ReadOnlyMemory<byte>(seed)), ("type", media))))))))),
                ("net", net)), TestRunner.AtPath(Map(("feature", Map(("binary", Map(("active", true))))))));

            Add("offline: a cut in the store's answer is resumed to the whole file", _ =>
            {
                var (_, h) = HandleOf(Stored(Map(("body", Map(("cut", Map(("after", 12345), ("times", 2))))))), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                h.Save(file);
                Check(File.ReadAllBytes(file).SequenceEqual(seed), "the file differs");
                if (Has("digest"))
                {
                    Check(Equals(true, DigestOf(h)?["verified"]), Text(h.Info()));
                }
            });

            if (Has("digest"))
            {
                Add("offline: a corrupt byte fails the digest, and nothing is kept", _ =>
                {
                    var (_, h) = HandleOf(Stored(Map(("body", Map(("corrupt", Map(("at", 777))))))), read);
                    var dir = Tmpdir();
                    RefusedAs("binary_digest_mismatch", () => h.Save(Path.Combine(dir, "r.bin"),
                        Map(("keepPartial", true))));
                    Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
                });
            }

            Add("offline: a stall shorter than the idle limit is waited through", _ =>
            {
                var slept = new List<int>();
                var (_, h) = HandleOf(Stored(Map(("sleep", (Action<int>)(ms => slept.Add(ms))),
                    ("body", Map(("stall", Map(("after", 100), ("ms", 5))))))), read);
                var file = Path.Combine(Tmpdir(), "r.bin");
                h.Save(file);
                Check(File.ReadAllBytes(file).SequenceEqual(seed), "the file differs");
                Check(slept.SequenceEqual(new[] { 5 }), Text(slept));
            });
        }
        return out_;
    }

    [Fact]
    public void TheResumeRulesHold()
    {
        if (Nothing() || Lacking("resume", NoRead()))
        {
            return;
        }
        var (reads, _, _) = Slots();
        var cases = 0 < reads.Count ? ResumeCases(reads[0]) : new List<(string, Action<Resumable>)>();
        var failures = new List<string>();
        using var net = new Resumable(0 < reads.Count ? MediaOf(reads[0]) : "application/octet-stream");
        try
        {
            foreach (var (name, run) in cases)
            {
                net.Reset(new ResumePlan());
                try
                {
                    run(net);
                    _out.WriteLine("ok " + name);
                }
                catch (Exception err)
                {
                    failures.Add(name + ": " + Unwrapped(err));
                }
            }
        }
        finally
        {
            Sweep();
        }

        var line = "binary: resume ran " + cases.Count + " case(s), " + failures.Count + " failed";
        Console.WriteLine(line);
        _out.WriteLine(line);
        foreach (var failure in failures)
        {
            Console.WriteLine("FAILED " + failure);
            _out.WriteLine("FAILED " + failure);
        }
        Assert.True(0 < cases.Count || 0 == reads.Count || !Has("fs"), "no resume case was built");
        Assert.Empty(failures);
    }
}
