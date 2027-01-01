package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers

// The custom action a call names: `$action` in its own request argument,
// never in a response.
fun opAction(ctx: Context): String? {
  val req = if ("data" == ctx.op.input) ctx.reqdata else ctx.reqmatch
  val action = req["\$action"]
  return if (action is String && action.isNotEmpty()) action else null
}

/** An operation as it is looked up and filed: its name, and its action or null. */
data class Filed(val op: String, val action: String?)

private fun opCalled(ctx: Context): Filed = Filed(ctx.op.name.ifEmpty { "_" }, opAction(ctx))

// A file that a link moves is filed as its slot's own operation.
fun opFiled(ctx: Context): Filed = ctx.transfer?.get("filed") as? Filed ?: opCalled(ctx)

fun opsHeld(ctx: Context): List<Filed> = listOf(opCalled(ctx), opFiled(ctx))

// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
fun opKeys(ctx: Context, held: Filed = opCalled(ctx)): List<String> {
  // Operation holds `_` for an entity it was not given.
  var entity: String? = if ("" == ctx.op.entity || "_" == ctx.op.entity) null else ctx.op.entity
  if (entity == null) {
    entity = ctx.entity?.name
  }
  return opKeys(if (entity.isNullOrEmpty()) "_" else entity, held)
}

fun opKeys(entity: String, held: Filed): List<String> {
  val base = "$entity.${held.op}"
  val keys = listOf(base, held.op, "*")
  return if (held.action == null) keys else listOf("$base:${held.action}") + keys
}

// The key a call is filed under where a consumer reads it: the first key,
// with the caller's action cleaned as the `action` field of a record, so a
// sensitive key name masks it as a registered secret does.
fun opFileKey(ctx: Context): String {
  val filed = opFiled(ctx)
  val keys = opKeys(ctx, filed)
  val action = filed.action ?: return keys[0]
  val out = Helpers.toMapAny(ctx.utility?.clean?.invoke(ctx, linkedMapOf<String, Any?>("action" to action)))
  val cleaned = out?.get("action") as? String ?: action
  return keys[1] + ":" + cleaned
}
