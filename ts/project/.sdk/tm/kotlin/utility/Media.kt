package KOTLINPACKAGE.utility

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.UncheckedIOException
import java.time.DateTimeException
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Future
import java.util.function.Supplier
import kotlin.concurrent.thread

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.
object Media {

  // The data key holding a raw request body. Like `$action`, it can never be
  // a declared argument name.
  const val RAW_BODY = "\$body"

  private const val MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec"

  private val IMF_FIXDATE = Regex("(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) " +
    "([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT")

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

  /** A time in UTC to the millisecond, as an answer states one. */
  fun timeText(at: Long): String = DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT)
    .withZone(ZoneOffset.UTC).format(Instant.ofEpochMilli(at))

  /** RFC 9110 Retry-After in milliseconds: delay-seconds or an IMF-fixdate, else -1. */
  fun retryAfterMs(value: String, now: Long): Long {
    val text = value.trim(' ', '\t')
    if (Regex("[0-9]+").matches(text)) {
      val digits = text.trimStart('0')
      return if (12 < digits.length) Long.MAX_VALUE else if ("" == digits) 0 else digits.toLong() * 1000
    }
    val parts = IMF_FIXDATE.matchEntire(text)?.groupValues ?: return -1
    val month = MONTHS.indexOf(parts[2])
    if (month < 0 || month % 3 != 0) {
      return -1
    }
    val (day, _, year, hour, min) = parts.drop(1)
    val sec = parts[6].toInt()
    return try {
      val at = LocalDateTime.of(year.toInt(), month / 3 + 1, day.toInt(), hour.toInt(), min.toInt(),
        minOf(sec, 59)).toEpochSecond(ZoneOffset.UTC) * 1000 + (if (59 < sec) 1000 else 0)
      maxOf(0, at - now)
    } catch (err: DateTimeException) {
      -1
    }
  }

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
    return if (body is CharSequence && !json) body.toString() else jsonBody(body, json)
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

  // A caller's bare InputStream is read once, so it is read before the first
  // attempt, within maxBuffer, and a retry sends the same bytes again. Past the
  // bound the read stops and the call fails before any request.
  fun rawBody(ctx: Context?, body: Any?, signal: Future<*>? = null): Any? {
    if (body !is InputStream) {
      return body
    }
    val max = maxBuffer(ctx)
    val refuse = { code: String, msg: String -> ctx?.makeError(code, msg) ?: SdkError(code, msg, null) }
    return try {
      readStreamWithin(body, max, signal)
    } catch (err: CancellationException) {
      throw refuse("request_aborted", "request aborted")
    } catch (err: IOException) {
      throw UncheckedIOException(err)
    } ?: throw refuse("binary_too_large", "A stream given as the body is read into memory before it " +
      "is sent, and this one is longer than " + Option.path("limit.buffer") + " ($max bytes): send it " +
      "as client.binary.stream(...), which the binary feature streams.")
  }

  private fun readWithin(source: InputStream, max: Long): ByteArray? {
    val out = ByteArrayOutputStream()
    val buf = ByteArray(8192)
    var n = source.read(buf)
    while (0 <= n) {
      if (max < out.size().toLong() + n) {
        source.close()
        return null
      }
      out.write(buf, 0, n)
      n = source.read(buf)
    }
    return out.toByteArray()
  }

  // A stream's bytes, or null once past `max` of them, read no further. Once
  // the signal is done it fails, however long the stream stalls: the reading
  // and the closing each have a thread that nothing waits for.
  internal fun readStreamWithin(source: InputStream, max: Long, signal: Future<*>?): ByteArray? {
    if (signal == null) {
      return readWithin(source, max)
    }
    val seen = CompletableFuture<ByteArray?>()
    val reading = thread(isDaemon = true) {
      try {
        seen.complete(readWithin(source, max))
      } catch (err: Throwable) {
        seen.completeExceptionally(err)
      }
    }
    try {
      return awaitUntil(seen, signal)
    } catch (err: CancellationException) {
      reading.interrupt()
      thread(isDaemon = true) { ResultBody.cancel(source) }
      throw err
    }
  }

  internal fun maxBuffer(ctx: Context?): Long {
    val fallback = Transfer.numericOption(
      Option.walk(KOTLINPACKAGE.core.Schema.optspec, Option.path("limit.buffer")), 16777216L)
    return Transfer.numericOption(Option.option(ctx, Option.OPTION["limit.buffer"]), fallback)
  }
}
