// An upload session at a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, threads, and what a client keeps of an upload.

using System.Collections;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.CompilerServices;

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

using static ProjectNameSdk.Test.BinaryTest;
using static ProjectNameSdk.Test.CorpusCase;
using static ProjectNameSdk.Test.CorpusSupport;
using static ProjectNameSdk.Test.FarSite;
using static ProjectNameSdk.Test.LinkFar;

namespace ProjectNameSdk.Test;

public class LinkSessionTest
{
    private const string Unlinked = "this SDK declares no slot that such a session writes";
    private const string Plain = "this SDK has the plugin of no session that a link opens";

    // The sizes that a dialect takes appends in: whole numbers of these.
    private static readonly Dictionary<string, int> Grain = new() { ["graph"] = 327680, ["google"] = 262144 };

    private const int Whole = 10 * Size;
    private const int Step = 327680;
    private static readonly Dictionary<string, object?> Steps = Map(("session", Map(("chunk", Step))));
    private static readonly Dictionary<string, object?> Once = Map(("session", Map(("chunk", Step), ("attempts", 1))));

    private static readonly string[] Sent =
    {
        "content-length", "content-range", "content-type", "tus-resumable", "upload-complete",
        "upload-draft-interop-version", "upload-offset",
    };

    private readonly ITestOutputHelper _out;

    public LinkSessionTest(ITestOutputHelper output) => _out = output;

    // A case, and the plugins that this SDK must have for it.
    private sealed record Kase(string Name, Action<LinkSite, SessionFar> Run, params string[] Needs);

    private static readonly Kase[] Cases =
    {
        new("each thing that holds a file goes in appends of a stated length, and nothing of the client with it", SendEach),
        new("a file of 64 MB goes in constant memory, and no more at once than its dialect takes", SendHuge),
        new("a stream of no size goes by the one that the option, its token or the session states", SendUnsized, "stream"),
        new("a source that breaks ends the upload by its own error, and another goes on from there", SendFailing, "stream"),
        new("a stream is read once, so what an append loses of it another file has to bring", SendSpent, "stream"),
        new("an append whose answer is lost or late, or that is cut in two, goes on from what the session has", SendBroken),
        new("a transport of the program that fails ends the upload by what it says", SendThrown),
        new("a session that does not answer in time is given up on, by the limit that it ran into", SendLate),
        new("a call given up on ends, and leaves what it has to another client", SendGivenUp),
        new("the answers and the file are let go, whatever a transport of the program leaves", SendLetGo),
        new("what an upload leaves on its call does not grow with its appends", Leaves),
        new("Abort() ends the session, and takes its token from every slot that holds it", Aborted),
        new("a client holds nothing of an upload that is done, or whose entity is gone", Forgotten),
        new("an upload is one run of the pipeline, and its progress is the file's", Staged),
        new("an upload that goes on needs no route, and takes no session of another endpoint", Unrouted),
        new("a token of a slot is none of an entity's own session", Resumed),
        new("a token goes on in each form that a program's store gives it back in", Stored),
        new("a token with something else in the place of a member is refused as a token", Spoilt),
        new("a request without a body states that length, once", SendNothing, "session-google"),
        new("uploads that one client sends at once do not mix", SendAtOnce),
        new("in test mode a file goes in a session of the mock, and one that is ended is gone", Mocked),
        new("in test mode a session is one that the mock handed out, and takes each byte once", MockedOnce),
        new("a link of the caller's own opens a session, and its token names it", OwnLink),
    };

    private static List<string> Dialects() => !Has("indirect") ? new()
        : LinkSupport.SessionPlugin.Where(one => Has(one.Value)).Select(one => one.Key).ToList();

    // The slots that a link writes, those without an operation of their own first.
    private static List<LinkSlot> Slots() => LinkSupport.LinkSlots(Dialects().ToArray())
        .Where(ref_ => "write" == ref_.Way).OrderBy(ref_ => LinkSupport.DirectOps(ref_).Count).ToList();

