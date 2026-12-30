package SCALAPACKAGE.feature

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core.{Context, Helpers, SdkClient}

// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces, cleaned whole, with header names in `redact` masked
// on top. With `trace` on, each entry also holds the context, the spec and
// the fetch definition, by step. `onEntry` receives each finished entry.
class DebugFeature extends BaseFeature("debug", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  // Activity tracking (mirrors the ts client._debug record).
  private val lock = new Object()
  var entries: JList[JMap[String, Object]] = new ArrayList[JMap[String, Object]]()

  private val DEBUG_ENTRY_KEY = "debug_entry"

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
  }

  // A trace opens the entry with the call, so a call that stops before its
  // request is recorded too.
  override def prePoint(ctx: Context): Unit = {
    if (!this.active || !tracing) {
      return
    }
    val trace = Helpers.toMapAny(openEntry(ctx).get("trace"))
    if (trace != null) {
      trace.put("context", context(ctx))
    }
  }

  override def preRequest(ctx: Context): Unit = {
    if (!this.active) {
      return
    }

    val entry = openEntry(ctx)
    if (ctx.spec != null) {
      entry.put("method", ctx.spec.method)
      if (!"".equals(ctx.spec.url)) {
        entry.put("url", ctx.spec.url)
      } else {
        entry.put("url", ctx.spec.path)
      }
      val headers = redact(ctx, ctx.spec.headers)
      entry.put("headers", headers)

      // Copied now: a later hook adds to the live spec.
      val trace = Helpers.toMapAny(entry.get("trace"))
      if (trace != null) {
        val spec = new LinkedHashMap[String, Object]()
        spec.put("method", ctx.spec.method)
        if (!"".equals(ctx.spec.url)) {
          spec.put("url", ctx.spec.url)
        }
        spec.put("path", ctx.spec.path)
        spec.put("params", copy(ctx.spec.params))
        spec.put("query", copy(ctx.spec.query))
        spec.put("headers", headers)
        if (ctx.spec.body != null) {
          spec.put("body", ctx.spec.body)
        }
        trace.put("spec", spec)
      }
    }
  }

  override def preResponse(ctx: Context): Unit = {
    if (!this.active) {
      return
    }

    val entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY))
    if (entry == null) {
      return
    }
    if (ctx.response != null) {
      entry.put("status", java.lang.Integer.valueOf(ctx.response.status))
      val url = entry.get("url")
      if ((url == null || "".equals(url)) && ctx.spec != null) {
        entry.put("url", ctx.spec.url)
      }
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; trace.spec.body holds the payload.
    val trace = Helpers.toMapAny(entry.get("trace"))
    val fetchdef = Helpers.toMapAny(ctx.out.get("fetchdef"))
    if (trace != null && fetchdef != null) {
      val fd = new LinkedHashMap[String, Object]()
      fd.put("url", fetchdef.get("url"))
      fd.put("method", fetchdef.get("method"))
      fd.put("headers", redact(ctx, Helpers.toMapAny(fetchdef.get("headers"))))
      fetchdef.get("body") match {
        case s: String => fd.put("bodySize", java.lang.Integer.valueOf(s.length))
        case b: Array[Byte] => fd.put("bodySize", java.lang.Integer.valueOf(b.length))
        case _ =>
      }
      trace.put("fetchdef", fd)
    }
  }

  private def tracing: Boolean = FeatureOptions.foptBool(this.options, "trace", false)

  private def openEntry(ctx: Context): JMap[String, Object] = {
    val prior = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY))
    if (prior != null) {
      return prior
    }

    var entity = "_"
    var opname = "_"
    if (ctx.op != null) {
      entity = ctx.op.entity
      opname = ctx.op.name
    }

    val entry = new LinkedHashMap[String, Object]()
    entry.put("op", entity + "." + opname)
    entry.put("correlationId", ctx.id)
    entry.put("start", java.lang.Long.valueOf(FeatureOptions.foptNow(this.options).getAsLong()))
    if (tracing) {
      entry.put("trace", new LinkedHashMap[String, Object]())
    }
    ctx.out.put(DEBUG_ENTRY_KEY, entry)
    entry
  }

  // Names, never values: bounded whatever the call carries.
  private def context(ctx: Context): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (ctx.op != null) {
      out.put("op", ctx.op.name)
      out.put("entity", ctx.op.entity)
    }
    out.put("match", keys(ctx.matchData))
    out.put("data", keys(ctx.data))
    out.put("reqmatch", keys(ctx.reqmatch))
    out.put("reqdata", keys(ctx.reqdata))
    out
  }

  private def keys(m: JMap[String, Object]): JList[Object] = {
    val names = new ArrayList[String]()
    if (m != null) {
      names.addAll(m.keySet())
    }
    java.util.Collections.sort(names)
    new ArrayList[Object](names)
  }

  private def copy(m: JMap[String, Object]): JMap[String, Object] =
    if (m == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](m)

  override def preDone(ctx: Context): Unit = {
    finish(ctx, true)
  }

  override def preUnexpected(ctx: Context): Unit = {
    val entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY))
    if (entry != null && ctx.ctrl != null && ctx.ctrl.err != null) {
      entry.put("error", ctx.ctrl.err.getMessage)
    }
    finish(ctx, false)
  }

  private def finish(ctx: Context, ok: Boolean): Unit = {
    // Finish once per operation: the marker in ctx.out is consumed here.
    var entry = Helpers.toMapAny(ctx.out.get(DEBUG_ENTRY_KEY))
    if (entry == null) {
      return
    }
    ctx.out.remove(DEBUG_ENTRY_KEY)

    entry.put("ok", java.lang.Boolean.valueOf(ok && (ctx.result == null || ctx.result.ok)))
    val start = Helpers.toLong(entry.get("start"), 0)
    var dur = FeatureOptions.foptNow(this.options).getAsLong() - start
    if (dur < 0) {
      dur = 0
    }
    entry.put("durationMs", java.lang.Long.valueOf(dur))
    if (entry.get("status") == null && ctx.result != null) {
      entry.put("status", java.lang.Integer.valueOf(ctx.result.status))
    }

    // The whole entry leaves through the buffer and the callback: the url
    // and the error message can carry a query credential the header mask
    // above never saw.
    entry = cleaned(ctx, entry)

    lock.synchronized {
      this.entries.add(entry)
      val max = Math.max(0, FeatureOptions.foptInt(this.options, "max", 100))
      while (this.entries.size() > max) {
        this.entries.remove(0)
      }
    }

    this.options.get("onEntry") match {
      case c: java.util.function.Consumer[_] =>
        // A failing callback never changes the operation's outcome.
        try {
          c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(entry)
        } catch {
          case _: Exception =>
        }
      case _ =>
    }
  }

  private def cleaned(ctx: Context, m: JMap[String, Object]): JMap[String, Object] = {
    if (ctx.utility == null || ctx.utility.clean == null) return m
    val out = Helpers.toMapAny(ctx.utility.clean(ctx, m))
    if (out == null) m else out
  }

  // The core clean rules apply (clean.keys, every registered value); the
  // feature's own `redact` list ADDS header names on top of them.
  private def redact(ctx: Context, headers: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (headers == null) {
      return out
    }
    val patterns = new ArrayList[String]()
    val listed = FeatureOptions.foptStrList(this.options, "redact")
    if (listed != null) {
      val pit = listed.iterator()
      while (pit.hasNext) patterns.add(pit.next().toLowerCase(java.util.Locale.ROOT))
    }
    val it = headers.entrySet().iterator()
    while (it.hasNext) {
      val h = it.next()
      if (patterns.contains(h.getKey.toLowerCase(java.util.Locale.ROOT))) {
        out.put(h.getKey, "[redacted]")
      } else {
        out.put(h.getKey, h.getValue)
      }
    }
    cleaned(ctx, out)
  }
}
