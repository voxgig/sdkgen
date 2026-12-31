// ProjectName SDK utility: plain - the forms JSON has for the values a program
// passes, and names with their values from any dictionary.

using System.Collections;
using System.Collections.Concurrent;
using System.Collections.Specialized;
using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Numerics;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;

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

    // It gives an address, a time zone and a BigInteger by their members, or fails at them.
    private sealed class ValueForm<T> : JsonConverter<T>
    {
        public override bool CanConvert(Type typeToConvert) => typeof(T).IsAssignableFrom(typeToConvert);

        public override T Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
            throw new NotSupportedException();

        public override void Write(Utf8JsonWriter writer, T value, JsonSerializerOptions options) =>
            JsonSerializer.Serialize(writer, Plain(value), options);
    }

    private static readonly JsonSerializerOptions PlainForm = new()
    {
        Converters =
        {
            new TupleForm(), new ValueForm<BigInteger>(), new ValueForm<IPAddress>(), new ValueForm<IPEndPoint>(),
            new ValueForm<IPNetwork>(), new ValueForm<TimeZoneInfo>(),
        },
    };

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
    // JSON has no form for stays. So does an object with a text of its own, which
    // a path and a header send. In a body it is its members.
    internal static object? Plain(object? value) => PlainIn(value, new Walk(own => own));

    // The names and values of a record, whatever its own text.
    internal static object? PlainRecord(object? value) => PlainIn(value, new Walk(own => own, value));

    // The data of a call, where a segment of bytes may be a file. In a JSON body
    // it is a list of numbers, as .NET's writer gives it.
    internal static object? DataForm(object? value) => PlainIn(value, new Walk(own => own, value) { Files = true });

    internal static object? BodyForm(object? value) => PlainIn(value, new Walk(null));

    // A value as the server that gets it in a path or a header reads it.
    internal static object? SentForm(object? value) => PlainIn(value, new Walk(OwnText));

    // A whole query, where an object with a text of its own is the names and
    // values it holds, else its text. An item goes out by its own, and under a
    // deepObject so does what is deeper.
    internal static Dictionary<string, object?> QueryForm(object? query, Dictionary<string, object?>? point) =>
        (NameMap(query) ?? new()).ToDictionary(kv => kv.Key, kv => QueryValue(kv.Value,
            "deepObject".Equals(StructUtils.GetProp(QueryArg(point, kv.Key), "style"))));

    private static object? QueryValue(object? value, bool deep)
    {
        if (HasText(value))
        {
            var held = Written(value, new Walk(own => own));
            value = held is Dictionary<string, object?> { Count: > 0 } ? held : OwnText(value);
        }
        object? Item(object? item) => HasText(item) ? OwnText(item) : deep ? SentForm(item) : BodyForm(item);
        return value switch
        {
            Dictionary<string, object?> map => map.ToDictionary(kv => kv.Key, kv => Item(kv.Value)),
            List<object?> list => list.Select(Item).ToList(),
            _ => value,
        };
    }

    // Whether a value is a list that holds no list or map.
    internal static bool IsFlat(object? value) =>
        value is List<object?> list && !list.Any(item => item is List<object?> or Dictionary<string, object?>);

    // An entity's match as given, but in its sent form where a value in it has a
    // text of its own or holds itself.
    internal static object? MatchForm(object? match)
    {
        var walk = new Walk(OwnText);
        var form = PlainIn(match, walk);
        return walk.Owned || 0 < walk.Circles ? form : match;
    }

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
        // What an object with a text of its own becomes. Null for its members.
        internal readonly Func<object, object>? Own;
        // Read for its names, whatever its text.
        internal readonly object? Root;
        internal bool Files;
        internal int Circles;
        internal bool Formless;
        internal bool Owned;

        internal Walk(Func<object, object>? own, object? root = null)
        {
            Own = own;
            Root = root;
        }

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
            case ArraySegment<byte> when walk.Files:
                return value;
            case Dictionary<string, object?> map:
                return PlainMap(map, walk);
            case List<object?> list:
                return PlainList(list, walk);
            case HttpMethod or StringBuilder or IPAddress or IPEndPoint or IPNetwork:
                return value.ToString();
            case TimeZoneInfo zone:
                return zone.Id;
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
                if (walk.Own == null || ReferenceEquals(walk.Root, value) || !HasText(value))
                {
                    return Written(value, walk);
                }
                walk.Owned = true;
                return walk.Own(value);
        }
    }

    // Whether a path, a header and a cookie send what a value's ToString gives.
    internal static bool HasText([NotNullWhen(true)] object? value) =>
        value is not (null or IEnumerable or ITuple or Delegate or Exception or IEntity or Circle) &&
        !IsContent(value) && DeclaresText(value.GetType());

    private static string OwnText(object value) => Convert.ToString(value, CultureInfo.InvariantCulture) ?? "";

    private static readonly ConcurrentDictionary<Type, bool> OwnTexts = new();

    // Whether a type or one below object declares its text, and .NET's JSON writer
    // has no form for it but its members.
    private static bool DeclaresText(Type type) => OwnTexts.GetOrAdd(type, held =>
    {
        var declarer = held.GetMethod("ToString", Type.EmptyTypes)?.DeclaringType;
        return declarer != null && typeof(object) != declarer && typeof(ValueType) != declarer &&
            typeof(Enum) != declarer && !IsPair(held) && !HasCompilerText(held) &&
            InfoOf(held) is null or { Kind: JsonTypeInfoKind.Object };
    });

    // The text the compiler writes for a record or an anonymous object names its
    // members, and has no end where one holds itself.
    internal static bool HasCompilerText(Type type) =>
        type.IsDefined(typeof(CompilerGeneratedAttribute), false) ||
        type.GetMethod("ToString", Type.EmptyTypes)?.IsDefined(typeof(CompilerGeneratedAttribute), false) is true;

    // Null where .NET's JSON writer can't write the type.
    private static JsonTypeInfo? InfoOf(Type type)
    {
        try
        {
            return JsonSerializerOptions.Default.GetTypeInfo(type);
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static readonly ConcurrentDictionary<Type, List<JsonPropertyInfo>> TextMembers = new();

    // The members of a type that may have or hold a text of their own. The others
    // are not read a second time.
    private static List<JsonPropertyInfo> TextMembersOf(Type type) => TextMembers.GetOrAdd(type, held =>
        (InfoOf(held)?.Properties ?? Array.Empty<JsonPropertyInfo>()).Where(member => member.Get != null &&
            member.CustomConverter == null && MayHoldText(member.PropertyType, new HashSet<Type>())).ToList());

    private static bool MayHoldText(Type type, HashSet<Type> met)
    {
        if (typeof(object) == type || type.IsInterface || type.IsAbstract || DeclaresText(type))
        {
            return true;
        }
        var info = InfoOf(type);
        if (info == null || JsonTypeInfoKind.None == info.Kind || !met.Add(type))
        {
            return false;
        }
        var held = type.IsArray ? new[] { type.GetElementType()! } : type.GetGenericArguments();
        return JsonTypeInfoKind.Object != info.Kind && 0 == held.Length ||
            held.Concat(info.Properties.Select(member => member.PropertyType)).Any(one => MayHoldText(one, met));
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
            var form = NativeOf(JsonSerializer.SerializeToElement(value, value.GetType(), PlainForm));
            if (walk.Own != null && form is Dictionary<string, object?> names)
            {
                foreach (var member in TextMembersOf(value.GetType()).Where(member => names.ContainsKey(member.Name)))
                {
                    var inner = new Walk(walk.Own);
                    var held = PlainIn(member.Get!(value), inner);
                    if (inner.Owned)
                    {
                        names[member.Name] = held;
                        walk.Owned = true;
                    }
                }
            }
            return form;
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
        if (item?.GetType() is { } type && IsPair(type))
        {
            return (type.GetProperty("Key")!.GetValue(item), type.GetProperty("Value")!.GetValue(item));
        }
        if (Plain(item) is List<object?> { Count: 2 } pair)
        {
            return (pair[0], pair[1]);
        }
        return null;
    }

    private static bool IsPair(Type type) =>
        type.IsGenericType && typeof(KeyValuePair<,>) == type.GetGenericTypeDefinition();

    private static string NameOf(object? name) =>
        name is Enum ? name.ToString() : StructUtils.Stringify(SentForm(name));

    // Names with their values, from any dictionary, an object or a list of
    // pairs. Null for anything else.
    internal static Dictionary<string, object?>? NameMap(object? value)
    {
        if (value is null or string or byte[] or HttpHeaders or NameValueCollection ||
            value is not IEnumerable items || HoldsNames(value))
        {
            return PlainRecord(value) as Dictionary<string, object?>;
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
    // goes out. A null stays, since it drops the client's header of its name, and
    // so does a value without a text, for the call to refuse.
    internal static Dictionary<string, object?>? HeaderMap(object? value) =>
        NameMap(value)?.ToDictionary(kv => kv.Key, kv => kv.Value == null || Textless(kv.Value, kv.Key) != null
            ? kv.Value : (object?)HeaderText(kv.Key, kv.Value));

    internal static string HeaderText(string name, object? value) =>
        string.Join("cookie".Equals(name, StringComparison.OrdinalIgnoreCase) ? "; " : ",",
            SimpleItems(value).Select(WireText));

    // The text that goes out: a value's own, or the JSON text of a list or a map.
    internal static string WireText(object? value)
    {
        if (value is Dictionary<string, object?> or List<object?>)
        {
            var walk = new Walk(null);
            var form = PlainIn(value, walk);
            return walk.Formless ? "" : StructUtils.Jsonify(form, 0);
        }
        return HasText(value) ? OwnText(value) : FractionText(value) ?? StructUtils.Stringify(value);
    }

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
        "request body: the value" + ("" == at ? "" : " of \"" + at + "\"") + " has no JSON form (" + KindOf(value) + ")";

    private static object KindOf(object value) => value is Circle ? value : value.GetType();

    // What of an argument a path, a query, a header or a cookie has no text for,
    // in the words of the call's refusal. Null where it has one for all of it. An
    // item goes out by its own text, what is deeper as JSON.
    internal static string? Textless(object? given, string name)
    {
        var value = Plain(given);
        return value is Dictionary<string, object?> or List<object?>
            ? ItemsOf(value).Select(item => TextlessItem(item.Held, name + "." + item.Name)).FirstOrDefault(found => found != null)
            : TextlessItem(value, name);
    }

    private static string? TextlessItem(object? value, string at) =>
        !HasText(value) && FirstFormless(BodyForm(value), at) is { } found
            ? "the value of \"" + found.At + "\" has no text (" + KindOf(found.Held) + ")" : null;

    // The items of a map or a list, by the names or the positions they have in it.
    private static IEnumerable<(string Name, object? Held)> ItemsOf(object? value) => value switch
    {
        Dictionary<string, object?> map => map.Select(kv => (kv.Key, kv.Value)),
        List<object?> list => list.Select((item, at) => (at.ToString(CultureInfo.InvariantCulture), item)),
        _ => Enumerable.Empty<(string, object?)>(),
    };

    // The first value that JSON has no form for, by its place.
    private static (string At, object Held)? FirstFormless(object? value, string at)
    {
        if (!HasForm(value) && value is not byte[])
        {
            return (at, value);
        }
        return ItemsOf(value).Select(item => FirstFormless(item.Held, "" == at ? item.Name : at + "." + item.Name))
            .FirstOrDefault(found => found != null);
    }

    // A body's JSON text, or a value that JSON has no form for as a whole, which
    // is the transport's to send where the body is not declared to be JSON. An
    // ArgumentException names the first value JSON has no form for.
    internal static object JsonBody(object? body, bool declared)
    {
        var walk = new Walk(null);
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
        if (FirstFormless(value, at) is { } found)
        {
            throw new ArgumentException(Formless(found.Held, found.At));
        }
    }

    // The fields of a form or a multipart body, or its files, as the values JSON
    // has. A file may hold a stream, which is its encoder's to refuse or to send.
    // An ArgumentException names the first value JSON has no form for.
    internal static Dictionary<string, object?> FormFields(object? given, bool files)
    {
        var fields = new Dictionary<string, object?>();
        foreach (var (name, value) in Helpers.ToMapAny(DataForm(given)) ?? new())
        {
            var list = IsBytes(value) ? null : value as IList;
            var items = list?.Cast<object?>().ToList() ?? new List<object?> { value };
            for (var i = 0; i < items.Count; i++)
            {
                items[i] = IsBytes(items[i]) ? items[i] : BodyForm(items[i]);
                if (!IsBytes(items[i]) && items[i] is not BinarySourceBase && !(files && IsRead(items[i])))
                {
                    RefuseFormless(items[i], list == null ? name : name + "." + i);
                }
            }
            fields[name] = list == null ? items[0] : items;
        }
        return fields;
    }
}
