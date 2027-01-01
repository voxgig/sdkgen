package KOTLINPACKAGE.utility

import java.io.IOException
import java.io.InputStream
import java.math.BigDecimal
import java.net.URI
import java.net.URLDecoder
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

/**
 * What a file transfer adds to the transport: its record on the fetch
 * definition, the rule for a redirect to another origin, the connect and
 * idle limits that replace a deadline, and what a retry may send again.
 */
@Suppress("UNCHECKED_CAST")
object Transfer {

  private const val CONNECT = 10000L
  private const val IDLE = 30000L

  private val LOOPBACK = listOf("127.0.0.1", "[::1]", "::1", "localhost")

  // The shortest text in a URL's query that is taken for a secret by its length.
  private const val SECRET_LENGTH = 16
  private const val STATED_LENGTH = 8
  private val NUMBER = Regex("\\d+(\\.\\d+)?")
  private val SPACE = Regex("\\s+")

  private val MEDIA_TYPE =
    Regex("^(application|audio|font|image|message|model|multipart|text|video)/")

  private val IDEMPOTENT = listOf("GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE")

  private val WATCH: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { run ->
    val thread = Thread(run, "sdk-transfer-limits")
    thread.isDaemon = true
    thread
  }

  /** A fetch definition already timed, so a second wrapper leaves it alone. */
  private class TimedDef(def: Map<String, Any?>, val clock: Clock) : LinkedHashMap<String, Any?>(def)

  /** What the SDK's own transport is given to tell as each piece goes of a body in memory. */
  internal class TransferClock {
    @Volatile var ticking: ((InputStream) -> InputStream)? = null
  }

  // The bytes that such a body counts as one piece by.
  private const val PIECE = 1 shl 16

  private fun unseenPieces(body: Any?): Long {
    val size = (body as? ByteArray ?: (body as? String)?.toByteArray())?.size ?: 0
    return (size.toLong() + PIECE - 1) / PIECE
  }

  // The transfer record a request carries: the fetch definition's mark, else
  // the call's own. A call by a link also sends the request that asks for the
  // link, which carries none: its record is the leg's, while one is on its way.
  fun transferOf(ctx: Context?, fetchdef: Map<String, Any?>? = null): MutableMap<String, Any?>? {
    val mark = fetchdef?.get("transfer")
    if (mark is MutableMap<*, *>) {
      return mark as MutableMap<String, Any?>
    }
    return callTransfer(ctx)?.takeIf { "link" != it["via"] || true == it["leg"] }
  }

  /**
   * A call's own way of sending its request again while the answer says that the
   * file is not ready: the call, the request's method, and what sends it.
   */
  fun interface Ready {
    fun ask(ctx: Context, method: String, ask: () -> Any?): Any?
  }

  fun callTransfer(ctx: Context?): MutableMap<String, Any?>? = ctx?.transfer ?: ctx?.ctrl?.transfer

  private fun binaryOptions(ctx: Context?): Map<String, Any?> = Option.featureOptions(ctx, "binary")

  // A whole number from zero to 2^53 - 1; anything else takes the default,
  // never "no limit".
  fun numericOption(value: Any?, fallback: Long): Long {
    if (value !is Number) {
      return fallback
    }
    val num = value.toDouble()
    return if (num.isFinite() && num == Math.rint(num) && 0 <= num && num <= 9007199254740991.0)
      value.toLong() else fallback
  }

  // Zero switches a limit off.
  fun limits(ctx: Context?): LongArray {
    val opts = binaryOptions(ctx)
    return longArrayOf(numericOption(opts["connect"], CONNECT), numericOption(opts["idle"], IDLE))
  }

  fun hosts(ctx: Context?): List<String> =
    (binaryOptions(ctx)["hosts"] as? List<*> ?: listOf<Any?>())
      .filterIsInstance<String>().filter { it.isNotEmpty() }.map { it.trim().lowercase() }

  internal fun isUpload(transfer: Map<String, Any?>, fetchdef: Map<String, Any?>): Boolean =
    "write" == transfer["direction"] || fetchdef["body"] != null

