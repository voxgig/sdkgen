package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.utility.struct.Struct

fun makeFetchDef(ctx: Context): MutableMap<String, Any?> {
  val spec = ctx.spec
    ?: throw ctx.makeError("fetchdef_no_spec", "Expected context spec property to be defined.")

  if (ctx.result == null) {
    ctx.result = Result(linkedMapOf())
  }

  spec.step = "prepare"

  // A hook may have set these.
  spec.params = Helpers.toMapAny(plain(spec.params)) ?: linkedMapOf()
  spec.query = Helpers.toMapAny(plain(spec.query)) ?: linkedMapOf()
  refuseTextless(ctx, spec)

  val url = ctx.utility!!.makeUrl(ctx)

  spec.url = url
  dropUnusedType(ctx, spec)

  val fetchdef = linkedMapOf<String, Any?>()
  fetchdef["url"] = url
  fetchdef["method"] = spec.method
  fetchdef["headers"] = spec.headers
  ctx.ctrl.signal?.let { fetchdef["signal"] = it }

  val transfer = Transfer.transferOf(ctx)
  if (transfer != null) {
    fetchdef["transfer"] = transfer
  }

  // The core read, without the binary feature, asks for the bytes as stored.
  if (transfer != null && "read" == transfer["direction"] && transfer["receive"] !is Function2<*, *, *>) {
    val headers = linkedMapOf<String, Any?>()
    (fetchdef["headers"] as? Map<*, *>)?.forEach { (k, v) ->
      if (!"accept-encoding".equals(k.toString(), ignoreCase = true)) headers[k.toString()] = v
    }
    headers["accept-encoding"] = "identity"
    fetchdef["headers"] = headers
  }

  val body = spec.body
  if (body is BodyPlan) {
    if (body.spent) {
      throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one " +
        "has been: build a new one to send it again.")
    }
    planBody(ctx, body, fetchdef)
  } else if (body != null) {
    fetchdef["body"] = try {
      Media.requestBody(ctx.point, body)
    } catch (err: IllegalArgumentException) {
      // The error holds a copy of the body, which one that holds itself would never end.
      spec.body = bodyForm(body)
      throw ctx.makeError("request_body_encode", err.message ?: "")
    }
  }

  return fetchdef
}

// A value that the URL or a header has no text for is refused by the name its
// call gives it. A GraphQL operation's parameters travel in its body.
private fun refuseTextless(ctx: Context, spec: Spec) {
  fun refuse(name: String, value: Any?, deep: Boolean = false) {
    val refusal = textless(value, name, deep) ?: return
    // The error holds a copy of the headers, which one that holds itself would never end.
    spec.headers = Helpers.toMapAny(plain(spec.headers)) ?: linkedMapOf()
    throw ctx.makeError("request_param_encode", refusal)
  }
  if ("graphql" != Struct.getprop(ctx.point, "kind")) {
    for ((name, value) in spec.params) refuse(givenName(ctx, name, paramAlias(ctx.point, name)), value)
  }
  for ((wire, value) in spec.query) {
    val arg = queryArg(ctx.point, wire)
    val name = Struct.getprop(arg, "name") as? String ?: wire
    refuse(givenName(ctx, name, wire), value, "deepObject" == Struct.getprop(arg, "style"))
  }
  for (arg in carriedArgs(ctx, "header") + carriedArgs(ctx, "cookie")) refuse(arg.name, arg.v)
  for ((name, value) in headerMap(ctx.ctrl.headers).orEmpty()) refuse(name, value)
  for ((name, value) in spec.headers) refuse(name, value)
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
private fun dropUnusedType(ctx: Context, spec: Spec) {
  val bare = spec.body == null && spec.method !in listOf("GET", "HEAD")
  if (bare && placed("header", "content-type") !in ownNames(ctx)) {
    dropHeaders(spec.headers, listOf("content-type"))
  }
}

// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
internal fun planBody(
  ctx: Context,
  plan: BodyPlan,
  fetchdef: MutableMap<String, Any?>,
  transfer: MutableMap<String, Any?>? = ctx.transfer,
) {
  fetchdef["body"] = plan.open(ctx, transfer)
  val headers = linkedMapOf<String, Any?>()
  (fetchdef["headers"] as? Map<*, *>)?.forEach { (k, v) ->
    if (!"content-length".equals(k.toString(), ignoreCase = true)) headers[k.toString()] = v
  }
  val size = plan.size
  if (0 <= size) {
    headers["content-length"] = size.toString()
  }
  fetchdef["headers"] = headers
  if (plan.replayable) {
    fetchdef["reopen"] = { plan.open(ctx, transfer) }
  }
}
