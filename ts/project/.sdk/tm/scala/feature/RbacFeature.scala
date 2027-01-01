package SCALAPACKAGE.feature

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core.{Context, Helpers, SdkClient}

// Client-side role/permission enforcement. Before an operation resolves its
// endpoint, the required permission is checked against the held permissions;
// a disallowed call is short-circuited with an `rbac_denied` error (via
// ctx.out["point"], which makePoint surfaces) and never touches the network.
// Required permissions come from `rules`, keyed by `<entity>.<op>:<action>`,
// `<entity>.<op>`, `<op>` or `*`, most specific first.
class RbacFeature extends BaseFeature("rbac", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null
  private var granted: JMap[String, java.lang.Boolean] = new LinkedHashMap[String, java.lang.Boolean]()

  private val lock = new Object()
  var allowed: Int = 0
  var denied: Int = 0
  var last: JMap[String, Object] = null

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    this.granted = new LinkedHashMap[String, java.lang.Boolean]()
    val permissions = FeatureOptions.foptStrList(this.options, "permissions")
    if (permissions != null) {
      val it = permissions.iterator()
      while (it.hasNext) this.granted.put(it.next(), java.lang.Boolean.TRUE)
    }
  }

  override def prePoint(ctx: Context): Unit = {
    if (!this.active) return

    val asked = required(ctx)
    val rules = asked.flatten
    if (rules.size < asked.size && FeatureOptions.foptBool(this.options, "deny", false)) reject(ctx, "<default-deny>")
    else if (rules.nonEmpty) {
      def granted(name: String): Boolean = java.lang.Boolean.TRUE == this.granted.get(name)
      (if (granted("*")) None else rules.find(rule => !granted(rule))) match {
        case Some(missing) => reject(ctx, missing)
        case None => track(ctx, rules.head, true)
      }
    }
  }

  // What the rules ask of each operation, none for one that has no rule.
  private def required(ctx: Context): Seq[Option[String]] = {
    val rules = FeatureOptions.foptMap(this.options, "rules")
    Helpers.opsHeld(ctx).map(held => Helpers.opKeys(ctx, held).toArray.toSeq
      .map(key => if (rules == null) null else rules.get(key)).collectFirst { case rule: String => rule })
  }

  private def reject(ctx: Context, required: String): Unit = {
    track(ctx, required, false)

    var opname = "?"
    if (ctx.op != null) opname = ctx.op.name
    val action = Helpers.opAction(ctx)
    if (action != null) opname = opname + ":" + action
    val err = ctx.makeError("rbac_denied",
      "Permission \"" + required + "\" required for operation \"" + opname + "\"")

    ctx.out.put("point", err)
  }

  private def track(ctx: Context, required: String, wasAllowed: Boolean): Unit = {
    var opname = ""
    if (ctx.op != null) opname = ctx.op.name
    val rec = new LinkedHashMap[String, Object]()
    rec.put("required", required)
    rec.put("allowed", java.lang.Boolean.valueOf(wasAllowed))
    rec.put("op", opname)
    val action = Helpers.opAction(ctx)
    if (action != null) rec.put("action", action)
    val record =
      if (ctx.utility == null || ctx.utility.clean == null) rec
      else {
        val out = Helpers.toMapAny(ctx.utility.clean(ctx, rec))
        if (out == null) rec else out
      }
    lock.synchronized {
      if (wasAllowed) this.allowed += 1 else this.denied += 1
      this.last = record
    }
  }
}
