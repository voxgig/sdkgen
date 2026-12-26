package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.EncodeFn
import KOTLINPACKAGE.utility.struct.Struct

fun prepareBody(ctx: Context): Any? {
  val kind = Struct.getprop(Struct.getprop(ctx.point, "body", null), "kind", null)
  var body: Any? = null

  if ("data" == ctx.op.input) {
    Sources.liftSources(ctx)

    if (Media.isRawRequest(ctx.point)) {
      val raw = ctx.sources?.get(Media.RAW_BODY)
      if (raw is BinarySource) return raw.data
      if (raw is BinarySourceBase) return BodyPlan(listOf(raw), raw.type)
      return Media.rawBody(ctx, raw)
    }

    body = ctx.utility!!.transformRequest(ctx)

    if ("form" == kind || "multipart" == kind) {
      return encodeBody(ctx, kind as String, body)
    }
  } else {
    val fields = Struct.getprop(ctx.point, "fields")
    if (fields is List<*> && fields.isNotEmpty()) body = matchBody(ctx, fields)
  }

  return if ("none" == kind) undeclaredBody(ctx, body) else body
}

// The definition declares no body, so one goes out only where the call gives more
// than the operation's arguments. Without one, no content type is left to declare it.
private fun undeclaredBody(ctx: Context, body: Any?): Any? {
  if (!Struct.isempty(body)) return body
  if (placed("header", "content-type") !in ownNames(ctx)) {
    ctx.spec?.headers?.let { dropHeaders(it, listOf("content-type")) }
  }
  return null
}

// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
@Suppress("UNCHECKED_CAST")
private fun encodeBody(ctx: Context, kind: String, data: Any?): Any? {
  val encode = ctx.utility!!.codec[kind] as? EncodeFn
    ?: throw ctx.makeError("body_codec_missing", "This SDK was generated without a $kind encoder.")

  val encoded = encode(ctx, data, ctx.sources ?: mapOf())

  val headers = ctx.spec?.headers
  if (headers != null) {
    headers.keys.removeIf { it.lowercase() == "content-type" }
    headers["content-type"] = encoded["type"]
  }

  return encoded["body"]
}

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
private fun matchBody(ctx: Context, fields: List<*>): MutableMap<String, Any?> {
  val point = ctx.point
  val routed = mutableListOf<Any?>()
  (Struct.getprop(point, "params") as? List<*>)?.let { routed.addAll(it) }
  (Struct.getpath(point, listOf("args", "params")) as? List<*>)?.forEach {
    routed.add(Struct.getprop(it, "name"))
  }
  for (kind in listOf("header", "cookie", "query")) {
    (Struct.getpath(point, listOf("args", kind)) as? List<*>)?.forEach {
      if (true != Struct.getprop(it, "field")) routed.add(Struct.getprop(it, "name"))
    }
  }

  val body = linkedMapOf<String, Any?>()
  for (name in fields) {
    if (name !is String) {
      continue
    }
    val v = Struct.getprop(ctx.reqmatch, name, null)
    if (v != null && "\$action" != name && name !in routed) {
      body[name] = v
    }
  }
  return body
}
