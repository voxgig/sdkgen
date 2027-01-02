// What a shared case of the binary feature writes as data, and how what is sent
// differs from it.

using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ProjectNameSdk.Test;

// A request as the transport of a case has it.
internal sealed record Got(string Url, string Method, Dictionary<string, object?> Headers, byte[] Body);

internal static class CorpusCase
{
    internal static readonly Dictionary<string, object?> Origins = Map(("api", "https://api.example.test"),
        ("far", "https://files.example.test"), ("other", "https://other.example.test"));

    // What stands for a value that a case says nothing of.
    internal static readonly object Unsaid = new();

    private static readonly byte[] Block =
        Enumerable.Range(0, 65536).Select(i => (byte)(i * 7 + (i >> 8))).ToArray();

    private static readonly Regex Word = new("#([A-Z]+)([0-9]?)");

    // No character is escaped that a secret may hold.
    private static readonly JsonSerializerOptions Plainly =
        new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    internal static Dictionary<string, object?> Map(params (string Name, object? Value)[] pairs) =>
        pairs.ToDictionary(pair => pair.Name, pair => pair.Value);

    internal static Dictionary<string, object?> MapOf(object? node, string name) =>
        Member(node, name) as Dictionary<string, object?> ?? new();

    internal static Dictionary<string, object?> Merged(params object?[] maps)
    {
        var merged = new Dictionary<string, object?>();
        foreach (var (name, value) in maps.OfType<Dictionary<string, object?>>().SelectMany(one => one))
        {
            merged[name] = value;
        }
        return merged;
    }

    internal static List<object?> ListOf(object? node) => node as List<object?> ?? new List<object?>();

    internal static long Count(object? said) =>
        StructRunner.IsNumericValue(said) ? Convert.ToInt64(said, CultureInfo.InvariantCulture) : 0;

    // Each link's own signature, a secret by its length.
    internal static string Signature(int n) => "Zq8tLmW2xYb4Rk0c" + n;

    private static object TimeAs(string form, long at)
    {
        string Text(string pattern, long ms) =>
            DateTimeOffset.FromUnixTimeMilliseconds(ms).ToString(pattern, CultureInfo.InvariantCulture);
        return form switch
        {
            "iso" => Text("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", at),
            "seconds" => at / 1000,
            "millis" => at,
            "local" => Text("yyyy-MM-dd'T'HH:mm:ss", at),
            "offset" => Text("yyyy-MM-dd'T'HH:mm:ss'+02:00'", at + 7200000),
            "http" => Text("r", at),
            _ => throw new ArgumentException("no such form of a time: " + form),
        };
    }

    // A case with each word replaced, as `#SIG1` by the signature of the first link, and
    // `{ in: 60 }` by a time so many seconds from `now`.
    internal static object? FilledIn(object? node, long now, Func<string, int, string?> wordOf)
    {
        if (node is string text)
        {
            return Word.Replace(text, found =>
            {
                var n = "" == found.Groups[2].Value ? 0 : int.Parse(found.Groups[2].Value);
                return ("SIG" == found.Groups[1].Value ? Signature(n) : wordOf(found.Groups[1].Value, n)) ?? found.Value;
            });
        }
        if (node is List<object?> list)
        {
            return list.Select(one => FilledIn(one, now, wordOf)).ToList();
        }
        if (node is not Dictionary<string, object?> held)
        {
            return node;
        }
        if (StructRunner.IsNumericValue(held.GetValueOrDefault("in")))
        {
            return TimeAs(held.GetValueOrDefault("as") as string ?? "iso",
                now + (long)Math.Round(1000 * StructRunner.ToDoubleVal(held["in"])));
        }
        // Two words may stand for the same name: the last says what it holds.
        var made = new Dictionary<string, object?>();
        foreach (var (name, value) in held)
        {
            made[(string)FilledIn(name, now, wordOf)!] = FilledIn(value, now, wordOf);
        }
        return made;
    }

    // Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
    // `from` where and how many, else to the file's end.
    internal static byte[] BytesOf(Dictionary<string, object?> held, object? body)
    {
        if (body is null or string)
        {
            return Encoding.UTF8.GetBytes(body as string ?? "");
        }
        if (body is Dictionary<string, object?> said && said.TryGetValue("json", out var json))
        {
            return Encoding.UTF8.GetBytes(new string(' ', (int)Count(Member(body, "pad"))) + Text(json));
        }
        var from = Count(Member(body, "from"));
        var size = Member(body, "size") is { } many ? Count(many)
            : Count(Member(held.GetValueOrDefault("file"), "size")) - from;
        var bytes = new byte[Math.Max(0, size)];
        for (var i = 0; i < bytes.Length; i++)
        {
            bytes[i] = Block[(from + i) % Block.Length];
        }
        return bytes;
    }

    // A map with what a case states in place of its members, deep within it, where null
    // takes one out.
    internal static object? Changed(object? held, object? given)
    {
        if (given is not Dictionary<string, object?> stated)
        {
            return given;
        }
        var made = Merged(held);
        foreach (var (name, value) in stated)
        {
            made[name] = Changed(made.GetValueOrDefault(name), value);
            if (made[name] == null)
            {
                made.Remove(name);
            }
        }
        return made;
    }

    // What a map, a list or an object of this SDK has by this name, whose first letter
    // is a capital there.
    internal static object? Member(object? node, string name) => node switch
    {
        null => null,
        IDictionary map => map.Contains(name) ? map[name] : null,
        IList list => int.TryParse(name, out var at) && 0 <= at && at < list.Count ? list[at] : null,
        _ => Fields(node).GetValueOrDefault(char.ToUpperInvariant(name[0]) + name.Substring(1)),
    };

