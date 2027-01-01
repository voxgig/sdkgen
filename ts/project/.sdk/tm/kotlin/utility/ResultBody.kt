package KOTLINPACKAGE.utility

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.Reader
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicBoolean
import java.util.function.Supplier
import kotlin.concurrent.thread

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.RawFn
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

const val ERROR_BODY_MAX = 65536

// An error answer's body, given as a stream, read to a bound: the rest is let go.
// The status has come, so what ends the reading, a limit as well, ends the text alone.
private fun boundedError(response: Response) {
  if ((response.stream ?: response.body) !is InputStream) return
  val text = ResultBody.boundedText(response, ERROR_BODY_MAX)
  response.stream = null
  response.body = text
  val json = if (text.isBlank()) null else try {
    Json.parse(Media.jsonText(text))
  } catch (e: RuntimeException) {
    response.unreadable = true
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
    val reader = response?.let { ResultBody.answerReader(ctx, result.status, it.headers).reader }
    if (("text" == reader || "file" == reader) && raw != null &&
      result.err == null && response?.err == null) {
      raw(ctx)
      return result
    }
    if (response != null && "failed" == reader) {
      boundedError(response)
    }
    if (response?.body != null && "events" == reader && result.err == null) {
      ResultBody.readEvents(ctx, response, result)
      return result
    }
    var read = true
    if (response != null && response.jsonFunc != null && (response.body != null || response.jsonOnly)) {
      try {
        result.body = response.jsonFunc!!.get()
      } catch (e: RuntimeException) {
        read = false
        result.err = Response.bodyError(ctx, result.status, result.headers, ctx.spec?.headers, result.err, e)
      }
    } else if (response != null && result.err != null) {
      release(response)
    }
    (response?.body as? String)?.let { result.text = it }
    if (response != null && response.unreadable && read) {
      result.err = Response.unreadableBody(ctx, result.status, result.headers,
        response.body, ctx.spec?.headers, result.err)
    }
  }

  return result!!
}

/** The reader of a response's body, whole within a bound. */
object ResultBody {

  // A body's first `max` bytes as text; the rest is never read.
  internal fun boundedText(response: Response, max: Int): String {
    val body = response.stream ?: response.body
    return String(head(body, max), if (body !is InputStream) Charsets.UTF_8
      else charsetOf(Response.headerValue(response.headers, "content-type")))
  }

  // A body's first `max` bytes, or those that came before it failed. Nothing is
  // read past them: a server that has sent them may send no more.
  internal fun head(body: Any?, max: Int): ByteArray {
    val out = ByteArrayOutputStream()
    if (body is InputStream || body is Reader) {
      val chunk = ByteArray(8192)
      try {
        var n = 0
        while (0 <= n && out.size() < max) {
          n = next(body, chunk, max - out.size())
          out.write(chunk, 0, maxOf(0, n))
        }
      } catch (err: Exception) {
        // What came before the failure stands.
      } finally {
        cancel(body)
      }
    } else if (body != null) {
      out.writeBytes(if (Sources.isBytes(body)) Sources.toBytes(body) else body.toString().toByteArray())
    }
    return out.toByteArray().copyOf(minOf(max, out.size()))
  }

  /** What an answer that carries no file says of it: the start of a text body, and none of any other. */
  internal fun answerDetail(ctx: Context, response: Response): String {
    val type = Response.headerValue(response.headers, "content-type")
    var text = ""
    if (Response.isBinaryResponse(null, type)) release(response) else text = boundedText(response, ERROR_BODY_MAX)
    return "HTTP ${response.status}, content-type ${type.ifEmpty { "none" }}" +
      (if (text.isBlank()) "" else ", body: " + Response.preview(ctx, text))
  }

  internal data class Reading(val reader: String, val takes: Long)

  // Which reader takes an answer's body, and the most bytes it takes: none of
  // a text whose stated length is past the bound, and of a longer one the byte
  // that refuses it. A raw request reads every answer whole.
  internal fun answerReader(ctx: Context, status: Int, headers: Any?): Reading {
    val response = Struct.getprop(ctx.point, "response", null)
    val raw = "raw" == Struct.getprop(response, "kind", null)
    val file = true == Struct.getprop(response, "binary", null)
    if (file && 400 <= status) return Reading("failed", ERROR_BODY_MAX.toLong())
    if (file && raw) return Reading("file", 0)
    val text = raw && status < 400
    if (!text && (ctx.out["direct"] != null || !isEventAnswer(ctx, status, headers))) {
      return Reading("json", Long.MAX_VALUE)
    }
    val max = Media.maxBuffer(ctx)
    val stated = Transfer.headerInteger(headers, "content-length")
    return Reading(if (text) "text" else "events",
      if (Transfer.UNFIT == stated || max < stated) 0 else max + 1)
  }

