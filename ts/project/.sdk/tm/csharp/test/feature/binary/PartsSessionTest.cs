// A file that an entity sends in numbered parts, beyond its shared cases: what data cannot
// say. Streams and files on a disk, real sockets, a call that is given up on, threads,
// memory, and what a program runs by hand in test mode.

using System.Collections;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk.Feature;

using static ProjectNameSdk.Test.BinaryTest;
using static ProjectNameSdk.Test.CorpusCase;
using static ProjectNameSdk.Test.CorpusSupport;
using static ProjectNameSdk.Test.FarSite;
using static ProjectNameSdk.Test.PartsFar;

namespace ProjectNameSdk.Test;

public class PartsSessionTest
{
    private const string None = "this SDK declares no upload in parts";

    internal const int Size = 2600;
    private const int Part = 1000;
    private static readonly Dictionary<string, object?> Once = Map(("session", Map(("attempts", 1))));
    // The size of the parts alone is the case's, so the one that the record states is its own.
    private static readonly Dictionary<string, object?> SizeIn = Map(("size", Map(("part", Part), ("total", "bytes"))));

    private readonly ITestOutputHelper _out;

    public PartsSessionTest(ITestOutputHelper output) => _out = output;

    // A case, what it states of its upload beside the file, and what an upload needs for it.
    private sealed record Kase(string Name, Action<PartsSite> Run, Dictionary<string, object?>? States, params string[] Needs)
    {
        internal Kase(string name, Action<PartsSite> run, params string[] needs) : this(name, run, null, needs)
        {
        }
    }

    private static readonly Kase[] Cases =
    {
        new("each thing that holds a file goes as it is, in requests that state their length", SendEach),
        new("a stream of no size goes by the one that the upload's record states", SendUnsized, SizeIn, "stream"),
        new("a file of 64 MB goes in the memory of its parts, and in less where that holds none", SendHuge,
            Map(("file", Map(("size", LinkFar.Huge), ("part", 4 << 20)))), "formless"),
        new("a part that memory holds is read once, and a larger one each time it goes", ReadOnce),
        new("a stream goes where its whole alone is over limit.buffer, and where its one part is not", SendWithin, "stream"),
        new("each part in a form has the name of the file and its type", SendNamed, "form"),
        new("a part goes again, alone, where its answer is lost, late or cut, as does a completion", SendBroken),
        new("a stream is read once, and a part of it that failed goes again", SendStream, "stream"),
        new("of a stream, the last part alone goes again once the API has lost it", SendLast, "stream", "held"),
        new("a stream whose parts are all there is asked for its size alone, also where the completion failed", SendUnread,
            "stream", "complete"),
        new("a part that the API's list gives without what is null is not missing", ListNulls, "held", "list"),
        new("a stream is let go at each end of its upload, and where that is complete before", SendLetGo, "stream"),
        new("a source that breaks ends the upload by its own error, and another goes on from there", SendFailing, "stream"),
        new("progress names the part under way and counts whole parts, and a token fits it", Progress),
        new("a token names its upload, also where no operation takes the key", Named),
        new("a token goes on in each form that a program's store gives it back in", Stored),
        new("a token with something else in the place of a member is refused as a token", Spoilt),
        new("a call that fails leaves the upload as it was", Failed),
        new("an upload that another entity loads goes on with what the path of that load has", Loaded, "loads"),
        new("a size that the upload's record alone states is loaded once, before a part goes", LoadSize, SizeIn, "stream", "loads"),
        new("a link is asked for with each part, whatever the upload's own record holds", AskEach, "link", "reads", "loads"),
        new("a call given up on ends with the request under way, and leaves a token to go on by", SendGivenUp),
        new("the retry feature sends a part again by itself, which the upload does not count", Retried, "retry"),
        new("explain has what ended an upload", Explained),
        new("what an upload leaves on its client and its calls does not grow with its parts", Leaves,
            Map(("file", Map(("size", Size), ("part", 100))))),
        new("a plugin that an upload needs is named before any request, and no other is needed", Needs),
        new("a hash that the completion alone states needs its plugin before anything is loaded", NeedsFirst,
            Map(("size", Map(("part", "limits.part"))),
                ("session", Map(("complete", Map(("fields", Map(("x-sum", "{sha256}")))))))), "digest", "complete", "loads"),
        new("uploads of one client, each begun in the midst of another or all at once, do not mix", Nested),
        new("in test mode a stream goes in parts to the slot that its upload is for, beside another", Mocked, "stream"),
        new("in test mode a call of the same operations by hand is answered as any, and changes no upload", MockedByHand),
        new("in test mode an upload that is given up as the bytes of a part come is no file", MockedGivenUp, "abort"),
        new("in test mode a part that the mock has lost goes again, and no other", MockedLost, "held"),
        new("in test mode an upload is its entity's, and another's with its key changes nothing of it", MockedApart),
    };