    private static string? Lacking() => LinkTest.LackingPlugin() ??
        (0 == Slots().Count ? Unlinked : 0 == Dialects().Count ? Plain : null);

    // The first slot takes every case in each dialect, a slot of each other kind the first
    // case, and each slot goes by the session that its own model states.
    private static IEnumerable<(string, Action)> SlotCases()
    {
        static (string, Action) Case(LinkSlot ref_, string dialect, string name, Dictionary<string, object?>? more,
            Action<LinkSite, SessionFar> run) => (ref_ + " " + dialect + ": " + name,
                () => LinkSite.On(ref_, more, s => run(s, new SessionFar(s, dialect))));
        var ran = new HashSet<string>();
        foreach (var ref_ in Slots())
        {
            var own = ListOf(ref_.Point["links"]).Where(link => ref_.Slot.Equals(Member(link, "slot")) &&
                "write".Equals(Member(link, "dir"))).Select(link => Member(link, "session") as string).FirstOrDefault(one => one != null);
            if (0 == LinkSupport.DirectOps(ref_).Count && own != null && Dialects().Contains(own))
            {
                yield return Case(ref_, own, "its file goes in the session that the model states", null, ByTheModel);
            }
            var all = 0 == ran.Count;
            if (!ran.Add(ref_.Kind))
            {
                continue;
            }
            foreach (var dialect in Dialects())
            {
                foreach (var one in Cases.Take(all ? Cases.Length : 1).Where(one => one.Needs.All(need =>
                    LinkSupport.SessionPlugin.ContainsValue(need) ? need == LinkSupport.SessionPlugin[dialect] : Has(need))))
                {
                    yield return Case(ref_, dialect, one.Name, Map(("session", dialect)), one.Run);
                }
            }
        }
    }

    [Fact]
    public void AFileGoesInAnUploadSessionAtItsLink() => RunBlock("linked sessions", Lacking(), SlotCases, _out);

    [Fact]
    public void ADialectThatThisSdkCannotUse()
    {
        foreach (var (dialect, plugin) in LinkSupport.SessionPlugin.Where(one => Has("indirect") && !Has(one.Value)))
        {
            LinkSite.On(null, null, s =>
            {
                var by = s.Own(s.Client(), ("session", dialect));
                Assert.Contains(plugin, Refused(() => by.Put(Data()), "binary_feature_inactive").Message);
                Assert.Equal((0, 0), s.Counts());
            });
        }
    }

    private static byte[] Data() => Content(Whole);

    // The slot's handle on an entity of its own, which opens a session of the dialect.
    private static LinkSite.Moves Opened(SessionFar at, ProjectNameSDK client) =>
        LinkTest.Made(at.Site.On(client).Ent!, at.Site, at.Dialect, null);

    private static void Arrived(SessionFar at, string what) =>
        Assert.Equal((what, Sum(Data())), (what, at.Session(1).Sum));

    // A token as text holds it.
    internal static Dictionary<string, object?> Dumped(object? token) =>
        (Dictionary<string, object?>)SdkUtility.ReadJson(Text(token))!;

    // An upload that is given up on halfway, and its token.
    private static (LinkSite.Moves H, Dictionary<string, object?> Token) Halved(SessionFar at, ProjectNameSDK client)
    {
        var s = at.Site;
        var h = Opened(at, client);
        at.Plan().Breaks(2, s.Signalled(Wait));
        Refused(() => h.Put(Data(), null, s.Ctrl()), "request_aborted");
        at.Plan();
        var token = Dumped(h.Token());
        Assert.Equal(Whole, Count(token["size"]));
        Assert.InRange(Count(token["offset"]), 1, Whole - 1);
        return (h, token);
    }

    private static bool Appends(Dictionary<string, object?> def) =>
        true.Equals(Member(def.GetValueOrDefault("transfer"), "append"));

    private static void ByTheModel(LinkSite s, SessionFar at)
    {
        s.On(s.Client(Steps)).Put(Data());
        Arrived(at, "");
    }