  // The bytes a transfer moved, for a record of it; never the bytes themselves.
  // A stream handed to the caller is recorded as handed over, with no count.
  fun moved(ctx: Context): Map<String, Any?>? {
    val transfer = callTransfer(ctx) ?: return null
    val out = linkedMapOf<String, Any?>("slot" to (transfer["slot"] ?: "").toString(),
      "direction" to (transfer["direction"] ?: "").toString())
    if ("link" == transfer["via"]) out["via"] = "link"
    if (true == transfer["streamed"]) {
      out["streamed"] = true
      return out
    }
    val count = transfer["count"]
    val bytes: Long = if (count is Number) count.toLong() else {
      val body = if ("read" == transfer["direction"]) transfer["bytes"] else ctx.spec?.body
      when (body) {
        is ByteArray -> body.size.toLong()
        is String -> body.toByteArray(Charsets.UTF_8).size.toLong()
        else -> 0L
      }
    }
    out["bytes"] = bytes
    return out
  }

  /** The body that a mock answers beside a record: neither a text nor a file. */
  val STAND_IN: ByteArray = "not-used".toByteArray()

  /** Digits that do not fit a safe integer, from [headerInteger]. */
  const val UNFIT = -2L

  private const val SAFE = 9007199254740991L

  // A numeric header: its value; -1 when absent or not all digits; UNFIT
  // when its digits do not fit a safe integer.
  fun headerInteger(headers: Any?, name: String): Long {
    val text = KOTLINPACKAGE.core.Response.headerValue(headers, name).trim()
    if (!text.matches(Regex("\\d+"))) {
      return -1
    }
    return safeDigits(text)
  }

  private fun safeDigits(digits: String): Long {
    val trimmed = digits.replaceFirst(Regex("^0+(?=.)"), "")
    return if (16 < trimmed.length || SAFE < trimmed.toLong()) UNFIT else trimmed.toLong()
  }

  // `bytes <first>-<last>/<total or *>`, digits only and within a safe
  // integer, first <= last < total: { first, last, total or -1 }, else null.
  fun contentRange(header: Any?): LongArray? {
    val m = Regex("^bytes (\\d+)-(\\d+)/(\\d+|\\*)$").matchEntire((header ?: "").toString().trim())
      ?: return null
    val first = safeDigits(m.groupValues[1])
    val last = safeDigits(m.groupValues[2])
    val total = if ("*" == m.groupValues[3]) -1L else safeDigits(m.groupValues[3])
    if (first < 0 || last < 0 || last < first || total == UNFIT || (0 <= total && total <= last)) {
      return null
    }
    return longArrayOf(first, last, total)
  }

  // A 206's range is the one asked for: { start, length } from its start to
  // its end, or the file's end; { last } the file's last bytes, all of them.
  fun rangeAnswered(asked: Map<String, Any?>?, answered: LongArray?): Boolean {
    if (asked == null || answered == null) {
      return false
    }
    val (first, last, total) = Triple(answered[0], answered[1], answered[2])
    val n = asked["last"]
    if (n != null) {
      return 0 <= total && last == total - 1 && first == Math.max(0, total - (n as Number).toLong())
    }
    val start = (asked["start"] as Number).toLong()
    val end = start + (asked["length"] as Number).toLong() - 1
    return first == start && last == (if (total < 0) end else Math.min(end, total - 1))
  }

  // A failure while a body was read, as the SDK's own: one it already coded
  // stands; anything else is a truncated transfer. A cause is printed with
  // every stack trace, and a platform message can hold a path, so none is kept.
  fun bodyFailure(ctx: Context, err: Throwable, count: Long, total: Long?): RuntimeException {
    if (err is SdkError) {
      val code = err.code
      if (code.startsWith("binary_") || "timeout" == code || "request_aborted" == code) {
        return err
      }
    }
    return ctx.makeError("binary_truncated", "The transfer stopped after " + count +
      (if (total == null) "" else " of $total") + " bytes.")
  }

  fun essence(type: Any?): String =
    (type ?: "").toString().split(";", limit = 2)[0].trim().lowercase()

