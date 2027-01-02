// A file that goes by a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, hooks, threads, and a wrapper of the program's own.

using System.Diagnostics;
using System.Globalization;
using System.IO.Compression;
using System.Runtime.CompilerServices;
using System.Text;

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

public class LinkTest
{
    internal const string Without = "this SDK does not have the indirect plugin active";
    private const string Unlinked = "this SDK declares no slot that a link moves";

    internal static readonly string[] Sent = { "content-length", "content-type", "transfer-encoding" };

    // The most that a call may hold of a file of 64 MB.
    internal const long Little = 16 << 20;

    private readonly ITestOutputHelper _out;

    public LinkTest(ITestOutputHelper output) => _out = output;

    // A case, and what its slot or this SDK must have for it.
    private sealed record Kase(string Name, Action<LinkSite> Run, params string[] Needs);

    private const string Beside = "the link to another slot's file, beside this one's, is not taken for it";

    private static readonly Kase[] Reading =
    {
        new("each way of reading gives the file, and nothing of the client goes with it", ReadEachWay),
        new("a file of 64 MB is read in constant memory", ReadHuge),
        new("a file cut short, one that stalls, and no answer at all", ReadBroken),
        new("a save that breaks goes on by its link, from the bytes it has", SaveOn, "fs", "resume"),
        new("one that breaks past the end of its link goes on by another", SaveByAnother, "fs", "resume", "again"),
        new("one whose next link is refused too keeps what it has", SaveRefused, "fs", "resume"),
        new("the token of a kept part holds no link, and goes on in another client", SaveByToken, "fs", "resume"),
        new("a stream left before its end lets its connection go", StreamLeft, "stream"),
        new("a redirect is followed with nothing of the client, where hosts let it", ReadRedirected),
        new("a call given up on ends, wherever it is", ReadGivenUp),
        new("a call that a hook gives up on sends no request for the file", ReadHooked, "again"),
        new("a call is one run of the pipeline, done after its file", ReadStages),
        new("a hook that shows its whole call shows nothing that the link states for itself", ReadShown, "again"),
        new("a wrapper that adds a header to each request fails every leg", ReadTraced),
        new("an answer that no file is read from is let go", ReadLetGo),
        new("an error shows no bytes of an answer, nor a place that it names", ReadQuoted),
        new("a refusal keeps its status, compressed or without an end", ReadCoded),
        new("a save is held to the digest that its link states", SaveDigest, "fs", "resume", "digest"),
        new("a link asked for again goes under another key of the feature", ReadKeyed, "idempotency", "again"),
        new("an operation that goes without a key is asked again without one, and a key of the caller's goes " +
            "with one request", ReadUnkeyed, "again"),
        new("a condition goes with the request for a link, and with none for the file", ReadConditioned),
        new("a link that is missing, or empty, is named by where it should have been", ReadMissing),
        new("a hook that answers the call itself hands out the link that is used", ReadAnswered),
        new("a file that went by a link is counted as such, in all and by its operation", ReadCounted, "metrics"),
        new("an answer that is a list hands out the link of its first record", ReadListed, "again"),
        new("an action is asked for its link, whatever its entity holds", ReadAsked, "again"),
        new("each header that a link needs can have a place of its own in the answer", ReadNamed),
        new("a header of a body's own that a link states goes with a request that has none", ReadStated),
        new("the program's own trace goes to the API, and not with the file", ReadWithin),
        new("a link is found in the answer to each request, in a header too", ReadFromHeader, "again"),
        new("a link relative to a redirected answer is at the place it came from", ReadRelative, "again"),
        new("at the API a link replaces what the client states, and no hosts hold it", ReadAtApi),
        new("a link states a credential of its own, whose refusal refreshes no token", ReadCredential, "secrets"),
        new("a wrapper that builds each request anew leaves the file outside the deadline", ReadAnew, "timeout"),
        new("what a wrapper sends once its call is over is as bare", ReadLate),
        new("of the endpoints of an operation, the one that states the link is asked", ReadRouted, "again"),
        new(Beside, GoesBeside),
        new("files that one client reads at once each go by their own link", ReadAtOnce, "again"),
        new("in test mode a file cut short goes on by its link", MockedCut, "fs", "resume"),
        new("in test mode the slot is read by a link to no real host, signed for it", MockedLink),
        new("in test mode a plain call answers the link, its end as the model names it", MockedPlain, "again"),
    };

    private static readonly Kase[] Writing =
    {
        new("each thing that holds a file is sent as it is, with its length", SendEach),
        new("the answer to each request is let go", SendLetGo),
        new("a file of 64 MB is sent in constant memory", SendHuge),
        new("a file that went is held by nothing of its call", SendForgotten),
        new("what is no file, or cannot be sent, is refused before a link is asked for", SendNone),
        new("a link that is refused is asked for again, with what can be sent again", SendAgain),
        new("a source that fails, or is not as long as it says, ends the call", SendFailing, "stream"),
        new("a stream that is not read to its end is let go at each end of its call", SendReleased, "stream"),
        new("a stream given as it is goes from memory, and nothing goes of one given up on", SendBare),
        new("a far end that does not answer, and an answer that is lost, have no status", SendUnanswered),
        new("at the API a file goes with what the client states, and asks for no type", SendAtApi),
        new("the request for a file is tried again only where that stores it once", SendRetried, "retry"),
        new("a redirect is followed with the file at the origin of the link alone", SendRedirected),
        new("a link that states form fields takes the file after them, in a form", SendForm, "form"),
        new("a call given up on ends, as its file goes and between two reads of it", SendGivenUp),
        new("the operation that ends a write is a call of its own, once the file is there", SendEnd, "end"),
        new(Beside, GoesBeside),
        new("in test mode what is put at a link is kept, and is none to read by", MockedPut),
        new("in test mode a file in a form is kept without the form", MockedForm, "form"),
    };

    private static readonly Kase[] Owning =
    {
        new("each way of reading gives the file, and a printed link shows nothing", OwnEachWay),
        new("each thing that holds a file is sent as the link says, and it answers the link", OwnSent),
        new("an empty type or method counts as none", OwnEmpty),
        new("its end is a time, or counts from when the link was made", OwnEnd),
        new("its URL is the one that a browser reads in the same text", OwnText),
        new("its first refusal is final, and its error shows none of it", OwnRefused),
        new("a save by it that breaks goes on by the same URL, from the bytes it has", OwnSaveOn, "fs", "resume"),
        new("one that .NET reads no URL in is refused, and not shown", OwnUnread),
        new("what the client allows holds it as it holds Direct()", OwnAllowed),
        new("what the program's own fetch threw is the cause of its error, but for a link", OwnThrown),
        new("at the API it carries what Direct() sends, the credential of a provider too", OwnProvided, "secrets"),
        new("in test mode what is put at a URL is read there, and is in no slot", OwnMocked),
        new("the token of a kept part names the link, and goes on by one signed anew", OwnToken, "fs", "resume"),
        new("the token that its error carries goes on in another client", OwnErrorToken, "fs", "resume"),
    };

    internal static string? LackingPlugin() => Has("indirect") ? null : Without;

    private static string? LackingSlot() =>
        LackingPlugin() ?? (0 == LinkSupport.LinkSlots().Count ? Unlinked : null);

    // Whether this SDK, or a slot, has what a case needs: a plugin, a feature, a form, an
    // operation that ends the write, or a link that can be asked for again, or by a GET.
    private static bool Fits(LinkSlot? ref_, Kase kase) => kase.Needs.All(need => need switch
    {
        "form" => LinkSupport.Probe().GetUtility().Codec.ContainsKey("multipart"),
        "end" => ref_!.Complete != null,
        "again" => "record" != ref_!.Kind,
        _ => Has(need) || Featured(need),
    });

    // The first slot of each kind takes every case, and each other the link of its own model.
    private static IEnumerable<(string, Action)> SlotCases()
    {
        static (string, Action) Case(LinkSlot ref_, string name, Dictionary<string, object?>? more, Action<LinkSite> run) =>
            (ref_ + " " + ref_.Way + ": " + name, () => LinkSite.On(ref_, more, run));
        var ran = new HashSet<(string, string)>();
        foreach (var ref_ in LinkSupport.LinkSlots())
        {
            var reads = "read" == ref_.Way;
            if (0 < LinkSupport.DirectOps(ref_).Count)
            {
                if (!reads)
                {
                    yield return Case(ref_, "a file without a type has that of its own operation",
                        Map(("media", "audio/other")), OwnType);
                    yield return Case(ref_, "its own operation takes a file up to the limit of the slot", Map(), ByLimit);
                }
                continue;
            }
            yield return Case(ref_, "its file goes by the link that the model states", null, ByTheModel);
            if (!ran.Add((ref_.Way, ref_.Kind)))
            {
                continue;
            }
            foreach (var one in (reads ? Reading : Writing).Where(one => Fits(ref_, one)))
            {
                yield return Case(ref_, one.Name, Merged(
                    one.Needs.Contains("form") ? Map(("fields", "link.fields")) : null,
                    one.Needs.Contains("end") ? Map(("complete", ref_.Complete)) : null), one.Run);
            }
        }
    }

    [Fact]
    public void AFileGoesByTheLinkOfItsSlot() => RunBlock("indirect", LackingSlot(), SlotCases, _out);

