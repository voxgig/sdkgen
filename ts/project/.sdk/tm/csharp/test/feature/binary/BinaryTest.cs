// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity.

using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk;
using ProjectNameSdk.Feature;

namespace ProjectNameSdk.Test;

public partial class BinaryTest
{
    private readonly ITestOutputHelper _out;

    public BinaryTest(ITestOutputHelper output)
    {
        _out = output;
    }

    private const string Etag = "\"v1\"";
    private const int Size = 70000;

    private static readonly Encoding Latin1 = Encoding.Latin1;

    private sealed record Arrived(string Method, string Url, Dictionary<string, string> Headers, byte[] Body);

    internal sealed record Slot(string Entity, MethodInfo Accessor, string Name, string Op,
        Dictionary<string, object?> Point);

    private sealed record Case(string Name, Action<Listener> Run);

    private sealed class Failed : Exception
    {
        public Failed(string message) : base(message) { }
    }

    private static void Check(bool ok, string message)
    {
        if (!ok)
        {
            throw new Failed(message);
        }
    }

    // The plugins this SDK was generated with.
    private static readonly List<object?> Plugins = SdkConfig.FeaturePlugins("binary");

    internal static bool Has(string plugin) => plugin switch
    {
        "stream" => Plugins.Any(p => p is IBinaryStreamPlugin),
        "fs" => Plugins.Any(p => p is IBinaryFsPlugin),
        "digest" => Plugins.Any(p => p is IBinaryDigestPlugin),
        "resume" => Plugins.Any(p => p is IBinaryResumePlugin),
        "indirect" => Plugins.Any(p => p is IBinaryIndirectPlugin),
        "session-parts" => Plugins.Any(p => p is IBinaryPartsPlugin),
        _ => Plugins.Any(p => (p as IBinarySessionDialect)?.Name == plugin || (p as IBinaryLinkDialect)?.Name == plugin),
    };

    // A loopback origin serving a generated file per path, with the faults a case asks for.
    private sealed class Listener : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly Dictionary<string, byte[]> _files = new();
        private readonly ManualResetEventSlim _stop = new();

        public readonly string Base;
        public readonly List<Arrived> Arrivals = new();
        public readonly Dictionary<string, Dictionary<string, object?>> Points = new();
        public string? Fault;
        public string FileName = "take.bin";

        public Listener()
        {
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Raw.Apart(Serve);
        }

        public void Dispose()
        {
            _stop.Set();
            _listener.Stop();
        }

        public void Reset()
        {
            lock (Arrivals)
            {
                Arrivals.Clear();
            }
            Fault = null;
            FileName = "take.bin";
        }

        public List<Arrived> Seen()
        {
            lock (Arrivals)
            {
                return Arrivals.ToList();
            }
        }

