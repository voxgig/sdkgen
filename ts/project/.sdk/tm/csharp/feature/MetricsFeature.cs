// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone)
// or fails (PreUnexpected); each operation is recorded exactly once (the
// per-context start marker in ctx.Out is consumed on record). The clock is
// injectable (`now`) for deterministic tests.

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class MetricsBucket
{
    public int Count;
    public int Ok;
    public int Err;
    public long TotalMs;
    public long MaxMs;

    // Bytes the file transfers recorded here moved; null until one is.
    public MetricsBytes? Bytes;

    // How many of them a link moved; null until one did.
    public MetricsVia? Via;

    public Dictionary<string, object?> Record()
    {
        var record = new Dictionary<string, object?>
        {
            ["count"] = Count, ["ok"] = Ok, ["err"] = Err, ["totalMs"] = TotalMs, ["maxMs"] = MaxMs,
        };
        if (Bytes != null)
        {
            record["bytes"] = new Dictionary<string, object?> { ["read"] = Bytes.Read, ["written"] = Bytes.Written };
        }
        if (Via != null)
        {
            record["via"] = new Dictionary<string, object?> { ["link"] = Via.Link };
        }
        return record;
    }
}

public class MetricsBytes
{
    public long Read;
    public long Written;
}

public class MetricsVia
{
    public int Link;
}

public class MetricsFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;

    // Aggregates (mirrors the ts client._metrics record), changed under _lock.
    private readonly object _lock = new();
    public MetricsBucket Total = new();
    public Dictionary<string, MetricsBucket> Ops = new();

    private const string StartKey = "metrics_start";

    public MetricsFeature()
    {
        Version = "0.0.1";
        Name = "metrics";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);

        Total = new MetricsBucket();
        Ops = new Dictionary<string, MetricsBucket>();
    }

    public override void PrePoint(Context ctx)
    {
        if (!Active)
        {
            return;
        }
        ctx.Out[StartKey] = FoptNow(_options)();
    }

    public override void PreDone(Context ctx)
    {
        // Classify by the actual result: a 4xx/5xx that flows through still
        // reaches PreDone before the pipeline errors.
        Record(ctx, ctx.Result != null && ctx.Result.Ok && ctx.Result.Err == null);
    }

    public override void PreUnexpected(Context ctx)
    {
        Record(ctx, false);
    }

    private void Record(Context ctx, bool ok)
    {
        // Record once per operation: the missing start marker makes a second
        // call (PreDone followed by PreUnexpected on failure) a no-op.
        if (!ctx.Out.TryGetValue(StartKey, out var raw) || raw is not long start)
        {
            return;
        }
        ctx.Out.Remove(StartKey);

        var dur = FoptNow(_options)() - start;
        if (dur < 0)
        {
            dur = 0;
        }

        var key = SdkUtility.OpFileKey(ctx);
        var moved = SdkUtility.TransferMoved(ctx);
        var sink = Opt(_options, "sink") as Action<Dictionary<string, object?>>;

        Dictionary<string, object?>? total = null;
        var records = new Dictionary<string, Dictionary<string, object?>>();
        lock (_lock)
        {
            if (!Ops.TryGetValue(key, out var op))
            {
                op = new MetricsBucket();
                Ops[key] = op;
            }

            Bump(Total, ok, dur);
            Bump(op, ok, dur);

            // Bytes a file transfer moved, beside the counts; never the bytes.
            if (moved is { Bytes: long count } transfer)
            {
                foreach (var bucket in new[] { Total, op })
                {
                    bucket.Bytes ??= new MetricsBytes();
                    if ("read" == transfer.Direction)
                    {
                        bucket.Bytes.Read += count;
                    }
                    else
                    {
                        bucket.Bytes.Written += count;
                    }
                }
            }
            if ("link" == moved?.Via)
            {
                foreach (var bucket in new[] { Total, op })
                {
                    bucket.Via ??= new MetricsVia();
                    bucket.Via.Link++;
                }
            }

            // The sink reads a copy of the counters.
            if (sink != null)
            {
                total = Total.Record();
                foreach (var entry in Ops)
                {
                    records[entry.Key] = entry.Value.Record();
                }
            }
        }

        if (sink != null && total != null)
        {
            var counters = Counters(ctx, total, records);
            // A failing sink never changes the operation's outcome.
            try
            {
                sink(counters);
            }
            catch (System.Exception)
            {
            }
        }
    }

    // Each bucket is cleaned on its own, so a sensitive word in an operation
    // name cannot mask the counters filed under it.
    private static Dictionary<string, object?> Counters(Context ctx, Dictionary<string, object?> total,
        Dictionary<string, Dictionary<string, object?>> records)
    {
        var ops = new Dictionary<string, object?>();
        foreach (var entry in records)
        {
            ops[entry.Key] = Fclean(ctx, entry.Value);
        }
        return new Dictionary<string, object?> { ["total"] = Fclean(ctx, total), ["ops"] = ops };
    }

    private static void Bump(MetricsBucket bucket, bool ok, long dur)
    {
        bucket.Count++;
        if (ok)
        {
            bucket.Ok++;
        }
        else
        {
            bucket.Err++;
        }
        bucket.TotalMs += dur;
        if (dur > bucket.MaxMs)
        {
            bucket.MaxMs = dur;
        }
    }
}