    private static void SendEach(LinkSite s, SessionFar at)
    {
        var client = s.Client(Steps);
        foreach (var one in s.Sources(client, Data()))
        {
            var h = Opened(at, client);
            at.Afresh();
            if (!one.Sized)
            {
                Refused(() => h.Put(one.Make()), "binary_source_refused");
                // Two dialects have a session say how long its file is.
                Assert.Equal(at.Dialect is "ietf" or "tus" ? (s.Asks(), 1) : (0, 0), s.Counts());
                continue;
            }
            Assert.Same(h.Ent, h.Put(one.Make()));
            Arrived(at, one.Name);
            var sizes = s.Took().Select(req => req.Headers.GetValueOrDefault("content-length", "0")).Where(size => "0" != size);
            Assert.Equal((one.Name, 3, Whole), (one.Name, sizes.Count(), sizes.Sum(int.Parse)));
            s.Took().ForEach(req => Bare(req, Sent));
            Assert.Equal((one.Name, Whole), (one.Name, Count(h.Info()!["size"])));
            Assert.Null(h.Token());
        }
    }

    private static void SendHuge(LinkSite s, SessionFar at)
    {
        var client = s.Client(Map(("session", Map(("chunk", 2L * LinkFar.Huge)))));
        var made = new List<object>();
        if (Has("fs"))
        {
            made.Add(BinarySource.Path(client, s.Huge()));
        }
        if (Has("stream"))
        {
            made.Add(BinarySource.Stream(client, Pieces(LinkFar.Huge), LinkFar.Huge));
        }
        foreach (var source in made)
        {
            var h = Opened(at, client);
            at.Afresh();
            LinkTest.AssertLittle(HeldBy(() => h.Put(source)), at.Dialect);
            Assert.Equal(Sum(Pieces(LinkFar.Huge)), at.Session(1).Sum);
            Assert.Equal("graph" == at.Dialect ? new[] { 62586880L, LinkFar.Huge - 62586880L } : new[] { (long)LinkFar.Huge },
                at.Session(1).Took);
        }
    }

    private static void SendUnsized(LinkSite s, SessionFar at)
    {
        var client = s.Client(Steps);
        object Stream() => BinarySource.Stream(client, new Let(Data()));
        Opened(at, client).Put(Stream(), Map(("size", Whole)));
        Arrived(at, "by the option");
        at.Afresh();
        var half = Halved(at, client);
        half.H.Put(Stream(), Map(("resume", half.Token)));
        Arrived(at, "by its token");
        if (at.Dialect is "ietf" or "tus")
        {
            var h = Opened(at, client);
            at.Afresh();
            at.Length = Whole;
            h.Put(Stream());
            Arrived(at, "by the session");
            Assert.True(0 < Count(h.Info()!["status"]), Text(h.Info()));
            Assert.DoesNotContain("answer", h.Info()!.Keys);
            // One that holds some bytes, and does not say of how many.
            at.Length = null;
            at.Afresh();
            Halved(at, client);
            var other = Opened(at, client);
            Refused(() => other.Put(Stream()), "binary_source_refused");
        }
    }

    private static void SendFailing(LinkSite s, SessionFar at)
    {
        var client = s.Client(Once);
        var broken = new Let(Data()[..400000], new IOException("take-x9Kd2Lm5"));
        var h = Opened(at, client);
        var err = Refused(() => h.Put(BinarySource.Stream(client, broken, Whole)), "binary_source_refused");
        Assert.Contains("failed while it was sent", err.Message);
        Assert.DoesNotContain("take-x9Kd2Lm5", Quoted(err));
        var token = Dumped(h.Token());
        var grain = Grain.GetValueOrDefault(at.Dialect, 1);
        Assert.Equal(Step / grain * grain, Count(token["offset"]));
        Until(() => Count(token["offset"]) <= at.Session(1).At);
        at.Plan();
        Opened(at, s.Client(Steps)).Put(Data(), Map(("resume", token)));
        Arrived(at, "");
    }

