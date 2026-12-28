package KOTLINPACKAGE.core

import java.util.function.Supplier

import KOTLINPACKAGE.utility.struct.Struct

/** A transport-level response (thin wrapper over the fetcher's map shape). */
@Suppress("UNCHECKED_CAST")
class Response(resmap: Map<String, Any?>?) {

  var status: Int = -1
  var statusText: String = ""
  var headers: Any? = null
  var jsonFunc: Supplier<Any?>? = null
  // An answer that names no body is read by its json alone.
  var jsonOnly: Boolean = false
  var body: Any? = null
  // A reader of the body, its headers readable before the first byte.
  var stream: Any? = null
  var err: RuntimeException? = null

  // Set by a transport that could not read a non-blank body as JSON.
  var unreadable: Boolean = false

  init {
    val s = Struct.getprop(resmap, "status")
    if (s is Number) {
      this.status = Helpers.toInt(s)
    }

    val st = Struct.getprop(resmap, "statusText")
    if (st is String) {
      this.statusText = st
    }

    this.headers = Struct.getprop(resmap, "headers", null)

    val jf = Struct.getprop(resmap, "json")
    if (jf is Supplier<*>) {
      this.jsonFunc = jf as Supplier<Any?>
    }

    this.body = Struct.getprop(resmap, "body", null)
    this.jsonOnly = this.body == null && resmap != null && hasBody(resmap)
    if (400 <= this.status) {
      this.jsonFunc = this.jsonFunc?.let { quiet(it) }
    }
    this.stream = Struct.getprop(resmap, "stream", null) ?: (this.body as? java.io.InputStream)

    val e = Struct.getprop(resmap, "err")
    if (e is RuntimeException) {
      this.err = e
    }

    this.unreadable = true == Struct.getprop(resmap, "unreadable")
  }

  companion object {
    private const val PREVIEW_LENGTH = 160

    /**
     * A body that is not JSON. An HTTP failure keeps its own error, with the
     * response described; otherwise the code tells a wrong content type from
     * malformed JSON.
     */
    fun unreadableBody(
      ctx: Context,
      status: Int,
      headers: Any?,
      text: Any?,
      sent: Any?,
      failed: RuntimeException?,
    ): RuntimeException {
      val type = headerValue(headers, "content-type")
      val agent = clean(ctx, headerValue(sent, "user-agent")).ifEmpty { "transport default" }
      val detail = "HTTP " + status + ", content-type " + type.ifEmpty { "none" } +
        ", user-agent " + agent +
        (if (text != null && !isBinaryResponse(ctx.point, type)) ", body: " + preview(ctx, text) else "")

      if (failed != null) {
        if (failed is SdkError) {
          failed.msg += " ($detail)"
          return failed
        }
        return RuntimeException(failed.message + " ($detail)", failed)
      }

      if (type.isEmpty() || type.lowercase().contains("json")) {
        return ctx.makeError("response_json_invalid", "response: body is not valid JSON ($detail)")
      }
      return ctx.makeError("response_content_type", "response: expected JSON, got $type ($detail)")
    }

    /** What a transport's json threw, as a call reports it. */
    fun bodyError(
      ctx: Context,
      status: Int,
      headers: Any?,
      sent: Any?,
      failed: RuntimeException?,
      err: RuntimeException,
    ): RuntimeException =
      if (isJsonFailure(err)) unreadableBody(ctx, status, headers, null, sent, failed)
      else failed ?: readError(ctx, status, headers, err)

    // Kotlin has no JSON parser of its own: each library names its failure for
    // JSON, in the class or, as this SDK's, in the message.
    private fun isJsonFailure(err: Throwable): Boolean =
      generateSequence(err) { it.cause }.takeWhile { it !is SdkError }.any {
        val name = it.javaClass.name.lowercase()
        name.contains("json") || name.contains("jackson") || true == it.message?.startsWith("json: ")
      }

    /**
     * A body that stopped before its end, named by the failure's kind alone:
     * its message can carry a value.
     */
    fun readError(ctx: Context, status: Int, headers: Any?, err: Exception): SdkError {
      if (err is SdkError) {
        return err
      }
      if (ctx.ctrl.cancelled) {
        return ctx.makeError("request_aborted", "request aborted")
      }
      val type = headerValue(headers, "content-type").ifEmpty { "none" }
      val out = ctx.makeError("response_body_read", "response: body could not be read (" +
        err.javaClass.simpleName + ") (HTTP $status, content-type $type)")
      out.initCause(err)
      return out
    }

    // Whether an answer has a body to read. A null one is no content; one left
    // out is read by the answer's json, unless its status or its length says none.
    fun hasBody(res: Map<*, *>): Boolean {
      if (res.containsKey("body")) {
        return res["body"] != null
      }
      return Helpers.toInt(res["status"]) !in listOf(204, 304) &&
        "0" != headerValue(res["headers"], "content-length")
    }

    // An HTTP failure stays the error where its json throws.
    private fun quiet(json: Supplier<Any?>): Supplier<Any?> = Supplier {
      try {
        json.get()
      } catch (e: Exception) {
        null
      }
    }

    fun headerValue(headers: Any?, name: String): String {
      if (headers !is Map<*, *>) {
        return ""
      }
      for ((k, v) in headers) {
        if (name.equals(k.toString(), ignoreCase = true)) {
          return v.toString()
        }
      }
      return ""
    }

    private fun clean(ctx: Context, s: String): String =
      ctx.utility?.clean?.invoke(ctx, s)?.toString() ?: s

    private val TEXT_MEDIA = Regex("json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql")

    // A response whose body is bytes, a file's: by the model, or by the type it
    // declares. Text is no declared type, text/*, or a structured text format.
    // Only text is quoted, and clean describes bytes.
    fun isBinaryResponse(point: Map<String, Any?>?, type: String): Boolean {
      val response = point?.get("response")
      if (response is Map<*, *> && true == response["binary"]) {
        return true
      }
      val media = type.substringBefore(';').trim().lowercase()
      return !(media.isEmpty() || media.startsWith("text/") || TEXT_MEDIA.containsMatchIn(media))
    }

    // Cleaned whole: a secret the bound would split could leave its prefix.
    private fun preview(ctx: Context, text: Any): String {
      val flat = clean(ctx, text.toString().replace(Regex("\\s+"), " ").trim())
      if (flat.codePointCount(0, flat.length) <= PREVIEW_LENGTH) {
        return flat
      }
      return flat.substring(0, flat.offsetByCodePoints(0, PREVIEW_LENGTH)) + "..."
    }
  }
}
