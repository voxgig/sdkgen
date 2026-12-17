package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

fun prepareHeaders(ctx: Context): MutableMap<String, Any?> {
  val headers = Option.option(ctx, Option.OPTION["headers"])
  val own = (if (headers == null) null else Helpers.toMapAny(Struct.clone(headers))) ?: linkedMapOf()

  // A call's own headers replace the client's of the same name, whatever its case.
  val call = ctx.ctrl.headers
  if (call != null) {
    registerSensitive(cleanConfig(ctx), linkedMapOf<String, Any?>("headers" to call))
    for ((name, value) in call) {
      val lower = name.lowercase()
      own.keys.removeAll { it.lowercase() == lower }
      if (value != null) own[name] = value
    }
  }

  val out: MutableMap<String, Any?> = Media.headers(ctx.point, own)

  // A header argument replaces a default of the same name, whatever its case.
  for (arg in callArgs(ctx, "header")) {
    if (arg.v != null) {
      val key = arg.wire.lowercase()
      out.keys.removeAll { it.lowercase() == key }
      out[key] = Struct.stringify(arg.v)
    }
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a cookie of the same name among those the
  // caller's headers already send.
  val sent = callArgs(ctx, "cookie").filter { it.v != null }
  if (sent.isNotEmpty()) {
    val names = sent.flatMap {
      if (it.v is Map<*, *>) Struct.keysof(it.v).map { key -> Struct.escurl(key) } else listOf(it.wire)
    }
    val kept = mutableListOf<String>()
    for (key in out.keys.filter { it.lowercase() == "cookie" }) {
      val given = out.remove(key)
      if (given is String) kept.addAll(cookieKeep(given, names))
    }
    for (arg in sent) {
      val pair = cookiePair(arg.wire, arg.v)
      if (pair.isNotEmpty()) kept.add(pair)
    }
    if (kept.isNotEmpty()) out["cookie"] = kept.joinToString("; ")
  }

  return out
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
private fun cookiePair(wire: String, v: Any?): String {
  val esc = { x: Any? -> Struct.escurl(Struct.stringify(x)) }
  val pairs = when (v) {
    is List<*> -> v.map { wire + "=" + esc(it) }
    is Map<*, *> -> Struct.keysof(v).map { Struct.escurl(it) + "=" + esc(Struct.getprop(v, it)) }
    else -> listOf(wire + "=" + esc(v))
  }
  return pairs.joinToString("; ")
}

// The caller's cookie pieces with the named cookies removed: a cookie is one
// ;-delimited piece, whatever its value holds.
internal fun cookieKeep(header: String, names: List<String>): MutableList<String> {
  val kept = mutableListOf<String>()
  for (piece in header.split(";")) {
    val cookie = piece.trim()
    if (cookie.isNotEmpty() && cookie.substringBefore("=").trim() !in names) kept.add(cookie)
  }
  return kept
}