    [Fact]
    public void AFileGoesByALinkThatNoOperationHandedOut() => RunBlock("link", LackingPlugin(),
        () => Owning.Where(one => Fits(null, one)).Select(one =>
            (one.Name, (Action)(() => LinkSite.On(null, null, one.Run)))), _out);

    internal static string Whole() => Sum(Content());

    private static string AllHuge() => Sum(Pieces(LinkFar.Huge));

    internal static string SumAt(string path) => Sum(File.OpenRead(path));

    // The file by each way of reading that this SDK has.
    private static List<string> ByEach(LinkSite.Moves h, LinkSite s)
    {
        var got = new List<string> { Sum(h.Bytes()) };
        if (Has("stream"))
        {
            var into = new MemoryStream();
            h.Pipe(into);
            got.Add(Sum(into.ToArray()));
            got.Add(Sum(h.Stream()));
            got.Add(Sum(h.Open()));
        }
        if (Has("fs"))
        {
            h.Save(s.At("own.bin"));
            h.SaveInto(s.Dir);
            got.Add(SumAt(s.At("own.bin")));
            got.Add(SumAt(s.At("take.bin")));
        }
        return got;
    }

    private static void Reads(LinkSite.Moves h) => Assert.Equal(Whole(), Sum(h.Bytes()));

    private static void ReadEachWay(LinkSite s)
    {
        var h = s.On(s.Client());
        var record = Text(h.Ent!.Data());
        var got = ByEach(h, s);
        Assert.Equal(Enumerable.Repeat(Whole(), s.Took().Count), got);
        foreach (var req in s.Took())
        {
            Bare(req, "accept-encoding");
            Assert.Equal("identity", req.Headers["accept-encoding"]);
        }
        // The answer to a plain load is the entity's record.
        Assert.Equal("load" == s.Ref.Kind, record != Text(h.Ent.Data()));
        Assert.Equal(Size, Count(h.Info()!["size"]));
        Assert.Equal("take.bin", h.Info()!["name"]);
        Reads(s.Plan().On(s.Client(Map(("identity", false)))));
        Bare(s.Took()[0]);
    }

    private static void ReadHuge(LinkSite s)
    {
        s.Far(0, HugeFile);
        var h = s.On(s.Client());
        var got = new List<string>();
        if (Has("stream"))
        {
            AssertLittle(HeldBy(() => got.Add(Sum(h.Stream()))), "Stream()");
        }
        if (Has("fs"))
        {
            AssertLittle(HeldBy(() => h.Save(s.At("huge.bin"))), "Save()");
            got.Add(SumAt(s.At("huge.bin")));
            File.Delete(s.At("huge.bin"));
        }
        Assert.Equal(Enumerable.Repeat(AllHuge(), got.Count), got);
    }

    internal static void AssertLittle(long held, string what) => Assert.True(held < Little, what + " held " + held);

    private static void ReadBroken(LinkSite s)
    {
        var client = s.Client(Map(("connect", 500), ("idle", 500)));
        s.Far(0, Cut);
        var h = s.On(client);
        Refused(() => h.Bytes(), "binary_truncated");
        foreach (var kind in new[] { "idle", "connect" })
        {
            s.Plan().Far(0, "idle" == kind ? Stall : Wait);
            var err = Refused(() => h.Bytes(), "timeout");
            Assert.Equal(kind, Member(err.Timeout, "kind"));
            Assert.Equal("idle" == kind ? 200 : -1, err.Status);
            Assert.Equal((s.Asks(), 1), s.Counts());
            Assert.True(s.Net.LetGo(1), kind);
        }
        s.States = Map(("url", "http://127.0.0.1:1/files/take"));
        var none = s.Plan().On(client);
        Assert.Equal(-1, Refused(() => none.Bytes()).Status);
    }

    // Saves the slot's file by a client of its own, and gives what its progress said last.
    private static Dictionary<string, object?> Save(LinkSite s, Dictionary<string, object?>? binary = null,
        Dictionary<string, object?>? opts = null)
    {
        var seen = new List<Dictionary<string, object?>>();
        s.On(s.Client(binary)).Save(s.At("own.bin"), opts,
            Map(("progress", (Action<Dictionary<string, object?>>)seen.Add)));
        return seen[^1];
    }

    // What a save that is cut short asks for, the links that it uses in their order, and the
    // attempt that its last progress names.
    private static void Saves(LinkSite s, int asked, string sigs, int attempt)
    {
        var last = Save(s);
        Assert.Equal(Whole(), SumAt(s.At("own.bin")));
        File.Delete(s.At("own.bin"));
        Assert.Equal((asked, sigs), (s.Asked().Count, s.Sigs()));
        Assert.Equal((attempt, Size), (Count(last["attempt"]), Count(last["count"])));
        Assert.DoesNotContain("part", last.Keys);
    }

    // What a save did that went on from a kept part of 1,000 bytes.
    private static void WentOn(LinkSite s)
    {
        Assert.Equal(Whole(), SumAt(s.At("own.bin")));
        Assert.Equal(new[] { "bytes=1000-69999" }, s.Took().Select(req => req.Headers.GetValueOrDefault("range")));
    }

    private static void SaveOn(LinkSite s)
    {
        Saves(s, s.Asks(), "1", 1);
        s.Plan().Far(1, Cut);
        Saves(s, s.Asks(), "1,1", 2);
        GoesOn(s.Took()[1]);
        if (0 == s.Asks())
        {
            // What may not be asked for twice is not, however near the end of its link is.
            s.States = Map(("expires", 1));
            s.Plan().Far(1, Cut);
            Saves(s, 0, "1,1", 2);
        }
    }

    private static void GoesOn(Req next)
    {
        Bare(next, "accept-encoding", "if-range", "range");
        Assert.Equal(("bytes=1000-69999", Etag), (next.Headers["range"], next.Headers["if-range"]));
    }

    private static void SaveByAnother(LinkSite s)
    {
        // A lifetime counts from the answer: the first is over once it is used.
        s.States = Map(("expires", 1));
        s.Far(1, Cut);
        Saves(s, 2, "1,2", 2);
        s.States = Map();
        s.Plan().Far(1, Cut).Far(2, Say(403));
        Saves(s, 2, "1,1,2", 3);
    }

    private static List<string> Partials(string dir) =>
        Directory.GetFileSystemEntries(dir).Where(name => name.EndsWith(".part", StringComparison.Ordinal)).ToList();

    private static void SaveRefused(LinkSite s)
    {
        s.Far(0, Say(403)).Far(1, Cut);
        var err = Refused(() => Save(s, null, Map(("keepPartial", true))), "binary_link_expired");
        Assert.Equal(403, err.Status);
        Assert.Equal((2 * s.Asks(), 2 + s.Asks()), s.Counts());
        Assert.Equal(1000, Count(Member(err.Resume, "offset")));
        Assert.Single(Partials(s.Dir));
    }

    private static void SaveByToken(LinkSite s)
    {
        s.Far(0, Cut);
        var err = Refused(() => Save(s, Map(("attempts", 1)), Map(("keepPartial", true))), "binary_truncated");
        var shown = Text(err.Resume);
        Assert.False(shown.Contains("sig") || shown.Contains("http"), shown);
        var token = (Dictionary<string, object?>)SdkUtility.ReadJson(shown)!;
        Assert.DoesNotContain(null, token.Values);
        var h = s.Plan().On(s.Client());
        Refused(() => h.Save(s.At("own.bin"), Map(("resume", Merged(token, Map(("url", s.Url)))))), "binary_resume_invalid");
        Assert.Equal((0, 0), s.Counts());
        h.Save(s.At("own.bin"), Map(("resume", token)));
        WentOn(s);
        Spoils(token, given => h.Save(s.At("own.bin"), Map(("resume", given))));
        foreach (var form in new[] { 0, 1, 2 })
        {
            File.Delete(s.At("own.bin"));
            s.Plan().Far(0, Cut);
            err = Refused(() => Save(s, Map(("attempts", 1)), Map(("keepPartial", true))), "binary_truncated");
            h = s.Plan().On(s.Client());
            h.Save(s.At("own.bin"), Map(("resume", Forms(err.Resume!)[form])));
            WentOn(s);
        }
    }

    private static void StreamLeft(LinkSite s)
    {
        s.Far(0, Stall);
        var h = s.On(s.Client());
        h.Stream().Dispose();
        using (var stream = h.Stream())
        {
            Assert.Equal(Content()[0], stream.ReadByte());
        }
        Assert.True(s.Net.LetGo(2), "a connection is held");
    }

    private static void ReadRedirected(LinkSite s)
    {
        s.States = Map(("headers", Map(("Authorization", "Link b5Xq2Rt9Lm4w"))));
        s.Far(1, Say(302, ("location", s.Net.Api + "/files/back")));
        var h = s.On(s.Client());
        Reads(h);
        Bare(s.Took()[0], "accept-encoding", "authorization");
        Assert.Equal("/files/back", s.Took()[1].Url);
        Bare(s.Took()[1], "accept-encoding");
        s.Plan().Far(0, Say(302, ("location", s.Net.Far.Replace("127.0.0.1", "0.0.0.0") + "/files/next")));
        Refused(() => h.Bytes(), "binary_redirect_refused");
        Assert.Single(s.Took());
        // A host can be listed with its port.
        var named = s.Net.Far.Replace("127.0.0.1", "localhost");
        s.Plan().Far(1, Say(302, ("location", named + "/files/next")));
        Reads(s.On(s.Client(Map(("hosts", new List<object?> { s.Net.Far[7..], named[7..] })))));
    }

