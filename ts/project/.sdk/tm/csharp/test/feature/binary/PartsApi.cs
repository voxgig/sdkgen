// The API of a shared case of an upload in numbered parts: what it holds each request
// against, and what it answers where the case does not say it.

using System.Globalization;
using System.Text;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal abstract class PartsApi : PartsUploads
{
    protected readonly Dictionary<string, object?> Part;
    protected readonly Dictionary<string, object?> Complete;
    protected readonly string Field;

    protected PartsApi(Dictionary<string, object?> held, string entity) : base(held, entity)
    {
        Part = MapOf(FactsOf(entity), "part");
        Complete = MapOf(FactsOf(entity), "complete");
        Field = KeyOf(entity).Field;
    }

    protected List<object?> Parts => ListOf(MapOf(Case, "file")["parts"]);

    private void Wrong(string what) => Note("wire", new[] { what });

    private void IsPart(byte[] bytes, int n)
    {
        var values = ValuesOf(n);
        if (!bytes.SequenceEqual(BytesOf(Case, Map(("from", values["offset"]), ("size", values["size"])))))
        {
            Wrong("its " + bytes.Length + " byte(s) are not part " + n);
        }
    }

    // The bytes of the file that a form has under a name.
    internal static byte[] FileIn(byte[] body, object? field)
    {
        var form = Encoding.Latin1.GetString(body);
        var named = form.IndexOf("; name=\"" + field + "\"", StringComparison.Ordinal);
        var from = form.IndexOf("\r\n\r\n", named, StringComparison.Ordinal) + 4;
        var end = "\r\n" + form[..form.IndexOf("\r\n", StringComparison.Ordinal)];
        return body[from..form.IndexOf(end, from, StringComparison.Ordinal)];
    }

    // What a query has first for each name.
    internal static Dictionary<string, object?> Searched(string query)
    {
        static string Plain(string text) => Uri.UnescapeDataString(text.Replace('+', ' '));
        var made = new Dictionary<string, object?>();
        foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(one => one.Split('=', 2)))
        {
            made.TryAdd(Plain(pair[0]), Plain(1 < pair.Length ? pair[1] : ""));
        }
        return made;
    }

    protected override bool Check(Dictionary<string, object?> want, Got got)
    {
        var op = (string)want["op"]!;
        var n = want.GetValueOrDefault("part") is { } stated ? (int)Count(stated) : Parts.Count;
        if ("leg" == op)
        {
            Note("wire", Differs(Map(("url", got.Url), ("method", got.Method)), Map(("url", Url), ("method", "PUT")), "it"));
            IsPart(got.Body, n);
            return true;
        }
        var role = "ask" == op ? "part" : op;
        var args = ArgsOf(role, n);
        var point = PointOf(role, args);
        var at = got.Url.Split('?', 2);
        var parts = ListOf(point.GetValueOrDefault("parts")).Cast<string>().ToList();
        var path = parts.Select(one => one.StartsWith('{') ? Uri.EscapeDataString(Written(args.GetValueOrDefault(one[1..^1]))) : one);
        Note("wire", Differs(Map(("method", got.Method), ("url", at[0])), Map(("method", point.GetValueOrDefault("method")),
            ("url", Origins["api"] + "/" + string.Join("/", path))), "it"));

        var bytes = MapOf(Part, "bytes");
        if ("part" == op)
        {
            IsPart("raw".Equals(bytes["kind"]) ? got.Body : FileIn(got.Body, bytes["field"]), n);
        }
        var json = Written(got.Headers.GetValueOrDefault("content-type")).StartsWith("application/json", StringComparison.Ordinal);
        var body = json && 0 < got.Body.Length ? SdkUtility.ReadJson(Encoding.UTF8.GetString(got.Body)) : null;
        var query = Searched(1 < at.Length ? at[1] : "");
        foreach (var (name, value) in args.Where(arg => !parts.Contains("{" + arg.Key + "}")))
        {
            var (asked, header) = (Declared(point, "query", name), Declared(point, "header", name));
            var has = asked != null ? query.GetValueOrDefault(WireOf(asked, name))
                : header != null ? got.Headers.GetValueOrDefault(WireOf(header, name).ToLowerInvariant()) : Member(body, name);
            if ("#ANY".Equals(value) ? has == null : !Same(has, asked == null && header == null ? value : Written(value)))
            {
                Wrong("its " + name + " is " + Text(has) + ", not " + Text(value));
            }
        }
        return false;
    }

    // The endpoint that a request is for: the one that asks for the most of what it is given.
    private Dictionary<string, object?> PointOf(string role, Dictionary<string, object?> args)
    {
        var op = MapOf(FactsOf(Entity), role);
        return PointsOf(Entity, 0 < op.Count ? op : Map(("op", "open" == role ? "create" : role)))
            .Where(point => Asks(point).All(name => args.GetValueOrDefault((string)name!) != null))
            .OrderByDescending(point => Asks(point).Count).FirstOrDefault() ?? new();
    }

    internal static List<object?> Asks(Dictionary<string, object?> point) => ListOf(MapOf(point, "select").GetValueOrDefault("exist"));

    private static object? Declared(Dictionary<string, object?> point, string kind, string name) =>
        ListOf(MapOf(point, "args").GetValueOrDefault(kind)).Find(arg => name.Equals(Member(arg, "name")));

    internal static string WireOf(object arg, string name) => Member(arg, "orig") as string ?? name;

    private Dictionary<string, object?> Tags(int n) =>
        TextsOf(Complete.GetValueOrDefault("item")).Where(path => path.StartsWith("header:", StringComparison.Ordinal))
            .ToDictionary(path => path[7..], _ => (object?)("\"tag-" + n + "\""));

    // What the API answers, where the case does not say it: a part with values for the
    // completion to list, which a link's bytes are answered with in part.
    protected override Dictionary<string, object?> Reply(Dictionary<string, object?> req, Dictionary<string, object?> res, Got got)
    {
        var record = res.GetValueOrDefault("record");
        if (record == null && (res.GetValueOrDefault("status") ?? res.GetValueOrDefault("body")) != null)
        {
            return res;
        }
        var op = (string)req["op"]!;
        if ("leg" == op)
        {
            return Map(("headers", Tags(Asked)));
        }
        var role = "ask" == op ? "part" : op;
        var index = (int)Count(req.GetValueOrDefault("part"));
        var point = PointOf(role, "open" == role ? Opening : ArgsOf(role, index));
        var headers = MapOf(res, "headers");
        switch (role)
        {
            case "open":
                Uploads++;
                Entries = new();
                Made = null;
                Record = RecordOf(Entity, Case, "up-" + Uploads, record);
                return Recorded(point, Record, headers);
            case "load":
                Record = Merged(Opening, RecordOf(Entity, Case, Record!.GetValueOrDefault(Field), record));
                return Recorded(point, Record, headers);
            case "complete":
                var other = Complete.GetValueOrDefault("entity") as string;
                Made = (Dictionary<string, object?>)Changed(other == null ? Merged(Record, Map(("title", "finished")))
                    : Map((KeyOf(other).Field, "made-1"), ("title", "finished")), record ?? Map())!;
                return Merged(res, Recorded(point, Made, headers));
            case "held":
                return Recorded(point, record ?? ListOf(res.GetValueOrDefault("parts")).Select(Listed).ToList(), headers);
            case "part":
                return Answered(op, point, index);
            default:
                return Recorded(point, Record, headers);
        }
    }

    // The API lists its parts in records of its own, with their tags bare of quotes. It
    // gives the number of each only where the completion lists nothing.
    private object? Listed(object? n)
    {
        var index = (int)Count(n);
        if (!Complete.ContainsKey("list"))
        {
            return Map(("no", ValuesOf(index)["number"]));
        }
        var entry = Entries[index];
        return Unquoted(entry is Dictionary<string, object?> ? entry : Map(("tag", entry)));
    }

    internal static object? Unquoted(object? node) => node switch
    {
        Dictionary<string, object?> held => held.ToDictionary(one => one.Key, one => Unquoted(one.Value)),
        string text => text.Replace("\"", ""),
        _ => node,
    };

    // States a link for a part's bytes where the model says that a record has it.
    internal static void Linked(string entity, Dictionary<string, object?> record, object? links, string url)
    {
        var slot = MapOf(MapOf(FactsOf(entity), "part"), "bytes")["slot"];
        var link = ListOf(links).First(one => "write".Equals(Member(one, "dir")) && slot!.Equals(Member(one, "slot")));
        TestRunner.Place(record, (string)Member(link, "url")!, url, true);
        if (Member(link, "expires") is string expires)
        {
            TestRunner.Place(record, expires,
                DateTimeOffset.UtcNow.AddHours(1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture), true);
        }
    }

    private Dictionary<string, object?> Answered(string op, Dictionary<string, object?> point, int index)
    {
        var n = ++Asked;
        var own = 0 == Complete.Count && !Part.ContainsKey("entity");
        var record = Merged(own ? Record : Map(("id", "part-" + n)), Map(("note", "n" + n)));
        var item = Complete.GetValueOrDefault("item");
        foreach (var path in TextsOf(item).Where(path => "id" != path && !path.Contains('{') && !path.Contains(':')))
        {
            TestRunner.Place(record, path, "value-" + n, true);
        }
        var (headers, values) = (Tags(n), ValuesOf(index));
        object? At(object? path) => path is string text && text.StartsWith("header:", StringComparison.Ordinal) ? headers[text[7..]]
            : ValueOf((string)path!, values, record);
        while (Entries.Count <= index)
        {
            Entries.Add(null);
        }
        Entries[index] = item == null ? Merged(record) : item is string ? At(item)
            : Merged(item).ToDictionary(one => one.Key, one => At(one.Value));
        Made = own ? record : Made;
        if ("ask" == op)
        {
            Url = Origins["far"] + "/parts/" + n + "?sig=" + Signature(n);
            Linked(Entity, record, point["links"], Url);
        }
        return Recorded(point, record, headers);
    }
}
