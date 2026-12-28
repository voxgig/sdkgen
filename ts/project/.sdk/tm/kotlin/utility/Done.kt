package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Result

fun done(ctx: Context): Any? {
  if (ctx.ctrl.explain != null) {
    cleanExplain(ctx)
    val rm = Helpers.toMapAny(ctx.ctrl.explain!!["result"])
    rm?.remove("err")
  }

  val result = ctx.result
  if (result != null && result.ok) {
    return result.resdata
  }

  return makeError(ctx, null)
}

// The caller holds the explain map, so the cleaned copy is written back into
// it rather than swapped for it.
internal fun cleanExplain(ctx: Context) {
  val explain = ctx.ctrl.explain ?: return
  val cleaned = Helpers.toMapAny(clean(ctx, explain))
  if (cleaned != null && cleaned !== explain) {
    val live = Helpers.toMapAny(explain["fetchdef"])
    val copied = Helpers.toMapAny(cleaned["fetchdef"])
    if (live != null && copied != null) {
      cleaned["fetchdef"] = sentFetchdef(copied, live)
    }
    explain.clear()
    explain.putAll(cleaned)
  }
  // With clean off it is the live result, whose data the entity holds.
  (explain["result"] as? Result)?.let { explain["result"] = it.detached() }
}

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
private fun sentFetchdef(cleaned: Map<String, Any?>, live: Map<String, Any?>): MutableMap<String, Any?> {
  val fetchdef = linkedMapOf<String, Any?>()
  for (key in listOf("url", "method", "headers")) {
    if (cleaned.containsKey(key)) {
      fetchdef[key] = cleaned[key]
    }
  }
  val size = when (val body = live["body"]) {
    is String -> body.length
    is ByteArray -> body.size
    else -> live["bodySize"]
  }
  if (size != null) {
    fetchdef["bodySize"] = size
  }
  return fetchdef
}