    private static void ReadGivenUp(LinkSite s)
    {
        var h = s.On(s.Client());
        s.Plan().Far(0, s.Soon(Stall));
        Refused(() => h.Bytes(s.Ctrl()), "request_aborted");
        Assert.True(s.Net.LetGo(1), "a file's connection is held");
        foreach (var by in new[] { h, s.On(s.Client(Map(("idle", 0)))) })
        {
            s.Plan().Far(0, s.Soon(Say(202, ("retry-after", "15"))));
            Refused(() => by.Bytes(s.Ctrl()), "request_aborted");
            Assert.Single(s.Took());
        }
        if (0 < s.Asks())
        {
            s.Plan().Api(0, s.Signalled(Wait));
            Refused(() => h.Bytes(s.Ctrl()), "request_aborted");
            Assert.Equal((1, 0), s.Counts());
            Assert.True(s.Net.LetGo(1), "the API's connection is held");
        }
    }

    private static void ReadHooked(LinkSite s)
    {
        var h = s.On(Hooked(s.Client(), (stage, _) =>
        {
            if ("PreResponse" == stage)
            {
                s.GiveUp();
            }
        }));
        Refused(() => h.Bytes(s.Ctrl()), "request_aborted");
        Assert.Equal((1, 0), s.Counts());
    }

    private static void ReadStages(LinkSite s)
    {
        var stages = new List<string>();
        var h = s.On(Hooked(s.Client(), (stage, _) => stages.Add(stage + " " + s.Took().Count)));
        stages.Clear();
        h.Bytes();
        Assert.Equal(new[] { "PrePoint 0", "PreSpec 0", "PreRequest 0", "PreResponse 0", "PreResult 1", "PreDone 1" }, stages);
    }

    private static void ReadShown(LinkSite s)
    {
        var shown = new List<string>();
        s.States = Map(("headers", Map(("X-Ref", "ref-k3Vt8QpL"), ("x-none", null))));
        var h = s.On(Hooked(s.Client(), (stage, ctx) => shown.Add(stage + Text(ctx.Utility!.Clean(ctx, ctx)))));
        shown.Clear();
        Reads(h);
        Assert.Equal(6, shown.Count);
        Assert.Empty(shown.Where(one => one.Contains("k3Vt8QpL")));
        Bare(s.Took()[0], "accept-encoding", "x-ref");
    }

    private static void ReadTraced(LinkSite s)
    {
        var client = s.Client();
        var h = s.On(client);
        Wrapped(client, (fetch, ctx, url, def) =>
            fetch(ctx, url, Merged(def, Map(("headers", Merged(def["headers"], Map(("x-trace", "t1"))))))));
        Refused(() => h.Bytes(), "binary_link_refused");

        // Nor does one reach what is no URL, built anew without its mark.
        var other = s.Client();
        var by = s.On(other);
        Wrapped(other, (fetch, ctx, url, def) =>
        {
            var anew = Merged(def);
            return fetch(ctx, anew.Remove("bare") ? "nowhere" : url, anew);
        });
        Refused(() => by.Bytes(), "binary_link_refused");
        Assert.Empty(s.Took());
    }

    private static void ReadLetGo(LinkSite s)
    {
        var client = s.Client();
        s.Far(1, Say(202, ("retry-after", "0"))).Far(2, Say(403));
        var h = s.On(client);
        var bodies = s.Bodies(client);
        if (0 == s.Asks())
        {
            Refused(() => h.Bytes(), "binary_link_expired");
        }
        else
        {
            Reads(h);
        }
        Assert.True(bodies[0].Closed && bodies[1].Closed);

        // So is one that comes all the same once the call is given up on.
        var late = s.Client();
        var by = s.Plan().On(late);
        var left = s.Bodies(late);
        GivenUpAsItAnswers(s, late);
        Refused(() => by.Bytes(s.Ctrl()), "request_aborted");
        Assert.True(left[0].Closed);
    }

    // A transport that knows of no signal, and answers a call that is given up on meanwhile.
    private static void GivenUpAsItAnswers(LinkSite s, ProjectNameSDK client) =>
        Wrapped(client, (fetch, ctx, url, def) =>
        {
            var answer = fetch(ctx, url, def);
            if (url.StartsWith(s.Net.Far, StringComparison.Ordinal))
            {
                s.GiveUp();
            }
            return answer;
        });

    private static void ReadQuoted(LinkSite s)
    {
        s.Far(0, Says(500, Map(("content-type", "application/octet-stream"),
            ("location", s.Net.Far + "/files/other?sig=" + Signature(7))), "BYTES of a take"));
        var h = s.On(s.Client());
        var err = Refused(() => h.Bytes());
        Assert.Equal(500, err.Status);
        Assert.False(Quoted(err).Contains("BYTES") || Quoted(err).Contains(Signature(7)), Quoted(err));
    }

    private static void ReadCoded(LinkSite s)
    {
        var noise = new byte[100000];
        new Random(7).NextBytes(noise);
        var page = Encoding.ASCII.GetBytes(Convert.ToHexString(noise));
        var coded = new MemoryStream();
        using (var gzip = new GZipStream(coded, CompressionMode.Compress))
        {
            gzip.Write(page);
        }
        var headers = Map(("content-type", "text/plain"), ("content-encoding", "gzip"));
        var h = s.On(s.Client(Map(("idle", 2000))));
        foreach (var answer in new Answer[]
        {
            req => req.Reply(503, headers, coded.ToArray()),
            req => req.Reply(503, headers, page),
            req =>
            {
                req.Begin(503, Map(("content-type", "text/plain")));
                req.Send(page[..(1 << 16)]);
                req.Hold();
            },
        })
        {
            s.Plan().Far(0, answer);
            Assert.Equal(503, Refused(() => h.Bytes()).Status);
        }

        // What ends the reading of such a text ends the text alone.
        var late = s.On(s.Client(Map(("idle", 1000))));
        s.Plan().Far(1, req =>
        {
            req.Begin(403, Map(("content-type", "application/json")));
            req.Send(Encoding.ASCII.GetBytes("{\"error\":\"refused\""));
            req.Hold();
        });
        if (0 == s.Asks())
        {
            Assert.Equal(403, Refused(() => late.Bytes(), "binary_link_expired").Status);
        }
        else
        {
            Reads(late);
            Assert.Equal((2, 2), s.Counts());
        }
    }

    private static void SaveDigest(LinkSite s)
    {
        var file = Content();
        foreach (var stated in new[] { file, file[1..] })
        {
            LinkSite.On(s.Ref, Map(("digest", "link.digest")), by =>
            {
                by.States = Map(("digest", Sha("sha-256", stated)));
                by.Far(1, Cut);
                Holds(() => Save(by), by, stated == file);
                Assert.Equal(2, by.Took().Count);

                // A part that an earlier call kept counts as well.
                by.Plan().Far(0, Cut);
                var token = Refused(() => Save(by, Map(("attempts", 1)), Map(("keepPartial", true))), "binary_truncated").Resume;
                var h = by.Plan().On(by.Client());
                Holds(() => h.Save(by.At("own.bin"), Map(("resume", token))), by, stated == file);
            });
        }
        // What is no digest counts as none, though it is as long as one.
        foreach (var none in new[] { new string('z', 64), new string('_', 43) })
        {
            LinkSite.On(s.Ref, Map(("digest", "link.digest")), by =>
            {
                by.States = Map(("digest", none));
                Save(by);
            });
        }
    }

    private static void Holds(Action save, LinkSite s, bool fits)
    {
        if (!fits)
        {
            Refused(save, "binary_digest_mismatch");
            return;
        }
        save();
        Assert.Equal(Whole(), SumAt(s.At("own.bin")));
        File.Delete(s.At("own.bin"));
    }

    private static void ReadKeyed(LinkSite s)
    {
        var made = 0;
        s.Far(1, Say(403));
        Reads(s.On(s.Client(null, Map(("idempotency", Map(("active", true), ("header", "X-Once"),
            ("methods", new List<object?> { s.Ref.Point["method"] }), ("keygen", (Func<string>)(() => "key" + ++made))))))));
        Assert.Equal(new[] { "key1", "key2" }, s.Asked().Select(req => req.Headers.GetValueOrDefault("x-once")));
    }

    private static void ReadUnkeyed(LinkSite s)
    {
        s.Far(1, Say(403));
        Reads(s.On(s.Client()));
        Assert.Equal(s.Asked()[0].Names, s.Asked()[1].Names);

        var client = s.Client();
        var name = BinarySessions.KeyHeader(client.GetRootCtx());
        var twice = new[] { s.On(client), s.On(client) };
        s.Plan().Far(1, Say(403)).Far(3, Say(403));
        foreach (var h in twice)
        {
            h.Bytes(Map(("headers", Map((name, "mine")))));
        }
        var keys = s.Asked().Select(req => req.Headers.GetValueOrDefault(name.ToLowerInvariant())).ToList();
        Assert.Equal(4, keys.Count);
        Assert.Equal(("mine", "mine"), (keys[0], keys[2]));
        Assert.Equal(3, keys.Distinct().Count());
    }

