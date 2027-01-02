package SCALAPACKAGE.utility

import java.io.InputStream
import java.net.{URI, URLDecoder}
import java.nio.charset.StandardCharsets
import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.{Callable, CancellationException, ExecutionException, Executors, Future, ThreadFactory, TimeUnit, TimeoutException}
import java.util.function.Supplier
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

// A file transfer: what marks one, the rule for its redirects, its connect
// and idle limits, and the bytes it moved.
object Transfer {

  val Connect: Long = 10000L
  val Idle: Long = 30000L

  private val Loopback = Set("127.0.0.1", "[::1]", "::1", "localhost")

  // The shortest text in a URL's query that is taken for a secret by its length.
  private val SecretLength = 16

  private val Space = "(?U)\\s".r

  private val MediaType = "^(application|audio|font|image|message|model|multipart|text|video)/".r

  private val Idempotent = Set("GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE")

  private val NullBodyStatus = Set(101, 103, 204, 205, 304)

  val pool = Executors.newCachedThreadPool(new ThreadFactory {
    def newThread(r: Runnable): Thread = {
      val t = new Thread(r, "sdk-transfer")
      t.setDaemon(true)
      t
    }
  })

  // A fetch definition already under the limits, so that it is timed once.
  final class TimedDef(def0: JMap[String, Object]) extends LinkedHashMap[String, Object](def0)

  // The transfer record a request carries: the fetch definition's mark, else
  // the call's own.
  def transferOf(ctx: Context, fetchdef: JMap[String, Object]): JMap[String, Object] = {
    val fromDef = if (fetchdef == null) null else Helpers.toMapAny(fetchdef.get("transfer"))
    if (fromDef != null) fromDef
    else if (ctx == null) null
    else if (ctx.transfer != null) ctx.transfer
    else if (ctx.ctrl != null) ctx.ctrl.transfer
    else null
  }

  def binaryOptions(ctx: Context): JMap[String, Object] =
    if (ctx == null) new LinkedHashMap[String, Object]()
    else OptionUtility.featureOptions(ctx, "binary")

  val MaxSafe: Long = 9007199254740991L

  // A whole number within a safe integer and at least `min`; anything else,
  // a string included, takes the default and never "no limit".
  def numericOption(value: Object, fallback: Long, min: Long = 0L): Long = value match {
    case n @ (_: java.lang.Integer | _: java.lang.Long | _: java.lang.Short | _: java.lang.Byte) =>
      val v = n.asInstanceOf[java.lang.Number].longValue
      if (min <= v && v <= MaxSafe) v else fallback
    case n: java.lang.Number =>
      val d = n.doubleValue
      if (java.lang.Double.isFinite(d) && d == Math.floor(d) && min <= d && d <= MaxSafe.toDouble) d.toLong
      else fallback
    case _ => fallback
  }

  private def limit(value: Object, fallback: Long): Long = numericOption(value, fallback)

  // Digits only, within a safe integer; compared before it is read, so no
  // value can wrap. -1 for anything else.
  def digitsLong(s: String): Long = {
    if (s == null || s.isEmpty || !s.forall(c => '0' <= c && c <= '9')) return -1L
    val t = s.dropWhile(_ == '0')
    if (16 < t.length) -1L
    else if (t.isEmpty) 0L
    else { val v = t.toLong; if (v <= MaxSafe) v else -1L }
  }

  val Undeclared: Long = -1L
  val Unfit: Long = -2L

  // A numeric header: its value, Undeclared (absent or not all digits), or
  // Unfit (digits that do not fit a safe integer).
  def headerInteger(headers: Object, name: String): Long = {
    val text = Response.headerValue(headers, name).trim
    if (text.isEmpty || !text.forall(c => '0' <= c && c <= '9')) Undeclared
    else { val v = digitsLong(text); if (v < 0) Unfit else v }
  }

