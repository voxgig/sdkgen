package SCALAPACKAGE.feature

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core.{Context, Helpers, SdkClient}
import SCALAPACKAGE.utility.Transfer

// Audit trail. Emits a structured record for every operation — who (actor),
// what (entity + op), the outcome, and a correlation id — suitable for
// compliance logging. Records accumulate on the feature (bounded by `max`,
// default 1000) and, when a `sink` callback is supplied, are also pushed to
// it (e.g. to forward to a SIEM). The actor is the per-call ctrl actor,
// falling back to the options `actor`, then "anonymous". Each operation is
// audited exactly once (the per-context marker in ctx.out prevents a
// PreDone + PreUnexpected double-log). Timestamps use the injectable `now`
// clock so tests stay deterministic.
class AuditFeature extends BaseFeature("audit", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  // Activity tracking (mirrors the ts client._audit record).
  private val lock = new Object()
  private var seq: Int = 0
  var records: JList[JMap[String, Object]] = new ArrayList[JMap[String, Object]]()

  private val AUDIT_SEEN_KEY = "audit_seen"

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
    this.seq = 0
  }

  override def preDone(ctx: Context): Unit = {
    // Outcome reflects the actual result; a non-2xx reaches PreDone before
    // the pipeline errors.
    var outcome = "error"
    if (ctx.result != null && ctx.result.ok && ctx.result.err == null) {
      outcome = "ok"
    }
    emit(ctx, outcome)
  }

  override def preUnexpected(ctx: Context): Unit = {
    emit(ctx, "error")
  }

  private def emit(ctx: Context, outcome: String): Unit = {
    if (!this.active) {
      return
    }

    // One record per operation (PreDone + a following PreUnexpected on a
    // failure must not double-log).
    if (java.lang.Boolean.TRUE == ctx.out.get(AUDIT_SEEN_KEY)) {
      return
    }
    ctx.out.put(AUDIT_SEEN_KEY, java.lang.Boolean.TRUE)

    var actor = "anonymous"
    val optActor = FeatureOptions.foptStr(this.options, "actor", "")
    if (!"".equals(optActor)) {
      actor = optActor
    }
    if (ctx.ctrl != null && ctx.ctrl.actor != null && !"".equals(ctx.ctrl.actor)) {
      actor = ctx.ctrl.actor
    }

    var entity = "_"
    var opname = "_"
    if (ctx.op != null) {
      entity = ctx.op.entity
      opname = ctx.op.name
    }

    val raw = new LinkedHashMap[String, Object]()
    raw.put("ts", java.lang.Long.valueOf(FeatureOptions.foptNow(this.options).getAsLong()))
    raw.put("actor", actor)
    raw.put("entity", entity)
    raw.put("op", opname)
    raw.put("outcome", outcome)
    raw.put("correlationId", ctx.id)
    if (ctx.result != null) {
      raw.put("status", java.lang.Integer.valueOf(ctx.result.status))
    }
    val action = Helpers.opAction(ctx)
    if (action != null) raw.put("action", action)
    val moved = Transfer.moved(ctx)
    if (moved != null) {
      raw.put("slot", moved._1)
      if (moved._3 < 0) raw.put("streamed", java.lang.Boolean.TRUE)
      else raw.put("bytes", java.lang.Long.valueOf(moved._3))
    }
    // The sequence number is taken with the append, so the records stay in
    // its order when requests run at once.
    val record = lock.synchronized {
      this.seq += 1
      val numbered = new LinkedHashMap[String, Object]()
      numbered.put("seq", java.lang.Integer.valueOf(this.seq))
      numbered.putAll(raw)
      val cleaned =
        if (ctx.utility == null || ctx.utility.clean == null) numbered
        else {
          val out = Helpers.toMapAny(ctx.utility.clean(ctx, numbered))
          if (out == null) numbered else out
        }
      this.records.add(cleaned)
      val max = Math.max(0, FeatureOptions.foptInt(this.options, "max", 1000))
      while (this.records.size() > max) {
        this.records.remove(0)
      }
      cleaned
    }

    this.options.get("sink") match {
      case c: java.util.function.Consumer[_] =>
        // A failing sink never changes the operation's outcome.
        try {
          c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(record)
        } catch {
          case _: Exception =>
        }
      case _ =>
    }
  }
}
