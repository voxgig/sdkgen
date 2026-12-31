// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity.

using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk;

namespace ProjectNameSdk.Test;

public class CodecTest
{
    private readonly ITestOutputHelper _out;

    public CodecTest(ITestOutputHelper output)
    {
        _out = output;
    }

    private static readonly Encoding Latin1 = Encoding.Latin1;

    private sealed record Arrived(string Method, string Url, Dictionary<string, string> Headers, byte[] Body);

    private sealed record Expect(string Name, string Value, string? Filename = null, string? Type = null,
        bool File = false);

    private sealed record CodecCase(string Name, Action<Listener> Run);

    // A loopback origin that keeps each request and answers as the case says.
    private sealed class Listener : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly List<Arrived> _arrivals = new();

        public readonly string Base;
        public int Status = 200;
        public string Type = "application/json";
        public byte[] Body = Array.Empty<byte>();

        public Listener()
        {
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Task.Run(Serve);
        }

        public void Dispose() => _listener.Stop();

        public void Answer(string type, byte[] body)
        {
            Type = type;
            Body = body;
        }

        public void Reset()
        {
            lock (_arrivals)
            {
                _arrivals.Clear();
            }
            Status = 200;
            Type = "application/json";
            Body = Array.Empty<byte>();
        }

        public Arrived Last()
        {
            lock (_arrivals)
            {
                Assert.True(0 < _arrivals.Count, "nothing arrived");
                return _arrivals[^1];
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
                using (conn)
                {
                    try
                    {
                        Handle(conn.GetStream());
                    }
                    catch (IOException)
                    {
                    }
                }
            }
        }

