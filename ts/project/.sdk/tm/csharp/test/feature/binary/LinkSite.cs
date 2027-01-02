// What a case of a file that goes by a link has of its own: what the far ends answer, and
// the clients and handles that it makes.

using System.Collections.Concurrent;
using System.Text;
using System.Text.RegularExpressions;

using Xunit;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal sealed class LinkSite : FarSite
{
    private static readonly Regex Part = new("\\Abytes=([0-9]+)-([0-9]+)\\z");

    // With no slot there is the storage alone, and `Url` is a link at it that no operation
    // handed out.
    private readonly LinkSlot? _ref;
    internal readonly string Url;
    // What each link states beside its URL, or in its place, with `#SIG` for its signature.
    internal Dictionary<string, object?> States = Map();
    // How many links were handed out before those of a plan.
    internal int Before;
    private int _links;

    internal LinkSite(LinkSlot? ref_)
    {
        _ref = ref_;
        Url = Net.Far + "/files/take?sig=" + Signature(1);
        Plan();
    }

    internal LinkSlot Ref => _ref!;

    // Runs on a slot whose link states what the model says, or with `more` than its usual
    // places.
    internal static void On(LinkSlot? ref_, Dictionary<string, object?>? more, Action<LinkSite> run)
    {
        bool Within()
        {
            using var s = new LinkSite(ref_);
            run(s);
            Assert.Empty(s.Net.Wrong());
            return true;
        }
        if (ref_ == null)
        {
            Within();
            return;
        }
        LinkSupport.Stating(ref_, more == null ? LinksOf(ref_) : new List<object?>
        {
            Merged(Map(("url", "link.href"), ("expires", "link.until"), ("method", "link.method"),
                ("headers", "link.headers"), ("slot", ref_.Slot), ("dir", ref_.Way)), more),
        }, Within);
    }

    // What the model states of the links that move the slot's file this way.
    private static List<object?> LinksOf(LinkSlot ref_) => ListOf(ref_.Point.GetValueOrDefault("links"))
        .Where(link => ref_.Slot.Equals(Member(link, "slot")) && ref_.Way.Equals(Member(link, "dir"))).ToList();

    internal object Fact() => LinksOf(Ref)[0]!;

    // The usual answers from here on, and nothing has come yet.
    internal LinkSite Plan()
    {
        Net.Plan();
        Signal = new();
        _links = Before;
        return this;
    }

    // What the API does with its nth request of this plan, or with any for 0.
    internal LinkSite Api(int nth, LinkFar.Answer answer)
    {
        Net.Rule(false, nth, answer);
        return this;
    }

    internal LinkSite Far(int nth, LinkFar.Answer answer)
    {
        Net.Rule(true, nth, answer);
        return this;
    }

    internal List<LinkFar.Req> Asked() => Net.Asked();

    internal List<LinkFar.Req> Took() => Net.Took();

    // How many requests came to the API, and to the storage.
    internal (int, int) Counts() => (Asked().Count, Took().Count);

    // The links that the storage was asked by, as the number in each one's signature.
    internal string Sigs() => string.Join(",", Took().Select(req =>
        req.Url[(req.Url.IndexOf(CorpusWire.Stem, StringComparison.Ordinal) + CorpusWire.Stem.Length)..]));

    // How often the API is asked for a link: never where the record has it already.
    internal int Asks() => "record" == Ref.Kind ? 0 : 1;

    // The API's usual answer: that of the operation that ends a write, or of the one that
    // hands a link out, with each part of the link where the model says that it stands.
    protected override void Hand(LinkFar.Req req)
    {
        var fact = Fact();
        var end = MapOf(fact, "complete");
        foreach (var point in BinaryTest.EntityPoints(Ref.Entity, end.GetValueOrDefault("op") as string ?? ""))
        {
            if ((end.GetValueOrDefault("action") as string ?? "") == (BinaryTest.ActionOf(point) ?? "") &&
                req.Method.Equals(point["method"]) && req.Url.Split('?')[0] == WayTo(point))
            {
                Said(req, point, Merged(Map(("id", "p1")), BinaryTest.Params(point)), Map());
                return;
            }
        }
        var sig = Signature(Interlocked.Increment(ref _links));
        var record = Merged(Map(("id", "p1")), BinaryTest.Params(Ref.Point));
        var headers = new Dictionary<string, object?>();
        foreach (var (name, value) in Merged(Map(("url", Net.Far + "/files/take?sig=#SIG")), States))
        {
            var given = value is string text ? text.Replace("#SIG", sig) : value;
            var at = Member(fact, name) as string ?? "";
            if (at.StartsWith("header:", StringComparison.Ordinal))
            {
                headers[at[7..]] = given;
            }
            else if ("" != at)
            {
                TestRunner.Place(record, at, given, true);
            }
        }
        Said(req, Ref.Point, "list" == Ref.Op ? new List<object?> { record } : record, headers);
    }

    private static string WayTo(Dictionary<string, object?> point) => string.Concat(
        ListOf(point.GetValueOrDefault("parts")).Select(part => "/" + (((string)part!).StartsWith('{') ? "p1" : part)));

    internal static void Said(LinkFar.Req req, Dictionary<string, object?> point, object? record,
        Dictionary<string, object?> headers)
    {
        var said = Recorded(point, record, headers);
        req.Reply(200, MapOf(said, "headers"), Text(Member(said["body"], "json")));
    }

    // The storage's usual answer: to a GET the file, or the part of it that is asked for.
    internal override void Store(LinkFar.Req req)
    {
        if ("GET" != req.Method)
        {
            req.Reply(200, Map(("etag", LinkFar.Etag)), "");
            return;
        }
        var media = (_ref == null ? null : Member(Fact(), "media")) as string ?? "*/*";
        var headers = Map(("etag", LinkFar.Etag),
            ("content-type", media.Replace("*/*", "application/octet-stream").Replace("/*", "/x-take")),
            ("content-disposition", "attachment; filename=\"take.bin\""));
        var file = LinkFar.Content();
        var part = Part.Match(req.Headers.GetValueOrDefault("range", ""));
        if (!part.Success)
        {
            req.Reply(200, headers, file);
            return;
        }
        var (from, to) = (int.Parse(part.Groups[1].Value), int.Parse(part.Groups[2].Value));
        headers["content-range"] = "bytes " + from + "-" + to + "/" + file.Length;
        req.Reply(206, headers, file[from..(to + 1)]);
    }

    // A project can start `retry`, so it is off where a case does not ask for it.
    internal ProjectNameSDK Client(Dictionary<string, object?>? binary = null, Dictionary<string, object?>? feature = null,
        Dictionary<string, object?>? options = null) => new(TestRunner.AtPath(Merged(
            Map(("base", Net.Api), ("auth", Map(("active", false))), ("path", Map(("prefix", ""), ("suffix", ""))),
                ("headers", Map(("x-canary", Canary), ("cookie", "sid=" + Canary)))), options,
            Map(("feature", Merged(CorpusSupport.Featured("retry") ? Map(("retry", Map(("active", false)))) : null, feature,
                Map(("binary", Merged(binary, Map(("active", true)))))))))));

    // A client in test mode, whose slot holds the file.
    internal ProjectNameSDK Offline(Dictionary<string, object?>? net = null)
    {
        var given = Map(("net", net ?? Map()));
        if (_ref != null)
        {
            var media = Member(Fact(), "media") as string ?? "*";
            var file = Map(("data", LinkFar.Content()), ("type", media.Contains('*') ? "application/octet-stream" : media));
            given["entity"] = Map((Ref.Entity, Map(("p1", Merged(Map(("id", "p1")), BinaryTest.Params(Ref.Point))))));
            given["binary"] = Map((Ref.Entity, Map(("p1", Map(("" == Ref.Slot ? "$body" : Ref.Slot, file))))));
        }
        return ProjectNameSDK.TestSDK(given, TestRunner.AtPath(Map(("feature", Map(("binary", Map(("active", true))))))));
    }

    // What the mock holds in the slot.
    internal Dictionary<string, object?> Slot(ProjectNameSDK client) =>
        MapOf(Member(Member(Mock(client).Slots(), Ref.Entity), "p1"), Ref.Slot);

    // An entity, and the handle of its slot, or of a link, that moves its file.
    internal sealed class Moves
    {
        internal readonly ProjectNameEntityBase? Ent;
        private readonly IBinaryHandle? _slot;
        private readonly IBinaryFar? _far;

        internal Moves(ProjectNameEntityBase ent, IBinaryHandle slot) => (Ent, _slot) = (ent, slot);

        internal Moves(IBinaryFar far) => _far = far;

        internal object Handle => (object?)_slot ?? _far!;

        internal byte[] Bytes(Dictionary<string, object?>? ctrl = null, Dictionary<string, object?>? opts = null) =>
            _slot != null ? _slot.Bytes(opts, ctrl) : _far!.Bytes(opts, ctrl);

        internal Stream Stream(Dictionary<string, object?>? ctrl = null, Dictionary<string, object?>? opts = null) =>
            _slot != null ? _slot.Stream(opts, ctrl) : _far!.Stream(opts, ctrl);

        internal Stream Open() => _slot != null ? _slot.Open() : _far!.Open();

        internal object Pipe(object sink, Dictionary<string, object?>? ctrl = null) =>
            _slot != null ? _slot.Pipe(sink, null, ctrl) : _far!.Pipe(sink, null, ctrl);

        internal object Save(string path, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null) =>
            _slot != null ? _slot.Save(path, opts, ctrl) : _far!.Save(path, opts, ctrl);

        internal object SaveInto(string dir) => _slot != null ? _slot.SaveInto(dir) : _far!.SaveInto(dir);

        internal object Put(object? source, Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null) =>
            _slot != null ? _slot.Put(source, opts, ctrl) : _far!.Put(source, opts, ctrl);

        internal Dictionary<string, object?> Link(string way) => _slot!.Link(way);

        internal Dictionary<string, object?>? Info() => _slot != null ? _slot.Info() : _far!.Info();

        internal Dictionary<string, object?>? Token() => _slot != null ? _slot.Token() : _far!.Token();
    }

    private static ProjectNameEntityBase Entity(LinkSlot ref_, ProjectNameSDK client) =>
        (ProjectNameEntityBase)ref_.At.Accessor.Invoke(client, new object?[] { null })!;

    // What a plain call of the operation that hands the link out answers, or the first of it.
    internal static ProjectNameEntityBase Record(LinkSlot ref_, ProjectNameSDK client)
    {
        var action = BinaryTest.ActionOf(ref_.Point) ?? "";
        var got = CorpusSupport.Operate(Entity(ref_, client), ref_.Op, Merged(Map(("id", "p1")),
            BinaryTest.Params(ref_.Point), "" == action ? null : Map(("$action", action))), null);
        return (ProjectNameEntityBase)(got is System.Collections.IList list ? list[0] : got)!;
    }

    // An entity that has what the slot's link comes from, and the slot's handle.
    internal static Moves MovesOf(LinkSlot ref_, ProjectNameSDK client)
    {
        ProjectNameEntityBase ent;
        if ("record" == ref_.Kind)
        {
            ent = Record(ref_, client);
        }
        else
        {
            ent = Entity(ref_, client);
            ent.Data(BinaryTest.HeldBy(ref_.At));
            ent.Match(BinaryTest.HeldBy(ref_.At));
        }
        return new Moves(ent, BinaryTest.SlotOf(ent, ref_.Slot));
    }

    // The same here, where the call that answers a record is no part of a case.
    internal Moves On(ProjectNameSDK client)
    {
        var made = Net.Aside(() => MovesOf(Ref, client));
        _links = Before;
        return made;
    }

    // A file at this case's link, which no operation handed out.
    internal Moves Own(ProjectNameSDK client, params (string, object?)[] opts) =>
        new(BinarySource.Link(client, Url, Map(opts)));

    // The bodies of the storage's answers from now on, each of which knows whether it is let go.
    internal List<Let> Bodies(ProjectNameSDK client)
    {
        var out_ = new List<Let>();
        Wrapped(client, (fetch, ctx, url, def) =>
        {
            var answer = (Dictionary<string, object?>)fetch(ctx, url, def)!;
            if (!url.StartsWith(Net.Far, StringComparison.Ordinal))
            {
                return answer;
            }
            var bytes = new MemoryStream();
            if (answer.GetValueOrDefault("body") is Stream body)
            {
                body.CopyTo(bytes);
            }
            else
            {
                bytes.Write(Encoding.UTF8.GetBytes(answer.GetValueOrDefault("body") as string ?? ""));
            }
            var let = new Let(bytes.ToArray());
            lock (out_)
            {
                out_.Add(let);
            }
            return Merged(answer, Map(("body", let)));
        });
        return out_;
    }
}
