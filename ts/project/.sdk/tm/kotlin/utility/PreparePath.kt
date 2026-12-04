package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
fun preparePath(ctx: Context): String {
  var parts: MutableList<Any?>? = null
  val p = Struct.getprop(ctx.point, "parts")
  if (p is MutableList<*>) {
    parts = p as MutableList<Any?>
  }
  if (parts == null) {
    parts = mutableListOf()
  }

  return Struct.join(parts, "/", true)
}
