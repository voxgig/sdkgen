// ProjectName SDK utility: plain - the forms JSON has for the values a program
// passes, and names with their values from any dictionary.

using System.Collections;
using System.Collections.Specialized;
using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.Net.Http.Headers;
using System.Numerics;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // .NET's JSON writer leaves out what a tuple holds.
    private sealed class TupleForm : JsonConverter<ITuple>
    {
        public override bool CanConvert(Type typeToConvert) => typeof(ITuple).IsAssignableFrom(typeToConvert);

        public override ITuple Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
            throw new NotSupportedException();

        public override void Write(Utf8JsonWriter writer, ITuple value, JsonSerializerOptions options)
        {
            writer.WriteStartArray();
            for (var i = 0; i < value.Length; i++)
            {
                JsonSerializer.Serialize(writer, value[i], options);
            }
            writer.WriteEndArray();
        }
    }

    private static readonly JsonSerializerOptions PlainForm = new() { Converters = { new TupleForm() } };

    // Whether JSON has the value as it is: null, a text, a finite number or a boolean.
    private static bool IsJsonScalar([NotNullWhen(false)] object? value) => value switch
    {
        null or string or bool or int or long or decimal => true,
        double number => double.IsFinite(number),
        float number => float.IsFinite(number),
        uint or ulong or short or ushort or byte or sbyte => true,
        _ => false,
    };

    // A value as the one JSON has for it: a date as ISO 8601 text, a collection
    // or a tuple as a list, a dictionary as a map, any other object as .NET's
    // JSON writer gives it. The same value where nothing in it changes, and one
    // JSON has no form for stays.
    internal static object? Plain(object? value) => PlainIn(value, new Walk());

    // Stands where a value holds itself, so that no later walk runs on and on.
    private sealed class Circle
    {
        internal static readonly Circle Mark = new();

        public override string ToString() => "a circular reference";
    }

    // The forms hold what a walk has reached: the circle until a form is known,
    // and from then on where that form holds a circle, so what the walk gives
    // never outgrows what it was given.
    private sealed class Walk
    {
        internal readonly Dictionary<object, object?> Forms =
            new(ReferenceEqualityComparer.Instance) { [Circle.Mark] = Circle.Mark };
        internal int Circles;
        internal bool Formless;

        // JSON has no form for this one, which stays.
        internal object Leave(object value)
        {
            Formless = true;
            return value;
        }
    }

    // What holds the content of a body. .NET's writer gives its members instead,
    // or its bytes as base64.
    private static bool IsContent(object? value) =>
        value is byte[] or ReadOnlyMemory<byte> or Memory<byte> or IEnumerable<byte[]> or Stream or HttpContent or BinarySourceBase;

    private static object? PlainIn(object? value, Walk walk)
    {
        if (IsSettled(value))
        {
            return value;
        }
        if (walk.Forms.TryGetValue(value, out var met))
        {
            if (ReferenceEquals(Circle.Mark, met))
            {
                walk.Circles++;
                walk.Formless = true;
            }
            return met;
        }
        walk.Forms[value] = Circle.Mark;
        var before = walk.Circles;
        var form = FormOf(value, walk);
        if (before == walk.Circles)
        {
            walk.Forms[value] = form;
        }
        return form;
    }

    // Whether JSON has a value as it is: a scalar, or a few levels of maps and
    // lists of them. Most of a body is that, so a walk does not remember one.
    private static bool IsSettled([NotNullWhen(false)] object? value, int levels = 4)
    {
        if (IsJsonScalar(value))
        {
            return true;
        }
        if (0 < levels && value is Dictionary<string, object?> map)
        {
            foreach (var kv in map)
            {
                if (!IsSettled(kv.Value, levels - 1))
                {
                    return false;
                }
            }
            return true;
        }
        if (0 < levels && value is List<object?> list)
        {
            foreach (var item in list)
            {
                if (!IsSettled(item, levels - 1))
                {
                    return false;
                }
            }
            return true;
        }
        return false;
    }

    private static object? FormOf(object value, Walk walk)
    {
        // The writer gives bytes within a body as base64 text.
        if (IsContent(value) || value is Delegate)
        {
            return value is byte[] ? value : walk.Leave(value);
        }
        switch (value)
        {
            case Dictionary<string, object?> map:
                return PlainMap(map, walk);
            case List<object?> list:
                return PlainList(list, walk);
            case HttpMethod or StringBuilder:
                return value.ToString();
            case BigInteger number:
                return NativeOf(JsonSerializer.Deserialize<JsonElement>(number.ToString(CultureInfo.InvariantCulture)));
            case HttpHeaders headers:
                return headers.ToDictionary(kv => kv.Key, kv => (object?)string.Join(", ", kv.Value));
            case NameValueCollection named:
                return named.AllKeys.ToDictionary(name => name ?? "", name => OneOrAll(named.GetValues(name) ?? Array.Empty<string>()));
            case IEntity entity:
                return PlainIn(entity.Data(), walk);
            case ITuple tuple:
                return Enumerable.Range(0, tuple.Length).Select(i => PlainIn(tuple[i], walk)).ToList();
            case IEnumerable items when !Attribute.IsDefined(value.GetType(), typeof(JsonConverterAttribute)):
                return HoldsNames(value) ? PlainNamed(items, walk)
                    : (object)items.Cast<object?>().Select(item => PlainIn(item, walk)).ToList();
            default:
                return Written(value, walk);
        }
    }

    private static object PlainMap(Dictionary<string, object?> map, Walk walk)
    {
        Dictionary<string, object?>? changed = null;
        foreach (var kv in map)
        {
            // A list of a raw body's bytes would be one of numbers.
            var item = RawBody == kv.Key && kv.Value is IEnumerable<byte> ? kv.Value : PlainIn(kv.Value, walk);
            if (!ReferenceEquals(item, kv.Value))
            {
                changed ??= new Dictionary<string, object?>(map, map.Comparer);
                changed[kv.Key] = item;
            }
        }
        return changed ?? map;
    }

    private static object PlainList(List<object?> list, Walk walk)
    {
        List<object?>? changed = null;
        for (var i = 0; i < list.Count; i++)
        {
            var item = PlainIn(list[i], walk);
            if (!ReferenceEquals(item, list[i]))
            {
                changed ??= new List<object?>(list);
                changed[i] = item;
            }
        }
        return changed ?? list;
    }

    private static Dictionary<string, object?> PlainNamed(IEnumerable entries, Walk walk)
    {
        var map = new Dictionary<string, object?>();
        foreach (var entry in entries)
        {
            if (PairOf(entry) is { } pair)
            {
                map[NameOf(pair.Name)] = PlainIn(pair.Held, walk);
            }
        }
        return map;
    }

    private static object? Written(object value, Walk walk)
    {
        try
        {
            return NativeOf(JsonSerializer.SerializeToElement(value, value.GetType(), PlainForm));
        }
        catch (Exception)
        {
            return walk.Leave(value);
        }
    }

    // As JsonToNative, but a number that a double would round keeps its digits.
    private static object? NativeOf(JsonElement el)
    {
        if (JsonValueKind.Object == el.ValueKind)
        {
            return el.EnumerateObject().ToDictionary(p => p.Name, p => NativeOf(p.Value));
        }
        if (JsonValueKind.Array == el.ValueKind)
        {
            return el.EnumerateArray().Select(NativeOf).ToList();
        }
        if (JsonValueKind.Number != el.ValueKind)
        {
            return JsonToNative(el);
        }
        if (el.TryGetInt64(out var whole))
        {
            return whole;
        }
        if (el.GetRawText() == el.GetDouble().ToString("R", CultureInfo.InvariantCulture))
        {
            return el.GetDouble();
        }
        if (el.TryGetDecimal(out var exact) && el.GetRawText() == exact.ToString(CultureInfo.InvariantCulture))
        {
            return exact;
        }
        return el;
    }

    // Whether the value holds names with their values, as every dictionary does.
    private static bool HoldsNames(object value) => value is IDictionary ||
        value.GetType().GetInterfaces().Where(type => type.IsGenericType).Select(type => type.GetGenericTypeDefinition())
            .Any(form => typeof(IDictionary<,>) == form || typeof(IReadOnlyDictionary<,>) == form);

    // A name with its value: a dictionary's entry, or a tuple or a list of two.
    private static (object? Name, object? Held)? PairOf(object? item)
    {
        if (item is DictionaryEntry entry)
        {
            return (entry.Key, entry.Value);
        }
        var type = item?.GetType();
        if (type != null && type.IsGenericType && typeof(KeyValuePair<,>) == type.GetGenericTypeDefinition())
        {
            return (type.GetProperty("Key")!.GetValue(item), type.GetProperty("Value")!.GetValue(item));
        }
        if (Plain(item) is List<object?> { Count: 2 } pair)
        {
            return (pair[0], pair[1]);
        }
        return null;
    }

    private static string NameOf(object? name) =>
        name is Enum ? name.ToString() : StructUtils.Stringify(Plain(name));

    // Names with their values, from any dictionary, an object or a list of
    // pairs. Null for anything else.
    internal static Dictionary<string, object?>? NameMap(object? value)
    {
        if (value is null or string or byte[] or HttpHeaders or NameValueCollection ||
            value is not IEnumerable items || HoldsNames(value))
        {
            return Plain(value) as Dictionary<string, object?>;
        }
        var held = new Dictionary<string, List<object?>>();
        foreach (var item in items)
        {
            if (PairOf(item) is not { } pair)
            {
                return null;
            }
            var name = NameOf(pair.Name);
            held.TryAdd(name, new List<object?>());
            held[name].Add(Plain(pair.Held));
        }
        return held.ToDictionary(kv => kv.Key, kv => OneOrAll(kv.Value));
    }

    private static object? OneOrAll(IEnumerable<object?> values)
    {
        var list = values.ToList();
        return 1 == list.Count ? list[0] : list;
    }

    // The names and values of a call's own headers, each value as the text that
    // goes out. A null stays, since it drops the client's header of its name.
    internal static Dictionary<string, object?>? HeaderMap(object? value) =>
        NameMap(value)?.ToDictionary(kv => kv.Key, kv => (object?)(kv.Value == null ? null : HeaderText(kv.Key, kv.Value)));

    internal static string HeaderText(string name, object? value) =>
        string.Join("cookie".Equals(name, StringComparison.OrdinalIgnoreCase) ? "; " : ",",
            SimpleItems(value).Select(WireText));

    // The text that goes out.
    internal static string WireText(object? value) => FractionText(value) ?? StructUtils.Stringify(value);

    // A finite double or float as JavaScript writes it: an exponent only below
    // 0.000001 and from 1e21 on. Null for any other value.
    internal static string? FractionText(object? value)
    {
        // A float within an object is JSON's number by now, which may hold an exponent.
        if (value is JsonElement { ValueKind: JsonValueKind.Number } el &&
            el.GetRawText().Contains('e', StringComparison.OrdinalIgnoreCase))
        {
            value = el.GetDouble();
        }
        var text = value switch
        {
            double d when double.IsFinite(d) => d.ToString("R", CultureInfo.InvariantCulture),
            float f when float.IsFinite(f) => f.ToString("R", CultureInfo.InvariantCulture),
            _ => null,
        };
        if (text == null)
        {
            return null;
        }
        var size = Math.Abs(double.Parse(text, CultureInfo.InvariantCulture));
        if (0 == size)
        {
            return "0";
        }
        return size is >= 1e-6 and < 1e21
            ? decimal.Parse(text, NumberStyles.Float, CultureInfo.InvariantCulture).ToString(CultureInfo.InvariantCulture)
            : text.Replace("E-0", "e-").Replace('E', 'e');
    }

    // A raw request's arguments as the pipeline reads them: its headers, query
    // and params as maps, and its path and method as text. The path takes a query
    // given as text. An ArgumentException names an argument that is none of these.
    internal static Dictionary<string, object?> DirectArgs(Dictionary<string, object?>? given)
    {
        var args = given == null ? new Dictionary<string, object?>() : new Dictionary<string, object?>(given);
        var path = Textual(args.GetValueOrDefault("path"));
        var query = args.GetValueOrDefault("query");
        if (query is string or StringBuilder)
        {
            path = WithQuery(path, Textual(query));
            args.Remove("query");
        }
        args["path"] = path;
        if (args.GetValueOrDefault("method") is { } method)
        {
            args["method"] = Textual(method);
        }

        foreach (var name in new[] { "headers", "query", "params" })
        {
            if (args.GetValueOrDefault(name) is { } held)
            {
                args[name] = NameMap(held) ?? throw new ArgumentException(
                    "raw request: \"" + name + "\" takes names with their values, got " + held.GetType());
            }
        }
        return args;
    }

    private static string Textual(object? value) => Convert.ToString(value, CultureInfo.InvariantCulture) ?? "";

    private static string WithQuery(string path, string text)
    {
        var added = text.StartsWith('?') || text.StartsWith('&') ? text[1..] : text;
        if ("" == added)
        {
            return path;
        }
        var (route, query, fragment) = PartUrl(path);
        var join = "" == query ? "?" : query.EndsWith('?') || query.EndsWith('&') ? "" : "&";
        return route + query + join + added + fragment;
    }

    private static string Formless(object value, string at = "") =>
        "request body: the value" + ("" == at ? "" : " of \"" + at + "\"") +
        " has no JSON form (" + (value is Circle ? value : value.GetType()) + ")";

    // A body's JSON text, or a value that JSON has no form for as a whole, which
    // is the transport's to send where the body is not declared to be JSON. An
    // ArgumentException names the first value JSON has no form for.
    internal static object JsonBody(object? body, bool declared)
    {
        var walk = new Walk();
        var value = PlainIn(body, walk);
        if (walk.Formless)
        {
            if (!declared && !HasForm(value) && value is not BinarySourceBase)
            {
                return value;
            }
            RefuseFormless(value, "");
        }
        return StructUtils.Jsonify(value, 0);
    }

    // Whether a plain value is of one of JSON's own types.
    private static bool HasForm([NotNullWhen(false)] object? value) =>
        IsJsonScalar(value) || value is Dictionary<string, object?> or List<object?> or JsonElement;

    private static void RefuseFormless(object? value, string at)
    {
        var start = "" == at ? "" : at + ".";
        if (value is Dictionary<string, object?> map)
        {
            foreach (var kv in map)
            {
                RefuseFormless(kv.Value, start + kv.Key);
            }
        }
        else if (value is List<object?> list)
        {
            for (var i = 0; i < list.Count; i++)
            {
                RefuseFormless(list[i], start + i);
            }
        }
        else if (!HasForm(value) && value is not byte[])
        {
            throw new ArgumentException(Formless(value, at));
        }
    }
}
