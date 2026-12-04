package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.RawFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

fun resultBasic(ctx: Context): KOTLINPACKAGE.core.Result {
  val response = ctx.response
  val result = ctx.result

  if (result != null && response != null) {
    result.status = response.status
    result.statusText = response.statusText

    if (result.status >= 400) {
      val msg = "request: " + result.status + ": " + result.statusText
      val existing = result.err
      if (existing != null) {
        val prevmsg = existing.message
        result.err = ctx.makeError("request_status", "$prevmsg: $msg")
      } else {
        result.err = ctx.makeError("request_status", msg)
      }
    } else if (response.err != null) {
      result.err = response.err
    }
  }

  return result!!
}

const val ERROR_BODY_MAX = 65536

// An error answer's body, given as a stream, read to a bound: the rest is let go.
private fun boundedError(response: KOTLINPACKAGE.core.Response) {
  val stream = (response.stream ?: response.body) as? java.io.InputStream ?: return
  val text = try {
    stream.use { String(it.readNBytes(ERROR_BODY_MAX), Charsets.UTF_8) }
  } catch (e: java.io.IOException) {
    ""
  }
  response.stream = null
  response.body = text
  val json = if (text.isBlank()) null else try {
    Json.parse(text)
  } catch (e: RuntimeException) {
    null
  }
  response.jsonFunc = java.util.function.Supplier { json }
}

fun resultBody(ctx: Context): KOTLINPACKAGE.core.Result {
  val response = ctx.response
  val result = ctx.result

  if (result != null) {
    @Suppress("UNCHECKED_CAST")
    val raw = ctx.utility?.codec?.get("raw") as? RawFn
    if (response != null && raw != null &&
      "raw" == Struct.getprop(Struct.getprop(ctx.point, "response", null), "kind", null) &&
      result.err == null && response.err == null && result.status < 400) {
      raw(ctx)
      return result
    }
    if (response != null && 400 <= result.status &&
      true == Struct.getprop(Struct.getprop(ctx.point, "response", null), "binary", null)) {
      boundedError(response)
    }
    if (response != null && response.jsonFunc != null && response.body != null) {
      result.body = response.jsonFunc!!.get()
    }
    (response?.body as? String)?.let { result.text = it }
    if (response != null && response.unreadable) {
      result.err = KOTLINPACKAGE.core.Response.unreadableBody(ctx, result.status, result.headers,
        response.body, ctx.spec?.headers, result.err)
    }
  }

  return result!!
}

fun resultHeaders(ctx: Context): KOTLINPACKAGE.core.Result {
  val response = ctx.response
  val result = ctx.result

  if (result != null) {
    if (response != null && response.headers != null) {
      val hm = Helpers.toMapAny(response.headers)
      result.headers = hm ?: linkedMapOf()
    } else {
      result.headers = linkedMapOf()
    }
  }

  return result!!
}

// `$action` selects the point (see makePoint); it is never an API field, so
// the body is a copy without it. The caller's map is left untouched.
private fun stripAction(reqdata: Any?): Any? = omitKeys(reqdata, listOf("\$action"))

// A header, cookie or query argument travels where prepareHeaders or
// prepareQuery sends it, so the body is built from the request data without
// it, unless the point marks it as a field the body keeps.
private fun routedArgNames(ctx: Context): List<String> =
  (callArgs(ctx, "header") + callArgs(ctx, "cookie") + callArgs(ctx, "query")).map { it.name }
    .filter { !fieldArg(ctx, it) }

private fun fieldArg(ctx: Context, name: String): Boolean {
  val point = ctx.point ?: return false
  return listOf("header", "cookie", "query").any { kind ->
    val defs = Struct.getpath(point, listOf("args", kind)) as? List<*> ?: emptyList<Any?>()
    defs.any { name == Struct.getprop(it, "name") && true == Struct.getprop(it, "field") }
  }
}

private fun omitKeys(reqdata: Any?, names: List<String>): Any? {
  if (reqdata !is Map<*, *> || names.none { reqdata.containsKey(it) }) {
    return reqdata
  }
  val body = linkedMapOf<String, Any?>()
  for ((k, v) in reqdata) {
    if (k.toString() !in names) {
      body[k.toString()] = v
    }
  }
  return body
}

fun transformRequest(ctx: Context): Any? {
  if (ctx.spec != null) {
    ctx.spec!!.step = "reqform"
  }

  val reqdata = omitKeys(ctx.reqdata, routedArgNames(ctx))

  val transform = Helpers.toMapAny(Struct.getprop(ctx.point, "transform"))
    ?: return stripAction(reqdata)

  val reqform = Struct.getprop(transform, "req", null)
    ?: return stripAction(reqdata)

  val fields = bodyFields(reqform)

  val data = linkedMapOf<String, Any?>()
  data["reqdata"] = canonicalData(reqdata, fields)

  return stripAction(passThrough(ctx, reqdata, Struct.transform(data, reqform), fields))
}