    private static void SendSpent(LinkSite s, SessionFar at)
    {
        var client = s.Client(Steps);
        var h = Opened(at, client);
        at.Keeps(1, 1000).Breaks(1, Lose);
        Refused(() => h.Put(BinarySource.Stream(client, new MemoryStream(Data()), Whole)), "binary_source_spent");
        var token = Dumped(h.Token());
        at.Plan();
        Opened(at, s.Client(Steps)).Put(Data(), Map(("resume", token)));
        Arrived(at, "");
    }

    private static void SendBroken(LinkSite s, SessionFar at)
    {
        var client = s.Client(Merged(Steps, Map(("connect", 500), ("idle", 500))));
        foreach (var one in s.Sources(client, Data()).Where(one => one.Again))
        {
            foreach (var how in new[] { "lost", "late", "cut" })
            {
                var h = Opened(at, client);
                at.Afresh();
                if ("cut" == how)
                {
                    at.Keeps(1, 100000);
                }
                else
                {
                    at.Breaks(1, "lost" == how ? Lose : Wait);
                }
                h.Put(one.Make());
                Arrived(at, one.Name + " " + how);
                Assert.Null(h.Token());
            }
        }
        if ("tus" == at.Dialect)
        {
            // An answer to the last of them that does not say how far it got says nothing.
            var h = Opened(at, client);
            at.Afresh().Breaks((Whole + Step - 1) / Step, Say(204));
            Refused(() => h.Put(Data()), "binary_session_conflict");
        }
    }

    private static void SendThrown(LinkSite s, SessionFar at)
    {
        var client = Wrapped(s.Client(Once), (fetch, ctx, url, def) =>
            Appends(def) ? throw new InvalidOperationException("take-lost") : fetch(ctx, url, def));
        var h = Opened(at, client);
        Assert.Contains("take-lost", Refused(() => h.Put(Data())).Message);
        Assert.NotNull(h.Token());
    }

    private static void SendLate(LinkSite s, SessionFar at)
    {
        foreach (var limit in new[] { "connect", "idle" })
        {
            var h = Opened(at, s.Client(Merged(Once, Map((limit, 500)))));
            at.Afresh();
            if ("connect" == limit)
            {
                s.Far(1, Wait);
            }
            else
            {
                at.Breaks(1, Wait);
            }
            var err = Refused(() => h.Put(Data()), "timeout");
            Assert.Equal(limit, Member(err.Timeout, "kind"));
            Assert.Equal((limit, "connect" == limit ? null : "0"), (limit, h.Token()?["offset"]?.ToString()));
            Assert.True(s.Net.LetGo(1), limit);
        }
    }

    private static void SendGivenUp(LinkSite s, SessionFar at)
    {
        var token = Halved(at, s.Client(Steps)).Token;
        Assert.Equal(s.Url, token["url"]);
        var other = Opened(at, s.Client(Steps));
        at.Plan();
        other.Put(Data(), Map(("resume", token)));
        Arrived(at, "");
        Assert.Empty(s.Asked());
        Assert.Null(other.Token());

        // As it waits for a session that is busy, and before it begins.
        var client = s.Client(Steps);
        var h = Opened(at, client);
        at.Afresh().Breaks(2, s.Signalled(Say(503, ("retry-after", "20"))));
        var began = Stopwatch.StartNew();
        Refused(() => h.Put(Data(), null, s.Ctrl()), "request_aborted");
        Assert.InRange(began.ElapsedMilliseconds, 0, 10000);
        Assert.NotNull(h.Token());
        at.Plan();
        s.GiveUp();
        Refused(() => h.Put(Data(), null, s.Ctrl()), "request_aborted");
        Assert.Equal((0, 0), s.Counts());
        if (Has("stream"))
        {
            // A source that fails because it is given up on is no failure of its own.
            at.Afresh();
            var gives = new Let(Data()[..1000], (Func<object>)(() =>
            {
                s.GiveUp();
                return new IOException("take");
            }));
            Refused(() => h.Put(BinarySource.Stream(client, gives, Whole), null, s.Ctrl()), "request_aborted");
        }
    }

