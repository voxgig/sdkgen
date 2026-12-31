// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them.

using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;
using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;

namespace ProjectNameSdk.Test;

public partial class BinaryTest
{
    private static readonly string[] Kinds = { "query", "header", "cookie" };

    // Headers that state a transfer's length, coding, range or condition.
    private static readonly HashSet<string> TransferHeaders = new()
    {
        "accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range", "transfer-encoding",
    };

    // Headers that the client, a transfer, or a feature that is on, sends by itself.
    private static readonly HashSet<string> SetHeaders = new[]
    {
        "accept", "content-digest", "content-type", "cookie", "idempotency-key", "repr-digest",
        "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id", "x-trace-id",
    }.Concat(TransferHeaders).Concat(Sub(Sub(SdkConfig.SharedConfig(), "options"), "headers").Keys
        .Select(name => name.ToLowerInvariant())).ToHashSet();

    private static readonly byte[] ArgFile = Encoding.ASCII.GetBytes("FILE-" + new string('z', 995));

    private sealed record Arg(string Kind, string Name, string Wire, object Value, bool Needed)
    {
        public Arg Changed() => this with
        {
            Value = Value is int n ? n + 100 : Value is string s ? s + "x" : Value,
        };

        public bool Same(Arg other) => Kind == other.Kind && Name == other.Name && Wire == other.Wire;
    }

    private static Dictionary<string, object?> Sub(Dictionary<string, object?> node, string key) =>
        node.GetValueOrDefault(key) as Dictionary<string, object?> ?? new Dictionary<string, object?>();

    private static List<Dictionary<string, object?>> EntityPoints(string entity, string opname) =>
        (Sub(Sub(Sub(Sub(SdkConfig.SharedConfig(), "entity"), entity), "op"), opname)
            .GetValueOrDefault("points") as List<object?> ?? new List<object?>())
            .OfType<Dictionary<string, object?>>().ToList();

    private static List<Dictionary<string, object?>> DeclaredOf(Dictionary<string, object?> point, string kind) =>
        (Sub(point, "args").GetValueOrDefault(kind) as List<object?> ?? new List<object?>())
            .OfType<Dictionary<string, object?>>().ToList();

    private static List<string> ExistOf(Dictionary<string, object?> point) =>
        (Sub(point, "select").GetValueOrDefault("exist") as List<object?> ?? new List<object?>())
            .OfType<string>().ToList();

    private static List<Dictionary<string, object?>> EveryArg(Dictionary<string, object?> point) =>
        new[] { "params", "query", "header", "cookie" }.SelectMany(kind => DeclaredOf(point, kind)).ToList();

    private static string ArgName(Dictionary<string, object?> arg) => arg.GetValueOrDefault("name") as string ?? "";

    private static string ArgWire(Dictionary<string, object?> arg) =>
        arg.GetValueOrDefault("orig") is string orig && "" != orig ? orig : ArgName(arg);

    // The endpoints left out, each named by one line.
    private static readonly HashSet<string> LeftOut = new();

    // Whether a call reaches a slot's endpoint without a transfer header, for which the
    // suite has no value: else it is left out, by name. A call reaches its operation's
    // only endpoint, and the only one without an action, whatever it lacks.
    private static bool Reached(Slot slot)
    {
        var rivals = EntityPoints(slot.Entity, slot.Op).Count(one => "" != slot.Name || ActionOf(one) == null);
        var needs = DeclaredOf(slot.Point, "header").Where(arg => ExistOf(slot.Point).Contains(ArgName(arg)))
            .Select(ArgWire).FirstOrDefault(wire => TransferHeaders.Contains(wire.ToLowerInvariant()));
        if (2 > rivals || needs == null)
        {
            return true;
        }
        var line = "binary: " + slot.Entity + "." + slot.Op + ("" == slot.Name ? "" : ":" + slot.Name) +
            " left out, its endpoint requires " + needs;
        lock (LeftOut)
        {
            if (LeftOut.Add(line))
            {
                Console.WriteLine(line);
            }
        }
        return false;
    }

    // What a slot's entity holds: what the endpoint requires, less each transfer header, and
    // less any other header sent by itself where the endpoint is its operation's only one.
    private static Dictionary<string, object?> HeldBy(Slot slot)
    {
        var match = Params(slot.Point);
        var sent = 1 == EntityPoints(slot.Entity, slot.Op).Count ? SetHeaders : TransferHeaders;
        foreach (var arg in DeclaredOf(slot.Point, "header")
            .Where(arg => sent.Contains(ArgWire(arg).ToLowerInvariant())))
        {
            match.Remove(ArgName(arg));
        }
        return match;
    }

