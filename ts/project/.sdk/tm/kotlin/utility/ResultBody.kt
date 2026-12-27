package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.RawFn
import KOTLINPACKAGE.utility.struct.Struct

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
    } else if (response != null && result.err != null) {
      release(response)
    }
    (response?.body as? String)?.let { result.text = it }
    if (response != null && response.unreadable) {
      result.err = KOTLINPACKAGE.core.Response.unreadableBody(ctx, result.status, result.headers,
        response.body, ctx.spec?.headers, result.err)
    }
  }

  return result!!
}
