// One upload of this SDK, by its model and what a case states in its place, with the far
// ends that take its file and the clients that send it.

using Xunit;

using static ProjectNameSdk.Test.CorpusCase;
using static ProjectNameSdk.Test.CorpusSupport;

namespace ProjectNameSdk.Test;

internal sealed class PartsSite : FarSite
{
    // An entity that stands for an upload.
    internal sealed record Up(ProjectNameEntityBase Ent)
    {
        private IBinarySession Session => (IBinarySession)Ent;

        internal ProjectNameEntityBase Send(object? source, Dictionary<string, object?>? ctrl = null,
            Dictionary<string, object?>? opts = null) => (ProjectNameEntityBase)Session.Send(source, opts, ctrl);

        internal object? Run(string op, Dictionary<string, object?> args) => Operate(Ent, op, args, null);

        internal Dictionary<string, object?> Token() => Session.Token()!;

        internal Up Resume(object? token) => new((ProjectNameEntityBase)Session.Resume(token));

        internal Dictionary<string, object?> Data() => (Dictionary<string, object?>)Ent.Data()!;

        internal Dictionary<string, object?> Match() => (Dictionary<string, object?>)Ent.Match()!;
    }

    internal readonly string Entity;
    internal readonly long Part;
    internal readonly Dictionary<string, object?> Opening;
    internal readonly PartsFar Parts;
    internal volatile int Size;
    // What each part's record has beside its own, and an upload's in the answer to a kind.
    internal volatile Dictionary<string, object?> More = Map();
    internal volatile Dictionary<string, object?> Tells = Map();

    private PartsSite(string entity, Dictionary<string, object?> held)
    {
        Entity = entity;
        Size = (int)Count(MapOf(held, "file")["size"]);
        Part = Count(MapOf(held, "file")["part"]);
        Opening = PartsUploads.OpeningOf(entity, held);
        Parts = new PartsFar(this);
    }

    protected override void Hand(LinkFar.Req req) => Parts.Hand(req);

    internal override void Store(LinkFar.Req req) => Parts.Store(req);

    // Runs with what a case states in place of the facts of the model.
    internal static void On(string entity, Dictionary<string, object?> held, Action<PartsSite> run) =>
        Stating(entity, held, () =>
        {
            using var s = new PartsSite(entity, held);
            run(s);
            Assert.Empty(s.Net.Wrong());
        });

    private static void Stating(string entity, Dictionary<string, object?> held, Action run) =>
        PartsUploads.Stating(entity, held, () =>
        {
            run();
            return new();
        });

    // Each entity of this SDK that is an upload in parts.
    internal static List<string> Uploads() => PartsUploads.Accessor.Keys
        .Where(entity => "parts".Equals(PartsUploads.FactsOf(entity).GetValueOrDefault("dialect")))
        .OrderBy(entity => entity, StringComparer.Ordinal).ToList();

    // The plugins that an upload needs and this SDK lacks.
    internal static List<string> Lacks(string entity) => ListOf(PartsUploads.KindOf(entity)["plugins"]).Cast<string>()
        .Prepend("session-parts").Where(name => !BinaryTest.Has(name)).ToList();

    internal Dictionary<string, object?> Facts() => PartsUploads.FactsOf(Entity);

    internal Dictionary<string, object?> Kind() => PartsUploads.KindOf(Entity);

    internal bool Is(string kind) => Kind()[kind] is true;

    private static Dictionary<string, object?> ModelOf(string entity) => MapOf(MapOf(Config, "entity"), entity);

    // Runs with other facts of the upload than those that the case began with.
    internal void Restated(Action<Dictionary<string, object?>> change, Action run)
    {
        var facts = Merged(Facts());
        change(facts);
        var undo = LinkSupport.Put(ModelOf(Entity), "session", facts);
        try
        {
            run();
        }
        finally
        {
            undo();
        }
    }

    // Runs where a load of the upload itself hands out the link of each part, and the record
    // that opened the upload states one.
    internal void HandingOut(Action run)
    {
        var own = MapOf(Facts(), "part");
        var links = PartsUploads.PointsOf(Entity, own)[0]["links"];
        var told = new Dictionary<string, object?>();
        PartsApi.Linked(Entity, told, links, Net.Far + "/parts/none");
        Tells = Map(("open", told));
        var itself = Map(("entity", null), ("accessor", null),
            ("args", ListOf(own.GetValueOrDefault("args")).Append(PartsUploads.KeyOf(Entity).Name).ToList()));
        var args = MapOf(own, "fields").Keys.ToDictionary(name => name, _ => (object?)Map(("load", false)));
        var undo = PartsUploads.PointsOf(Entity, Map(("op", "load")))
            .Select(point => LinkSupport.Put(point, "links", links)).ToList();
        try
        {
            // The completion then lists each answer whole, but for its link.
            Stating(Entity, Map(("file", Map(("part", Part))), ("args", args),
                ("session", Map(("part", itself), ("complete", Map(("item", null)))))), run);
        }
        finally
        {
            undo.ForEach(back => back());
        }
    }

    // The usual answers from here on, and nothing has come yet. What the API has stays.
    internal PartsSite Plan()
    {
        Net.Plan();
        Parts.Plan();
        Signal = new();
        return this;
    }