  // The codings an answer lists, "" where it lists none but identity.
  fun contentCoding(headers: Any?): String =
    KOTLINPACKAGE.core.Response.headerValue(headers, "content-encoding").split(",")
      .map { it.trim().lowercase() }.filter { it.isNotEmpty() && "identity" != it }
      .joinToString(", ")

  // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
  fun declaredType(point: Map<String, Any?>?, answered: String): Boolean {
    val res = point?.get("response") as? Map<String, Any?>
    val declared = mutableListOf<String>()
    if (res != null) {
      declared.add(essence(res["media"]))
      (res["alternatives"] as? List<*>)?.forEach {
        if (it is Map<*, *>) declared.add(essence(it["media"]))
      }
    }
    if (answered.isEmpty()) {
      return false
    }
    return declared.any { media ->
      media.isNotEmpty() && (media == answered || "*/*" == media ||
        (media.endsWith("/*") && answered.startsWith(media.substring(0, media.length - 1))))
    }
  }

  // What a file answer must be before a byte of it is taken: uncoded where
  // identity holds, and of a type the operation, or its link, declares. A link
  // that takes any type takes a file whose server states none. Its essence.
  fun answeredFile(ctx: Context, headers: Any?, identity: Boolean, linked: String? = null): String {
    val coding = contentCoding(headers)
    if (coding.isNotEmpty() && identity) {
      throw ctx.makeError("binary_type_unexpected", "The server answered a file compressed (" +
        "content-encoding $coding), which a file transfer never decodes.")
    }
    val type = essence(KOTLINPACKAGE.core.Response.headerValue(headers, "content-type"))
    val point = if (linked == null) ctx.point else mapOf("response" to mapOf("media" to linked))
    if ("*/*" != linked && !declaredType(point, type)) {
      val res = point?.get("response") as? Map<String, Any?>
      throw ctx.makeError("binary_type_unexpected", "The server answered " +
        (if (type.isEmpty()) "no media type" else type) + " where the " +
        (if (linked == null) "operation" else "link") + " declares " + essence(res?.get("media")) + ".")
    }
    return type
  }

  // A body's count against its declared length: past it as it arrives, short
  // of it at the end.
  fun lengthFailure(ctx: Context, count: Long, length: Long?, ended: Boolean): SdkError? {
    if (length == null) {
      return null
    }
    if (length < count) {
      return ctx.makeError("binary_truncated", "The server sent more than the $length bytes it declared.")
    }
    if (ended && count != length) {
      return ctx.makeError("binary_truncated", "The server sent $count of the $length bytes it declared.")
    }
    return null
  }

  // A transfer, or a request whose body was built from a binary source.
  fun governed(ctx: Context?, fetchdef: Map<String, Any?>?): Boolean =
    transferOf(ctx, fetchdef) != null || carriesFile(ctx)

  fun carriesFile(ctx: Context?): Boolean = ctx?.sources?.isNotEmpty() == true

  // What a capability URL holds that is a secret: the whole of it, its query,
  // and each value there that may be one.
  internal fun capabilityForms(ctx: Context, url: URI): List<String> {
    val forms = mutableListOf(url.toString(),
      url.rawSchemeSpecificPart.replaceFirst(Regex("^//([^/?]*@)?"), ""))
    val query = url.rawQuery
    if (!query.isNullOrEmpty()) {
      forms.add(query)
      for (pair in query.split("&")) {
        val value = decoded(pair.substringAfter("=", ""))
        if (secretValue(ctx, decoded(pair.substringBefore("=")), value, SECRET_LENGTH)) {
          forms.add(value)
        }
      }
    }
    return forms
  }

  private fun decoded(text: String): String = URLDecoder.decode(text, Charsets.UTF_8)

  // A capability URL on another origin is a secret of this call from the
  // moment it is seen.
  internal fun registerCapability(given: Context?, url: URI) {
    val ctx = given ?: return
    val utility = ctx.utility ?: return
    capabilityForms(ctx, url).forEach { utility.cleanAddCall(ctx, it) }
  }