    private static void SendLetGo(LinkSite s, SessionFar at)
    {
        var client = s.Client(Once);
        var bodies = s.Bodies(client);
        object? held = null;
        foreach (var one in s.Sources(client, Data()).Where(one => one.Sized))
        {
            var h = Opened(at, client);
            at.Afresh();
            h.Put(one.Make(), null, Map(("progress", (Action<Dictionary<string, object?>>)(_ => held ??= h.Token()))));
        }
        BinarySource.Abort(client, held);
        Assert.NotEmpty(bodies);
        Assert.All(bodies, body => Assert.True(body.Closed));
        foreach (var leaves in Has("stream") ? new[] { false, true } : Array.Empty<bool>())
        {
            var own = s.Client(Once);
            var h = Opened(at, own);
            at.Afresh();
            Wrapped(own, (fetch, ctx, url, def) =>
            {
                if (!leaves || !Appends(def))
                {
                    return fetch(ctx, url, def);
                }
                ((Stream)def["body"]!).ReadExactly(new byte[1000]);
                return Map(("status", 400), ("statusText", "Bad Request"), ("headers", Map()), ("body", ""));
            });
            var stream = new Let(Data());
            void Put() => h.Put(BinarySource.Stream(own, stream, Whole));
            if (leaves)
            {
                Refused(Put, "binary_source_spent");
            }
            else
            {
                Put();
            }
            Assert.True(stream.Closed);
        }
    }

    // How many members each list and map has that is reached from a value.
    internal static Dictionary<string, object?> Sizes(object? node, string at)
    {
        var sizes = Map();
        if (node?.GetType().GetProperty("Count")?.GetValue(node) is int many)
        {
            sizes[at] = many;
        }
        foreach (var name in (node as IDictionary)?.Keys.Cast<object>() ?? Array.Empty<object>())
        {
            sizes = Merged(sizes, Sizes(((IDictionary)node!)[name], at + "." + name));
        }
        return sizes;
    }

    private static void Leaves(LinkSite s, SessionFar at)
    {
        var on = new Dictionary<string, object?>();
        foreach (var name in new[] { "audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "ratelimit",
            "retry", "telemetry", "timeout" }.Where(Featured))
        {
            on[name] = Map(("active", true));
        }
        var left = new List<string>();
        foreach (var steps in new[] { 2, 8 })
        {
            var sizes = new List<string>();
            var h = Opened(at, Hooked(s.Client(Steps, on), (stage, ctx) =>
            {
                if ("PreDone" == stage)
                {
                    sizes.Add(Text(Sizes(ctx.Out, "out")));
                }
            }));
            at.Afresh();
            sizes.Clear();
            h.Put(new byte[steps * Step]);
            left.Add(sizes[0]);
        }
        Assert.Equal(left[0], left[1]);
    }