        private void Handle(NetworkStream stream)
        {
            var head = new List<byte>();
            while (head.Count < 4 || !(head[^4] == '\r' && head[^3] == '\n' && head[^2] == '\r' && head[^1] == '\n'))
            {
                var b = stream.ReadByte();
                if (b < 0)
                {
                    return;
                }
                head.Add((byte)b);
            }
            var lines = Latin1.GetString(head.ToArray()).Split("\r\n");
            var first = lines[0].Split(' ');
            var headers = new Dictionary<string, string>();
            foreach (var line in lines.Skip(1).Where(l => l != ""))
            {
                var colon = line.IndexOf(':');
                headers[line.Substring(0, colon).Trim().ToLowerInvariant()] = line.Substring(colon + 1).Trim();
            }
            var body = new byte[int.TryParse(headers.GetValueOrDefault("content-length"), out var n) ? n : 0];
            for (var got = 0; got < body.Length;)
            {
                var read = stream.Read(body, got, body.Length - got);
                if (read <= 0)
                {
                    break;
                }
                got += read;
            }
            lock (_arrivals)
            {
                _arrivals.Add(new Arrived(first[0], 1 < first.Length ? first[1] : "", headers, body));
            }
            var reply = Latin1.GetBytes("HTTP/1.1 " + Status + " X\r\nContent-Type: " + Type +
                "\r\nContent-Length: " + Body.Length + "\r\nConnection: close\r\n\r\n");
            stream.Write(reply, 0, reply.Length);
            stream.Write(Body, 0, Body.Length);
        }
    }

    private static Dictionary<string, object?> Config() => SdkConfig.SharedConfig();

    // The entity accessors of the client, by entity name.
    private static Dictionary<string, MethodInfo> Accessors(ProjectNameSDK client)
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

    // Headers that state a transfer's length, range or condition. A value of a
    // test's own there would spoil it, so a point that requires one goes without.
    private static readonly string[] TransferHeaders =
        { "accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range" };

    // What a call on the point must carry: its path parameters, and the
    // fields its selector requires to exist.
    private static Dictionary<string, object?> Params(Dictionary<string, object?> point)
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
        foreach (var arg in ((point.GetValueOrDefault("args") as Dictionary<string, object?>)
            ?.GetValueOrDefault("header") as List<object?> ?? new List<object?>()).OfType<Dictionary<string, object?>>())
        {
            var name = arg["name"] as string ?? "";
            if (TransferHeaders.Contains((arg.GetValueOrDefault("orig") as string ?? name).ToLowerInvariant()))
            {
                out_.Remove(name);
            }
        }
        return out_;
    }

    private static string? ActionOf(Dictionary<string, object?> point) =>
        (point.GetValueOrDefault("select") as Dictionary<string, object?>)?.GetValueOrDefault("$action") as string;

    private static readonly string[] Writes = { "create", "update", "patch" };

    private static string LabelOf(string ename, string opname, Dictionary<string, object?> point)
    {
        var action = ActionOf(point);
        return ename + "." + opname + (action == null ? "" : ":" + action);
    }

    private static bool IsCoded(Dictionary<string, object?> point, string side) =>
        ((point.GetValueOrDefault(side) as Dictionary<string, object?>)?.GetValueOrDefault("kind") as string)
            is "form" or "multipart" or "raw";

    // Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
    // sends the body of a write and reads the answer of a load.
    private static List<(string Label, bool Driven)> Coded()
    {
        var out_ = new List<(string Label, bool Driven)>();
        var entities = Config().GetValueOrDefault("entity") as Dictionary<string, object?> ??
            new Dictionary<string, object?>();
        foreach (var ename in entities.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            var ops = (entities[ename] as Dictionary<string, object?>)?.GetValueOrDefault("op")
                as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            foreach (var opname in ops.Keys.OrderBy(k => k, StringComparer.Ordinal))
            {
                foreach (var point in ((ops[opname] as Dictionary<string, object?>)?.GetValueOrDefault("points")
                    as List<object?> ?? new List<object?>()).OfType<Dictionary<string, object?>>())
                {
                    var sends = IsCoded(point, "body");
                    var answers = IsCoded(point, "response");
                    if (sends || answers)
                    {
                        out_.Add((LabelOf(ename, opname, point),
                            (sends && Writes.Contains(opname)) || (answers && "load" == opname)));
                    }
                }
            }
        }
        return out_;
    }

    private static bool RawBinary(Dictionary<string, object?> point, string side) =>
        point.GetValueOrDefault(side) is Dictionary<string, object?> part &&
        "raw".Equals(part.GetValueOrDefault("kind")) && part.GetValueOrDefault("binary") is true;

    private static List<Dictionary<string, object?>> PointsOf(Dictionary<string, object?> ops, string opname) =>
        ((ops.GetValueOrDefault(opname) as Dictionary<string, object?>)?.GetValueOrDefault("points")
            as List<object?> ?? new List<object?>()).OfType<Dictionary<string, object?>>().ToList();

    // The transfer header a call must give to reach an endpoint. The suite has no value for
    // one, so it leaves the endpoint out and says so. A call reaches its operation's only
    // endpoint, and the only one without an action, whatever it lacks.
    private static string? TransferHeader(Dictionary<string, object?> ops, string opname,
        Dictionary<string, object?> point)
    {
        if (2 > PointsOf(ops, opname).Count(one => ActionOf(point) != null || ActionOf(one) == null))
        {
            return null;
        }
        var exist = (point.GetValueOrDefault("select") as Dictionary<string, object?>)
            ?.GetValueOrDefault("exist") as List<object?> ?? new List<object?>();
        return ((point.GetValueOrDefault("args") as Dictionary<string, object?>)
            ?.GetValueOrDefault("header") as List<object?> ?? new List<object?>())
            .OfType<Dictionary<string, object?>>().Where(arg => exist.Contains(arg["name"]))
            .Select(arg => arg.GetValueOrDefault("orig") as string ?? arg["name"] as string ?? "")
            .FirstOrDefault(wire => TransferHeaders.Contains(wire.ToLowerInvariant()));
    }

    // A binary slot as the generator defines it: a raw binary load reads it,
    // a raw binary update, patch or create writes it, and an unnamed write is
    // a slot only beside an unnamed read. An endpoint left out moves none.
    private sealed record SlotDef(string Name, Dictionary<string, object?>? Read, string? WriteOp,
        Dictionary<string, object?>? Write);

    private static List<SlotDef> EntitySlots(Dictionary<string, object?> ops)
    {
        var slots = new SortedDictionary<string, SlotDef>(StringComparer.Ordinal);
        foreach (var point in PointsOf(ops, "load").Where(p => RawBinary(p, "response")))
        {
            var name = ActionOf(point) ?? "";
            slots.TryAdd(name, new SlotDef(name, point, null, null));
        }
        foreach (var opname in new[] { "update", "patch", "create" })
        {
            foreach (var point in PointsOf(ops, opname).Where(p => RawBinary(p, "body")))
            {
                var name = ActionOf(point) ?? "";
                if ("" == name && !slots.ContainsKey(""))
                {
                    continue;
                }
                var slot = slots.GetValueOrDefault(name) ?? new SlotDef(name, null, null, null);
                slots[name] = slot.Write == null ? slot with { WriteOp = opname, Write = point } : slot;
            }
        }
        return slots.Values.Select(slot => slot with
        {
            Read = slot.Read != null && TransferHeader(ops, "load", slot.Read) == null ? slot.Read : null,
            Write = slot.Write != null && TransferHeader(ops, slot.WriteOp!, slot.Write) == null ? slot.Write : null,
        }).ToList();
    }

    private static Dictionary<string, object?> Select(Dictionary<string, object?> point)
    {
        var action = ActionOf(point);
        return action == null
            ? new Dictionary<string, object?>()
            : new Dictionary<string, object?> { ["$action"] = action };
    }

    private static Dictionary<string, object?> Merge(params Dictionary<string, object?>[] maps)
    {
        var out_ = new Dictionary<string, object?>();
        foreach (var map in maps)
        {
            foreach (var kv in map)
            {
                out_[kv.Key] = kv.Value;
            }
        }
        return out_;
    }

    private static byte[] Content(string name) => Latin1.GetBytes("file:" + name + "\u0000ÿ\r\n--");

    private static string Text(byte[] bytes) => Latin1.GetString(bytes);

    private static Exception Unwrapped(Exception err) =>
        err is TargetInvocationException { InnerException: { } inner } ? inner : err;

    private static object? Op(ProjectNameEntityBase ent, string opname, Dictionary<string, object?> args)
    {
        return opname switch
        {
            "load" => ent.Load(args),
            "create" => ent.Create(args),
            "update" => ent.Update(args),
            "patch" => ent.Patch(args),
            _ => throw new InvalidOperationException("no operation " + opname),
        };
    }

    // The entity's Binary(slot), whose parameter the model decides.
    private static object Handle(ProjectNameEntityBase ent, string? slot)
    {
        var binary = ent.GetType().GetMethod("Binary") ??
            throw new InvalidOperationException(ent.GetName() + " has no Binary()");
        var args = 0 == binary.GetParameters().Length ? Array.Empty<object?>() : new object?[] { slot };
        return binary.Invoke(ent, args)!;
    }

    private static object? Call(object target, string method, params object?[] args)
    {
        try
        {
            return target.GetType().GetMethod(method)!.Invoke(target, args);
        }
        catch (Exception err)
        {
            throw Unwrapped(err);
        }
    }

    // The data a form or multipart point is sent, and the parts it must arrive as.
    private static (Dictionary<string, object?> Data, List<Expect> Expect) Plan(Dictionary<string, object?> body)
    {
        var data = new Dictionary<string, object?>();
        var expect = new List<Expect>();
        var form = "form".Equals(body.GetValueOrDefault("kind"));
        foreach (var field in (body.GetValueOrDefault("fields") as List<object?> ?? new List<object?>())
            .OfType<Dictionary<string, object?>>())
        {
            var name = (string)field["name"]!;
            if (field.GetValueOrDefault("binary") is true)
            {
                var type = form ? null : field.GetValueOrDefault("media") as string ?? "application/octet-stream";
                data[name] = BinarySource.Bytes(Content(name), "/local/dir/" + name + ".bin", type);
                expect.Add(form ? new Expect(name, Text(Content(name)))
                    : new Expect(name, Text(Content(name)),
                        name.Substring(name.LastIndexOfAny(new[] { '/', '\\' }) + 1) + ".bin", type, true));
            }
            else if ("deepObject".Equals(field.GetValueOrDefault("style")))
            {
                var list = field.GetValueOrDefault("list") is true;
                var inner = new List<object?> { new Dictionary<string, object?> { ["e"] = new List<object?> { "f" } } };
                data[name] = list ? new List<object?> { "a", "b c" }
                    : new Dictionary<string, object?> { ["a"] = "b c", ["d"] = inner };
                expect.Add(new Expect(name + (list ? "[]" : "[a]"), list ? "a" : "b c"));
                expect.Add(new Expect(name + (list ? "[]" : "[d][0][e][]"), list ? "b c" : "f"));
            }
            else if (field.GetValueOrDefault("list") is true)
            {
                data[name] = new List<object?> { "a", "b c" };
                expect.Add(new Expect(name, "a"));
                expect.Add(new Expect(name, "b c"));
            }
            else if (field.GetValueOrDefault("join") is string join)
            {
                data[name] = new List<object?> { "a", "b" };
                expect.Add(new Expect(name, "a" + join + "b"));
            }
            else
            {
                data[name] = "v\"" + name + "\r\n";
                expect.Add(new Expect(name, Text(Encoding.UTF8.GetBytes("v\"" + name + "\r\n"))));
            }
        }
        return (data, expect);
    }

    private static List<Expect> Multipart(Arrived arrived)
    {
        var type = arrived.Headers.GetValueOrDefault("content-type") ?? "";
        var boundary = Regex.Match(type, "boundary=([^;]+)");
        Assert.True(boundary.Success, "no boundary in " + type);
        var delim = "--" + boundary.Groups[1].Value;
        var text = Text(arrived.Body);
        Assert.True(text.EndsWith(delim + "--\r\n"), "the body does not close");
        var chunks = text.Split(delim);
        var parts = new List<Expect>();
        foreach (var chunk in chunks.Skip(1).Take(chunks.Length - 2))
        {
            var at = chunk.IndexOf("\r\n\r\n", StringComparison.Ordinal);
            var head = chunk.Substring(2, at - 2);
            var content = chunk.Substring(at + 4, chunk.Length - at - 6);
            var disp = Regex.Match(head,
                "^Content-Disposition: form-data; name=\"([^\"]*)\"(?:; filename=\"([^\"]*)\")?\r?$",
                RegexOptions.Multiline);
            Assert.True(disp.Success, "a part without a disposition: " + head);
            var ctype = Regex.Match(head, "^Content-Type: (.*?)\r?$", RegexOptions.Multiline);
            parts.Add(disp.Groups[2].Success
                ? new Expect(disp.Groups[1].Value, content, disp.Groups[2].Value,
                    ctype.Success ? ctype.Groups[1].Value : null, true)
                : new Expect(disp.Groups[1].Value, content));
        }
        return parts;
    }

    private static List<Expect> Form(Arrived arrived)
    {
        var pairs = new List<Expect>();
        var text = Text(arrived.Body);
        if ("" == text)
        {
            return pairs;
        }
        foreach (var pair in text.Split('&'))
        {
            var eq = pair.IndexOf('=');
            pairs.Add(eq < 0 ? new Expect(Unescape(pair), "")
                : new Expect(Unescape(pair.Substring(0, eq)), Unescape(pair.Substring(eq + 1))));
        }
        return pairs;
    }

    // The bytes of a form-escaped text, as latin1.
    private static string Unescape(string text)
    {
        var bytes = new List<byte>();
        for (var i = 0; i < text.Length; i++)
        {
            if ('+' == text[i])
            {
                bytes.Add(0x20);
            }
            else if ('%' == text[i])
            {
                bytes.Add(Convert.ToByte(text.Substring(i + 1, 2), 16));
                i += 2;
            }
            else
            {
                bytes.Add((byte)text[i]);
            }
        }
        return Text(bytes.ToArray());
    }

    // The cases, and in left the label of each endpoint left out with a line that names it.
    private static List<CodecCase> Cases(List<(string Label, string Line)> left)
    {
        var cases = new List<CodecCase>();
        var probe = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?> { ["base"] = "http://127.0.0.1:1", ["auth"] = new Dictionary<string, object?> { ["active"] = false } }));
        var accessors = Accessors(probe);
        var entities = Config().GetValueOrDefault("entity") as Dictionary<string, object?> ??
            new Dictionary<string, object?>();

        foreach (var ename in entities.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            if (!accessors.TryGetValue(ename, out var accessor))
            {
                continue;
            }
            var session = accessor.Invoke(probe, new object?[] { null }) is IBinarySession;
            var ops = (entities[ename] as Dictionary<string, object?>)?.GetValueOrDefault("op")
                as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            var writers = EntitySlots(ops).Where(s => s.Write != null).ToDictionary(s => s.Name, s => s.WriteOp);

            foreach (var opname in ops.Keys.OrderBy(k => k, StringComparer.Ordinal))
            {
                var points = (ops[opname] as Dictionary<string, object?>)?.GetValueOrDefault("points")
                    as List<object?> ?? new List<object?>();
                foreach (var point in points.OfType<Dictionary<string, object?>>())
                {
                    var action = ActionOf(point);
                    var label = LabelOf(ename, opname, point);
                    var rb = point.GetValueOrDefault("body") as Dictionary<string, object?>;
                    var rs = point.GetValueOrDefault("response") as Dictionary<string, object?>;
                    var rbkind = rb?.GetValueOrDefault("kind") as string;
                    var writes = Writes.Contains(opname);
                    ProjectNameEntityBase Entity(ProjectNameSDK client) =>
                        (ProjectNameEntityBase)accessor.Invoke(client, new object?[] { null })!;

                    var needs = TransferHeader(ops, opname, point);
                    if (needs != null)
                    {
                        if (IsCoded(point, "body") || IsCoded(point, "response"))
                        {
                            left.Add((label, "codec: " + label + " left out, its endpoint requires " + needs));
                        }
                        continue;
                    }

                    if (("form" == rbkind || "multipart" == rbkind) && writes)
                    {
                        cases.Add(new CodecCase(label + " sends a " + rbkind + " body", net =>
                        {
                            var (data, expect) = Plan(rb!);
                            net.Answer("application/json", Encoding.UTF8.GetBytes("{\"id\":\"p1\"}"));
                            Op(Entity(Client(net)), opname, Merge(Params(point), Select(point), data));
                            var arrived = net.Last();
                            var got = "form" == rbkind ? Form(arrived) : Multipart(arrived);
                            if ("form" == rbkind)
                            {
                                Assert.Equal(rb!["media"], arrived.Headers.GetValueOrDefault("content-type"));
                            }
                            Assert.Equal(expect, got.Where(g => expect.Exists(e => e.Name == g.Name)).ToList());
                        }));
                    }

                    var rawBinary = "raw" == rbkind && rb!.GetValueOrDefault("binary") is true;
                    var slotted = rawBinary && writers.GetValueOrDefault(action ?? "") == opname;

                    // An upload session's append is its driver's, not a slot.
                    if ("raw" == rbkind && writes && !(session && rawBinary && !slotted))
                    {
                        var way = slotted ? "binary" : rawBinary ? "plain binary" : "text";
                        cases.Add(new CodecCase(label + " sends a raw " + way + " body", net =>
                        {
                            net.Answer("application/json", Encoding.UTF8.GetBytes("{\"id\":\"p1\"}"));
                            var ent = Entity(Client(net));
                            ent.Data(Params(point));
                            ent.Match(Params(point));
                            if (slotted)
                            {
                                var got = Call(Handle(ent, action), "Put",
                                    BinarySource.Bytes(Content(label), type: rb["media"] as string), null, null);
                                Assert.Same(ent, got);
                                Assert.Equal(Content(label), net.Last().Body);
                            }
                            else if (rawBinary)
                            {
                                var got = Op(ent, opname, Merge(Params(point), Select(point),
                                    new Dictionary<string, object?>
                                    {
                                        ["$body"] = BinarySource.Bytes(Content(label), type: rb["media"] as string),
                                    }));
                                Assert.Same(ent, got);
                                Assert.Equal(Content(label), net.Last().Body);
                            }
                            else
                            {
                                Op(ent, opname, Merge(Select(point),
                                    new Dictionary<string, object?> { ["$body"] = "text \"" + label + "\"\n" }));
                                Assert.Equal("text \"" + label + "\"\n", Encoding.UTF8.GetString(net.Last().Body));
                            }
                            Assert.Equal(rb["media"], net.Last().Headers.GetValueOrDefault("content-type"));
                        }));
                    }

                    if ("raw" == rbkind && writes)
                    {
                        cases.Add(new CodecCase(label + " refuses a bare stream past limit.buffer, read no further", net =>
                        {
                            var small = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
                            {
                                ["base"] = net.Base,
                                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                                ["limit"] = new Dictionary<string, object?> { ["buffer"] = 1024 },
                            }));
                            var stream = new Pulled(64, 512);
                            var ent = Entity(small);
                            ent.Data(Params(point));
                            ent.Match(Params(point));
                            var refused = Assert.ThrowsAny<ProjectNameError>(() => Op(ent, opname,
                                Merge(Params(point), Select(point), new Dictionary<string, object?> { ["$body"] = stream })));
                            Assert.Equal("binary_too_large", refused.Code);
                            Assert.Contains("BinarySource.Stream(", refused.Message);
                            Assert.True(stream.Count <= 4, "the stream was read on to chunk " + stream.Count);
                            Assert.Throws<Xunit.Sdk.TrueException>(() => net.Last());

                            net.Answer("application/json", Encoding.UTF8.GetBytes("{\"id\":\"p1\"}"));
                            Op(ent, opname, Merge(Params(point), Select(point),
                                new Dictionary<string, object?> { ["$body"] = new Pulled(1, 1024) }));
                            Assert.Equal(1024, net.Last().Body.Length);
                        }));
                    }

                    if ("raw".Equals(rs?.GetValueOrDefault("kind")) && "load" == opname)
                    {
                        var binary = rs!.GetValueOrDefault("binary") is true;
                        cases.Add(new CodecCase(label + " reads a raw " + (binary ? "binary" : "text") + " body", net =>
                        {
                            var ent = Entity(Client(net));
                            ent.Data(Params(point));
                            ent.Match(Params(point));
                            if (binary)
                            {
                                net.Answer((string)rs["media"]!, Content(label));
                                var bytes = Call(Handle(ent, action), "Bytes", null, null);
                                Assert.Equal(Content(label), bytes);
                                var refused = Assert.ThrowsAny<ProjectNameError>(() =>
                                    ent.Load(Merge(Params(point), Select(point))));
                                Assert.Equal("binary_sink_required", refused.Code);
                            }
                            else
                            {
                                net.Answer((string)rs["media"]!, Encoding.UTF8.GetBytes("café " + label));
                                var explain = new Dictionary<string, object?>();
                                var got = ent.Load(Merge(Params(point), Select(point)),
                                    new Dictionary<string, object?> { ["explain"] = explain });
                                Assert.Same(ent, got);
                                Assert.Equal("café " + label,
                                    (ent.Data() as Dictionary<string, object?>)?.GetValueOrDefault("$body"));
                                Assert.Equal("café " + label,
                                    (explain.GetValueOrDefault("result") as Dictionary<string, object?>)
                                        ?.GetValueOrDefault("text"));
                            }
                        }));
                    }
                }
            }
        }
        return cases.Concat(StoreCases(accessors)).ToList();
    }

    // A caller's bare stream: chunks of zeros, counted as they are pulled.
    private sealed class Pulled : Stream
    {
        private readonly int _chunks;
        private readonly int _size;
        public int Count;

        public Pulled(int chunks, int size)
        {
            _chunks = chunks;
            _size = size;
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
            if (_chunks <= Count)
            {
                return 0;
            }
            Count++;
            var n = Math.Min(count, _size);
            Array.Clear(buffer, offset, n);
            return n;
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private static Dictionary<string, object?>? ByAction(List<object?>? points, string slot)
    {
        return (points ?? new List<object?>()).OfType<Dictionary<string, object?>>()
            .FirstOrDefault(p => (ActionOf(p) ?? "") == slot);
    }

    // The slots of an entity that answer bytes, by name, and the write points
    // of any binary field, so the test feature's byte store is driven offline.
    private static List<CodecCase> StoreCases(Dictionary<string, MethodInfo> accessors)
    {
        var cases = new List<CodecCase>();
        var entities = Config().GetValueOrDefault("entity") as Dictionary<string, object?> ??
            new Dictionary<string, object?>();
        foreach (var ename in entities.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            if (!accessors.TryGetValue(ename, out var accessor))
            {
                continue;
            }
            var ops = (entities[ename] as Dictionary<string, object?>)?.GetValueOrDefault("op")
                as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            ProjectNameEntityBase Entity(ProjectNameSDK client) =>
                (ProjectNameEntityBase)accessor.Invoke(client, new object?[] { null })!;

            var plainCreate = PointsOf(ops, "create").OfType<Dictionary<string, object?>>()
                .FirstOrDefault(p => ActionOf(p) == null && p.GetValueOrDefault("body") == null &&
                    "raw" != ((p.GetValueOrDefault("response") as Dictionary<string, object?>)?.GetValueOrDefault("kind") as string));
            var plainLoad = PointsOf(ops, "load").FirstOrDefault(p => ActionOf(p) == null &&
                "raw" != ((p.GetValueOrDefault("response") as Dictionary<string, object?>)?.GetValueOrDefault("kind") as string) &&
                p.GetValueOrDefault("active") is not false &&
                TransferHeader(ops, "load", p) == null);
            if (plainCreate != null && plainLoad != null)
            {
                cases.Add(new CodecCase(ename + ": a record created where nothing was seeded is kept", net =>
                {
                    var client = ProjectNameSDK.TestSDK(null, null);
                    var carried = Params(plainLoad);
                    carried.Remove("id");
                    var made = (ProjectNameEntityBase)Entity(client).Create(Merge(carried, Params(plainCreate),
                        new Dictionary<string, object?> { ["title"] = "kept" }))!;
                    var id = (made.Data() as Dictionary<string, object?>)!["id"];
                    var again = Entity(client);
                    again.Load(Merge(Params(plainLoad), new Dictionary<string, object?> { ["id"] = id }));
                    Assert.Equal(id, (again.Data() as Dictionary<string, object?>)?.GetValueOrDefault("id"));
                }));
            }

            var slots = EntitySlots(ops);
            var reads = slots.Where(s => s.Read != null).ToDictionary(s => s.Name, s => s.Read!);

            // A plain raw binary body, in test mode: the operation it is, its bytes not kept.
            var plainSession = Entity(ProjectNameSDK.TestSDK(null, null)) is IBinarySession;
            foreach (var opname in new[] { "create", "update", "patch" })
            {
                foreach (var point in PointsOf(ops, opname).Where(p => RawBinary(p, "body") &&
                    !slots.Any(s => s.Name == (ActionOf(p) ?? "")) && !plainSession &&
                    TransferHeader(ops, opname, p) == null))
                {
                    cases.Add(new CodecCase(ename + "." + opname + ": a plain raw binary body is answered as the " +
                        "operation offline", net =>
                    {
                        var id = Params(point);
                        var client = ProjectNameSDK.TestSDK(new Dictionary<string, object?>
                        {
                            ["entity"] = new Dictionary<string, object?>
                            {
                                [ename] = "create" == opname ? new Dictionary<string, object?>()
                                    : new Dictionary<string, object?> { ["p1"] = new Dictionary<string, object?>(id) },
                            },
                        }, null);
                        var ent = Entity(client);
                        var got = (ProjectNameEntityBase)Op(ent, opname, Merge(id, Select(point),
                            new Dictionary<string, object?>
                            {
                                ["$body"] = BinarySource.Bytes(Content("plain"),
                                    type: (point["body"] as Dictionary<string, object?>)!["media"] as string),
                            }))!;
                        var data = (Dictionary<string, object?>)got.Data()!;
                        var response = point.GetValueOrDefault("response") as Dictionary<string, object?>;
                        var text = "raw" == response?.GetValueOrDefault("kind") as string;
                        if (!text && "create" == opname)
                        {
                            Assert.NotNull(data.GetValueOrDefault("id"));
                        }
                        else if (!text)
                        {
                            Assert.All(id, kv => Assert.Equal(kv.Value, data.GetValueOrDefault(kv.Key)));
                        }
                        Assert.DoesNotContain("file:plain", System.Text.Json.JsonSerializer.Serialize(data));
                    }));
                }
            }

            if (0 < reads.Count)
            {
                cases.Add(new CodecCase(ename + ": Data() refuses a binary source, and keeps the record it had", net =>
                {
                    var ent = Entity(Client(net));
                    ent.Data(new Dictionary<string, object?> { ["title"] = "kept" });
                    var refused = Assert.ThrowsAny<ProjectNameError>(() => ent.Data(new Dictionary<string, object?>
                    {
                        ["title"] = "lost",
                        ["meta"] = new Dictionary<string, object?> { ["file"] = BinarySource.Bytes("x") },
                    }));
                    Assert.Equal("binary_source_refused", refused.Code);
                    Assert.Contains("meta.file", refused.Message);
                    Assert.Equal(new Dictionary<string, object?> { ["title"] = "kept" }, ent.Data());
                }));
            }

            (ProjectNameSDK Client, ProjectNameEntityBase Ent) Offline(Dictionary<string, object?> point,
                Dictionary<string, object?>? binary = null)
            {
                var id = Params(point);
                var testopts = new Dictionary<string, object?>
                {
                    ["entity"] = new Dictionary<string, object?>
                    {
                        [ename] = new Dictionary<string, object?> { ["p1"] = new Dictionary<string, object?>(id) },
                    },
                };
                if (binary != null)
                {
                    testopts["binary"] = binary;
                }
                var client = ProjectNameSDK.TestSDK(testopts, null);
                var ent = Entity(client);
                ent.Data(id);
                ent.Match(id);
                return (client, ent);
            }

            foreach (var (slot, point) in reads)
            {
                cases.Add(new CodecCase(ename + ": slot \"" + slot + "\" never written answers 404, and a seeded one its bytes", net =>
                {
                    var (_, ent) = Offline(point);
                    var missing = Assert.ThrowsAny<ProjectNameError>(() => Call(Handle(ent, slot == "" ? null : slot),
                        "Bytes", null, null));
                    Assert.Equal(404, missing.Status);

                    var media = (point["response"] as Dictionary<string, object?>)!["media"];
                    var (_, seeded) = Offline(point, new Dictionary<string, object?>
                    {
                        [ename] = new Dictionary<string, object?>
                        {
                            ["p1"] = new Dictionary<string, object?>
                            {
                                [slot == "" ? "$body" : slot] = new Dictionary<string, object?>
                                {
                                    ["data"] = "seed\u0000" + slot,
                                    ["type"] = media,
                                },
                            },
                        },
                    });
                    Assert.Equal(Encoding.UTF8.GetBytes("seed\u0000" + slot),
                        Call(Handle(seeded, slot == "" ? null : slot), "Bytes", null, null));
                }));
            }

            foreach (var (slot, point) in reads)
            {
                var writePoint = slots.Single(s => s.Name == slot).Write;
                cases.Add(new CodecCase(ename + ": slot \"" + slot + "\" answers the store's table of conditions and ranges", net =>
                {
                    var seed = Encoding.UTF8.GetBytes("0123456789");
                    var sum = System.Security.Cryptography.SHA256.HashData(seed);
                    var etag = "\"" + Convert.ToHexString(sum, 0, 16).ToLowerInvariant() + "\"";
                    var media = (point["response"] as Dictionary<string, object?>)!["media"];
                    ProjectNameSDK Store(Dictionary<string, object?> headers) =>
                        ProjectNameSDK.TestSDK(new Dictionary<string, object?>
                        {
                            ["entity"] = new Dictionary<string, object?>
                            {
                                [ename] = new Dictionary<string, object?> { ["p1"] = Params(point) },
                            },
                            ["binary"] = new Dictionary<string, object?>
                            {
                                [ename] = new Dictionary<string, object?>
                                {
                                    ["p1"] = new Dictionary<string, object?>
                                    {
                                        [slot == "" ? "$body" : slot] = new Dictionary<string, object?>
                                        {
                                            ["data"] = "0123456789",
                                            ["type"] = media,
                                        },
                                    },
                                },
                            },
                        }, TestRunner.AtPath(new Dictionary<string, object?>
                        {
                            ["headers"] = headers,
                            ["feature"] = new Dictionary<string, object?>
                            {
                                ["binary"] = new Dictionary<string, object?> { ["active"] = false },
                            },
                        }));
                    ProjectNameEntityBase Seeded(Dictionary<string, object?> headers)
                    {
                        var ent = Entity(Store(headers));
                        ent.Data(Params(point));
                        ent.Match(null == writePoint ? Params(point) : Merge(Params(point), Params(writePoint)));
                        return ent;
                    }
                    // The bytes a read answers, or its status where it answers none.
                    object? Read(Dictionary<string, object?> headers, ProjectNameEntityBase? ent = null)
                    {
                        var explain = new Dictionary<string, object?>();
                        try
                        {
                            var got = Latin1.GetString((byte[])Call(Handle(ent ?? Seeded(headers),
                                slot == "" ? null : slot), "Bytes", null,
                                new Dictionary<string, object?> { ["explain"] = explain })!);
                            var status = explain.GetValueOrDefault("result") switch
                            {
                                Result result => result.Status,
                                Dictionary<string, object?> result => Convert.ToInt32(result.GetValueOrDefault("status")),
                                _ => -1,
                            };
                            return 200 == status || 206 == status ? got : status;
                        }
                        catch (ProjectNameError err)
                        {
                            return err.Status;
                        }
                    }
                    int? Put(ProjectNameEntityBase ent, object body)
                    {
                        try
                        {
                            Call(Handle(ent, slot == "" ? null : slot), "Put", body, null, null);
                            return null;
                        }
                        catch (ProjectNameError err)
                        {
                            return err.Status;
                        }
                    }
                    Dictionary<string, object?> H(params (string, string)[] pairs) =>
                        pairs.ToDictionary(p => p.Item1, p => (object?)p.Item2);

                    // The core read takes a 200 alone: a range a caller's header asks
                    // for is answered 206 and refused by its status. The partial
                    // bodies are the binary suite's store cases.
                    Assert.Equal("0123456789", Read(H()));
                    Assert.Equal(206, Read(H(("range", "bytes=2-4"))));
                    Assert.Equal(206, Read(H(("range", "bytes=7-"))));
                    Assert.Equal(206, Read(H(("range", "bytes=-3"))));
                    Assert.Equal(206, Read(H(("range", "bytes=8-20"))));
                    Assert.Equal(206, Read(H(("range", "bytes=-20"))));
                    Assert.Equal(416, Read(H(("range", "bytes=10-"))));
                    Assert.Equal(416, Read(H(("range", "bytes=-0"))));
                    Assert.Equal("0123456789", Read(H(("range", "bytes=4-2"))));
                    Assert.Equal("0123456789", Read(H(("range", "bytes=0-1,4-5"))));
                    Assert.Equal(304, Read(H(("if-none-match", etag))));
                    Assert.Equal(304, Read(H(("if-none-match", "\"other\", W/" + etag))));
                    Assert.Equal("0123456789", Read(H(("if-none-match", "\"other\""))));
                    Assert.Equal(412, Read(H(("if-match", "\"other\""))));
                    Assert.Equal("0123456789", Read(H(("if-match", etag))));
                    Assert.Equal(412, Read(H(("if-match", "W/" + etag))));
                    Assert.Equal("0123456789", Read(H(("range", "bytes=0-0"), ("if-range", "\"other\""))));
                    Assert.Equal(206, Read(H(("range", "bytes=0-0"), ("if-range", etag))));

                    // A route with no parameter keeps the explain record it finds, whose
                    // map the caller may be reading.
                    var store = Store(H());
                    var earlier = H(("query", "q"));
                    var explained = new Dictionary<string, object?> { ["test"] = earlier };
                    var ctx = store.GetUtility().MakeContext(new Dictionary<string, object?>
                    {
                        ["opname"] = "load",
                        ["ctrl"] = new Dictionary<string, object?> { ["explain"] = explained },
                    }, store.GetRootCtx());
                    ctx.Op = new Operation(new Dictionary<string, object?>
                    {
                        ["entity"] = ename,
                        ["name"] = "load",
                        ["input"] = "match",
                    });
                    ctx.Point = new Dictionary<string, object?>(point) { ["parts"] = new List<object?> { "one" } };
                    var answered = store.GetUtility().Fetcher(ctx, "http://mock.test/",
                        new Dictionary<string, object?> { ["method"] = "GET", ["headers"] = H() });
                    Assert.Equal(200, ((Dictionary<string, object?>)answered!)["status"]);
                    Assert.Equal(new[] { "query" }, earlier.Keys);
                    Assert.Equal(new[] { "query", "slot" },
                        ((Dictionary<string, object?>)explained["test"]!).Keys.OrderBy(key => key, StringComparer.Ordinal));

                    if (writePoint == null)
                    {
                        return;
                    }
                    var upload = BinarySource.Bytes(new byte[] { 0, 255, 1 }, type: "image/png");
                    Assert.Equal(412, Put(Seeded(H(("if-match", "\"other\""))), upload));
                    Assert.Equal(412, Put(Seeded(H(("if-none-match", "*"))), upload));
                    Assert.Equal(400, Put(Seeded(H(("repr-digest", "sha-256=:AAAA:"))), upload));
                    Assert.Null(Put(Seeded(H(("if-match", etag))), upload));
                    var plain = Seeded(H());
                    Assert.Null(Put(plain, upload));
                    Assert.Equal(Latin1.GetString(new byte[] { 0, 255, 1 }), Read(H(), plain));
                }));
            }

            foreach (var opname in new[] { "create", "update", "patch" })
            {
                foreach (var point in PointsOf(ops, opname).Where(p => TransferHeader(ops, opname, p) == null))
                {
                    var rb = point.GetValueOrDefault("body") as Dictionary<string, object?>;
                    var slot = ActionOf(point) ?? "";
                    if ("raw".Equals(rb?.GetValueOrDefault("kind")) && rb!.GetValueOrDefault("binary") is true &&
                        reads.ContainsKey(slot))
                    {
                        cases.Add(new CodecCase(ename + "." + opname + ": slot \"" + slot +
                            "\" round-trips offline, outside the record", net =>
                        {
                            var (client, ent) = Offline(point);
                            ent.Match(Merge(Params(reads[slot]), Params(point)));
                            var bytes = Content("offline " + slot);
                            var handle = Handle(ent, slot == "" ? null : slot);
                            Assert.Same(ent, Call(handle, "Put", BinarySource.Bytes(bytes, type: rb["media"] as string),
                                null, null));
                            Assert.Equal(bytes, Call(handle, "Bytes", null, null));
                            Assert.DoesNotContain("offline", System.Text.Json.JsonSerializer.Serialize(ent.Data()));
                            var store = client.Features.OfType<ProjectNameSdk.Feature.TestFeature>().Single().Slots();
                            var described = (((store[ename] as Dictionary<string, object?>)!["p1"]
                                as Dictionary<string, object?>)![slot] as Dictionary<string, object?>)!;
                            Assert.Equal(new[] { "etag", "size", "type" }, described.Keys.OrderBy(k => k, StringComparer.Ordinal).ToArray());
                            Assert.Equal((long)bytes.Length, described["size"]);
                        }));
                    }
                    if ("multipart".Equals(rb?.GetValueOrDefault("kind")) && "create" == opname)
                    {
                        foreach (var field in (rb!.GetValueOrDefault("fields") as List<object?> ?? new List<object?>())
                            .OfType<Dictionary<string, object?>>().Where(f => f.GetValueOrDefault("binary") is true))
                        {
                            var name = (string)field["name"]!;
                            if (!reads.TryGetValue(name, out var readPoint))
                            {
                                continue;
                            }
                            cases.Add(new CodecCase(ename + ".create: multipart field \"" + name +
                                "\" fills its slot offline", net =>
                            {
                                var client = ProjectNameSDK.TestSDK(new Dictionary<string, object?>
                                {
                                    ["entity"] = new Dictionary<string, object?> { [ename] = new Dictionary<string, object?>() },
                                }, null);
                                var bytes = Content("part " + name);
                                var ent = Entity(client);
                                ent.Create(Merge(Params(point), Select(point), new Dictionary<string, object?>
                                {
                                    [name] = BinarySource.Bytes(bytes, type: field.GetValueOrDefault("media") as string),
                                }));
                                Assert.DoesNotContain("part ", System.Text.Json.JsonSerializer.Serialize(ent.Data()));
                                var made = (Dictionary<string, object?>)ent.Data()!;
                                ent.Match(Params(readPoint).ToDictionary(kv => kv.Key,
                                    kv => made.GetValueOrDefault(kv.Key) ?? made.GetValueOrDefault("id")));
                                Assert.Equal(bytes, Call(Handle(ent, name), "Bytes", null, null));
                            }));
                        }
                    }
                }
            }
        }
        return cases;
    }

    private static ProjectNameSDK Client(Listener net) =>
        new(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = net.Base,
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
        }));

    [Fact]
    public void EveryBodyPointRoundTripsThroughAListener()
    {
        var left = new List<(string Label, string Line)>();
        var cases = Cases(left);
        var coded = Coded();
        var ran = 0;
        var failures = new List<string>();

        using var net = new Listener();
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

        var lines = left.Select(it => it.Line).ToList();
        if (0 < coded.Count && !coded.Exists(it => it.Driven))
        {
            lines.Add("codec: skipped, the suite sends what a write sends and reads what a load reads, "
                + "so it drives none of " + string.Join(", ", coded.Select(it => it.Label)));
        }
        foreach (var line in lines.Append("codec: ran " + ran + " case(s), " + failures.Count + " failed"))
        {
            Console.WriteLine(line);
            _out.WriteLine(line);
        }
        foreach (var failure in failures)
        {
            _out.WriteLine("FAILED " + failure);
        }

        Assert.True(0 < coded.Count, "no form, multipart or raw point was found");
        var missed = coded.Where(it => it.Driven && !left.Exists(gone => gone.Label == it.Label)
            && !cases.Exists(kase => kase.Name.StartsWith(it.Label + " ", StringComparison.Ordinal)));
        Assert.Equal("", string.Join(", ", missed.Select(it => it.Label)));
        Assert.Empty(failures);
    }
    private const string OriginSecret = "ORIGIN-SECRET-w2e3r4t5";
    private const string Capability = "CAPSIG-q1w2e3r4t5";

    // The credential where a listener may see it: where this API's own auth
    // puts it (a header, a Basic pair, a cookie, the query), or in the header
    // these cases set, which is all an API declaring no auth carries.
    private static bool Carries(Arrived arrived)
    {
        var basic = Regex.Match(arrived.Headers.GetValueOrDefault("authorization") ?? "", @"^basic\s+(\S+)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        var pair = "";
        if (basic.Success)
        {
            try
            {
                pair = Encoding.UTF8.GetString(Convert.FromBase64String(basic.Groups[1].Value));
            }
            catch (FormatException)
            {
            }
        }
        return arrived.Headers.Values.Any(v => v.Contains(OriginSecret)) || arrived.Url.Contains(OriginSecret) ||
            pair.Contains(OriginSecret);
    }

    // A loopback origin that hands each request, read whole, to its handler,
    // which writes the answer or holds the connection as a case needs.
    private sealed class Wire : IDisposable
    {
        private readonly TcpListener _listener;
        private readonly Action<Arrived, NetworkStream> _handle;
        private readonly bool _readBody;
        private readonly List<TcpClient> _open = new();
        public readonly List<(string Where, Arrived Arrived)> Arrivals = new();
        public readonly string Base;
        public readonly string Where;

        public Wire(string where, string host, Action<Arrived, NetworkStream> handle, bool readBody = true)
        {
            Where = where;
            _handle = handle;
            _readBody = readBody;
            _listener = new TcpListener(IPAddress.Loopback, 0);
            _listener.Start();
            Base = "http://" + host + ":" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            new Thread(Serve) { IsBackground = true }.Start();
        }

        public void Dispose()
        {
            _listener.Stop();
            lock (_open)
            {
                foreach (var conn in _open)
                {
                    conn.Dispose();
                }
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
                lock (_open)
                {
                    _open.Add(conn);
                }
                // A thread per connection: a held connection must not starve the pool.
                new Thread(() =>
                {
                    try
                    {
                        var stream = conn.GetStream();
                        var head = new List<byte>();
                        while (head.Count < 4 || !(head[^4] == '\r' && head[^3] == '\n' && head[^2] == '\r' && head[^1] == '\n'))
                        {
                            var b = stream.ReadByte();
                            if (b < 0)
                            {
                                return;
                            }
                            head.Add((byte)b);
                        }
                        var lines = Latin1.GetString(head.ToArray()).Split("\r\n");
                        var first = lines[0].Split(' ');
                        var headers = new Dictionary<string, string>();
                        foreach (var line in lines.Skip(1).Where(l => l != ""))
                        {
                            var colon = line.IndexOf(':');
                            headers[line.Substring(0, colon).Trim().ToLowerInvariant()] = line.Substring(colon + 1).Trim();
                        }
                        var body = new byte[_readBody && int.TryParse(headers.GetValueOrDefault("content-length"), out var n) ? n : 0];
                        for (var got = 0; got < body.Length;)
                        {
                            var read = stream.Read(body, got, body.Length - got);
                            if (read <= 0)
                            {
                                break;
                            }
                            got += read;
                        }
                        var arrived = new Arrived(first[0], 1 < first.Length ? first[1] : "", headers, body);
                        lock (Arrivals)
                        {
                            Arrivals.Add((Where, arrived));
                        }
                        _handle(arrived, stream);
                    }
                    catch (Exception)
                    {
                    }
                    finally
                    {
                        conn.Dispose();
                    }
                })
                { IsBackground = true }.Start();
            }
        }
    }

    private static void Reply(NetworkStream stream, int status, Dictionary<string, string> headers, byte[] body,
        bool close = true)
    {
        var head = "HTTP/1.1 " + status + " X\r\n";
        foreach (var kv in headers)
        {
            head += kv.Key + ": " + kv.Value + "\r\n";
        }
        head += "Content-Length: " + body.Length + "\r\n" + (close ? "Connection: close\r\n" : "") + "\r\n";
        var bytes = Latin1.GetBytes(head);
        stream.Write(bytes, 0, bytes.Length);
        stream.Write(body, 0, body.Length);
        stream.Flush();
    }

    // Each binary slot, by the way it moves.
    private static List<(MethodInfo Accessor, string Slot, Dictionary<string, object?> Point, string Way)> Slots()
    {
        var reads = new List<(MethodInfo, string, Dictionary<string, object?>, string)>();
        var writes = new List<(MethodInfo, string, Dictionary<string, object?>, string)>();
        var probe = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?> { ["base"] = "http://127.0.0.1:1", ["auth"] = new Dictionary<string, object?> { ["active"] = false } }));
        var accessors = Accessors(probe);
        var entities = Config().GetValueOrDefault("entity") as Dictionary<string, object?> ??
            new Dictionary<string, object?>();
        foreach (var ename in entities.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            if (!accessors.TryGetValue(ename, out var accessor))
            {
                continue;
            }
            var ops = (entities[ename] as Dictionary<string, object?>)?.GetValueOrDefault("op")
                as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            foreach (var slot in EntitySlots(ops))
            {
                if (slot.Read != null)
                {
                    reads.Add((accessor, slot.Name, slot.Read, "read"));
                }
                if (slot.Write != null)
                {
                    writes.Add((accessor, slot.Name, slot.Write, "write"));
                }
            }
        }
        return reads.Concat(writes).ToList();
    }

    private static bool Mentions(object? value, string text, int depth = 0)
    {
        return depth < 12 && value switch
        {
            null => false,
            string str => str.Contains(text),
            Exception err => err.Message.Contains(text),
            System.Collections.IDictionary map => map.Keys.Cast<object>().Any(k => Mentions(map[k], text, depth + 1)),
            System.Collections.IEnumerable list and not byte[] => list.Cast<object?>().Any(v => Mentions(v, text, depth + 1)),
            _ => false,
        };
    }

    // A slot's transfer and other origins, through the client's own handle:
    // the API redirects, a second origin records what reaches it. A download
    // follows bare of every credential, an upload is refused, and the
    // Location's query never reaches a diagnostic.
    [Fact]
    public void OriginsAreTheTransfersToDecide()
    {
        var slots = Slots();
        if (0 == slots.Count)
        {
            foreach (var said in new[] { "binary: origins skipped, this SDK declares no binary slot",
                "binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)" })
            {
                Console.WriteLine(said);
                _out.WriteLine(said);
            }
            return;
        }
        var lack = new[]
        {
            slots.Any(s => "read" == s.Way) ? "" : "no read slot to follow",
            slots.Any(s => "write" == s.Way) ? "" : "no write slot to refuse",
        }.Where(l => "" != l).ToList();
        if (0 < lack.Count)
        {
            Console.WriteLine("binary: origins has " + string.Join(" and ", lack));
            _out.WriteLine("binary: origins has " + string.Join(" and ", lack));
        }
        var refused = 0;
        var followed = 0;
        var leaked = 0;
        var failures = new List<string>();

        string otherBase = "";
        using var other = new Wire("other", "localhost", (arrived, stream) =>
            Reply(stream, 200, new Dictionary<string, string>
            {
                ["Content-Type"] = arrived.Headers.GetValueOrDefault("x-want") ?? "application/octet-stream",
            }, Latin1.GetBytes("GET" == arrived.Method ? "FAR-BYTES" : "{}")));
        otherBase = other.Base;
        using var api = new Wire("api", "127.0.0.1", (arrived, stream) =>
            Reply(stream, "GET" == arrived.Method ? 302 : 307, new Dictionary<string, string>
            {
                ["Location"] = otherBase + "/far?sig=" + Capability + "&x=1",
            }, Array.Empty<byte>()));

        List<string> Where()
        {
            var all = new List<(string Where, Arrived Arrived)>();
            lock (api.Arrivals)
            {
                all.AddRange(api.Arrivals);
            }
            lock (other.Arrivals)
            {
                all.AddRange(other.Arrivals);
            }
            return all.Select(a => a.Where).ToList();
        }

        void Clear()
        {
            lock (api.Arrivals)
            {
                api.Arrivals.Clear();
            }
            lock (other.Arrivals)
            {
                other.Arrivals.Clear();
            }
        }

        void Bare()
        {
            lock (api.Arrivals)
            {
                Assert.True(api.Arrivals.Any(a => Carries(a.Arrived)), "the API itself was not sent the credential");
            }
            lock (other.Arrivals)
            {
                leaked += other.Arrivals.Count(a => Carries(a.Arrived));
            }
            Assert.Equal(0, leaked);
        }

        // Where this SDK carries it, retry is on: it repeats no refusal.
        var carried = Config().GetValueOrDefault("feature") as Dictionary<string, object?>;
        var retrying = null != carried && null != carried.GetValueOrDefault("retry");
        ProjectNameSDK? last = null;
        Context? call = null;
        ProjectNameEntityBase Entity(MethodInfo accessor, Dictionary<string, object?> point, string want,
            List<object?>? hosts = null)
        {
            var options = TestRunner.Credential(OriginSecret, OriginSecret);
            options["base"] = api.Base;
            options["clean"] = new Dictionary<string, object?> { ["values"] = new List<object?> { OriginSecret } };
            options["headers"] = new Dictionary<string, object?>
            {
                ["authorization"] = "Bearer " + OriginSecret,
                ["x-want"] = want,
            };
            var feature = new Dictionary<string, object?>();
            if (retrying)
            {
                feature["retry"] = new Dictionary<string, object?>
                {
                    ["active"] = true,
                    ["delay"] = new Dictionary<string, object?> { ["min"] = 1 },
                };
            }
            if (hosts != null)
            {
                feature["binary"] = new Dictionary<string, object?> { ["hosts"] = hosts };
            }
            options["feature"] = feature;
            last = new ProjectNameSDK(TestRunner.AtPath(TestRunner.Signed(options)));
            var utility = last.GetRootCtx().Utility!;
            var sent = utility.Fetcher;
            utility.Fetcher = (ctx, url, def) =>
            {
                call = ctx;
                return sent(ctx, url, def);
            };
            var ent = (ProjectNameEntityBase)accessor.Invoke(last, new object?[] { null })!;
            ent.Data(Params(point));
            ent.Match(Params(point));
            return ent;
        }

        foreach (var (accessor, slot, point, way) in slots)
        {
            var label = accessor.Name + " slot \"" + slot + "\": ";
            try
            {
                Clear();
                var media = (point.GetValueOrDefault("read" == way ? "response" : "body")
                    as Dictionary<string, object?>)!["media"] as string;
                var explain = new Dictionary<string, object?>();
                var ctrl = new Dictionary<string, object?> { ["explain"] = explain };
                if ("read" == way)
                {
                    var handle = Handle(Entity(accessor, point, media!), slot == "" ? null : slot);
                    Assert.Equal("FAR-BYTES", Latin1.GetString((byte[])Call(handle, "Bytes", null, ctrl)!));
                    Assert.Equal(new[] { "api", "other" }, Where());
                    Bare();
                    var quoted = last!.GetUtility().Clean(call!,
                        "redirected to " + otherBase + "/far?sig=" + Capability + "&x=1") as string ?? "";
                    Assert.False(quoted.Contains(Capability), "the call did not mask the link");
                    followed++;

                    Clear();
                    var narrow = Handle(Entity(accessor, point, media!, new List<object?> { "cdn.example.com" }),
                        slot == "" ? null : slot);
                    var err = Assert.ThrowsAny<ProjectNameError>(() => Call(narrow, "Bytes", null, null));
                    Assert.Equal("binary_redirect_refused", err.Code);
                    Assert.DoesNotContain(Capability, err.Message);
                    Assert.Equal(new[] { "api" }, Where());
                    refused++;
                }
                else
                {
                    var handle = Handle(Entity(accessor, point, "application/json"), slot == "" ? null : slot);
                    var err = Assert.ThrowsAny<ProjectNameError>(() =>
                        Call(handle, "Put", BinarySource.Bytes("UP", type: media), null, ctrl));
                    Assert.Equal("binary_redirect_refused", err.Code);
                    Assert.Contains("an upload never follows", err.Message);
                    Assert.Equal(new[] { "api" }, Where());
                    Assert.True(explain.ContainsKey("fetchdef") && explain.ContainsKey("err"), "the explain record is empty");
                    Assert.False(Mentions(new object?[] { err, explain }, Capability), "the Location reached a diagnostic");
                    refused++;

                    Clear();
                    var listed = Handle(Entity(accessor, point, "application/json", new List<object?> { "localhost" }),
                        slot == "" ? null : slot);
                    Call(listed, "Put", BinarySource.Bytes("UP", type: media), null, null);
                    Assert.Equal(new[] { "api", "other" }, Where());
                    lock (other.Arrivals)
                    {
                        Assert.Equal("UP", Latin1.GetString(other.Arrivals[0].Arrived.Body));
                    }
                    Bare();
                    followed++;
                }
                _out.WriteLine("ok " + label + way);
            }
            catch (Exception err)
            {
                failures.Add(label + way + ": " + Unwrapped(err));
            }
        }

        var line = "binary: origins refused " + refused + " redirect(s), followed " + followed +
            ", leaked " + leaked + " credential(s)";
        Console.WriteLine(line);
        _out.WriteLine(line);
        foreach (var failure in failures)
        {
            _out.WriteLine("FAILED " + failure);
        }
        Assert.Empty(failures);
    }

    // A file transfer's connect and idle limits, through the client's own
    // handle; a record request keeps every behaviour it had.
    [Fact]
    public void TransfersAreHeldToConnectAndIdle()
    {
        var read = Slots().FirstOrDefault(s => "read" == s.Way);
        if (read.Accessor == null)
        {
            _out.WriteLine("limits: no read slot");
            return;
        }
        var media = (read.Point["response"] as Dictionary<string, object?>)!["media"] as string ?? "";
        var mode = "";
        // A stall holds its connection until the client goes, or far past
        // every limit a case sets: a limit that does not fire fails the case
        // rather than hanging it.
        void Stall(NetworkStream stream)
        {
            stream.ReadTimeout = 10000;
            stream.ReadByte();
        }
        using var wire = new Wire("api", "127.0.0.1", (arrived, stream) =>
        {
            var headers = new Dictionary<string, string> { ["Content-Type"] = media };
            switch (mode)
            {
                case "silent":
                    Stall(stream);
                    return;
                case "stall-headers":
                    stream.Write(Latin1.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: " + media +
                        "\r\nContent-Length: 8\r\n\r\n"));
                    stream.Flush();
                    Stall(stream);
                    return;
                case "stall-body":
                    stream.Write(Latin1.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: " + media +
                        "\r\nContent-Length: 8\r\n\r\nabc"));
                    stream.Flush();
                    Stall(stream);
                    return;
                case "trickle":
                    stream.Write(Latin1.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: " + media +
                        "\r\nContent-Length: 8\r\nConnection: close\r\n\r\n"));
                    for (var i = 0; i < 8; i++)
                    {
                        Thread.Sleep(80);
                        stream.Write(Latin1.GetBytes("x"));
                        stream.Flush();
                    }
                    return;
            }
        });

        object Handle(Dictionary<string, object?> limits)
        {
            var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["base"] = wire.Base,
                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                ["feature"] = new Dictionary<string, object?> { ["binary"] = limits },
            }));
            var ent = (ProjectNameEntityBase)read.Accessor.Invoke(client, new object?[] { null })!;
            ent.Data(Params(read.Point));
            ent.Match(Params(read.Point));
            return CodecTest.Handle(ent, read.Slot == "" ? null : read.Slot);
        }

        void Lapses(string kind, int ms, Dictionary<string, object?> limits)
        {
            var err = Assert.ThrowsAny<ProjectNameError>(() => Call(Handle(limits), "Bytes", null, null));
            Assert.Equal("timeout", err.Code);
            Assert.Equal(kind, err.Timeout?["kind"]);
            Assert.Equal(ms, err.Timeout?["ms"]);
        }

        // Well above the trickle's gaps, so a loaded machine cannot stall it.
        mode = "trickle";
        Assert.Equal("xxxxxxxx", Latin1.GetString((byte[])Call(Handle(new Dictionary<string, object?> { ["idle"] = 1500 }),
            "Bytes", null, null)!));
        mode = "silent";
        Lapses("connect", 60, new Dictionary<string, object?> { ["connect"] = 60 });
        mode = "stall-headers";
        Lapses("idle", 1000, new Dictionary<string, object?> { ["idle"] = 1000 });
        mode = "stall-body";
        Lapses("idle", 1000, new Dictionary<string, object?> { ["idle"] = 1000 });
        _out.WriteLine("limits: connect and idle held");
    }

    private sealed class BrokenAfter : Stream
    {
        private readonly byte[] _head;
        private bool _given;

        public BrokenAfter(byte[] head)
        {
            _head = head;
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (_given)
            {
                throw new IOException("socket hang up");
            }
            _given = true;
            Array.Copy(_head, 0, buffer, offset, _head.Length);
            return _head.Length;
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

    // codec: core read. With the binary feature off, a slot's Bytes() asks
    // for the bytes as stored and refuses a coded answer, another type and a
    // body that is not its declared length, by the feature's own rules.
    [Fact]
    public void TheCoreReadHoldsTheFileRules()
    {
        var read = Slots().FirstOrDefault(s => "read" == s.Way);
        if (read.Accessor == null)
        {
            return;
        }
        var file = Latin1.GetBytes("CORE-" + new string('c', 95));
        var media = (read.Point["response"] as Dictionary<string, object?>)!["media"] as string ?? "";

        (byte[]? Got, List<Dictionary<string, object?>> Sent, ProjectNameError? Err) Core(int status,
            Dictionary<string, string> headers, Stream body)
        {
            var sent = new List<Dictionary<string, object?>>();
            Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch = (_, def) =>
            {
                sent.Add(new Dictionary<string, object?>(def.GetValueOrDefault("headers") as Dictionary<string, object?>
                    ?? new Dictionary<string, object?>()));
                return new Dictionary<string, object?>
                {
                    ["status"] = status,
                    ["statusText"] = "OK",
                    ["headers"] = headers.ToDictionary(kv => kv.Key, kv => (object?)kv.Value),
                    ["stream"] = body,
                };
            };
            var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["base"] = "http://api.test",
                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                ["system"] = new Dictionary<string, object?> { ["fetch"] = fetch },
            }));
            var ent = (ProjectNameEntityBase)read.Accessor.Invoke(client, new object?[] { null })!;
            ent.Data(Params(read.Point));
            ent.Match(Params(read.Point));
            try
            {
                return ((byte[])Call(Handle(ent, read.Slot == "" ? null : read.Slot), "Bytes", null, null)!, sent, null);
            }
            catch (ProjectNameError err)
            {
                return (null, sent, err);
            }
        }
        Dictionary<string, string> Typed(params (string, string)[] extra)
        {
            var out_ = new Dictionary<string, string> { ["content-type"] = media, ["content-length"] = file.Length.ToString() };
            foreach (var (k, v) in extra)
            {
                out_[k] = v;
            }
            return out_;
        }

        var (got, asked, failed) = Core(200, Typed(("content-encoding", "identity, IDENTITY")), new MemoryStream(file));
        Assert.True(failed == null && got!.SequenceEqual(file), failed?.Message);
        Assert.Equal(new object?[] { "identity" }, asked[0]
            .Where(kv => string.Equals("accept-encoding", kv.Key, StringComparison.OrdinalIgnoreCase))
            .Select(kv => kv.Value).ToArray());

        var coded = Core(200, Typed(("content-encoding", "gzip")), new MemoryStream(file)).Err;
        Assert.True("binary_type_unexpected" == coded?.Code && coded.Message.Contains("content-encoding gzip"),
            coded?.Message);

        var typed = Core(200, new Dictionary<string, string> { ["content-type"] = "text/html" },
            new MemoryStream(Latin1.GetBytes("<b>x"))).Err;
        Assert.Equal("binary_type_unexpected", typed?.Code);

        var shorter = Core(200, Typed(("content-length", "200")), new MemoryStream(file)).Err;
        Assert.True("binary_truncated" == shorter?.Code && shorter.Message.Contains("100 of the 200 bytes"),
            shorter?.Message);

        var broken = Core(200, Typed(), new BrokenAfter(file[..40])).Err;
        Assert.True("binary_truncated" == broken?.Code && !broken.Message.Contains("socket hang up"), broken?.Message);
    }
}
