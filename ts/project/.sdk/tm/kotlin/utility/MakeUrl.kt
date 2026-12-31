package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.utility.struct.Struct

fun makeUrl(ctx: Context): String {
  val spec = ctx.spec
  val result = ctx.result

  if (spec == null) {
    throw ctx.makeError("url_no_spec", "Expected context spec property to be defined.")
  }
  if (result == null) {
    throw ctx.makeError("url_no_result", "Expected context result property to be defined.")
  }

  // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  val route = partUrl(spec.path)[0]
  var tail = spec.path.substring(route.length)
  var url = Struct.join(mutableListOf<Any?>(spec.base, spec.prefix, route, spec.suffix), "/", true)
  if (spec.followed) {
    url = spec.base + "/" + (if (spec.base.isEmpty()) route.trimStart('/') else route.removePrefix("/"))
  }

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  // A followed link keeps its own ending, whatever the route's.
  val point = ctx.point
  val orig = if (spec.followed || point == null) null else Struct.getprop(point, "orig", null)
  val slashed = (orig is String && partUrl(orig)[0].endsWith("/")) || route.endsWith("/")
  if (slashed && spec.suffix.isEmpty() && !url.endsWith("/")) {
    url += "/"
  }
  val authority = url.indexOf("://")
  if (0 < authority && url.substring(authority + 3).none { it in "/?#" }) {
    url += "/"
  }

  val handled = throughHandle(ctx)
  val resmatch = linkedMapOf<String, Any?>()
  if (handled) {
    resmatch.putAll(ctx.match)
  }

  // Sent with the request, never recorded as the entity's match.
  val authquery = spec.authquery

  val params = spec.params
  for (item in Struct.items(params)) {
    val key = if (item[0] is String) item[0] as String else ""
    val v = item[1]
    val sent = simpleItems(v)
    if (sent.isNotEmpty()) {
      // A whole . or .. in the route is a dot segment, which moves the request to another one.
      val text = sent.joinToString(",") { escText(it) }
      if (("{" + key + "}") in url && (text == "." || text == "..")) {
        throw ctx.makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + text + "\".")
      }
      val placeholder = Regex("\\{" + Struct.escre(key) + "\\}")
      url = placeholder.replace(url) { text }
      tail = placeholder.replace(tail) { text }
      resmatch[key] = v
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  val filled = url.removePrefix(spec.base.trimEnd('/')) + tail
  val unfilled = Regex("\\{[^{}/]+\\}").findAll(filled).map { it.value }.toList()
  if (unfilled.isNotEmpty()) {
    throw ctx.makeError("url_param_missing", "URL path has no value for " + unfilled.joinToString(", ") + ".")
  }

  // Append query string from spec.query.
  val (_, own, fragment) = partUrl(tail)
  url += own
  var qsep = if (own.isEmpty()) "?" else if (own.last() in "?&") "" else "&"
  for (item in Struct.items(spec.query)) {
    val key = if (item[0] is String) item[0] as String else ""
    val v = item[1]
    if (v != null) {
      for (pair in queryPairs(ctx, key, v)) {
        url += qsep + pair
        qsep = "&"
      }
      if (!handled && !authquery.contains(key)) {
        resmatch[key] = v
      }
    }
  }

  result.resmatch = resmatch

  return url + fragment
}

// A URL's or a path's route, its query with the ?, and its fragment with the #.
internal fun partUrl(url: String): List<String> {
  val bare = url.substringBefore('#')
  val route = bare.substringBefore('?')
  return listOf(route, bare.substring(route.length), url.substring(bare.length))
}

private val QUERY_DELIMITER = mapOf(
  "spaceDelimited" to "%20", "pipeDelimited" to "%7C", "tabDelimited" to "%09",
)

// The simple style of a path or a header: a list's items, or a map's names and values in turn.
internal fun simpleItems(value: Any?): List<Any> = when (value) {
  is List<*> -> value
  is Map<*, *> -> Struct.items(value).filter { it[1] != null }.flatten()
  else -> listOf(value)
}.filterNotNull()

private fun escText(value: Any?): String = if (value == null) "" else Struct.escurl(wireText(value))

// What a name of a deepObject's map holds: a list of plain values is one text,
// with commas, and a null an empty one.
private fun deepHeld(value: Any?): Any? = when {
  value == null -> ""
  isFlat(value) -> simpleItems(value).takeIf { it.isNotEmpty() }?.joinToString(",") { wireText(it) }
  else -> value
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
private fun queryPairs(ctx: Context, key: String, value: Any): List<String> {
  val isList = Struct.islist(value)
  val isMap = Struct.ismap(value)
  if (!isList && !isMap) {
    return listOf(escText(key) + "=" + escText(value))
  }
  // A name that a followed link repeats goes out as the link has it.
  val arg = if (true == ctx.spec?.followed) null else queryArg(ctx.point, key)
  val style = Struct.getprop(arg, "style") as? String ?: "form"
  val explode = Struct.getprop(arg, "explode") as? Boolean ?: ("form" == style)
  if ("deepObject" == style) {
    val held = if (isList) Sources.deepPairs(key, value)
      else Struct.items(value).flatMap { (k, v) -> Sources.deepPairs("${key}[${k}]", deepHeld(v)) }
    return held.map { (name, v) -> escText(name) + "=" + escText(v) }
  }
  val pairs = mutableListOf<String>()
  val parts = mutableListOf<String>()
  for (item in Struct.items(value)) {
    val k = item[0] as? String ?: ""
    val v = item[1]
    when {
      explode -> pairs.add(escText(if (isList) key else k) + "=" + escText(v))
      isList -> parts.add(escText(v))
      else -> {
        parts.add(escText(k))
        parts.add(escText(v))
      }
    }
  }
  if (parts.isNotEmpty()) {
    pairs.add(escText(key) + "=" + parts.joinToString(QUERY_DELIMITER[style] ?: ","))
  }
  return pairs
}
