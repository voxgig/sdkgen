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
        public readonly OptionSlot Set = new() { Slot = SIZE + 2 };
        public readonly OptionSlot AllowMethod = new()
        {
            Slot = SIZE + 3, Derive = options => AllowSet(Given(options, OPTION["allow.method"])),
        };
        public readonly OptionSlot AllowOp = new()
        {
            Slot = SIZE + 4, Derive = options => AllowSet(Given(options, OPTION["allow.op"])),
        };
        // A base the caller gave wins over a point's servers; its variables fill theirs.
        public readonly OptionSlot Server = new()
        {
            Slot = SIZE + 5, Derive = options => new Dictionary<string, object?>
            {
                ["base"] = true, ["variable"] = Given(options, OPTION["server.variable"]),
            },
        };

        internal Derived() { }
    }

    public static readonly Derived DERIVED = new();

    // The slot of a scheme's kind that carries its credential. Basic's password
    // is its `pass` slot, and a signing key's secret its `secret` slot.
    private static readonly Dictionary<string, string> CREDENTIAL_SLOT = new()
    {
        ["apikey"] = "key", ["bearer"] = "token", ["basic"] = "user", ["hmac"] = "id",
        ["client"] = "token", ["refresh"] = "token",
    };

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
        object? options = ctx?.Options ?? client?.Options();
        return null != entry.Derive ? entry.Derive(options)
            : entry is not OptionEntry option ? null
            : !option.Active ? StructUtils.Clone(option.Default)
            : Given(options, option);
    }

    // The value at an option's path, else the default make-options fills there.
    private static object? Given(object? options, OptionEntry? entry)
    {
        if (null == entry)
        {
            return null;
        }
        var val = Walk(options, entry.Path);
        return null == val && entry.Active ? StructUtils.Clone(entry.Default) : val;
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
        return FeatureOption(ctx, "secrets", "active") is true
            || FeatureOption(ctx, "station", "active") is true;
    }

    // A feature's options by the keys its source reads, a dotted key as a map
    // member, wherever the records place them.
    public static Dictionary<string, object?> FeatureOptions(Context? ctx, string name)
    {
        var out_ = Prop(Option(ctx, OPTION["feature"]), name) is IDictionary given
            ? Plain(given) : new Dictionary<string, object?>();
        if (FEATURE.TryGetValue(name, out var own))
        {
            var prefix = Path("feature") + "." + name + ".";
            // Every path a key replaces goes before any key is placed: a key may be another's path.
            foreach (var kv in own)
            {
                var at = kv.Value.Path;
                if (at.StartsWith(prefix, StringComparison.Ordinal) && at != prefix + kv.Key)
                {
                    out_ = Without(out_, at.Substring(prefix.Length).Split('.'), 0);
                }
            }
            foreach (var kv in own)
            {
                var val = Option(ctx, kv.Value);
                if (null != val)
                {
                    out_ = Within(out_, kv.Key.Split('.'), 0, val);
                }
            }
        }
        return out_;
    }

    // A copy of a map without the value at a path, and without a map that held only it.
    private static Dictionary<string, object?> Without(Dictionary<string, object?> map, string[] keys, int at)
    {
        var key = keys[at];
        if (!map.TryGetValue(key, out var inner))
        {
            return map;
        }
        var out_ = new Dictionary<string, object?>(map);
        if (at == keys.Length - 1)
        {
            out_.Remove(key);
        }
        else if (inner is IDictionary dict)
        {
            var rest = Without(Plain(dict), keys, at + 1);
            if (0 == rest.Count)
            {
                out_.Remove(key);
            }
            else
            {
                out_[key] = rest;
            }
        }
        else
        {
            return map;
        }
        return out_;
    }

    // A copy of a map with a value at a path, making the maps on the way.
    private static Dictionary<string, object?> Within(object? map, string[] keys, int at, object? value)
    {
        var out_ = map is IDictionary dict ? Plain(dict) : new Dictionary<string, object?>();
        var key = keys[at];
        out_[key] = at == keys.Length - 1 ? value : Within(out_.GetValueOrDefault(key), keys, at + 1, value);
        return out_;
    }

    // Each option read once at its path, or its default where it is off, then the derived values.
    internal static object?[] MakeOptionTable(Dictionary<string, object?> opts, List<string> featureorder,
        bool testmode, object? set, HashSet<string> allowmethod, HashSet<string> allowop,
        Dictionary<string, object?> server)
    {
        var table = new object?[SIZE + 6];
        foreach (var entry in ENTRIES)
        {
            table[entry.Slot] = entry.Active ? Walk(opts, entry.Path) : StructUtils.Clone(entry.Default);
        }
        table[DERIVED.FeatureOrder.Slot] = featureorder;
        table[DERIVED.TestMode.Slot] = testmode;
        table[DERIVED.Set.Slot] = set;
        table[DERIVED.AllowMethod.Slot] = allowmethod;
        table[DERIVED.AllowOp.Slot] = allowop;
        table[DERIVED.Server.Slot] = server;
        return table;
    }

    // A refusal before validation: its code, the path, and the words that follow it.
    internal sealed record Refused(string Code, string At, string Text);

    // The refusal for the deepest path a caller set in a former form or path, or
    // at all where retired or unused, the first by id of paths as deep. A path
    // an active option lists as its former one stays moved.
    internal static Refused? RefusedOption(Dictionary<string, object?> opts)
    {
        Refused? refused = null;
        bool Deeper(string at) => null == refused || Depth(refused.At) < Depth(at);
        foreach (var entry in ENTRIES)
        {
            var earlier = entry.Earlier;
            if (null != earlier && Deeper(earlier.At) && Has(opts, earlier.At) &&
                Former(Walk(opts, earlier.At), earlier.At, earlier.From))
            {
                refused = new Refused(earlier.Code, earlier.At, earlier.Text);
            }
            foreach (var at in entry.Was)
            {
                if (entry.Active && Deeper(at) && Has(opts, at))
                {
                    refused = new Refused("option_moved", at, "has moved: set " + MovedTo(at) + " instead");
                }
            }
            if (null != entry.Retired && Deeper(entry.Path) && Has(opts, entry.Path))
            {
                refused = new Refused("option_retired", entry.Path, "is retired: " + entry.Retired);
            }
            if (null == entry.Unused)
            {
                continue;
            }
            foreach (var at in entry.Was.Prepend(entry.Path))
            {
                if (Deeper(at) && Has(opts, at) && !ENTRIES.Any(e => e.Active && e.Was.Contains(at)))
                {
                    refused = new Refused("option_unused", at, "is not used: " + entry.Unused);
                }
            }
        }
        return refused;
    }

    private static int Depth(string path) => path.Split('.').Length;

    // A value of the kind an option's former form took. A map where the options
    // now sit beneath the same path is the former form only with a key of its own.
    private static bool Former(object? value, string at, string from)
    {
        if (KindOf(value) != from)
        {
            return false;
        }
        if ("map" != from)
        {
            return true;
        }
        var keys = ENTRIES.Where(entry => entry.Active && entry.Path.StartsWith(at + ".", StringComparison.Ordinal))
            .Select(entry => entry.Path.Substring(at.Length + 1).Split('.')[0]).ToHashSet();
        return 0 == keys.Count || ((IDictionary)value!).Keys.Cast<object?>()
            .Any(key => !keys.Contains(Convert.ToString(key, System.Globalization.CultureInfo.InvariantCulture) ?? ""));
    }

    // Where an option set at a former path is set now: each option that names it.
    private static string MovedTo(string at) =>
        string.Join(" or ", ENTRIES.Where(entry => entry.Active && entry.Was.Contains(at))
            .Select(entry => entry.Path).OrderBy(path => path, StringComparer.Ordinal));

    // A value's kind as the table's former forms name it.
    public static string KindOf(object? value) => value switch
    {
        null => "null",
        string => "string",
        bool => "boolean",
        IDictionary => "map",
        IList => "list",
        sbyte or byte or short or ushort or int or uint or long or ulong or float or double or decimal => "number",
        _ => "other",
    };

    // The client's set of schemes, none where auth is off; DeclaredSet either way.
    public static Dictionary<string, object?>? AuthSet(Context? ctx) =>
        Option(ctx, OPTION["auth.active"]) is false ? null : DeclaredSet(ctx);

    public static Dictionary<string, object?>? DeclaredSet(Context? ctx) =>
        Option(ctx, DERIVED.Set) as Dictionary<string, object?>
            ?? Helpers.ToMapAny((Prop(ctx?.Config, "sets") as IList)?.Cast<object?>().FirstOrDefault());

    // A set's schemes.
    public static List<Dictionary<string, object?>> SetSchemes(object? set) =>
        (Prop(set, "scheme") as IList)?.Cast<object?>().Select(Helpers.ToMapAny)
            .OfType<Dictionary<string, object?>>().ToList() ?? new List<Dictionary<string, object?>>();

    // A credential's value: what the secrets feature resolved, else the option's.
    public static object? HeldOption(Context? ctx, string? id)
    {
        if (null == id)
        {
            return null;
        }
        var held = ctx?.Client?._secrets?.Invoke(id);
        return !string.IsNullOrEmpty(held) ? held : Option(ctx, OPTION[id]);
    }

    // The id of the option a slot of a scheme reads; the credential's slot by default.
    public static string? SlotId(Dictionary<string, object?>? scheme, string? slot = null)
    {
        var name = slot ?? (Prop(scheme, "kind") is string kind && CREDENTIAL_SLOT.TryGetValue(kind, out var s)
            ? s : null);
        return null == name ? null : Prop(Prop(scheme, "slot"), name) as string;
    }

    // Unused here, kept for a project's own code: the set's first scheme, a slot's option.
    public static Dictionary<string, object?>? AuthScheme(Context? ctx) =>
        Option(ctx, OPTION["auth.active"]) is false ? null : DeclaredScheme(ctx);

    public static Dictionary<string, object?>? DeclaredScheme(Context? ctx)
    {
        var first = SetSchemes(DeclaredSet(ctx)).FirstOrDefault();
        return (Prop(ctx?.Config, "schemes") as IList)?.Cast<object?>().Select(Helpers.ToMapAny)
            .FirstOrDefault(s => null != s && Equals(Prop(first, "name"), Prop(s, "name"))) ?? first;
    }

    public static object? SlotOption(Context? ctx, Dictionary<string, object?>? scheme, string? slot = null)
    {
        var id = SlotId(scheme, slot);
        return null == id ? null : Option(ctx, OPTION[id]);
    }

    // The names an allow option lists, matched in any case.
    public static HashSet<string> AllowSet(object? list)
    {
        var out_ = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (list is IList names)
        {
            foreach (var name in names)
            {
                var trimmed = (name as string)?.Trim();
                if (!string.IsNullOrEmpty(trimmed))
                {
                    out_.Add(trimmed);
                }
            }
        }
        return out_;
    }

    // An allow list as a refusal names it: its entries joined by commas.
    public static string ListText(object? value) =>
        value is IList list ? string.Join(",", list.Cast<object?>().Select(item => Convert.ToString(item, System.Globalization.CultureInfo.InvariantCulture) ?? ""))
            : Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture) ?? "";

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
            out_[Convert.ToString(kv.Key, System.Globalization.CultureInfo.InvariantCulture) ?? ""] = kv.Value;
        }
        return out_;
    }
}