  // What a link states as a header or a form field is a secret of its call too,
  // but for a media type, a short word, or a number whose name does not say so.
  fun registerStated(ctx: Context, stated: Map<String, Any?>?) {
    val utility = ctx.utility ?: return
    for ((name, raw) in stated.orEmpty()) {
      val value = wireText(raw)
      val held = value.split(SPACE).filter { part ->
        "" != part &&
          secretValue(ctx, name, part, if (NUMBER.matches(part)) Int.MAX_VALUE else STATED_LENGTH)
      }
      if (held.isNotEmpty()) (listOf(value) + held).forEach { utility.cleanAddCall(ctx, it) }
    }
  }

  // By its name, or as text too long for a word. A signed URL states plain
  // values too, such as `host` and `3600`, which a mask would hide wherever
  // they occur.
  private fun secretValue(ctx: Context, name: String, value: String, length: Int): Boolean =
    ctx.utility!!.cleanSecret(ctx, name, "") || (length <= value.length &&
      value.none { it.isWhitespace() } && !MEDIA_TYPE.containsMatchIn(value))

  // A Location an answer gives on another origin than the request's names a
  // resource there, such as an upload session: a capability from the moment
  // the answer arrives.
  fun registerLocation(ctx: Context?, requested: String, response: Any?) {
    val location = KOTLINPACKAGE.core.Response.headerValue((response as? Map<*, *>)?.get("headers"), "location")
    if (location.isEmpty()) return
    try {
      val from = URI.create(requested)
      val to = resolveLocation(from, location)
      if (origin(to) != origin(from)) registerCapability(ctx, to)
    } catch (err: IllegalArgumentException) {
      // Not a URL: nothing to register.
    }
  }

  private fun loopback(url: URI): Boolean = url.host?.lowercase()?.let { LOOPBACK.contains(it) } == true

  /** Scheme, host and port, the scheme's own port made explicit. */
  fun origin(uri: URI): String {
    val scheme = uri.scheme.orEmpty().lowercase()
    val port = if (uri.port < 0) (if ("https" == scheme) 443 else 80) else uri.port
    return scheme + "://" + (uri.host ?: uri.rawAuthority).orEmpty().lowercase() + ":" + port
  }

  fun hostListed(ctx: Context?, url: URI): Boolean {
    val host = url.host?.lowercase() ?: return false
    val hosts = hosts(ctx)
    return host in hosts || (0 <= url.port && "$host:${url.port}" in hosts)
  }

  // Why a file transfer may not go from one URL to another, whatever their hosts.
  // The JDK client reaches none that java.net.URI cannot read, as with an underscore.
  private fun urlRefusal(from: URI?, to: URI): String? {
    val scheme = to.scheme.orEmpty().lowercase()
    return when {
      "http" != scheme && "https" != scheme -> "it leaves http and https"
      "https".equals(from?.scheme, ignoreCase = true) && "http" == scheme -> "it leaves https for http"
      to.host == null -> "its host is one that Java's HTTP client does not reach"
      else -> null
    }
  }

  // Why a file transfer may not reach a URL on another origin.
  private fun hostRefusal(ctx: Context?, from: URI?, to: URI): String? {
    val listed = hostListed(ctx, to)
    if (hosts(ctx).isNotEmpty() && !listed) {
      return "its host is not one the binary feature's hosts option names"
    }
    if ("http".equals(to.scheme, ignoreCase = true) && !listed &&
      !(from != null && loopback(from) && loopback(to))) {
      return "another origin is reached only over https"
    }
    return null
  }

  /** Why a file transfer may not take a redirect hop, or null. */
  fun hopRefusal(ctx: Context?, transfer: Map<String, Any?>, fetchdef: Map<String, Any?>,
    from: URI, to: URI): String? {
    val why = urlRefusal(from, to)
    if (why != null || origin(from) == origin(to)) {
      return why
    }
    return if (isUpload(transfer, fetchdef) && !hostListed(ctx, to))
      "an upload never follows a redirect to another origin" else hostRefusal(ctx, from, to)
  }

