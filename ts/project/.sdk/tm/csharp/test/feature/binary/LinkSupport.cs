// What the suites of a file that goes by a link share.

using System.Collections;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

// How a slot's link is come by is its kind: an action hands one out at each
// call, a load answers the record that states one, and what a create or an
// update answered is the only record that will. `Complete` is the operation
// that ends a write, as the model states it.
internal sealed record LinkSlot(BinaryTest.Slot At, string Way, string Kind, Dictionary<string, object?>? Complete, int Rank)
{
    public string Entity => At.Entity;
    public string Slot => At.Name;
    public string Op => At.Op;
    public Dictionary<string, object?> Point => At.Point;

    public override string ToString() => Entity + "." + Op + ("" == Slot ? "" : ":" + Slot);
}

internal static class LinkSupport
{
    // The plugin of each dialect of an upload session that a link opens.
    internal static readonly Dictionary<string, string> SessionPlugin = new()
    {
        ["graph"] = "session-graph", ["google"] = "session-google", ["ietf"] = "session-rufh", ["tus"] = "session-tus",
    };

    private static readonly string[] Ops = { "load", "list", "create", "update", "patch", "remove" };

    private static readonly string[] Writing = { "create", "update", "patch" };

    private static IEnumerable<Dictionary<string, object?>> Links(Dictionary<string, object?> point) =>
        ListOf(point.GetValueOrDefault("links")).Cast<Dictionary<string, object?>>();

    // A client that no test makes a request with.
    internal static ProjectNameSDK Probe() => new(TestRunner.Filled(
        TestRunner.AtPath(Map(("base", "http://127.0.0.1:1"), ("auth", Map(("active", false)))))));

    // The slots, as the generator makes them: each link a point states, by its slot
    // and direction, an action's first, then a plain load's, then a plain create's.
    // One that opens an upload session of `sessions` comes after any to the file.
    internal static List<LinkSlot> LinkSlots(params string[] sessions)
    {
        var slots = new List<LinkSlot>();
        foreach (var (entity, accessor) in BinaryTest.Accessors(Probe()).OrderBy(one => one.Key, StringComparer.Ordinal))
        {
            var found = from op in Ops
                        from point in BinaryTest.EntityPoints(entity, op)
                        from link in Links(point)
                        let session = link.GetValueOrDefault("session")
                        where session == null || ("write".Equals(link["dir"]) && sessions.Contains(session))
                        let plain = BinaryTest.ActionOf(point) is null or ""
                        let kind = !plain ? "action" : "load" == op ? "load" : "record"
                        let rank = !plain ? 0 : "load" == op ? 1 : "create" == op ? 2 : 3
                        select new LinkSlot(new BinaryTest.Slot(entity, accessor, (string)link["slot"]!, op, point),
                            (string)link["dir"]!, kind, link.GetValueOrDefault("complete") as Dictionary<string, object?>,
                            rank + (session == null ? 0 : 4));
            slots.AddRange(found.OrderBy(one => one.Rank).DistinctBy(one => (one.Slot, one.Way)));
        }
        return slots;
    }

    // Whether a link can take a file of the slot in place of the slot's own operation.
    internal static bool Linked(BinaryTest.Slot at) => Ops.SelectMany(op => BinaryTest.EntityPoints(at.Entity, op))
        .SelectMany(Links).Any(link => "write".Equals(link["dir"]) && at.Name.Equals(link["slot"]));

    // The operations that move the slot's bytes themselves.
    internal static List<string> DirectOps(LinkSlot ref_)
    {
        var reads = "read" == ref_.Way;
        return (reads ? new[] { "load" } : Writing).Where(op => BinaryTest.EntityPoints(ref_.Entity, op)
            .Any(point => BinaryTest.RawBinary(point, reads ? "response" : "body") &&
                ref_.Slot == (BinaryTest.ActionOf(point) ?? ""))).ToList();
    }

    // Puts a value in the model, and answers what takes it out again.
    internal static Action Put(Dictionary<string, object?> node, string name, object? value)
    {
        var held = node.TryGetValue(name, out var before);
        node[name] = value;
        return () =>
        {
            node.Remove(name);
            if (held)
            {
                node[name] = before;
            }
        };
    }

    // Runs with the slot's links stated as `facts`, in place of the model's.
    internal static T Stating<T>(LinkSlot ref_, List<object?> facts, Func<T> run)
    {
        var entity = MapOf(MapOf(CorpusSupport.Config, "entity"), ref_.Entity);
        var paths = ListOf(entity.GetValueOrDefault("links")).Concat(facts.Select(fact => Member(fact, "url"))).ToList();
        var back = new[] { Put(ref_.Point, "links", facts), Put(entity, "links", paths) };
        try
        {
            return run();
        }
        finally
        {
            foreach (var one in back)
            {
                one();
            }
        }
    }

    // What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
    // `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
    // hands its link out, and `#ENDOP` for that of the one that completes a write.
    internal static Dictionary<string, string> WordsOf(LinkSlot ref_, Dictionary<string, object?> origin)
    {
        string Key(object? op, object? action) =>
            ref_.Entity + "." + op + (action is null or "" ? "" : ":" + action);
        var words = new Dictionary<string, string>();
        foreach (var (name, url) in origin)
        {
            words[name.ToUpperInvariant()] = (string)url!;
            words[name.ToUpperInvariant() + "HOST"] = new Uri((string)url!).Host;
        }
        words["SLOTOP"] = Key("read" == ref_.Way ? "load" : Writing.Contains(ref_.Op) ? ref_.Op : "update", ref_.Slot);
        words["LINKOP"] = Key(ref_.Op, BinaryTest.ActionOf(ref_.Point));
        words["ENDOP"] = Key(Member(ref_.Complete, "op"), Member(ref_.Complete, "action"));
        return words;
    }

    // The slot's handle, by its link alone but where an operation moves as many bytes as
    // `direct` itself, or any number where that is none. An SDK whose model has no slot
    // ships no handle, so its types are those of the one that the entity makes.
    internal static IBinaryHandle Handle(ProjectNameEntityBase ent, LinkSlot ref_, IEnumerable<string> ways,
        object? session, object? direct)
    {
        static IDictionary Table(Type of) =>
            (IDictionary)Activator.CreateInstance(typeof(Dictionary<,>).MakeGenericType(typeof(string), of))!;
        var type = ent.GetType().GetMethod("Binary")!.ReturnType;
        var slot = type.GetConstructors().Single().GetParameters()[2].ParameterType.GetGenericArguments()[1];
        var link = slot.GetProperty("Link")!.PropertyType.GetGenericArguments()[1];

        var links = Table(link);
        foreach (var way in ways)
        {
            links[way] = Activator.CreateInstance(link, ref_.Op, BinaryTest.ActionOf(ref_.Point) ?? "",
                session == null ? null : new[] { (string)session });
        }
        var reads = "read" == ref_.Way;
        var op = direct == null ? null : DirectOps(ref_)[0];
        var def = Activator.CreateInstance(slot, ref_.Slot, reads ? op : null, reads ? null : op);
        slot.GetProperty("Max")!.SetValue(def, StructRunner.IsNumericValue(direct) ? Count(direct) : null);
        slot.GetProperty("Link")!.SetValue(def, links);
        var slots = Table(slot);
        slots[ref_.Slot] = def;
        return (IBinaryHandle)Activator.CreateInstance(type, ent, ent.SessionContext(), slots, ref_.Slot)!;
    }
}
