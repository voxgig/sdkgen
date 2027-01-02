// The uploads in numbered parts that this SDK has, and what a case's requests hold by
// its model.

using System.Globalization;
using System.Reflection;
using System.Text.RegularExpressions;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal abstract class PartsUploads : CorpusSupport
{
    internal static readonly Dictionary<string, MethodInfo> Accessor = BinaryTest.Accessors(LinkSupport.Probe());

    private static readonly string[] Roles = { "part", "complete", "abort", "held" };

    // The upload's entity, what opens it, and how many the API has opened.
    protected readonly string Entity;
    protected readonly Dictionary<string, object?> Opening;
    protected int Uploads;
    // The API's record of each by its key, and of the one that the entity stands for.
    protected readonly Dictionary<string, object?> Records = new();
    protected Dictionary<string, object?>? Record;
    // What a completion is to list of each part that the API was sent.
    protected List<object?> Entries = new();
    // How many parts were asked for, and the link of the last.
    protected int Asked;
    protected string Url = "";
    // What the upload's entity held before a send, and what it is to hold, or answer, after it.
    protected object? Before;
    protected Dictionary<string, object?>? Made;

    protected PartsUploads(Dictionary<string, object?> held, string entity) : base(held)
    {
        Entity = entity;
        Opening = OpeningOf(entity, held);
    }

    // The API's own signature can hold a hash of the body, which a form has none of.
    protected override bool Open => "form".Equals(KindOf(Entity)["bytes"]) && BodyHashed();

    internal static bool BodyHashed() =>
        ListOf(Config.GetValueOrDefault("schemes")).Take(1).Select(scheme => MapOf(scheme, "hmac"))
            .Any(signer => Text(new List<object?> { signer.GetValueOrDefault("sign"), signer.GetValueOrDefault("value") })
                .Contains("bodyhash"));

    private static Dictionary<string, object?> ModelOf(string entity) => MapOf(MapOf(Config, "entity"), entity);

    internal static Dictionary<string, object?> FactsOf(string entity) => MapOf(ModelOf(entity), "session");

    internal static List<string> TextsOf(object? item) =>
        item is string text ? new() { text } : Merged(item).Values.Select(Written).ToList();

    // A value as a request has it in a path, a query or a header.
    internal static string Written(object? value) => Convert.ToString(value, CultureInfo.InvariantCulture) ?? "";

    internal static object? Inside(object? from, string path) => path.Split('.').Aggregate(from, Member);

    private static object? PartSize(Dictionary<string, object?> held)
    {
        var file = MapOf(held, "file");
        return file.GetValueOrDefault("part") ?? ListOf(file["parts"])[0];
    }

    private static IEnumerable<object?> ArgumentsOf(Dictionary<string, object?> point) =>
        new[] { "params", "query", "header", "cookie" }.SelectMany(kind => ListOf(MapOf(point, "args").GetValueOrDefault(kind)));

    // The names of what a load is to be given, which the model's facts leave out.
    internal static List<object?> ArgumentsFor(string entity, string role) => "load" != role ? new()
        : PointsOf(entity, Map(("op", role))).SelectMany(ArgumentsOf).Select(arg => Member(arg, "name")).ToList();

    internal static (string Name, string Field) KeyOf(string entity)
    {
        var id = MapOf(ModelOf(entity), "id");
        var name = id.GetValueOrDefault("name") as string ?? "id";
        return (name, id.GetValueOrDefault("field") as string ?? name);
    }

    private static List<Dictionary<string, object?>> Operations(string entity) =>
        Roles.Select(role => MapOf(FactsOf(entity), role)).Where(op => 0 < op.Count).ToList();

    internal static List<Dictionary<string, object?>> PointsOf(string own, Dictionary<string, object?> op) =>
        BinaryTest.EntityPoints(op.GetValueOrDefault("entity") as string ?? own, (string)op["op"]!)
            .Where(point => (op.GetValueOrDefault("action") ?? "").Equals(BinaryTest.ActionOf(point) ?? "")).ToList();

    internal static Dictionary<string, object?> KindOf(string entity)
    {
        var facts = FactsOf(entity);
        var (part, complete) = (MapOf(facts, "part"), MapOf(facts, "complete"));
        var bytes = MapOf(part, "bytes")["kind"];
        var stated = string.Join(",", new[] { part.GetValueOrDefault("fields"), complete.GetValueOrDefault("item"),
            complete.GetValueOrDefault("fields") }.SelectMany(TextsOf));
        var plugins = new List<object?>();
        if (Regex.IsMatch(stated, "\\{(md5|sha[0-9]+)"))
        {
            plugins.Add("digest");
        }
        if ("link".Equals(bytes))
        {
            plugins.Add("indirect");
        }
        return Map(("bytes", bytes), ("reads", "load".Equals(part["op"])), ("loads", facts.GetValueOrDefault("loads") is true),
            ("apart", part.ContainsKey("entity") || part["op"] is not ("create" or "load")), ("complete", 0 < complete.Count),
            ("made", complete.ContainsKey("entity")), ("list", complete.ContainsKey("list")), ("held", facts.ContainsKey("held")),
            ("abort", facts.ContainsKey("abort")), ("ranged", stated.Contains("{range}")), ("plugins", plugins));
    }

    // What the words of a case stand for, beside a signature.
    internal static string? WordOf(string entity, string word, int n)
    {
        var facts = FactsOf(entity);
        var (part, complete, abort) = (MapOf(facts, "part"), MapOf(facts, "complete"), MapOf(facts, "abort"));
        string Key(Dictionary<string, object?> op) => (op.GetValueOrDefault("entity") ?? entity) + "." + op["op"] +
            (op.GetValueOrDefault("action") is { } action ? ":" + action : "");
        return word switch
        {
            "API" or "FAR" => (string)Origins[word.ToLowerInvariant()]!,
            "NO" => Written(First(entity) + n),
            "MADE" => complete.GetValueOrDefault("entity") as string ?? entity,
            "PARTOP" => Key(part),
            "WRITEOP" => Key("load".Equals(part["op"]) ? Merged(part, Map(("op", "update"))) : part),
            "ENDOP" => Key(0 < complete.Count ? complete : Map(("op", "create"))),
            "OPENOP" => Key(Map(("op", "create"))),
            "LOADOP" => Key(Map(("op", "load"))),
            "GIVEUP" => abort.GetValueOrDefault("op") as string,
            "GIVEACT" => abort.GetValueOrDefault("action") as string ?? "",
            "KEY" => KeyOf(entity).Name,
            "FIELD" => KeyOf(entity).Field,
            _ => null,
        };
    }

    internal static long First(string entity) =>
        MapOf(FactsOf(entity), "part").GetValueOrDefault("first") is { } first ? Count(first) : 1;

    // What opens an upload: what its endpoint needs, the size of its parts where the API
    // says that, and what of this body another operation requires as well.
    internal static Dictionary<string, object?> OpeningOf(string entity, Dictionary<string, object?> held)
    {
        var ops = Operations(entity);
        var declared = ops.SelectMany(op => PointsOf(entity, op)).SelectMany(ArgumentsOf).Select(arg => Member(arg, "name")).ToList();
        var opening = Merged(BinaryTest.Params(PointsOf(entity, Map(("op", "create")))[0]));
        foreach (var name in ops.SelectMany(op => ListOf(op.GetValueOrDefault("args"))).Except(declared).Cast<string>())
        {
            opening[name] = name + "-1";
        }
        Sized(entity, held, opening);
        return opening;
    }

    private static void Sized(string entity, Dictionary<string, object?> held, Dictionary<string, object?> record)
    {
        if (MapOf(FactsOf(entity), "size").GetValueOrDefault("part") is string path)
        {
            TestRunner.Place(record, path, PartSize(held), true);
        }
    }

    internal static Dictionary<string, object?> RecordOf(string entity, Dictionary<string, object?> held, object? id, object? given)
    {
        var record = new Dictionary<string, object?>();
        foreach (var path in Operations(entity).SelectMany(op => TextsOf(op.GetValueOrDefault("fields"))).Where(path => !path.Contains('{')))
        {
            TestRunner.Place(record, path, id + "-" + Regex.Replace(path, "[^A-Za-z0-9_]", "-"), true);
        }
        Sized(entity, held, record);
        return Merged(record, Map((KeyOf(entity).Field, id)), given);
    }

    // What the braces stand for in the nth part, or in the whole file after the last.
    protected Dictionary<string, object?> ValuesOf(int n)
    {
        var file = MapOf(Case, "file");
        var parts = ListOf(file["parts"]).Select(Count).ToList();
        var (from, size) = n < parts.Count ? (parts.Take(n).Sum(), parts[n]) : (0, Count(file["size"]));
        return Merged(Map(("number", First(Entity) + n), ("offset", from), ("size", size),
                ("range", "bytes " + from + "-" + (from + size - 1) + "/" + file["size"])),
            MapOf(file, "hash").ToDictionary(one => one.Key, one => Member(one.Value, Written(n))));
    }

    // What a text of the model stands for: a value alone in braces keeps its type, and a
    // text without braces is a path.
    internal static object? ValueOf(string text, Dictionary<string, object?> values, object? from)
    {
        if (!text.Contains('{'))
        {
            return Inside(from, text);
        }
        var lone = Regex.Match(text, "^\\{([A-Za-z0-9_]+)\\}\\z");
        var value = lone.Success ? values.GetValueOrDefault(lone.Groups[1].Value)
            : Regex.Replace(text, "\\{([A-Za-z0-9_:]+)\\}", found => Written(values.GetValueOrDefault(found.Groups[1].Value) ?? "#ANY"));
        return value == null || Written(value).Contains("#ANY") ? "#ANY" : value;
    }

    // What a request is to give its endpoint, by the model's names.
    protected Dictionary<string, object?> ArgsOf(string role, int n)
    {
        var op = MapOf(FactsOf(Entity), role);
        var (key, field) = KeyOf(Entity);
        var values = ValuesOf(n);
        IEnumerable<object?> names = "open" == role ? Opening.Keys
            : op.GetValueOrDefault("args") is List<object?> args ? args : ArgumentsFor(Entity, role);
        var made = names.Cast<string>().ToDictionary(name => name, name => Opening.GetValueOrDefault(name));
        foreach (var (name, text) in MapOf(op, "fields"))
        {
            var value = ValueOf((string)text!, values, Record);
            made[name] = value != null && ListOf(op.GetValueOrDefault("text")).Contains(name) ? Written(value) : value;
        }
        if (!op.ContainsKey("entity") && "open" != role)
        {
            made[key] = Record?.GetValueOrDefault(field);
        }
        if ("complete" == role && op.GetValueOrDefault("list") is string list)
        {
            made[list] = Entries.Take(ListOf(MapOf(Case, "file")["parts"]).Count).ToList();
        }
        return Stated(made);
    }

    private static Dictionary<string, object?> Stated(Dictionary<string, object?> held) =>
        held.Where(one => one.Value != null).ToDictionary(one => one.Key, one => one.Value);

    // Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
    // which only a case gives it, in a header, and there each of the case's own arguments too.
    internal static List<string> Stating(string entity, Dictionary<string, object?> held, Func<List<string>> run)
    {
        var (model, session) = (ModelOf(entity), FactsOf(entity));
        var (key, field) = KeyOf(entity);
        var size = MapOf(session, "size").GetValueOrDefault("part") is string ? session["size"] : Map(("part", PartSize(held)));
        var given = MapOf(held, "session");
        var facts = Stated(Merged(Map(("slot", Map(("action", "whole")))), Changed(session, given),
            Map(("size", held.GetValueOrDefault("size", size))),
            given.ContainsKey("slot") ? Map(("slot", given["slot"])) : null));
        var undo = new Stack<Action>();
        foreach (var role in Roles.Prepend("load").Prepend("open"))
        {
            var op = MapOf(facts, role);
            var added = MapOf(held, "args").Select(arg => (Name: arg.Key, Reqd: Member(arg.Value, role)))
                .Where(arg => arg.Reqd != null).ToList();
            var headers = MapOf(op, "fields").Keys.Where(name => name.StartsWith("x-", StringComparison.Ordinal))
                .Select(name => (Name: name, Reqd: (object?)false)).Concat(added);
            // The model names the key of the record, which a case can spell otherwise.
            if (0 < op.Count)
            {
                facts[role] = Merged(op, Map(("args", ListOf(op.GetValueOrDefault("args")).Concat(added.Select(arg => arg.Name)).ToList()),
                    ("fields", MapOf(op, "fields").ToDictionary(one => one.Key,
                        one => field.Equals(one.Value) ? held.GetValueOrDefault("key", field) : one.Value))));
            }
            foreach (var point in PointsOf(entity, 0 < op.Count ? op : Map(("op", "open" == role ? "create" : role))))
            {
                var args = MapOf(point, "args");
                undo.Push(LinkSupport.Put(point, "args", Merged(args, Map(("header", ListOf(args.GetValueOrDefault("header"))
                    .Concat(headers.Select(arg => Map(("name", arg.Name), ("orig", arg.Name), ("type", "`$STRING`"),
                        ("kind", "header"), ("reqd", arg.Reqd)))).ToList())))));
            }
        }
        undo.Push(LinkSupport.Put(model, "session", facts));
        undo.Push(LinkSupport.Put(model, "id", Map(("name", key), ("field", held.GetValueOrDefault("key", field)))));
        try
        {
            return run();
        }
        finally
        {
            foreach (var back in undo)
            {
                back();
            }
        }
    }

    internal static List<string> UploadsFor(Dictionary<string, object?> held) =>
        Accessor.Keys.Where(entity => "parts".Equals(FactsOf(entity).GetValueOrDefault("dialect")))
            .OrderBy(entity => entity, StringComparer.Ordinal).Where(entity =>
            {
                var kind = KindOf(entity);
                return ListOf(kind["plugins"]).All(plugin => BinaryTest.Has((string)plugin!)) && MapOf(held, "upload").All(want =>
                    want.Value is List<object?> any ? any.Contains(kind[want.Key]) : Equals(want.Value, kind[want.Key]));
            }).ToList();
}
