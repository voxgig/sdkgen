package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.utility.struct.Struct

private val METHOD_MAP: Map<String, String> = mapOf(
  "create" to "POST",
  "update" to "PUT",
  "load" to "GET",
  "list" to "GET",
  "remove" to "DELETE",
  "patch" to "PATCH",
)

fun prepareMethod(ctx: Context): String? {
  val opname = ctx.op.name

  // The API definition is authoritative: a POST-only or PATCH-based API
  // exposes `update` as POST or PATCH, not the PUT the op name implies.
  // Only fall back to the op-name convention when the point has no method.
  val pm = Struct.getprop(ctx.point, "method")
  if (pm is String && "" != pm) {
    return pm.uppercase()
  }

  // No default: an op name outside the convention resolves to NO method,
  // exactly as the ts reference (`methodMap[key]` is undefined there).
  // The silent-pass engine hid a stray "GET" fallback here; the shared
  // corpus (prepareMethod, opname "bad" -> null) pins it now.
  return METHOD_MAP[opname]
}