  /**
   * Why a file transfer may not go to the URL a link states, or null. `from` is
   * the request that answered the link, where its URL can be read. An upload
   * may go to another origin: the API's own answer names it.
   */
  fun linkRefusal(ctx: Context?, from: URI?, to: URI): String? {
    urlRefusal(from, to)?.let { return it }
    if (to.rawUserInfo != null) {
      return "it holds a user name or a password"
    }
    return if (from != null && origin(from) == origin(to)) null else hostRefusal(ctx, from, to)
  }

  // A match whatever its keys' order and its numbers' types.
  private fun sorted(value: Any?): Any? = when (value) {
    is Map<*, *> -> value.entries.associate { (key, item) -> key.toString() to sorted(item) }
    is List<*> -> value.map { sorted(it) }
    is Number -> try {
      BigDecimal(value.toString()).stripTrailingZeros()
    } catch (err: NumberFormatException) {
      value
    }
    else -> value
  }

  /**
   * Whether a token's match is the call's. The token that an error carries is a
   * cleaned copy, its match too.
   */
  fun sameMatch(ctx: Context, held: Any?, match: Any?): Boolean {
    val theirs = sorted(held as? Map<*, *> ?: mapOf<String, Any?>())
    val mine = match as? Map<*, *> ?: mapOf<String, Any?>()
    return theirs == sorted(mine) || theirs == sorted(ctx.utility!!.clean(ctx, mine))
  }

  internal fun redirectRefused(ctx: Context?, status: Int, why: String): SdkError {
    val msg = "The file transfer was answered by a redirect ($status) that it does not follow: $why."
    return ctx?.makeError("binary_redirect_refused", msg) ?: SdkError("binary_redirect_refused", msg, null)
  }

  // A method whose request may be sent again with the same effect, or one
  // the idempotency feature keyed.
  fun idempotent(ctx: Context?, fetchdef: Map<String, Any?>?): Boolean {
    val given = fetchdef?.get("method")
    val method = if (given is String && "" != given) given.uppercase() else "GET"
    if (IDEMPOTENT.contains(method)) {
      return true
    }
    val header = Option.featureOption(ctx, "idempotency", "header")
    val name = (if (header is String && "" != header) header else "idempotency-key").lowercase()
    val headers = fetchdef?.get("headers") as? Map<*, *> ?: return false
    return headers.keys.any { name == it.toString().lowercase() }
  }

  /**
   * The body for another attempt: a stream only from its reopen, never a
   * stream read twice and never one buffered to make it re-sendable. Null
   * when the body is a stream that cannot be sent again.
   */
  fun resendBody(fetchdef: Map<String, Any?>?): Array<Any?>? {
    val body = fetchdef?.get("body")
    if (body !is InputStream) {
      return arrayOf(body)
    }
    val reopen = fetchdef["reopen"]
    if (reopen is Function0<*>) {
      return arrayOf(reopen())
    }
    return null
  }

  /** A request that failed and cannot go again, with its failure as the cause. */
  fun bodySpent(ctx: Context, res: Any?, err: RuntimeException?, again: String): SdkError {
    val status = statusOf(Struct.getprop(res, "status", null))
    val failed = if (err != null) err.message.toString() else "status $status"
    val out = ctx.makeError("binary_source_spent", "The request failed (" + failed + ") and is not " +
      again + ": its body is a stream, which cannot be sent again.")
    out.initCause(err ?: SdkError("request_status", "status $status", null).also { it.status = status })
    return out
  }

  /**
   * A request that states no bytes is whole with its headers, so what its
   * body gives is read before they go.
   */
  fun checkEmpty(ctx: Context?, fetchdef: Map<String, Any?>) {
    val body = fetchdef["body"] as? InputStream ?: return
    if ("0" == (fetchdef["headers"] as? Map<*, *>)?.get("content-length")) {
      readOut(ctx, body, fetchdef["signal"] as? Future<*>)
    }
  }

  /** Reads a body that should hold nothing, until the caller's signal is done. */
  fun readOut(ctx: Context?, body: InputStream, signal: Future<*>?) {
    val seen = CompletableFuture<Int>()
    thread(isDaemon = true) {
      try {
        seen.complete(body.read())
      } catch (err: Throwable) {
        seen.completeExceptionally(err)
      }
    }
    try {
      awaitUntil(seen, signal)
    } catch (err: CancellationException) {
      throw ctx?.makeError("request_aborted", "request aborted") ?: err
    } catch (err: IOException) {
      throw err.cause as? RuntimeException ?: java.io.UncheckedIOException(err.message, err)
    } catch (err: InterruptedException) {
      throw RuntimeException(err.message, err)
    }
  }

