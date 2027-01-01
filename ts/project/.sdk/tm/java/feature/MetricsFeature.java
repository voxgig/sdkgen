package JAVAPACKAGE.feature;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.function.Consumer;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.utility.OpKey;

// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone)
// or fails (PreUnexpected); each operation is recorded exactly once (the
// per-context start marker in ctx.out is consumed on record). The clock is
// injectable (`now`) for deterministic tests.
@SuppressWarnings({"unchecked"})
public class MetricsFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Aggregates (mirrors the ts client._metrics record), changed under the lock.
  private final Object lock = new Object();
  public MetricsBucket total = new MetricsBucket();
  public Map<String, MetricsBucket> ops = new LinkedHashMap<>();

  public static class MetricsBucket {
    public int count = 0;
    public int ok = 0;
    public int err = 0;
    public long totalMs = 0;
    public long maxMs = 0;
    // Bytes a file transfer moved, from the first transfer this bucket saw.
    public Map<String, Object> bytes;
    // Transfers that went by a link, from the first one.
    public Map<String, Object> via;

    public Map<String, Object> record() {
      Map<String, Object> out = new LinkedHashMap<>();
      out.put("count", count);
      out.put("ok", ok);
      out.put("err", err);
      out.put("totalMs", totalMs);
      out.put("maxMs", maxMs);
      if (bytes != null) {
        out.put("bytes", new LinkedHashMap<>(bytes));
      }
      if (via != null) {
        out.put("via", new LinkedHashMap<>(via));
      }
      return out;
    }
  }

  private static final String METRICS_START_KEY = "metrics_start";

  public MetricsFeature() {
    super("metrics", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);

    this.total = new MetricsBucket();
    this.ops = new LinkedHashMap<>();
  }

  @Override
  public void prePoint(Context ctx) {
    if (!this.active) {
      return;
    }
    ctx.out.put(METRICS_START_KEY, FeatureOptions.foptNow(this.options).getAsLong());
  }

  @Override
  public void preDone(Context ctx) {
    // Classify by the actual result: a 4xx/5xx that flows through still
    // reaches PreDone before the pipeline errors.
    record(ctx, ctx.result != null && ctx.result.ok && ctx.result.err == null);
  }

  @Override
  public void preUnexpected(Context ctx) {
    record(ctx, false);
  }

  private void record(Context ctx, boolean ok) {
    // Record once per operation: the missing start marker makes a second
    // call (PreDone followed by PreUnexpected on failure) a no-op.
    Object startRaw = ctx.out.get(METRICS_START_KEY);
    if (!(startRaw instanceof Long)) {
      return;
    }
    ctx.out.remove(METRICS_START_KEY);
    long start = (Long) startRaw;

    long dur = FeatureOptions.foptNow(this.options).getAsLong() - start;
    if (dur < 0) {
      dur = 0;
    }

    String key = OpKey.opFileKey(ctx);
    Map<String, Object> moved = JAVAPACKAGE.utility.Transfer.moved(ctx);
    boolean sink = this.options.get("sink") instanceof Consumer;

    Map<String, Object> total = null;
    Map<String, Map<String, Object>> ops = null;
    synchronized (this.lock) {
      MetricsBucket op = this.ops.get(key);
      if (op == null) {
        op = new MetricsBucket();
        this.ops.put(key, op);
      }

      bump(this.total, ok, dur);
      bump(op, ok, dur);

      if (moved != null && moved.get("bytes") instanceof Number) {
        count(this.total, moved);
        count(op, moved);
      }
      if (moved != null && "link".equals(moved.get("via"))) {
        linked(this.total);
        linked(op);
      }

      if (sink) {
        total = this.total.record();
        ops = records();
      }
    }

    if (total != null) {
      Map<String, Object> counters = counters(ctx, total, ops);
      // A failing sink never changes the operation's outcome.
      try {
        ((Consumer<Map<String, Object>>) this.options.get("sink")).accept(counters);
      } catch (RuntimeException e) {
      }
    }
  }

  private static void count(MetricsBucket bucket, Map<String, Object> moved) {
    if (bucket.bytes == null) {
      bucket.bytes = new LinkedHashMap<>();
      bucket.bytes.put("read", 0L);
      bucket.bytes.put("written", 0L);
    }
    String way = "read".equals(moved.get("direction")) ? "read" : "written";
    bucket.bytes.put(way, ((Number) bucket.bytes.get(way)).longValue()
        + ((Number) moved.get("bytes")).longValue());
  }

  private static void linked(MetricsBucket bucket) {
    if (bucket.via == null) {
      bucket.via = new LinkedHashMap<>();
    }
    bucket.via.merge("link", 1L, (held, one) -> ((Number) held).longValue() + 1);
  }

  // records copies the counters, under the lock, for a sink to read.
  private Map<String, Map<String, Object>> records() {
    Map<String, Map<String, Object>> ops = new LinkedHashMap<>();
    for (Map.Entry<String, MetricsBucket> e : this.ops.entrySet()) {
      ops.put(e.getKey(), e.getValue().record());
    }
    return ops;
  }

  // Each bucket is cleaned on its own, so a sensitive word in an operation
  // name cannot mask the counters filed under it.
  private Map<String, Object> counters(Context ctx, Map<String, Object> total,
      Map<String, Map<String, Object>> records) {
    Map<String, Object> ops = new LinkedHashMap<>();
    for (Map.Entry<String, Map<String, Object>> e : records.entrySet()) {
      ops.put(e.getKey(), cleaned(ctx, e.getValue()));
    }
    Map<String, Object> counters = new LinkedHashMap<>();
    counters.put("total", cleaned(ctx, total));
    counters.put("ops", ops);
    return counters;
  }

  private static Map<String, Object> cleaned(Context ctx, Map<String, Object> bucket) {
    if (ctx.utility == null || ctx.utility.clean == null) {
      return bucket;
    }
    Map<String, Object> out = Helpers.toMapAny(ctx.utility.clean.apply(ctx, bucket));
    return out == null ? bucket : out;
  }

  private void bump(MetricsBucket bucket, boolean ok, long dur) {
    bucket.count++;
    if (ok) {
      bucket.ok++;
    }
    else {
      bucket.err++;
    }
    bucket.totalMs += dur;
    if (dur > bucket.maxMs) {
      bucket.maxMs = dur;
    }
  }
}
