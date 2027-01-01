package KOTLINPACKAGE.utility

import java.net.URLDecoder
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

fun prepareHeaders(ctx: Context): MutableMap<String, Any?> {
  val headers = Option.option(ctx, Option.OPTION["headers"])
  val own = (if (headers == null) null else Helpers.toMapAny(Struct.clone(headers))) ?: linkedMapOf()

  // A call's own headers replace the client's of the same name, whatever its case.
  val call = headerMap(ctx.ctrl.headers)
  if (call != null) {
    registerSensitive(cleanConfig(ctx), linkedMapOf<String, Any?>("headers" to call))
    for ((name, value) in call) {
      dropHeaders(own, listOf(name))
      if (value != null) own[name] = value
    }
  }

  val out: MutableMap<String, Any?> = Media.headers(ctx.point, own)

  // A header argument replaces a default of the same name, whatever its case.
  for (arg in carriedArgs(ctx, "header")) {
    dropHeaders(out, listOf(arg.wire))
    out[arg.wire.lowercase()] = headerText(arg.wire, arg.v)
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  val args = carriedArgs(ctx, "cookie")
  val names = args.flatMap {
    if (it.v is Map<*, *>) Struct.keysof(it.v).map { key -> Struct.escurl(key) } else listOf(it.wire)
  }
  // One cookie header goes out, however often the caller spells its name.
  if (names.isNotEmpty() || 1 < out.keys.count { it.equals("cookie", ignoreCase = true) }) {
    val pairs = args.map { cookiePair(it.wire, it.v) }.filter { it.isNotEmpty() }
    setCookies(out, sentCookies(out, names) + pairs)
  }

  return out
}

// An argument that the entity's match holds gives way to the call's own headers.
internal fun carriedArgs(ctx: Context, kind: String): List<CallArg> {
  val headers = headerMap(ctx.ctrl.headers).orEmpty()
  val own = headers.keys.map { placed("header", it) } +
    sentCookies(headers, listOf()).map { placed("cookie", parted(it).first) }
  return callArgs(ctx, kind).filter { it.v != null && !(it.held && placed(kind, it.wire) in own) }
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
private fun cookiePair(wire: String, v: Any?): String {
  val esc = { x: Any? -> Struct.escurl(wireText(x)) }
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

// The cookies these headers send, however the header is spelled, less the named ones.
internal fun sentCookies(headers: Map<String, Any?>, names: List<String>): List<String> =
  headers.filterKeys { it.equals("cookie", ignoreCase = true) }.values.filterIsInstance<String>()
    .flatMap { cookieKeep(it, names) }

internal fun setCookies(headers: MutableMap<String, Any?>, cookies: List<String>) {
  dropHeaders(headers, listOf("cookie"))
  if (cookies.isNotEmpty()) headers["cookie"] = cookies.joinToString("; ")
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
  val headers = LinkedHashMap(headerMap(ctrl["headers"]).orEmpty())
  dropHeaders(headers, own.keys)
  headers.putAll(own)
  ctrl["headers"] = headers
  return ctrl
}

// A name after the place it is sent in. A header's has no case; a cookie's and
// a query parameter's have one.
internal fun placed(where: String, name: String): String =
  where + ":" + if ("header" == where) name.lowercase() else name

private fun parted(pair: String): Pair<String, String> =
  pair.substringBefore("=").trim() to pair.substringAfter("=", "").trim()

private fun unescaped(text: String): String = try {
  URLDecoder.decode(text.replace("+", "%2B"), Charsets.UTF_8)
} catch (err: IllegalArgumentException) {
  text
}

private fun pathQuery(path: Any?): List<Pair<String, String>> =
  (if (path is String) partUrl(path)[1] else "").removePrefix("?").split("&").filter { it.isNotEmpty() }
    .map { parted(it) }.map { (name, value) -> unescaped(name) to value }

private fun namesIn(headers: Map<String, Any?>, query: Map<String, Any?>, path: Any?): List<String> =
  headers.filterValues { it != null }.keys.map { placed("header", it) } +
    query.filterValues { it != null }.keys.map { placed("query", it) } +
    sentCookies(headers, listOf()).map { placed("cookie", parted(it).first) } +
    pathQuery(path).map { placed("query", it.first) }

// The names a call passes itself: in its headers, its declared header and cookie
// arguments, the query of a direct call or of the path, and the headers that its
// link states. A query argument gives way to the client's credential: the types
// name it, so a call may pass a placeholder there.
internal fun ownNames(ctx: Context): List<String> {
  val direct = ctx.out["direct"] as? Map<*, *>
  val given = namesIn(headerMap(ctx.ctrl.headers).orEmpty(), Helpers.toMapAny(direct?.get("query")).orEmpty(),
    direct?.get("path") ?: Struct.getprop(ctx.point, "orig", null))
  val stated = namesIn(headerMap(direct?.get("headers")).orEmpty(), linkedMapOf(), null)
  return given + stated + listOf("header", "cookie").flatMap { where ->
    carriedArgs(ctx, where).flatMap {
      if ("cookie" != where) listOf(it.wire)
      else cookieKeep(cookiePair(it.wire, it.v), listOf()).map { cookie -> parted(cookie).first }
    }.map { placed(where, it) }
  }
}

internal fun sentNames(ctx: Context): List<String> = ctx.spec!!.let { namesIn(it.headers, it.query, it.path) }

internal fun schemeNames(ctx: Context?, schemes: List<Map<String, Any?>>, lone: Boolean): List<String> {
  val asked = if (lone) Option.option(ctx, Option.OPTION["auth.name"]) else null
  return schemes.flatMap { scheme ->
    val auth = scheme["auth"] as? Map<*, *>
    val signs = "hmac" == scheme["kind"]
    val names = if (signs) listOf((scheme["hmac"] as? Map<*, *>)?.get("header")) else listOf(auth?.get("name"), asked)
    val where = if (signs) "header" else auth?.get("in") as? String ?: "header"
    names.filterIsInstance<String>().filter { "" != it }.map { placed(where, it) }
  }
}

// The names these sets and the client's own send a credential under.
internal fun credentialNames(ctx: Context?, sets: List<Any?>): List<String> {
  val schemes = Option.setSchemes(Option.declaredSet(ctx))
  return schemeNames(ctx, schemes, 1 == schemes.size) +
    sets.flatMap { schemeNames(ctx, Option.setSchemes(it), false) }
}

// Beside a credential of the client's, what the caller set under a scheme's name
// stays only where the call passes it or its scheme lacks a credential. Takes
// the rest out of the headers, and returns the query parameters that go.
internal fun dropCaller(ctx: Context?, headers: MutableMap<String, Any?>, own: List<String>,
  lacking: List<Map<String, Any?>>): List<String> {
  val lone = 1 == Option.setSchemes(Option.declaredSet(ctx)).size
  val names = credentialNames(ctx, configSets(ctx).take(1)) - own.toSet() - schemeNames(ctx, lacking, lone).toSet()
  val sentIn = { where: String -> names.filter { it.startsWith("$where:") }.map { it.removePrefix("$where:") } }
  dropHeaders(headers, sentIn("header"))
  val cookies = sentCookies(headers, sentIn("cookie"))
  if (cookies.size < sentCookies(headers, listOf()).size) setCookies(headers, cookies)
  return sentIn("query")
}

private fun registerNamed(ctx: Context, names: List<String>, name: String, vararg values: Any?) {
  if (name in names) for (value in values.filterNotNull()) ctx.utility!!.cleanAdd(ctx, wireText(value))
}

// A value the caller sends under a scheme's name is a credential: a redirect to
// another origin and a cleaned copy drop only what the registry knows. A
// parameter the call does not pass itself may yet give way to what the secrets
// feature resolves, so that feature registers those it leaves.
internal fun registerCaller(ctx: Context, own: List<String>) {
  val spec = ctx.spec!!
  val names = credentialNames(ctx, configSets(ctx))
  for ((name, value) in spec.headers) registerNamed(ctx, names, placed("header", name), value)
  for ((name, value) in sentCookies(spec.headers, listOf()).map { parted(it) }) {
    registerNamed(ctx, names, placed("cookie", name), value, unescaped(value))
  }
  val resolves = true == Option.featureOption(ctx, "secrets", "active")
  for ((name, value) in spec.query) {
    if (!resolves || placed("query", name) in own) registerNamed(ctx, names, placed("query", name), value)
  }
  registerQuery(ctx, spec.path, spec.params)
}

// Registers what the query of a URL or a path carries under a scheme's name.
internal fun registerQuery(ctx: Context, url: Any?, params: Map<String, Any?>? = null) {
  val names = credentialNames(ctx, configSets(ctx))
  for ((name, value) in pathQuery(url)) {
    if (value.startsWith("{") && value.endsWith("}")) {
      val param = Struct.getprop(params, value.substring(1, value.length - 1), null)
      registerNamed(ctx, names, placed("query", name), param)
    } else {
      registerNamed(ctx, names, placed("query", name), value, unescaped(value))
    }
  }
}

internal fun configSets(ctx: Context?): List<Any?> = ctx?.config?.get("sets") as? List<*> ?: listOf()
