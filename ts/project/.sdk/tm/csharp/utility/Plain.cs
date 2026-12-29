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
    internal static object? Plain(object? value) =>
        PlainIn(value, new Dictionary<object, object?>(ReferenceEqualityComparer.Instance));

    // What holds the content of a body. .NET's writer gives its members instead,
    // or its bytes as base64.
    private static bool IsContent(object? value) =>
        value is byte[] or ReadOnlyMemory<byte> or Memory<byte> or IEnumerable<byte[]> or Stream or HttpContent or BinarySourceBase;

    // The forms hold each value the walk has reached: itself, until its form is
    // known, so that one that holds itself ends the walk.
    private static object? PlainIn(object? value, Dictionary<object, object?> forms)
    {
        if (IsJsonScalar(value) || IsContent(value) || value is Delegate)
        {
            return value;
        }
        if (forms.TryAdd(value, value))
        {
            forms[value] = FormOf(value, forms);
        }
        return forms[value];
    }

    private static object? FormOf(object value, Dictionary<object, object?> forms)
    {
        switch (value)
        {
            case Dictionary<string, object?> map:
                return PlainMap(map, forms);
            case List<object?> list:
                return PlainList(list, forms);
            case HttpMethod or StringBuilder:
                return value.ToString();
            case BigInteger number:
                return NativeOf(JsonSerializer.Deserialize<JsonElement>(number.ToString(CultureInfo.InvariantCulture)));
            case HttpHeaders headers:
                return headers.ToDictionary(kv => kv.Key, kv => (object?)string.Join(", ", kv.Value));
            case NameValueCollection named:
                return named.AllKeys.ToDictionary(name => name ?? "", name => OneOrAll(named.GetValues(name) ?? Array.Empty<string>()));
            case IEntity entity:
                return PlainIn(entity.Data(), forms);
            case ITuple tuple:
                return Enumerable.Range(0, tuple.Length).Select(i => PlainIn(tuple[i], forms)).ToList();
            case IEnumerable items when !Attribute.IsDefined(value.GetType(), typeof(JsonConverterAttribute)):
                return HoldsNames(value) ? PlainNamed(items, forms)
                    : (object)items.Cast<object?>().Select(item => PlainIn(item, forms)).ToList();
            default:
                return Written(value);
        }
    }

    private static object PlainMap(Dictionary<string, object?> map, Dictionary<object, object?> forms)
    {
        Dictionary<string, object?>? changed = null;
        foreach (var kv in map)
        {
            // A list of a raw body's bytes would be one of numbers.
            var item = RawBody == kv.Key && kv.Value is IEnumerable<byte> ? kv.Value : PlainIn(kv.Value, forms);
            if (!ReferenceEquals(item, kv.Value))
            {
                changed ??= new Dictionary<string, object?>(map, map.Comparer);
                changed[kv.Key] = item;
            }
        }
        return changed ?? map;
    }

    private static object PlainList(List<object?> list, Dictionary<object, object?> forms)
    {
        List<object?>? changed = null;
        for (var i = 0; i < list.Count; i++)
        {
            var item = PlainIn(list[i], forms);
            if (!ReferenceEquals(item, list[i]))
            {
                changed ??= new List<object?>(list);
                changed[i] = item;
            }
        }
        return changed ?? list;
    }

    private static Dictionary<string, object?> PlainNamed(IEnumerable entries, Dictionary<object, object?> forms)
    {
        var map = new Dictionary<string, object?>();
        foreach (var entry in entries)
        {
            if (PairOf(entry) is { } pair)
            {
                map[NameOf(pair.Name)] = PlainIn(pair.Held, forms);
            }
        }
        return map;
    }

    private static object? Written(object value)
    {
        try
        {
            return NativeOf(JsonSerializer.SerializeToElement(value, value.GetType(), PlainForm));
        }
        catch (Exception)
        {
            return value;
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
            SimpleItems(value).Select(item => StructUtils.Stringify(item)));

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

    // Whether a plain value is of one of JSON's own types.
    private static bool HasForm(object? value) =>
        IsJsonScalar(value) || value is Dictionary<string, object?> or List<object?> or JsonElement;

    private static string Formless(object value, string at = "", bool loop = false) =>
        "request body: the value" + ("" == at ? "" : " of \"" + at + "\"") +
        " has no JSON form (" + (loop ? "a circular reference" : value.GetType()) + ")";

    // A plain body's JSON text. An ArgumentException names the first value JSON has no form for.
    internal static string JsonBody(object? value)
    {
        RefuseFormless(value, "", null);
        return StructUtils.Jsonify(value, 0);
    }

    // The values a walk is inside: one met again holds itself.
    private sealed class Above(object held, Above? next)
    {
        public bool Holds(object value) => ReferenceEquals(held, value) || (next?.Holds(value) ?? false);
    }

    // The writer gives bytes within a body as base64 text.
    private static void RefuseFormless(object? value, string at, Above? above)
    {
        if (IsJsonScalar(value) || value is byte[] or JsonElement)
        {
            return;
        }
        var loop = above?.Holds(value) ?? false;
        if (loop || value is not (Dictionary<string, object?> or List<object?>))
        {
            throw new ArgumentException(Formless(value, at, loop));
        }

        var within = new Above(value, above);
        var start = "" == at ? "" : at + ".";
        if (value is Dictionary<string, object?> map)
        {
            foreach (var kv in map)
            {
                RefuseFormless(kv.Value, start + kv.Key, within);
            }
            return;
        }
        var i = 0;
        foreach (var item in (List<object?>)value)
        {
            RefuseFormless(item, start + i++, within);
        }
    }
}