  /** An answer passed through a simulated network's body faults. */
  fun interface Faults {
    fun apply(ctx: Context?, res: Any?, fetchdef: Map<String, Any?>?): Any?
  }

  // Faults inside an answer's body, for a simulated network: the body fails
  // after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
  // applies to the next `times` answers (default 1) to a file transfer that
  // have a 2xx status and a body of bytes or a stream; any other answer passes
  // untouched and leaves the count as it was.
  fun bodyFaults(spec: Any?, sleep: (Int) -> Unit): Faults {
    val faults = spec as? Map<String, Any?>
    val left = linkedMapOf<String, Long>()
    for (kind in listOf("cut", "stall", "corrupt")) {
      val fault = faults?.get(kind)
      left[kind] = if (fault is Map<*, *>) numericOption(fault["times"], 1) else 0L
    }

    return Faults { ctx, res, fetchdef ->
      if (faults == null || transferOf(ctx, fetchdef) == null || res !is Map<*, *>) {
        return@Faults res
      }
      val answer = res as Map<String, Any?>
      val raw = answer["stream"] ?: answer["body"]
      val code = (answer["status"] as? Number)?.toInt() ?: -1
      if (!(raw is InputStream || raw is ByteArray) || STAND_IN === raw || code < 200 || 300 <= code) {
        return@Faults res
      }
      val apply = linkedMapOf<String, Map<String, Any?>>()
      synchronized(left) {
        for (e in left.entries) {
          if (0 < e.value) {
            e.setValue(e.value - 1)
            apply[e.key] = faults[e.key] as Map<String, Any?>
          }
        }
      }
      if (apply.isEmpty()) {
        return@Faults res
      }
      val body = FaultyBody(ctx, if (raw is ByteArray) java.io.ByteArrayInputStream(raw)
        else raw as InputStream, apply, sleep)
      val out = LinkedHashMap(answer)
      out["body"] = body
      if (answer["stream"] != null) out["stream"] = body
      out
    }
  }