private val FIELD_REF = Regex("^`reqdata\\.([A-Za-z_][A-Za-z0-9_]*)`$")

// The (original, canonical) name pairs of a request transform that maps each
// top-level body field to one request data field; null for any other shape.
private fun bodyFields(reqform: Any?): List<Pair<String, String>>? {
  if (reqform !is Map<*, *> || reqform.isEmpty()) {
    return null
  }
  return reqform.entries.map { (key, value) ->
    val ref = (value as? String)?.let { FIELD_REF.matchEntire(it) } ?: return null
    Pair(key.toString(), ref.groupValues[1])
  }
}

// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
private fun canonicalData(data: Any?, fields: List<Pair<String, String>>?): Any? {
  if (fields == null || data !is Map<*, *>) {
    return data
  }
  var out: MutableMap<String, Any?>? = null
  for ((orig, canon) in fields) {
    if (orig != canon && data[canon] == null && data[orig] != null) {
      if (out == null) {
        out = linkedMapOf()
        for ((k, v) in data) out[k.toString()] = v
      }
      out[canon] = data[orig]
    }
  }
  return out ?: data
}

// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
fun canonicalRequest(point: Any?, data: MutableMap<String, Any?>): MutableMap<String, Any?> {
  val transform = if (point == null) null else Helpers.toMapAny(Struct.getprop(point, "transform"))
  val fields = if (transform == null) null else bodyFields(Struct.getprop(transform, "req", null))
  if (fields == null) {
    return data
  }
  val out = linkedMapOf<String, Any?>()
  for ((k, v) in canonicalData(data, fields) as Map<*, *>) out[k.toString()] = v
  val canons = fields.map { it.second }.toSet()
  for ((orig, _) in fields) {
    if (orig !in canons) {
      out.remove(orig)
    }
  }
  return out
}

// A field the point neither sends nor routes keeps the name the caller gave.
@Suppress("UNCHECKED_CAST")
private fun passThrough(ctx: Context, data: Any?, body: Any?, fields: List<Pair<String, String>>?): Any? {
  val kind = if (ctx.point == null) null else Struct.getpath(ctx.point, listOf("body", "kind"))
  if (fields == null || data !is Map<*, *> || body !is MutableMap<*, *> || kind == "form" || kind == "multipart") {
    return body
  }
  val known = pointNames(ctx.point)
  for ((orig, canon) in fields) {
    known.add(orig)
    known.add(canon)
  }
  val out = body as MutableMap<String, Any?>
  for ((k, v) in data) {
    val key = k.toString()
    if (!out.containsKey(key) && key !in known && !key.startsWith("$")) {
      out[key] = v
    }
  }
  return out
}

// Every name, in either spelling, of a point's arguments and its id alias.
private fun pointNames(point: Any?): MutableSet<String> {
  val names = mutableSetOf<String>()
  if (point == null) {
    return names
  }
  for (kind in listOf("params", "header", "cookie", "query")) {
    val defs = Struct.getpath(point, listOf("args", kind))
    if (defs is List<*>) {
      for (ad in defs) {
        for (key in listOf("name", "orig")) {
          (Struct.getprop(ad, key, null) as? String)?.let { names.add(it) }
        }
      }
    }
  }
  val alias = Struct.getprop(point, "alias", null)
  if (alias is Map<*, *>) {
    for ((k, v) in alias) {
      names.add(k.toString())
      (v as? String)?.let { names.add(it) }
    }
  }
  return names
}

fun transformResponse(ctx: Context): Any? {
  val result = ctx.result

  if (ctx.spec != null) {
    ctx.spec!!.step = "resform"
  }

  if (result == null || !result.ok) {
    return null
  }

  val transform = Helpers.toMapAny(Struct.getprop(ctx.point, "transform"))
    ?: return null

  val resform = Struct.getprop(transform, "res", null)
    ?: return null

  val data = linkedMapOf<String, Any?>()
  data["ok"] = result.ok
  data["status"] = result.status
  data["statusText"] = result.statusText
  data["headers"] = result.headers
  data["body"] = result.body
  data["err"] = result.err
  data["resdata"] = result.resdata
  data["resmatch"] = result.resmatch

  val resdata = Struct.transform(data, resform)

  result.resdata = resdata
  return resdata
}
