package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.ParamDef
import KOTLINPACKAGE.utility.struct.Struct

fun param(ctx: Context, paramdef: ParamDef): Any? {
  val key = paramdef.name ?: ""

  val akey = paramAlias(ctx.point, key)
  val spec = ctx.spec
  if (spec != null && "" != akey &&
    Struct.getprop(ctx.reqmatch, key, null) == null && Struct.getprop(ctx.match, key, null) == null
  ) {
    spec.alias[akey] = key
  }

  return paramValue(ctx, ctx.point, key)
}

// The name a point gives a parameter in the call, if it renames it.
internal fun paramAlias(point: Map<String, Any?>?, key: String): String {
  if (point != null) {
    val alias = Helpers.toMapAny(Struct.getprop(point, "alias"))
    if (alias != null) {
      val ak = Struct.getprop(alias, key)
      if (ak is String) {
        return ak
      }
    }
  }
  return ""
}

// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
fun paramValue(ctx: Context, point: Map<String, Any?>?, key: String): Any? {
  val akey = paramAlias(point, key)

  var v = Struct.getprop(ctx.reqmatch, key, null)

  if (v == null) {
    v = Struct.getprop(ctx.match, key, null)
  }

  if (v == null && "" != akey) {
    v = Struct.getprop(ctx.reqmatch, akey, null)
  }

  if (v == null) {
    v = Struct.getprop(ctx.reqdata, key, null)
  }

  if (v == null) {
    v = Struct.getprop(ctx.data, key, null)
  }

  if (v == null && "" != akey) {
    v = Struct.getprop(ctx.reqdata, akey, null)
    if (v == null) {
      v = Struct.getprop(ctx.data, akey, null)
    }
  }

  if (v == null) {
    val pd = ParamDef.list(point).firstOrNull { key == it.name }
    if (pd != null) {
      v = paramDefault(ctx, key, pd.orig)
    }
  }

  return v
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
fun paramDefault(ctx: Context, name: String, orig: String? = null): Any? {
  val params = Struct.getprop(ctx.options, "params", null)

  var v = Struct.getprop(params, name, null)

  if (v == null && orig != null && orig.isNotEmpty()) {
    v = Struct.getprop(params, orig, null)
  }

  return v
}

// A model-names table beside the config it came from.
private class ModelNames(val config: Map<String, Any?>, val names: Map<String, List<String>>)

@Volatile
private var modelNamesLast: ModelNames? = null

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
private fun modelNames(config: Map<String, Any?>?): Map<String, List<String>> {
  val last = modelNamesLast
  if (config != null && last != null && last.config === config) {
    return last.names
  }

  val found = mutableMapOf<String, java.util.TreeSet<String>>()
  for (entity in (Struct.getprop(config, "entity", null) as? Map<*, *>)?.values ?: emptyList<Any?>()) {
    for (op in (Struct.getprop(entity, "op", null) as? Map<*, *>)?.values ?: emptyList<Any?>()) {
      for (point in Struct.getprop(op, "points", null) as? List<*> ?: emptyList<Any?>()) {
        for (pd in ParamDef.list(point as? Map<*, *>)) {
          val name = pd.name
          val orig = pd.orig
          if (!name.isNullOrEmpty() && !orig.isNullOrEmpty()) {
            found.getOrPut(orig) { java.util.TreeSet() }.add(name)
          }
        }
      }
    }
  }

  val names = found.mapValues { it.value.toList() }
  if (config != null) {
    modelNamesLast = ModelNames(config, names)
  }
  return names
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
private fun directDefault(ctx: Context, name: String): Any? {
  for (model in modelNames(ctx.config)[name] ?: emptyList()) {
    val v = paramDefault(ctx, model)
    if (v != null) {
      return v
    }
  }
  return paramDefault(ctx, name)
}

private val PLACEHOLDER = Regex("\\{([^{}/]+)\\}")

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
fun directParams(ctx: Context, path: String, params: Map<String, Any?>?): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  if (params != null) {
    out.putAll(params)
  }

  for (found in PLACEHOLDER.findAll(path)) {
    val name = found.groupValues[1]
    if (out[name] == null) {
      val v = directDefault(ctx, name)
      if (v != null) {
        out[name] = v
      }
    }
  }

  return out
}

// One argument a point declares, with the name it travels under and the
// value the call passes for it.
internal data class CallArg(val name: String, val wire: String, val v: Any?)

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. Unlike a path parameter, the entity's stored match and data
// never supply one.
internal fun callArgs(ctx: Context, kind: String): List<CallArg> {
  val point = ctx.point ?: return emptyList()
  val defs = Struct.getpath(point, listOf("args", kind)) as? List<*> ?: return emptyList()
  val out = mutableListOf<CallArg>()
  for (ad in defs) {
    val name = Struct.getprop(ad, "name")
    if (name !is String || name.isEmpty()) {
      continue
    }
    val orig = Struct.getprop(ad, "orig")
    val wire = if (orig is String && orig.isNotEmpty()) orig else name
    val v = Struct.getprop(ctx.reqmatch, name, null) ?: Struct.getprop(ctx.reqdata, name, null)
    out.add(CallArg(name, wire, v))
  }
  return out
}