    private static void ReadConditioned(LinkSite s)
    {
        var h = s.On(s.Client());
        foreach (var (name, header) in new[] { ("ifMatch", "if-match"), ("ifNoneMatch", "if-none-match") })
        {
            void Read() => h.Bytes(null, Map((name, "\"r1\"")));
            s.Plan();
            if (0 == s.Asks())
            {
                Refused(Read, "binary_link_refused");
                Assert.Equal((0, 0), s.Counts());
                continue;
            }
            Read();
            Assert.Equal("\"r1\"", s.Asked()[0].Headers[header]);
            Bare(s.Took()[0], "accept-encoding");
        }
    }

    private static void ReadMissing(LinkSite s)
    {
        foreach (var none in new[] { null, "" })
        {
            s.States = Map(("url", none));
            var h = s.Plan().On(s.Client());
            var err = Refused(() => h.Bytes(), "binary_link_missing");
            Assert.Contains(0 == s.Asks() ? "the record that the entity has from " : "the answer to ", err.Message);
            Assert.Equal((s.Asks(), 0), s.Counts());
        }
    }

    private static void ReadAnswered(LinkSite s)
    {
        var answers = false;
        var record = Merged(Map(("id", "p1")), Params(s.Ref.Point));
        TestRunner.Place(record, "link.href", s.Net.Far + "/files/other", true);
        var given = Recorded(s.Ref.Point, record, Map());
        var json = Member(given["body"], "json");
        var h = s.On(Hooked(s.Client(), (stage, ctx) =>
        {
            if (answers && "PreRequest" == stage)
            {
                ctx.Spec!.Url = s.Net.Api + "/";
                ctx.Result = new Result(Map());
                ctx.Response = new Response(Map(("status", 200), ("statusText", "OK"), ("headers", given["headers"]),
                    ("body", Text(json)), ("json", (Func<object?>)(() => json))));
                ctx.Out["request"] = ctx.Response;
            }
        }));
        h.Ent!.Data(Merged(h.Ent.Data(), Map(("link", Map(("href", s.Url), ("until", "2999-01-01T00:00:00Z"))))));
        answers = true;
        Reads(h);
        Assert.Equal(new[] { "/files/other" }, s.Took().Select(req => req.Url));
        Assert.Empty(s.Asked());
    }

    private static void ReadCounted(LinkSite s)
    {
        var seen = new List<Dictionary<string, object?>>();
        var h = s.On(s.Client(null, Map(("metrics", Map(("active", true),
            ("sink", (Action<Dictionary<string, object?>>)seen.Add))))));
        for (var i = 1; i < 3; i++)
        {
            h.Bytes();
            var went = Text(Map(("link", i)));
            Assert.Equal(went, Text(Member(seen[^1]["total"], "via")));
            Assert.Equal(new[] { went }, MapOf(seen[^1], "ops").Values.Select(one => Member(one, "via"))
                .Where(via => via != null).Select(Text));
        }
    }

    private static void ReadListed(LinkSite s)
    {
        var client = s.Client();
        var many = 1;
        var utility = client.GetRootCtx().Utility!;
        var transform = utility.TransformResponse;
        utility.TransformResponse = ctx =>
            ctx.Result!.Resdata = Enumerable.Repeat(transform(ctx), many).ToList();
        var h = s.On(client);
        Reads(h);
        many = 0;
        Refused(() => h.Bytes(), "binary_link_missing");
    }

    private static void ReadAsked(LinkSite s)
    {
        var h = s.On(s.Client());
        h.Ent!.Data(Merged(h.Ent.Data(), Map(("link", Map(("href", s.Net.Far + "/files/take?sig=" + Signature(9)),
            ("until", "2999-01-01T00:00:00Z"))))));
        Reads(h);
        Assert.True("load" == s.Ref.Kind || 1 == s.Asked().Count);
    }

    private static void ReadNamed(LinkSite s) => LinkSite.On(s.Ref, Map(("headers", Map(("X-Way", "link.method")))), by =>
    {
        by.States = Map(("method", "GET"));
        Reads(by.On(by.Client()));
        Assert.Equal("GET", by.Took()[0].Headers["x-way"]);
    });

    // .NET sends such a header with a length alone, which is then that of no bytes.
    private static void ReadStated(LinkSite s)
    {
        s.States = Map(("headers", Map(("Content-Language", "en"), ("content-md5", "1B2M2Y8AsgTpgAmY7PhCfg=="))));
        Reads(s.On(s.Client()));
        var req = s.Took()[0];
        Bare(req, "accept-encoding", "content-language", "content-length", "content-md5");
        Assert.Equal(("en", "0", "1B2M2Y8AsgTpgAmY7PhCfg=="),
            (req.Headers["content-language"], req.Headers["content-length"], req.Headers["content-md5"]));
    }

    private static void ReadWithin(LinkSite s)
    {
        using var within = new Activity("a take").AddBaggage("who", Canary).Start();
        Reads(s.On(s.Client()));
        Bare(s.Took()[0], "accept-encoding");
        Assert.Equal(s.Asks(), s.Asked().Count(req => req.Names.Contains("traceparent")));
    }

    private static void ReadFromHeader(LinkSite s) => LinkSite.On(s.Ref, Map(("url", "header:x-link")), by =>
    {
        by.Far(1, Say(403));
        Reads(by.On(by.Client()));
        Assert.Equal("1,2", by.Sigs());
    });

    private static void ReadRelative(LinkSite s)
    {
        s.States = Map(("url", "take?sig=#SIG"));
        s.Api(1, Say(307, ("location", "/moved/to/it"))).Api(3, s.Store);
        Reads(s.On(s.Client()));
        Assert.Equal("/moved/to/take?sig=" + Signature(1), s.Asked()[2].Url);
    }

    private static void ReadAtApi(LinkSite s)
    {
        s.States = Map(("url", s.Net.Api + "/files/take?sig=#SIG"), ("headers", Map(("X-Canary", "mine"), ("x-stage", "mine"))));
        Reads(s.On(s.Client(Map(("hosts", new List<object?> { "files.example.test" })), null, Map(("headers",
            Map(("X-Canary", Canary), ("Cookie", "sid=" + Canary), ("X-Stage", "client"), ("Accept", "audio/x-own")))))));
        var sent = s.Took()[0];
        Assert.Equal(("sid=" + Canary, "audio/x-own"), (sent.Headers["cookie"], sent.Headers["accept"]));
        foreach (var name in new[] { "x-canary", "x-stage" })
        {
            Assert.Equal("mine", sent.Headers[name]);
            Assert.Single(sent.Names, name);
        }
    }

    internal static bool Authed() => TestRunner.AtHome(MapOf(Config, "options"))?.GetValueOrDefault("auth") != null;

    private static void ReadCredential(LinkSite s)
    {
        if (!Authed())
        {
            throw new LeftOut("this SDK declares no credential");
        }
        var options = Merged(Map(("base", s.Net.Api), ("path", Map(("prefix", ""), ("suffix", "")))),
            TestRunner.Credential(CorpusWire.Key, CorpusWire.Secret));
        options["feature"] = Merged(Featured("retry") ? Map(("retry", Map(("active", false)))) : null,
            Map(("binary", Map(("active", true))), ("secrets", Map(("active", true), ("exchange", Map(("active", true),
                ("refresh", "cred-w8Vz4Cs6"), ("url", s.Net.Api + "/token"), ("statuses", new List<object?> { 401, 403 })))))));
        TestRunner.Place(options, "auth.active", true);
        var client = new ProjectNameSDK(TestRunner.Keyed(TestRunner.Filled(TestRunner.Translated(options))) ??
            throw new LeftOut(TestRunner.Unkeyed));
        var secrets = CorpusWire.Own.Cast<string>().ToList();
        string Theirs(string text) => new[] { secrets[2], secrets[0], secrets[1] }
            .Aggregate(text, (out_, secret) => out_.Replace(secret, "cred-x9Kd2Lm5"));
        // Where the client's own credential goes, a link's can as well.
        client.Direct(Map(("path", "/files/take")));
        var sent = s.Took()[0];
        var url = Theirs(sent.Url);
        var headers = sent.Headers.Where(one => Theirs(one.Value) != one.Value)
            .ToDictionary(one => one.Key, one => (object?)Theirs(one.Value));
        Assert.True(url != sent.Url || 0 < headers.Count, "no credential is sent");
        s.States = Map(("url", s.Net.Api + url), ("headers", headers));
        var h = s.Plan().Far(0, Say(401)).On(client);
        Refused(() => h.Bytes(), "binary_link_expired");
        Assert.Equal((2 * s.Asks(), 1 + s.Asks()), s.Counts());
        foreach (var req in s.Took())
        {
            Assert.Equal(url, req.Url);
            Assert.Equal(headers, headers.Keys.ToDictionary(name => name, name => (object?)req.Headers.GetValueOrDefault(name)));
            Assert.DoesNotContain(secrets, secret => Text(req.Headers).Contains(secret));
        }
    }

    private static void ReadAnew(LinkSite s)
    {
        var client = Wrapped(s.Client(null, Map(("timeout", Map(("active", true), ("ms", 600))))), (fetch, ctx, url, def) =>
        {
            var anew = Merged(def);
            anew.Remove("transfer");
            return fetch(ctx, url, anew);
        });
        foreach (var at in new[] { s.Net.Far, s.Net.Api })
        {
            s.States = Map(("url", at + "/files/take?sig=#SIG"));
            Reads(s.Plan().Far(0, After(1000, s.Store)).On(client));
        }
    }

