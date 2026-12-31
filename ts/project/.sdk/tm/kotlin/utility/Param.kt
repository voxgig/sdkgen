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
    v = plain(Struct.getprop(ctx.match, key, null))
  }

  if (v == null && "" != akey) {
    v = Struct.getprop(ctx.reqmatch, akey, null)
  }

  if (v == null) {
    v = Struct.getprop(ctx.reqdata, key, null)
  }

  if (v == null) {
    v = plain(Struct.getprop(ctx.data, key, null))
  }

  if (v == null && "" != akey) {
    v = Struct.getprop(ctx.reqdata, akey, null)
    if (v == null) {
      v = plain(Struct.getprop(ctx.data, akey, null))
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

// The name a call gives an argument: the model's, unless only the other is given.
internal fun givenName(ctx: Context, name: String, other: String): String {
  val gives = { key: String ->
    listOf(ctx.reqmatch, ctx.reqdata, ctx.match, ctx.data).any { Struct.getprop(it, key, null) != null }
  }
  return if ("" != other && !gives(name) && gives(other)) other else name
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
fun paramDefault(ctx: Context, name: String, orig: String? = null): Any? {
  val params = Option.option(ctx, Option.OPTION["params"])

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

// The names of the {name} placeholders in a text, in order.
internal fun pathNames(text: Any?): List<String> =
  PLACEHOLDER.findAll(text as? String ?: "").map { it.groupValues[1] }.toList()

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
fun directParams(ctx: Context, path: String, params: Map<String, Any?>?): MutableMap<String, Any?> {
  val out = linkedMapOf<String, Any?>()
  if (params != null) {
    out.putAll(params)
  }

  for (name in pathNames(path)) {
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
internal data class CallArg(val name: String, val wire: String, val v: Any?, val held: Boolean)

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. The entity's stored match gives one only to a call through a
// binary handle, which takes none of its own; no stored data gives one.
internal fun callArgs(ctx: Context, kind: String): List<CallArg> {
  val out = mutableListOf<CallArg>()
  for (ad in declaredArgs(ctx.point, kind)) {
    val name = argText(ad, "name") ?: continue
    val own = Struct.getprop(ctx.reqmatch, name, null) ?: Struct.getprop(ctx.reqdata, name, null)
    val v = plain(own ?: heldArg(ctx, ctx.point, ad))
    out.add(CallArg(name, argText(ad, "orig") ?: name, v, own == null && v != null))
  }
  return out
}

fun declaredArgs(point: Map<String, Any?>?, kind: String): List<Any?> =
  if (point == null) emptyList() else Struct.getpath(point, listOf("args", kind)) as? List<*> ?: emptyList<Any?>()

// The query parameter of a name: the one sent under it, else the one the model calls so.
internal fun queryArg(point: Map<String, Any?>?, name: String): Any? {
  val args = declaredArgs(point, "query")
  return args.firstOrNull { name == argText(it, "orig") } ?: args.firstOrNull { name == argText(it, "name") }
}

private fun argText(arg: Any?, key: String): String? =
  (Struct.getprop(arg, key, null) as? String)?.ifEmpty { null }

// Whether a binary handle, or an upload session, makes the call.
fun throughHandle(ctx: Context): Boolean = ctx.ctrl.transfer != null

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
private fun heldArg(ctx: Context, point: Map<String, Any?>?, arg: Any?): Any? {
  if (!throughHandle(ctx)) {
    return null
  }
  val orig = argText(arg, "orig")
  val v = plain(Struct.getprop(ctx.match, argText(arg, "name"), null))
  if (v != null || orig == null) {
    return v
  }
  val other = listOf("params", "query", "header", "cookie").any { kind ->
    declaredArgs(point, kind).any { orig == argText(it, "name") }
  }
  return if (other) null else plain(Struct.getprop(ctx.match, orig, null))
}

// That or, for a query argument, what the client's params option gives.
fun handleArg(ctx: Context, point: Map<String, Any?>?, kind: String, arg: Any?): Any? =
  heldArg(ctx, point, arg) ?: if ("query" == kind && throughHandle(ctx))
    paramDefault(ctx, argText(arg, "name").orEmpty(), argText(arg, "orig")) else null
