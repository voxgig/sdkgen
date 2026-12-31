// ProjectName SDK utility: param - resolve a parameter value from the
// request/entity state (reqmatch, match, reqdata, data), honouring point
// aliases.

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static object? ParamUtil(Context ctx, ParamDef paramdef)
    {
        var key = paramdef.Name ?? "";

        var akey = ParamAlias(ctx.Point, key);
        if (ctx.Spec != null && akey != "" &&
            StructUtils.GetProp(ctx.Reqmatch, key) == null && StructUtils.GetProp(ctx.Match, key) == null)
        {
            ctx.Spec.Alias[akey] = key;
        }

        return ParamValue(ctx, ctx.Point, key);
    }

    // The name a point gives a parameter in the call, if it renames it.
    private static string ParamAlias(Dictionary<string, object?>? point, string key)
    {
        if (point != null)
        {
            var alias = Helpers.ToMapAny(StructUtils.GetProp(point, "alias"));
            if (alias != null && StructUtils.GetProp(alias, key) is string ak)
            {
                return ak;
            }
        }
        return "";
    }

    // The name a call gives an argument: the model's, unless only the other is given.
    private static string GivenName(Context ctx, string name, string other)
    {
        bool Gives(string key) => new[] { ctx.Reqmatch, ctx.Reqdata, ctx.Match, ctx.Data }
            .Any(held => StructUtils.GetProp(held, key) != null);
        return "" != other && !Gives(name) && Gives(other) ? other : name;
    }

    // The value the call or its entity gives a point's parameter, under its
    // name or the point's alias for it, else the client's default for a
    // declared one.
    internal static object? ParamValue(Context ctx, Dictionary<string, object?>? point, string key)
    {
        var akey = ParamAlias(point, key);

        var val = StructUtils.GetProp(ctx.Reqmatch, key);

        val ??= Plain(StructUtils.GetProp(ctx.Match, key));

        if (val == null && akey != "")
        {
            val = StructUtils.GetProp(ctx.Reqmatch, akey);
        }

        val ??= StructUtils.GetProp(ctx.Reqdata, key);

        val ??= Plain(StructUtils.GetProp(ctx.Data, key));

        if (val == null && akey != "")
        {
            val = StructUtils.GetProp(ctx.Reqdata, akey);
            val ??= Plain(StructUtils.GetProp(ctx.Data, akey));
        }

        if (val == null)
        {
            foreach (var pd in ParamDef.List(point))
            {
                if (key == pd.Name)
                {
                    val = ParamDefault(ctx, key, pd.Orig);
                    break;
                }
            }
        }

        return val;
    }

    // The client's params option for a parameter, under the model's name for
    // it, else the API's.
    internal static object? ParamDefault(Context ctx, string name, string? orig = null)
    {
        var defaults = SdkOption.Option(ctx, SdkOption.OPTION["params"]);

        var val = StructUtils.GetProp(defaults, name);

        if (val == null && !string.IsNullOrEmpty(orig))
        {
            val = StructUtils.GetProp(defaults, orig);
        }

        return val;
    }

    // A model-names table beside the config it came from.
    private sealed record ModelNameMemo(
        Dictionary<string, object?> Config, Dictionary<string, List<string>> Names);

    private static volatile ModelNameMemo? modelNamesLast;

    // The model's names for each name the API gives a path parameter, sorted,
    // from every point the config declares. Derived once per config.
    private static Dictionary<string, List<string>> ModelNames(Dictionary<string, object?>? config)
    {
        var last = modelNamesLast;
        if (config != null && last != null && ReferenceEquals(last.Config, config))
        {
            return last.Names;
        }

        var found = new Dictionary<string, SortedSet<string>>();
        var entities = StructUtils.GetProp(config, "entity") as Dictionary<string, object?>;
        foreach (var entity in entities?.Values ?? Enumerable.Empty<object?>())
        {
            var ops = StructUtils.GetProp(entity, "op") as Dictionary<string, object?>;
            foreach (var op in ops?.Values ?? Enumerable.Empty<object?>())
            {
                var points = StructUtils.GetProp(op, "points") as List<object?>;
                foreach (var point in points ?? Enumerable.Empty<object?>())
                {
                    foreach (var pd in ParamDef.List(Helpers.ToMapAny(point)))
                    {
                        if (pd.Name is string name && name != "" &&
                            pd.Orig is string orig && orig != "")
                        {
                            if (!found.TryGetValue(orig, out var named))
                            {
                                named = new SortedSet<string>(StringComparer.Ordinal);
                                found[orig] = named;
                            }
                            named.Add(name);
                        }
                    }
                }
            }
        }

        var names = found.ToDictionary(kv => kv.Key, kv => kv.Value.ToList());
        if (config != null)
        {
            modelNamesLast = new ModelNameMemo(config, names);
        }
        return names;
    }

    // The client's params option for a placeholder of a direct call's path,
    // which has no point to name its parameter: under the first model name the
    // API's name stands for, in sorted order, that the option holds, else the
    // API's.
    private static object? DirectDefault(Context ctx, string name)
    {
        if (ModelNames(ctx.Config).TryGetValue(name, out var models))
        {
            foreach (var model in models)
            {
                var val = ParamDefault(ctx, model);
                if (val != null)
                {
                    return val;
                }
            }
        }
        return ParamDefault(ctx, name);
    }

    // The names of the {name} placeholders in a text, in order.
    internal static List<string> PathNames(object? text) =>
        PlaceholderRe.Matches(text as string ?? "").Select(found => found.Value[1..^1]).ToList();

    // A direct call's path parameters: the call's own, and the client's params
    // option for each other placeholder its path names.
    internal static Dictionary<string, object?> DirectParams(
        Context ctx, string path, Dictionary<string, object?>? given)
    {
        var result = given == null
            ? new Dictionary<string, object?>()
            : new Dictionary<string, object?>(given);

        foreach (var name in PathNames(path))
        {
            if (!result.TryGetValue(name, out var have) || have == null)
            {
                var val = DirectDefault(ctx, name);
                if (val != null)
                {
                    result[name] = val;
                }
            }
        }

        return result;
    }

    // The arguments a point declares in one location, query or header, each
    // with the name it travels under, the value this call passes in its match
    // or else its data, and whether the entity's match holds that. It gives one
    // only to a call through a binary handle, which takes none of its own; no
    // stored data gives one.
    internal static List<(string Name, string Wire, object? Val, bool Held)> CallArgs(Context ctx, string kind)
    {
        var args = new List<(string Name, string Wire, object? Val, bool Held)>();
        foreach (var ad in DeclaredArgs(ctx.Point, kind))
        {
            if (ArgText(ad, "name") is not { } name)
            {
                continue;
            }
            var own = StructUtils.GetProp(ctx.Reqmatch, name) ?? StructUtils.GetProp(ctx.Reqdata, name);
            var val = Plain(own ?? HeldArg(ctx, ctx.Point, ad));
            args.Add((name, ArgText(ad, "orig") ?? name, val, own == null && val != null));
        }
        return args;
    }

    internal static List<object?> DeclaredArgs(Dictionary<string, object?>? point, string kind) =>
        point != null && StructUtils.GetPath(point, StructUtils.Jt("args", kind)) is List<object?> defs
            ? defs
            : new List<object?>();

    // The query parameter of a name: the one sent under it, else the one the model calls so.
    internal static object? QueryArg(Dictionary<string, object?>? point, string name)
    {
        var args = DeclaredArgs(point, "query");
        return args.Find(arg => name == ArgText(arg, "orig")) ?? args.Find(arg => name == ArgText(arg, "name"));
    }

    private static string? ArgText(object? arg, string key) =>
        StructUtils.GetProp(arg, key) is string text && text != "" ? text : null;

    // Whether a binary handle, or an upload session, makes the call.
    internal static bool ThroughHandle(Context ctx) => ctx.Ctrl?.Transfer != null;

    // What the entity's match holds for an argument of a call through a
    // handle, by its name or the name it is sent by, unless that is another
    // argument's name.
    private static object? HeldArg(Context ctx, Dictionary<string, object?>? point, object? arg)
    {
        if (!ThroughHandle(ctx))
        {
            return null;
        }
        var orig = ArgText(arg, "orig");
        var val = Plain(StructUtils.GetProp(ctx.Match, ArgText(arg, "name")));
        if (val != null || orig == null ||
            new[] { "params", "query", "header", "cookie" }.Any(kind =>
                DeclaredArgs(point, kind).Any(one => orig == ArgText(one, "name"))))
        {
            return val;
        }
        return Plain(StructUtils.GetProp(ctx.Match, orig));
    }

    // That or, for a query argument, what the client's params option gives.
    internal static object? HandleArg(Context ctx, Dictionary<string, object?>? point, string kind, object? arg)
    {
        var held = HeldArg(ctx, point, arg);
        return held == null && "query" == kind && ThroughHandle(ctx)
            ? ParamDefault(ctx, ArgText(arg, "name") ?? "", ArgText(arg, "orig"))
            : held;
    }
}
