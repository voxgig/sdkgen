package SCALAPACKAGE.core

// Small shared conversions used across the ProjectName SDK runtime.

import java.util.{LinkedHashMap, List => JList, Map => JMap}

// An operation as it is looked up and filed: its name, and its action or null.
final case class Filed(op: String, action: String)

object Helpers {

  // unsupportedOp is thrown by entity stub methods for operations the
  // underlying API spec doesn't define. The static SdkEntity contract
  // requires every CRUD method on every entity, so absent ops must still be
  // callable — they error at runtime instead of failing to compile.
  // The custom action a call names: `$action` in its own request argument,
  // never in a response.
  def opAction(ctx: Context): String = {
    if (ctx == null || ctx.op == null) return null
    val req = if ("data" == ctx.op.input) ctx.reqdata else ctx.reqmatch
    if (req == null) return null
    req.get("$action") match {
      case s: String if s.nonEmpty => s
      case _ => null
    }
  }

  private def opCalled(ctx: Context): Filed = {
    val name = if (ctx == null || ctx.op == null) null else ctx.op.name
    Filed(if (name == null || name.isEmpty) "_" else name, opAction(ctx))
  }

  // A file that a link moves is filed as its slot's own operation.
  def opFiled(ctx: Context): Filed =
    (if (ctx == null || ctx.transfer == null) null else ctx.transfer.get("filed")) match {
      case filed: Filed => filed
      case _ => opCalled(ctx)
    }

  def opsHeld(ctx: Context): Seq[Filed] = Seq(opCalled(ctx), opFiled(ctx))

  // The keys an operation is looked up and filed by, most specific first:
  // `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
  def opKeys(ctx: Context): JList[String] = opKeys(ctx, opCalled(ctx))

  def opKeys(ctx: Context, held: Filed): JList[String] = {
    val op = if (ctx == null) null else ctx.op
    // Operation holds `_` for an entity it was not given.
    var entity: String =
      if (op == null || op.entity == null || op.entity.isEmpty || "_" == op.entity) null
      else op.entity
    if (entity == null && ctx != null && ctx.entity != null) entity = ctx.entity.getName()
    opKeys(if (entity == null || entity.isEmpty) "_" else entity, held)
  }

  def opKeys(entity: String, held: Filed): JList[String] = {
    val base = entity + "." + held.op
    if (held.action == null) JList.of(base, held.op, "*")
    else JList.of(base + ":" + held.action, base, held.op, "*")
  }

  // The key a call is filed under where a consumer reads it: the first key,
  // with the caller's action cleaned as the `action` field of a record, so a
  // sensitive key name masks it as a registered secret does.
  def opFileKey(ctx: Context): String = {
    val filed = opFiled(ctx)
    val keys = opKeys(ctx, filed)
    var action = filed.action
    if (action == null) return keys.get(0)
    if (ctx.utility != null && ctx.utility.clean != null) {
      val rec = new LinkedHashMap[String, Object]()
      rec.put("action", action)
      val out = toMapAny(ctx.utility.clean(ctx, rec))
      if (out != null) out.get("action") match { case s: String => action = s; case _ => }
    }
    keys.get(1) + ":" + action
  }

  // Whether a comma-separated allow option names the item: whole names, any case.
  def allowed(names: Object, item: String): Boolean = names match {
    case list: String if null != item && item.nonEmpty =>
      list.split(",", -1).exists(_.trim.equalsIgnoreCase(item))
    case _ => false
  }

  def unsupportedOp(opname: String, entityname: String): SdkError =
    new SdkError("op_unsupported",
      "operation '" + opname + "' not supported by entity '" + entityname + "'", null)

  def toMapAny(v: Object): JMap[String, Object] = v match {
    case null => null
    case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
    case _ => null
  }

  def toInt(v: Object): Int = v match {
    case n: java.lang.Number => n.intValue()
    case _ => -1
  }

  def toLong(v: Object, dflt: Long): Long = v match {
    case n: java.lang.Number => n.longValue()
    case _ => dflt
  }

  def getCtxProp(m: JMap[String, Object], key: String): Object =
    if (m == null) null else m.get(key)

  // Convenience mutable-map/list constructors (java.util for Struct interop).
  def jmap(): LinkedHashMap[String, Object] = new LinkedHashMap[String, Object]()
}
