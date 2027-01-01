package KOTLINPACKAGE.feature

import java.util.function.Consumer

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.opFileKey

// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. The clock is
// injectable (`now`) for deterministic tests.
class MetricsFeature : BaseFeature("metrics", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null

  // Aggregates (mirrors the ts client._metrics record), changed under the lock.
  private val lock = Any()
  var total = MetricsBucket()
  var ops: MutableMap<String, MetricsBucket> = linkedMapOf()

  class MetricsBucket {
    var count = 0
    var ok = 0
    var err = 0
    var totalMs = 0L
    var maxMs = 0L
    // Bytes a file transfer moved, from the first transfer this bucket saw.
    var bytes: MutableMap<String, Any?>? = null
    // Transfers that went by a link, from the first one.
    var via: MutableMap<String, Any?>? = null

    fun record(): MutableMap<String, Any?> {
      val out: MutableMap<String, Any?> =
        linkedMapOf("count" to count, "ok" to ok, "err" to err, "totalMs" to totalMs, "maxMs" to maxMs)
      bytes?.let { out["bytes"] = LinkedHashMap(it) }
      via?.let { out["via"] = LinkedHashMap(it) }
      return out
    }
  }

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    this.total = MetricsBucket()
    this.ops = linkedMapOf()
  }

  override fun prePoint(ctx: Context) {
    if (!this.active) {
      return
    }
    ctx.out[METRICS_START_KEY] = FeatureOptions.foptNow(this.options).getAsLong()
  }

  override fun preDone(ctx: Context) {
    val result = ctx.result
    record(ctx, result != null && result.ok && result.err == null)
  }

  override fun preUnexpected(ctx: Context) {
    record(ctx, false)
  }

  private fun record(ctx: Context, ok: Boolean) {
    // Record once per operation: the missing start marker makes a second
    // call (PreDone followed by PreUnexpected on failure) a no-op.
    val startRaw = ctx.out[METRICS_START_KEY]
    if (startRaw !is Long) {
      return
    }
    ctx.out.remove(METRICS_START_KEY)
    val start = startRaw

    var dur = FeatureOptions.foptNow(this.options).getAsLong() - start
    if (dur < 0) {
      dur = 0
    }

    val key = opFileKey(ctx)
    val moved = KOTLINPACKAGE.utility.Transfer.moved(ctx)
    val sink = this.options?.get("sink")

    val counted = synchronized(this.lock) {
      var op = this.ops[key]
      if (op == null) {
        op = MetricsBucket()
        this.ops[key] = op
      }

      bump(this.total, ok, dur)
      bump(op, ok, dur)

      if (moved != null && moved["bytes"] is Number) {
        count(this.total, moved)
        count(op, moved)
      }
      if ("link" == moved?.get("via")) {
        linked(this.total)
        linked(op)
      }

      if (sink is Consumer<*>) Pair(this.total.record(), records()) else null
    }

    if (counted != null) {
      @Suppress("UNCHECKED_CAST")
      val counters = counters(ctx, counted.first, counted.second)
      // A failing sink never changes the operation's outcome.
      try {
        (sink as Consumer<MutableMap<String, Any?>>).accept(counters)
      } catch (e: Exception) {
      }
    }
  }

  private fun count(bucket: MetricsBucket, moved: Map<String, Any?>) {
    val bytes = bucket.bytes ?: linkedMapOf<String, Any?>("read" to 0L, "written" to 0L)
    bucket.bytes = bytes
    val way = if ("read" == moved["direction"]) "read" else "written"
    bytes[way] = (bytes[way] as Number).toLong() + (moved["bytes"] as Number).toLong()
  }

  private fun linked(bucket: MetricsBucket) {
    val via = bucket.via ?: linkedMapOf<String, Any?>("link" to 0L)
    bucket.via = via
    via["link"] = (via["link"] as Number).toLong() + 1
  }

  // records copies the counters, under the lock, for a sink to read.
  private fun records(): Map<String, MutableMap<String, Any?>> {
    val out = linkedMapOf<String, MutableMap<String, Any?>>()
    for ((k, b) in this.ops) {
      out[k] = b.record()
    }
    return out
  }

  // Each bucket is cleaned on its own, so a sensitive word in an operation
  // name cannot mask the counters filed under it.
  private fun counters(
    ctx: Context,
    total: MutableMap<String, Any?>,
    records: Map<String, MutableMap<String, Any?>>,
  ): MutableMap<String, Any?> {
    val cleaned = { b: MutableMap<String, Any?> -> Helpers.toMapAny(ctx.utility?.clean?.invoke(ctx, b)) ?: b }
    val ops = linkedMapOf<String, Any?>()
    for ((k, b) in records) {
      ops[k] = cleaned(b)
    }
    return linkedMapOf("total" to cleaned(total), "ops" to ops)
  }

  private fun bump(bucket: MetricsBucket, ok: Boolean, dur: Long) {
    bucket.count++
    if (ok) {
      bucket.ok++
    } else {
      bucket.err++
    }
    bucket.totalMs += dur
    if (dur > bucket.maxMs) {
      bucket.maxMs = dur
    }
  }

  companion object {
    private const val METRICS_START_KEY = "metrics_start"
  }
}
