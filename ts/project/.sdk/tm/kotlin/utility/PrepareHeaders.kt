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
      dropHeaders(own, listOf(name))
      if (value != null) own[name] = value
    }
  }

  val out: MutableMap<String, Any?> = Media.headers(ctx.point, own)

  // A header argument replaces a default of the same name, whatever its case.
  for (arg in callArgs(ctx, "header")) {
    if (arg.v != null) {
      dropHeaders(out, listOf(arg.wire))
      out[arg.wire.lowercase()] = Struct.stringify(arg.v)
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

// Removes every header of these names, whatever its case.
internal fun dropHeaders(headers: MutableMap<String, Any?>, names: Collection<String>) {
  val drop = names.map { it.lowercase() }
  headers.keys.removeAll { it.lowercase() in drop }
}

// The control of a direct call, with the headers it passes beside it over the control's own.
internal fun directCtrl(fetchargs: Map<String, Any?>): MutableMap<String, Any?> {
  val ctrl = LinkedHashMap(Helpers.toMapAny(Struct.getprop(fetchargs, "ctrl")).orEmpty())
  val own = Helpers.toMapAny(Struct.getprop(fetchargs, "headers")) ?: return ctrl
  val headers = LinkedHashMap(Helpers.toMapAny(ctrl["headers"]).orEmpty())
  dropHeaders(headers, own.keys)
  headers.putAll(own)
  ctrl["headers"] = headers
  return ctrl
}

// The lower-case names of the headers a call passes itself.
internal fun ownHeaders(ctx: Context): List<String> {
  val call = ctx.ctrl.headers?.filterValues { it != null }?.keys ?: setOf()
  return (callArgs(ctx, "header").filter { it.v != null }.map { it.wire } + call).map { it.lowercase() }
}

// The lower-case names of the headers the schemes send a credential in.
internal fun schemeHeaders(ctx: Context?, schemes: List<Map<String, Any?>>, lone: Boolean): List<String> {
  val asked = if (lone) Option.option(ctx, Option.OPTION["auth.name"]) else null
  return schemes.flatMap { scheme ->
    val auth = scheme["auth"] as? Map<*, *>
    when {
      "hmac" == scheme["kind"] -> listOf((scheme["hmac"] as? Map<*, *>)?.get("header"))
      "header" == (auth?.get("in") ?: "header") -> listOf(auth?.get("name"), asked)
      else -> listOf()
    }
  }.filterIsInstance<String>().filter { "" != it }.map { it.lowercase() }
}

// Beside a credential of the client's, a caller's header under a scheme's name
// stays only where the call passes it or its scheme lacks a credential.
internal fun dropCallerHeaders(ctx: Context?, headers: MutableMap<String, Any?>, own: List<String>,
  lacking: List<Map<String, Any?>>) {
  val set = Option.setSchemes(Option.declaredSet(ctx))
  val lone = 1 == set.size
  val names = schemeHeaders(ctx, firstSchemes(ctx), false) + schemeHeaders(ctx, set, lone)
  dropHeaders(headers, names - own.toSet() - schemeHeaders(ctx, lacking, lone).toSet())
}

// A redirect to another origin drops only the headers the registry knows.
internal fun registerHeaders(ctx: Context) {
  val set = Option.setSchemes(Option.declaredSet(ctx))
  val names = schemeHeaders(ctx, set, 1 == set.size) +
    configSets(ctx).flatMap { schemeHeaders(ctx, Option.setSchemes(it), false) }
  for ((name, value) in ctx.spec!!.headers) {
    if (value != null && name.lowercase() in names) {
      ctx.utility!!.cleanAdd(ctx, Struct.stringify(value))
    }
  }
}

// The schemes of the API's first set.
internal fun firstSchemes(ctx: Context?): List<Map<String, Any?>> = Option.setSchemes(configSets(ctx).firstOrNull())

private fun configSets(ctx: Context?): List<Any?> = ctx?.config?.get("sets") as? List<*> ?: listOf()
