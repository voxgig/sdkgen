// ProjectName SDK utility: binary - the sources a request's binary fields
// carry, lifted out of its data, and the items a form or multipart body sends.

using System.Collections;
using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    private const int BinaryMaxDepth = 32;

    private static readonly JsonSerializerOptions ItemJsonOpts = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    internal sealed record BodyItem(string Name, Dictionary<string, object?> Field, object Value,
        bool Binary);

    internal static bool IsBytes(object? value)
    {
        return value is byte[] or ReadOnlyMemory<byte> or Memory<byte> or ArraySegment<byte>;
    }

    // The size of a value that is bytes, -1 for any other.
    internal static long ByteCount(object? value)
    {
        return value switch
        {
            byte[] bytes => bytes.LongLength,
            ReadOnlyMemory<byte> shared => shared.Length,
            Memory<byte> owned => owned.Length,
            ArraySegment<byte> segment => segment.Count,
            _ => -1,
        };
    }

    // Content read piece by piece. A list of byte arrays is several values.
    internal static bool IsRead(object? value)
    {
        return value is Stream or IEnumerable<byte[]> and not IList;
    }

    internal static byte[] ToBytes(object? value)
    {
        return value switch
        {
            byte[] bytes => bytes,
            ReadOnlyMemory<byte> shared => shared.ToArray(),
            Memory<byte> owned => owned.ToArray(),
            ArraySegment<byte> segment => segment.ToArray(),
            string text => Encoding.UTF8.GetBytes(text),
            _ => Encoding.UTF8.GetBytes(ItemText(value)),
        };
    }

    // A plain value as the text of a form pair or a multipart part.
    internal static string ItemText(object? value)
    {
        return FractionText(value) ?? value switch
        {
            null => "null",
            string text => text,
            bool flag => flag ? "true" : "false",
            double d => d.ToString("R", CultureInfo.InvariantCulture),
            float f => f.ToString("R", CultureInfo.InvariantCulture),
            decimal m => m.ToString(CultureInfo.InvariantCulture),
            IConvertible n when value.GetType().IsPrimitive =>
                n.ToString(CultureInfo.InvariantCulture),
            _ => JsonSerializer.Serialize(value, ItemJsonOpts),
        };
    }

    // The path of the first source anywhere in a value, empty for the value
    // itself, or null.
    internal static string? SourceIn(object? value)
    {
        return SourceAt(value, 0, new HashSet<object>(ReferenceEqualityComparer.Instance));
    }

    private static string? SourceAt(object? value, int depth, HashSet<object> seen)
    {
        if (BinaryMaxDepth <= depth || IsSettled(value))
        {
            return null;
        }
        if (value is BinarySourceBase)
        {
            return "";
        }
        if (IsBytes(value) || value is not (IDictionary or IList) || !seen.Add(value))
        {
            return null;
        }
        if (value is IDictionary dict)
        {
            foreach (DictionaryEntry kv in dict)
            {
                if (SourceAt(kv.Value, depth + 1, seen) is { } found)
                {
                    return Within(Convert.ToString(kv.Key, CultureInfo.InvariantCulture) ?? "", found);
                }
            }
        }
        else if (value is IList list)
        {
            for (var i = 0; i < list.Count; i++)
            {
                if (SourceAt(list[i], depth + 1, seen) is { } found)
                {
                    return Within(i.ToString(CultureInfo.InvariantCulture), found);
                }
            }
        }
        return null;
    }

    private static string Within(string name, string path) => "" == path ? name : name + "." + path;

    // The data keys whose values are file content: a multipart or form body's
    // binary fields, and the whole of a raw body.
    internal static List<string> BinaryNames(object? point)
    {
        var body = StructUtils.GetProp(point, "body");
        var kind = StructUtils.GetProp(body, "kind");
        if ("raw".Equals(kind))
        {
            return new List<string> { RawBody };
        }
        if (("multipart".Equals(kind) || "form".Equals(kind)) &&
            StructUtils.GetProp(body, "fields") is List<object?> fields)
        {
            return fields
                .Where(f => StructUtils.GetProp(f, "binary") is true)
                .Select(f => StructUtils.GetProp(f, "name") as string)
                .OfType<string>()
                .ToList();
        }
        return new List<string>();
    }

    // Moves the values of binary fields out of the request data, before a hook,
    // a transform, validation or clean reads it. A source anywhere else is refused.
    internal static void LiftSources(Context ctx)
    {
        if (ctx.Sources != null)
        {
            return;
        }

        var names = BinaryNames(ctx.Point);
        var lifted = new Dictionary<string, object?>();
        var reqdata = ctx.Reqdata;

        if (names.Exists(reqdata.ContainsKey))
        {
            reqdata = new Dictionary<string, object?>(reqdata);
            foreach (var name in names)
            {
                if (reqdata.Remove(name, out var value))
                {
                    lifted[name] = value;
                }
            }
        }

        var stray = SourceIn(reqdata) ?? SourceIn(ctx.Reqmatch);
        if (stray != null)
        {
            throw ctx.MakeError("binary_source_refused", "A binary source was passed in \"" + stray +
                "\", which is not a field the operation declares binary.");
        }

        ctx.Reqdata = reqdata;
        ctx.Sources = lifted;
    }

    // A response the model declares to be bytes is read only through the
    // entity's binary handle, never into its data.
    internal static void BytesRefused(Context ctx)
    {
        var response = StructUtils.GetProp(ctx.Point, "response");
        if (!"raw".Equals(StructUtils.GetProp(response, "kind")) ||
            StructUtils.GetProp(response, "binary") is not true || ctx.Ctrl.Transfer != null)
        {
            return;
        }
        var action = StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "select"), "$action");
        var call = action == null ? "Binary()" : "Binary(\"" + action + "\")";
        throw ctx.MakeError("binary_sink_required", "Operation \"" + ctx.Op?.Name + "\" on entity \"" +
            ctx.Op?.Entity + "\" answers bytes, which never enter the entity's data: read them with " +
            "entity." + call + ".Bytes().");
    }

    // A value as the pairs that brackets send: a map's under each name, a list's
    // under [] where every item is plain, else under its position. A null sends
    // nothing.
    internal static List<(string Name, object Held)> DeepPairs(string name, object? value)
    {
        var pairs = new List<(string Name, object Held)>();
        if (value is Dictionary<string, object?> or List<object?>)
        {
            var flat = IsFlat(value);
            foreach (var (at, item) in ItemsOf(value))
            {
                pairs.AddRange(DeepPairs(name + "[" + (flat ? "" : at) + "]", item));
            }
        }
        else if (value != null)
        {
            pairs.Add((name, value));
        }
        return pairs;
    }

    // The values a form or multipart body carries, in wire order: the fields the
    // model declares, in its order, then any other key of the data, in code unit
    // order. A list repeats its field per item, or is one value joined by the
    // field's `join`; an absent or null value sends nothing.
    internal static List<BodyItem> BodyItems(object? body, object? data,
        Dictionary<string, object?> lifted)
    {
        var fields = (StructUtils.GetProp(body, "fields") as List<object?> ?? new List<object?>())
            .OfType<Dictionary<string, object?>>()
            .Where(f => f.GetValueOrDefault("name") is string)
            .ToList();
        var declared = fields.Select(f => (string)f["name"]!).ToList();
        var plain = data as Dictionary<string, object?> ?? new Dictionary<string, object?>();

        var names = declared.Where(n => plain.ContainsKey(n) || lifted.ContainsKey(n))
            .Concat(plain.Keys.Where(k => !declared.Contains(k)).OrderBy(k => k, StringComparer.Ordinal))
            .ToList();

        var items = new List<BodyItem>();
        foreach (var name in names)
        {
            var field = fields.Find(f => name == (string)f["name"]!) ??
                new Dictionary<string, object?> { ["name"] = name };
            var value = lifted.TryGetValue(name, out var held) ? held : plain.GetValueOrDefault(name);
            var file = field.GetValueOrDefault("binary") is true;
            if (value == null)
            {
                continue;
            }
            if ("deepObject".Equals(field.GetValueOrDefault("style")))
            {
                var whole = value is IList many && !IsBytes(value) ? many.Cast<object?>().ToList() : value;
                items.AddRange(DeepPairs(name, whole).Select(pair => new BodyItem(pair.Name, field, pair.Held, file)));
            }
            else if (value is IList list && !IsBytes(value))
            {
                var present = list.Cast<object?>().OfType<object>().ToList();
                if (!file && field.GetValueOrDefault("join") is string join)
                {
                    items.Add(new BodyItem(name, field, string.Join(join, present.Select(ItemText)), file));
                }
                else
                {
                    items.AddRange(present.Select(item => new BodyItem(name, field, item, file)));
                }
            }
            else
            {
                items.Add(new BodyItem(name, field, value, file));
            }
        }
        return items;
    }
}
