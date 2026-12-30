package SCALAPACKAGE.utility

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object MakeSpec {
  def makeSpec(ctx: Context): Spec = {
    // A PreSpec feature hook (e.g. validate) may short-circuit by storing an
    // error here; surface it before the request is built, the same way
    // makePoint surfaces out["point"].
    ctx.out.get("spec") match {
      case e: RuntimeException => throw e
      case s: Spec => ctx.spec = s; return ctx.spec
      case _ =>
    }

    val point = ctx.point
    val utility = ctx.utility

    val base = specBase(ctx)
    val prefix = OptionUtility.option(ctx, OptionUtility.OPTION.get("path.prefix"))
    val suffix = OptionUtility.option(ctx, OptionUtility.OPTION.get("path.suffix"))

    val parts = Struct.getprop(point, "parts")

    val specmap = new LinkedHashMap[String, Object]()
    specmap.put("base", base match { case s: String => s; case _ => "" })
    specmap.put("prefix", prefix match { case s: String => s; case _ => "" })
    parts match { case _: JList[_] => specmap.put("parts", parts); case _ => }
    specmap.put("suffix", suffix match { case s: String => s; case _ => "" })
    specmap.put("step", "start")
    ctx.spec = new Spec(specmap)

    ctx.spec.method = utility.prepareMethod(ctx)

    if (!OptionUtility.allows(OptionUtility.option(ctx, OptionUtility.DERIVED.allowmethod), ctx.spec.method)) {
      val allowMethod = OptionUtility.listText(OptionUtility.option(ctx, OptionUtility.OPTION.get("allow.method")))
      throw ctx.makeError("spec_method_allow",
        "Method \"" + ctx.spec.method + "\" not allowed by SDK option " + OptionUtility.path("allow.method") +
          " value: \"" + allowMethod + "\"")
    }

    ctx.spec.params = utility.prepareParams(ctx)
    ctx.spec.query = utility.prepareQuery(ctx)
    ctx.spec.headers = utility.prepareHeaders(ctx)

    // A call's accept names one declared response type, and wins over the client's.
    if (ctx.ctrl != null && ctx.ctrl.accept != null) {
      val want = ctx.ctrl.accept
      val accept = Media.chosenMedia(ctx.point, want)
      if (accept == null) {
        val declared = String.join(", ", Media.declaredMedia(ctx.point))
        throw ctx.makeError("spec_accept_undeclared", "Accept \"" + want +
          "\" is not a response type operation \"" + ctx.op.name + "\" declares (declared: " +
          (if (declared.isEmpty) "none" else declared) + ").")
      }
      ctx.spec.headers.keySet().removeIf((key: String) => "accept".equalsIgnoreCase(key))
      ctx.spec.headers.put("accept", accept)
    }

    val pkind = Struct.getprop(ctx.point, "kind") match {
      case s: String => s
      case _ => ""
    }

    if ("graphql" == pkind) {
      // GraphQL addresses one endpoint: no path parts, no query string, and
      // the body carries the operation. prepareBody is skipped deliberately
      // — it builds only a REST body, whereas every GraphQL op
      // posts one, including load/list/remove.
      ctx.spec.body = utility.graphqlBody(ctx)
      ctx.spec.path = ""
      // prepareQuery already copied the op's match arguments into the query
      // string. Those same values are bound as operation variables, so
      // leaving them would send /graphql?id=i1.
      ctx.spec.query = new LinkedHashMap[String, Object]()
      ctx.spec.headers.put("content-type", Graphql.ContentType)
    } else {
      ctx.spec.body = utility.prepareBody(ctx)
      ctx.spec.path = utility.preparePath(ctx)
    }

    if (ctx.ctrl.explain != null) ctx.ctrl.explain.put("spec", ctx.spec)

    // Whatever prepareAuth sets in the query, under whichever name, is a
    // credential, and so is what the caller sends under a scheme's name.
    val query = new LinkedHashMap[String, Object]()
    if (ctx.spec.query != null) query.putAll(ctx.spec.query)

    val spec = utility.prepareAuth(ctx)
    val names = PrepareHeaders.credentialNames(ctx, PrepareHeaders.configSets(ctx))
    val authquery = new java.util.ArrayList[String]()
    if (spec.query != null) {
      val qit = spec.query.entrySet().iterator()
      while (qit.hasNext) {
        val entry = qit.next()
        if (!query.containsKey(entry.getKey) ||
          !java.util.Objects.equals(query.get(entry.getKey), entry.getValue) ||
          names.contains(PrepareHeaders.placed("query", entry.getKey))) {
          authquery.add(entry.getKey)
        }
      }
    }
    spec.authquery = authquery
    ctx.spec = spec
    spec
  }

  // An operation that declares servers goes to the first, unless the caller
  // gave a base; any other goes to the client's base.
  private def specBase(ctx: Context): Object = {
    val server = Struct.getprop(ctx.point, "servers") match {
      case l: JList[_] if !l.isEmpty => l.get(0).asInstanceOf[Object]
      case _ => null
    }
    val based = Struct.getprop(OptionUtility.option(ctx, OptionUtility.DERIVED.server), "base")
    if (server == null || java.lang.Boolean.FALSE != (if (based == null) java.lang.Boolean.TRUE else based)) {
      return OptionUtility.option(ctx, OptionUtility.OPTION.get("base"))
    }
    val filled = Origin.serverUrl(ctx, server)
    if (filled.missing.nonEmpty) {
      val template = Struct.getprop(server, "template")
      throw ctx.makeError("server_var_required", "The server variable '" + filled.missing.head +
        "' is required: operation \"" + (if (ctx.op == null) "_" else ctx.op.name) + "\" is sent to " +
        (template match {
          case t: String if t.nonEmpty => t
          case _ => Struct.getprop(server, "url")
        }) + ", which has no default for it. Pass it in the SDK option " +
        OptionUtility.path("server.variable") + ".")
    }
    filled.url
  }
}
