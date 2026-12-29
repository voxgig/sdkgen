package KOTLINPACKAGE.utility

import java.io.InputStream
import java.util.function.Supplier

import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.utility.struct.Struct

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.
object Media {

  // The data key holding a raw request body. Like `$action`, it can never be
  // a declared argument name.
  const val RAW_BODY = "\$body"

  // A body's text as the JSON parser takes it, without a byte-order mark at
  // its start.
  fun jsonText(text: String): String = text.removePrefix("\uFEFF")

  /** The json of an answer whose text its transport has read already. */
  class TextJson(private val text: String, private val value: Any?) : Supplier<Any?> {
    @Volatile
    private var taken = false

    override fun get(): Any? {
      this.taken = true
      return this.value
    }

    companion object {
      // Whether a reading of the answer's text would give what its json is to
      // give. One who took that value may have changed it, so not once it is taken.
      fun unread(answer: Map<*, *>): Boolean {
        val json = answer["json"] as? TextJson
        return json != null && !json.taken && json.text == answer["body"]
      }
    }
  }

  fun isJsonMedia(media: Any?): Boolean {
    val m = (media as? String ?: "").split(";", limit = 2)[0].trim().lowercase()
    return "application/json" == m || "text/json" == m || m.endsWith("+json")
  }

  // A server's event stream: text, and no record. A 204 or a 304 has no body.
  fun isEventStream(status: Int, headers: Any?): Boolean =
    status < 400 && 204 != status && 304 != status && "text/event-stream" ==
      Transfer.essence(KOTLINPACKAGE.core.Response.headerValue(headers, "content-type"))

  // Every response type a point declares, in model order.
  fun declaredMedia(point: Any?): List<String> {
    val res = Struct.getprop(point, "response", null)
    val types = mutableListOf<String>()
    (Struct.getprop(res, "media", null) as? String)?.takeIf { it.isNotEmpty() }?.let { types.add(it) }
    val alts = Struct.getprop(res, "alternatives", null)
    if (alts is List<*>) {
      for (alt in alts) {
        (Struct.getprop(alt, "media", null) as? String)?.takeIf { it.isNotEmpty() }?.let { types.add(it) }
      }
    }
    return types
  }

  // The declared type a call names with ctrl.accept, in its declared spelling.
  fun chosenMedia(point: Any?, accept: String): String? {
    val want = accept.trim().lowercase()
    return declaredMedia(point).firstOrNull { want == it.lowercase() }
  }

  // The declared JSON type alone, else every declared type in the model's
  // order; null when no success response declares a body.
  fun acceptOf(point: Any?): String? {
    val res = Struct.getprop(point, "response", null)
    val media = Struct.getprop(res, "media", null) as? String
    if (media.isNullOrEmpty()) return null
    if ("json" == Struct.getprop(res, "kind", null)) return media
    val types = mutableListOf(media)
    val alts = Struct.getprop(res, "alternatives", null)
    if (alts is List<*>) {
      for (alt in alts) {
        val m = Struct.getprop(alt, "media", null) as? String
        if (!m.isNullOrEmpty()) types.add(m)
      }
    }
    return types.joinToString(", ")
  }

  fun isRawRequest(point: Any?): Boolean =
    "raw" == Struct.getprop(Struct.getprop(point, "body", null), "kind", null)

  fun isJsonRequest(point: Any?): Boolean =
    "json" == Struct.getprop(Struct.getprop(point, "body", null), "kind", null)

  // Bytes, a stream and a text go as given, but a text on a point that declares
  // a JSON body is JSON, as every other value is. Where it declares none, a body
  // JSON has no form for is the transport's to send, but not a file source.
  fun requestBody(point: Any?, body: Any): Any {
    if (body is ByteArray || body is InputStream) {
      return body
    }
    val json = isJsonRequest(point)
    if (body is CharSequence && !json) {
      return body.toString()
    }
    val value = plain(body)
    return if (null == value || json || hasForm(value) || value is BinarySource) jsonBody(value) else value
  }

  private fun hasHeader(headers: Map<String, Any?>, name: String): Boolean =
    headers.keys.any { it.lowercase() == name }

  // A caller's accept wins. A declared request type replaces each JSON
  // content-type, the SDK default, and leaves any other the caller set.
  fun headers(point: Any?, headers: MutableMap<String, Any?>): MutableMap<String, Any?> {
    val accept = acceptOf(point)
    if (accept != null && !hasHeader(headers, "accept")) {
      headers["accept"] = accept
    }

    val body = Struct.getprop(point, "body", null)
    val kind = Struct.getprop(body, "kind", null)
    val media = Struct.getprop(body, "media", null) as? String
    if (("raw" == kind || "json" == kind) && !media.isNullOrEmpty()) {
      headers.entries.removeIf { it.key.lowercase() == "content-type" && isJsonMedia(it.value) }
      if (!hasHeader(headers, "content-type")) {
        headers["content-type"] = media
      }
    }

    return headers
  }

  // Bytes, an InputStream or a String, sent as they are. A caller's bare
  // InputStream is read once, so it is read here, before the first attempt,
  // within maxBuffer, and a retry sends the same bytes again. Past the bound
  // the read stops and the call fails before any request.
  fun rawBody(ctx: KOTLINPACKAGE.core.Context?, body: Any?): Any? {
    if (body !is InputStream) {
      return body
    }
    val max = maxBuffer(ctx)
    val out = java.io.ByteArrayOutputStream()
    val buf = ByteArray(8192)
    try {
      var n = body.read(buf)
      while (0 <= n) {
        if (max < out.size().toLong() + n) {
          body.close()
          val msg = "A stream given as the body is read into memory before it is sent, and " +
            "this one is longer than " + Option.path("limit.buffer") + " ($max bytes): send it as " +
            "client.binary.stream(...), which the binary feature streams."
          throw ctx?.makeError("binary_too_large", msg)
            ?: KOTLINPACKAGE.core.SdkError("binary_too_large", msg, null)
        }
        out.write(buf, 0, n)
        n = body.read(buf)
      }
    } catch (e: java.io.IOException) {
      throw java.io.UncheckedIOException(e)
    }
    return out.toByteArray()
  }

  internal fun maxBuffer(ctx: KOTLINPACKAGE.core.Context?): Long {
    val fallback = Transfer.numericOption(
      Option.walk(KOTLINPACKAGE.core.Schema.optspec, Option.path("limit.buffer")), 16777216L)
    return Transfer.numericOption(Option.option(ctx, Option.OPTION["limit.buffer"]), fallback)
  }
}
