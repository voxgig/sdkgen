package KOTLINPACKAGE.utility

import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.Reader

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.RawFn
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

const val ERROR_BODY_MAX = 65536

// An error answer's body, given as a stream, read to a bound: the rest is let go.
private fun boundedError(response: Response) {
  val stream = (response.stream ?: response.body) as? InputStream ?: return
  val text = try {
    stream.use { String(it.readNBytes(ERROR_BODY_MAX), Charsets.UTF_8) }
  } catch (e: IOException) {
    ""
  }
  response.stream = null
  response.body = text
  val json = if (text.isBlank()) null else try {
    Json.parse(Media.jsonText(text))
  } catch (e: RuntimeException) {
    null
  }
  response.jsonFunc = java.util.function.Supplier { json }
}

fun resultBody(ctx: Context): Result {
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
    if (response?.body != null && result.err == null &&
      ResultBody.isEventAnswer(ctx, result.status, response.headers)) {
      ResultBody.readEvents(ctx, response, result)
      return result
    }
    if (response != null && response.jsonFunc != null && (response.body != null || response.jsonOnly)) {
      result.body = response.jsonFunc!!.get()
    } else if (response != null && result.err != null) {
      release(response)
    }
    (response?.body as? String)?.let { result.text = it }
    if (response != null && response.unreadable) {
      result.err = Response.unreadableBody(ctx, result.status, result.headers,
        response.body, ctx.spec?.headers, result.err)
    }
  }

  return result!!
}

/** The reader of a response's body, whole within a bound. */
object ResultBody {

  // An event stream where the model gives JSON. A list keeps its error: a
  // stream is no list of records.
  internal fun isEventAnswer(ctx: Context, status: Int, headers: Any?): Boolean =
    "list" != ctx.op.name &&
      "raw" != Struct.getprop(Struct.getprop(ctx.point, "response", null), "kind", null) &&
      Media.isEventStream(status, headers)

  // An event stream's text as the record. JSON sent under this type is read as
  // JSON. A stream is read once, so its text comes first.
  internal fun readEvents(ctx: Context, response: Response, result: Result) {
    result.body = if (response.stream != null) null else try {
      response.jsonFunc?.get()
    } catch (e: RuntimeException) {
      null
    }
    if (result.body != null) {
      result.text = response.body as? String
      return
    }
    val text = try {
      readText(ctx, response)
    } catch (refused: SdkError) {
      result.err = refused
      return
    }
    result.text = text
    result.body = Json.parseOrNull(Media.jsonText(text)) ?: linkedMapOf<String, Any?>(Media.RAW_BODY to text)
  }

  // Whether the record is an event stream's text, which no response transform reads.
  internal fun isEventRecord(ctx: Context): Boolean {
    val response = ctx.response ?: return false
    val record = ctx.result?.body as? Map<*, *> ?: return false
    return record[Media.RAW_BODY] is String &&
      isEventAnswer(ctx, ctx.result!!.status, response.headers)
  }

  /** The whole body as text, within the bound. */
  fun readText(ctx: Context, response: Response?): String =
    String(readBounded(ctx, response, Media.maxBuffer(ctx), "response_too_large"), Charsets.UTF_8)

  fun cancel(body: Any?) {
    if (body is Closeable) {
      try {
        body.close()
      } catch (e: IOException) {
        // Nothing more is read from it either way.
      }
    }
  }

  private fun tooLarge(ctx: Context, code: String, max: Long, declared: Long?): SdkError =
    ctx.makeError(code, "response: body " + (if (declared == null) "is longer than"
    else "of $declared bytes exceeds") + " " + Option.path("limit.buffer") + " ($max bytes)")

  // The whole body, refused past the bound: by its declared length before a
  // byte is read, else by the count as it arrives.
  // A file's body (`file`) is held to its declared length too, and a read
  // that fails is a truncated transfer.
  fun readBounded(ctx: Context, response: Response?, max: Long, code: String,
    file: Boolean = false): ByteArray {
    val body = response?.body
    val stated = Transfer.headerInteger(response?.headers, "content-length")
    val declared = if (stated < 0) null else stated

    if (Transfer.UNFIT == stated || (declared != null && max < declared)) {
      cancel(body)
      throw tooLarge(ctx, code, max, declared)
    }

    val out = ByteArrayOutputStream()
    val take = { chunk: ByteArray, n: Int ->
      if (max < out.size().toLong() + n) throw tooLarge(ctx, code, max, null)
      out.write(chunk, 0, n)
      if (file) Transfer.lengthFailure(ctx, out.size().toLong(), declared, false)?.let { throw it }
    }
    val read = { input: InputStream, chunk: ByteArray ->
      if (!file) input.read(chunk) else try {
        input.read(chunk)
      } catch (e: Exception) {
        throw Transfer.bodyFailure(ctx, e, out.size().toLong(), declared)
      }
    }

    when (body) {
      is InputStream -> try {
        val chunk = ByteArray(8192)
        var n = read(body, chunk)
        while (0 <= n) {
          take(chunk, n)
          n = read(body, chunk)
        }
      } finally {
        cancel(body)
      }
      is Reader -> try {
        val chunk = CharArray(8192)
        var n = body.read(chunk)
        while (0 <= n) {
          val bytes = String(chunk, 0, n).toByteArray(Charsets.UTF_8)
          take(bytes, bytes.size)
          n = body.read(chunk)
        }
      } finally {
        cancel(body)
      }
      null -> {}
      else -> {
        val bytes = if (Sources.isBytes(body)) Sources.toBytes(body)
        else body.toString().toByteArray(Charsets.UTF_8)
        take(bytes, bytes.size)
      }
    }
    if (file) Transfer.lengthFailure(ctx, out.size().toLong(), declared, true)?.let { throw it }
    return out.toByteArray()
  }
}