    // What the ends do with the nth request of a kind in place of the usual.
    internal PartsSite Rule(string role, int nth, Func<LinkFar.Answer, LinkFar.Answer> own)
    {
        Parts.Rule(role, nth, own);
        return this;
    }

    // From here on these requests of a kind are refused.
    internal PartsSite Refusing(int status, string role, params int[] nths)
    {
        Plan();
        foreach (var nth in nths)
        {
            Rule(role, nth, _ => LinkFar.Say(status));
        }
        return this;
    }

    // A client with its credential, but where a signer would refuse the parts: a form has no
    // hash of its bytes, nor has a body that is read as it goes.
    internal ProjectNameSDK Client(Dictionary<string, object?>? binary = null, Dictionary<string, object?>? feature = null,
        Dictionary<string, object?>? options = null)
    {
        var given = Map(("base", Net.Api), ("path", Map(("prefix", ""), ("suffix", ""))), ("feature", Features(binary, feature)));
        if (!LinkTest.Authed() ||
            (PartsUploads.BodyHashed() && ("form".Equals(Kind()["bytes"]) || true == options?.ContainsKey("limit"))))
        {
            given["auth"] = Map(("active", false));
        }
        else
        {
            given = Merged(given, TestRunner.Credential(CorpusWire.Key, CorpusWire.Secret));
            TestRunner.Place(given, "auth.active", true);
        }
        return new(TestRunner.Filled(TestRunner.Translated(Merged(given, options))));
    }

    // A project can start `retry`, so it is off where a case does not ask for it.
    private static Dictionary<string, object?> Features(Dictionary<string, object?>? binary, Dictionary<string, object?>? feature) =>
        Merged(Featured("retry") ? Map(("retry", Map(("active", false)))) : null, feature,
            Map(("binary", Merged(binary, Map(("active", true))))));

    // The entities beside its own that the file goes to, or is completed into.
    private List<string> Beside() => new[] { "complete", "slot" }.Select(role => MapOf(Facts(), role).GetValueOrDefault("entity"))
        .OfType<string>().Distinct().ToList();

    // What names the record of each that an upload is for.
    internal Dictionary<string, object?> Naming(string id) => Beside().ToDictionary(name => name + "_id", _ => (object?)id);

    // A client in test mode, with records for a file to go to.
    internal ProjectNameSDK Offline(Dictionary<string, object?>? binary, params string[] ids) => ProjectNameSDK.TestSDK(
        Map(("entity", Beside().ToDictionary(name => name, name => (object?)ids.ToDictionary(id => id,
            id => (object?)Map((PartsUploads.KeyOf(name).Field, id)))))),
        TestRunner.AtPath(Map(("feature", Features(binary, null)))));

    internal Up Fresh(ProjectNameSDK client, string? entity = null) =>
        new((ProjectNameEntityBase)PartsUploads.Accessor[entity ?? Entity].Invoke(client, new object?[] { null })!);

    // An entity whose upload is open, with the requests before it forgotten.
    internal Up Opened(ProjectNameSDK client, Dictionary<string, object?>? more = null)
    {
        Plan();
        var up = Fresh(client);
        up.Run("create", Merged(Opening, more));
        Plan();
        return up;
    }

    // What a load of the upload takes beside its key.
    internal Dictionary<string, object?> LoadedBy()
    {
        var names = PartsUploads.ArgumentsFor(Entity, "load");
        return Opening.Where(one => names.Contains(one.Key)).ToDictionary(one => one.Key, one => one.Value);
    }

    // Another entity that loads the last upload, by what the endpoint takes.
    internal Up Loaded(ProjectNameSDK client)
    {
        var up = Fresh(client);
        up.Run("load", Merged(LoadedBy(), Map((PartsUploads.KeyOf(Entity).Name, Parts.Last().Id))));
        Plan();
        return up;
    }

    // Opens an upload of every other entity that has one, under this key.
    internal void OpenOthers(ProjectNameSDK client, object? key)
    {
        foreach (var name in Uploads().Where(name => name != Entity))
        {
            Fresh(client, name).Run("create", Merged(PartsUploads.OpeningOf(name, Map(("file", Map(("part", Part))))),
                Map((PartsUploads.KeyOf(name).Field, key))));
        }
    }

    // What a call of an operation of the upload is given where a program makes it by hand.
    internal Dictionary<string, object?> ByHand(Dictionary<string, object?> op, Dictionary<string, object?> record)
    {
        var made = Merged(BinaryTest.Params(PartsUploads.PointsOf(Entity, op)[0]), op.ContainsKey("entity") ? null : record);
        foreach (var (name, path) in MapOf(op, "fields").Where(one => !((string)one.Value!).Contains('{')))
        {
            made[name] = PartsUploads.Inside(record, (string)path!);
        }
        if (op.GetValueOrDefault("list") is string list)
        {
            made[list] = new List<object?>();
        }
        return made;
    }

    internal List<string> Roles() => Parts.Requests().Select(req => req.Role).ToList();

    internal List<LinkFar.Req> Took() => Net.Took();

    // The requests of so many parts of an upload, and of its completion.
    internal List<string> Flow(int parts) =>
        Enumerable.Repeat("part", parts).Concat(Is("complete") ? new[] { "complete" } : Array.Empty<string>()).ToList();
}