    // A value of its own for the nth argument, where its type is a plain one.
    private static object? PlainValue(Dictionary<string, object?> arg, int n)
    {
        switch ((arg.GetValueOrDefault("type") as string ?? "").Trim('`', '$'))
        {
            case "STRING":
            case "ANY":
                return "a" + n;
            case "INTEGER":
            case "NUMBER":
                return 10 + n;
            case "BOOLEAN":
                return true;
            default:
                return null;
        }
    }

    // The arguments an endpoint takes outside its path that hold one plain value,
    // each by a name no other one has.
    private static List<Arg> SlotArgs(Dictionary<string, object?> point)
    {
        var out_ = new List<Arg>();
        var names = EveryArg(point).Select(ArgName).ToList();
        foreach (var kind in Kinds)
        {
            foreach (var arg in DeclaredOf(point, kind))
            {
                var name = ArgName(arg);
                var wire = ArgWire(arg);
                if (PlainValue(arg, out_.Count) is { } value && 1 == names.Count(one => name == one) &&
                    !("header" == kind && SetHeaders.Contains(wire.ToLowerInvariant())))
                {
                    out_.Add(new Arg(kind, name, wire, value, ExistOf(point).Contains(name)));
                }
            }
        }
        return out_;
    }

    private static List<Arg> ChangedArgs(IEnumerable<Arg> args, params string[] kinds) =>
        args.Select(arg => kinds.Contains(arg.Kind) ? arg.Changed() : arg).ToList();

    private static Dictionary<string, object?> NamedArgs(IEnumerable<Arg> args)
    {
        var out_ = new Dictionary<string, object?>();
        foreach (var arg in args)
        {
            out_[arg.Name] = arg.Value;
        }
        return out_;
    }

    private static string Cased(string kind, string name) => "header" == kind ? name.ToLowerInvariant() : name;

    private static List<(string Name, string Value)> SentPairs(string text, char between) =>
        text.Split(between).Select(pair => pair.Trim().Split('=', 2)).Where(parts => 2 == parts.Length)
            .Select(parts => (Uri.UnescapeDataString(parts[0]), Uri.UnescapeDataString(parts[1]))).ToList();

    // What a request carries under any name of these arguments, and what it is to.
    private static List<string> CarriedArgs(string url, Dictionary<string, object?> def, List<Arg> args)
    {
        var headers = Sub(def, "headers");
        var out_ = new List<string>();
        foreach (var kind in Kinds)
        {
            var pairs = "query" == kind ? SentPairs(url.Substring(url.IndexOf('?') + 1), '&')
                : "cookie" == kind ? SentPairs(Header(headers, "cookie"), ';')
                : headers.Select(kv => (Name: kv.Key, Value: kv.Value as string ?? "")).ToList();
            foreach (var (name, value) in pairs)
            {
                if (!("header" == kind && SetHeaders.Contains(Cased(kind, name))) &&
                    args.Exists(arg => Cased(kind, name) == Cased(kind, arg.Name) ||
                        Cased(kind, name) == Cased(kind, arg.Wire)))
                {
                    out_.Add(kind + " " + Cased(kind, name) + "=" + value);
                }
            }
        }
        out_.Sort(StringComparer.Ordinal);
        return out_;
    }

    private static List<string> ExpectedArgs(IEnumerable<Arg> args) =>
        args.Select(arg => arg.Kind + " " + Cased(arg.Kind, arg.Wire) + "=" + StructUtils.Stringify(arg.Value))
            .OrderBy(line => line, StringComparer.Ordinal).ToList();

    // The slot's handle on an entity that holds `match` alone, and the requests
    // it sent. A read is cut short at each of `cuts` in turn, or answered by a
    // record.
    private sealed class ArgCall
    {
        private readonly Slot _slot;
        private readonly List<Arg> _args;
        private readonly Script _net;
        public readonly ProjectNameEntityBase Ent;
        public readonly IBinaryHandle H;

        public ArgCall(Slot slot, List<Arg> args, Dictionary<string, object?> match, int[]? cuts = null,
            bool record = false, Dictionary<string, object?>? opts = null,
            Dictionary<string, object?>? feature = null, Dictionary<string, object?>? defaults = null)
        {
            var left = new Queue<int>(cuts ?? Array.Empty<int>());
            _slot = slot;
            _args = args;
            _net = new Script((_, def, _) => record || "load" != slot.Op
                ? JsonAnswer(200, "{\"id\":\"p1\"}") : PartOf(slot, def, left))
            {
                Drain = true,
            };
            (Ent, H) = HandleOf(Via(_net, opts, feature, Map(("params", defaults ?? Map()))), slot, match);
        }