  // `bytes <first>-<last>/<total or *>`, first <= last < total; null else.
  def contentRange(header: String): (Long, Long, Long) = {
    val h = if (header == null) "" else header.trim
    if (!h.startsWith("bytes ")) return null
    val slash = h.split("/", -1)
    if (slash.length != 2) return null
    val span = slash(0).substring(6).split("-", -1)
    if (span.length != 2) return null
    val first = digitsLong(span(0))
    val last = digitsLong(span(1))
    if (first < 0 || last < 0 || last < first) return null
    if ("*" == slash(1)) return (first, last, -1L)
    val total = digitsLong(slash(1))
    if (total < 0 || total <= last) null else (first, last, total)
  }

  private def rangeNum(range: JMap[String, Object], key: String): Long =
    if (range == null || range.get(key) == null) -1L else numericOption(range.get(key), -1L)

  // A 206's range is the one asked for: `{ start, length }` to its end or the
  // file's end; `{ last }` the file's last bytes, all of them.
  def rangeAnswered(asked: JMap[String, Object], answered: (Long, Long, Long)): Boolean = {
    if (asked == null || answered == null) return false
    val (first, last, total) = answered
    if (asked.get("last") != null) {
      val n = rangeNum(asked, "last")
      0 <= n && 0 <= total && last == total - 1 && first == Math.max(0L, total - n)
    }
    else {
      val start = rangeNum(asked, "start")
      val length = rangeNum(asked, "length")
      if (start < 0 || length < 1) return false
      val end = start + length - 1
      first == start && last == (if (total < 0) end else Math.min(end, total - 1))
    }
  }

  def essence(mediaType: Object): String =
    (if (mediaType == null) "" else String.valueOf(mediaType)).split(";", 2)(0).trim.toLowerCase(java.util.Locale.ROOT)

  // The codings an answer lists, "" where it lists none but identity.
  def contentCoding(headers: Object): String =
    Response.headerValue(headers, "content-encoding").split(",").map(_.trim.toLowerCase(java.util.Locale.ROOT))
      .filter(c => c.nonEmpty && "identity" != c).mkString(", ")

  // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
  def declaredType(point: Object, answered: String): Boolean = {
    val res = Struct.getprop(point, "response")
    val alts = Struct.getprop(res, "alternatives") match {
      case l: JList[_] => l.toArray.toSeq.map(alt => Struct.getprop(alt, "media"))
      case _ => Seq.empty
    }
    val declared = (Struct.getprop(res, "media") +: alts).map(essence).filter(_.nonEmpty)
    answered.nonEmpty && declared.exists(media => media == answered || "*/*" == media ||
      (media.endsWith("/*") && answered.startsWith(media.dropRight(1))))
  }

  // What a file answer must be before a byte of it is taken: uncoded where
  // `identity` holds, of a type the operation declares. Its essence.
  def answeredFile(ctx: Context, headers: Object, identity: Boolean): String = {
    val coding = contentCoding(headers)
    if (coding.nonEmpty && identity) {
      throw ctx.makeError("binary_type_unexpected", "The server answered a file compressed (" +
        "content-encoding " + coding + "), which a file transfer never decodes.")
    }
    val mediaType = essence(Response.headerValue(headers, "content-type"))
    if (!declaredType(ctx.point, mediaType)) {
      throw ctx.makeError("binary_type_unexpected", "The server answered " +
        (if (mediaType.isEmpty) "no media type" else mediaType) + " where the operation declares " +
        essence(Struct.getprop(Struct.getprop(ctx.point, "response"), "media")) + ".")
    }
    mediaType
  }

  // A body's count against its declared length (-1 when not): past it as it
  // arrives, short of it at the end.
  def lengthFailure(ctx: Context, count: Long, length: Long, ended: Boolean): SdkError =
    if (length < 0) null
    else if (length < count) ctx.makeError("binary_truncated", "The server sent more than the " +
      length + " bytes it declared.")
    else if (ended && count != length) ctx.makeError("binary_truncated", "The server sent " + count +
      " of the " + length + " bytes it declared.")
    else null

