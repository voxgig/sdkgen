package SCALAPACKAGE.utility

import java.io.InputStream
import java.net.URI
import java.nio.charset.StandardCharsets
import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.{Callable, ExecutionException, Executors, Future, ThreadFactory, TimeUnit, TimeoutException}
import java.util.function.Supplier
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

// A file transfer: what marks one, the rule for its redirects, its connect
// and idle limits, and the bytes it moved.
object Transfer {

  val Connect: Long = 10000L
  val Idle: Long = 30000L

  private val Loopback = Set("127.0.0.1", "[::1]", "::1", "localhost")

  private val Idempotent = Set("GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE")

  private val NullBodyStatus = Set(101, 103, 204, 205, 304)

  private val pool = Executors.newCachedThreadPool(new ThreadFactory {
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

  def binaryOptions(ctx: Context): JMap[String, Object] = {
    if (ctx == null) return new LinkedHashMap[String, Object]()
    val options = if (ctx.options != null) ctx.options
      else if (ctx.client != null) ctx.client.optionsMap() else null
    Helpers.toMapAny(Struct.getpath(options, java.util.List.of("feature", "binary"))) match {
      case null => new LinkedHashMap[String, Object]()
      case m => m
    }
  }

  private def limit(value: Object, fallback: Long): Long = value match {
    case n: java.lang.Number if 0 <= n.doubleValue => n.longValue
    case _ => fallback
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
  def moved(ctx: Context): (String, String, Long) = {
    val transfer = transferOf(ctx, null)
    if (transfer == null) return null
    val direction = String.valueOf(transfer.getOrDefault("direction", ""))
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

  // A capability URL on another origin is a secret from the moment it is
  // seen: the whole of it, and what its query carries.
  def registerCapability(ctx: Context, url: URI): Unit = {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAdd == null) return
    val add = ctx.utility.cleanAdd
    add(ctx, url.toString)
    val query = url.getRawQuery
    val path = if (url.getRawPath == null) "" else url.getRawPath
    add(ctx, url.getRawAuthority + path + (if (query == null) "" else "?" + query))
    if (query != null && query.nonEmpty) {
      add(ctx, query)
      for (pair <- query.split("&")) {
        val eq = pair.indexOf('=')
        if (0 <= eq && eq + 1 < pair.length) {
          add(ctx, pair.substring(eq + 1))
          add(ctx, java.net.URLDecoder.decode(pair.substring(eq + 1), StandardCharsets.UTF_8))
        }
      }
    }
  }

  private def loopback(url: URI): Boolean =
    url.getHost != null && Loopback.contains(url.getHost.toLowerCase(java.util.Locale.ROOT))

  private def origin(url: URI): String = {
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
    val name = Struct.getpath(if (ctx == null) null else ctx.options,
      java.util.List.of("feature", "idempotency", "header")) match {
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
            try in.close() catch { case _: Exception => }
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
    override def close(): Unit = in.close()
  }

  // Runs one exchange of a file transfer under its connect and idle limits.
  // The JDK transport does not show the connection, so connect ends at the
  // first request-body chunk read or the response headers. Each expiry
  // cancels the exchange and fails it with `timeout`.
  def timed(ctx: Context, fetchdef: JMap[String, Object], send: JMap[String, Object] => Object): Object = {
    val (connect, idle) = limits(ctx)
    if (fetchdef.isInstanceOf[TimedDef] || (connect <= 0 && idle <= 0)) return send(fetchdef)

    val clock = new Clock(ctx, connect, idle)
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

    clock.arm("connect")
    val task: Future[Object] = pool.submit(new Callable[Object] { def call(): Object = send(defn) })
    var res: Object = null
    var waiting = true
    while (waiting) {
      if (clock.expired != null) {
        task.cancel(true)
        throw clock.expired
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
            e.getCause match {
              case r: RuntimeException => throw r
              case other => throw new RuntimeException(other)
            }
        }
      }
    }
    if (clock.expired != null) throw clock.expired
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
