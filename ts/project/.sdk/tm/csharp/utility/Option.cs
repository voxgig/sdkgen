// ProjectName SDK utility: option - a client's options, read through the
// table make-options builds.

using System.Collections;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static class SdkOption
{
    // An id this SDK has no option for reads as null, as an absent key does in ts.
    public sealed class OptionById
    {
        private readonly IReadOnlyDictionary<string, OptionEntry> _byId;

        internal OptionById(IReadOnlyDictionary<string, OptionEntry> byId)
        {
            _byId = byId;
        }

        public OptionEntry? this[string id] => _byId.TryGetValue(id, out var entry) ? entry : null;
    }

    public static readonly OptionById OPTION = new(SdkSchema.Option);

    // Each option in slot order, then what make-options derives, in the slots after.
    public static readonly IReadOnlyList<OptionEntry> ENTRIES =
        SdkSchema.Option.Values.OrderBy(entry => entry.Slot).ToList();

    private static readonly int SIZE = ENTRIES.Count;

    // What make-options derives, each in its own slot.
    public sealed class Derived
    {
        public readonly OptionSlot FeatureOrder = new() { Slot = SIZE };
        public readonly OptionSlot TestMode = new() { Slot = SIZE + 1 };
        public readonly OptionSlot Scheme = new() { Slot = SIZE + 2 };
        public readonly OptionSlot AllowMethod = new()
        {
            Slot = SIZE + 3, Derive = options => AllowSet(Walk(options, Path("allow.method"))),
        };
        public readonly OptionSlot AllowOp = new()
        {
            Slot = SIZE + 4, Derive = options => AllowSet(Walk(options, Path("allow.op"))),
        };

        internal Derived() { }
    }

    public static readonly Derived DERIVED = new();

    // Each feature's options by the key its source reads.
    private static readonly Dictionary<string, Dictionary<string, OptionEntry>> FEATURE = ByFeature();

    // The active options by the path a caller sets them at.
    private static readonly Dictionary<string, OptionEntry> AT =
        ENTRIES.Where(entry => entry.Active).GroupBy(entry => entry.Path)
            .ToDictionary(group => group.Key, group => group.Last());

    private static Dictionary<string, Dictionary<string, OptionEntry>> ByFeature()
    {
        var out_ = new Dictionary<string, Dictionary<string, OptionEntry>>();
        foreach (var entry in ENTRIES)
        {
            if (null != entry.Feature && null != entry.Key)
            {
                if (!out_.TryGetValue(entry.Feature, out var own))
                {
                    own = out_[entry.Feature] = new Dictionary<string, OptionEntry>();
                }
                own[entry.Key] = entry;
            }
        }
        return out_;
    }

    // The path a caller sets an option at, by its id.
    public static string Path(string id) => OPTION[id]?.Path ?? id;

    // An option's value, from the table the client's context carries.
    public static object? Option(Context? ctx, OptionSlot? entry)
    {
        if (null == entry)
        {
            return null;
        }
        var table = ctx?.Optable;
        return null != table ? table[entry.Slot] : Untabled(ctx, entry);
    }

    // A context built by hand has no table: its options map is read as
    // make-options would read it, else its client's table, else its client's options.
    private static object? Untabled(Context? ctx, OptionSlot entry)
    {
        var client = ctx?.Client;
        var root = client?.GetRootCtx();
        if (null == ctx?.Options && null != root?.Optable)
        {
            return root.Optable[entry.Slot];
        }
        object? options = ctx?.Options ?? client?.OptionsMap();
        return null != entry.Derive ? entry.Derive(options)
            : entry is not OptionEntry option ? null
            : !option.Active ? StructUtils.Clone(option.Default)
            : Walk(options, option.Path);
    }

    public static object? ConfigOption(Context? ctx, OptionEntry? entry)
    {
        return null == entry ? null : Walk(Prop(ctx?.Config, "options"), entry.Path);
    }

    // The option a caller sets at a path, as the config's `needs` names it.
    public static object? OptionAt(Context? ctx, string path)
    {
        return Option(ctx, AT.TryGetValue(path, out var entry) ? entry : null);
    }

    // A feature's option by the key its source reads. The feature need not be
    // in this SDK: one supplied by `extend` has only its place in the feature map.
    public static object? FeatureOption(Context? ctx, string name, string key)
    {
        if (FEATURE.TryGetValue(name, out var own) && own.TryGetValue(key, out var entry))
        {
            return Option(ctx, entry);
        }
        return Prop(Prop(Option(ctx, OPTION["feature"]), name), key);
    }

    public static string FeaturePath(string name, string key)
    {
        return FEATURE.TryGetValue(name, out var own) && own.TryGetValue(key, out var entry)
            ? entry.Path : Path("feature") + "." + name + "." + key;
    }

    // One predicate for the constructor's credential check and the mark a call carries.
    public static bool SecretsActive(Context? ctx)
    {
        return FeatureOption(ctx, "secrets", "active") is true;
    }

    // A feature's options in the shape its own model declares, wherever a project sets them.
    public static Dictionary<string, object?> FeatureOptions(Context? ctx, string name)
    {
        var out_ = Prop(Option(ctx, OPTION["feature"]), name) is IDictionary given
            ? Plain(given) : new Dictionary<string, object?>();
        if (FEATURE.TryGetValue(name, out var own))
        {
            var prefix = Path("feature") + "." + name + ".";
            // Every moved key goes before any is restored, since options may swap paths.
            foreach (var kv in own)
            {
                var at = kv.Value.Path;
                if (at.StartsWith(prefix, StringComparison.Ordinal) && at != prefix + kv.Key)
                {
                    out_.Remove(at.Substring(prefix.Length).Split('.')[0]);
                }
            }
            foreach (var kv in own)
            {
                var val = Option(ctx, kv.Value);
                if (null != val)
                {
                    out_[kv.Key] = val;
                }
            }
        }
        return out_;
    }

    // Each option read once at its path, or its default where it is off, then the derived values.
    internal static object?[] MakeOptionTable(Dictionary<string, object?> opts, List<string> featureorder,
        bool testmode, object? scheme, HashSet<string> allowmethod, HashSet<string> allowop)
    {
        var table = new object?[SIZE + 5];
        foreach (var entry in ENTRIES)
        {
            table[entry.Slot] = entry.Active ? Walk(opts, entry.Path) : StructUtils.Clone(entry.Default);
        }
        table[DERIVED.FeatureOrder.Slot] = featureorder;
        table[DERIVED.TestMode.Slot] = testmode;
        table[DERIVED.Scheme.Slot] = scheme;
        table[DERIVED.AllowMethod.Slot] = allowmethod;
        table[DERIVED.AllowOp.Slot] = allowop;
        return table;
    }

    internal sealed record Refused(OptionEntry Entry, string At, bool Moved);

    // Where a caller set a moved or retired option: the first, by id.
    internal static Refused? RefusedOption(Dictionary<string, object?> opts)
    {
        foreach (var entry in ENTRIES)
        {
            foreach (var at in entry.Was)
            {
                if (Has(opts, at))
                {
                    return new Refused(entry, at, true);
                }
            }
            if (null != entry.Retired && Has(opts, entry.Path))
            {
                return new Refused(entry, entry.Path, false);
            }
        }
        return null;
    }

    // The names a comma-separated allow option lists, matched in any case.
    public static HashSet<string> AllowSet(object? list)
    {
        var out_ = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (list is string names)
        {
            foreach (var name in names.Split(','))
            {
                var trimmed = name.Trim();
                if ("" != trimmed)
                {
                    out_.Add(trimmed);
                }
            }
        }
        return out_;
    }

    public static bool Allows(object? set, object? item)
    {
        return item is string name && set is HashSet<string> names && names.Contains(name);
    }

    // A value at a dotted path through nested maps; null where any step is not a map.
    public static object? Walk(object? map, string path)
    {
        var node = map;
        foreach (var key in path.Split('.'))
        {
            if (node is not IDictionary)
            {
                return null;
            }
            node = Prop(node, key);
        }
        return node;
    }

    // Whether a path is set, to null as well, which a read alone cannot tell from absent.
    internal static bool Has(object? map, string path)
    {
        var dot = path.LastIndexOf('.');
        var parent = dot < 0 ? map : Walk(map, path.Substring(0, dot));
        var key = path.Substring(dot + 1);
        return parent is IDictionary dict && dict.Contains(key);
    }

    private static object? Prop(object? map, string key)
    {
        return map is Dictionary<string, object?> m ? m.GetValueOrDefault(key)
            : map is IDictionary dict && dict.Contains(key) ? dict[key] : null;
    }

    private static Dictionary<string, object?> Plain(IDictionary dict)
    {
        var out_ = new Dictionary<string, object?>();
        foreach (DictionaryEntry kv in dict)
        {
            out_[Convert.ToString(kv.Key) ?? ""] = kv.Value;
        }
        return out_;
    }
}