  // A failure while a body was read, as the SDK's own: one it already coded
  // stands; anything else is a truncated transfer, its text never shown.
  def bodyFailure(ctx: Context, err: Throwable, count: Long, total: Long): RuntimeException = err match {
    case e: SdkError if e.code.startsWith("binary_") || "timeout" == e.code || "request_aborted" == e.code => e
    case _ =>
      val failed = ctx.makeError("binary_truncated", "The transfer stopped after " + count +
        (if (total < 0) "" else " of " + total) + " bytes.")
      failed.initCause(err)
      failed
  }

  // Cut at a character boundary, never inside a UTF-8 sequence.
  def cutUtf8(text: String, max: Int): String = {
    val out = new java.lang.StringBuilder
    var size = 0
    val points = text.codePoints.iterator
    var open = true
    while (open && points.hasNext) {
      val cp = points.nextInt()
      size += (if (cp < 0x80) 1 else if (cp < 0x800) 2 else if (cp < 0x10000) 3 else 4)
      if (max < size) open = false
      else out.appendCodePoint(cp)
    }
    out.toString
  }

  // Zero switches a limit off.
  def limits(ctx: Context): (Long, Long) = {
    val opts = binaryOptions(ctx)
    (limit(opts.get("connect"), Connect), limit(opts.get("idle"), Idle))
  }

  def hosts(ctx: Context): Seq[String] = binaryOptions(ctx).get("hosts") match {
    case l: JList[_] => l.toArray.toSeq.collect {
      case s: String if s.nonEmpty => s.trim.toLowerCase(java.util.Locale.ROOT)
    }
    case _ => Nil
  }

  def isUpload(transfer: JMap[String, Object], fetchdef: JMap[String, Object]): Boolean =
    (transfer != null && "write" == transfer.get("direction")) ||
      (fetchdef != null && fetchdef.get("body") != null)

  // The bytes a transfer moved, for a record of it; never the bytes themselves.
  // A stream handed to the caller is read after the record: -1, no count.
  def moved(ctx: Context): (String, String, Long) = {
    val transfer = transferOf(ctx, null)
    if (transfer == null) return null
    val direction = String.valueOf(transfer.getOrDefault("direction", ""))
    if (java.lang.Boolean.TRUE == transfer.get("streamed")) {
      return (String.valueOf(transfer.getOrDefault("slot", "")), direction, -1L)
    }
    val bytes: Long = transfer.get("count") match {
      case n: java.lang.Number => n.longValue
      case _ =>
        val body = if ("read" == direction) transfer.get("bytes")
          else if (ctx.spec == null) null else ctx.spec.body
        body match {
          case s: String => s.getBytes(StandardCharsets.UTF_8).length.toLong
          case b: Array[Byte] => b.length.toLong
          case p: BodyPlan => Math.max(0L, p.size)
          case _ => 0L
        }
    }
    (String.valueOf(transfer.getOrDefault("slot", "")), direction, bytes)
  }

  // What a capability URL holds that is a secret: the whole of it, its query,
  // and each value there that may be one.
  def capabilityForms(ctx: Context, url: URI): List[String] = {
    val whole = List(url.toString, url.getRawSchemeSpecificPart.replaceFirst("^//([^/?]*@)?", ""))
    val query = url.getRawQuery
    if (query == null || query.isEmpty) return whole
    val values = query.split("&").toList.flatMap { pair =>
      val at = pair.indexOf('=')
      val value = if (at < 0) "" else decoded(pair.substring(at + 1))
      if (secretValue(ctx, decoded(if (at < 0) pair else pair.substring(0, at)), value)) Some(value) else None
    }
    whole ++ (query :: values)
  }

  private def decoded(text: String): String = URLDecoder.decode(text, StandardCharsets.UTF_8)

