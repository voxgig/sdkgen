// ProjectName SDK utility: ring - a value that a program gives and that holds
// itself, which struct's Clone follows without end.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // A value nested deeper than this is read again by a walk that remembers
    // where it has been.
    private const int RingDepth = 64;

    // A value's own copy: its maps and lists anew, all else as it is. One that
    // holds itself gets a copy that does so in the same places.
    internal static object? OwnCopy(object? value) => CopyIn(value,
        Deeper(value, RingDepth) ? new Dictionary<object, object>(ReferenceEqualityComparer.Instance) : null);

    private static object? CopyIn(object? value, Dictionary<object, object>? made)
    {
        var held = value is Circle circle ? circle.Form ?? circle : value;
        if (held is not (Dictionary<string, object?> or List<object?>))
        {
            return held;
        }
        if (made != null && made.TryGetValue(held, out var met))
        {
            return met;
        }
        if (held is Dictionary<string, object?> map)
        {
            var names = new Dictionary<string, object?>(map.Count);
            made?.Add(held, names);
            foreach (var kv in map)
            {
                names[kv.Key] = CopyIn(kv.Value, made);
            }
            return names;
        }
        var items = new List<object?>();
        made?.Add(held, items);
        foreach (var item in (List<object?>)held)
        {
            items.Add(CopyIn(item, made));
        }
        return items;
    }

    // The dotted place where a value first meets one that holds it. Null where
    // none does.
    internal static string? RingAt(object? value) => Deeper(value, RingDepth)
        ? RingIn(value, new Dictionary<object, bool>(ReferenceEqualityComparer.Instance)) : null;

    // The values a walk has met: true while it is within one, false from then on.
    private static string? RingIn(object? value, Dictionary<object, bool> met)
    {
        if (value is Circle)
        {
            return "";
        }
        if (value is not (Dictionary<string, object?> or List<object?>))
        {
            return null;
        }
        if (met.TryGetValue(value, out var within))
        {
            return within ? "" : null;
        }
        met[value] = true;
        foreach (var (name, item) in ItemsOf(value))
        {
            if (RingIn(item, met) is { } at)
            {
                return "" == at ? name : name + "." + at;
            }
        }
        met[value] = false;
        return null;
    }

    private static bool Deeper(object? value, int levels)
    {
        if (value is Dictionary<string, object?> map)
        {
            foreach (var kv in map)
            {
                if (0 == levels || Deeper(kv.Value, levels - 1))
                {
                    return true;
                }
            }
        }
        else if (value is List<object?> list)
        {
            foreach (var item in list)
            {
                if (0 == levels || Deeper(item, levels - 1))
                {
                    return true;
                }
            }
        }
        return value is Circle;
    }
}