    private static bool Fits(Dictionary<string, object?> kind, string need) => need switch
    {
        "form" or "link" => need.Equals(kind["bytes"]),
        "formless" => !"form".Equals(kind["bytes"]),
        _ => kind.GetValueOrDefault(need) is true || Has(need) || Featured(need),
    };

    // Every case on each upload, or the one of a plugin that the upload lacks here.
    private static IEnumerable<(string, Action)> UploadCases() => PartsSite.Uploads().SelectMany(entity =>
        (0 == PartsSite.Lacks(entity).Count
            ? Cases.Where(one => one.Needs.All(need => Fits(PartsUploads.KindOf(entity), need)))
            : new[] { new Kase("an upload is refused for the plugin that this SDK lacks", Lacking) })
        .Select(one => (entity + ": " + one.Name, (Action)(() => PartsSite.On(entity,
            Merged(Map(("file", Map(("size", Size), ("part", Part)))), one.States), one.Run)))));

    [Fact]
    public void AFileGoesInParts() =>
        RunBlock("uploads in parts", 0 == PartsSite.Uploads().Count ? None : null, UploadCases, _out);

    private static string Digest(byte[] data) => Convert.ToBase64String(SHA256.HashData(data));

    private static byte[] Backwards() => Tape().Reverse().ToArray();

    private static object Streamed(ProjectNameSDK client, byte[] file) =>
        BinarySource.Stream(client, new MemoryStream(file), file.Length);

    // Sends a file whose requests are to be these, after which the API has it whole.
    private static void Sends(PartsSite s, PartsSite.Up up, object? source, IEnumerable<string> want,
        Dictionary<string, object?>? ctrl = null, Dictionary<string, object?>? opts = null)
    {
        up.Send(source, ctrl, opts);
        Assert.Equal(want, s.Roles());
        Assert.Equal(Tape(s.Size), s.Parts.Last().File());
    }

    // Holds a refusal to its code, to what it names, and to the requests before it.
    private static ProjectNameError Refuses(PartsSite s, Action call, string code, string naming, params string[] want)
    {
        var err = Refused(call, code);
        Assert.Contains(naming, err.Message);
        Assert.Equal(want, s.Roles());
        return err;
    }

    private static ProjectNameError Answers(int status, Action call)
    {
        var err = Refused(call);
        Assert.Equal((status, err.Message), (err.Status, err.Message));
        return err;
    }

    // Holds a token to how far its upload came.
    private static void Stands(Dictionary<string, object?> token, int offset) =>
        Assert.Equal((offset, Digest(Tape(offset))), (Count(token["offset"]), token["sha256"]));

    // Holds the file in the slot that an upload is for, of the record beside where it names one.
    private static void InSlot(PartsSite s, ProjectNameSDK client, PartsSite.Up up, string beside, byte[] file)
    {
        var slot = MapOf(s.Facts(), "slot");
        var of = slot.GetValueOrDefault("entity") as string ?? s.Entity;
        var id = of == s.Entity ? PartsUploads.Written(up.Data()[PartsUploads.KeyOf(of).Field]) : beside;
        var held = Member(MapOf(MapOf(Mock(client).Slots(), of), id), (string)slot["action"]!);
        Assert.Equal((file.Length, "\"" + Convert.ToHexString(SHA256.HashData(file)).ToLowerInvariant()[..32] + "\""),
            (Count(Member(held, "size")), Member(held, "etag")));
    }

