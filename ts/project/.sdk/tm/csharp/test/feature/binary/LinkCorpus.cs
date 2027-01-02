// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

public class LinkCorpus
{
    private static readonly Dictionary<string, string> SessionPlugin = new()
    {
        ["graph"] = "session-graph", ["google"] = "session-google", ["ietf"] = "session-rufh", ["tus"] = "session-tus",
    };

    private static readonly List<LinkSlot> Slots = LinkSupport.LinkSlots(SessionPlugin.Keys.ToArray());

    private readonly ITestOutputHelper _out;

    public LinkCorpus(ITestOutputHelper output) => _out = output;

    private void Line(string line)
    {
        Console.WriteLine(line);
        _out.WriteLine(line);
    }

    // A case runs on a slot of this SDK, with what the model is to say of its links.
    private sealed class World : CorpusSupport
    {
        private readonly LinkSlot _ref;
        private readonly List<object?> _facts;
        private IBinaryHandle? _handle;
        private IBinaryFar? _far;
        // How many links the API gave, and the URL of the last.
        private int _links;
        private string _url = "";

        public World(Dictionary<string, object?> held, LinkSlot ref_, List<object?> facts) : base(held)
        {
            _ref = ref_;
            _facts = facts;
        }

        // The point that a request calls: of the link, of a completion, or of the slot's own
        // operation.
        private Dictionary<string, object?> PointOf(object? which)
        {
            if (which is null or "link")
            {
                return _ref.Point;
            }
            var complete = "complete".Equals(which);
            var action = complete ? Member(_ref.Complete, "action") : _ref.Slot;
            var op = complete ? (string)Member(_ref.Complete, "op")! : LinkSupport.DirectOps(_ref)[0];
            return BinaryTest.EntityPoints(_ref.Entity, op)
                .First(point => (action ?? "").Equals(BinaryTest.ActionOf(point) ?? ""));
        }

        // What the API answers with a record: the case's own, and in it each part of a
        // link where the model says that it stands, as the operation's answer holds it.
        protected override Dictionary<string, object?> Reply(Dictionary<string, object?> req,
            Dictionary<string, object?> res, Got got)
        {
            if (res.GetValueOrDefault("link") == null && res.GetValueOrDefault("record") == null)
            {
                return res;
            }
            var point = PointOf(req.GetValueOrDefault("op"));
            var record = Merged(BinaryTest.Params(point), Map(("id", "p1")), res.GetValueOrDefault("record"));
            var headers = new Dictionary<string, object?>();
            if (res.GetValueOrDefault("link") != null)
            {
                _links++;
                var fact = _facts[0];
                var parts = Merged(Map(("url", Member(Case["origin"], "far") + "/files/take?sig=" + Signature(_links))),
                    res["link"]);
                _url = Resolved(got.Url, parts["url"]);
                foreach (var (name, value) in parts)
                {
                    Put(record, headers, Member(fact, name), value);
                }
                foreach (var path in MapOf(Member(fact, "complete"), "fields").Values)
                {
                    Put(record, headers, path, parts.GetValueOrDefault("part"));
                }
            }
            var listed = "list" == _ref.Op && ReferenceEquals(point, _ref.Point);
            return Merged(Map(("status", res.GetValueOrDefault("status"))),
                Recorded(point, listed ? new List<object?> { record } : record, headers));
        }

        // By the platform, and not by the SDK's own rule, which the cases judge.
        private static string Resolved(string from, object? given) =>
            Uri.TryCreate(new Uri(from), given as string ?? "", out var url) ? url.AbsoluteUri : "";

        private static void Put(Dictionary<string, object?> record, Dictionary<string, object?> headers, object? path,
            object? value)
        {
            if (path is not string at || value == null)
            {
                return;
            }
            if (at.StartsWith("header:", StringComparison.Ordinal))
            {
                headers[at.Substring(7)] = value;
            }
            else
            {
                TestRunner.Place(record, at, value, true);
            }
        }

