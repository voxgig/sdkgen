// ProjectName SDK - one entry of a point's args.params.

namespace ProjectNameSdk;

public sealed record ParamDef(
    string? Name,
    string? Orig = null,
    string? Type = null,
    string? Kind = null,
    bool Reqd = false,
    object? Example = null)
{
    // One entry of a point's args.params; null for one that is not a map.
    public static ParamDef? Of(object? entry)
    {
        if (entry is not Dictionary<string, object?> m)
        {
            return null;
        }
        return new ParamDef(
            m.GetValueOrDefault("name") as string,
            m.GetValueOrDefault("orig") as string,
            m.GetValueOrDefault("type") as string,
            m.GetValueOrDefault("kind") as string,
            m.GetValueOrDefault("reqd") is true,
            m.GetValueOrDefault("example"));
    }

    // A point's args.params as records: the one place the map form becomes them.
    public static System.Collections.Generic.List<ParamDef> List(Dictionary<string, object?>? point)
    {
        var defs = new System.Collections.Generic.List<ParamDef>();
        if (point?.GetValueOrDefault("args") is Dictionary<string, object?> args &&
            args.GetValueOrDefault("params") is System.Collections.Generic.List<object?> entries)
        {
            foreach (var entry in entries)
            {
                if (Of(entry) is ParamDef pd)
                {
                    defs.Add(pd);
                }
            }
        }
        return defs;
    }
}
