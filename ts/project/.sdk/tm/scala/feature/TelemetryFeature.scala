package SCALAPACKAGE.feature

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core.{Context, Helpers, SdkClient}

// Distributed-tracing telemetry. Opens a span per operation (PrePoint),
// propagates trace context to the server as W3C `traceparent` plus
// `X-Trace-Id` / `X-Span-Id` headers (PreRequest), and closes the span on
// completion (PreDone) or failure (PreUnexpected). Each span closes exactly
// once (the per-context marker in ctx.out is consumed on close). Finished
// spans accumulate on the feature; an `exporter` callback, when provided,
// is invoked with each finished span. Trace/span id generation (`idgen`)
// and the clock (`now`) are injectable for deterministic tests.
class TelemetryFeature extends BaseFeature("telemetry", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  // Activity tracking (mirrors the ts client._telemetry record).
  private val lock = new Object()
  var spans: JList[JMap[String, Object]] = new ArrayList[JMap[String, Object]]()
  var activeSpans: Int = 0

  private val TELEMETRY_SPAN_KEY = "telemetry_span"

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
  }

  override def prePoint(ctx: Context): Unit = {
    if (!this.active) {
      return
    }

    var entity = "_"
    var opname = "_"
    if (ctx.op != null) {
      entity = ctx.op.entity
      opname = ctx.op.name
    }

    val span = new LinkedHashMap[String, Object]()
    span.put("traceId", id("trace"))
    span.put("spanId", id("span"))
    span.put("correlationId", ctx.id)
    span.put("name", entity + "." + opname)
    span.put("start", java.lang.Long.valueOf(FeatureOptions.foptNow(this.options).getAsLong()))
    ctx.out.put(TELEMETRY_SPAN_KEY, span)
    lock.synchronized {
      this.activeSpans += 1
    }
  }

  override def preRequest(ctx: Context): Unit = {
    if (!this.active) {
      return
    }

    val span = Helpers.toMapAny(ctx.out.get(TELEMETRY_SPAN_KEY))
    val spec = ctx.spec
    if (span == null || spec == null) {
      return
    }
    if (spec.headers == null) {
      spec.headers = new LinkedHashMap[String, Object]()
    }

    val h = FeatureOptions.foptMap(this.options, "headers")
    val traceId = span.get("traceId") match { case s: String => s; case _ => "" }
    val spanId = span.get("spanId") match { case s: String => s; case _ => "" }
    val trace = FeatureOptions.foptStr(h, "trace", "X-Trace-Id")
    val own = FeatureOptions.foptStr(h, "span", "X-Span-Id")
    val parent = FeatureOptions.foptStr(h, "parent", "traceparent")
    spec.headers.put(trace, traceId)
    spec.headers.put(own, spanId)
    spec.headers.put(parent, "00-" + traceId + "-" + spanId + "-01")
    FeatureOptions.fpercall(ctx, trace, own, parent)
  }

  override def preDone(ctx: Context): Unit = {
    close(ctx, ctx.result != null && ctx.result.ok && ctx.result.err == null)
  }

  override def preUnexpected(ctx: Context): Unit = {
    close(ctx, false)
  }

  private def close(ctx: Context, ok: Boolean): Unit = {
    // Close once per operation; a PreDone followed by a pipeline failure
    // (non-2xx) fires PreUnexpected too, which then finds no open span.
    val span = Helpers.toMapAny(ctx.out.get(TELEMETRY_SPAN_KEY))
    if (span == null) {
      return
    }
    ctx.out.remove(TELEMETRY_SPAN_KEY)

    val end = FeatureOptions.foptNow(this.options).getAsLong()
    val start = Helpers.toLong(span.get("start"), 0)
    var dur = end - start
    if (dur < 0) {
      dur = 0
    }
    span.put("end", java.lang.Long.valueOf(end))
    span.put("durationMs", java.lang.Long.valueOf(dur))
    span.put("ok", java.lang.Boolean.valueOf(ok))

    val out =
      if (ctx.utility == null || ctx.utility.clean == null) span
      else {
        val c = Helpers.toMapAny(ctx.utility.clean(ctx, span))
        if (c == null) span else c
      }

    lock.synchronized {
      this.activeSpans -= 1
      this.spans.add(out)
      val max = Math.max(0, FeatureOptions.foptInt(this.options, "max", 1000))
      while (this.spans.size() > max) {
        this.spans.remove(0)
      }
    }

    this.options.get("exporter") match {
      case c: java.util.function.Consumer[_] =>
        // A failing exporter never changes the operation's outcome.
        try {
          c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(out)
        } catch {
          case _: Exception =>
        }
      case _ =>
    }
  }

  private def id(kind: String): String = {
    this.options.get("idgen") match {
      case f: java.util.function.Function[_, _] =>
        return f.asInstanceOf[java.util.function.Function[String, String]].apply(kind)
      case _ =>
    }
    TelemetryFeature.randomHex(if ("trace".equals(kind)) 16 else 8)
  }
}

object TelemetryFeature {
  private val RANDOM = new java.security.SecureRandom()

  // W3C trace context: lowercase hex from the platform's random source, never all zeros.
  def randomHex(bytes: Int): String = {
    val buf = new Array[Byte](bytes)
    while ({ RANDOM.nextBytes(buf); buf.forall(_ == 0) }) ()
    buf.map(b => "%02x".format(b & 0xff)).mkString
  }
}