  // A capability URL on another origin is a secret of this call from the
  // moment it is seen.
  def registerCapability(ctx: Context, url: URI): Unit = {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAddCall == null) return
    capabilityForms(ctx, url).foreach(ctx.utility.cleanAddCall(ctx, _))
  }

  // By its name, or as text too long for a word. A signed URL states plain
  // values too, such as `host` and `3600`, which a mask would hide wherever
  // they occur.
  private def secretValue(ctx: Context, name: String, value: String): Boolean =
    ctx.utility.cleanSecret(ctx, name, "") || (SecretLength <= value.length &&
      Space.findFirstIn(value).isEmpty && MediaType.findFirstIn(value).isEmpty)

  // A Location an answer gives on another origin than the request's names a
  // resource there, such as an upload session: a capability from the moment
  // the answer arrives.
  def registerLocation(ctx: Context, requested: Object, response: Object): Unit = {
    val headers = response match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]].get("headers")
      case _ => null
    }
    val location = Response.headerValue(headers, "location")
    if (location.isEmpty) return
    try {
      val from = new URI(String.valueOf(requested))
      val to = from.resolve(location)
      if (to.getHost != null && origin(to) != origin(from)) registerCapability(ctx, to)
    }
    catch { case _: Exception => }
  }

  private def loopback(url: URI): Boolean =
    url.getHost != null && Loopback.contains(url.getHost.toLowerCase(java.util.Locale.ROOT))

  def origin(url: URI): String = {
    val scheme = String.valueOf(url.getScheme).toLowerCase(java.util.Locale.ROOT)
    val port = if (url.getPort < 0) (if ("https" == scheme) 443 else 80) else url.getPort
    scheme + "://" + String.valueOf(url.getHost).toLowerCase(java.util.Locale.ROOT) + ":" + port
  }

  // Why a file transfer may not take a redirect hop, or null.
  def hopRefusal(ctx: Context, transfer: JMap[String, Object], fetchdef: JMap[String, Object],
      from: URI, to: URI): String = {
    val scheme = String.valueOf(to.getScheme).toLowerCase(java.util.Locale.ROOT)
    if ("http" != scheme && "https" != scheme) return "it leaves http and https"
    if ("https".equalsIgnoreCase(from.getScheme) && "http" == scheme) return "it leaves https for http"
    if (origin(from) == origin(to)) return null
    val listed = hostsListed(hosts(ctx), to)
    if (isUpload(transfer, fetchdef) && !listed) return "an upload never follows a redirect to another origin"
    if (hosts(ctx).nonEmpty && !listed) return "its host is not one the binary feature's hosts option names"
    if ("http" == scheme && !listed && !(loopback(from) && loopback(to))) {
      return "another origin is reached only over https"
    }
    null
  }

  private def hostsListed(listed: Seq[String], to: URI): Boolean = {
    val host = String.valueOf(to.getHost).toLowerCase(java.util.Locale.ROOT)
    listed.contains(host) || (0 <= to.getPort && listed.contains(host + ":" + to.getPort))
  }

  def redirectRefused(ctx: Context, status: Int, why: String): SdkError =
    ctx.makeError("binary_redirect_refused", "The file transfer was answered by a redirect (" +
      status + ") that it does not follow: " + why + ".")

  // A method whose request may be sent again with the same effect, or one the
  // idempotency feature keyed.
  def idempotent(ctx: Context, fetchdef: JMap[String, Object]): Boolean = {
    val method = String.valueOf(fetchdef.getOrDefault("method", "GET")).toUpperCase(java.util.Locale.ROOT)
    if (Idempotent.contains(method)) return true
    val name = OptionUtility.featureOption(ctx, "idempotency", "header") match {
      case s: String if s.nonEmpty => s.toLowerCase(java.util.Locale.ROOT)
      case _ => "idempotency-key"
    }
    Helpers.toMapAny(fetchdef.get("headers")) match {
      case null => false
      case hm => hm.keySet().stream().anyMatch(k => k != null && name == k.toLowerCase(java.util.Locale.ROOT))
    }
  }

  // The body for another attempt: a stream only from its reopen, never a
  // stream read twice and never one buffered to make it re-sendable.
  def resendBody(fetchdef: JMap[String, Object]): (Object, Boolean) = fetchdef.get("body") match {
    case _: InputStream => fetchdef.get("reopen") match {
      case s: Supplier[_] => (s.get().asInstanceOf[Object], false)
      case _ => (null, true)
    }
    case body => (body, false)
  }

  // A request that failed and cannot go again, with its failure as the cause.
  def bodySpent(ctx: Context, res: Object, err: RuntimeException, again: String): RuntimeException = {
    val status = Struct.getprop(res, "status") match { case n: java.lang.Number => n.intValue; case _ => -1 }
    val failed = if (err != null) String.valueOf(err.getMessage) else "status " + status
    val out = ctx.makeError("binary_source_spent", "The request failed (" + failed + ") and is not " + again +
      ": its body is a stream, which cannot be sent again.")
    out.initCause(if (err != null) err else new RuntimeException("status " + status))
    out
  }

  // A request that states no bytes is whole with its headers, so what its
  // body gives is read before they go.
  def checkEmpty(ctx: Context, fetchdef: JMap[String, Object]): Unit = fetchdef.get("body") match {
    case body: InputStream if "0" == Struct.getprop(fetchdef.get("headers"), "content-length") =>
      readOut(ctx, body, fetchdef.get("signal") match { case f: Future[_] => f; case _ => null })
    case _ =>
  }

  // Reads a body that should hold nothing, until the caller's signal is done.
  def readOut(ctx: Context, body: InputStream, signal: Future[_]): Unit =
    try Threads.call(signal, () => body.read())
    catch {
      case _: CancellationException => throw Control.abortedError(ctx)
      case err: Exception => throw BodyPlan.refusal(ctx, err)
    }

  // Faults inside an answer's body, for a simulated network: the body fails
  // after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
  // applies to the next `times` answers (default 1) to a file transfer that
  // have a 2xx status and a body of bytes or a stream; any other answer passes
  // untouched and leaves the count as it was.
  def bodyFaults(spec: Object, sleep: Int => Unit): (Context, Object, JMap[String, Object]) => Object = {
    val faults = Helpers.toMapAny(spec)
    val left = new LinkedHashMap[String, java.lang.Long]()
    for (kind <- Seq("cut", "stall", "corrupt")) {
      val fault = if (faults == null) null else Helpers.toMapAny(faults.get(kind))
      left.put(kind, java.lang.Long.valueOf(if (fault == null) 0L else numericOption(fault.get("times"), 1L)))
    }

    (ctx, res, fetchdef) => res match {
      case answer0: JMap[_, _] if faults != null && transferOf(ctx, fetchdef) != null =>
        val answer = answer0.asInstanceOf[JMap[String, Object]]
        val raw = if (answer.get("stream") != null) answer.get("stream") else answer.get("body")
        val code = answer.get("status") match { case n: java.lang.Number => n.intValue; case _ => -1 }
        val apply = new LinkedHashMap[String, JMap[String, Object]]()
        if ((raw.isInstanceOf[InputStream] || raw.isInstanceOf[Array[Byte]]) && 200 <= code && code < 300) {
          left.synchronized {
            left.forEach { (kind, n) =>
              if (0 < n) {
                left.put(kind, java.lang.Long.valueOf(n - 1))
                apply.put(kind, Helpers.toMapAny(faults.get(kind)))
              }
            }
          }
        }
        if (apply.isEmpty) res
        else {
          val source = raw match {
            case b: Array[Byte] => new java.io.ByteArrayInputStream(b)
            case in: InputStream => in
          }
          val body = new FaultyBody(ctx, source, apply, sleep)
          val out = new LinkedHashMap[String, Object](answer)
          out.put("body", body)
          if (answer.get("stream") != null) out.put("stream", body)
          out
        }
      case _ => res
    }
  }

  // A body read up to each mark and no further in one read, so a cut or a
  // stall falls on its byte whatever the chunking.
  private final class FaultyBody(ctx: Context, source: InputStream, apply: JMap[String, JMap[String, Object]],
      sleep: Int => Unit) extends InputStream {
    private def mark(kind: String, key: String): Long = apply.get(kind) match {
      case null => -1L
      case fault => numericOption(fault.get(key), 0L)
    }
    private val cut = mark("cut", "after")
    private val stall = mark("stall", "after")
    private val stallMs = mark("stall", "ms")
    private val corrupt = mark("corrupt", "at")
    private var stalled = false
    private var at = 0L

    private def cutError(): SdkError = {
      val msg = "Simulated connection cut after " + cut + " bytes"
      if (ctx == null) new SdkError("netsim_cut", msg, null) else ctx.makeError("netsim_cut", msg)
    }

    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }

    override def read(buf: Array[Byte], off: Int, len: Int): Int = {
      if (0 == len) return 0
      if (0 <= cut && cut <= at) throw cutError()
      if (0 <= stall && !stalled && stall <= at) {
        stalled = true
        sleep(Math.min(Int.MaxValue.toLong, stallMs).toInt)
      }
      var limit = len.toLong
      for (m <- Seq(cut, stall) if 0 <= m && at < m) limit = Math.min(limit, m - at)
      val n = source.read(buf, off, limit.toInt)
      if (n < 0) {
        if (0 <= cut && cut <= at) throw cutError()
        return -1
      }
      if (0 <= corrupt && at <= corrupt && corrupt < at + n) {
        buf(off + (corrupt - at).toInt) = (buf(off + (corrupt - at).toInt) ^ 0xff).toByte
      }
      at += n
      n
    }

    override def close(): Unit = source.close()
  }

  def timeoutError(ctx: Context, kind: String, ms: Long): SdkError = {
    val err = ctx.makeError("timeout", "File transfer " + (if ("connect" == kind)
      "did not start within its connect timeout" else "moved no byte within its idle timeout") +
      " of " + ms + "ms")
    val data = new LinkedHashMap[String, Object]()
    data.put("kind", kind)
    data.put("ms", java.lang.Long.valueOf(ms))
    err.timeout = data
    err
  }

  // Connect from the start to the first byte moved either way, then idle
  // between bytes, the response body included.
  private final class Clock(ctx: Context, connect: Long, idle: Long) {
    @volatile var expired: SdkError = null
    @volatile private var deadline: Long = Long.MaxValue
    @volatile private var kind = "connect"

    def arm(k: String): Unit = synchronized {
      if (expired != null) return
      kind = k
      val ms = if ("connect" == k) connect else idle
      deadline = if (0 < ms) System.nanoTime() + ms * 1000000L else Long.MaxValue
    }

    def moved(): Unit = arm("idle")

    def remaining: Long = synchronized {
      if (Long.MaxValue == deadline) Long.MaxValue
      else Math.max(0L, (deadline - System.nanoTime()) / 1000000L)
    }

    def expire(): SdkError = synchronized {
      if (expired == null) expired = timeoutError(ctx, kind, if ("connect" == kind) connect else idle)
      expired
    }
  }

  // A body the transport reads as it sends: each chunk moves the clock, and
  // nothing is read once a limit has expired.
  private final class Ticking(in: InputStream, clock: Clock) extends InputStream {
    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }
    override def read(buf: Array[Byte], off: Int, len: Int): Int = {
      if (clock.expired != null) throw clock.expired
      val n = in.read(buf, off, len)
      if (0 < n) clock.moved()
      n
    }
    override def close(): Unit = in.close()
  }

  // A response body read under the idle limit: a read that waits past it
  // fails, closes the body, and no further read is attempted.
  private final class Idling(in: InputStream, clock: Clock, idle: Long) extends InputStream {
    private val released = new java.util.concurrent.atomic.AtomicBoolean()
    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }
    override def read(buf: Array[Byte], off: Int, len: Int): Int = {
      if (clock.expired != null) throw clock.expired
      val tmp = new Array[Byte](len)
      val task: Future[Integer] = pool.submit(new Callable[Integer] {
        def call(): Integer = java.lang.Integer.valueOf(in.read(tmp, 0, len))
      })
      val n =
        try if (0 < idle) task.get(idle, TimeUnit.MILLISECONDS).intValue else task.get().intValue
        catch {
          case _: TimeoutException =>
            val err = clock.expire()
            task.cancel(true)
            release()
            throw err
          case e: ExecutionException => e.getCause match {
            case r: RuntimeException => throw r
            case io: java.io.IOException => throw io
            case other => throw new RuntimeException(other)
          }
        }
      if (0 < n) {
        System.arraycopy(tmp, 0, buf, off, n)
        clock.moved()
      }
      n
    }
    // The body is let go once, by the idle lapse or by this reader's close.
    private def release(): Unit = if (released.compareAndSet(false, true)) try in.close() catch { case _: Exception => }
    override def close(): Unit = release()
  }

  // Runs one exchange of a file transfer under its connect and idle limits.
  // The JDK transport does not show the connection, so connect ends at the
  // first request-body chunk read or the response headers. Each expiry
  // cancels the exchange and fails it with `timeout`.
  def timed(ctx: Context, fetchdef: JMap[String, Object],
      send: (Context, JMap[String, Object]) => Object): Object = {
    val (connect, idle) = limits(ctx)
    if (fetchdef.isInstanceOf[TimedDef] || (connect <= 0 && idle <= 0)) send(ctx, fetchdef)
    else Threads.offPool(() => timed(ctx, fetchdef, send, new Clock(ctx, connect, idle), idle))
  }

  private def timed(ctx: Context, fetchdef: JMap[String, Object],
      send: (Context, JMap[String, Object]) => Object, clock: Clock, idle: Long): Object = {
    val defn = new TimedDef(fetchdef)
    defn.get("body") match {
      case in: InputStream => defn.put("body", new Ticking(in, clock))
      case _ =>
    }
    fetchdef.get("reopen") match {
      case s: Supplier[_] =>
        val reopen: Supplier[InputStream] = () => new Ticking(s.get().asInstanceOf[InputStream], clock)
        defn.put("reopen", reopen)
      case _ =>
    }

    // Past a limit the exchange can go on beside its call, so what it writes
    // there is its own until the call takes its answer.
    val own = ctx.clone()
    if (ctx.out != null) own.out = new LinkedHashMap[String, Object](ctx.out)
    own.links = Clean.callLinks(ctx)
    def keep(): Unit = if (ctx.out != null) ctx.out.putAll(own.out)

    // An answer that lands once the call has given up on it is let go, by
    // whichever of the two comes second.
    val lock = new Object
    var gone = false
    var landed: Object = null
    def abandon(): Nothing = {
      Fetcher.closeBody(lock.synchronized { gone = true; landed })
      throw clock.expired
    }

    clock.arm("connect")
    val task: Future[Object] = pool.submit(new Callable[Object] {
      def call(): Object = {
        val answer = send(own, defn)
        if (lock.synchronized { landed = answer; gone }) Fetcher.closeBody(answer)
        answer
      }
    })
    var res: Object = null
    var waiting = true
    while (waiting) {
      if (clock.expired != null) {
        task.cancel(true)
        abandon()
      }
      val wait = Math.min(clock.remaining, 50L)
      if (wait <= 0 && clock.remaining <= 0) {
        clock.expire()
      }
      else {
        try {
          res = task.get(Math.max(1L, wait), TimeUnit.MILLISECONDS)
          waiting = false
        }
        catch {
          case _: TimeoutException =>
          case e: ExecutionException =>
            if (clock.expired != null) throw clock.expired
            keep()
            e.getCause match {
              case r: RuntimeException => throw r
              case other => throw new RuntimeException(other)
            }
        }
      }
    }
    if (clock.expired != null) abandon()
    keep()
    clock.moved()

    res match {
      case m: JMap[_, _] =>
        val resmap = m.asInstanceOf[JMap[String, Object]]
        val status = resmap.get("status") match { case n: java.lang.Number => n.intValue; case _ => 0 }
        val raw = Option(resmap.get("stream")).getOrElse(resmap.get("body"))
        raw match {
          case in: InputStream if !NullBodyStatus.contains(status) =>
            val out = new LinkedHashMap[String, Object](resmap)
            val wrapped = new Idling(in, clock, idle)
            if (resmap.get("stream") != null) out.put("stream", wrapped)
            if (resmap.get("body").isInstanceOf[InputStream]) out.put("body", wrapped)
            out
          case _ => res
        }
      case _ => res
    }
  }
}