    private static void Aborted(LinkSite s, SessionFar at)
    {
        var client = s.Client(Steps);
        s.States = Map(("expires", 3600));
        var half = Halved(at, client);
        Assert.NotNull(half.Token["expires"]);
        var other = Opened(at, client);
        at.Plan().Breaks(1, s.Signalled(Wait));
        Refused(() => other.Put(Data(), Map(("resume", half.Token)), s.Ctrl()), "request_aborted");
        var later = Dumped(other.Token());
        Assert.Equal(Text(Merged(half.Token, Map(("offset", later["offset"]), ("sha256", later["sha256"])))),
            Text(Merged(half.Token, later)));
        Assert.Equal(half.Token.Keys.ToHashSet(), later.Keys.ToHashSet());
        Assert.NotNull(half.H.Token());
        at.Plan();
        BinarySource.Abort(client, half.Token);
        Assert.Equal("DELETE", Assert.Single(s.Took()).Method);
        Assert.True(at.Session(1).Gone);
        Bare(s.Took()[0], Sent);
        Assert.Null(other.Token());
        Assert.Null(half.H.Token());
        foreach (var none in new[] { Map(("entity", "link"), ("slot", "none")), Map(("entity", "none"), ("slot", "")),
            Map(("entity", "link"), ("slot", ""), ("dialect", "take")) })
        {
            Refused(() => BinarySource.Abort(client, Merged(half.Token, none)), "binary_resume_invalid");
        }

        // One of no slot is ended as Direct() asks, where the client allows that.
        var held = s.Client(null, null, Map(("allow", Map(("op", new List<object?> { "load" })))));
        var raw = (Exception)held.Direct(Map(("path", "/thing")))["err"]!;
        var err = Refused(() => BinarySource.Abort(held, Merged(half.Token, Map(("entity", "link"), ("slot", "")))));
        Assert.Equal(raw.Message, err.Message);
    }