    // Runs what a case does as the nth request with a part's bytes comes, whose answer it can
    // give, and counts those requests.
    private static Func<int> Meeting(ProjectNameSDK client, int nth, Func<object?> does)
    {
        var met = 0;
        Wrapped(client, (fetch, ctx, url, def) => (def.GetValueOrDefault("body") != null &&
            "write".Equals(Member(def.GetValueOrDefault("transfer"), "direction")) && nth == Interlocked.Increment(ref met)
            ? does() : null) ?? fetch(ctx, url, def));
        return () => met;
    }

    // Takes a plugin from a client alone, and gives it back.
    private static Action Without(ProjectNameSDK client, string plugin)
    {
        var at = typeof(BinaryFeature).GetField(plugin switch
        {
            "session-parts" => "_parts",
            _ => "_" + plugin,
        }, BindingFlags.NonPublic | BindingFlags.Instance)!;
        var feature = client.Features.OfType<BinaryFeature>().First();
        var held = at.GetValue(feature);
        at.SetValue(feature, null);
        return () => at.SetValue(feature, held);
    }

    // How many members the maps, the lists and the objects of the SDK have that are reached
    // from a value, by the way to each. A map's keys can be its own, as those of a call are.
    private static SortedDictionary<string, int> Reached(object? value)
    {
        var made = new SortedDictionary<string, int>(StringComparer.Ordinal);
        Reach(value, "", new(ReferenceEqualityComparer.Instance), made);
        return made;
    }

    private static bool OfSdk(Type type) => (type.Namespace ?? "").StartsWith("ProjectNameSdk", StringComparison.Ordinal);