        public byte[] File(string url)
        {
            lock (_files)
            {
                if (!_files.TryGetValue(url, out var file))
                {
                    file = new byte[Size];
                    for (var i = 0; i < Size; i++)
                    {
                        file[i] = (byte)((i * 7 + url.Length) & 255);
                    }
                    _files[url] = file;
                }
                return file;
            }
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
                Raw.Apart(() =>
                {
                    using (conn)
                    {
                        try
                        {
                            Handle(conn.GetStream());
                        }
                        catch (IOException)
                        {
                        }
                        catch (ObjectDisposedException)
                        {
                        }
                    }
                });
            }
        }

        private static string Line(NetworkStream stream)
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

        private static byte[] Exactly(NetworkStream stream, int n)
        {
            var buf = new byte[n];
            for (var got = 0; got < n;)
            {
                var read = stream.Read(buf, got, n - got);
                if (read <= 0)
                {
                    break;
                }
                got += read;
            }
            return buf;
        }

        private void Handle(NetworkStream stream)
        {
            var first = Line(stream).Split(' ');
            var headers = new Dictionary<string, string>();
            for (var line = Line(stream); "" != line; line = Line(stream))
            {
                var colon = line.IndexOf(':');
                headers[line.Substring(0, colon).Trim().ToLowerInvariant()] = line.Substring(colon + 1).Trim();
            }
            var body = new MemoryStream();
            if ("chunked" == headers.GetValueOrDefault("transfer-encoding"))
            {
                for (var size = Convert.ToInt32(Line(stream), 16); 0 < size; size = Convert.ToInt32(Line(stream), 16))
                {
                    body.Write(Exactly(stream, size));
                    Line(stream);
                }
                Line(stream);
            }
            else if (int.TryParse(headers.GetValueOrDefault("content-length"), out var length))
            {
                body.Write(Exactly(stream, length));
            }
            var method = first[0];
            var url = (1 < first.Length ? first[1] : "").Split('?')[0];
            lock (Arrivals)
            {
                Arrivals.Add(new Arrived(method, url, headers, body.ToArray()));
            }

            if ("GET" != method)
            {
                var precondition = (headers.TryGetValue("if-match", out var im) && Etag != im) ||
                    "*" == headers.GetValueOrDefault("if-none-match");
                Answer(stream, precondition ? 412 : 200, new List<(string, string)>
                {
                    ("content-type", "application/json"),
                    ("etag", "\"v2\""),
                }, Encoding.UTF8.GetBytes(precondition ? "{\"error\":\"precondition\"}" : "{\"id\":\"p1\"}"));
                return;
            }

            var file = File(url);
            var media = Points.TryGetValue(url, out var point) &&
                (point.GetValueOrDefault("response") as Dictionary<string, object?>)?
                    .GetValueOrDefault("media") is string m ? m : "application/octet-stream";
            var fault = Fault;
            var name = FileName;
            var out_ = new List<(string, string)>
            {
                ("content-type", "wrongtype" == fault ? "text/html" : media),
                ("etag", Etag),
                ("accept-ranges", "bytes"),
                ("content-disposition", Regex.IsMatch(name, "^[\\x20-\\x7e]*$")
                    ? "attachment; filename=\"" + Regex.Replace(name, "[\"\\\\]", c => "\\" + c.Value) + "\""
                    : "attachment; filename*=UTF-8''" + Uri.EscapeDataString(name)),
            };
            if ("nodigest" != fault && "sha512" != fault)
            {
                out_.Add(("repr-digest", Sha("sha-256", "corrupt" == fault ? Encoding.UTF8.GetBytes("x") : file)));
            }
            if ("sha512" == fault)
            {
                out_.Add(("content-digest", Sha("sha-512", file)));
            }

            var range = Regex.Match(headers.GetValueOrDefault("range") ?? "", "^bytes=(\\d*)-(\\d*)$");
            if (range.Success && "norange" != fault)
            {
                var start = "" == range.Groups[1].Value ? Size - int.Parse(range.Groups[2].Value)
                    : int.Parse(range.Groups[1].Value);
                var end = "" == range.Groups[1].Value ? Size - 1
                    : Math.Min(int.Parse(range.Groups[2].Value), Size - 1);
                if ("badrange" == fault)
                {
                    start += 1;
                    end += 1;
                }
                out_.Add(("content-range", "bytes " + start + "-" + end + "/" + Size));
                Answer(stream, 206, out_, file.AsSpan(start, end - start + 1).ToArray());
                return;
            }

            if ("gzip" == fault)
            {
                var zipped = new MemoryStream();
                using (var gz = new GZipStream(zipped, CompressionLevel.Fastest, true))
                {
                    gz.Write(file);
                }
                out_.Add(("content-encoding", "gzip"));
                Answer(stream, 200, out_, zipped.ToArray());
                return;
            }

            if ("chunked" == fault)
            {
                Answer(stream, 200, out_, file, false);
                return;
            }

            if ("stall" == fault)
            {
                out_.Add(("content-length", Size.ToString()));
                Head(stream, 200, out_);
                stream.Write(file, 0, 1000);
                stream.Flush();
                _stop.Wait(TimeSpan.FromSeconds(20));
                return;
            }

            Answer(stream, 200, out_, file);
        }

        private static void Head(NetworkStream stream, int status, List<(string, string)> headers)
        {
            var head = new StringBuilder("HTTP/1.1 " + status + " X\r\n");
            foreach (var (k, v) in headers)
            {
                head.Append(k).Append(": ").Append(v).Append("\r\n");
            }
            head.Append("connection: close\r\n\r\n");
            var bytes = Latin1.GetBytes(head.ToString());
            stream.Write(bytes, 0, bytes.Length);
        }

        private static void Answer(NetworkStream stream, int status, List<(string, string)> headers, byte[] body,
            bool sized = true)
        {
            if (sized)
            {
                headers.Add(("content-length", body.Length.ToString()));
            }
            Head(stream, status, headers);
            stream.Write(body, 0, body.Length);
            stream.Flush();
        }
    }

    internal static string Sha(string alg, byte[] body)
    {
        var hash = "sha-512" == alg ? SHA512.HashData(body) : SHA256.HashData(body);
        return alg + "=:" + Convert.ToBase64String(hash) + ":";
    }

    internal static Dictionary<string, MethodInfo> Accessors(ProjectNameSDK client)
    {
        var out_ = new Dictionary<string, MethodInfo>();
        foreach (var m in typeof(ProjectNameSDK).GetMethods(BindingFlags.Public | BindingFlags.Instance))
        {
            if (!typeof(ProjectNameEntityBase).IsAssignableFrom(m.ReturnType) || 1 != m.GetParameters().Length)
            {
                continue;
            }
            if (m.Invoke(client, new object?[] { null }) is ProjectNameEntityBase ent)
            {
                out_[ent.GetName()] = m;
            }
        }
        return out_;
    }

    // What a call on the point must carry: its path parameters, and the
    // fields its selector requires to exist.
    internal static Dictionary<string, object?> Params(Dictionary<string, object?> point)
    {
        var out_ = new Dictionary<string, object?>();
        foreach (var part in point.GetValueOrDefault("parts") as List<object?> ?? new List<object?>())
        {
            var m = Regex.Match(part as string ?? "", "^\\{(.+)\\}$");
            if (m.Success)
            {
                out_[m.Groups[1].Value] = "p1";
            }
        }
        foreach (var arg in ((point.GetValueOrDefault("args") as Dictionary<string, object?>)
            ?.GetValueOrDefault("params") as List<object?> ?? new List<object?>()).OfType<Dictionary<string, object?>>())
        {
            if (arg.GetValueOrDefault("name") is string name)
            {
                out_[name] = "p1";
            }
        }
        foreach (var name in ((point.GetValueOrDefault("select") as Dictionary<string, object?>)
            ?.GetValueOrDefault("exist") as List<object?> ?? new List<object?>()).OfType<string>())
        {
            out_.TryAdd(name, "p1");
        }
        return out_;
    }

    private static string UrlOf(Dictionary<string, object?> point)
    {
        return "/" + string.Join("/", (point.GetValueOrDefault("parts") as List<object?> ?? new List<object?>())
            .Select(p => (p as string ?? "").StartsWith('{') ? "p1" : p as string));
    }

    internal static string? ActionOf(Dictionary<string, object?> point) =>
        (point.GetValueOrDefault("select") as Dictionary<string, object?>)?.GetValueOrDefault("$action") as string;

    internal static bool RawBinary(Dictionary<string, object?> point, string side) =>
        point.GetValueOrDefault(side) is Dictionary<string, object?> part &&
        "raw".Equals(part.GetValueOrDefault("kind")) && part.GetValueOrDefault("binary") is true;

    // The slots, as the generator defines them: a raw binary load reads one, a
    // raw binary update, patch or create writes one, and an unnamed write is a
    // slot only beside an unnamed read; elsewhere it is a session's append or
    // a plain operation's body.
    private static (List<Slot> Read, List<Slot> Write, List<Slot> Multipart) Slots()
    {
        var read = new List<Slot>();
        var write = new List<Slot>();
        var multipart = new List<Slot>();
        var probe = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?> { ["base"] = "http://127.0.0.1:1", ["auth"] = new Dictionary<string, object?> { ["active"] = false } }));
        var accessors = Accessors(probe);
        var entities = SdkConfig.SharedConfig().GetValueOrDefault("entity") as Dictionary<string, object?> ??
            new Dictionary<string, object?>();
        foreach (var ename in entities.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            if (!accessors.TryGetValue(ename, out var accessor))
            {
                continue;
            }
            var ops = (entities[ename] as Dictionary<string, object?>)?.GetValueOrDefault("op")
                as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            List<Dictionary<string, object?>> PointsOf(string opname) =>
                ((ops.GetValueOrDefault(opname) as Dictionary<string, object?>)?.GetValueOrDefault("points")
                    as List<object?> ?? new List<object?>()).OfType<Dictionary<string, object?>>().ToList();
            var reads = PointsOf("load").Where(p => RawBinary(p, "response"))
                .Select(p => new Slot(ename, accessor, ActionOf(p) ?? "", "load", p)).ToList();
            read.AddRange(reads);
            foreach (var opname in new[] { "update", "patch", "create" })
            {
                foreach (var point in PointsOf(opname))
                {
                    var name = ActionOf(point) ?? "";
                    if (RawBinary(point, "body") && ("" != name || reads.Exists(r => "" == r.Name)) &&
                        !write.Exists(w => w.Entity == ename && w.Name == name))
                    {
                        write.Add(new Slot(ename, accessor, name, opname, point));
                    }
                }
            }
            foreach (var opname in ops.Keys.OrderBy(k => k, StringComparer.Ordinal)
                .Where(o => new[] { "update", "patch", "create" }.Contains(o)))
            {
                foreach (var point in PointsOf(opname))
                {
                    var rb = point.GetValueOrDefault("body") as Dictionary<string, object?>;
                    if ("multipart".Equals(rb?.GetValueOrDefault("kind")) &&
                        (rb?.GetValueOrDefault("fields") as List<object?> ?? new List<object?>())
                            .Any(f => (f as Dictionary<string, object?>)?.GetValueOrDefault("binary") is true))
                    {
                        multipart.Add(new Slot(ename, accessor, ActionOf(point) ?? "", opname, point));
                    }
                }
            }
        }
        return (read.FindAll(Reached), write.FindAll(Reached), multipart.FindAll(Reached));
    }

    private static int _skipSaid;

    // An SDK that declares no binary slot and no upload session has nothing
    // to drive: every block returns early, and one line says why. xunit 2 has
    // no runtime skip; the binary lanes require the counted lines.
    private static bool Nothing()
    {
        var (read, write, multipart) = Slots();
        if (0 < read.Count + write.Count + multipart.Count || 0 < Sessions().Count)
        {
            return false;
        }
        if (0 == Interlocked.Exchange(ref _skipSaid, 1))
        {
            Console.WriteLine("binary: skipped, this SDK declares no binary slot");
            foreach (var block in new[]
                { "", "store ", "arguments ", "resume ", "session ", "hardening ", "transport " })
            {
                Console.WriteLine("binary: " + block + "ran 0 case(s), 0 failed");
            }
        }
        return true;
    }

    // A block that needs what this SDK lacks is left out, and says so, with
    // its counted line at zero.
    private bool Lacking(string block, string? why)
    {
        if (why == null)
        {
            return false;
        }
        var at = "binary: " + ("" == block ? "" : block + " ");
        Line(at + "skipped, " + why);
        Line(at + "ran 0 case(s), 0 failed");
        return true;
    }

    private static string? NoRead() =>
        0 < Slots().Read.Count ? null : "this SDK declares no binary slot to read";

    private static string? NoSlotButSessions()
    {
        var (read, write, multipart) = Slots();
        return 0 < read.Count + write.Count + multipart.Count ? null :
            "this SDK declares no binary slot, only upload sessions";
    }

    private void Line(string line)
    {
        Console.WriteLine(line);
        _out.WriteLine(line);
    }

    // The listener finds a file by its route, to which a project may add a prefix.
    private static ProjectNameSDK Client(Listener net, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? sdkopts = null)
    {
        var binary = new Dictionary<string, object?> { ["active"] = true };
        foreach (var kv in opts ?? new Dictionary<string, object?>())
        {
            binary[kv.Key] = kv.Value;
        }
        var options = new Dictionary<string, object?>
        {
            ["base"] = net.Base,
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["path"] = new Dictionary<string, object?> { ["prefix"] = "", ["suffix"] = "" },
            ["feature"] = new Dictionary<string, object?> { ["binary"] = binary },
        };
        foreach (var kv in sdkopts ?? new Dictionary<string, object?>())
        {
            options[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(options));
    }

    private static (ProjectNameEntityBase Ent, IBinaryHandle H) HandleOf(ProjectNameSDK sdk, Slot slot,
        Dictionary<string, object?>? match = null)
    {
        var ent = (ProjectNameEntityBase)slot.Accessor.Invoke(sdk, new object?[] { null })!;
        if (null == match)
        {
            ent.Data(HeldBy(slot));
        }
        ent.Match(match ?? HeldBy(slot));
        return (ent, SlotOf(ent, slot.Name));
    }

    internal static IBinaryHandle SlotOf(ProjectNameEntityBase ent, string slot)
    {
        var binary = ent.GetType().GetMethod("Binary")!;
        var args = 0 == binary.GetParameters().Length ? Array.Empty<object?>()
            : new object?[] { "" == slot ? null : slot };
        return (IBinaryHandle)binary.Invoke(ent, args)!;
    }

    internal static Exception Unwrapped(Exception err) =>
        err is TargetInvocationException { InnerException: { } inner } ? inner : err;

    private static ProjectNameError Refused(Action what)
    {
        try
        {
            what();
        }
        catch (Exception err) when (Unwrapped(err) is ProjectNameError sdkErr)
        {
            return sdkErr;
        }
        throw new Failed("expected a refusal");
    }

    private static readonly List<string> Made = new();

    // Every directory a case makes is removed when its block ends.
    private static string Tmpdir()
    {
        var dir = Path.Combine(Path.GetTempPath(), "binary-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        lock (Made)
        {
            Made.Add(dir);
        }
        return dir;
    }

    private static void Sweep()
    {
        List<string> made;
        lock (Made)
        {
            made = Made.ToList();
            Made.Clear();
        }
        foreach (var dir in made)
        {
            try
            {
                Directory.Delete(dir, true);
            }
            catch (Exception)
            {
            }
        }
    }

    private static string[] Entries(string dir) =>
        Directory.GetFileSystemEntries(dir).Select(f => Path.GetFileName(f)!).OrderBy(f => f, StringComparer.Ordinal).ToArray();

    // A transport that answers with the listener's headers and one byte fewer
    // than they declare, as a reader: the response stream of the transport contract.
    private static Func<string, Dictionary<string, object?>, Dictionary<string, object?>> ShortFetch()
    {
        return (url, def) =>
        {
            using var http = new HttpClient();
            using var req = new HttpRequestMessage(new HttpMethod(def.GetValueOrDefault("method") as string ?? "GET"), url);
            if (def.GetValueOrDefault("headers") is Dictionary<string, object?> headers)
            {
                foreach (var kv in headers)
                {
                    req.Headers.TryAddWithoutValidation(kv.Key, kv.Value as string);
                }
            }
            using var res = http.Send(req);
            var all = res.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult();
            var out_ = new Dictionary<string, object?>();
            foreach (var kv in res.Headers.Concat(res.Content.Headers))
            {
                out_[kv.Key.ToLowerInvariant()] = string.Join(", ", kv.Value);
            }
            return new Dictionary<string, object?>
            {
                ["status"] = (int)res.StatusCode,
                ["statusText"] = res.ReasonPhrase ?? "",
                ["headers"] = out_,
                ["stream"] = new MemoryStream(all, 0, all.Length - 1),
            };
        };
    }

    private static Dictionary<string, object?> ShortOptions() => new()
    {
        ["system"] = new Dictionary<string, object?> { ["fetch"] = ShortFetch() },
    };

    // A transport that keeps each fetch definition it is handed and answers 200.
    private static (List<Dictionary<string, object?>> Defs,
        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> Fetch) Recording()
    {
        var defs = new List<Dictionary<string, object?>>();
        return (defs, (url, def) =>
        {
            defs.Add(def);
            if (def.GetValueOrDefault("body") is Stream body)
            {
                body.CopyTo(Stream.Null);
            }
            return new Dictionary<string, object?>
            {
                ["status"] = 200,
                ["statusText"] = "OK",
                ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
                ["body"] = "{}",
            };
        });
    }

    private static IEnumerable<byte[]> Breaking()
    {
        yield return new byte[65536];
        throw new IOException("the source broke mid-send");
    }

    private static Dictionary<string, object?> Map(params (string, object?)[] pairs)
    {
        var out_ = new Dictionary<string, object?>();
        foreach (var (k, v) in pairs)
        {
            out_[k] = v;
        }
        return out_;
    }

    private static string Text(object? value) => JsonSerializer.Serialize(value);

    private static List<Case> ReadCases(Slot slot)
    {
        var label = slot.Entity + "." + slot.Op + ("" == slot.Name ? "" : ":" + slot.Name);
        var url = UrlOf(slot.Point);
        var out_ = new List<Case>();
        void Add(string name, Action<Listener> run) => out_.Add(new Case(label + ": " + name, run));

        Add("Bytes() reads the whole file, verified", net =>
        {
            var (_, h) = HandleOf(Client(net), slot);
            var got = h.Bytes();
            Check(got.SequenceEqual(net.File(url)), "the bytes differ");
            var info = h.Info()!;
            Check(Equals(info["size"], (long)Size), "size " + Text(info));
            Check(Etag == info["etag"] as string, "etag " + Text(info));
            Check("take.bin" == info["name"] as string, "name " + Text(info));
            Check(Equals((info["digest"] as Dictionary<string, object?>)?["verified"], Has("digest")),
                "verified " + Text(info));
            Check("identity" == net.Seen()[0].Headers.GetValueOrDefault("accept-encoding"),
                "accept-encoding " + net.Seen()[0].Headers.GetValueOrDefault("accept-encoding"));
        });

        Add("Bytes() reads a range { start, length }", net =>
        {
            var (_, h) = HandleOf(Client(net), slot);
            var got = h.Bytes(Map(("range", Map(("start", 10L), ("length", 5L)))));
            Check(got.SequenceEqual(net.File(url).AsSpan(10, 5).ToArray()), "the range differs");
            Check("bytes=10-14" == net.Seen()[0].Headers.GetValueOrDefault("range"), "range header");
            Check(Text(h.Info()!["range"]) == "{\"start\":10,\"end\":14,\"total\":70000}", Text(h.Info()));
        });

        Add("Bytes() reads a range { last }", net =>
        {
            var (_, h) = HandleOf(Client(net), slot);
            var got = h.Bytes(Map(("range", Map(("last", 4L)))));
            Check(got.SequenceEqual(net.File(url).AsSpan(Size - 4).ToArray()), "the last bytes differ");
        });

        Add("a range the server ignores is refused, unless taken whole", net =>
        {
            net.Fault = "norange";
            var (_, h) = HandleOf(Client(net), slot);
            var err = Refused(() => h.Bytes(Map(("range", Map(("start", 0L), ("length", 4L))))));
            Check("binary_range_ignored" == err.Code, err.Code);
            var whole = h.Bytes(Map(("range", Map(("start", 0L), ("length", 4L))), ("acceptWhole", true)));
            Check(Size == whole.Length, "whole " + whole.Length);
        });

        Add("a 206 for another range is refused", net =>
        {
            net.Fault = "badrange";
            var (_, h) = HandleOf(Client(net), slot);
            var err = Refused(() => h.Bytes(Map(("range", Map(("start", 0L), ("length", 4L))))));
            Check("binary_truncated" == err.Code, err.Code);
        });

        Add("an invalid range is refused before any request", net =>
        {
            var (_, h) = HandleOf(Client(net), slot);
            var err = Refused(() => h.Bytes(Map(("range", Map(("start", -1L), ("length", 4L))))));
            Check("binary_range_invalid" == err.Code, err.Code);
            Check(0 == net.Seen().Count, "something arrived");
        });

        Add("an undeclared media type is refused", net =>
        {
            net.Fault = "wrongtype";
            var (_, h) = HandleOf(Client(net), slot);
            var err = Refused(() => h.Bytes());
            Check("binary_type_unexpected" == err.Code, err.Code);
        });

        Add("a compressed answer is refused", net =>
        {
            net.Fault = "gzip";
            var (_, h) = HandleOf(Client(net), slot);
            var err = Refused(() => h.Bytes());
            Check("binary_type_unexpected" == err.Code, err.Code);
        });

        Add("fewer bytes than declared is a failed transfer", net =>
        {
            var (_, h) = HandleOf(Client(net, null, ShortOptions()), slot);
            var err = Refused(() => h.Bytes());
            Check("binary_truncated" == err.Code, err.Code);
        });

        Add("past limit.buffer is refused in memory", net =>
        {
            var (_, h) = HandleOf(Client(net, null, Map(("limit", Map(("buffer", 100L))))), slot);
            var err = Refused(() => h.Bytes());
            Check("binary_too_large" == err.Code, err.Code);
        });

        Add("past limit.buffer with no declared length is refused as it arrives", net =>
        {
            net.Fault = "chunked";
            var (_, h) = HandleOf(Client(net, null, Map(("limit", Map(("buffer", 100L))))), slot);
            var err = Refused(() => h.Bytes());
            Check("binary_too_large" == err.Code, err.Code);
        });

        Add("a digest that does not match fails closed", net =>
        {
            net.Fault = "corrupt";
            var (_, h) = HandleOf(Client(net), slot);
            if (Has("digest"))
            {
                var err = Refused(() => h.Bytes());
                Check("binary_digest_mismatch" == err.Code, err.Code);
            }
            else
            {
                h.Bytes();
                Check(Equals((h.Info()!["digest"] as Dictionary<string, object?>)?["verified"], false), Text(h.Info()));
            }
        });

        Add("a SHA-512 Content-Digest is verified", net =>
        {
            net.Fault = "sha512";
            var (_, h) = HandleOf(Client(net), slot);
            h.Bytes();
            Check(Text(h.Info()!["digest"]) == Text(Map(("algorithm", "sha-512"), ("verified", Has("digest")))),
                Text(h.Info()));
        });

        Add("digest.required refuses a file with no digest", net =>
        {
            net.Fault = "nodigest";
            var (_, h) = HandleOf(Client(net, Map(("digest", Map(("required", true))))), slot);
            var err = Refused(() => h.Bytes());
            Check("binary_digest_required" == err.Code, err.Code);
        });

        Add("read: false refuses before any request", net =>
        {
            var (_, h) = HandleOf(Client(net, Map(("read", false))), slot);
            Check("binary_denied" == Refused(() => h.Bytes()).Code, "bytes");
            if (Has("fs"))
            {
                var dir = Tmpdir();
                File.WriteAllText(Path.Combine(dir, "kept.bin"), "mine");
                Check("binary_denied" == Refused(() => h.Save(Path.Combine(dir, "kept.bin"))).Code, "save");
            }
            Check(0 == net.Seen().Count, "something arrived");
        });

        Add("progress reports the count, and once at the end", net =>
        {
            var seen = new List<Dictionary<string, object?>>();
            var (_, h) = HandleOf(Client(net), slot);
            h.Bytes(null, Map(("progress", (Action<Dictionary<string, object?>>)(p => seen.Add(p)))));
            Check(0 < seen.Count, "no progress");
            Check(Text(seen[^1]) == Text(Map(("slot", slot.Name), ("direction", "read"), ("count", (long)Size),
                ("total", (long)Size), ("attempt", 1L), ("restarted", false))), Text(seen[^1]));
        });

        if (Has("stream"))
        {
            Add("Stream() yields the file a chunk at a time", net =>
            {
                var (_, h) = HandleOf(Client(net), slot);
                using var reader = h.Stream();
                var all = new MemoryStream();
                reader.CopyTo(all);
                Check(all.ToArray().SequenceEqual(net.File(url)), "the stream differs");
                Check(Equals(((IBinaryInfo)reader).Info?["size"], (long)Size), "info.size");
            });

            Add("Stream() fails on its last read when bytes are missing", net =>
            {
                var (_, h) = HandleOf(Client(net, null, ShortOptions()), slot);
                using var reader = h.Stream();
                var err = Refused(() => reader.CopyTo(new MemoryStream()));
                Check("binary_truncated" == err.Code, err.Code);
            });

            Add("Pipe() writes into a callback and a writable stream", net =>
            {
                var (ent, h) = HandleOf(Client(net), slot);
                var got = new MemoryStream();
                Check(ReferenceEquals(h.Pipe((Action<byte[]>)(chunk => got.Write(chunk))), ent), "pipe entity");
                Check(got.ToArray().SequenceEqual(net.File(url)), "callback differs");
                var written = new MemoryStream();
                h.Pipe(written);
                Check(written.ToArray().SequenceEqual(net.File(url)), "stream differs");
            });
        }
        else
        {
            Add("Stream() and Pipe() name the stream plugin", net =>
            {
                var (_, h) = HandleOf(Client(net), slot);
                foreach (var err in new[] { Refused(() => h.Stream()), Refused(() => h.Pipe((Action<byte[]>)(_ => { }))) })
                {
                    Check("binary_feature_inactive" == err.Code, err.Code);
                    Check(err.Message.Contains("stream plugin"), err.Message);
                }
            });
        }

        if (Has("fs"))
        {
            Add("Save() writes the file whole, owner-only, and never over one", net =>
            {
                var dir = Tmpdir();
                var file = Path.Combine(dir, "out.bin");
                var (ent, h) = HandleOf(Client(net), slot);
                Check(ReferenceEquals(h.Save(file), ent), "save entity");
                Check(File.ReadAllBytes(file).SequenceEqual(net.File(url)), "saved differs");
                if (!OperatingSystem.IsWindows())
                {
                    Check((UnixFileMode.UserRead | UnixFileMode.UserWrite) == File.GetUnixFileMode(file),
                        "mode " + File.GetUnixFileMode(file));
                }
                File.WriteAllText(file, "mine");
                net.Reset();
                Check("binary_exists" == Refused(() => h.Save(file)).Code, "exists");
                Check("mine" == File.ReadAllText(file), "the file was replaced");
                Check(0 == net.Seen().Count, "an existing file is refused before any request");
                h.Save(file, Map(("overwrite", true)));
                Check(File.ReadAllBytes(file).SequenceEqual(net.File(url)), "overwrite differs");
                Check(!Entries(dir).Any(f => f.EndsWith(".part", StringComparison.Ordinal)), "a partial file was left");
            });

            foreach (var (kind, longName) in new[] { ("ASCII", new string('n', 255)),
                ("multi-byte", string.Concat(Enumerable.Repeat("\u20ac", 85))) })
            {
                var caseName = "Save() to a 255-byte " + kind + " name completes and leaves no partial file";
                Add(caseName, net =>
                {
                    var dir = Tmpdir();
                    var file = Path.Combine(dir, longName);
                    try
                    {
                        File.WriteAllBytes(file, Array.Empty<byte>());
                        File.Delete(file);
                    }
                    catch (IOException)
                    {
                        Console.WriteLine("skip " + label + ": " + caseName + ": the file system holds no such name");
                        return;
                    }
                    var (_, h) = HandleOf(Client(net), slot);
                    h.Save(file);
                    Check(File.ReadAllBytes(file).SequenceEqual(net.File(url)), "saved differs");
                    Check(!Entries(dir).Any(f => f.EndsWith(".part", StringComparison.Ordinal)), "a partial file was left");
                });
            }

            Add("Save() never writes through a link", net =>
            {
                var dir = Tmpdir();
                var aim = Path.Combine(dir, "aim.txt");
                File.WriteAllText(aim, "kept");
                var link = Path.Combine(dir, "link.bin");
                try
                {
                    File.CreateSymbolicLink(link, aim);
                }
                catch (Exception)
                {
                    return;
                }
                var (_, h) = HandleOf(Client(net), slot);
                Check("binary_path_refused" == Refused(() => h.Save(link, Map(("overwrite", true)))).Code, "link");
                Check("kept" == File.ReadAllText(aim), "the link's target changed");
                Check(0 == net.Seen().Count, "a link is refused before any request");
            });

            Add("a failed save leaves no partial file", net =>
            {
                var dir = Tmpdir();
                var (_, h) = HandleOf(Client(net, null, ShortOptions()), slot);
                Check("binary_truncated" == Refused(() => h.Save(Path.Combine(dir, "x.bin"))).Code, "short");
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("an undeclared length past size.max fails, and leaves no partial file", net =>
            {
                net.Fault = "chunked";
                var dir = Tmpdir();
                var (_, h) = HandleOf(Client(net, Map(("size", Map(("max", 100L))))), slot);
                Check("binary_too_large" == Refused(() => h.Save(Path.Combine(dir, "x.bin"))).Code, "size.max");
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            Add("a cancelled save leaves no partial file", net =>
            {
                net.Fault = "stall";
                var dir = Tmpdir();
                using var cts = new CancellationTokenSource();
                var (_, h) = HandleOf(Client(net), slot);
                var err = Refused(() => h.Save(Path.Combine(dir, "x.bin"), null, Map(("signal", cts.Token),
                    ("progress", (Action<Dictionary<string, object?>>)(_ => cts.Cancel())))));
                Check("request_aborted" == err.Code, err.Code);
                Check(0 == Entries(dir).Length, string.Join(",", Entries(dir)));
            });

            foreach (var (given, expected) in new (string, string?)[]
            {
                ("../../etc/passwd", "passwd"), ("/abs/x.wav", "x.wav"), ("C:\\dir\\y.wav", "y.wav"),
                ("CON.wav", "_CON.wav"), ("a\u0001b\r\n.wav", "ab.wav"), ("..", null),
            })
            {
                Add("SaveInto() makes the name " + JsonSerializer.Serialize(given) + " safe", net =>
                {
                    net.FileName = given;
                    var dir = Tmpdir();
                    var (_, h) = HandleOf(Client(net), slot);
                    if (expected == null)
                    {
                        Check("binary_path_refused" == Refused(() => h.SaveInto(dir)).Code, "unsafe name");
                        h.SaveInto(dir, Map(("name", "mine.bin")));
                        Check(Entries(dir).SequenceEqual(new[] { "mine.bin" }), string.Join(",", Entries(dir)));
                    }
                    else
                    {
                        h.SaveInto(dir);
                        Check(Entries(dir).SequenceEqual(new[] { expected }), string.Join(",", Entries(dir)));
                        Check(File.ReadAllBytes(Path.Combine(dir, expected)).SequenceEqual(net.File(url)), "saved differs");
                    }
                });
            }
        }
        else
        {
            Add("Save() and SaveInto() name the fs plugin", net =>
            {
                var (_, h) = HandleOf(Client(net), slot);
                foreach (var err in new[] { Refused(() => h.Save("x")), Refused(() => h.SaveInto(".")) })
                {
                    Check("binary_feature_inactive" == err.Code, err.Code);
                    Check(err.Message.Contains("fs plugin"), err.Message);
                }
            });
        }

        return out_;
    }

    private static List<Case> WriteCases(Slot slot)
    {
        var label = slot.Entity + "." + slot.Op + ("" == slot.Name ? "" : ":" + slot.Name);
        var out_ = new List<Case>();
        void Add(string name, Action<Listener> run) => out_.Add(new Case(label + ": " + name, run));
        var content = Latin1.GetBytes("RIFF\u0000\u00ff" + label + "\r\n--");

        Add("Put() sends bytes and resolves to the entity", net =>
        {
            var (ent, h) = HandleOf(Client(net), slot);
            Check(ReferenceEquals(h.Put(BinarySource.Bytes(content)), ent), "put entity");
            Check(net.Seen()[0].Body.SequenceEqual(content), "the bytes differ");
            Check("\"v2\"" == h.Info()?["etag"] as string, Text(h.Info()));
        });

        Add("a string is content, never a path", net =>
        {
            var (_, h) = HandleOf(Client(net), slot);
            h.Put("/etc/passwd");
            Check("/etc/passwd" == Encoding.UTF8.GetString(net.Seen()[0].Body), "the string was not sent as itself");
        });

        Add("Put() is conditional", net =>
        {
            var (_, h) = HandleOf(Client(net), slot);
            Check(412 == Refused(() => h.Put(BinarySource.Bytes(content), Map(("ifMatch", "\"other\"")))).Status, "if-match other");
            h.Put(BinarySource.Bytes(content), Map(("ifMatch", Etag)));
            Check(Etag == net.Seen()[1].Headers.GetValueOrDefault("if-match"), "if-match sent");
            Check(412 == Refused(() => h.Put(BinarySource.Bytes(content), Map(("ifNoneMatch", "*")))).Status, "if-none-match");
        });

        Add("write: false refuses before any request, by handle and by operation", net =>
        {
            var (ent, h) = HandleOf(Client(net, Map(("write", false))), slot);
            Check("binary_denied" == Refused(() => h.Put(BinarySource.Bytes(content))).Code, "handle");
            var args = new Dictionary<string, object?>(Params(slot.Point)) { ["$body"] = BinarySource.Bytes(content) };
            if ("" != slot.Name)
            {
                args["$action"] = slot.Name;
            }
            var op = slot.Op switch
            {
                "create" => (Func<object?>)(() => ent.Create(args)),
                "patch" => () => ent.Patch(args),
                _ => () => ent.Update(args),
            };
            Check("binary_denied" == Refused(() => op()).Code, "operation");
            Check(0 == net.Seen().Count, "something arrived");
        });

        if (Has("digest"))
        {
            Add("Put() sends a digest of the content", net =>
            {
                var (_, h) = HandleOf(Client(net), slot);
                h.Put(BinarySource.Bytes(content), Map(("digest", "sha-256")));
                Check(Sha("sha-256", content) == net.Seen()[0].Headers.GetValueOrDefault("repr-digest"), "repr-digest");
            });
        }

        if (Has("fs"))
        {
            Add("Put() streams a file named in code", net =>
            {
                var file = Path.Combine(Tmpdir(), "up.bin");
                File.WriteAllBytes(file, content);
                var sdk = Client(net);
                var (_, h) = HandleOf(sdk, slot);
                var seen = new List<Dictionary<string, object?>>();
                h.Put(BinarySource.Path(sdk, file), null, Map(("progress", (Action<Dictionary<string, object?>>)(p => seen.Add(p)))));
                Check(net.Seen()[0].Body.SequenceEqual(content), "the file differs");
                Check(content.Length.ToString() == net.Seen()[0].Headers.GetValueOrDefault("content-length"), "content-length");
                Check(Equals(seen[^1]["count"], (long)content.Length), Text(seen[^1]));
            });

            Add("a file that holds no bytes arrives with a length of zero", net =>
            {
                var file = Path.Combine(Tmpdir(), "empty.bin");
                File.WriteAllBytes(file, Array.Empty<byte>());
                var sdk = Client(net);
                HandleOf(sdk, slot).Item2.Put(BinarySource.Path(sdk, file));
                Check(0 == net.Seen()[0].Body.Length, "bytes went");
                Check("0" == net.Seen()[0].Headers.GetValueOrDefault("content-length"), "content-length");
            });

            Add("a failed upload of a file carries neither its bytes nor its path", net =>
            {
                var file = Path.Combine(Tmpdir(), "secret-name.bin");
                File.WriteAllBytes(file, content);
                var sdk = Client(net);
                var (_, h) = HandleOf(sdk, slot);
                var err = Refused(() => h.Put(BinarySource.Path(sdk, file), Map(("ifMatch", "\"other\""))));
                var text = Text(err.ToRecord()) + err.Message + err.StackTrace;
                Check(!text.Contains(label), text);
                Check(!text.Contains("secret-name"), text);
            });
        }
        else
        {
            Add("BinarySource.Path() names the fs plugin", net =>
            {
                var err = Refused(() => BinarySource.Path(Client(net), "x"));
                Check("binary_feature_inactive" == err.Code, err.Code);
                Check(err.Message.Contains("fs plugin"), err.Message);
            });
        }

        if (Has("fs"))
        {
            Add("a file upload is marked a transfer, with a reopen for another attempt", net =>
            {
                var file = Path.Combine(Tmpdir(), "again.bin");
                File.WriteAllBytes(file, content);
                var (defs, fetch) = Recording();
                var sdk = Client(net, null, Map(("system", Map(("fetch", fetch)))));
                var (_, h) = HandleOf(sdk, slot);
                h.Put(BinarySource.Path(sdk, file));
                var transfer = defs[0].GetValueOrDefault("transfer") as Dictionary<string, object?>;
                Check("write".Equals(transfer?.GetValueOrDefault("direction")), Text(transfer?.Keys));
                var reopen = defs[0].GetValueOrDefault("reopen") as Func<Stream>;
                Check(reopen != null, "no reopen");
                using var again = new MemoryStream();
                reopen!().CopyTo(again);
                Check(again.ToArray().SequenceEqual(content), "reopen() differs");
            });
        }

        if (Has("stream"))
        {
            Add("a streamed upload is marked a transfer, with no reopen", net =>
            {
                var (defs, fetch) = Recording();
                var sdk = Client(net, null, Map(("system", Map(("fetch", fetch)))));
                var (_, h) = HandleOf(sdk, slot);
                h.Put(BinarySource.Stream(sdk, new List<byte[]> { content }));
                var transfer = defs[0].GetValueOrDefault("transfer") as Dictionary<string, object?>;
                Check("write".Equals(transfer?.GetValueOrDefault("direction")), "direction");
                Check(slot.Name.Equals(transfer?.GetValueOrDefault("slot")), "slot");
                Check(!defs[0].ContainsKey("reopen"), "a stream has a reopen");
            });

            Add("a stream source past limit.buffer still moves, unbuffered", net =>
            {
                var sdk = Client(net, null, Map(("limit", Map(("buffer", 1024)))));
                var (_, h) = HandleOf(sdk, slot);
                h.Put(BinarySource.Stream(sdk, Enumerable.Range(0, 64)
                    .Select(i => Enumerable.Repeat((byte)i, 512).ToArray()).ToList()));
                Check(64 * 512 == net.Seen()[0].Body.Length, "length " + net.Seen()[0].Body.Length);
                Check(63 == net.Seen()[0].Body[64 * 512 - 1], "the last byte");
            });

            Add("a stream that holds no bytes arrives with a length of zero", net =>
            {
                var sdk = Client(net);
                HandleOf(sdk, slot).Item2.Put(BinarySource.Stream(sdk, new List<byte[]>(), 0L));
                Check(0 == net.Seen()[0].Body.Length, "bytes went");
                Check("0" == net.Seen()[0].Headers.GetValueOrDefault("content-length"), "content-length");
            });

            Add("a source that fails mid-send under its transfer limits reports its own error", net =>
            {
                var sdk = Client(net, Map(("idle", 5000), ("connect", 5000)));
                var (_, h) = HandleOf(sdk, slot);
                var err = Refused(() => h.Put(BinarySource.Stream(sdk, Breaking())));
                Check("binary_source_refused" == err.Code, err.Code + " " + err.Message);
                Check(!(err.Message + JsonSerializer.Serialize(err.ToRecord())).Contains("the source broke mid-send"),
                    err.Message);
            });

            Add("Put() streams a source once, and refuses it spent", net =>
            {
                var sdk = Client(net);
                var (_, h) = HandleOf(sdk, slot);
                var src = BinarySource.Stream(sdk, new List<byte[]> { content[..3], content[3..] });
                h.Put(src);
                Check(net.Seen()[0].Body.SequenceEqual(content), "the stream differs");
                Check("binary_source_spent" == Refused(() => h.Put(src)).Code, "spent");
            });
        }
        else
        {
            Add("BinarySource.Stream() names the stream plugin", net =>
            {
                var err = Refused(() => BinarySource.Stream(Client(net), new List<byte[]>()));
                Check("binary_feature_inactive" == err.Code, err.Code);
                Check(err.Message.Contains("stream plugin"), err.Message);
            });
        }

        return out_;
    }

    private static List<Case> MultipartCases(Slot slot)
    {
        var action = ActionOf(slot.Point);
        var label = slot.Entity + "." + slot.Op + (action == null ? "" : ":" + action);
        var out_ = new List<Case>();
        var rb = (Dictionary<string, object?>)slot.Point["body"]!;
        var field = (rb["fields"] as List<object?>)!.OfType<Dictionary<string, object?>>()
            .First(f => f.GetValueOrDefault("binary") is true);
        var content = Latin1.GetBytes("part\u0000\u00ff" + label);

        out_.Add(new Case(label + ": a multipart body carries its file part", net =>
        {
            var sdk = Client(net);
            BinarySourceBase src;
            if (Has("fs"))
            {
                var file = Path.Combine(Tmpdir(), "part.bin");
                File.WriteAllBytes(file, content);
                src = BinarySource.Path(sdk, file, type: "application/octet-stream");
            }
            else if (Has("stream"))
            {
                src = BinarySource.Stream(sdk, new List<byte[]> { content }, name: "part.bin");
            }
            else
            {
                src = BinarySource.Bytes(content, name: "part.bin");
            }
            var ent = (ProjectNameEntityBase)slot.Accessor.Invoke(sdk, new object?[] { null })!;
            var args = new Dictionary<string, object?>(Params(slot.Point)) { [(string)field["name"]!] = src };
            if (action != null)
            {
                args["$action"] = action;
            }
            if ("create" == slot.Op)
            {
                ent.Create(args);
            }
            else if ("patch" == slot.Op)
            {
                ent.Patch(args);
            }
            else
            {
                ent.Update(args);
            }
            var body = Latin1.GetString(net.Seen()[0].Body);
            Check(body.Contains("filename=\"part.bin\""), body);
            Check(body.Contains(Latin1.GetString(content)), body);
        }));
        return out_;
    }

    [Fact]
    public void EverySlotMovesThroughTheFeature()
    {
        if (Nothing() || Lacking("", NoSlotButSessions()))
        {
            return;
        }
        var (read, write, multipart) = Slots();
        var cases = read.SelectMany(ReadCases).Concat(write.SelectMany(WriteCases))
            .Concat(multipart.SelectMany(MultipartCases)).ToList();

        using var net = new Listener();
        foreach (var slot in read.Concat(write))
        {
            net.Points.TryAdd(UrlOf(slot.Point), slot.Point);
        }

        var ran = 0;
        var failures = new List<string>();
        try
        {
            foreach (var kase in cases)
            {
                ran++;
                net.Reset();
                try
                {
                    kase.Run(net);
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
            Sweep();
        }

        var line = "binary: ran " + ran + " case(s), " + failures.Count + " failed";
        Console.WriteLine(line);
        _out.WriteLine(line);
        foreach (var failure in failures)
        {
            _out.WriteLine("FAILED " + failure);
        }

        Assert.True(0 < cases.Count, "no binary slot was found");
        Assert.Empty(failures);
    }
    private const int Store = 1000;

    private static byte[] Seeded(Slot slot)
    {
        var bytes = new byte[Store];
        for (var i = 0; i < Store; i++)
        {
            bytes[i] = (byte)((i * 13 + slot.Name.Length) & 255);
        }
        return bytes;
    }

    // A test client whose slot holds the seeded bytes, served as the point declares.
    private static ProjectNameSDK Offline(Slot slot, string? digest = null, Dictionary<string, object?>? faults = null)
    {
        var media = ((slot.Point.GetValueOrDefault("response") ?? slot.Point.GetValueOrDefault("body"))
            as Dictionary<string, object?>)?.GetValueOrDefault("media") as string ?? "application/octet-stream";
        var seed = Map(("data", Seeded(slot).Select(b => (object?)(int)b).ToList()), ("type", media));
        if (digest != null)
        {
            seed["digest"] = digest;
        }
        var options = Map(
            ("entity", Map((slot.Entity, Map(("p1", Params(slot.Point)))))),
            ("binary", Map((slot.Entity, Map(("p1", Map(("" == slot.Name ? "$body" : slot.Name, seed))))))));
        var binary = Map(("active", true));
        if (faults != null)
        {
            options["net"] = Map(("body", faults));
            binary["attempts"] = 1;
        }
        return ProjectNameSDK.TestSDK(options, TestRunner.AtPath(Map(("feature", Map(("binary", binary))))));
    }

    // What a call answers on a thread of its own, within 20 seconds.
    private static T Apart<T>(Func<T> call)
    {
        var made = Task.Factory.StartNew(call, CancellationToken.None, TaskCreationOptions.LongRunning,
            TaskScheduler.Default);
        Check(0 == Task.WaitAny(new Task[] { made }, 20000), "the call did not return");
        return made.GetAwaiter().GetResult();
    }

    // The two sources that make a request make it on another thread, as a
    // pipe's writer does: the lock a request holds admits its own thread again.
    private static List<(string Name, Action Run)> StoreCases()
    {
        var (read, write, multipart) = Slots();
        var out_ = new List<(string, Action)>();
        void Add(Slot slot, string name, Action run) =>
            out_.Add((slot.Entity + ":" + ("" == slot.Name ? "(unnamed)" : slot.Name) + ": " + name, run));

        foreach (var slot in read)
        {
            Add(slot, "Bytes() reads the seeded slot, verified where it can be", () =>
            {
                var (_, h) = HandleOf(Offline(slot), slot);
                Check(h.Bytes().SequenceEqual(Seeded(slot)), "the seed differs");
                var info = h.Info()!;
                Check(Equals((long)Store, info["size"]), Text(info));
                Check(Regex.IsMatch(info["etag"] as string ?? "", "^\"[0-9a-f]{32}\"$"), Text(info["etag"]));
                Check(Equals(Has("digest"), (info.GetValueOrDefault("digest") as Dictionary<string, object?>)
                    ?.GetValueOrDefault("verified")), Text(info));
            });

            Add(slot, "an untyped seed is served as the type the point declares", () =>
            {
                var sdk = ProjectNameSDK.TestSDK(Map(
                    ("entity", Map((slot.Entity, Map(("p1", Params(slot.Point)))))),
                    ("binary", Map((slot.Entity, Map(("p1", Map(("" == slot.Name ? "$body" : slot.Name,
                        Map(("data", Seeded(slot).Select(b => (object?)(int)b).ToList())))))))))),
                    TestRunner.AtPath(Map(("feature", Map(("binary", Map(("active", true))))))));
                var (_, h) = HandleOf(sdk, slot);
                Check(h.Bytes().SequenceEqual(Seeded(slot)), "the seed differs");
                var media = ((slot.Point.GetValueOrDefault("response") as Dictionary<string, object?>)?
                    .GetValueOrDefault("media") as string ?? "").Split(';')[0].Trim().ToLowerInvariant();
                Check(Equals(media, h.Info()?["type"]), Text(h.Info()));
            });

            Add(slot, "Info() still answers after a collection, while the entity lives", () =>
            {
                var (ent, h) = HandleOf(Offline(slot), slot);
                h.Bytes();
                GC.Collect();
                GC.WaitForPendingFinalizers();
                GC.Collect();
                Check(h.Info() != null && Equals((long)Store, h.Info()!["size"]), "the info was lost");
                GC.KeepAlive(ent);
            });

            Add(slot, "Bytes() reads a range of each form", () =>
            {
                var (_, h) = HandleOf(Offline(slot), slot);
                Check(h.Bytes(Map(("range", Map(("start", 10), ("length", 5))))).SequenceEqual(Seeded(slot)[10..15]),
                    "start/length");
                var span = h.Info()!["range"] as Dictionary<string, object?>;
                Check(Equals(10L, span?["start"]) && Equals(14L, span?["end"]) && Equals((long)Store, span?["total"]),
                    Text(span));
                Check(h.Bytes(Map(("range", Map(("last", 4))))).SequenceEqual(Seeded(slot)[(Store - 4)..]), "last");
            });

            Add(slot, "ifMatch reads the version named, and refuses another", () =>
            {
                var (_, h) = HandleOf(Offline(slot), slot);
                h.Bytes();
                var etag = h.Info()!["etag"];
                Check(h.Bytes(Map(("ifMatch", etag))).SequenceEqual(Seeded(slot)), "ifMatch");
                Check(412 == Refused(() => h.Bytes(Map(("ifMatch", "\"other\"")))).Status, "412");
            });

            Add(slot, "a seeded digest that does not match fails closed", () =>
            {
                var (_, h) = HandleOf(Offline(slot, Sha("sha-256", Encoding.UTF8.GetBytes("not the content"))), slot);
                if (Has("digest"))
                {
                    Check("binary_digest_mismatch" == Refused(() => h.Bytes()).Code, "mismatch");
                }
                else
                {
                    h.Bytes();
                    Check(Equals(false, (h.Info()!.GetValueOrDefault("digest") as Dictionary<string, object?>)
                        ?.GetValueOrDefault("verified")), "verified");
                }
            });

            if (Has("stream"))
            {
                Add(slot, "Stream() and Pipe() read the slot", () =>
                {
                    var (_, h) = HandleOf(Offline(slot), slot);
                    using var all = new MemoryStream();
                    h.Stream().CopyTo(all);
                    Check(all.ToArray().SequenceEqual(Seeded(slot)), "stream");
                    var piped = new MemoryStream();
                    h.Pipe((Action<byte[]>)(chunk => piped.Write(chunk)));
                    Check(piped.ToArray().SequenceEqual(Seeded(slot)), "pipe");
                });
            }

            if (Has("fs"))
            {
                Add(slot, "Save() writes the slot to a file", () =>
                {
                    var (ent, h) = HandleOf(Offline(slot), slot);
                    var file = Path.Combine(Tmpdir(), "saved.bin");
                    Check(ReferenceEquals(ent, h.Save(file)), "save entity");
                    Check(File.ReadAllBytes(file).SequenceEqual(Seeded(slot)), "saved");
                });
            }
        }

        foreach (var slot in write)
        {
            var reading = read.FirstOrDefault(r => r.Entity == slot.Entity && r.Name == slot.Name);
            if (reading == null)
            {
                continue;
            }
            var content = Latin1.GetBytes("stored\u0000ÿ" + slot.Name);

            // An entity whose match serves the slot's read too.
            var both = Merge(HeldBy(reading), HeldBy(slot));

            Add(slot, "Put() stores what Bytes() then reads, under its conditions", () =>
            {
                var sdk = Offline(reading);
                var (_, h) = HandleOf(sdk, slot, both);
                h.Bytes();
                var before = h.Info()!["etag"];
                Check(412 == Refused(() => h.Put(BinarySource.Bytes(content), Map(("ifMatch", "\"other\"")))).Status,
                    "if-match other");
                Check(412 == Refused(() => h.Put(BinarySource.Bytes(content), Map(("ifNoneMatch", "*")))).Status,
                    "if-none-match");
                h.Put(BinarySource.Bytes(content), Map(("ifMatch", before)));
                Check(!Equals(before, h.Info()!["etag"]), "the stored version did not change");
                Check(h.Bytes().SequenceEqual(content), "read back");
            });

            Add(slot, "a fault inside a body strikes the next read, not the answer to a put()", () =>
            {
                var sdk = Offline(reading, null, Map(("cut", Map(("after", 3)))));
                var (_, h) = HandleOf(sdk, slot, both);
                h.Put(BinarySource.Bytes(content));
                RefusedAs("binary_truncated", () => h.Bytes());
                Check(h.Bytes().SequenceEqual(content), "read back");
            });

            if (Has("digest"))
            {
                Add(slot, "Put() with a digest is checked by the store", () =>
                {
                    var sdk = Offline(reading);
                    var (_, h) = HandleOf(sdk, slot, both);
                    h.Put(BinarySource.Bytes(content), Map(("digest", "sha-256")));
                    Check(h.Bytes().SequenceEqual(content), "read back");
                });
            }

            if (Has("stream"))
            {
                Add(slot, "Put() of a stream source stores it whole", () =>
                {
                    var sdk = Offline(reading);
                    var (_, h) = HandleOf(sdk, slot, both);
                    h.Put(BinarySource.Stream(sdk, new List<byte[]> { content[..3], content[3..] }));
                    Check(h.Bytes().SequenceEqual(content), "read back");
                });

                Add(slot, "Put() of a source that reads from the same client stores it whole", () =>
                {
                    var sdk = Offline(reading);
                    var (_, h) = HandleOf(sdk, slot, both);
                    IEnumerable<byte[]> Copied()
                    {
                        yield return Apart(() => HandleOf(sdk, slot, both).Item2.Bytes());
                        yield return content;
                    }
                    Apart(() => h.Put(BinarySource.Stream(sdk, Copied())));
                    Check(h.Bytes().SequenceEqual(Seeded(reading).Concat(content)), "read back");
                });
            }
        }

        foreach (var slot in Has("stream") ? multipart : new List<Slot>())
        {
            var field = (string)(((Dictionary<string, object?>)slot.Point["body"]!)["fields"] as List<object?>)!
                .OfType<Dictionary<string, object?>>().First(f => f.GetValueOrDefault("binary") is true)["name"]!;

            Add(slot, "a file part whose source writes with the same client is stored whole", () =>
            {
                var sdk = ProjectNameSDK.TestSDK(
                    Map(("entity", Map((slot.Entity, Map(("p1", Params(slot.Point))))))),
                    TestRunner.AtPath(Map(("feature", Map(("binary", Map(("active", true))))))));
                object? Write(IEnumerable<byte[]> chunks)
                {
                    var args = new Dictionary<string, object?>(Params(slot.Point))
                    {
                        [field] = BinarySource.Stream(sdk, chunks, name: "part.bin"),
                    };
                    if (ActionOf(slot.Point) is string action)
                    {
                        args["$action"] = action;
                    }
                    var ent = (ProjectNameEntityBase)slot.Accessor.Invoke(sdk, new object?[] { null })!;
                    return "create" == slot.Op ? ent.Create(args)
                        : "patch" == slot.Op ? ent.Patch(args) : ent.Update(args);
                }
                IEnumerable<byte[]> Copied()
                {
                    yield return Encoding.UTF8.GetBytes("whole ");
                    Apart(() => Write(new List<byte[]> { Encoding.UTF8.GetBytes("other") }));
                    yield return Encoding.UTF8.GetBytes("part");
                }
                var made = (ProjectNameEntityBase)Apart(() => Write(Copied()))!;
                var id = Convert.ToString((made.Data() as Dictionary<string, object?>)!["id"],
                    System.Globalization.CultureInfo.InvariantCulture)!;
                var store = sdk.Features.OfType<ProjectNameSdk.Feature.TestFeature>().Single().Slots();
                Check(Equals(10L, ((((store[slot.Entity] as Dictionary<string, object?>)![id]
                    as Dictionary<string, object?>)![field] as Dictionary<string, object?>)!["size"])), Text(store));
            });
        }
        return out_;
    }

    // The same handle in test mode, against the test feature's byte store: no
    // listener, every slot seeded or written through the feature itself.
    [Fact]
    public void TheStoreAnswersEverySlotOffline()
    {
        if (Nothing() || Lacking("store", NoRead()))
        {
            return;
        }
        var cases = StoreCases();
        var failures = new List<string>();
        try
        {
            foreach (var (name, run) in cases)
            {
                try
                {
                    run();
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

        var line = "binary: store ran " + cases.Count + " case(s), " + failures.Count + " failed";
        Console.WriteLine(line);
        _out.WriteLine(line);
        foreach (var failure in failures)
        {
            _out.WriteLine("FAILED " + failure);
        }

        Assert.Empty(failures);
    }
}