    private static int Open(ProjectNameSDK client) => ((IDictionary)typeof(BinaryFeature)
        .GetField("_open", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(client._binary)!).Count;

    // In a method of its own, whose frame holds the entity no longer than it runs.
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static WeakReference Left(SessionFar at, ProjectNameSDK client, int n, bool done)
    {
        at.Site.Before = n;
        at.Afresh();
        var h = done ? Opened(at, client) : Halved(at, client).H;
        if (done)
        {
            h.Put(Data());
        }
        return new WeakReference(h.Ent);
    }

    private static void Forgotten(LinkSite s, SessionFar at)
    {
        var client = s.Client(Steps);
        var kept = new List<LinkSite.Moves>();
        void Keep(int n)
        {
            s.Before = n;
            at.Afresh();
            kept.Add(Halved(at, client).H);
        }
        Keep(0);
        Keep(1);
        var done = Left(at, client, 2, true);
        Assert.Equal(2, Open(client));
        var half = Left(at, client, 3, false);
        Assert.True(Until(() =>
        {
            GC.Collect();
            return !done.IsAlive && !half.IsAlive;
        }));
        // One that is gone goes from the list as others come.
        Keep(4);
        GC.Collect();
        Keep(5);
        Assert.Equal(4, Open(client));
        Assert.All(kept, one => Assert.NotNull(one.Token()));
    }

    private static void Staged(LinkSite s, SessionFar at)
    {
        var stages = new List<string>();
        var counts = new List<long>();
        var client = Hooked(s.Client(Steps), (stage, _) => stages.Add(stage));
        var h = Opened(at, client);
        stages.Clear();
        h.Put(Data(), null, Map(("progress", (Action<Dictionary<string, object?>>)(shown => counts.Add(Count(shown["count"]))))));
        Assert.Equal(new[] { "PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone" }, stages);
        Assert.Equal(counts.Order(), counts);
        Assert.Equal(Whole, counts[^1]);
        // Its token can outlive the call, so the session's URL is a secret of the client's.
        Assert.DoesNotContain(CorpusWire.Stem, client.GetUtility().Clean(client.GetRootCtx(), s.Url) as string);
    }

    // Runs where the operation that hands the link out has these endpoints.
    private static void Pointed(LinkSite s, Action run, params object?[] points)
    {
        var op = MapOf(Member(Member(MapOf(Config, "entity"), s.Ref.Entity), "op"), s.Ref.Op);
        var back = LinkSupport.Put(op, "points", points.ToList());
        try
        {
            run();
        }
        finally
        {
            back();
        }
    }

    private static void Unrouted(LinkSite s, SessionFar at)
    {
        var point = s.Ref.Point;
        var token = Halved(at, s.Client(Steps)).Token;
        var select = MapOf(point, "select");
        Dictionary<string, object?> Asking(string name) => Merged(point, Map(("select",
            Merged(select, Map(("exist", ListOf(select.GetValueOrDefault("exist")).Append(name).ToList()))))));
        var h = Opened(at, s.Client(Steps));
        at.Plan();
        Pointed(s, () =>
        {
            if (0 < s.Asks())
            {
                Refused(() => h.Put(Data()), "point_no_match");
            }
            h.Put(Data(), Map(("resume", token)));
        }, Asking("quality"), Asking("bitrate"));
        Assert.Empty(s.Asked());
        Arrived(at, "");
        var asked = s.Took()[0];

        var other = Dialects().FirstOrDefault(one => one != at.Dialect);
        if (other == null)
        {
            return;
        }
        // An endpoint that states two kinds of session goes on by that of the token.
        var another = Merged(s.Fact(), Map(("session", other)));
        at.Afresh();
        var half = Halved(at, s.Client(Steps)).Token;
        Pointed(s, () => h.Put(Data(), Map(("resume", half))),
            Merged(point, Map(("links", new List<object?> { another, s.Fact() }))));
        Arrived(at, "");
        var again = s.Took()[0];
        Assert.Equal(asked.Method + " " + Text(asked.Names), again.Method + " " + Text(again.Names));
        if ("action" != s.Ref.Kind)
        {
            return;
        }
        // The session of another endpoint of the operation, which no field of the match names.
        at.Plan();
        Pointed(s, () => Refused(() => h.Put(Data(), Map(("resume", Merged(token, Map(("dialect", other)))))),
            "binary_resume_invalid"), point, Merged(point, Map(("links", new List<object?> { another }),
                ("select", Merged(select, Map(("$action", "other")))))));
        Assert.Equal((0, 0), s.Counts());
    }

    private static void Resumed(LinkSite s, SessionFar at)
    {
        var token = Halved(at, s.Client(Steps)).Token;
        var client = s.Client();
        at.Plan();
        foreach (var (entity, accessor) in Accessors(client))
        {
            if (accessor.Invoke(client, new object?[] { null }) is IBinarySession session)
            {
                Refused(() => session.Resume(Merged(token, Map(("entity", entity)))), "binary_resume_invalid");
            }
        }
        Assert.Equal((0, 0), s.Counts());
    }

    private static void Stored(LinkSite s, SessionFar at)
    {
        foreach (var form in new[] { 0, 1, 2 })
        {
            at.Afresh();
            var token = Halved(at, s.Client(Steps)).Token;
            var other = Opened(at, s.Client(Steps));
            at.Plan();
            other.Put(Data(), Map(("resume", Forms(token)[form])));
            Arrived(at, "form " + form);
            Assert.Empty(s.Asked());
        }
    }

    private static void Spoilt(LinkSite s, SessionFar at)
    {
        var half = Halved(at, s.Client(Steps));
        var names = new HashSet<string> { "binary$", "entity", "slot", "dialect", "match", "url", "size", "offset", "sha256" };
        Assert.Equal(names, half.H.Token()!.Keys.ToHashSet());
        var client = s.Client(Once);
        var h = Opened(at, client);
        // One of a session that was handed out with bytes in it has no digest of them.
        Refused(() => h.Put(Data()), "binary_session_conflict");
        Assert.Equal(names.Where(name => "sha256" != name).ToHashSet(), h.Token()!.Keys.ToHashSet());
        Refused(() => h.Put(Data(), Map(("resume", Merged(half.Token, Map(("sha256", half.Token["sha256"] + "\n")))))),
            "binary_resume_invalid");
        Spoils(half.Token, given => h.Put(Data(), Map(("resume", given))));
        Spoils(half.Token, given => BinarySource.Abort(client, given));
    }

    private static void SendNothing(LinkSite s, SessionFar at)
    {
        var client = s.Client(Once);
        var h = Opened(at, client);
        at.Afresh().Breaks(1, Say(500));
        Assert.Equal(500, Refused(() => h.Put(Data())).Status);
        BinarySource.Abort(client, h.Token());
        Assert.Equal(new[] { "PUT 0", "PUT 262144", "DELETE 0" },
            s.Took().Select(req => req.Method + " " + req.Headers.GetValueOrDefault("content-length")));
        s.Took().ForEach(req => Bare(req, Sent));
    }

    private static void SendAtOnce(LinkSite s, SessionFar at)
    {
        if (0 == s.Asks())
        {
            throw new LeftOut("its link is that of a record");
        }
        var client = s.Client(Steps);
        AtOnce(Enumerable.Range(0, 4).Select(_ => Opened(at, client)).ToList()
            .Select(h => (Func<object>)(() => h.Put(Data()))));
        Assert.Equal(Enumerable.Repeat(Sum(Data()), 4), Enumerable.Range(1, 4).Select(n => at.Session(n).Sum));
    }

    private static void InSlot(LinkSite s, ProjectNameSDK client)
    {
        var digest = Sum(Data()).Split(' ')[1].ToLowerInvariant();
        Assert.Equal((Whole, '"' + digest[..32] + '"'), (Count(s.Slot(client)["size"]), s.Slot(client)["etag"]));
    }

    private static void Mocked(LinkSite s, SessionFar at)
    {
        var client = s.Offline();
        Opened(at, client).Put(Data(), Map(("chunk", Step)));
        InSlot(s, client);

        var appends = 0;
        Wrapped(client, (fetch, ctx, url, def) =>
        {
            if (Appends(def) && 2 == ++appends)
            {
                s.GiveUp();
            }
            return fetch(ctx, url, def);
        });
        var h = Opened(at, client);
        Refused(() => h.Put(Data(), Map(("chunk", Step)), s.Ctrl()), "request_aborted");
        var token = Dumped(h.Token());
        BinarySource.Abort(client, token);
        Assert.Equal(404, Refused(() => h.Put(Data(), Map(("resume", token))), "binary_session_expired").Status);
    }

    private static void MockedOnce(LinkSite s, SessionFar at)
    {
        var client = s.Offline();
        var h = Opened(at, client);
        void Put(string at_, string dialect) =>
            BinarySource.Link(client, at_, Map(("session", dialect))).Put(Data(), Map(("chunk", Step)));
        var url = (string)h.Link("write")["url"]!;
        Assert.Equal(1 == s.Asks(), url != (string)h.Link("write")["url"]!);
        foreach (var other in new[] { "https://files.example.test/take", url.Split('?')[0], url.Replace("/p1/", "/p2/"),
            url.Replace("expires=", "expires=9"), url.Replace("upload=", "upload=9") })
        {
            Assert.Equal(404, Refused(() => Put(other, at.Dialect), "binary_session_expired").Status);
        }
        foreach (var other in Dialects().Where(one => one != at.Dialect))
        {
            Refused(() => Put(url, other), "binary_session_expired");
        }
        Put(url, at.Dialect);
        InSlot(s, client);
        Refused(() => Put(url, at.Dialect), "graph" == at.Dialect ? "binary_session_expired" : "binary_session_conflict");
        Assert.Equal((0, 0), s.Counts());
    }

    private static void OwnLink(LinkSite s, SessionFar at)
    {
        var by = s.Own(s.Client(Steps), ("session", at.Dialect));
        at.Breaks(2, s.Signalled(Wait));
        var err = Refused(() => by.Put(Data(), null, s.Ctrl()), "request_aborted");
        var token = Dumped(by.Token());
        Assert.Equal(s.Url, token["url"]);
        Assert.DoesNotContain(CorpusWire.Stem, Quoted(err));
        at.Plan();
        var other = s.Own(s.Client(Steps), ("session", at.Dialect));
        Assert.Same(other.Handle, other.Put(Data(), Map(("resume", token))));
        Arrived(at, "");
        Assert.Empty(s.Asked());
        Assert.Equal(Whole, Count(other.Info()!["size"]));
        Refused(() => other.Bytes(), "binary_link_refused");
    }
}
