package SCALAPACKAGE.feature

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core.{Context, Helpers, SdkClient}
import SCALAPACKAGE.utility.Transfer

// Public per-bucket aggregate (mirrors the java static nested MetricsBucket).
// Tests read `f.total.count`, `bucket.totalMs`, etc.
class MetricsBucket {
  var count: Int = 0
  var ok: Int = 0
  var err: Int = 0
  var totalMs: Long = 0
  var maxMs: Long = 0
  // `{ read, written }`, from the first file transfer recorded here; null before.
  var bytes: JMap[String, Object] = null
  // Transfers that went by a link, from the first one.
  var via: JMap[String, Object] = null

  def record(): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put("count", java.lang.Integer.valueOf(count))
    out.put("ok", java.lang.Integer.valueOf(ok))
    out.put("err", java.lang.Integer.valueOf(err))
    out.put("totalMs", java.lang.Long.valueOf(totalMs))
    out.put("maxMs", java.lang.Long.valueOf(maxMs))
    if (bytes != null) out.put("bytes", new LinkedHashMap[String, Object](bytes))
    if (via != null) out.put("via", new LinkedHashMap[String, Object](via))
    out
  }
}

// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone)
// or fails (PreUnexpected); each operation is recorded exactly once (the
// per-context start marker in ctx.out is consumed on record). The clock is
// injectable (`now`) for deterministic tests.
class MetricsFeature extends BaseFeature("metrics", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  // Aggregates (mirrors the ts client._metrics record), changed under the lock.
  private val lock = new Object()
  var total: MetricsBucket = new MetricsBucket()
  var ops: JMap[String, MetricsBucket] = new LinkedHashMap[String, MetricsBucket]()

  private val METRICS_START_KEY = "metrics_start"

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    this.total = new MetricsBucket()
    this.ops = new LinkedHashMap[String, MetricsBucket]()
  }

  override def prePoint(ctx: Context): Unit = {
    if (!this.active) {
      return
    }
    ctx.out.put(METRICS_START_KEY, java.lang.Long.valueOf(FeatureOptions.foptNow(this.options).getAsLong()))
  }

  override def preDone(ctx: Context): Unit = {
    // Classify by the actual result: a 4xx/5xx that flows through still
    // reaches PreDone before the pipeline errors.
    record(ctx, ctx.result != null && ctx.result.ok && ctx.result.err == null)
  }

  override def preUnexpected(ctx: Context): Unit = {
    record(ctx, false)
  }

  private def record(ctx: Context, ok: Boolean): Unit = {
    // Record once per operation: the missing start marker makes a second
    // call (PreDone followed by PreUnexpected on failure) a no-op.
    val startRaw = ctx.out.get(METRICS_START_KEY)
    startRaw match {
      case _: java.lang.Long =>
      case _ => return
    }
    ctx.out.remove(METRICS_START_KEY)
    val start = startRaw.asInstanceOf[java.lang.Long].longValue()

    var dur = FeatureOptions.foptNow(this.options).getAsLong() - start
    if (dur < 0) {
      dur = 0
    }

    val key = Helpers.opFileKey(ctx)
    // Bytes a file transfer moved, beside the counts; never the bytes.
    val moved = Transfer.moved(ctx)
    val sink = this.options.get("sink")

    val counted = lock.synchronized {
      var op = this.ops.get(key)
      if (op == null) {
        op = new MetricsBucket()
        this.ops.put(key, op)
      }

      bump(this.total, ok, dur)
      bump(op, ok, dur)

      if (moved != null) {
        val way = if ("read" == moved.get("direction")) "read" else "written"
        for (bucket <- Seq(this.total, op)) {
          moved.get("bytes") match {
            case bytes: java.lang.Long =>
              if (bucket.bytes == null) {
                bucket.bytes = new LinkedHashMap[String, Object]()
                bucket.bytes.put("read", java.lang.Long.valueOf(0L))
                bucket.bytes.put("written", java.lang.Long.valueOf(0L))
              }
              add(bucket.bytes, way, bytes.longValue)
            case _ =>
          }
          if ("link" == moved.get("via")) {
            if (bucket.via == null) bucket.via = new LinkedHashMap[String, Object]()
            add(bucket.via, "link", 1L)
          }
        }
      }

      if (sink.isInstanceOf[java.util.function.Consumer[?]]) (this.total.record(), records())
      else null
    }

    sink match {
      case c: java.util.function.Consumer[_] =>
        val sent = counters(ctx, counted._1, counted._2)
        // A failing sink never changes the operation's outcome.
        try {
          c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(sent)
        } catch {
          case _: Exception =>
        }
      case _ =>
    }
  }

  private def add(counts: JMap[String, Object], name: String, more: Long): Unit =
    counts.put(name, java.lang.Long.valueOf(Helpers.toLong(counts.get(name), 0L) + more))

  // records copies the counters, under the lock, for a sink to read.
  private def records(): JMap[String, JMap[String, Object]] = {
    val out = new LinkedHashMap[String, JMap[String, Object]]()
    this.ops.forEach((k, b) => out.put(k, b.record()))
    out
  }

  // Each bucket is cleaned on its own, so a sensitive word in an operation
  // name cannot mask the counters filed under it.
  private def counters(ctx: Context, total: JMap[String, Object],
      records: JMap[String, JMap[String, Object]]): JMap[String, Object] = {
    def cleaned(bucket: JMap[String, Object]): JMap[String, Object] = {
      val out =
        if (ctx.utility == null || ctx.utility.clean == null) null
        else Helpers.toMapAny(ctx.utility.clean(ctx, bucket))
      if (out == null) bucket else out
    }
    val ops = new LinkedHashMap[String, Object]()
    records.forEach((k, b) => ops.put(k, cleaned(b)))
    val out = new LinkedHashMap[String, Object]()
    out.put("total", cleaned(total))
    out.put("ops", ops)
    out
  }

  private def bump(bucket: MetricsBucket, ok: Boolean, dur: Long): Unit = {
    bucket.count += 1
    if (ok) {
      bucket.ok += 1
    } else {
      bucket.err += 1
    }
    bucket.totalMs += dur
    if (dur > bucket.maxMs) {
      bucket.maxMs = dur
    }
  }
}
