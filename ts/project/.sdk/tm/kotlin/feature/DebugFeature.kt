package KOTLINPACKAGE.feature

import java.util.function.Consumer

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient

// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces, cleaned whole, with header names in `redact` masked
// on top. With `trace` on, each entry also holds the context, the spec and
// the fetch definition, by step. `onEntry` receives each finished entry.
@Suppress("UNCHECKED_CAST")
class DebugFeature : BaseFeature("debug", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null

  // Activity tracking (mirrors the ts client._debug record).
  private val lock = Any()
  var entries: MutableList<MutableMap<String, Any?>> = mutableListOf()

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
  }

  // A trace opens the entry with the call, so a call that stops before its
  // request is recorded too.
  override fun prePoint(ctx: Context) {
    if (!this.active || !tracing()) {
      return
    }
    Helpers.toMapAny(openEntry(ctx)["trace"])?.set("context", context(ctx))
  }

  override fun preRequest(ctx: Context) {
    if (!this.active) {
      return
    }

    val entry = openEntry(ctx)
    val spec = ctx.spec
    if (spec != null) {
      entry["method"] = spec.method
      if ("" != spec.url) {
        entry["url"] = spec.url
      } else {
        entry["url"] = spec.path
      }
      val headers = redact(ctx, spec.headers)
      entry["headers"] = headers

      // Copied now: a later hook adds to the live spec.
      val trace = Helpers.toMapAny(entry["trace"])
      if (trace != null) {
        val snap = linkedMapOf<String, Any?>()
        snap["method"] = spec.method
        if ("" != spec.url) {
          snap["url"] = spec.url
        }
        snap["path"] = spec.path
        snap["params"] = LinkedHashMap(spec.params)
        snap["query"] = LinkedHashMap(spec.query)
        snap["headers"] = headers
        if (spec.body != null) {
          snap["body"] = spec.body
        }
        trace["spec"] = snap
      }
    }
  }

  override fun preResponse(ctx: Context) {
    if (!this.active) {
      return
    }

    val entry = Helpers.toMapAny(ctx.out[DEBUG_ENTRY_KEY]) ?: return
    val response = ctx.response
    if (response != null) {
      entry["status"] = response.status
      val url = entry["url"]
      if ((url == null || "" == url) && ctx.spec != null) {
        entry["url"] = ctx.spec!!.url
      }
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; trace.spec.body holds the payload.
    val trace = Helpers.toMapAny(entry["trace"])
    val fetchdef = Helpers.toMapAny(ctx.out["fetchdef"])
    if (trace != null && fetchdef != null) {
      val fd = linkedMapOf<String, Any?>()
      fd["url"] = fetchdef["url"]
      fd["method"] = fetchdef["method"]
      fd["headers"] = redact(ctx, Helpers.toMapAny(fetchdef["headers"]))
      when (val body = fetchdef["body"]) {
        is String -> { fd["bodySize"] = body.length }
        is ByteArray -> { fd["bodySize"] = body.size }
      }
      trace["fetchdef"] = fd
    }
  }

  override fun preDone(ctx: Context) {
    finish(ctx, true)
  }

  override fun preUnexpected(ctx: Context) {
    val entry = Helpers.toMapAny(ctx.out[DEBUG_ENTRY_KEY])
    if (entry != null && ctx.ctrl.err != null) {
      entry["error"] = ctx.ctrl.err!!.message
    }
    finish(ctx, false)
  }

  private fun tracing(): Boolean = FeatureOptions.foptBool(this.options, "trace", false)

  private fun openEntry(ctx: Context): MutableMap<String, Any?> {
    val prior = Helpers.toMapAny(ctx.out[DEBUG_ENTRY_KEY])
    if (prior != null) {
      return prior
    }
    val entry = linkedMapOf<String, Any?>()
    entry["op"] = "${ctx.op.entity}.${ctx.op.name}"
    entry["correlationId"] = ctx.id
    entry["start"] = FeatureOptions.foptNow(this.options).getAsLong()
    if (tracing()) {
      entry["trace"] = linkedMapOf<String, Any?>()
    }
    ctx.out[DEBUG_ENTRY_KEY] = entry
    return entry
  }

  // Names, never values: bounded whatever the call carries.
  private fun context(ctx: Context): MutableMap<String, Any?> {
    val keys = { m: Map<String, Any?>? -> ArrayList<Any?>(m?.keys?.sorted() ?: emptyList()) }
    val out = linkedMapOf<String, Any?>()
    out["op"] = ctx.op.name
    out["entity"] = ctx.op.entity
    out["match"] = keys(ctx.match)
    out["data"] = keys(ctx.data)
    out["reqmatch"] = keys(ctx.reqmatch)
    out["reqdata"] = keys(ctx.reqdata)
    return out
  }

  private fun finish(ctx: Context, ok: Boolean) {
    var entry = Helpers.toMapAny(ctx.out[DEBUG_ENTRY_KEY]) ?: return
    ctx.out.remove(DEBUG_ENTRY_KEY)

    val result = ctx.result
    entry["ok"] = ok && (result == null || result.ok)
    val start = Helpers.toLong(entry["start"], 0)
    var dur = FeatureOptions.foptNow(this.options).getAsLong() - start
    if (dur < 0) {
      dur = 0
    }
    entry["durationMs"] = dur
    if (entry["status"] == null && result != null) {
      entry["status"] = result.status
    }

    // The whole entry leaves through the buffer and the callback: the url
    // and the error message can carry a query credential the header mask
    // above never saw.
    entry = Helpers.toMapAny(ctx.utility?.clean?.invoke(ctx, entry)) ?: entry

    synchronized(this.lock) {
      this.entries.add(entry)
      val max = maxOf(0, FeatureOptions.foptInt(this.options, "max", 100))
      while (this.entries.size > max) {
        this.entries.removeAt(0)
      }
    }

    val onEntry = this.options?.get("onEntry")
    if (onEntry is Consumer<*>) {
      // A failing callback never changes the operation's outcome.
      try {
        (onEntry as Consumer<MutableMap<String, Any?>>).accept(entry)
      } catch (e: Exception) {
      }
    }
  }

  // The core clean rules apply (clean.keys, every registered value); the
  // feature's own `redact` list ADDS header names on top of them.
  private fun redact(ctx: Context, headers: MutableMap<String, Any?>?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    if (headers == null) {
      return out
    }
    val patterns = (FeatureOptions.foptStrList(this.options, "redact") ?: mutableListOf())
      .map { it.lowercase() }
    for (h in headers.entries) {
      if (patterns.contains(h.key.lowercase())) {
        out[h.key] = "[redacted]"
      } else {
        out[h.key] = h.value
      }
    }
    return Helpers.toMapAny(ctx.utility?.clean?.invoke(ctx, out)) ?: out
  }

  companion object {
    private const val DEBUG_ENTRY_KEY = "debug_entry"
  }
}
