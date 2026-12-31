// ProjectName SDK utility: makeSpec - build the HTTP request spec from the
// resolved point and options.

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Spec MakeSpecUtil(Context ctx)
    {
        if (ctx.Out.TryGetValue("spec", out var outSpec))
        {
            // A PreSpec hook (validate) rejects the operation by placing its
            // error here; the pipeline raises it, and ctx.Spec stays a spec.
            if (outSpec is Exception rejected)
            {
                throw rejected;
            }
            if (outSpec is Spec cached)
            {
                ctx.Spec = cached;
                return cached;
            }
        }

        var point = ctx.Point;
        var utility = ctx.Utility!;

        var basev = SpecBase(ctx);
        var prefix = SdkOption.Option(ctx, SdkOption.OPTION["path.prefix"]) as string ?? "";
        var suffix = SdkOption.Option(ctx, SdkOption.OPTION["path.suffix"]) as string ?? "";

        var parts = StructUtils.GetProp(point, "parts") as List<object?>;

        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = basev,
            ["prefix"] = prefix,
            ["parts"] = parts,
            ["suffix"] = suffix,
            ["step"] = "start",
        });

        ctx.Spec.Method = utility.PrepareMethod(ctx);

        // null-safe: an op outside the convention resolves NO method (see
        // PrepareMethod), which the allow list can never contain.
        if (!SdkOption.Allows(SdkOption.Option(ctx, SdkOption.DERIVED.AllowMethod), ctx.Spec.Method))
        {
            var allowMethod = SdkOption.ListText(SdkOption.Option(ctx, SdkOption.OPTION["allow.method"]));
            throw ctx.MakeError("spec_method_allow",
                "Method \"" + ctx.Spec.Method + "\" not allowed by SDK option " +
                SdkOption.Path("allow.method") + " value: \"" + allowMethod + "\"");
        }

        ctx.Spec.Params = utility.PrepareParams(ctx);
        ctx.Spec.Query = utility.PrepareQuery(ctx);
        ctx.Spec.Headers = utility.PrepareHeaders(ctx);

        // A call's accept names one declared response type, and wins over the client's.
        if (ctx.Ctrl?.Accept is string want)
        {
            var accept = ChosenMedia(point, want);
            if (null == accept)
            {
                var declared = string.Join(", ", DeclaredMedia(point));
                throw ctx.MakeError("spec_accept_undeclared", "Accept \"" + want +
                    "\" is not a response type operation \"" + ctx.Op.Name + "\" declares (declared: " +
                    ("" == declared ? "none" : declared) + ").");
            }
            foreach (var key in ctx.Spec.Headers.Keys.Where(k => "accept" == k.ToLowerInvariant()).ToList())
            {
                ctx.Spec.Headers.Remove(key);
            }
            ctx.Spec.Headers["accept"] = accept;
        }

        if ("graphql" == StructUtils.GetProp(point, "kind") as string)
        {
            // GraphQL addresses one endpoint: no path parts, no query
            // string, and the body carries the operation. PrepareBody is
            // skipped deliberately — it builds only a REST body,
            // whereas every GraphQL op posts one, including
            // load/list/remove.
            ctx.Spec.Body = utility.GraphqlBody(ctx);
            ctx.Spec.Path = "";
            // PrepareQuery already copied the op's match arguments into the
            // query string. Those same values are bound as operation
            // variables, so leaving them would send /graphql?id=i1.
            ctx.Spec.Query = new Dictionary<string, object?>();
            ctx.Spec.Headers["content-type"] = GraphqlContentType;
        }
        else
        {
            ctx.Spec.Body = utility.PrepareBody(ctx);
            ctx.Spec.Path = utility.PreparePath(ctx);
        }

        if (ctx.Ctrl.Explain != null)
        {
            ctx.Ctrl.Explain["spec"] = ctx.Spec;
        }

        // Whatever PrepareAuth sets in the query, under whichever name, is a
        // credential, and so is what the caller sends under a scheme's name.
        var query = new Dictionary<string, object?>(ctx.Spec.Query);

        var spec = utility.PrepareAuth(ctx);

        var names = CredentialNames(ctx, ConfigSets(ctx));
        spec.AuthQuery = spec.Query
            .Where(e => !query.TryGetValue(e.Key, out var was) || !Equals(was, e.Value) ||
                names.Contains(Placed("query", e.Key)))
            .Select(e => e.Key)
            .ToList();

        ctx.Spec = spec;
        return spec;
    }

    // An operation that declares servers goes to the first, unless the caller
    // gave a base; any other goes to the client's base.
    private static string SpecBase(Context ctx)
    {
        var server = StructUtils.GetProp(ctx.Point, "servers") is List<object?> servers && 0 < servers.Count
            ? servers[0] : null;
        var given = StructUtils.GetProp(SdkOption.Option(ctx, SdkOption.DERIVED.Server), "base");
        if (null == server || given is not false)
        {
            return SdkOption.Option(ctx, SdkOption.OPTION["base"]) as string ?? "";
        }
        var filled = ServerUrl(ctx, server);
        if (0 < filled.Missing.Count)
        {
            var template = StructUtils.GetProp(server, "template") as string;
            throw ctx.MakeError("server_var_required", "The server variable '" + filled.Missing[0] +
                "' is required: operation \"" + (ctx.Op?.Name ?? "_") + "\" is sent to " +
                (string.IsNullOrEmpty(template) ? StructUtils.GetProp(server, "url") : template) +
                ", which has no default for it. Pass it in the SDK option " +
                SdkOption.Path("server.variable") + ".");
        }
        return filled.Url;
    }
}