        private static Dictionary<string, object?> PartOf(Slot slot, Dictionary<string, object?> def, Queue<int> cuts)
        {
            var asked = Regex.Match(Header(Sub(def, "headers"), "range"), "^bytes=(\\d+)-(\\d+)$");
            var start = asked.Success ? int.Parse(asked.Groups[1].Value) : 0;
            var end = asked.Success ? int.Parse(asked.Groups[2].Value) : ArgFile.Length - 1;
            var part = ArgFile[start..(end + 1)];
            var headers = Typed(MediaOf(slot), ("etag", "\"v1\""), ("content-length", part.Length.ToString()));
            if (asked.Success)
            {
                headers["content-range"] = "bytes " + start + "-" + end + "/" + ArgFile.Length;
            }
            return Answer(asked.Success ? 206 : 200, headers, 0 < cuts.Count ? part[..cuts.Dequeue()] : part);
        }

        public void Send(Dictionary<string, object?>? ctrl = null)
        {
            if ("load" == _slot.Op)
            {
                H.Bytes(null, ctrl);
            }
            else
            {
                H.Put(BinarySource.Bytes(ArgFile), null, ctrl);
            }
        }

        public void Carried(params List<string>[] want)
        {
            var got = _net.Calls.Select(call => CarriedArgs(call.Url, call.Def, _args)).ToList();
            Check(Text(want) == Text(got), "the requests carried " + Text(got) + ", not " + Text(want));
        }

        public void Saved(string file, Dictionary<string, object?>? opts = null)
        {
            H.Save(file, opts);
            Check(File.ReadAllBytes(file).SequenceEqual(ArgFile), "the saved file differs");
            File.Delete(file);
        }
    }

