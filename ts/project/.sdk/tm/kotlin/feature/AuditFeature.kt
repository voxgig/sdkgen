package KOTLINPACKAGE.feature

import java.util.function.Consumer

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.opAction

// Audit trail. Emits a structured record for every operation — who (actor),
// what (entity + op), the outcome, and a correlation id. Records accumulate
// (bounded by `max`, default 1000) and, when a `sink` callback is supplied,
// are also pushed to it. Timestamps use the injectable `now` clock.
@Suppress("UNCHECKED_CAST")
class AuditFeature : BaseFeature("audit", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null

  // Activity tracking (mirrors the ts client._audit record).
  private val lock = Any()
  private var seq = 0
  var records: MutableList<MutableMap<String, Any?>> = mutableListOf()

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
    this.seq = 0
  }

  override fun preDone(ctx: Context) {
    var outcome = "error"
    val result = ctx.result
    if (result != null && result.ok && result.err == null) {
      outcome = "ok"
    }
    emit(ctx, outcome)
  }

  override fun preUnexpected(ctx: Context) {
    emit(ctx, "error")
  }

  private fun emit(ctx: Context, outcome: String) {
    if (!this.active) {
      return
    }

    // One record per operation (PreDone + a following PreUnexpected on a
    // failure must not double-log).
    if (ctx.out[AUDIT_SEEN_KEY] == true) {
      return
    }
    ctx.out[AUDIT_SEEN_KEY] = true

    var actor = "anonymous"
    val optActor = FeatureOptions.foptStr(this.options, "actor", "")
    if ("" != optActor) {
      actor = optActor
    }
    if ("" != ctx.ctrl.actor) {
      actor = ctx.ctrl.actor
    }

    val entity = ctx.op.entity
    val opname = ctx.op.name

    val raw = linkedMapOf<String, Any?>()
    raw["ts"] = FeatureOptions.foptNow(this.options).getAsLong()
    raw["actor"] = actor
    raw["entity"] = entity
    raw["op"] = opname
    raw["outcome"] = outcome
    raw["correlationId"] = ctx.id
    val moved = KOTLINPACKAGE.utility.Transfer.moved(ctx)
    if (moved != null) {
      raw["slot"] = moved["slot"]
      if (moved["bytes"] is Number) raw["bytes"] = moved["bytes"]
      if (true == moved["streamed"]) raw["streamed"] = true
    }
    val result = ctx.result
    if (result != null) {
      raw["status"] = result.status
    }
    val action = opAction(ctx)
    if (action != null) {
      raw["action"] = action
    }
    // The sequence number is taken with the append, so the records stay in
    // its order when requests run at once.
    val record = synchronized(this.lock) {
      this.seq++
      val numbered = linkedMapOf<String, Any?>("seq" to this.seq)
      numbered.putAll(raw)
      val record = Helpers.toMapAny(ctx.utility?.clean?.invoke(ctx, numbered)) ?: numbered
      this.records.add(record)
      val max = maxOf(0, FeatureOptions.foptInt(this.options, "max", 1000))
      while (this.records.size > max) {
        this.records.removeAt(0)
      }
      record
    }

    val sink = this.options?.get("sink")
    if (sink is Consumer<*>) {
      // A failing sink never changes the operation's outcome.
      try {
        (sink as Consumer<MutableMap<String, Any?>>).accept(record)
      } catch (e: Exception) {
      }
    }
  }

  companion object {
    private const val AUDIT_SEEN_KEY = "audit_seen"
  }
}
