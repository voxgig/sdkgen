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

  val joinParts = mutableListOf<Any?>()
  joinParts.add(spec.base)
  joinParts.add(spec.prefix)
  joinParts.add(spec.path)
  joinParts.add(spec.suffix)
  var url = Struct.join(joinParts, "/", true)

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  val point = ctx.point
  val orig = if (point == null) null else Struct.getprop(point, "orig", null)
  val slashed = (orig is String && orig.endsWith("/")) || spec.path.endsWith("/")
  if (slashed && spec.suffix.isEmpty() && !url.endsWith("/")) {
    url += "/"
  }
  val authority = url.indexOf("://")
  if (0 < authority && url.substring(authority + 3).none { it in "/?#" }) {
    url += "/"
  }

  val resmatch = linkedMapOf<String, Any?>()

  // Sent with the request, never recorded as the entity's match.
  val authquery = spec.authquery

  val params = spec.params
  for (item in Struct.items(params)) {
    val key = if (item[0] is String) item[0] as String else ""
    val v = item[1]
    if (v != null) {
      // A whole . or .. is a dot segment, which moves the request to another route.
      val text = Struct.stringify(v)
      if (text == "." || text == "..") {
        throw ctx.makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + text + "\".")
      }
      val replacement = Struct.escurl(text)
      url = Regex("\\{" + Struct.escre(key) + "\\}").replace(url) { replacement }
      resmatch[key] = v
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  val route = url.removePrefix(spec.base.trimEnd('/'))
  val unfilled = Regex("\\{[^{}/]+\\}").findAll(route).map { it.value }.toList()
  if (unfilled.isNotEmpty()) {
    throw ctx.makeError("url_param_missing", "URL path has no value for " + unfilled.joinToString(", ") + ".")
  }

  // Append query string from spec.query.
  var qsep = "?"
  for (item in Struct.items(spec.query)) {
    val key = if (item[0] is String) item[0] as String else ""
    val v = item[1]
    if (v != null) {
      url += qsep + Struct.escurl(key) + "=" + Struct.escurl(Struct.stringify(v))
      qsep = "&"
      if (!authquery.contains(key)) {
        resmatch[key] = v
      }
    }
  }

  result.resmatch = resmatch

  return url
}