        protected override bool Check(Dictionary<string, object?> want, Got got)
        {
            var api = Member(Case["origin"], "api") + "/";
            var method = want.GetValueOrDefault("method");
            var own = "api".Equals(want.GetValueOrDefault("to"));
            if (own && want.GetValueOrDefault("url") == null && !"file".Equals(want.GetValueOrDefault("op")))
            {
                var point = PointOf(want.GetValueOrDefault("op"));
                var parts = ListOf(point.GetValueOrDefault("parts")).Cast<string>().ToList();
                var at = got.Url.Split('?')[0];
                var path = at.StartsWith(api, StringComparison.Ordinal) ? at.Substring(api.Length).Split('/') : Array.Empty<string>();
                if (path.Length != parts.Count || parts.Zip(path).Any(one => !one.First.StartsWith('{') && one.First != one.Second))
                {
                    Note("wire", new[] { "it goes to " + got.Url + ", not to " + Text(parts) });
                }
                method ??= point["method"];
            }
            else
            {
                Note("wire", Differs(got.Url, want.GetValueOrDefault("url") ?? _url, "its url"));
            }
            Note("wire", Differs(got.Method, method ?? Unsaid, "its method"));
            var bare = want.GetValueOrDefault("bare") as bool? ?? !own;
            var body = want.TryGetValue("body", out var said) ? said : bare ? "" : "#ANY";
            if (!"#ANY".Equals(body) && !got.Body.SequenceEqual(BytesOf(Case, body)))
            {
                Note("wire", new[] { "its body of " + got.Body.Length + " byte(s) is not " + Text(body) });
            }
            return bare;
        }

        // In test mode a mock holds a record of the slot's entity, and a file in the slot.
        protected override Dictionary<string, object?> Mocked(Dictionary<string, object?> options)
        {
            var made = Merged(options, Map(("binary", Map())));
            made.Remove("file", out var file);
            made.Remove("record", out var record);
            TestRunner.Place(made, "entity." + _ref.Entity + ".p1", Merged(BinaryTest.Params(_ref.Point), record));
            if (file != null)
            {
                made["binary"] = Map((_ref.Entity, Map(("p1", Map(("" == _ref.Slot ? "$body" : _ref.Slot,
                    Map(("type", Member(file, "type")), ("data", BytesOf(Case, Member(file, "body"))))))))));
            }
            return made;
        }

        // The entity is one that names its record: that of a token, where there is one.
        protected override void Begin()
        {
            _handle = null;
            _far = null;
            Ent = (ProjectNameEntityBase)_ref.At.Accessor.Invoke(Client, new object?[] { null })!;
            if (Last != null)
            {
                Ent.Match(Last["match"]);
            }
            else if ("record" != _ref.Kind)
            {
                Ent.Data(BinaryTest.HeldBy(_ref.At));
                Ent.Match(BinaryTest.HeldBy(_ref.At));
            }
        }

        // What a step calls: a link of the caller's own, by default the last, or the slot by its
        // link alone, but where the case is about one that an operation writes as well.
        private void Reach(Dictionary<string, object?> step)
        {
            if (step.GetValueOrDefault("own") is { } own)
            {
                var opts = Merged(Map(("url", _url)), own);
                opts.Remove("url", out var url);
                _url = (string)url!;
                (_handle, _far) = (null, BinarySource.Link(Client!, _url, opts));
                return;
            }
            var of = MapOf(Case, "slot");
            (_handle, _far) = (LinkSupport.Handle(Ent!, _ref, _facts.Select(fact => (string)Member(fact, "dir")!),
                of.GetValueOrDefault("session"), of.GetValueOrDefault("direct")), null);
        }

        protected override object? Call(Dictionary<string, object?> step, Dictionary<string, object?> ctrl)
        {
            var opts = step.GetValueOrDefault("opts") as Dictionary<string, object?>;
            // The last token, or else the last link's URL.
            var token = Changed(Merged(Map(("url", _url)), Last), step.GetValueOrDefault("token") ?? Map());
            switch (step["do"])
            {
                case "abort":
                    BinarySource.Abort(Client!, token, ctrl);
                    return null;
                case "call":
                    var args = new Dictionary<string, object?>(BinaryTest.Params(_ref.Point));
                    if (BinaryTest.ActionOf(_ref.Point) is { Length: > 0 } action)
                    {
                        args["$action"] = action;
                    }
                    var answer = typeof(ProjectNameEntityBase).GetMethod(char.ToUpperInvariant(_ref.Op[0]) + _ref.Op[1..],
                        new[] { typeof(Dictionary<string, object?>), typeof(Dictionary<string, object?>) })!
                        .Invoke(Ent, new object?[] { args, ctrl });
                    Ent = (ProjectNameEntityBase)(answer is List<object?> list ? list[0] : answer)!;
                    return null;
            }
            Reach(step);
            if ("bytes".Equals(step["do"]))
            {
                return _far == null ? _handle!.Bytes(opts, ctrl) : _far.Bytes(opts, ctrl);
            }
            if ("link".Equals(step["do"]))
            {
                var link = _handle!.Link(_ref.Way, opts, ctrl);
                _url = link?.GetValueOrDefault("url") as string ?? _url;
                return link;
            }
            var source = step.GetValueOrDefault("source");
            var given = source as string ?? (object)BytesOf(Case, source ?? Map());
            if (Member(source as Dictionary<string, object?>, "type") is string type)
            {
                given = BinarySource.Bytes((byte[])given, null, type);
            }
            opts = step.ContainsKey("token") ? Merged(opts, Map(("resume", token))) : opts;
            return _far == null ? _handle!.Put(given, opts, ctrl) : _far.Put(given, opts, ctrl);
        }