    private static Dictionary<string, object?> Fields(object node)
    {
        const BindingFlags shown = BindingFlags.Public | BindingFlags.Instance;
        var fields = node.GetType().GetFields(shown).ToDictionary(field => field.Name, field => field.GetValue(node));
        foreach (var one in node.GetType().GetProperties(shown).Where(one => one.CanRead && 0 == one.GetIndexParameters().Length))
        {
            try
            {
                fields[one.Name] = one.GetValue(node);
            }
            catch (TargetInvocationException)
            {
                fields[one.Name] = null;
            }
        }
        return fields;
    }

    // A value as data: of an object of this SDK its public members.
    private static object? Plain(object? node, HashSet<object> within)
    {
        if (node is null or string or bool || StructRunner.IsNumericValue(node))
        {
            return node is double d && !double.IsFinite(d) ? d.ToString(CultureInfo.InvariantCulture) : node;
        }
        if (node is byte[] bytes)
        {
            return Encoding.Latin1.GetString(bytes);
        }
        var own = (node.GetType().Namespace ?? "").StartsWith("ProjectNameSdk", StringComparison.Ordinal) &&
            node is not (Enum or Delegate);
        if (!own && node is not (IDictionary or IList))
        {
            return node.ToString();
        }
        if (!within.Add(node))
        {
            return null;
        }
        object plain = node switch
        {
            IDictionary map => map.Keys.Cast<object>().ToDictionary(key => key.ToString()!, key => Plain(map[key], within)),
            IList list => list.Cast<object?>().Select(one => Plain(one, within)).ToList(),
            _ => Fields(node).ToDictionary(one => one.Key, one => Plain(one.Value, within)),
        };
        within.Remove(node);
        return plain;
    }

    internal static string Text(object? node) =>
        JsonSerializer.Serialize(Plain(node, new HashSet<object>(ReferenceEqualityComparer.Instance)), Plainly);

    internal static string Quoted(Exception err) =>
        err.Message + "\n" + err + "\n" + (err is ProjectNameError sdk ? Text(sdk.ToRecord()) : "");

    // Whether two values are the same as data, whatever the kind of their numbers.
    private static bool Same(object? got, object? want)
    {
        if (StructRunner.IsNumericValue(got) && StructRunner.IsNumericValue(want))
        {
            return StructRunner.ToDoubleVal(got) == StructRunner.ToDoubleVal(want);
        }
        return (got, want) switch
        {
            (IDictionary a, IDictionary b) => a.Count == b.Count &&
                b.Keys.Cast<string>().All(name => a.Contains(name) && Same(a[name], b[name])),
            (IList a, IList b) => a.Count == b.Count && Enumerable.Range(0, b.Count).All(i => Same(a[i], b[i])),
            _ => Equals(got, want),
        };
    }

    // How a value differs from what a case says of it, if anything: a map names only
    // what the case is about, null is nothing, and `#ANY` is anything else.
    internal static List<string> Differs(object? got, object? want, string at)
    {
        if (ReferenceEquals(Unsaid, want))
        {
            return new();
        }
        if (want is Dictionary<string, object?> or List<object?>)
        {
            var names = want is Dictionary<string, object?> map ? map.Keys.ToList()
                : Enumerable.Range(0, ListOf(want).Count).Select(i => i.ToString()).ToList();
            return names.SelectMany(name => Differs(Member(got, name), Member(want, name), at + "." + name)).ToList();
        }
        return ("#ANY".Equals(want) ? got != null : Same(got, want)) ? new()
            : new() { at + " is " + Text(got) + ", not " + Text(want) };
    }

    // The words that a text does not have in their order, and those it is to lack.
    internal static List<string> Misses(string text, object? has, object? lacks, string at)
    {
        var wrong = new List<string>();
        var from = 0;
        foreach (var word in ListOf(has).Select(AsWritten))
        {
            var found = text.IndexOf(word, from, StringComparison.Ordinal);
            if (found < 0)
            {
                wrong.Add(at + " lacks " + word);
                continue;
            }
            from = found + word.Length;
        }
        wrong.AddRange(ListOf(lacks).Select(word => word!.ToString()!)
            .Where(word => text.Contains(word, StringComparison.Ordinal)).Select(word => at + " has " + word));
        return wrong;
    }

    // The name of a method begins with a capital here, and a client's sources are statics.
    private static string AsWritten(object? word)
    {
        var said = word!.ToString()!.Replace("client.binary.", "BinarySource.");
        return !said.EndsWith("()", StringComparison.Ordinal) || said.Contains(' ') ? said
            : Regex.Replace(said, "[a-z]\\w*\\(\\)\\z", name => char.ToUpperInvariant(name.Value[0]) + name.Value.Substring(1));
    }

    // The answer of an endpoint that has this for its record, where the model takes it from.
    internal static Dictionary<string, object?> Recorded(Dictionary<string, object?> point, object? record,
        Dictionary<string, object?> headers)
    {
        var at = Regex.Match(MapOf(point, "transform").GetValueOrDefault("res") as string ?? "", "^`(body.*)`$");
        var json = new Dictionary<string, object?>();
        TestRunner.Place(json, at.Success ? at.Groups[1].Value : "body", record, true);
        return Map(("headers", Merged(Map(("content-type", "application/json")), headers)),
            ("body", Map(("json", json["body"]))));
    }
}
