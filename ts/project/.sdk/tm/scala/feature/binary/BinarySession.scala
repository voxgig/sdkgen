package SCALAPACKAGE.feature.binary

import java.io.{IOException, InputStream}
import java.net.URI
import java.security.MessageDigest
import java.util.{ArrayList, Base64, Collections, LinkedHashMap, WeakHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryFeature, BinarySessionPlugin}
import SCALAPACKAGE.utility.{Fetcher, Media, Origin, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// What the SDK knows of one session, kept for as long as its entity instance
// lives: where the create said it is, and how far it has gone.
private final class SessionState {
  var location: String = null
  var origin: String = null
  var size: java.lang.Long = null
  var offset: java.lang.Long = null
  var sha256: String = null
  var resumed: Boolean = false
  var refused: java.lang.Integer = null
}

private final case class SessionRead(offset: Long, size: java.lang.Long, limit: java.lang.Long,
    complete: java.lang.Boolean)

// An upload session's driver: send() is a loop over the entity's own
// operations, reading the offset and appending from it in chunks, each one
// run of the pipeline; the dialect's plugin, read from the feature's plugin
// table, says what goes on the wire.
final class BinarySessions(feature: BinaryFeature) {

  import BinarySessions._

  private val states: JMap[Object, SessionState] =
    Collections.synchronizedMap(new WeakHashMap[Object, SessionState]())

  private def state(entity: Object): SessionState = states.synchronized {
    var one = states.get(entity)
    if (one == null) {
      one = new SessionState()
      states.put(entity, one)
    }
    one
  }

  def driver(entity: SdkEntity, entctx: Context, defn: JMap[String, Object]): BinarySessionDriver =
    new BinarySessionDriver {
      def send(source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object =
        BinarySessions.this.send(entity, entctx, defn, source, opts, ctrl)
      def token(): JMap[String, Object] = BinarySessions.this.token(entity, entctx, defn)
      def resume(token: Object): SdkEntity = BinarySessions.this.resume(entity, entctx, defn, token)
    }

  // A create of a session entity says where the session is.
  def done(ctx: Context): Unit = {
    if (ctx.op == null || "create" != ctx.op.name || !ctx.entity.isInstanceOf[BinarySessionEntity] ||
        ctx.result == null || !ctx.result.ok || ctx.spec == null) return
    val one = state(ctx.entity)
    val location = Response.headerValue(ctx.result.headers, "location")
    try {
      val from = new URI(ctx.spec.url)
      one.origin = Transfer.origin(from)
      if (location.nonEmpty) {
        val at = Fetcher.resolveLocation(from, location)
        one.location = at.toString
        // The session keeps this URL, so its mask outlives the call that met it.
        if (Transfer.origin(at) != one.origin) capability(ctx, JMap.of("url", one.location))
      }
    }
    catch { case _: Exception => }
  }

  def token(entity: SdkEntity, ctx: Context, defn: JMap[String, Object]): JMap[String, Object] = {
    val one = state(entity)
    val record = asMap(entity.data())
    val matched = new LinkedHashMap[String, Object]()
    if (record.get("id") != null) matched.put("id", record.get("id"))
    matched.putAll(asMap(entity.matchArgs()))
    // resume() takes no list and no map in a token's match.
    matched.values().removeIf(value => !scalar(value))
    val token = new LinkedHashMap[String, Object]()
    token.put("binary$", Token)
    token.put("entity", entity.getName())
    token.put("dialect", defn.get("dialect"))
    token.put("match", matched)
    token.put("offset", if (whole(one.offset)) one.offset else java.lang.Long.valueOf(0L))
    val size: Object = if (whole(one.size)) one.size
      else if (whole(record.get("size"))) java.lang.Long.valueOf(record.get("size").asInstanceOf[Number].longValue)
      else null
    if (size != null) token.put("size", size)
    if (one.location != null) token.put("url", one.location)
    if (one.sha256 != null && whole(one.offset)) token.put("sha256", one.sha256)
    if (one.refused != null) token.put("refused", one.refused)
    capability(ctx, token)
    token
  }

  def resume(entity: SdkEntity, ctx: Context, defn: JMap[String, Object], offered: Object): SdkEntity = {
    def invalid(why: String) = ctx.makeError("binary_resume_invalid", "The resume token " + why + ".")
    val token = offered match {
      case m: JMap[_, _] if Token == m.get("binary$") => m.asInstanceOf[JMap[String, Object]]
      case _ => throw invalid("is not an upload session's")
    }
    if (entity.getName() != token.get("entity") || String.valueOf(defn.get("dialect")) != token.get("dialect")) {
      throw invalid("is for another entity or dialect")
    }
    val matched = token.get("match") match {
      case m: JMap[_, _] if m.values().toArray.forall(scalar) => m.asInstanceOf[JMap[String, Object]]
      case _ => throw invalid("names no record")
    }
    val size = token.get("size")
    if (!whole(token.get("offset")) || (size != null && !whole(size))) {
      throw invalid("holds no whole offset and size")
    }
    val offset = token.get("offset").asInstanceOf[Number].longValue
    if (size != null && size.asInstanceOf[Number].longValue < offset) {
      throw invalid("holds an offset past its size")
    }
    val sha = token.get("sha256")
    sha match {
      case null =>
      case s: String if Digest.matcher(s).matches() =>
      case _ => throw invalid("holds a digest that is not a SHA-256 value")
    }
    if (token.get("refused") != null) throw invalid("is of an upload that was refused: open a new one")
    var url: URI = null
    if (token.get("url") != null) {
      url = token.get("url") match {
        case s: String => try new URI(s) catch { case _: Exception => null }
        case _ => null
      }
      val scheme = if (url == null || url.getScheme == null) "" else url.getScheme.toLowerCase(java.util.Locale.ROOT)
      if (url == null || !("http" == scheme || "https" == scheme) || url.getHost == null) {
        throw invalid("holds a session URL that is not http or https")
      }
      if (url.getRawUserInfo != null) throw invalid("holds a session URL with credentials in it")
      if (!reachable(ctx, ownOrigin(ctx, entity.getName(), url), url)) {
        throw invalid("holds a session URL on an origin this client does not reach")
      }
    }
    capability(ctx, token)

    val next = entity.make().asInstanceOf[SdkEntity]
    next.matchArgs(new LinkedHashMap[String, Object](matched))
    next.data(new LinkedHashMap[String, Object](matched))
    val one = state(next)
    one.offset = java.lang.Long.valueOf(offset)
    one.size = if (size == null) null else java.lang.Long.valueOf(size.asInstanceOf[Number].longValue)
    one.sha256 = sha.asInstanceOf[String]
    one.location = if (url == null) null else url.toString
    one.origin = if (url == null) null else Transfer.origin(url)
    one.resumed = true
    next
  }

  def send(entity: SdkEntity, ctx: Context, defn: JMap[String, Object], source: Object,
      opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val name = Plugins.getOrElse(String.valueOf(defn.get("dialect")), null)
    val dialect = (if (name == null) null else feature.plugin(name)) match {
      case d: BinarySessionPlugin => d
      case _ => throw ctx.makeError("binary_feature_inactive", "send() needs the binary feature's " +
        (if (name == null) "session" else name) + " plugin, which this SDK does not have active.")
    }
    if (java.lang.Boolean.FALSE == feature.optionsOf.get("write")) throw feature.denied(ctx, "write")

    val one = state(entity)
    origins(ctx, one)

    val src: BinarySourceBase = source match {
      case s: BinarySourceBase => s
      case b: Array[Byte] => BinarySource.bytes(b)
      case t: String => BinarySource.bytes(t)
      case _ => throw ctx.makeError("binary_source_refused", "send() takes bytes, a String or a " +
        "source built by client.binary.")
    }
    val cursor = new SessionCursor(src)
    try run(entity, ctx, defn, dialect, one, cursor, opts, ctrl)
    finally cursor.release()
  }

  private def run(entity: SdkEntity, ctx: Context, defn: JMap[String, Object], dialect: BinarySessionPlugin,
      one: SessionState, cursor: SessionCursor, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    if (one.refused != null) {
      throw conflict(ctx, "ended with HTTP " + one.refused + " and takes no more bytes: open a new one")
    }
    val options = asMap(feature.optionsOf.get("session"))
    val attempts = Transfer.numericOption(options.get("attempts"), Attempts, 1L)
    var chunk = Transfer.numericOption(if (opts == null) null else opts.get("chunk"),
      Transfer.numericOption(options.get("chunk"), Chunk, 1L), 1L)
    val signals = dialect.signals

    val progress = if (ctrl == null) null else ctrl.get("progress")
    var last = 0L
    var attempt = 1
    // A report to the caller never changes the upload it reports on.
    def report(offset: Long, size: Long, end: Boolean): Unit = {
      val now = System.currentTimeMillis()
      if (progress != null && (end || BinaryFeature.Interval <= now - last)) {
        last = now
        val p = new LinkedHashMap[String, Object]()
        p.put("slot", "")
        p.put("direction", "write")
        p.put("count", java.lang.Long.valueOf(offset))
        p.put("total", java.lang.Long.valueOf(size))
        p.put("attempt", java.lang.Integer.valueOf(attempt))
        p.put("restarted", java.lang.Boolean.valueOf(1 < attempt))
        try progress match {
          case f: Function1[_, _] => f.asInstanceOf[JMap[String, Object] => Any](p)
          case c: java.util.function.Consumer[_] => c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(p)
          case _ =>
        }
        catch { case e: Throwable if scala.util.control.NonFatal(e) => }
      }
    }

    val first = offsetRead(entity, ctx, defn, dialect, ctrl)
    val known = scala.collection.mutable.ArrayBuffer[Long]()
    val asked = if (opts == null) null else opts.get("size")
    if (whole(asked)) known += asked.asInstanceOf[Number].longValue
    if (0 <= cursor.source.size) known += cursor.source.size
    if (one.size != null) known += one.size.longValue
    if (first.size != null) known += first.size.longValue
    if (known.isEmpty) {
      throw ctx.makeError("binary_source_refused", "send() needs the size of what it sends: give a " +
        "source that knows it, or the size option.")
    }
    val size = known.head
    if (known.exists(_ != size)) {
      throw (if (one.resumed) ctx.makeError("binary_resume_invalid", "The source is not the file the " +
          "session holds: their sizes differ.")
        else ctx.makeError("binary_source_refused", "The source's size, the size option and the " +
          "session's size do not agree."))
    }
    if (size < first.offset) throw conflict(ctx, "answered an offset past the size of the upload")
    if (first.limit != null) {
      val limit = first.limit.longValue
      if (limit < AppendFloor && limit < size - first.offset) {
        throw conflict(ctx, "limits an append to " + limit + " bytes, below the least this SDK sends (" +
          AppendFloor + ")")
      }
      chunk = Math.min(chunk, limit)
    }
    one.size = java.lang.Long.valueOf(size)

    verify(ctx, one, cursor, first.offset)
    cursor.checkEmpty(ctx, signal(ctrl))

    val loop = new SessionLoop(ctx, one, cursor, size, attempts, first.offset)
    loop.judge(first.complete, signals)

    var broke = false
    while (!loop.complete && !broke) {
      val length = Math.min(chunk, size - loop.offset)
      val end = loop.offset + length
      val fin = end == size
      loop.sent = Math.max(loop.sent, end)
      val record = transfer(dialect, "append", dialect.appendHeaders(loop.offset, length, fin))
      var failed = false
      try append(entity, defn, record, cursor, loop.offset, length, ctrl)
      catch {
        case err: RuntimeException =>
          val code = err match { case e: SdkError => e.code; case _ => null }
          if ("request_aborted" == code || aborted(ctrl)) throw err
          val status = err match { case e: SdkError => e.status; case _ => -1 }
          // The upload is whole, and what it was for refused it: no append changes that.
          if (400 <= status && signals && java.lang.Boolean.TRUE == dialect.completeOf(answerOf(record))) {
            one.refused = java.lang.Integer.valueOf(status)
            throw err
          }
          if (404 == status || 410 == status) throw gone(ctx, status)
          if (!cursor.replayable) {
            cursor.failed = true
            if ("binary_source_spent" == code) throw err
            throw spent(ctx)
          }
          loop.failures += 1
          attempt += 1
          if (attempts <= loop.failures) throw err
          loop.reread(offsetRead(entity, ctx, defn, dialect, ctrl), signals)
          failed = true
      }

      if (!failed) {
        val answer = answerOf(record)
        var moved = dialect.offsetOf(answer)
        val confirms = if (signals) dialect.completeOf(answer) else null
        // An answer that says only whether the upload is complete took the whole append.
        if (Transfer.Undeclared == moved && !fin && confirms != null) moved = end
        var settled = false
        if (Transfer.Undeclared == moved) {
          if (!(signals && fin)) throw conflict(ctx, "answered an append without the offset it reached")
          if (java.lang.Boolean.TRUE != confirms) {
            loop.reread(offsetRead(entity, ctx, defn, dialect, ctrl), signals)
            if (!loop.complete) throw conflict(ctx, "did not confirm the upload complete")
            broke = true
            settled = true
          }
          else moved = size
        }
        if (!settled) {
          val was = loop.offset
          loop.settle(loop.stated(moved))
          if (java.lang.Boolean.TRUE == confirms) loop.judge(confirms, signals)
          if (fin && loop.offset == size) {
            if (lastAnswerCompletes(signals, confirms)) loop.complete = true
            else {
              loop.reread(offsetRead(entity, ctx, defn, dialect, ctrl), signals)
              if (!loop.complete) throw conflict(ctx, "did not confirm the upload complete")
            }
            report(loop.offset, size, false)
          }
          else if (loop.offset <= was) {
            loop.failures += 1
            attempt += 1
            if (attempts <= loop.failures) {
              throw conflict(ctx, "took no bytes of an append, more often than the attempts option allows")
            }
          }
          else {
            loop.failures = 0
            report(loop.offset, size, false)
          }
        }
      }
    }

    report(loop.offset, size, true)
    entity
  }

  // A source that can be read from its start must begin with the bytes the
  // session already holds, as far as a digest of them was kept.
  private def verify(ctx: Context, one: SessionState, cursor: SessionCursor, offset: Long): Unit = {
    val hash = sha256()
    if (hash == null) return
    cursor.prefix = new SessionPrefix(hash)
    if (one.sha256 != null && one.offset != null && cursor.replayable) {
      if (!cursor.prefix.settle(ctx, cursor, one.offset.longValue) || one.sha256 != cursor.prefix.digest()) {
        throw ctx.makeError("binary_resume_invalid", "The source is not the file the session holds: " +
          "its first " + one.offset + " bytes differ.")
      }
    }
    one.offset = java.lang.Long.valueOf(offset)
    one.sha256 = if (cursor.prefix.settle(ctx, cursor, offset)) cursor.prefix.digest() else null
    if (one.sha256 == null) cursor.prefix = null
  }

  private def transfer(dialect: BinarySessionPlugin, phase: String, headers: JMap[String, String]): JMap[String, Object] = {
    val out = feature.sessionTransfer()
    val session = new LinkedHashMap[String, Object]()
    session.put("dialect", dialect.dialect)
    session.put("phase", phase)
    session.put("headers", headers)
    out.put("session", session)
    out
  }

  private def offsetRead(entity: SdkEntity, ctx: Context, defn: JMap[String, Object], dialect: BinarySessionPlugin,
      ctrl: JMap[String, Object]): SessionRead = {
    val record = transfer(dialect, "offset", dialect.offsetHeaders())
    try operate(entity, String.valueOf(defn.get("offset")), new LinkedHashMap[String, Object](), callCtrl(ctrl, record))
    catch {
      case err: SdkError if 404 == err.status || 410 == err.status => throw gone(ctx, err.status)
    }
    val answer = answerOf(record)
    val data = asMap(entity.data())
    val told = dialect.offsetOf(answer)
    val stated = dialect.sizeOf(answer)
    if (Transfer.Unfit == told || Transfer.Unfit == stated) throw unfit(ctx)
    val offset = if (0 <= told) told
      else if (whole(data.get("offset"))) data.get("offset").asInstanceOf[Number].longValue else 0L
    val size: java.lang.Long = if (0 <= stated) java.lang.Long.valueOf(stated)
      else if (whole(data.get("size"))) java.lang.Long.valueOf(data.get("size").asInstanceOf[Number].longValue)
      else null
    val limit = dialect.limitOf(answer)
    SessionRead(offset, size, if (0 < limit) java.lang.Long.valueOf(limit) else null,
      if (dialect.signals) dialect.completeOf(answer) else null)
  }

  private def append(entity: SdkEntity, defn: JMap[String, Object], record: JMap[String, Object],
      cursor: SessionCursor, offset: Long, length: Long, ctrl: JMap[String, Object]): Unit = {
    record.put("total", java.lang.Long.valueOf(length))
    val data = new LinkedHashMap[String, Object]()
    data.put(Media.RawBody, new SessionSlice(cursor, offset, length))
    operate(entity, String.valueOf(defn.get("append")), data, callCtrl(ctrl, record))
  }
}

object BinarySessions {

  private val Plugins = Map("tus" -> "session-tus", "ietf" -> "session-rufh")

  private val Chunk = 8388608L

  private val Attempts = 5L

  private val Token = "session"

  // The least a server may hold an append to while more than that is left.
  private val AppendFloor = 1024L

  private val Digest = "^[A-Za-z0-9+/]{43}=$".r.pattern

  // The record a session transfer's answer leaves for the driver.
  def answer(transfer: JMap[String, Object], headers: JMap[String, Object]): Unit = {
    val session = if (transfer == null) null else transfer.get("session")
    session match {
      case m: JMap[_, _] =>
        val out = new LinkedHashMap[String, String]()
        if (headers != null) headers.forEach((k, v) =>
          if (k != null && v != null) out.put(k.toLowerCase(java.util.Locale.ROOT), String.valueOf(v)))
        m.asInstanceOf[JMap[String, Object]].put("answer", out)
      case _ =>
    }
  }

  private[binary] def whole(n: Object): Boolean = n match {
    case v @ (_: java.lang.Integer | _: java.lang.Long | _: java.lang.Short) =>
      val l = v.asInstanceOf[Number].longValue
      0 <= l && l <= Transfer.MaxSafe
    case v @ (_: java.lang.Double | _: java.lang.Float) =>
      val d = v.asInstanceOf[Number].doubleValue
      Math.floor(d) == d && 0 <= d && d <= Transfer.MaxSafe.toDouble
    case _ => false
  }

  private def scalar(value: Object): Boolean = value match {
    case null | _: String | _: java.lang.Number | _: java.lang.Boolean => true
    case _ => false
  }

  private def gone(ctx: Context, status: Int): SdkError = {
    val err = ctx.makeError("binary_session_expired", "The upload session is gone (HTTP " + status +
      "): it expired or was abandoned; open a new one.")
    err.status = status
    err
  }

  private[binary] def conflict(ctx: Context, why: String): SdkError = {
    val err = ctx.makeError("binary_session_conflict", "The session " + why + ".")
    err.status = 409
    err
  }

  private[binary] def unfit(ctx: Context): SdkError =
    conflict(ctx, "answered an offset or a length that does not fit a safe integer")

  private[binary] def spent(ctx: Context): SdkError =
    ctx.makeError("binary_source_spent", "A stream source is read once: an append that failed after " +
      "its bytes left cannot be sent again. Send a source that can be read again (bytes or a file) " +
      "to resume.")

  // The last append's answer completes an IETF session unless it says
  // Upload-Complete ?0: one that states the whole size and leaves the field
  // out is taken as complete, as the reference does.
  private def lastAnswerCompletes(signals: Boolean, confirms: java.lang.Boolean): Boolean =
    !signals || java.lang.Boolean.FALSE != confirms

  // The URL is on an origin the entity's operations go to: the client's base,
  // or a server that one of them declares.
  private def ownOrigin(ctx: Context, entity: String, url: URI): Boolean = {
    val origins = new ArrayList[Object]()
    asMap(Struct.getpath(ctx.config, java.util.List.of("entity", entity, "op"))).values().forEach(op =>
      asList(Struct.getprop(op, "points")).forEach(point =>
        asList(Struct.getprop(point, "servers")).forEach(server => origins.add(Origin.serverUrl(ctx, server).url))))
    val link = new LinkedHashMap[String, Object]()
    link.put("origins", origins)
    Origin.apiOrigin(ctx, url.toString, link)
  }

  private def asList(value: Object): JList[Object] = value match {
    case l: JList[_] => l.asInstanceOf[JList[Object]]
    case _ => java.util.List.of()
  }

  // The API's own origin, or a host the hosts option names.
  private def reachable(ctx: Context, own: Boolean, url: URI): Boolean = {
    if (own) return true
    val hosts = Transfer.hosts(ctx)
    val host = String.valueOf(url.getHost).toLowerCase(java.util.Locale.ROOT)
    hosts.contains(host) || (0 <= url.getPort && hosts.contains(host + ":" + url.getPort))
  }

  // A session URL is a capability and no request follows it. One on another
  // origin refuses the session unless the hosts option names its host.
  private def origins(ctx: Context, one: SessionState): Unit = {
    if (one.location == null) return
    val ok = try {
      val url = new URI(one.location)
      reachable(ctx, Transfer.origin(url) == one.origin, url)
    }
    catch { case _: Exception => false }
    if (!ok) {
      throw ctx.makeError("binary_redirect_refused", "The upload session is on another origin, which " +
        "no append reaches unless the binary feature's hosts option names it.")
    }
  }

  private def capability(ctx: Context, token: JMap[String, Object]): Unit = {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAdd == null) return
    token.get("url") match {
      case url: String => Transfer.capabilityForms(ctx, new URI(url)).foreach(ctx.utility.cleanAdd(ctx, _))
      case _ =>
    }
    asMap(token.get("match")).values().forEach {
      case s: String => ctx.utility.cleanAdd(ctx, s)
      case _ =>
    }
  }

  private def asMap(value: Object): JMap[String, Object] = Helpers.toMapAny(value) match {
    case null => new LinkedHashMap[String, Object]()
    case m => m
  }

  private[binary] def sha256(): MessageDigest =
    try MessageDigest.getInstance("SHA-256") catch { case _: Exception => null }

  private[binary] def copy(hash: MessageDigest): MessageDigest = hash.clone().asInstanceOf[MessageDigest]

  private def signal(ctrl: JMap[String, Object]): java.util.concurrent.Future[_] =
    (if (ctrl == null) null else ctrl.get("signal")) match {
      case f: java.util.concurrent.Future[_] => f
      case _ => null
    }

  private def aborted(ctrl: JMap[String, Object]): Boolean = signal(ctrl) != null && signal(ctrl).isDone

  // The caller's control for one run of an operation, less its progress,
  // which only send() reports to.
  private def callCtrl(ctrl: JMap[String, Object], transfer: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (ctrl != null) out.putAll(ctrl)
    out.remove("progress")
    out.put("transfer", transfer)
    out
  }

  private def operate(entity: SdkEntity, op: String, arg: JMap[String, Object], ctrl: JMap[String, Object]): Object =
    op match {
      case "load" => entity.load(arg, ctrl)
      case "create" => entity.create(arg, ctrl)
      case "update" => entity.update(arg, ctrl)
      case "patch" => entity.patch(arg, ctrl)
      case other => throw Helpers.unsupportedOp(other, entity.getName())
    }

  private def answerOf(transfer: JMap[String, Object]): JMap[String, String] =
    asMap(transfer.get("session")).get("answer") match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, String]]
      case _ => new LinkedHashMap[String, String]()
    }
}

