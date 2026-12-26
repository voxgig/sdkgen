// Client-side role/permission enforcement. Before an operation resolves its
// endpoint, the required permission for that entity+operation is checked
// against the permissions the client holds; a disallowed call is
// short-circuited with an `rbac_denied` error (via ctx.Out["point"], which
// MakePoint surfaces) and never touches the network. Required permissions
// come from `rules` (keyed by `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`
// or `*`, most specific first); the default
// when no rule matches is controlled by `deny` (default: allow when
// unspecified). Held permissions are the `permissions` list (a `*` grants
// everything).

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class RbacFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private HashSet<string> _granted = new();
    private readonly object _lock = new();

    // Activity tracking (mirrors the ts client._rbac record).
    public int Allowed;
    public int Denied;
    public Dictionary<string, object?>? Last;

    public RbacFeature()
    {
        Version = "0.0.1";
        Name = "rbac";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);

        _granted = new HashSet<string>();
        foreach (var p in FoptStrList(_options, "permissions") ?? new List<string>())
        {
            _granted.Add(p);
        }
    }

    public override void PrePoint(Context ctx)
    {
        if (!Active)
        {
            return;
        }

        var (required, has) = Required(ctx);
        if (!has)
        {
            // No rule: honour the default policy.
            if (FoptBool(_options, "deny", false))
            {
                Reject(ctx, "<default-deny>");
            }
            return;
        }

        if (_granted.Contains("*") || _granted.Contains(required))
        {
            Track(ctx, required, true);
            return;
        }

        Reject(ctx, required);
    }

    private (string, bool) Required(Context ctx)
    {
        var rules = FoptMap(_options, "rules");
        if (rules == null)
        {
            return ("", false);
        }

        foreach (var key in SdkUtility.OpKeys(ctx))
        {
            if (rules.TryGetValue(key, out var r) && r is string rs)
            {
                return (rs, true);
            }
        }
        return ("", false);
    }

    private void Reject(Context ctx, string required)
    {
        Track(ctx, required, false);

        var err = ctx.MakeError("rbac_denied",
            "Permission \"" + required + "\" required for operation \"" + OpName(ctx) + "\"");

        // Short-circuit endpoint resolution; MakePoint surfaces this error
        // before any network activity.
        ctx.Out["point"] = err;
    }

    private void Track(Context ctx, string required, bool allowed)
    {
        var last = new Dictionary<string, object?>
        {
            ["required"] = required,
            ["allowed"] = allowed,
            ["op"] = ctx.Op?.Name ?? "",
        };
        var action = SdkUtility.OpAction(ctx);
        if (action != null)
        {
            last["action"] = action;
        }
        last = Fclean(ctx, last);

        lock (_lock)
        {
            if (allowed)
            {
                Allowed++;
            }
            else
            {
                Denied++;
            }
            Last = last;
        }
    }

    private static string OpName(Context ctx)
    {
        var name = ctx.Op?.Name ?? "?";
        var action = SdkUtility.OpAction(ctx);
        return action == null ? name : name + ":" + action;
    }
}