        protected override Dictionary<string, object?>? Token() => _far == null ? _handle?.Token() : _far.Token();

        protected override List<string> Outcome(Dictionary<string, object?> told, object? got,
            Dictionary<string, object?>? token)
        {
            var info = _far == null ? _handle?.Info() : _far.Info();
            var wrong = Map(("link", got), ("token", token), ("info", info), ("record", Ent!.Data()))
                .SelectMany(one => Differs(one.Value, told.GetValueOrDefault(one.Key, Unsaid), one.Key)).ToList();
            var read = got as byte[] ?? Array.Empty<byte>();
            if (told.TryGetValue("bytes", out var bytes) && !read.SequenceEqual(BytesOf(Case, bytes)))
            {
                wrong.Add("the " + read.Length + " byte(s) read are not " + Text(bytes));
            }
            return wrong;
        }
    }

    // The slot that a case runs on: the first of its kind, by default of one whose link can
    // be asked for again, which no operation moves the bytes of. `apart` says whether its
    // own operation has another key than the one that hands out its link.
    private static LinkSlot? SlotOf(Dictionary<string, object?> want)
    {
        // A link's form takes the encoder that only an SDK with such a body has.
        var forms = SdkUtility.CodecIndex().ContainsKey("multipart");
        return Slots.Find(ref_ =>
        {
            var words = LinkSupport.WordsOf(ref_, Map());
            return ref_.Way.Equals(want["way"]) &&
                (want.GetValueOrDefault("kind") is { } kind ? kind.Equals(ref_.Kind) : "record" != ref_.Kind) &&
                (want.GetValueOrDefault("method") is not { } method || method.Equals(ref_.Point["method"])) &&
                want.GetValueOrDefault("direct") != null == 0 < LinkSupport.DirectOps(ref_).Count &&
                (want.GetValueOrDefault("complete") is not true || ref_.Complete != null) &&
                (want.GetValueOrDefault("form") is not true || forms) &&
                (want.GetValueOrDefault("apart") is not bool apart || apart == (words["SLOTOP"] != words["LINKOP"]));
        });
    }

    private static string? Missing(Dictionary<string, object?> held)
    {
        var want = MapOf(held, "slot");
        var session = want.GetValueOrDefault("session") as string;
        return CorpusSupport.LacksOf(held, session == null ? new[] { "indirect" } : new[] { "indirect", SessionPlugin[session] }) ??
            (SlotOf(want) == null ? "a slot like " + Text(want) : null);
    }

    private static List<string> RunCase(Dictionary<string, object?> raw)
    {
        var want = MapOf(raw, "slot");
        var ref_ = SlotOf(want)!;
        var origin = Merged(Origins, raw.GetValueOrDefault("origin"));
        var words = LinkSupport.WordsOf(ref_, origin);
        var now = 1000 * (1 + DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        var held = (Dictionary<string, object?>)FilledIn(raw, now, (word, _) => words.GetValueOrDefault(word))!;
        held["origin"] = origin;
        var stated = Map(("url", "link.href"), ("slot", ref_.Slot), ("dir", ref_.Way));
        if (want.GetValueOrDefault("session") is { } session)
        {
            stated["session"] = session;
        }
        if (want.GetValueOrDefault("complete") is true)
        {
            stated["complete"] = ref_.Complete;
        }
        var fact = held.GetValueOrDefault("fact");
        var facts = (fact as List<object?> ?? new() { fact }).Select(one => (object?)Merged(stated, one)).ToList();
        return LinkSupport.Stating(ref_, facts, () => new World(held, ref_, facts).RunSteps());
    }

    [Theory]
    [InlineData("link")]
    [InlineData("session")]
    public void Section(string name) => CorpusSupport.RunSection(name, Line, Missing, RunCase);
}
