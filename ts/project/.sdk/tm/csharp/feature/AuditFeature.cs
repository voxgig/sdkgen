// Audit trail. Emits a structured record for every operation - who (actor),
// what (entity + op), the outcome, and a correlation id - suitable for
// compliance logging. Records accumulate on the feature (bounded by `max`,
// default 1000) and, when a `sink` callback is supplied, are also pushed to
// it (e.g. to forward to a SIEM). The actor is the per-call ctrl actor,
// falling back to the options `actor`, then "anonymous". Each operation is
// audited exactly once (the per-context marker in ctx.Out prevents a
// PreDone + PreUnexpected double-log). Timestamps use the injectable `now`
// clock so tests stay deterministic.

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class AuditFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;

    // Activity tracking (mirrors the ts client._audit record).
    private readonly object _lock = new();
    private int _seq;
    public List<Dictionary<string, object?>> Records = new();

    private const string SeenKey = "audit_seen";

    public AuditFeature()
    {
        Version = "0.0.1";
        Name = "audit";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);
        _seq = 0;
    }

    public override void PreDone(Context ctx)
    {
        // Outcome reflects the actual result; a non-2xx reaches PreDone
        // before the pipeline errors.
        var outcome = "error";
        if (ctx.Result != null && ctx.Result.Ok && ctx.Result.Err == null)
        {
            outcome = "ok";
        }
        Emit(ctx, outcome);
    }

    public override void PreUnexpected(Context ctx)
    {
        Emit(ctx, "error");
    }

    private void Emit(Context ctx, string outcome)
    {
        if (!Active)
        {
            return;
        }

        // One record per operation (PreDone + a following PreUnexpected on a
        // failure must not double-log).
        if (ctx.Out.TryGetValue(SeenKey, out var seen) && Equals(seen, true))
        {
            return;
        }
        ctx.Out[SeenKey] = true;

        var actor = "anonymous";
        var optActor = FoptStr(_options, "actor", "");
        if (optActor != "")
        {
            actor = optActor;
        }
        if (ctx.Ctrl != null && ctx.Ctrl.Actor != "")
        {
            actor = ctx.Ctrl.Actor;
        }

        var filed = SdkUtility.OpFiled(ctx);
        var record = new Dictionary<string, object?>
        {
            ["seq"] = 0,
            ["ts"] = FoptNow(_options)(),
            ["actor"] = actor,
            ["entity"] = ctx.Op?.Entity ?? "_",
            ["op"] = filed.Op,
            ["outcome"] = outcome,
            ["correlationId"] = ctx.Id,
        };
        if (ctx.Result != null)
        {
            record["status"] = ctx.Result.Status;
        }
        if (filed.Action != null)
        {
            record["action"] = filed.Action;
        }
        if (SdkUtility.TransferMoved(ctx) is { } moved)
        {
            record["slot"] = moved.Slot;
            if (moved.Via != null)
            {
                record["via"] = moved.Via;
            }
            if (moved.Bytes is long count)
            {
                record["bytes"] = count;
            }
            if (moved.Streamed)
            {
                record["streamed"] = true;
            }
        }

        // The sequence number is taken with the append, so the records stay in
        // its order when requests run at once.
        var max = FoptInt(_options, "max", 1000);
        lock (_lock)
        {
            _seq++;
            record["seq"] = _seq;
            record = Fclean(ctx, record);
            Records.Add(record);
            while (Math.Max(0, max) < Records.Count)
            {
                Records.RemoveAt(0);
            }
        }

        if (Opt(_options, "sink") is Action<Dictionary<string, object?>> sink)
        {
            // A failing sink never changes the operation's outcome.
            try
            {
                sink(record);
            }
            catch (System.Exception)
            {
            }
        }
    }
}