    private static void Reach(object? value, string at, HashSet<object> seen, SortedDictionary<string, int> made)
    {
        var type = value?.GetType() ?? typeof(object);
        var own = OfSdk(type) && value is not (Enum or Delegate) && !type.IsDefined(typeof(CompilerGeneratedAttribute), false);
        var members = value switch
        {
            string or Delegate => new List<object?>(),
            IDictionary map => map.Values.Cast<object?>().ToList(),
            IEnumerable list => list.Cast<object?>().ToList(),
            _ => new List<object?>(),
        };
        if ((0 == members.Count && !own) || !seen.Add(value!))
        {
            return;
        }
        made[at] = made.GetValueOrDefault(at) + members.Count;
        foreach (var one in members)
        {
            Reach(one, at + ".*", seen, made);
        }
        for (var up = type; own && up != null && OfSdk(up); up = up.BaseType)
        {
            foreach (var field in up.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic |
                BindingFlags.DeclaredOnly))
            {
                Reach(field.GetValue(value), at + "." + field.Name, seen, made);
            }
        }
    }

    private static void Lacking(PartsSite s)
    {
        var up = s.Opened(s.Client());
        Refuses(s, () => up.Send(Tape()), "binary_feature_inactive", PartsSite.Lacks(s.Entity)[0]);
    }

    private static void SendEach(PartsSite s)
    {
        var client = s.Client();
        foreach (var one in s.Sources(client, Tape()))
        {
            var up = s.Opened(client);
            if (!one.Sized)
            {
                Refuses(s, () => up.Send(one.Make()), "binary_source_refused", "size");
                continue;
            }
            Sends(s, up, one.Make(), s.Flow(3));
            var sizes = new List<long> { Part, Part, 600 };
            Assert.Equal(sizes, s.Parts.Last().Sizes());
            var lengths = s.Parts.Requests().Take(3).Select(req => long.Parse(req.Headers.GetValueOrDefault("content-length", "-1")));
            Assert.True("form".Equals(s.Kind()["bytes"]) ? !lengths.Contains(-1) : sizes.SequenceEqual(lengths),
                one.Name + " " + string.Join(",", lengths));
            foreach (var req in s.Took())
            {
                Bare(req, "content-length", "content-type");
            }
        }
    }

    private static void SendUnsized(PartsSite s)
    {
        var client = s.Client();
        var up = s.Opened(client);
        // An API can write a whole number with a point.
        up.Ent.Data(Merged(up.Data(), Map(("bytes", (double)Size))));
        Sends(s, up, BinarySource.Stream(client, new Let(Tape())), s.Flow(3));
    }

    private static void SendHuge(PartsSite s)
    {
        var whole = LinkFar.Sum(LinkFar.Pieces(LinkFar.Huge));
        var path = s.Huge();
        foreach (var buffer in new[] { 16 << 20, 1 << 20 })
        {
            foreach (var from in new[] { "fs", "stream" })
            {
                // What a stream sends has to fit the memory for it, since it cannot be read again.
                if (!Has(from) || ("stream" == from && buffer < s.Part))
                {
                    continue;
                }
                var client = s.Client(options: Map(("limit", Map(("buffer", buffer)))));
                var up = s.Opened(client);
                object source = "fs" == from ? BinarySource.Path(client, path)
                    : BinarySource.Stream(client, LinkFar.Pieces(LinkFar.Huge), LinkFar.Huge);
                var held = LinkFar.HeldBy(() => up.Send(source));
                Assert.Equal(s.Flow(16), s.Roles());
                Assert.Equal((from, whole), (from, s.Parts.Last().Sum()));
                Assert.True(held < (buffer < s.Part ? s.Part / 2 : s.Part * 2), from + " held " + held);
            }
        }
        File.Delete(path);
    }

    // A file that counts where it is opened.
    private sealed class Opens : BinarySourceBase
    {
        internal readonly List<long> At = new();

        internal Opens() : base("counted", "", "")
        {
        }

        public override long? Size => PartsSessionTest.Size;
        public override bool Replayable => true;
        public override IEnumerable<byte[]> Open(Context ctx) => OpenAt(ctx, 0);

        public override IEnumerable<byte[]> OpenAt(Context ctx, long offset)
        {
            At.Add(offset);
            yield return Tape()[(int)offset..];
        }
    }

    private static void ReadOnce(PartsSite s)
    {
        foreach (var buffer in new[] { Part, Part - 1 })
        {
            var client = s.Client(options: Map(("limit", Map(("buffer", buffer)))));
            var source = new Opens();
            var up = s.Opened(client);
            s.Refusing(500, "part", 2);
            Sends(s, up, source, s.Flow(4));
            var opens = source.At.Count(at => Part == at);
            Assert.True(Part == buffer ? 1 == opens : 1 < opens, buffer + ": " + string.Join(",", source.At));
            if (Part != buffer && Has("stream"))
            {
                var other = s.Opened(client);
                Refuses(s, () => other.Send(Streamed(client, Tape())), "binary_source_refused", "raise it");
            }
        }
    }

    private static void SendWithin(PartsSite s)
    {
        foreach (var (buffer, size) in new[] { (Part, Size), (Part - 1, 600) })
        {
            var client = s.Client(options: Map(("limit", Map(("buffer", buffer)))));
            s.Size = size;
            Sends(s, s.Opened(client), Streamed(client, Tape(size)), s.Flow(1 + size / Part));
        }
    }

    private static void SendNamed(PartsSite s)
    {
        File.WriteAllBytes(s.At("tape.wav"), Tape());
        foreach (var buffer in new[] { Part, Part - 1 })
        {
            var client = s.Client(options: Map(("limit", Map(("buffer", buffer)))));
            var files = new List<object> { BinarySource.Bytes(Tape(), "tape.wav", "audio/wav") };
            if (Has("fs"))
            {
                files.Add(BinarySource.Path(client, s.At("tape.wav"), type: "audio/wav"));
            }
            foreach (var file in files)
            {
                Sends(s, s.Opened(client), file, s.Flow(3));
                Assert.Equal(Enumerable.Repeat(("tape.wav", (string?)"audio/wav"), 3), s.Parts.Names());
            }
        }
    }

    private static void SendBroken(PartsSite s)
    {
        var client = s.Client(Map(("connect", 500), ("idle", 500)));
        foreach (var role in new[] { "part", "complete" })
        {
            foreach (var how in new[] { Lost, Late, Short })
            {
                // What a storage says beside its headers is not read, nor is a late completion
                // waited for any longer than a part.
                if ("part" == role ? Short == how && "link".Equals(s.Kind()["bytes"]) : Late == how || !s.Is("complete"))
                {
                    continue;
                }
                var up = s.Opened(client);
                s.Rule(role, "part" == role ? 2 : 1, Ending(how));
                Sends(s, up, Tape(), "part" == role ? s.Flow(4) : s.Flow(3).Append(role));
                Assert.Equal(new long[] { Part, Part, 600 }, s.Parts.Last().Sizes());
                Stands(up.Token(), Size);
            }
        }
    }

    private static void SendStream(PartsSite s)
    {
        var client = s.Client();
        var up = s.Opened(client);
        s.Refusing(503, "part", 2, 4);
        Sends(s, up, Streamed(client, Tape()), s.Flow(5));
        Stands(up.Token(), Size);
    }

    // The API loses a part before its nth answer to a completion, those before which fail for now.
    private static void Losing(PartsSite s, int index, int nth)
    {
        s.Refusing(500, "complete", Enumerable.Range(1, nth - 1).ToArray());
        s.Rule("complete", nth, s.Parts.Dropping(index));
    }

    private static void SendLast(PartsSite s)
    {
        var client = s.Client();
        foreach (var nth in new[] { 1, 2 })
        {
            var up = s.Opened(client);
            Losing(s, 2, nth);
            Sends(s, up, Streamed(client, Tape()), s.Flow(3).Concat(Enumerable.Repeat("complete", nth - 1))
                .Concat(new[] { "held", "part", "complete" }));
        }
        var other = s.Opened(client);
        Losing(s, 1, 1);
        var err = Refuses(s, () => other.Send(Streamed(client, Tape())), "binary_parts_incomplete", "stream",
            s.Flow(3).Append("held").ToArray());
        var cause = (ProjectNameError)err.Cause!;
        Assert.Equal((400, "request_status", 400), (err.Status, cause.Code, cause.Status));
    }

    private static void SendUnread(PartsSite s)
    {
        var up = s.Opened(s.Client(Once));
        s.Refusing(500, "complete", 1);
        Refuses(s, () => up.Send(Tape()), "request_status", "500", s.Flow(3).ToArray());
        Stands(up.Token(), Size);
        var client = s.Client();
        var by = s.Fresh(client).Resume(LinkSessionTest.Dumped(up.Token()));
        s.Refusing(500, "complete", 1);
        // A hash of the whole file takes the bytes as well.
        var hashed = PartsUploads.TextsOf(MapOf(MapOf(s.Facts(), "complete"), "fields"))
            .Any(text => Regex.IsMatch(text, "\\{(md5|sha[0-9]+)"));
        Sends(s, by, hashed ? Streamed(client, Tape())
            : BinarySource.Stream(client, new Let(new IOException("it is read")), Size), new[] { "complete", "complete" });
    }

    private static void ListNulls(PartsSite s)
    {
        s.More = Map(("kind", "part"), ("until", null));
        var up = s.Opened(s.Client());
        s.Rule("complete", 1, s.Parts.Dropping(1));
        Sends(s, up, Tape(), s.Flow(3).Concat(new[] { "held", "part", "complete" }));
    }

    private static void SendLetGo(PartsSite s)
    {
        var client = s.Client();
        var up = s.Opened(client);
        foreach (var time in new[] { 1, 2 })
        {
            var file = new Let(Tape());
            Sends(s, up, BinarySource.Stream(client, file, Size), s.Flow(3));
            Assert.True(file.Closed, "time " + time);
        }
        var other = s.Opened(client);
        var refused = new Let(Tape());
        s.Refusing(422, "part", 1, 2);
        Answers(422, () => other.Send(BinarySource.Stream(client, refused, Size)));
        Assert.True(refused.Closed);
    }

    private static void SendFailing(PartsSite s)
    {
        var client = s.Client();
        var broken = new Let(Tape(700), Tape()[700..1400], new IOException("tape-x9Kd2Lm5"));
        var up = s.Opened(client);
        var err = Refuses(s, () => up.Send(BinarySource.Stream(client, broken, Size)), "binary_source_refused", "", "part");
        Assert.DoesNotContain("tape-x9Kd2Lm5", Text(err.ToRecord()) + err.Message);
        var token = LinkSessionTest.Dumped(up.Token());
        Stands(token, Part);
        var by = s.Fresh(client).Resume(token);
        s.Plan();
        Sends(s, by, Streamed(client, Tape()), s.Flow(2));
        var other = s.Opened(client);
        Refuses(s, () => other.Send(BinarySource.Stream(client, new MemoryStream(Tape(1500)), Size)),
            "binary_source_refused", "", "part");
    }

    private static void Progress(PartsSite s)
    {
        var up = s.Opened(s.Client());
        var seen = new List<(long? Part, long Attempt, long Count, long Total, long Offset, int Parts)>();
        Action<Dictionary<string, object?>> progress = at =>
        {
            var token = up.Token();
            seen.Add((at.GetValueOrDefault("part") is { } part ? Count(part) : null, Count(at["attempt"]), Count(at["count"]),
                Count(at["total"]), Count(token["offset"]), ListOf(token.GetValueOrDefault("parts")).Count));
        };
        s.Refusing(500, "part", 2);
        Sends(s, up, Tape(), s.Flow(4), Map(("progress", progress)));
        var first = PartsUploads.First(s.Entity);
        Assert.Equal(new[] { (0, 1), (1, 1), (1, 2), (2, 2) }.Select(one => ((long?)(first + one.Item1), (long)one.Item2,
            (long)one.Item1 * Part, (long)Size, (long)one.Item1 * Part, s.Is("list") ? one.Item1 : 0)),
            seen.Where(one => one.Part != null));
        Assert.Equal((null, Size, Size, Size), (seen[^1].Part, seen[^1].Count, seen[^1].Total, seen[^1].Offset));
    }

    private static void Named(PartsSite s) => s.Restated(facts =>
    {
        facts["part"] = Merged(facts["part"]);
        foreach (var name in new[] { "args", "fields" })
        {
            MapOf(facts, "part").Remove(name);
        }
        foreach (var name in new[] { "complete", "abort", "held", "loads" })
        {
            facts.Remove(name);
        }
    }, () =>
    {
        var client = s.Client();
        var token = s.Opened(client).Token();
        var name = PartsUploads.KeyOf(s.Entity).Name;
        Assert.Equal(s.Parts.Last().Id, Member(token["match"], name));
        Assert.Equal(s.Parts.Last().Id, s.Fresh(client).Resume(token).Match()[name]);
    });

    private static void Stored(PartsSite s)
    {
        var client = s.Client(Once);
        foreach (var form in new[] { 0, 1, 2 })
        {
            var up = s.Opened(client);
            s.Refusing(422, "part", 2, 3);
            Answers(422, () => up.Send(Tape()));
            s.Plan();
            Sends(s, s.Fresh(client).Resume(Forms(up.Token())[form]), Tape(), s.Flow(2));
        }
    }

    private static void Spoilt(PartsSite s)
    {
        var client = s.Client(Once);
        var up = s.Opened(client);
        s.Refusing(422, "part", 2, 3);
        Answers(422, () => up.Send(Tape()));
        s.Plan();
        Spoils(LinkSessionTest.Dumped(up.Token()), given => s.Fresh(client).Resume(given).Send(Tape()));
    }

    private static void Failed(PartsSite s)
    {
        var up = s.Opened(s.Client());
        s.Refusing(422, "part", 2, 3);
        Answers(422, () => up.Send(Tape()));
        var token = up.Token();
        Stands(token, Part);
        s.Refusing(422, "open", 1);
        Refuses(s, () => up.Run("create", s.Opening), "request_status", "422", "open");
        Assert.Equal(Text(token), Text(up.Token()));
        s.Plan();
        // Its parts keep their size, whatever chunk says from here on.
        Sends(s, up, Tape(), s.Flow(2), opts: Map(("chunk", 300)));
    }

    private static void Loaded(PartsSite s)
    {
        // The record says nothing of what it was loaded by.
        s.Tells = Map(("load", s.LoadedBy().ToDictionary(one => one.Key, _ => (object?)null)));
        var client = s.Client();
        s.Opened(client);
        var up = s.Loaded(client);
        var match = Text(up.Match());
        Assert.Equal(match, Text(s.Fresh(client).Resume(up.Token()).Match()));
        Sends(s, up, Tape(), s.Flow(3));
        Assert.Equal(match, Text(up.Match()));
    }

    private static void LoadSize(PartsSite s)
    {
        s.Tells = Map(("load", Map(("bytes", Size))));
        var client = s.Client();
        var up = s.Opened(client);
        s.Refusing(500, "part", 1);
        Sends(s, up, BinarySource.Stream(client, new Let(Tape())), s.Flow(4).Prepend("load"));
    }

    private static void AskEach(PartsSite s) => s.HandingOut(() =>
    {
        Sends(s, s.Opened(s.Client()), Tape(), s.Flow(3));
        Assert.Equal(3, s.Took().Count);
    });

    private static void SendGivenUp(PartsSite s)
    {
        var client = s.Client();
        Func<LinkFar.Answer, LinkFar.Answer> Busy(int status) => _ => s.Soon(LinkFar.Say(status, ("retry-after", "20")));
        // The nth request of a kind at which a call is given up on, and how far its upload is.
        foreach (var (role, nth, how, offset) in new[]
        {
            ("part", 2, usual => s.Signalled(LinkFar.After(500, usual)), Part), ("part", 2, Busy(503), Part),
            ("complete", 1, Busy(503), Size), ("complete", 1, Busy(202), Size),
        })
        {
            if ("complete" == role && !s.Is(role))
            {
                continue;
            }
            var up = s.Opened(client);
            s.Rule(role, nth, how);
            var began = Stopwatch.StartNew();
            Refused(() => up.Send(Tape(), s.Ctrl()), "request_aborted");
            Assert.True(began.ElapsedMilliseconds < 10000, role + " took " + began.ElapsedMilliseconds);
            Stands(up.Token(), offset);
            s.Plan();
            Sends(s, up, Tape(), s.Flow(Part == offset ? 2 : 0));
        }
        var other = s.Opened(client);
        s.GiveUp();
        Refuses(s, () => other.Send(Tape(), s.Ctrl()), "request_aborted", "");
    }

    private static void Retried(PartsSite s)
    {
        var client = s.Client(Once, Map(("retry", Map(("active", true), ("delay", Map(("min", 1), ("max", 2)))))));
        foreach (var one in s.Sources(client, Tape()).Where(one => one.Sized))
        {
            var up = s.Opened(client);
            s.Refusing(503, "part", 2);
            Sends(s, up, one.Make(), s.Flow(4));
        }
    }

    private static void Explained(PartsSite s)
    {
        var up = s.Opened(s.Client());
        var explain = Map(("on", true));
        s.Refusing(422, "part", 1, 2);
        var err = Answers(422, () => up.Send(Tape(), Map(("explain", explain))));
        Assert.Equal(err.Message, Member(explain["err"], "message"));
    }

    // What the last call of an upload leaves, and the client. No frame holds the entity after it.
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static (string Out, ProjectNameSDK Client) Left(PartsSite s, int parts)
    {
        var left = new List<string>();
        var client = Hooked(s.Client(), (stage, ctx) =>
        {
            if ("PreDone" == stage)
            {
                left.Add(Text(LinkSessionTest.Sizes(ctx.Out, "out")));
            }
        });
        s.Size = (int)s.Part * parts;
        var up = s.Opened(client);
        left.Clear();
        Sends(s, up, Tape(s.Size), s.Flow(parts));
        return (left[parts - 1], client);
    }

    private static void Leaves(PartsSite s)
    {
        var (few, many) = (Left(s, 3), Left(s, 12));
        Assert.Equal(few.Out, many.Out);
        List<string> More()
        {
            GC.Collect();
            var held = Reached(few.Client);
            return Reached(many.Client).Where(one => held.GetValueOrDefault(one.Key) < one.Value)
                .Select(one => one.Key + ": " + held.GetValueOrDefault(one.Key) + " " + one.Value).ToList();
        }
        // What a call alone holds goes with the collector.
        Until(() => 0 == More().Count);
        Assert.Empty(More());
    }

    private static void Needs(PartsSite s)
    {
        var token = s.Opened(s.Client()).Token();
        var needed = ListOf(s.Kind()["plugins"]).Append("session-parts").ToList();
        foreach (var name in new[] { "session-parts", "digest", "indirect" })
        {
            var client = s.Client();
            var up = s.Opened(client);
            Without(client, name);
            if (!needed.Contains(name))
            {
                Sends(s, up, Tape(), s.Flow(3));
                continue;
            }
            var calls = new List<Action> { () => up.Send(Tape()) };
            if ("session-parts" == name)
            {
                calls.Add(() => up.Token());
                calls.Add(() => s.Fresh(client).Resume(token));
            }
            foreach (var call in calls)
            {
                Refuses(s, call, "binary_feature_inactive", name);
            }
        }
    }

    private static void NeedsFirst(PartsSite s)
    {
        var client = s.Client();
        var up = s.Opened(client);
        var record = Merged(up.Data());
        record.Remove("limits");
        up.Ent.Data(record);
        var back = Without(client, "digest");
        Refuses(s, () => up.Send(Tape()), "binary_feature_inactive", "digest");
        back();
        Sends(s, up, Tape(), s.Flow(3).Prepend("load"));
    }

    // Each of these uploads begins the next once its first part is there.
    private static void Begun(List<PartsSite.Up> ups, int n)
    {
        var more = n + 1 < ups.Count;
        Action<Dictionary<string, object?>> progress = at =>
        {
            if (more && Part == Count(at["count"]))
            {
                more = false;
                Begun(ups, n + 1);
            }
        };
        ups[n].Send(Tape(), Map(("progress", progress)));
        Assert.False(more);
    }

    private static void Nested(PartsSite s)
    {
        var client = s.Client();
        foreach (var how in new[] { "within", "at once" })
        {
            var from = s.Parts.Uploads().Count;
            var ups = Enumerable.Range(0, 3).Select(_ => s.Opened(client)).ToList();
            if ("within" == how)
            {
                Begun(ups, 0);
            }
            else
            {
                AtOnce(ups.Select(up => (Func<object>)(() => up.Send(Tape()))));
            }
            for (var i = 0; i < ups.Count; i++)
            {
                Stands(ups[i].Token(), Size);
                Assert.Equal(Tape(), s.Parts.Uploads()[from + i].File());
            }
        }
    }

    private static void Mocked(PartsSite s)
    {
        var client = s.Offline(null, "p1", "p2");
        var first = s.Opened(client, s.Naming("p1"));
        var other = s.Opened(client, s.Naming("p2"));
        Func<object> rest = () =>
        {
            other.Send(Streamed(client, Backwards()));
            return Tape()[1200..];
        };
        first.Send(BinarySource.Stream(client, new Let(Tape(1200), rest), Size));
        InSlot(s, client, first, "p1", Tape());
        InSlot(s, client, other, "p2", Backwards());
    }

    private static void MockedByHand(PartsSite s)
    {
        var client = s.Offline(null, "p1");
        var up = s.Opened(client, s.Naming("p1"));
        foreach (var op in new[] { "part", "complete" }.Select(role => MapOf(s.Facts(), role))
            .Where(op => "create".Equals(op.GetValueOrDefault("op"))))
        {
            var other = s.Fresh(client, op.GetValueOrDefault("entity") as string);
            Assert.Same(other.Ent, other.Run("create", s.ByHand(op, up.Data())));
        }
        Assert.Empty(Mock(client).Slots());
        up.Send(Tape());
        InSlot(s, client, up, "p1", Tape());
    }

    private static void MockedGivenUp(PartsSite s)
    {
        var client = s.Offline(null, "p1");
        var abort = MapOf(s.Facts(), "abort");
        var up = s.Opened(client, s.Naming("p1"));
        Meeting(client, 2, () =>
        {
            var other = s.Fresh(client);
            other.Ent.Data(up.Data());
            other.Run((string)abort["op"]!, abort.GetValueOrDefault("action") is { } action ? Map(("$action", action)) : Map());
            return null;
        });
        Refused(() => up.Send(Tape()), "binary_session_expired");
        Assert.Empty(Mock(client).Slots());
    }

    private static void MockedLost(PartsSite s)
    {
        var client = s.Offline(null, "p1");
        var up = s.Opened(client, s.Naming("p1"));
        var met = Meeting(client, 3, () =>
        {
            foreach (var parts in ((IBinaryMock)Mock(client)).Parts.Values.Where(parts => parts != null))
            {
                parts![1] = null;
            }
            return null;
        });
        up.Send(Tape());
        Assert.Equal(4, met());
        InSlot(s, client, up, "p1", Tape());
    }

    private static void MockedApart(PartsSite s)
    {
        var client = s.Offline(Once, "p1");
        var up = s.Opened(client, s.Naming("p1"));
        Meeting(client, 2, () => throw new IOException("the connection was lost"));
        Refused(() => up.Send(Tape()));
        s.OpenOthers(client, up.Data()[PartsUploads.KeyOf(s.Entity).Field]);
        up.Send(Tape());
        InSlot(s, client, up, "p1", Tape());
    }
}
