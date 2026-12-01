package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
fun makeSpec(ctx: Context): Spec {
  val outSpec = ctx.out["spec"]
  // A PreSpec feature hook (e.g. validate) may short-circuit the operation by
  // storing an error here; surface it before the request is built, the same
  // way makePoint surfaces out["point"].
  if (outSpec is RuntimeException) {
    throw outSpec
  }
  if (outSpec is Spec) {
    ctx.spec = outSpec
    return outSpec
  }

  val point = ctx.point
  val options = ctx.options
  val utility = ctx.utility!!

  val base = Struct.getprop(options, "base")
  val prefix = Struct.getprop(options, "prefix")
  val suffix = Struct.getprop(options, "suffix")

  val parts = Struct.getprop(point, "parts")

  val specmap = linkedMapOf<String, Any?>()
  specmap["base"] = if (base is String) base else ""
  specmap["prefix"] = if (prefix is String) prefix else ""
  if (parts is List<*>) {
    specmap["parts"] = parts
  }
  specmap["suffix"] = if (suffix is String) suffix else ""
  specmap["step"] = "start"
  val spec = Spec(specmap)
  ctx.spec = spec

  // null-safe: an op outside the convention resolves NO method (see
  // prepareMethod), which the allow list can never contain.
  val method = utility.prepareMethod(ctx)

  val allowMethodRaw = Struct.getpath(options, listOf("allow", "method"))
  val allowMethod = if (allowMethodRaw is String) allowMethodRaw else ""
  if (method == null || !Helpers.allowed(allowMethodRaw, method)) {
    throw ctx.makeError(
      "spec_method_allow",
      "Method \"" + (method ?: "") +
        "\" not allowed by SDK option allow.method value: \"" + allowMethod + "\"",
    )
  }
  spec.method = method

  spec.params = utility.prepareParams(ctx)
  spec.query = utility.prepareQuery(ctx)
  spec.headers = utility.prepareHeaders(ctx)

  // A call's accept names one declared response type, and wins over the client's.
  ctx.ctrl.accept?.let { want ->
    val accept = Media.chosenMedia(point, want)
      ?: throw ctx.makeError("spec_accept_undeclared", "Accept \"" + want +
        "\" is not a response type operation \"" + ctx.op.name + "\" declares (declared: " +
        Media.declaredMedia(point).joinToString(", ").ifEmpty { "none" } + ").")
    spec.headers.keys.removeIf { "accept".equals(it, ignoreCase = true) }
    spec.headers["accept"] = accept
  }

  if ("graphql" == Struct.getprop(ctx.point, "kind") as? String) {
    // GraphQL addresses one endpoint: no path parts, no query string, and
    // the body carries the operation. prepareBody is skipped deliberately
    // — it builds only a REST body, whereas every GraphQL op
    // posts one, including load/list/remove.
    spec.body = utility.graphqlBody(ctx)
    spec.path = ""
    // prepareQuery already copied the op's match arguments into the query
    // string. Those same values are bound as operation variables, so
    // leaving them would send /graphql?id=i1.
    spec.query = mutableMapOf()
    spec.headers["content-type"] = GRAPHQL_CONTENT_TYPE
  } else {
    spec.body = utility.prepareBody(ctx)
    spec.path = utility.preparePath(ctx)
  }

  if (ctx.ctrl.explain != null) {
    ctx.ctrl.explain!!["spec"] = spec
  }

  // Whatever prepareAuth sets in the query, under whichever name, is the
  // credential; a key it leaves as it was is the caller's.
  val query = LinkedHashMap(spec.query)

  val authed = utility.prepareAuth(ctx)

  authed.authquery = authed.query.entries
    .filter { !query.containsKey(it.key) || query[it.key] != it.value }
    .map { it.key }
    .toMutableList()

  ctx.spec = authed
  return authed
}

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

fun makeFetchDef(ctx: Context): MutableMap<String, Any?> {
  val spec = ctx.spec
    ?: throw ctx.makeError("fetchdef_no_spec", "Expected context spec property to be defined.")

  if (ctx.result == null) {
    ctx.result = Result(linkedMapOf())
  }

  spec.step = "prepare"

  val url = ctx.utility!!.makeUrl(ctx)

  spec.url = url

  val fetchdef = linkedMapOf<String, Any?>()
  fetchdef["url"] = url
  fetchdef["method"] = spec.method
  fetchdef["headers"] = spec.headers
  ctx.ctrl.signal?.let { fetchdef["signal"] = it }

  if (ctx.transfer != null) {
    fetchdef["transfer"] = ctx.transfer
  }

  // The core read, without the binary feature, asks for the bytes as stored.
  val transfer = ctx.transfer
  if (transfer != null && "read" == transfer["direction"] && transfer["receive"] !is Function2<*, *, *>) {
    val headers = linkedMapOf<String, Any?>()
    (fetchdef["headers"] as? Map<*, *>)?.forEach { (k, v) ->
      if (!"accept-encoding".equals(k.toString(), ignoreCase = true)) headers[k.toString()] = v
    }
    headers["accept-encoding"] = "identity"
    fetchdef["headers"] = headers
  }

  val body = spec.body
  if (body is BodyPlan) {
    if (body.spent) {
      throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one " +
        "has been: build a new one to send it again.")
    }
    planBody(ctx, body, fetchdef)
  } else if (body != null) {
    fetchdef["body"] = Media.requestBody(ctx.point, body)
  }

  return fetchdef
}

// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
private fun planBody(ctx: Context, plan: BodyPlan, fetchdef: MutableMap<String, Any?>) {
  fetchdef["body"] = plan.open(ctx)
  val headers = linkedMapOf<String, Any?>()
  (fetchdef["headers"] as? Map<*, *>)?.forEach { (k, v) ->
    if (!"content-length".equals(k.toString(), ignoreCase = true)) headers[k.toString()] = v
  }
  val size = plan.size
  if (0 <= size) {
    headers["content-length"] = size.toString()
  }
  fetchdef["headers"] = headers
  if (plan.replayable) {
    fetchdef["reopen"] = { plan.open(ctx) }
  }
}
