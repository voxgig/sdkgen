package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
fun prepareQuery(ctx: Context): MutableMap<String, Any?> {
  val point = ctx.point
  val reqmatch = ctx.reqmatch

  val params: MutableList<Any?> = mutableListOf()
  if (point != null) {
    val p = Struct.getprop(point, "params")
    if (p is MutableList<*>) {
      params.addAll(p as MutableList<Any?>)
    }
    // A path parameter travels in the path. The generated config lists them
    // as args.params, which prepareParams reads; params is the older list.
    val pl = Struct.getpath(point, listOf("args", "params"))
    if (pl is List<*>) {
      for (pd in pl) {
        val name = Struct.getprop(pd, "name")
        if (name is String) {
          params.add(name)
        }
      }
    }
    // A header or cookie parameter travels in the headers, which prepareHeaders
    // fills, and a field the point's body declares travels in the body, which
    // prepareBody fills, unless a query parameter shares its name: then both
    // are sent.
    val declared = (Struct.getpath(point, listOf("args", "query")) as? List<*>)
      ?.map { Struct.getprop(it, "name") } ?: emptyList()
    val located = listOf(Struct.getpath(point, listOf("args", "header")),
      Struct.getpath(point, listOf("args", "cookie"))).flatMap { (it as? List<*>) ?: emptyList() }
    for (name in located.map { Struct.getprop(it, "name") } + ((Struct.getprop(point, "fields") as? List<*>) ?: emptyList())) {
      if (name is String && name !in declared) {
        params.add(name)
      }
    }
  }

  // A query parameter travels under the name the definition gives it, its
  // orig, which the model may have renamed for the caller.
  val wire = mutableMapOf<String, String>()
  if (point != null) {
    val ql = Struct.getpath(point, listOf("args", "query"))
    if (ql is List<*>) {
      for (qd in ql) {
        val name = Struct.getprop(qd, "name")
        val orig = Struct.getprop(qd, "orig")
        if (name is String && orig is String && orig.isNotEmpty()) {
          wire[name] = orig
        }
      }
    }
  }

  val out = linkedMapOf<String, Any?>()
  for (item in Struct.items(reqmatch)) {
    val key = if (item[0] is String) item[0] as String else ""
    val v = item[1]
    if (v != null && "\$action" != key && !containsStr(params, key)) {
      out[wire[key] ?: key] = v
    }
  }

  // A create or update passes its query arguments in its data, and the
  // client's params option gives one the call does not.
  for (arg in callArgs(ctx, "query")) {
    if (containsStr(params, arg.name)) {
      continue
    }
    var v = arg.v
    if (v == null && out[arg.wire] == null) {
      v = paramDefault(ctx, arg.name, arg.wire)
    }
    if (v != null) {
      out[arg.wire] = v
    }
  }

  return out
}

private fun containsStr(list: List<Any?>, s: String): Boolean {
  for (v in list) {
    if (v is String && v == s) {
      return true
    }
  }
  return false
}