  // An answer whose body is read now, as far as its reader takes it, and read
  // again by whoever comes next, the failure of this read included. The body
  // is let go once: with the answer, or when lapse completes.
  fun readAhead(ctx: Context, res: Any?, lapse: CompletableFuture<Void>): Any? {
    val answer = Helpers.toMapAny(res)
    if (answer == null || lapse.isDone || Media.TextJson.unread(answer)) return res
    val status = Helpers.toInt(answer["status"])
    val headers = answer["headers"]
    val (reader, takes) = answerReader(ctx, status, headers)
    val source = (if ("failed" == reader) answer["stream"] else null) ?: answer["body"]
    val streamed = source is InputStream || source is Reader
    if (204 == status || 304 == status || 0L == Transfer.headerInteger(headers, "content-length") ||
      "file" == reader || (streamed && 0L == takes)) return res

    val again = LinkedHashMap(answer)
    if (streamed) {
      val held = HeldBody(source!!)
      lapse.thenRun(held::abandon)
      for (name in listOf("stream", "body")) {
        if (source === answer[name]) again[name] = held
      }
      if ("json" != reader) {
        held.fill(takes)
        return again
      }
    }
    val json = answer["json"] as? Supplier<*>
    if (json != null && Response.hasBody(answer) && "text" != reader) {
      val value = runCatching { json.get() }
      again["json"] = Supplier { value.getOrThrow() }
    }
    return again
  }

  // What was read of a body, then the failure that came or what is still
  // unread. Its source is closed once.
  private class HeldBody(private val source: Any) : InputStream() {
    private val closed = AtomicBoolean()
    private var ahead: InputStream = nullInputStream()
    private var failed: Exception? = null
    private var ended = false

    fun fill(max: Long) {
      val out = ByteArrayOutputStream()
      val chunk = ByteArray(8192)
      try {
        while (!ended && out.size() < max) {
          val n = next(source, chunk, chunk.size)
          ended = n < 0
          out.write(chunk, 0, maxOf(0, n))
        }
      } catch (err: Exception) {
        failed = err
      }
      ahead = ByteArrayInputStream(out.toByteArray())
    }

    // On its own thread: a reader's close waits for the read it would end.
    fun abandon() {
      thread(isDaemon = true) { close() }
    }

    override fun read(): Int {
      val one = ByteArray(1)
      return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(into: ByteArray, off: Int, len: Int): Int {
      var n = ahead.read(into, off, len)
      while (n < 0 && !ended) {
        failed?.let { throw it }
        fill(1)
        n = ahead.read(into, off, len)
      }
      return n
    }

    override fun close() {
      if (closed.compareAndSet(false, true)) cancel(source)
    }
  }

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
      if (!Response.isJsonFailure(e)) {
        result.err = Response.readError(ctx, response.status, response.headers, e)
        return
      }
      null
    }
    if (result.body != null) {
      result.text = response.body as? String
      return
    }
    val text = try {
      readText(ctx, response)
    } catch (e: SdkError) {
      result.err = e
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
  fun readText(ctx: Context, response: Response?): String = try {
    String(readBounded(ctx, response, Media.maxBuffer(ctx), "response_too_large"), Charsets.UTF_8)
  } catch (e: Exception) {
    throw Response.readError(ctx, response?.status ?: -1, response?.headers, e)
  }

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
    val read = { source: Any, chunk: ByteArray ->
      if (!file) next(source, chunk, chunk.size) else try {
        next(source, chunk, chunk.size)
      } catch (e: Exception) {
        throw Transfer.bodyFailure(ctx, e, out.size().toLong(), declared)
      }
    }

    when (body) {
      is InputStream, is Reader -> try {
        val chunk = ByteArray(8192)
        var n = read(body, chunk)
        while (0 <= n) {
          take(chunk, n)
          n = read(body, chunk)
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

  // The next bytes of a body, `most` at a time, a text's in UTF-8 with no pair of
  // surrogates apart: -1 at its end.
  private fun next(body: Any, chunk: ByteArray, most: Int): Int {
    if (body is InputStream) return body.read(chunk, 0, minOf(most, chunk.size))
    val text = CharArray(chunk.size / 3)
    var n = (body as Reader).read(text, 0, text.size - 1)
    if (0 < n && text[n - 1].isHighSurrogate()) {
      n += maxOf(0, body.read(text, n, 1))
    }
    val bytes = String(text, 0, maxOf(0, n)).toByteArray(Charsets.UTF_8)
    bytes.copyInto(chunk)
    return if (n < 0) n else bytes.size
  }
}