    private static List<Case> ArgumentCases(Slot slot)
    {
        var out_ = new List<Case>();
        var args = SlotArgs(slot.Point);
        var points = EntityPoints(slot.Entity, slot.Op);
        if (0 == args.Count || 1 != points.Count(p => slot.Name == (ActionOf(p) ?? "")))
        {
            return out_;
        }

        void Add(string name, Action run) => out_.Add(new Case(slot.Entity + "." + slot.Op + ":" +
            ("" == slot.Name ? "(unnamed)" : slot.Name) + ": " + name, _ => run()));
        var reads = "load" == slot.Op;
        var needed = args.Where(arg => arg.Needed).ToList();
        // The client's params are strings and numbers.
        var query = args.Where(arg => "query" == arg.Kind && arg.Value is not true).ToList();
        Dictionary<string, object?> Matching(IEnumerable<Arg> given) => Merge(HeldBy(slot), NamedArgs(given));
        Dictionary<string, object?> MatchLess(IEnumerable<Arg> gone) =>
            Matching(args).Where(kv => !gone.Any(arg => arg.Name == kv.Key)).ToDictionary(kv => kv.Key, kv => kv.Value);

        Add("each argument the match holds is sent once, by its own name", () =>
        {
            var call = new ArgCall(slot, args, Matching(args));
            call.Send();
            var want = new List<List<string>> { ExpectedArgs(args) };
            if (reads)
            {
                call.H.Bytes(Map(("range", Map(("start", 0), ("length", 5)))));
                want.Add(ExpectedArgs(args));
                if (Has("stream"))
                {
                    using var all = call.H.Stream();
                    all.CopyTo(Stream.Null);
                    want.Add(ExpectedArgs(args));
                }
            }
            call.Carried(want.ToArray());
        });

        Add("an argument the match leaves out is not sent", () =>
        {
            var call = new ArgCall(slot, args, Matching(needed));
            call.Send();
            call.Carried(ExpectedArgs(needed));
        });

        var names = EveryArg(slot.Point).Select(ArgName).ToList();
        var renamed = args.Where(arg => !names.Contains(arg.Wire)).ToList();
        if (0 < renamed.Count)
        {
            Add("the match may hold an argument by the name it is sent under", () =>
            {
                var match = Matching(args);
                foreach (var arg in renamed)
                {
                    match.Remove(arg.Name);
                    match[arg.Wire] = arg.Value;
                }
                var call = new ArgCall(slot, args, match);
                call.Send();
                call.Carried(ExpectedArgs(args));
            });
        }

        Add("a call leaves the match as it was, and the next one sends what it then holds", () =>
        {
            var others = ChangedArgs(args, Kinds);
            var call = new ArgCall(slot, args, Matching(args));
            call.Send();
            call.Send();
            Check(StructUtils.Stringify(Matching(args)) == StructUtils.Stringify(call.Ent.Match()),
                "the match became " + Text(call.Ent.Match()));
            call.Ent.Match(Matching(others));
            call.Send();
            call.Carried(ExpectedArgs(args), ExpectedArgs(args), ExpectedArgs(others));
        });

        var header = args.Find(arg => "header" == arg.Kind);
        if (null != header)
        {
            Add("a header the call passes itself is sent instead", () =>
            {
                var call = new ArgCall(slot, args, Matching(args));
                call.Send(Map(("headers", Map((header.Wire, "own")))));
                call.Carried(ExpectedArgs(args.Select(arg => arg.Same(header) ? arg with { Value = "own" } : arg)));
            });
        }

        if (0 < query.Count)
        {
            Add("the match comes before the client's params, which give what it lacks", () =>
            {
                var call = new ArgCall(slot, args, Matching(args), defaults: NamedArgs(ChangedArgs(query, "query")));
                call.Send();
                call.Ent.Match(MatchLess(query));
                call.Send();
                call.Carried(ExpectedArgs(args), ExpectedArgs(ChangedArgs(args, "query")));
            });
        }

        // An operation's only endpoint is taken whatever the match lacks.
        if (0 < needed.Count && "" != slot.Name && 1 < points.Count)
        {
            Add("a required argument the match lacks stops the call before a request", () =>
            {
                var call = new ArgCall(slot, args, MatchLess(new[] { needed[^1] }));
                var err = Refused(() => call.Send());
                Check("point_no_match" == err.Code, err.Code + ": " + err.Message);
                call.Carried();
            });
        }

        var load = EntityPoints(slot.Entity, "load").Find(p =>
            null == ActionOf(p) && Sub(p, "response").GetValueOrDefault("binary") is not true) ?? Map();
        var shared = args.Where(arg => !ExistOf(load).Contains(arg.Name) &&
            DeclaredOf(load, arg.Kind).Exists(one => arg.Name == ArgName(one))).ToList();
        if (0 < shared.Count)
        {
            Add("the entity's own load takes them from its call alone", () =>
            {
                var call = new ArgCall(slot, shared, Matching(args), record: true);
                call.Ent.Load(Params(load));
                call.Ent.Load(Merge(Params(load), NamedArgs(shared)));
                call.Carried(new List<string>(), ExpectedArgs(shared));
            });
        }

        // What every call gives, each a value of its type where that is a plain one.
        var plain = EveryArg(slot.Point).Where(arg => HeldBy(slot).ContainsKey(ArgName(arg))).ToList();
        if (Present("validate") && plain.All(arg => null != PlainValue(arg, 0)))
        {
            Add("validate passes what the match holds, strict or not", () =>
            {
                var match = HeldBy(slot);
                foreach (var arg in plain)
                {
                    match[ArgName(arg)] = PlainValue(arg, 0);
                }
                match = Merge(match, NamedArgs(args));
                foreach (var strict in new[] { false, true })
                {
                    var call = new ArgCall(slot, args, match,
                        feature: Map(("validate", Map(("active", true), ("strict", strict)))));
                    call.Send();
                    call.Carried(ExpectedArgs(args));
                }
            });
        }

        if (reads && Has("fs") && Has("resume"))
        {
            Add("a save that is resumed sends them on each request, from a kept token too", () =>
            {
                var file = Path.Combine(Tmpdir(), "args.bin");
                var whole = new ArgCall(slot, args, Matching(args), cuts: new[] { 400 });
                whole.Saved(file);
                whole.Carried(ExpectedArgs(args), ExpectedArgs(args));

                var first = new ArgCall(slot, args, Matching(args), cuts: new[] { 400 }, opts: Map(("attempts", 1)));
                var err = Refused(() => first.H.Save(file, Map(("keepPartial", true))));
                Check(null != err.Resume, err.Code + ": " + err.Message);
                var next = new ArgCall(slot, args, Matching(args));
                next.Saved(file, Map(("resume", err.Resume)));
                next.Carried(ExpectedArgs(args));
            });
        }
        return out_;
    }

    [Fact]
    public void AHandleSendsWhatTheMatchHolds()
    {
        var (read, write, _) = Slots();
        var cases = read.Concat(write).SelectMany(ArgumentCases).ToList();
        if (Nothing() || Lacking("arguments", 0 < cases.Count ? null :
            "this SDK declares no binary slot that takes an argument outside its path"))
        {
            return;
        }
        RunBlock("arguments", cases);
    }
}
