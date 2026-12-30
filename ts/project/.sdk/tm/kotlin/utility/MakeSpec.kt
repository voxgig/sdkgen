package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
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
  val utility = ctx.utility!!

  val base = specBase(ctx)
  val prefix = Option.option(ctx, Option.OPTION["path.prefix"])
  val suffix = Option.option(ctx, Option.OPTION["path.suffix"])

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

  if (method == null || !Option.allows(Option.option(ctx, Option.DERIVED.allowmethod), method)) {
    val allowMethod = Option.listText(Option.option(ctx, Option.OPTION["allow.method"]))
    throw ctx.makeError(
      "spec_method_allow",
      "Method \"" + (method ?: "") +
        "\" not allowed by SDK option " + Option.path("allow.method") + " value: \"" +
        allowMethod + "\"",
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

  // Whatever prepareAuth sets in the query, under whichever name, is a
  // credential, and so is what the caller sends under a scheme's name.
  val query = LinkedHashMap(spec.query)
  val names = credentialNames(ctx, configSets(ctx))

  val authed = utility.prepareAuth(ctx)

  authed.authquery = authed.query.entries
    .filter { !query.containsKey(it.key) || query[it.key] != it.value || placed("query", it.key) in names }
    .map { it.key }
    .toMutableList()

  ctx.spec = authed
  return authed
}


// An operation that declares servers goes to the first, unless the caller
// gave a base; any other goes to the client's base.
private fun specBase(ctx: Context): Any? {
  val server = (Struct.getprop(ctx.point, "servers") as? List<*>)?.firstOrNull()
  val given = Struct.getprop(Option.option(ctx, Option.DERIVED.server), "base")
  if (null == server || false != (given ?: true)) {
    return Option.option(ctx, Option.OPTION["base"])
  }
  val filled = serverUrl(ctx, server)
  if (filled.missing.isNotEmpty()) {
    val template = Struct.getprop(server, "template")
    throw ctx.makeError("server_var_required", "The server variable '" + filled.missing[0] +
      "' is required: operation \"" + ctx.op.name + "\" is sent to " +
      (if (template is String && "" != template) template else Struct.getprop(server, "url")) +
      ", which has no default for it. Pass it in the SDK option " + Option.path("server.variable") + ".")
  }
  return filled.url
}