    private static void ReadLate(LinkSite s)
    {
        Func<object?>? late = null;
        var h = s.On(Wrapped(s.Client(), (fetch, ctx, url, def) =>
        {
            if (!url.StartsWith(s.Net.Far, StringComparison.Ordinal))
            {
                return fetch(ctx, url, def);
            }
            late = () => fetch(ctx, url, def);
            throw new InvalidOperationException("given up");
        }));
        Refused(() => h.Bytes());
        SdkUtility.Release(late!());
        Bare(Assert.Single(s.Took()), "accept-encoding");
    }

    private static void GoesBeside(LinkSite s)
    {
        var own = s.Fact();
        s.Ref.Point["links"] = new List<object?> { Merged(own, Map(("slot", "another"), ("url", "id"))), own };
        var h = s.On(s.Client());
        if ("read" == s.Ref.Way)
        {
            Reads(h);
        }
        else
        {
            h.Put(Content());
        }
        Assert.Single(s.Took());
    }

    private static void ReadRouted(LinkSite s)
    {
        var bare = Merged(s.Ref.Point);
        bare.Remove("links");
        var op = MapOf(Member(Member(MapOf(Config, "entity"), s.Ref.Entity), "op"), s.Ref.Op);
        var back = LinkSupport.Put(op, "points", new List<object?> { bare, s.Ref.Point });
        try
        {
            Reads(s.On(s.Client()));
        }
        finally
        {
            back();
        }
    }

    private static void ReadAtOnce(LinkSite s)
    {
        var client = s.Client();
        var calls = Enumerable.Range(0, 8).Select(_ => s.On(client)).ToList()
            .Select(h => (Func<string>)(() => Sum(h.Bytes())));
        Assert.Equal(Enumerable.Repeat(Whole(), 8), AtOnce(calls));
        Assert.Equal(8, s.Took().Select(req => req.Url).Distinct().Count());
        s.Took().ForEach(req => Bare(req, "accept-encoding"));
    }

    private static void MockedCut(LinkSite s)
    {
        s.On(s.Offline(Map(("body", Map(("cut", Map(("after", 1000)))))))).Save(s.At("own.bin"));
        Assert.Equal(Whole(), SumAt(s.At("own.bin")));
    }

    private static DateTimeOffset TimeOf(object? text) =>
        DateTimeOffset.Parse((string)text!, CultureInfo.InvariantCulture);

    private static void MockedLink(LinkSite s)
    {
        var client = s.Offline();
        var h = s.On(client);
        Reads(h);
        var link = h.Link("read");
        var url = (string)link["url"]!;
        Assert.Contains(".invalid/", url);
        Assert.Equal("GET", link["method"]);
        Assert.True(DateTimeOffset.UtcNow < TimeOf(link["expires"]));
        Reads(new LinkSite.Moves(BinarySource.Link(client, url)));
        foreach (var other in new[] { url.Replace("/p1/", "/p2/"), url.Replace("expires=", "expires=9") })
        {
            Assert.Equal(403, Refused(() => BinarySource.Link(client, other).Bytes(), "binary_link_expired").Status);
        }
        Assert.Equal((0, 0), s.Counts());
    }

