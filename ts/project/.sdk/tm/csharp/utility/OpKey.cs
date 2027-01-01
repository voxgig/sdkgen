// ProjectName SDK utility: opKeys - the keys an operation is looked up and
// filed by.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // The custom action a call names: `$action` in its own request argument,
    // never in a response.
    internal static string? OpAction(Context ctx)
    {
        var req = ctx.Op?.Input == "data" ? ctx.Reqdata : ctx.Reqmatch;
        return req != null && req.TryGetValue("$action", out var action) &&
            action is string name && name != "" ? name : null;
    }

    private static Filed OpCalled(Context ctx) =>
        new(ctx.Op?.Name is string opname && opname != "" ? opname : "_", OpAction(ctx));

    // A file that a link moves is filed as its slot's own operation.
    internal static Filed OpFiled(Context ctx) =>
        ctx.Transfer?.GetValueOrDefault("filed") as Filed ?? OpCalled(ctx);

    internal static List<Filed> OpsHeld(Context ctx) => new() { OpCalled(ctx), OpFiled(ctx) };

    internal static List<string> OpKeys(Context ctx) => OpKeys(ctx, OpCalled(ctx));

    internal static List<string> OpKeys(Context ctx, Filed held) => OpKeys(OpEntity(ctx), held);

    // Most specific first: `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
    internal static List<string> OpKeys(string entity, Filed held)
    {
        var baseKey = entity + "." + held.Op;
        return held.Action == null
            ? new List<string> { baseKey, held.Op, "*" }
            : new List<string> { baseKey + ":" + held.Action, baseKey, held.Op, "*" };
    }

    // The name a call is filed under for a consumer to read: the first key,
    // with its action cleaned as the `action` field of a record, so a
    // sensitive key name masks it as well as a registered value.
    internal static string OpFileKey(Context ctx)
    {
        var filed = OpFiled(ctx);
        if (filed.Action == null)
        {
            return OpKeys(ctx, filed)[0];
        }
        var clean = ctx.Utility?.Clean;
        var cleaned = clean?.Invoke(ctx, new Dictionary<string, object?> { ["action"] = filed.Action })
            is Dictionary<string, object?> record && record.TryGetValue("action", out var field) &&
            field is string text ? text : filed.Action;
        return OpKeys(ctx, filed)[1] + ":" + cleaned;
    }

    private static string OpEntity(Context ctx)
    {
        return ctx.Op?.Entity is string opentity && opentity != "" ? opentity
            : ctx.Entity?.GetName() is string entname && entname != "" ? entname
            : "_";
    }
}