// The state of one send(): the offset it holds, the furthest it sent, the
// furthest the server acknowledged, and the failures and rewinds counted.
private final class SessionLoop(ctx: Context, one: SessionState, cursor: SessionCursor, size: Long,
    attempts: Long, start: Long) {
  var offset: Long = start
  var acked: Long = start
  var sent: Long = start
  var failures = 0L
  var rewinds = 0L
  var complete = false

  // An offset the server states: whole, within what was sent and the size;
  // one behind what it acknowledged is a rewind, which no later success
  // forgives.
  def stated(told: Long): Long = {
    if (Transfer.Unfit == told) throw BinarySessions.unfit(ctx)
    if (told < 0 || size < told || Math.max(sent, acked) < told) {
      throw BinarySessions.conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
    }
    if (told < acked) {
      rewinds += 1
      if (attempts <= rewinds) {
        throw BinarySessions.conflict(ctx, "moved its offset back behind bytes it had acknowledged, more " +
          "often than the attempts option allows")
      }
    }
    acked = Math.max(acked, told)
    told
  }

  def settle(at: Long): Unit = {
    offset = at
    one.offset = java.lang.Long.valueOf(at)
    val prefix = cursor.prefix
    one.sha256 = if (prefix != null && prefix.settle(ctx, cursor, at)) prefix.digest() else null
    if (one.sha256 == null) cursor.prefix = null
  }

  // The server's word completes an upload at its last byte, and refuses one before it.
  def judge(said: java.lang.Boolean, signals: Boolean): Unit = {
    if (java.lang.Boolean.TRUE == said && offset < size) {
      throw BinarySessions.conflict(ctx, "marked the upload complete before its last byte")
    }
    complete = offset == size && (!signals || java.lang.Boolean.TRUE == said)
  }

  def reread(read: SessionRead, signals: Boolean): Unit = {
    settle(stated(read.offset))
    judge(read.complete, signals)
  }
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
private final class SessionPrefix(hash: MessageDigest) {
  private var base: MessageDigest = hash
  private var run: MessageDigest = BinarySessions.copy(hash)
  var at = 0L
  private var runAt = 0L

  def feed(from: Long, buf: Array[Byte], off: Int, len: Int): Unit =
    if (from <= runAt && runAt < from + len) {
      val skip = (runAt - from).toInt
      run.update(buf, off + skip, len - skip)
      runAt = from + len
    }

  // The digest moves to a stated offset; false when the bytes up to it
  // cannot be read again.
  def settle(ctx: Context, cursor: SessionCursor, offset: Long): Boolean = {
    if (offset != runAt) {
      if (!cursor.replayable) return false
      val from = if (offset < at) 0L else at
      run = if (0 == from) BinarySessions.sha256() else BinarySessions.copy(base)
      runAt = from
      if (runAt < offset) {
        val in = cursor.source.openAt(ctx, from)
        try {
          val buf = new Array[Byte](65536)
          var more = true
          while (more && runAt < offset) {
            val n = in.read(buf, 0, Math.min(buf.length.toLong, offset - runAt).toInt)
            if (n < 0) more = false
            else {
              run.update(buf, 0, n)
              runAt += n
            }
          }
        }
        catch { case _: IOException => return false }
        finally in.close()
      }
      if (offset != runAt) return false
    }
    base = BinarySessions.copy(run)
    at = offset
    true
  }

  def digest(): String = Base64.getEncoder.encodeToString(BinarySessions.copy(base).digest())
}

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails.
private final class SessionCursor(val source: BinarySourceBase) {
  var prefix: SessionPrefix = null
  var failed = false
  private var reader: InputStream = null
  private var at = 0L

  def replayable: Boolean = source.replayable

  def read(ctx: Context, start: Long, length: Long): InputStream = {
    val cursor = this
    val replay = replayable
    val in =
      if (replay) source.openAt(ctx, start)
      else {
        if (reader == null && !failed) {
          reader = source.openAt(ctx, start)
          at = start
        }
        if (failed || start != at) throw BinarySessions.spent(ctx)
        reader
      }
    new InputStream {
      private var left = length
      private var pos = start

      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
      }

      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        if (left <= 0) return -1
        if (0 == len) return 0
        val n = in.read(buf, off, Math.min(len.toLong, left).toInt)
        if (n < 0) {
          throw ctx.makeError("binary_source_refused", "The source ended " + left +
            " bytes before the size the session was given.")
        }
        if (cursor.prefix != null) cursor.prefix.feed(pos, buf, off, n)
        pos += n
        left -= n
        if (!replay) cursor.at += n
        n
      }

      override def close(): Unit = if (replay) in.close()
    }
  }

  // No append reads a source that declares no bytes: what it gives is seen here.
  def checkEmpty(ctx: Context, signal: java.util.concurrent.Future[_]): Unit =
    if (0 == source.size) {
      val plan = new BodyPlan(Seq(source), null)
      try Transfer.readOut(ctx, plan.open(ctx), signal)
      finally plan.release()
      if (!replayable) reader = InputStream.nullInputStream()
    }

  // The caller's source is let go: its reader closed, then the source's own release.
  def release(): Unit = {
    val held = reader
    reader = null
    failed = true
    try if (held != null) held.close() catch { case _: Exception => }
    try source.release() catch { case _: RuntimeException => }
  }
}

// One append's share of a source. It has no release of its own, so the end
// of one append's body never lets the caller's stream go.
private final class SessionSlice(cursor: SessionCursor, start: Long, length: Long)
    extends BinarySourceBase(null, cursor.source.mediaType) {

  def kind: String = "bytes"

  def size: Long = length

  def replayable: Boolean = cursor.replayable

  def open(ctx: Context): InputStream = cursor.read(ctx, start, length)
}