    private static void MockedPlain(LinkSite s)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var forms = new Dictionary<string, Func<object?, bool>>
        {
            ["link.expires_in"] = end => 0 < Count(end) && Count(end) <= 86400,
            ["link.until"] = end => now < TimeOf(end).ToUnixTimeSeconds(),
        };
        foreach (var field in ListOf(Member(Member(MapOf(Config, "entity"), s.Ref.Entity), "fields")))
        {
            if (Member(field, "type") is "`$INTEGER`" or "`$NUMBER`")
            {
                forms[(string)Member(field, "name")!] = end => now < Count(end) && Count(end) < now + 86400;
            }
        }
        foreach (var (at, fits) in forms)
        {
            LinkSite.On(s.Ref, Map(("url", "header:x-link"), ("expires", at)), by =>
            {
                var client = by.Offline();
                var end = at.Split('.').Aggregate((object?)LinkSite.Record(by.Ref, client).Data(), Member);
                Assert.True(fits(end), at + " is " + Text(end));
                Reads(by.On(client));
            });
        }
    }

    private static void SendEach(LinkSite s)
    {
        var client = s.Client();
        var h = s.On(client);
        var bodies = new List<object?>();
        Wrapped(client, (fetch, ctx, url, def) =>
        {
            bodies.Add(def.GetValueOrDefault("body"));
            return fetch(ctx, url, def);
        });
        var seen = new List<Dictionary<string, object?>>();
        foreach (var one in s.Sources(client, Content()))
        {
            s.Plan();
            Assert.Same(h.Ent, h.Put(one.Make(), null, Map(("progress", (Action<Dictionary<string, object?>>)seen.Add))));
            Assert.Equal((one.Name, one.Sized), (one.Name, seen[^1].GetValueOrDefault("total") != null));
            var req = s.Took()[0];
            Assert.Equal((one.Name, "PUT", one.Sized ? "70000" : null, Whole()),
                (one.Name, req.Method, req.Headers.GetValueOrDefault("content-length"), req.Sum));
            Bare(req, Sent);
            Assert.Equal((one.Name, Size, Etag, 200),
                (one.Name, Count(h.Info()!["size"]), h.Info()!["etag"], Count(h.Info()!["status"])));
            // What is in memory goes to the transport as it is.
            Assert.Equal((one.Name, one.InMemory), (one.Name, bodies[^1] is byte[]));
        }
        var texts = new List<(object, string)> { ("h\u00e9llo", "h\u00e9llo"), ("", "") };
        if (Has("stream"))
        {
            texts.Add((BinarySource.Stream(client, Stream.Null, 0), ""));
        }
        foreach (var (given, want) in texts)
        {
            s.Plan();
            h.Put(given);
            var req = Assert.Single(s.Took());
            Assert.Equal((Sum(Encoding.UTF8.GetBytes(want)), Encoding.UTF8.GetByteCount(want).ToString()),
                (req.Sum, req.Headers.GetValueOrDefault("content-length")));
        }
    }

    private static void SendLetGo(LinkSite s)
    {
        var client = s.Client();
        s.Far(1, Say(403));
        var h = s.On(client);
        var bodies = s.Bodies(client);
        if (0 == s.Asks())
        {
            Refused(() => h.Put(Content()), "binary_link_expired");
        }
        else
        {
            h.Put(Content());
        }
        Assert.Equal(Enumerable.Repeat(true, 1 + s.Asks()), bodies.Select(body => body.Closed));
    }

    private static void SendHuge(LinkSite s)
    {
        var client = s.Client();
        var h = s.On(client);
        var made = new List<(string, Func<object>)>();
        if (Has("fs"))
        {
            var path = s.Huge();
            made.Add(("a path", () => BinarySource.Path(client, path)));
        }
        if (Has("stream"))
        {
            made.Add(("a stream of its size", () => BinarySource.Stream(client, Pieces(LinkFar.Huge), LinkFar.Huge)));
            made.Add(("a stream", () => BinarySource.Stream(client, Pieces(LinkFar.Huge))));
        }
        foreach (var (name, make) in made)
        {
            var source = make();
            s.Plan();
            AssertLittle(HeldBy(() => h.Put(source)), name);
            Assert.Equal((name, AllHuge()), (name, s.Took()[0].Sum));
        }
    }

    // In a method of its own, whose frame holds the source no longer than it runs.
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static WeakReference Went(LinkSite.Moves h)
    {
        var source = BinarySource.Bytes(Content());
        h.Put(source);
        return new WeakReference(source);
    }

    private static void SendForgotten(LinkSite s)
    {
        var h = s.On(s.Client());
        var held = Went(h);
        Assert.True(Until(() =>
        {
            GC.Collect();
            return !held.IsAlive;
        }));
    }

    private static void SendNone(LinkSite s)
    {
        var client = s.Client();
        var h = s.On(client);
        foreach (var none in new object?[] { null, 7, Map() })
        {
            Refused(() => h.Put(none), "binary_source_refused");
        }
        Refused(() => h.Put(Content(), Map(("digest", "sha-256"))), "binary_link_refused");
        if (Has("stream"))
        {
            var spent = BinarySource.Stream(client, new MemoryStream(Content()));
            Assert.NotEmpty(spent.Open(client.GetRootCtx()).ToList());
            Refused(() => h.Put(spent), "binary_source_spent");
        }
        Assert.Equal((0, 0), s.Counts());
    }

    private static void SendAgain(LinkSite s)
    {
        var client = s.Client();
        foreach (var one in s.Sources(client, Content()))
        {
            var seen = new List<Dictionary<string, object?>>();
            var h = s.Plan().Far(1, Say(403)).On(client);
            void Put() => h.Put(one.Make(), null, Map(("progress", (Action<Dictionary<string, object?>>)seen.Add)));
            if (!one.Again || 0 == s.Asks())
            {
                Assert.Equal((one.Name, 403, 1), (one.Name, Refused(Put, "binary_link_expired").Status, s.Took().Count));
                continue;
            }
            Put();
            Assert.Equal((one.Name, "1,2"), (one.Name, s.Sigs()));
            Assert.Equal(new[] { Whole(), Whole() }, s.Took().Select(req => req.Sum));
            Assert.Equal((one.Name, 2, Size, "write"),
                (one.Name, Count(seen[^1]["attempt"]), Count(seen[^1]["count"]), seen[^1]["direction"]));
        }
    }

    private static void SendFailing(LinkSite s)
    {
        var client = s.Client();
        var h = s.On(client);
        var lost = new IOException("take-x9Kd2Lm5");
        foreach (var (why, size, pieces) in new (string, long?, object[])[]
        {
            ("failed while it was sent", null, new object[] { Content(), Content(), lost }),
            ("gave 70000 of the 70009", Size + 9, new object[] { Content() }),
            ("gave more than the 70000", Size, new object[] { Content(), "more" }),
            ("gave more than the 0", 0, new object[] { "more" }),
            ("failed while it was sent", 0, new object[] { lost }),
        })
        {
            s.Plan();
            var err = Refused(() => h.Put(BinarySource.Stream(client, new Let(pieces), size)), "binary_source_refused");
            Assert.Contains(why, err.Message);
            Assert.Equal((why, -1), (why, err.Status));
            Assert.DoesNotContain(lost.Message, Quoted(err));
            // A request that the far end took for a whole one would store a cut file.
            Until(() => s.Took().All(req => 0 <= req.Size));
            Assert.DoesNotContain(s.Took(), req => req.Whole || "0" == req.Headers.GetValueOrDefault("content-length"));
        }
    }

    private static void SendReleased(LinkSite s)
    {
        var piece = new byte[1 << 20];
        var ends = new List<(string, Action)>
        {
            ("binary_link_refused", () => s.States = Map(("method", "GET"))),
            ("", () => s.Far(0, Lose)),
            ("request_aborted", () => s.Far(0, Bite(s.Signalled(Wait)))),
        };
        if (0 < s.Asks())
        {
            ends.Add(("request_status", () => s.Api(0, Say(500))));
        }
        foreach (var (code, end) in ends)
        {
            s.States = Map();
            s.Plan();
            end();
            var client = s.Client();
            var h = s.On(client);
            var stream = new Let(Enumerable.Repeat<object>(piece, 64).ToArray());
            var err = Refused(() => h.Put(BinarySource.Stream(client, stream), null, s.Ctrl()));
            Assert.True("" == code || code == err.Code, err.Message);
            Assert.True(Until(() => stream.Closed), code);
        }
    }

    private static void SendBare(LinkSite s)
    {
        var h = s.On(s.Client());
        h.Put(new Let(Content()), null, s.Ctrl());
        var req = s.Took()[0];
        Assert.Equal(("70000", Whole()), (req.Headers.GetValueOrDefault("content-length"), req.Sum));
        var small = s.On(s.Client(null, null, Map(("limit", Map(("buffer", Size - 1))))));
        var large = new Let(Content());
        s.Plan();
        Refused(() => small.Put(large), "binary_too_large");
        Assert.Equal((0, 0), s.Counts());
        Assert.True(large.Closed);
        Let? half = null;
        half = new Let("take", (Func<object>)(() =>
        {
            s.GiveUp();
            Until(() => half!.Closed);
            return "take";
        }));
        s.Plan();
        Refused(() => h.Put(half, null, s.Ctrl()), "request_aborted");
        Assert.Equal((0, 0), s.Counts());
        Assert.True(Until(() => half.Closed));
    }

    private static void SendUnanswered(LinkSite s)
    {
        var client = s.Client(Map(("connect", 500), ("idle", 500)));
        foreach (var one in s.Sources(client, Content()))
        {
            foreach (var answer in new[] { Wait, Lose })
            {
                var h = s.On(client);
                s.Plan().Far(0, Read(answer));
                var err = Refused(() => h.Put(one.Make()));
                Assert.True(answer == Lose || "timeout" == err.Code, err.Message);
                Assert.Equal((one.Name, -1, 1), (one.Name, err.Status, s.Took().Count));
            }
        }
    }

    private static void SendAtApi(LinkSite s)
    {
        s.States = Map(("url", s.Net.Api + "/files/take?sig=#SIG"));
        s.On(s.Client()).Put(Content());
        var sent = s.Took()[0];
        Assert.Equal((Whole(), "sid=" + Canary, null),
            (sent.Sum, sent.Headers.GetValueOrDefault("cookie"), sent.Headers.GetValueOrDefault("accept")));
    }

    private static void SendRetried(LinkSite s)
    {
        var client = s.Client(null, Map(("retry", Map(("active", true), ("delay", Map(("min", 1), ("max", 2)))))));
        foreach (var method in new[] { "PUT", "POST", "PATCH" })
        {
            s.States = Map(("method", method));
            foreach (var one in s.Sources(client, Content()))
            {
                var h = s.Plan().On(client);
                s.Plan().Far(1, Say(503));
                var twice = "PUT" == method && one.Again;
                if (twice)
                {
                    h.Put(one.Make());
                }
                else
                {
                    Refused(() => h.Put(one.Make()));
                }
                Assert.Equal(Enumerable.Repeat(method + " " + one.Name + " " + Whole(), twice ? 2 : 1),
                    s.Took().Select(req => method + " " + one.Name + " " + req.Sum));
            }
        }
    }

    private static void SendRedirected(LinkSite s)
    {
        var client = s.Client();
        foreach (var (status, to, method, followed) in new[]
        {
            (307, "/files/next", "PUT", true), (308, "/files/next", "POST", true),
            (302, "/files/next", "POST", false), (301, "/files/next", "POST", false),
            (307, s.Net.Api + "/files/back", "PUT", false),
        })
        {
            s.States = Map(("method", method));
            var h = s.Plan().On(client);
            s.Plan().Far(1, Say(status, ("location", to)));
            if (!followed)
            {
                Refused(() => h.Put(Content()), "binary_redirect_refused");
                Assert.Single(s.Took());
                continue;
            }
            h.Put(Content());
            Assert.Equal(Enumerable.Repeat(method + " " + Whole(), 2), s.Took().Select(req => req.Method + " " + req.Sum));
            Bare(s.Took()[1], Sent);
        }
    }

    // The name, the content and the type of each part of a form.
    private static List<(string Name, string Content, string Type)> FormOf(Req req)
    {
        var mark = "--" + req.Headers["content-type"].Split("boundary=")[1].Trim('"');
        return req.Text.Split(mark)[1..^1].Select(part =>
        {
            var at = part.IndexOf("\r\n\r\n", StringComparison.Ordinal);
            var media = part[..at].Split("Content-Type: ");
            return (part.Split(" name=\"")[1].Split('"')[0], part[(at + 4)..^2], media.Length < 2 ? "" : media[1]);
        }).ToList();
    }

    private static void SendForm(LinkSite s)
    {
        var client = s.Client();
        s.States = Map(("fields", Map(("key", "take/1"), ("none", null), ("policy", "cG9saWN5"), ("size", 7))));
        foreach (var one in s.Sources(client, Content()))
        {
            var seen = new List<Dictionary<string, object?>>();
            var h = s.Plan().On(client);
            h.Put(one.Make(), null, Map(("progress", (Action<Dictionary<string, object?>>)seen.Add)));
            var req = s.Took()[0];
            Bare(req, Sent);
            Assert.Equal((one.Name, "POST", one.Sized ? req.Size.ToString() : null),
                (one.Name, req.Method, req.Headers.GetValueOrDefault("content-length")));
            var form = FormOf(req);
            Assert.Equal(new[] { "key=take/1", "policy=cG9saWN5", "size=7" },
                form.Take(3).Select(part => part.Name + "=" + part.Content));
            Assert.Equal((one.Name, "file", Whole()),
                (one.Name, form[3].Name, Sum(Encoding.Latin1.GetBytes(form[3].Content))));
            Assert.Equal((one.Name, Size, Size), (one.Name, Count(seen[^1]["count"]), Count(h.Info()!["size"])));
        }
        LinkSite.On(s.Ref, Map(("fields", "link.fields"), ("media", "audio/x-slot")), by =>
        {
            by.States = Map(("fields", Map(("key", "take/1"))));
            var typed = by.Client();
            var h = by.On(typed);
            h.Put(Content());
            h.Put(BinarySource.Bytes(Content(), null, "audio/x-take"));
            Assert.Equal(new[] { "audio/x-slot", "audio/x-take" }, by.Took().Select(req => FormOf(req)[1].Type.Trim()));
            typed.GetRootCtx().Utility!.Codec = new();
            Refused(() => h.Put(Content()), "body_codec_missing");
            Assert.Equal(2, by.Took().Count);

            // Fields of which none has a value make no form.
            by.States = Map(("fields", Map(("none", null))));
            by.Plan().On(by.Client()).Put(Content());
            Assert.Equal(("PUT", Whole()), (by.Took()[0].Method, by.Took()[0].Sum));
        });
    }

    private static void SendGivenUp(LinkSite s)
    {
        var client = s.Client();
        var h = s.On(client);
        s.Plan().Far(0, s.Signalled(Wait));
        Refused(() => h.Put(Content(), null, s.Ctrl()), "request_aborted");
        Assert.Equal((s.Asks(), 1), s.Counts());
        Assert.True(s.Net.LetGo(1), "its connection is held");
        s.Plan().GiveUp();
        Refused(() => h.Put(Content(), null, s.Ctrl()), "request_aborted");
        Assert.Equal((0, 0), s.Counts());
        if (Has("stream"))
        {
            // A source that fails because it is given up on is no failure of its own. A request
            // given up on can be counted late, with the next one.
            var sent = 0;
            foreach (var last in new object[] { "take", new IOException("take") })
            {
                s.Plan();
                var stream = new Let("take", (Func<object>)(() =>
                {
                    s.GiveUp();
                    return last;
                }), "take");
                Refused(() => h.Put(BinarySource.Stream(client, stream), null, s.Ctrl()), "request_aborted");
                sent += s.Counts().Item2;
            }
            Assert.True(sent < 3, "one of them was sent again");
        }
        var late = s.Client();
        var by = s.Plan().On(late);
        GivenUpAsItAnswers(s, late);
        Refused(() => by.Put(Content(), null, s.Ctrl()), "request_aborted");
        // A request of the streams above can be this late.
        Assert.Single(s.Took(), (req) => Whole() == req.Sum);
    }

    private static void SendEnd(LinkSite s)
    {
        var stages = new List<string>();
        var client = Hooked(s.Client(), (stage, _) =>
        {
            if (stage is "PrePoint" or "PreDone")
            {
                stages.Add(stage + " " + s.Took().Count);
            }
        });
        var h = s.On(client);
        stages.Clear();
        Assert.Same(h.Ent, h.Put(Content(), null, Map(("headers", Map(("x-call", "c1"))))));
        Assert.Equal(new[] { "PrePoint 0", "PreDone 1", "PrePoint 1", "PreDone 1" }, stages);
        Assert.Equal("c1", s.Asked()[s.Asks()].Headers.GetValueOrDefault("x-call"));

        // Given up on as it is asked for, the file is there and the call is not done.
        var late = s.On(client);
        s.Plan().Api(1 + s.Asks(), s.Signalled(Wait));
        Refused(() => late.Put(Content(), null, s.Ctrl()), "request_aborted");
        Assert.Single(s.Took());
    }

    private static void MockedPut(LinkSite s)
    {
        var client = s.Offline();
        var h = s.On(client);
        h.Put("another take");
        Assert.Equal(12, Count(s.Slot(client)["size"]));
        var by = new LinkSite.Moves(BinarySource.Link(client, h.Link("write")["url"]));
        Assert.Same(by.Handle, by.Put("one more"));
        Assert.Equal(8, Count(s.Slot(client)["size"]));
        Refused(() => by.Bytes(), "binary_link_expired");
    }

    private static void MockedForm(LinkSite s)
    {
        var client = s.Offline();
        var h = s.On(client);
        var link = h.Link("write");
        Assert.Equal("POST", link["method"]);
        Assert.NotNull(Member(link["fields"], "key"));
        h.Put(BinarySource.Bytes("another take", null, "audio/x-take"));
        Assert.Equal((12, "audio/x-take"), (Count(s.Slot(client)["size"]), s.Slot(client)["type"]));
        var by = new LinkSite.Moves(BinarySource.Link(client, link["url"],
            Map(("headers", Map(("content-type", "multipart/form-data; boundary=x"))))));
        Assert.Equal(400, Refused(() => by.Put("--x--")).Status);
    }

    // Each slot by the links that the model itself states.
    private static void ByTheModel(LinkSite s)
    {
        var h = s.On(s.Client());
        if ("read" == s.Ref.Way)
        {
            Reads(h);
        }
        else
        {
            h.Put(Content());
            Assert.Contains(Encoding.Latin1.GetString(Content()), s.Took()[0].Text);
        }
        Assert.Equal((s.Asks() + (s.Ref.Complete == null ? 0 : 1), 1), s.Counts());
        var stated = new[] { Member(s.Fact(), "headers"), Member(Member(s.Fact(), "send"), "headers") }
            .OfType<Dictionary<string, object?>>().SelectMany(one => one.Keys).Select(name => name.ToLowerInvariant());
        Bare(s.Took()[0], ("read" == s.Ref.Way ? new[] { "accept-encoding" } : Sent).Concat(stated).ToArray());
    }

    // The slot's handle as its model would make it with such a session, or a limit of its own.
    internal static LinkSite.Moves Made(ProjectNameEntityBase ent, LinkSite s, object? session, object? direct) =>
        new(ent, LinkSupport.Handle(ent, s.Ref, new[] { "write" }, session, direct));

    private static void OwnType(LinkSite s)
    {
        var media = EntityPoints(s.Ref.Entity, LinkSupport.DirectOps(s.Ref)[0])
            .Where(point => s.Ref.Slot == (ActionOf(point) ?? "")).Select(point => MapOf(point, "body").GetValueOrDefault("media") as string)
            .FirstOrDefault() ?? "*";
        Made(s.On(s.Client()).Ent!, s, null, 1).Put(Content());
        Assert.Equal(media.Contains('*') ? "audio/other" : media, s.Took()[0].Headers["content-type"]);
    }

    // The operation that a write goes by: the slot's own up to its limit, where it has one.
    private static void ByLimit(LinkSite s)
    {
        var client = s.Client();
        var whole = Encoding.Latin1.GetString(Content());
        foreach (var most in new object[] { "any", Size, Size - 1 })
        {
            foreach (var one in s.Sources(client, Content()))
            {
                var by = Made(s.On(client).Ent!, s, "tus", most);
                s.Plan();
                by.Put(one.Make(), Map(("size", Size)));
                Assert.True(!most.Equals(Size - 1) == s.Asked()[0].Text.Contains(whole), one.Name + " of at most " + most);
            }
        }
    }

    private static void OwnEachWay(LinkSite s)
    {
        var by = s.Own(s.Client(), ("headers", Map(("X-Ref", "r1"))));
        Assert.Null(by.Info());
        Assert.Null(by.Token());
        var got = ByEach(by, s);
        Assert.Equal(Enumerable.Repeat(Whole(), s.Took().Count), got);
        s.Took().ForEach(req => Bare(req, "accept-encoding", "x-ref"));
        var shown = by.Handle + Text(by.Handle);
        Assert.False(shown.Contains(CorpusWire.Stem) || shown.Contains("127.0.0.1"), shown);
        Assert.Equal((Size, "take.bin"), (Count(by.Info()!["size"]), by.Info()!["name"]));
    }

    private static void OwnSent(LinkSite s)
    {
        var client = s.Client();
        foreach (var one in s.Sources(client, Content()))
        {
            s.Plan();
            var by = s.Own(client, ("method", "post"), ("type", "audio/wav"));
            Assert.Same(by.Handle, by.Put(one.Make()));
            var req = s.Took()[0];
            Assert.Equal((one.Name, "POST", one.Sized ? "70000" : null, Whole(), "typed bytes" == one.Name ? "audio/x-take" : "audio/wav"),
                (one.Name, req.Method, req.Headers.GetValueOrDefault("content-length"), req.Sum, req.Headers["content-type"]));
            Bare(req, Sent);
            Assert.Equal((one.Name, Size, Etag), (one.Name, Count(by.Info()!["size"]), by.Info()!["etag"]));
        }
    }

    private static void OwnEmpty(LinkSite s)
    {
        var by = s.Own(s.Client(), ("type", ""), ("method", ""));
        Reads(by);
        by.Put(Content());
        Assert.Equal(("PUT", "application/octet-stream"), (s.Took()[1].Method, s.Took()[1].Headers["content-type"]));
    }

    private static void OwnEnd(LinkSite s)
    {
        var forms = new (Func<DateTimeOffset, object> Form, int Far)[]
        {
            (at => at, 3600),
            (at => at.ToOffset(TimeSpan.FromHours(9)), 3600),
            (at => at.UtcDateTime, 3600),
            (at => at.LocalDateTime, 3600),
            // One of no kind is a text without an offset.
            (at => DateTime.SpecifyKind(at.UtcDateTime, DateTimeKind.Unspecified), 3600),
            (at => at.ToUnixTimeSeconds(), 3600),
            (at => (double)at.ToUnixTimeSeconds(), 3600),
            (at => at.ToUnixTimeMilliseconds(), 3600),
            (at => at.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture), 3600),
            // A date alone says no more than its day.
            (at => at.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), 200000),
        };
        var now = DateTimeOffset.UtcNow;
        foreach (var (form, far) in forms)
        {
            Reads(s.Own(s.Client(), ("expires", form(now.AddSeconds(far)))));
            var past = s.Own(s.Client(), ("expires", form(now.AddSeconds(-far))));
            Refused(() => past.Bytes(), "binary_link_expired");
        }
        Reads(s.Own(s.Client(), ("expires", 3600)));
        Assert.Equal(1 + forms.Length, s.Took().Count);
    }

    private static void OwnText(LinkSite s)
    {
        var client = s.Client();
        foreach (var (given, sent) in new[]
        {
            ("/a b/\u00e9\\take?sig='\"\u00e9#top", "/a%20b/%C3%A9/take?sig=%27%22%C3%A9"),
            ("/%7Ea/%4z%z4%|(!)?a=%zz~", "/%7Ea/%4z%z4%|(!)?a=%zz~"),
            ("/a/./b/../%2E%2e/c/..?x=/../y \n", "/?x=/../y"),
            ("?sig=1", "/?sig=1"),
        })
        {
            s.Plan();
            Reads(new LinkSite.Moves(BinarySource.Link(client, " " + s.Net.Far + given)));
            Assert.Equal((given, sent), (given, s.Took()[0].Url));
        }
        // What names the same origin otherwise is the same URL.
        var mocked = s.Offline();
        foreach (var (given, read) in new[]
        {
            ("HTTPS://Files.example.test:443/take", "https://files.example.test/take"),
            ("https://files.example.test?sig=1", "https://files.example.test/?sig=1"),
        })
        {
            BinarySource.Link(mocked, given).Put("take");
            Assert.Equal((given, "take"), (given, Encoding.UTF8.GetString(BinarySource.Link(mocked, read).Bytes())));
        }
        Assert.Equal(404, Refused(() => BinarySource.Link(mocked, "https://files.example.test:80/?sig=1").Bytes()).Status);
    }

    private static void OwnRefused(LinkSite s)
    {
        s.Far(0, Says(403, Map(("content-type", "text/plain")), "gone: " + s.Url));
        var client = s.Client();
        var err = Refused(() => s.Own(client).Bytes(), "binary_link_expired");
        Assert.Single(s.Took());
        Assert.Contains("gone: ", err.Message);
        Assert.DoesNotContain(CorpusWire.Stem, Quoted(err) + string.Join("\n", client.Features.Select(Text)));
    }

    private static void OwnSaveOn(LinkSite s)
    {
        s.Far(1, Cut);
        s.Own(s.Client()).Save(s.At("own.bin"));
        Assert.Equal(Whole(), SumAt(s.At("own.bin")));
        Assert.Equal(s.Took()[0].Url, s.Took()[1].Url);
        GoesOn(s.Took()[1]);
    }

    private static void OwnUnread(LinkSite s)
    {
        var client = s.Client();
        foreach (var at in new[] { "//a..b.example", "//b%C3%BCcher.example", "/files.example.test", "//files.example.test:65536" })
        {
            foreach (var way in new[] { "read", "write" })
            {
                var err = Refused(() =>
                {
                    var by = new LinkSite.Moves(BinarySource.Link(client, "https:" + at + "/take?sig=" + Signature(1)));
                    _ = "read" == way ? by.Bytes() : by.Put("take");
                }, "binary_link_refused");
                Assert.Contains("it is not a URL", err.Message);
                Assert.False(Quoted(err).Contains(at) || Quoted(err).Contains(CorpusWire.Stem), Quoted(err));
            }
        }
    }

    private static void OwnAllowed(LinkSite s)
    {
        foreach (var allow in new[] { Map(("op", new List<object?> { "load" })), Map(("method", new List<object?> { "PUT" })) })
        {
            var client = s.Client(null, null, Map(("allow", allow)));
            var raw = (Exception)client.Direct(Map(("path", "/thing")))["err"]!;
            var err = Refused(() => s.Own(client).Bytes(), (raw as ProjectNameError)?.Code ?? "direct_allow");
            // A method that it does not allow is refused before Direct() has a call to name.
            Assert.EndsWith(raw.Message, err.Message);
        }
        Assert.Equal((0, 0), s.Counts());
    }

    // One that shows nothing that is to be masked: a cause is printed with its error.
    private static void OwnThrown(LinkSite s)
    {
        foreach (var shows in new[] { false, true })
        {
            var mine = new InvalidOperationException(shows ? "lost " + s.Url : "lost");
            var client = s.Client(null, null, Map(("utility", Map(("fetcher", (FetcherFunc)((_, _, _) => throw mine))))));
            var calls = new List<Action> { () => s.Own(client).Bytes(), () => s.Own(client).Put(Content()) };
            foreach (var (dialect, _) in LinkSupport.SessionPlugin.Where(one => Has(one.Value)))
            {
                calls.Add(() => BinarySource.Abort(client, Map(("binary$", "session"), ("entity", "link"), ("slot", ""),
                    ("match", Map()), ("dialect", dialect), ("url", s.Url), ("size", Size), ("offset", 0))));
            }
            foreach (var call in calls)
            {
                var err = Refused(call);
                Assert.Same(shows ? null : mine, err.InnerException);
                Assert.DoesNotContain(CorpusWire.Stem, Quoted(err));
            }
        }
    }

    private static void OwnProvided(LinkSite s)
    {
        if (!Authed())
        {
            throw new LeftOut("this SDK declares no credential");
        }
        var values = Map(("APIKEY", CorpusWire.Key));
        foreach (var id in TestRunner.Sets().SelectMany(TestRunner.SetIds))
        {
            values[id.Replace('.', '_').ToUpperInvariant()] = CorpusWire.Key;
        }
        var client = s.Client(null, Map(("secrets", Map(("active", true), ("providers", new List<object?>
        {
            Map(("kind", "memory"), ("name", "case"), ("values", values)),
        })))), Map(("auth", Map(("active", true)))));
        client.Direct(Map(("path", "/files/take")));
        Reads(new LinkSite.Moves(BinarySource.Link(client, s.Net.Api + "/files/take")));
        // A signature is of its one request.
        var signer = (Member(Member(Member(Member(Config, "schemes"), "0"), "hmac"), "header") as string ?? "").ToLowerInvariant();
        var sent = s.Took().Select(req =>
        {
            var headers = new SortedDictionary<string, string>(req.Headers, StringComparer.Ordinal);
            var signed = headers.Remove(signer);
            headers.Remove("accept");
            headers.Remove("accept-encoding");
            return req.Url + signed + Text(headers);
        }).ToList();
        Assert.Equal(sent[0], sent[1]);
    }

    private static void OwnMocked(LinkSite s)
    {
        var client = s.Offline();
        var url = "https://files.example.test/take?sig=" + Signature(1);
        Assert.Equal(404, Refused(() => BinarySource.Link(client, url).Bytes()).Status);
        BinarySource.Link(client, url).Put(Content());
        Reads(new LinkSite.Moves(BinarySource.Link(client, url)));
        Assert.Equal((0, 0), s.Counts());
        Assert.DoesNotContain(url, Text(Mock(client).Slots()));
    }

    private static void OwnToken(LinkSite s)
    {
        var client = s.Client(Map(("attempts", 1)));
        s.Far(0, Cut);
        var by = s.Own(client);
        var err = Refused(() => by.Save(s.At("own.bin"), Map(("keepPartial", true))), "binary_truncated");
        var token = SdkUtility.ReadJson(Text(by.Token()));
        Assert.Equal(s.Url, Member(token, "url"));
        // A token is kept for later, so its URL is a secret from then on.
        Assert.DoesNotContain(CorpusWire.Stem, Quoted(err) + client.GetUtility().Clean(client.GetRootCtx(), s.Url));
        s.Plan();
        var other = s.Client();
        Refused(() => BinarySource.Link(other, s.Url.Replace("take", "other")).Save(s.At("own.bin"), Map(("resume", token))),
            "binary_resume_invalid");
        BinarySource.Link(other, s.Url.Replace(Signature(1), Signature(2))).Save(s.At("own.bin"), Map(("resume", token)));
        WentOn(s);
    }

    // Its URL is masked there, and only the client that made it has masked it before.
    private static void OwnErrorToken(LinkSite s)
    {
        s.Far(0, Cut);
        var by = s.Own(s.Client(Map(("attempts", 1))));
        var err = Refused(() => by.Save(s.At("own.bin"), Map(("keepPartial", true))), "binary_truncated");
        var token = SdkUtility.ReadJson(Text(err.Resume));
        var url = (string)Member(token, "url")!;
        Assert.DoesNotContain(CorpusWire.Stem, url);
        s.Plan();
        s.Own(s.Client()).Save(s.At("own.bin"), Map(("resume", token)));
        WentOn(s);
    }

    // The methods of a slot that a link moves, where this SDK cannot use one: with the
    // feature off, and with it on, without its plugin.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ALinkThatThisSdkCannotUse(bool active)
    {
        if (active && Has("indirect"))
        {
            return;
        }
        const string url = "http://localhost:1/files/take";
        var answer = Map(("id", "p1"), ("url", url));
        var client = new ProjectNameSDK(TestRunner.AtPath(Map(("base", "http://api.test"), ("auth", Map(("active", false))),
            ("path", Map(("prefix", ""), ("suffix", ""))), ("system", Map(("fetch",
                (Func<string, Dictionary<string, object?>, object?>)((_, _) => Map(("status", 200), ("statusText", "OK"),
                    ("headers", Map(("content-type", "application/json"))), ("body", Text(answer)),
                    ("json", (Func<object?>)(() => Merged(answer)))))))),
            ("feature", Map(("binary", Map(("active", active))))))));
        var moves = new List<Action> { () => BinarySource.Link(client, url) };
        foreach (var ref_ in LinkSupport.LinkSlots())
        {
            var h = LinkSite.MovesOf(ref_, client);
            moves.Add(() => h.Link(ref_.Way));
            if (0 < LinkSupport.DirectOps(ref_).Count)
            {
                continue;
            }
            if ("write" == ref_.Way)
            {
                moves.Add(() => h.Put(Content()));
                continue;
            }
            moves.AddRange(new Action[]
            {
                () => h.Bytes(), () => h.Stream(), () => h.Open(), () => h.Pipe(new MemoryStream()),
                () => h.Save(Path.Combine(Path.GetTempPath(), "x")), () => h.SaveInto(Path.GetTempPath()),
            });
            // The operation that hands the link out is one as any other.
            Assert.Contains(url, Text(LinkSite.Record(ref_, client).Data()));
        }
        foreach (var move in moves)
        {
            Assert.Contains("indirect plugin", Refused(move, "binary_feature_inactive").Message);
        }
    }
}