  // A body read up to each mark and no further in one read, so a cut or a
  // stall falls on its byte whatever the chunking.
  private class FaultyBody(
    private val ctx: Context?,
    private val source: InputStream,
    apply: Map<String, Map<String, Any?>>,
    private val sleep: (Int) -> Unit,
  ) : InputStream() {
    private val cut = mark(apply["cut"], "after")
    private val stall = mark(apply["stall"], "after")
    private val stallMs = apply["stall"]?.let { numericOption(it["ms"], 0) } ?: 0L
    private val corrupt = mark(apply["corrupt"], "at")
    private var stalled = false
    private var at = 0L

    private fun mark(fault: Map<String, Any?>?, key: String): Long? =
      fault?.let { numericOption(it[key], 0) }

    private fun cutError(): SdkError {
      val msg = "Simulated connection cut after $cut bytes"
      return ctx?.makeError("netsim_cut", msg) ?: SdkError("netsim_cut", msg, null)
    }

    override fun read(): Int {
      val one = ByteArray(1)
      val n = read(one, 0, 1)
      return if (n < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      if (0 == len) return 0
      if (cut != null && cut <= at) throw cutError()
      if (stall != null && !stalled && stall <= at) {
        stalled = true
        sleep(minOf(Int.MAX_VALUE.toLong(), stallMs).toInt())
      }
      var limit = len
      for (m in listOf(cut, stall)) {
        if (m != null && at < m) limit = minOf(limit.toLong(), m - at).toInt()
      }
      val n = source.read(buf, off, limit)
      if (n < 0) {
        if (cut != null && cut <= at) throw cutError()
        return -1
      }
      if (corrupt != null && at <= corrupt && corrupt < at + n) {
        val i = off + (corrupt - at).toInt()
        buf[i] = (buf[i].toInt() xor 0xff).toByte()
      }
      at += n
      return n
    }

    override fun close() = source.close()
  }

  internal fun timeoutError(ctx: Context?, kind: String, ms: Long): SdkError {
    val msg = "File transfer " + (if ("connect" == kind) "did not start within its connect timeout"
      else "moved no byte within its idle timeout") + " of " + ms + "ms"
    val err = ctx?.makeError("timeout", msg) ?: SdkError("timeout", msg, null)
    err.timeout = linkedMapOf("kind" to kind, "ms" to ms)
    return err
  }

  /**
   * One exchange of a file transfer under its connect and idle limits:
   * connect until the first byte moves either way (a request body chunk
   * pulled, or the response headers), then idle between bytes, the response
   * body included. java.net.http does not report its connect phase, so
   * connect ends there, as on a platform fetch. A blocking call cannot be
   * timed from inside: a watchdog thread interrupts the thread it holds and
   * closes the body, and the wrapper answers the expiry. The same watchdog
   * polls the caller's signal, and the definition's own is done with either, so
   * that a retry beneath ends as well. Where no `told` is given, nothing tells
   * how far a body held in memory has got, so its answer has the time that its
   * bytes may take.
   */
  internal fun timed(ctx: Context?, fetchdef: MutableMap<String, Any?>, told: TransferClock? = null,
    send: (MutableMap<String, Any?>) -> Any?): Any? {
    if (told != null && fetchdef is TimedDef) fetchdef.clock.toldBy(told)
    val limits = limits(ctx)
    val signal = fetchdef["signal"] as? Future<*> ?: ctx?.ctrl?.signal
    if (fetchdef is TimedDef || (limits[0] <= 0 && limits[1] <= 0 && signal == null)) {
      return send(fetchdef)
    }
    val clock = Clock(ctx, limits[0], limits[1], signal)

    val def = TimedDef(fetchdef, clock)
    def["signal"] = clock.over
    val body = def["body"]
    if (body is InputStream) {
      def["body"] = clock.ticking(body)
    }
    val reopen = fetchdef["reopen"]
    if (reopen is Function0<*>) {
      def["reopen"] = {
        val fresh = reopen()
        if (fresh is InputStream) clock.ticking(fresh) else fresh
      }
    }

    clock.start(unseenPieces(body))
    told?.let { clock.toldBy(it) }
    val res: Any?
    try {
      res = send(def)
    } catch (err: RuntimeException) {
      clock.cancelled()
      clock.sent()?.let { return it }
      clock.stop()
      throw err
    }
    clock.sent()?.let {
      release(res)
      return it
    }
    if (res !is Map<*, *>) {
      clock.stop()
      return res
    }
    val out = LinkedHashMap(res as Map<String, Any?>)
    val raw = out["stream"] ?: out["body"]
    if (raw !is InputStream) {
      clock.stop()
      return out
    }
    val wrapped = clock.reading(raw)
    if (out["stream"] != null) {
      out["stream"] = wrapped
    }
    if (out["body"] is InputStream) {
      out["body"] = wrapped
    }
    return out
  }

  /** A signal of an exchange's own, which is done with the caller's as well. */
  internal fun following(caller: Future<*>?): CompletableFuture<Void> = object : CompletableFuture<Void>() {
    override fun isDone(): Boolean = super.isDone() || true == caller?.isDone
  }

  // The watchdog of one exchange.
  private class Clock(
    private val ctx: Context?, private val connect: Long, private val idle: Long,
    private val signal: Future<*>?,
  ) {
    val over = following(signal)
    private var timer: ScheduledFuture<*>? = null
    private var poll: ScheduledFuture<*>? = null
    @Volatile
    var expired: SdkError? = null
    private var sender: Thread? = null
    private var reader: Thread? = null
    private var response: InputStream? = null
    private var released = false
    private var done = false

    @Synchronized
    fun start(unseen: Long) {
      this.sender = Thread.currentThread()
      if (0 < unseen) arm("idle", unseen, this.connect) else arm("connect")
      if (this.signal != null) {
        this.poll = WATCH.scheduleWithFixedDelay({ cancelled() }, 0, 20, TimeUnit.MILLISECONDS)
      }
    }

    // Looked at by the watchdog, and once more where the send failed: it can see the
    // caller's signal first.
    fun cancelled() {
      if (this.signal?.isDone == true) {
        fire(this.ctx?.makeError("request_aborted", "The request was cancelled.")
          ?: SdkError("request_aborted", "The request was cancelled.", null))
      }
    }

    // The transport is there, which begins its connection now.
    @Synchronized
    fun toldBy(told: TransferClock) {
      told.ticking = this::ticking
      arm("connect")
    }

    @Synchronized
    private fun arm(kind: String, times: Long = 1, more: Long = 0) {
      this.timer?.cancel(false)
      val ms = if ("connect" == kind) this.connect else this.idle
      if (this.expired == null && !this.done && 0 < ms) {
        this.timer = WATCH.schedule({ fire(timeoutError(this.ctx, kind, ms)) },
          (ms.toDouble() * times + more).toLong(), TimeUnit.MILLISECONDS)
      }
    }

    @Synchronized
    private fun fire(err: SdkError) {
      if (this.done || this.expired != null) {
        return
      }
      this.expired = err
      this.over.complete(null)
      this.poll?.cancel(false)
      this.sender?.interrupt()
      this.reader?.interrupt()
      release()
    }

    // The response is let go once, by the expiry or by its reader's close.
    @Synchronized
    private fun release() {
      val response = this.response
      if (response != null && !this.released) {
        this.released = true
        try {
          response.close()
        } catch (e: IOException) {
          // The read waiting on it fails either way.
        }
      }
    }

    // A piece of the request's body went. One can go after its answer has come, which
    // begins no limit.
    @Synchronized
    private fun moved() {
      if (this.sender != null) arm("idle")
    }

    // The send returned or threw: the expiry, if one came, with the
    // interrupt it raised cleared. From the headers on, the idle limit runs
    // only while a read waits on the network.
    @Synchronized
    fun sent(): SdkError? {
      this.sender = null
      val err = this.expired
      if (err != null) {
        Thread.interrupted()
        stop()
        return err
      }
      disarm()
      return null
    }

    @Synchronized
    private fun disarm() {
      this.timer?.cancel(false)
      this.timer = null
    }

    @Synchronized
    fun stop() {
      this.done = true
      this.timer?.cancel(false)
      this.poll?.cancel(false)
    }

    @Synchronized
    private fun holdReader(thread: Thread?) {
      this.reader = thread
    }

    fun ticking(source: InputStream): InputStream {
      val clock = this
      return object : InputStream() {
        override fun read(): Int {
          val one = ByteArray(1)
          val n = read(one, 0, 1)
          return if (n < 0) -1 else one[0].toInt() and 0xff
        }

        override fun read(buf: ByteArray, off: Int, len: Int): Int {
          clock.expired?.let { throw IOException(it.message) }
          val n = source.read(buf, off, len)
          if (0 < n) {
            clock.moved()
          }
          return n
        }

        override fun close() {
          source.close()
        }
      }
    }

    fun reading(source: InputStream): InputStream {
      val clock = this
      synchronized(this) {
        this.response = source
      }
      return object : InputStream() {
        override fun read(): Int {
          val one = ByteArray(1)
          val n = read(one, 0, 1)
          return if (n < 0) -1 else one[0].toInt() and 0xff
        }

        override fun read(buf: ByteArray, off: Int, len: Int): Int {
          clock.expired?.let { throw it }
          clock.holdReader(Thread.currentThread())
          clock.arm("idle")
          val n: Int
          try {
            n = source.read(buf, off, len)
          } catch (err: IOException) {
            clock.disarm()
            clock.holdReader(null)
            clock.expired?.let {
              Thread.interrupted()
              throw it
            }
            throw err
          }
          clock.disarm()
          clock.holdReader(null)
          clock.expired?.let {
            Thread.interrupted()
            throw it
          }
          if (n < 0) {
            clock.stop()
          }
          return n
        }

        override fun close() {
          clock.stop()
          clock.release()
        }
      }
    }
  }
}
