package SCALAPACKAGE.feature.binary

import java.io.{IOException, InputStream, UncheckedIOException}
import java.net.URI
import java.security.MessageDigest
import java.util.{ArrayList, Base64, Collections, LinkedHashMap, WeakHashMap, List => JList, Map => JMap}
import java.util.concurrent.Future
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryFeature, BinaryHasher, BinaryPartsPlugin, BinaryPlugin, BinarySending, BinarySessionPlugin}
import SCALAPACKAGE.utility.{Binary, Fetcher, Media, OptionUtility, Origin, Plain, PrepareHeaders, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// What the SDK knows of one session, kept for as long as its entity instance
// lives: where the create said it is, and how far it has gone.
final class SessionState {
  var location: String = null
  var origin: String = null
  var size: java.lang.Long = null
  var offset: java.lang.Long = null
  var sha256: String = null
  var resumed: Boolean = false
  var refused: java.lang.Integer = null

  // Of an upload in parts: its record's key, the arguments that found the record, and
  // what of the body that opened it another operation requires as well.
  var of: String = null
  var args: JMap[String, Object] = null
  var sent: JMap[String, Object] = null

  // The size of each part but the last, and what the completion lists of each.
  var part: java.lang.Long = null
  var parts: JList[Object] = null

  // Whether the upload is complete, and the record of another entity that send()
  // resolved to. The entity itself is none: a weak map's value must not hold its key.
  var answered: Boolean = false
  var answer: SdkEntity = null
}

// An upload session's driver: send() is a loop that reads the offset and
// appends from it in chunks, whichever way the session is reached. An entity's
// own operations reach one, each request one run of the pipeline; the dialect's
// plugin, read from the feature's plugin table, says what goes on the wire.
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

  private def keep(entity: Object, one: SessionState): SessionState = {
    states.put(entity, one)
    one
  }

  // An upload in parts counts for itself, and its plugin says of which record.
  private def stateOf(entity: SdkEntity, ctx: Context, defn: JMap[String, Object], what: String): SessionState =
    if (Parts != defn.get("dialect")) state(entity)
    else keep(entity, partsPlugin(ctx, what).counted(entity, ctx, state(entity)))

  def driver(entity: SdkEntity, entctx: Context, defn: JMap[String, Object]): BinarySessionDriver =
    new BinarySessionDriver {
      def send(source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): SdkEntity =
        BinarySessions.this.send(entity, entctx, defn, source, opts, ctrl)
      def token(): JMap[String, Object] = BinarySessions.this.token(entity, entctx, defn)
      def resume(token: Object): SdkEntity = BinarySessions.this.resume(entity, entctx, defn, token)
    }

  // A call that is one of a loop's says what it was answered, and a create of a
  // session entity where the session is.
  def done(ctx: Context): Unit = {
    val result = ctx.result
    val heard = if (ctx.ctrl == null) null else ctx.ctrl.heard
    if (heard != null) {
      heard.sent = ctx.out.get("fetchdef") != null
      heard.status = if (result == null) -1 else result.status
      heard.record = if (result == null) null else result.resdata
      heard.headers = lowered(if (ctx.response == null) null else ctx.response.headers)
    }
    if (!ctx.entity.isInstanceOf[BinarySessionEntity] || result == null || !result.ok || ctx.spec == null) return
    if (Parts == Struct.getpath(ctx.config, java.util.List.of("entity", ctx.entity.getName(), "session", "dialect"))) {
      feature.plugin(PartsPlugin) match {
        case plugin: BinaryPartsPlugin => keep(ctx.entity, plugin.found(ctx, state(ctx.entity)))
        case _ =>
      }
      return
    }
    if (ctx.op == null || "create" != ctx.op.name) return
    val one = state(ctx.entity)
    val location = Response.headerValue(result.headers, "location")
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
    val one = stateOf(entity, ctx, defn, "token()")
    val token = new LinkedHashMap[String, Object]()
    token.put("binary$", Token)
    token.put("entity", entity.getName())
    token.put("dialect", defn.get("dialect"))
    if (Parts == defn.get("dialect")) {
      val kept = partsPlugin(ctx, "token()").token(entity, ctx, one)
      registerKey(ctx, kept.key)
      token.putAll(kept.token)
      return token
    }
    val record = asMap(entity.data())
    val matched = new LinkedHashMap[String, Object]()
    if (record.get("id") != null) matched.put("id", record.get("id"))
    matched.putAll(asMap(entity.matchArgs()))
    // resume() takes no list and no map in a token's match.
    matched.values().removeIf(value => !scalar(value))
    token.put("match", matched)
    one.synchronized {
      token.put("offset", if (one.offset != null) one.offset else java.lang.Long.valueOf(0L))
      val size = if (one.size != null) one.size else wholeOf(record.get("size"))
      if (size != null) token.put("size", size)
      if (one.location != null) token.put("url", one.location)
      if (one.sha256 != null && one.offset != null) token.put("sha256", one.sha256)
    }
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
    if (token.containsKey("slot")) {
      throw invalid("is a binary slot's: give it to the slot's put() as its resume option")
    }
    if (entity.getName() != token.get("entity") || String.valueOf(defn.get("dialect")) != token.get("dialect")) {
      throw invalid("is for another entity or dialect")
    }
    val matched = token.get("match") match {
      case m: JMap[_, _] if m.values().toArray.forall(scalar) => m.asInstanceOf[JMap[String, Object]]
      case _ => throw invalid("names no record")
    }
    val offset = wholeOf(token.get("offset"))
    val size = wholeOf(token.get("size"))
    if (offset == null || (token.get("size") != null && size == null)) {
      throw invalid("holds no whole offset and size")
    }
    if (size != null && size < offset) throw invalid("holds an offset past its size")
    val sha = token.get("sha256")
    sha match {
      case null =>
      case s: String if Digest.matcher(s).matches() =>
      case _ => throw invalid("holds a digest that is not a SHA-256 value")
    }
    if (token.get("refused") != null) throw invalid("is of an upload that was refused: open a new one")
    if (Parts == defn.get("dialect")) {
      val found = partsPlugin(ctx, "resume()").resume(entity, ctx, token, invalid)
      registerKey(ctx, found.key)
      keep(found.next, found.state)
      return found.next
    }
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
    one.offset = offset
    one.size = size
    one.sha256 = sha.asInstanceOf[String]
    one.location = if (url == null) null else url.toString
    one.origin = if (url == null) null else Transfer.origin(url)
    one.resumed = true
    next
  }

  def send(entity: SdkEntity, ctx: Context, defn: JMap[String, Object], source: Object,
      opts: JMap[String, Object], ctrl: JMap[String, Object]): SdkEntity = {
    val parted = if (Parts == defn.get("dialect")) partsPlugin(ctx, "send()") else null
    val dialect = if (parted != null) null else dialectPlugin(ctx, defn.get("dialect"), "send()")
    if (java.lang.Boolean.FALSE == feature.optionsOf.get("write")) throw feature.denied(ctx, "write")

    val one = stateOf(entity, ctx, defn, "send()")
    origins(ctx, one)

    val src = Binary.asSource(source)
    if (src == null) {
      throw ctx.makeError("binary_source_refused", "send() takes bytes, a String or a " +
        "source built by client.binary.")
    }
    if (one.answered) {
      new SessionCursor(src).release()
      return if (one.answer == null) entity else one.answer
    }
    val transfer = feature.newTransfer("", "write", null, ctrl)
    val way = if (parted != null) parted.way(new BinarySending(feature, entity, ctx, one, src, transfer, ctrl))
      else new EntityWay(feature, entity, ctx, defn, dialect, ctrl)
    drive(way, one, src, transfer, opts, ctrl)
    BinaryFeature.tick(transfer, true)
    if (one.answer == null) entity else one.answer
  }

  private def inactive(ctx: Context, name: String, what: String): SdkError =
    ctx.makeError("binary_feature_inactive", what + " needs the binary feature's " +
      (if (name == null) "session" else name) + " plugin, which this SDK does not have active.")

  private def partsPlugin(ctx: Context, what: String): BinaryPartsPlugin = feature.plugin(PartsPlugin) match {
    case p: BinaryPartsPlugin => p
    case _ => throw inactive(ctx, PartsPlugin, what)
  }

  private def dialectPlugin(ctx: Context, dialect: Object, what: String): BinarySessionPlugin = {
    val name = pluginOf(dialect)
    (if (name == null) null else feature.plugin(name)) match {
      case p: BinarySessionPlugin => p
      case _ => throw inactive(ctx, name, what)
    }
  }

  // Sends a source to a session, however it is reached, and lets the source go.
  private[binary] def drive(way: Way, one: SessionState, source: BinarySourceBase, transfer: JMap[String, Object],
      opts: JMap[String, Object], ctrl: JMap[String, Object]): Unit = {
    val cursor = new SessionCursor(source)
    try new SessionLoop(feature, way, one, cursor, transfer, ctrl).send(opts)
    finally cursor.release()
  }
}

object BinarySessions {

  // Where a session says it is. An offset is `own` where the SDK counted it,
  // which says nothing of a lost answer.
  final class Read(val offset: Long, val size: java.lang.Long, val limit: java.lang.Long,
    val complete: java.lang.Boolean, val own: Boolean = false)

  // What an append's answer says of the session: its offset, as a dialect reads
  // it; its refusal as `err`, and as `after` the time that the refusal asks to
  // wait.
  final class Said(val offset: Long, val complete: java.lang.Boolean, val err: RuntimeException = null,
    val after: String = null)

  // How the loop reaches a session.
  trait Way {
    def ctx: Context

    // The call that the loop runs for, as its messages name it.
    def call: String

    // Whether the dialect says when an upload is complete.
    def signals: Boolean

    // Each append but the last is a multiple of this, and none is over `most`.
    def grain: Long = 1L

    def most: Long = Long.MaxValue

    // False where the dialect has no empty append.
    def empty: Boolean = true

    // The size of each append but the last, or null where the way has no say in it.
    def cut(size: Long, chunk: Long): java.lang.Long = null

    def offset(): Read

    def append(cursor: SessionCursor, offset: Long, length: Long, last: Boolean): Said

    // Told of each offset that the loop goes on from.
    def keep(state: SessionState): Unit = {}
  }

  // The dialect of an upload whose session is an entity of numbered parts.
  val Parts = "parts"

  val PartsPlugin = "session-parts"

  private val Plugins = Map("tus" -> "session-tus", "ietf" -> "session-rufh", "graph" -> "session-graph",
    "google" -> "session-google")

  private[binary] val Chunk = 8388608L

  val Attempts = 5L

  val Token = "session"

  // The least a server may hold an append to while more than that is left.
  private[binary] val AppendFloor = 1024L

  private[binary] val Digest = "^[A-Za-z0-9+/]{43}=$".r.pattern

  // The codes of what the SDK itself refuses, which no second try mends.
  private val Refusal = "^(?:binary|cost|fetch|hmac|spec|url)_.*".r.pattern

  // What the path of a value holds before a name, where the value is a header's.
  val Header = "header:"

  // The refusals that say how long to wait before another request.
  private[binary] val Waited = Seq(429, 503)

  // The plugin that speaks a dialect, null for one that this SDK does not know.
  def pluginOf(dialect: Object): String = dialect match {
    case name: String => Plugins.getOrElse(name, null)
    case _ => null
  }

  // The record a session transfer's answer leaves for the driver.
  def answer(transfer: JMap[String, Object], headers: JMap[String, Object]): Unit =
    (if (transfer == null) null else transfer.get("session")) match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]].put("answer", lowered(headers))
      case _ =>
    }

  // An answer's headers, their names in lower case.
  def lowered(headers: Object): JMap[String, String] = {
    val out = new LinkedHashMap[String, String]()
    headers match {
      case m: JMap[_, _] => m.forEach((k, v) =>
        if (k != null && v != null) out.put(String.valueOf(k).toLowerCase(java.util.Locale.ROOT), String.valueOf(v)))
      case _ =>
    }
    out
  }

  // The value at a path of an answer: in its record, or among its headers.
  def valueAt(path: Object, record: Object, headers: Object): Object = path match {
    case text: String if text.startsWith(Header) =>
      val value = Response.headerValue(headers, text.substring(Header.length))
      if (value.isEmpty) null else value
    case text: String if text.nonEmpty =>
      text.split("\\.", -1).foldLeft(record)((at, name) => Struct.getprop(at, name, null))
    case _ => null
  }

  def keyHeader(ctx: Context): String = OptionUtility.featureOption(ctx, "idempotency", "header") match {
    case name: String if name.nonEmpty => name
    case _ => "Idempotency-Key"
  }

  // What the caller's control says to a call that the SDK makes for another
  // one: all but what is that one's own, such as its idempotency key.
  def innerCtrl(ctx: Context, ctrl: JMap[String, Object]): JMap[String, Object] = {
    val passed = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    for (name <- Seq("accept", "explain", "progress", "transfer", "heard")) passed.remove(name)
    val own = Plain.nameMap(passed.get("headers"))
    if (own != null) {
      val headers = new LinkedHashMap[String, Object](own)
      PrepareHeaders.dropHeaders(headers, Seq(keyHeader(ctx)))
      passed.put("headers", headers)
    }
    passed
  }

  // An instance with an entity's record and match, which a call changes in its place.
  def copyOf(entity: SdkEntity): SdkEntity = {
    val made = entity.make().asInstanceOf[SdkEntity]
    made.hold(Struct.clone(entity.heldData()), Struct.clone(entity.heldMatch()))
    made
  }

  // Whether an error is a refusal of the SDK's own.
  def refusal(err: Throwable): Boolean = err match {
    case e: SdkError => e.code != null && Refusal.matcher(e.code).matches()
    case _ => false
  }

  def wholeOf(n: Object): java.lang.Long = n match {
    case v @ (_: java.lang.Integer | _: java.lang.Long | _: java.lang.Short) =>
      val l = v.asInstanceOf[Number].longValue
      if (0 <= l && l <= Transfer.MaxSafe) java.lang.Long.valueOf(l) else null
    case v @ (_: java.lang.Double | _: java.lang.Float) =>
      val d = v.asInstanceOf[Number].doubleValue
      if (Math.floor(d) == d && 0 <= d && d <= Transfer.MaxSafe.toDouble) java.lang.Long.valueOf(d.toLong) else null
    case _ => null
  }

  // A whole option at least 1; anything else takes the default.
  def option(value: Object, fallback: Long): Long = Transfer.numericOption(value, fallback, 1L)

  private[binary] def scalar(value: Object): Boolean = value match {
    case null | _: String | _: java.lang.Number | _: java.lang.Boolean => true
    case _ => false
  }

  // `sent` says that the file's last bytes went to the session before.
  private[binary] def gone(ctx: Context, status: Int, sent: Boolean): SdkError = {
    val err = ctx.makeError("binary_session_expired", "The upload session is gone (HTTP " + status +
      "): it expired or was abandoned; open a new one." + (if (!sent) "" else " The last bytes of the " +
      "file had been sent to it, so the file may have arrived."))
    err.status = status
    err
  }

  def conflict(ctx: Context, why: String): SdkError = {
    val err = ctx.makeError("binary_session_conflict", "The session " + why + ".")
    err.status = 409
    err
  }

  def unfit(ctx: Context): SdkError = conflict(ctx, "answered no offset that can be read, or an offset " +
    "or a length that does not fit a safe integer")

  private[binary] def spent(ctx: Context): SdkError =
    ctx.makeError("binary_source_spent", "A stream source is read once: an append that failed after " +
      "its bytes left cannot be sent again. Send a source that can be read again (bytes or a file) " +
      "to resume.")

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

  private[binary] def asList(value: Object): JList[Object] = value match {
    case l: JList[_] => l.asInstanceOf[JList[Object]]
    case _ => java.util.List.of()
  }

  private[binary] def asMap(value: Object): JMap[String, Object] = Helpers.toMapAny(value) match {
    case null => new LinkedHashMap[String, Object]()
    case m => m
  }

  // The API's own origin, or a host the hosts option names.
  private def reachable(ctx: Context, own: Boolean, url: URI): Boolean = own || Transfer.hostListed(ctx, url)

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

  private def registerKey(ctx: Context, key: Object): Unit =
    if (key != null) capability(ctx, JMap.of("match", JMap.of("key", key)))

  private def capability(ctx: Context, token: JMap[String, Object]): Unit = {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAdd == null) return
    token.get("url") match {
      case url: String => Transfer.capabilityForms(ctx, new URI(url)).foreach(ctx.utility.cleanAdd(ctx, _))
      case _ =>
    }
    asMap(token.get("match")).values().forEach {
      case s: String if s.nonEmpty => ctx.utility.cleanAdd(ctx, s)
      case _ =>
    }
  }

  // SHA-256 where the runtime has it; without it a session keeps no digest.
  private[binary] def sha256(): MessageDigest =
    try MessageDigest.getInstance("SHA-256") catch { case _: Exception => null }

  private[binary] def copy(hash: MessageDigest): MessageDigest = hash.clone().asInstanceOf[MessageDigest]

  private[binary] def signalOf(ctrl: JMap[String, Object]): Future[_] =
    (if (ctrl == null) null else ctrl.get("signal")) match {
      case f: Future[_] => f
      case _ => null
    }
}

// A session reached by its entity's own operations, each request one run of
// the pipeline.
private final class EntityWay(feature: BinaryFeature, entity: SdkEntity, val ctx: Context,
    defn: JMap[String, Object], dialect: BinarySessionPlugin, ctrl: JMap[String, Object]) extends BinarySessions.Way {

  import BinarySessions._

  val call: String = "send()"

  val signals: Boolean = dialect.signals

  def offset(): Read = {
    val record = transfer("offset", dialect.offsetHeaders())
    run("offset", new LinkedHashMap[String, Object](), record)
    val answer = answerOf(record)
    val data = asMap(entity.data())
    val told = dialect.offsetOf(answer)
    val stated = dialect.sizeOf(answer)
    if (Transfer.Unfit == told || Transfer.Unfit == stated) throw unfit(ctx)
    val held = wholeOf(data.get("offset"))
    val limit = dialect.limitOf(answer)
    new Read(if (0 <= told) told else if (held == null) 0L else held.longValue,
      if (0 <= stated) java.lang.Long.valueOf(stated) else wholeOf(data.get("size")),
      if (0 < limit) java.lang.Long.valueOf(limit) else null, completeOf(answer))
  }

  def append(cursor: SessionCursor, offset: Long, length: Long, last: Boolean): Said = {
    val record = transfer("append", dialect.appendHeaders(offset, length, last))
    record.put("total", java.lang.Long.valueOf(length))
    val data = new LinkedHashMap[String, Object]()
    data.put(Media.RawBody, cursor.slice(offset, length))
    val err = try { run("append", data, record); null } catch { case thrown: RuntimeException => thrown }
    val answer = answerOf(record)
    new Said(dialect.offsetOf(answer), completeOf(answer), err, answer.get("retry-after"))
  }

  private def completeOf(answer: JMap[String, String]): java.lang.Boolean =
    if (signals) dialect.completeOf(answer) else null

  // The caller's control for one run of an operation, less its progress,
  // which only send() reports to.
  private def run(phase: String, arg: JMap[String, Object], record: JMap[String, Object]): Unit = {
    val passed = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    passed.remove("progress")
    passed.put("transfer", record)
    BinaryCall.run(entity, String.valueOf(defn.get(phase)), arg, passed)
  }

  private def transfer(phase: String, headers: JMap[String, String]): JMap[String, Object] = {
    val out = feature.newTransfer("", "write", null, null)
    val session = new LinkedHashMap[String, Object]()
    session.put("dialect", dialect.dialect)
    session.put("phase", phase)
    session.put("headers", headers)
    out.put("session", session)
    out
  }

  private def answerOf(transfer: JMap[String, Object]): JMap[String, String] =
    asMap(transfer.get("session")).get("answer") match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, String]]
      case _ => new LinkedHashMap[String, String]()
    }
}

// One send(): the offset it holds, the furthest it sent, the furthest the
// server acknowledged, and the failures and rewinds counted.
private final class SessionLoop(feature: BinaryFeature, way: BinarySessions.Way, one: SessionState,
    cursor: SessionCursor, transfer: JMap[String, Object], ctrl: JMap[String, Object]) {

  import BinarySessions._

  private val ctx = way.ctx
  private val signal = signalOf(ctrl)
  private var attempts = Attempts
  private var size = 0L
  private var offset = 0L
  private var acked = 0L
  private var sent = 0L
  private var attempt = 1
  private var failures = 0L
  private var rewinds = 0L
  private var complete = false

  // Whether the session may hold the file's last bytes: they were sent to it.
  private var tail = one.size != null && 1L <= one.size && one.size == one.offset

  private def read(): Read =
    try way.offset()
    catch { case err: SdkError if 404 == err.status || 410 == err.status => throw gone(ctx, err.status, tail) }

  def send(opts: JMap[String, Object]): Unit = {
    if (one.refused != null) {
      throw conflict(ctx, "ended with HTTP " + one.refused + " and takes no more bytes: open a new one")
    }
    val options = asMap(feature.optionsOf.get("session"))
    attempts = option(options.get("attempts"), Attempts)
    var chunk = option(if (opts == null) null else opts.get("chunk"), option(options.get("chunk"), Chunk))

    val first = read()
    size = sizeOf(if (opts == null) null else opts.get("size"), first)
    if (size < first.offset) throw conflict(ctx, "answered an offset past the size of the upload")
    if (first.limit != null) {
      val limit = first.limit.longValue
      if (limit < AppendFloor && limit < size - first.offset) {
        throw conflict(ctx, "limits an append to " + limit + " bytes, below the least this SDK sends (" +
          AppendFloor + ")")
      }
      chunk = Math.min(chunk, limit)
    }
    chunk = Math.min(chunk, way.most)
    chunk = way.cut(size, chunk) match {
      case null => Math.max(way.grain, chunk - chunk % way.grain)
      case cut => cut.longValue
    }
    one.size = java.lang.Long.valueOf(size)

    verify(first.offset)
    cursor.checkEmpty(ctx, signal)
    way.keep(one)

    offset = first.offset
    acked = offset
    sent = offset
    judge(first.complete)

    var refusal: RuntimeException = null
    var ended = false
    while (!complete && !ended) {
      val length = Math.min(chunk, size - offset)
      if (0 == length && !way.empty) {
        throw (if (refusal != null) refusal else conflict(ctx, "holds the whole file and has not completed it"))
      }
      val last = offset + length == size
      val before = tail
      tail = tail || last
      sent = Math.max(sent, offset + length)
      val said = way.append(cursor, offset, length, last)
      if (said.err != null) refusal = refused(said, before)
      else ended = took(said, offset + length, last)
    }
    counted()
  }

  // What an append's answer settles; true where the session, asked again, has
  // confirmed the upload complete.
  private def took(said: Said, end: Long, last: Boolean): Boolean = {
    var moved = said.offset
    // An answer that says only whether the upload is complete took the whole append.
    if (Transfer.Undeclared == moved && !last && said.complete != null) moved = end
    if (Transfer.Undeclared == moved) {
      if (!(way.signals && last)) throw conflict(ctx, "answered an append without the offset it reached")
      if (java.lang.Boolean.TRUE != said.complete) {
        confirmed()
        return true
      }
      moved = size
    }
    val was = offset
    settle(stated(moved))
    if (java.lang.Boolean.TRUE == said.complete) judge(said.complete)
    // The last append's answer completes an IETF session unless it says
    // Upload-Complete ?0: one that states the whole size and leaves the field
    // out is taken as complete, as the reference does.
    if (last && offset == size) {
      if (!way.signals || java.lang.Boolean.FALSE != said.complete) complete = true else confirmed()
    }
    else if (offset <= was) {
      failures += 1
      attempt += 1
      if (attempts <= failures) {
        throw conflict(ctx, "took no bytes of an append, more often than the attempts option allows")
      }
      return false
    }
    else failures = 0
    counted()
    BinaryFeature.tick(transfer, false)
    false
  }

  // The record is the whole upload's: what it has moved is what was acknowledged.
  private def counted(): Unit = {
    transfer.put("count", java.lang.Long.valueOf(offset))
    transfer.put("total", java.lang.Long.valueOf(size))
    transfer.put("attempt", java.lang.Integer.valueOf(attempt))
  }

  // The size that the caller, the source and the session agree on.
  private def sizeOf(asked: Object, first: Read): Long = {
    val known = Seq(wholeOf(asked), if (0 <= cursor.source.size) java.lang.Long.valueOf(cursor.source.size) else null,
      one.size, first.size).filter(_ != null).map(_.longValue)
    if (known.isEmpty) {
      throw ctx.makeError("binary_source_refused", way.call + " needs the size of what it sends: give a " +
        "source that knows it, or the size option.")
    }
    if (known.exists(_ != known.head)) {
      throw (if (one.resumed) ctx.makeError("binary_resume_invalid", "The source is not the file the " +
          "session holds: their sizes differ.")
        else ctx.makeError("binary_source_refused", "The source's size, the size option and the " +
          "session's size do not agree."))
    }
    known.head
  }

  // A source that can be read from its start must begin with the bytes the
  // session already holds, as far as a digest of them was kept.
  private def verify(offset: Long): Unit = {
    val hash = sha256()
    cursor.prefix = if (hash == null) null else new SessionPrefix(hash)
    if (cursor.prefix != null && one.sha256 != null && one.offset != null && cursor.replayable &&
        one.sha256 != cursor.settled(ctx, one.offset.longValue)) {
      throw ctx.makeError("binary_resume_invalid", "The source is not the file the session holds: " +
        "its first " + one.offset + " bytes differ.")
    }
    val digest = cursor.settled(ctx, offset)
    one.synchronized {
      one.offset = java.lang.Long.valueOf(offset)
      one.sha256 = digest
    }
  }

  // After a refused append: the error it ends with, or the offset is read
  // again and what is left goes on from there. Returns the server's refusal,
  // null for a failure of another kind.
  private def refused(said: Said, before: Boolean): RuntimeException = {
    val err = said.err
    val (code, status) = err match { case e: SdkError => (e.code, e.status); case _ => (null, -1) }
    if ("request_aborted" == code || (signal != null && signal.isDone)) throw err
    // The upload is whole, and what it was for refused it: no append changes that.
    if (400 <= status && java.lang.Boolean.TRUE == said.complete) {
      one.refused = java.lang.Integer.valueOf(status)
      throw err
    }
    if (404 == status || 410 == status) throw gone(ctx, status, before)
    if (!cursor.again(offset)) {
      cursor.failed = true
      if ("binary_source_spent" == code) throw err
      throw spent(ctx)
    }
    failures += 1
    attempt += 1
    if (attempts <= failures) throw err
    pause(status, said.after)
    reread()
    if (400 <= status) err else null
  }

  // The time that a refusal names passes before the session is asked again, by
  // a request that fails at once where the call was given up on.
  private def pause(status: Int, after: String): Unit = {
    val ms = if (Waited.contains(status)) Media.retryAfterMs(if (after == null) "" else after, System.currentTimeMillis())
      else -1L
    if (0 <= ms) try feature.pause(ctx, ms, signal) catch { case _: SdkError => }
  }

  // An offset the server states: whole, within what was sent and the size;
  // one behind what it acknowledged is a rewind, which no later success
  // forgives.
  private def stated(told: Long): Long = {
    if (Transfer.Unfit == told) throw unfit(ctx)
    if (told < 0 || size < told || Math.max(sent, acked) < told) {
      throw conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
    }
    if (told < acked) {
      rewinds += 1
      if (attempts <= rewinds) {
        throw conflict(ctx, "moved its offset back behind bytes it had acknowledged, more " +
          "often than the attempts option allows")
      }
    }
    acked = Math.max(acked, told)
    told
  }

  private def settle(at: Long): Unit = {
    val digest = cursor.settled(ctx, at)
    offset = at
    one.synchronized {
      one.offset = java.lang.Long.valueOf(at)
      one.sha256 = digest
    }
    way.keep(one)
  }

  // The server's word completes an upload at its last byte, and refuses one before it.
  private def judge(said: java.lang.Boolean): Unit = {
    if (java.lang.Boolean.TRUE == said && offset < size) {
      throw conflict(ctx, "marked the upload complete before its last byte")
    }
    complete = offset == size && (!way.signals || java.lang.Boolean.TRUE == said)
  }

  private def reread(): Unit = {
    val again = read()
    settle(stated(again.offset))
    judge(again.complete)
    tail = offset == size || (again.own && tail)
  }

  private def confirmed(): Unit = {
    reread()
    if (!complete) throw conflict(ctx, "did not confirm the upload complete")
  }
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
private[binary] final class SessionPrefix(hash: MessageDigest) {
  private var base: MessageDigest = hash
  private var run: MessageDigest = BinarySessions.copy(hash)
  private var at = 0L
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
    if (offset == at) {
      run = BinarySessions.copy(base)
      runAt = offset
      return true
    }
    if (offset != runAt) {
      if (!cursor.replayable) return false
      val from = if (offset < at) 0L else at
      run = if (0 == from) BinarySessions.sha256() else BinarySessions.copy(base)
      runAt = from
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
// turn, and is spent the moment a slice it fed fails. What a transport still
// reads of a closed slice, after its answer, counts for nothing.
private[binary] final class SessionCursor(val source: BinarySourceBase) {
  val lock = new Object()

  // Each takes every byte once and in order, however often it is read.
  val taps = new ArrayList[BinaryHasher]()
  var prefix: SessionPrefix = null
  @volatile var failed = false
  private var reader: InputStream = null
  private var at = 0L
  private var tapped = 0L
  private var held: Array[Byte] = null
  private var heldAt = 0L

  def replayable: Boolean = source.replayable

  def slice(start: Long, length: Long): BinarySourceBase = new SessionSlice(this, start, length)

  // The bytes of one append, which are kept until those of another are asked for.
  def hold(ctx: Context, start: Long, length: Long): Array[Byte] = {
    if (held != null && start == heldAt && length == held.length) {
      lock.synchronized { if (prefix != null) prefix.feed(start, held, 0, held.length) }
      return held
    }
    held = null
    val bytes = new Array[Byte](Math.toIntExact(length))
    if (0 < length) {
      val in = read(ctx, start, length)
      try in.readNBytes(bytes, 0, bytes.length)
      catch { case err: IOException => throw new UncheckedIOException(err.getMessage, err) }
      finally in.close()
    }
    held = bytes
    heldAt = start
    bytes
  }

  // Whether an append from this offset can be made again.
  def again(offset: Long): Boolean =
    replayable || (held != null && (offset == heldAt || offset == heldAt + held.length))

  // The digest of the bytes before an offset, for as long as one can be kept.
  def settled(ctx: Context, offset: Long): String = lock.synchronized {
    if (prefix != null && !prefix.settle(ctx, this, offset)) prefix = null
    if (prefix == null) null else prefix.digest()
  }

  def feed(from: Long, buf: Array[Byte], off: Int, len: Int): Unit = {
    if (prefix != null) prefix.feed(from, buf, off, len)
    if (from <= tapped && tapped < from + len) {
      val skip = (tapped - from).toInt
      taps.forEach(tap => tap.update(buf, off + skip, len - skip))
      tapped = from + len
    }
  }

  def advance(by: Int): Unit = at += by

  def read(ctx: Context, start: Long, length: Long): InputStream = lock.synchronized {
    val own = replayable
    if (!own) {
      if (reader == null && !failed) {
        reader = source.openAt(ctx, start)
        at = start
      }
      if (failed || start != at) throw BinarySessions.spent(ctx)
    }
    new SliceReader(this, ctx, if (own) source.openAt(ctx, start) else reader, own, start, length)
  }

  // No append reads a source that declares no bytes: what it gives is seen here.
  def checkEmpty(ctx: Context, signal: Future[_]): Unit =
    if (0 == source.size) {
      val plan = new BodyPlan(Seq(source), null)
      try Transfer.readOut(ctx, plan.open(ctx, null), signal)
      finally plan.release()
      if (!replayable) reader = InputStream.nullInputStream()
    }

  // The caller's source is let go: its reader closed, and a stream never read
  // released.
  def release(): Unit = {
    val open = lock.synchronized {
      val was = reader
      reader = null
      failed = true
      was
    }
    try if (open != null) open.close() catch { case _: Exception => }
    try source.release() catch { case _: Exception => }
  }
}

private final class SliceReader(cursor: SessionCursor, ctx: Context, in: InputStream, own: Boolean,
    start: Long, length: Long) extends InputStream {
  private var at = start
  private var left = length
  private var closed = false

  private def held(): Unit = if (closed) throw new IOException("closed")

  override def read(): Int = {
    val one = new Array[Byte](1)
    if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
  }

  override def read(buf: Array[Byte], off: Int, len: Int): Int = {
    if (0 == len) return 0
    val most = cursor.lock.synchronized { held(); Math.min(len.toLong, left).toInt }
    if (0 == most) return -1
    val n = in.read(buf, off, most)
    cursor.lock.synchronized {
      held()
      if (n <= 0) {
        throw ctx.makeError("binary_source_refused", "The source ended " + left +
          " bytes before the size the session was given.")
      }
      cursor.feed(at, buf, off, n)
      at += n
      left -= n
      if (!own) cursor.advance(n)
    }
    n
  }

  override def close(): Unit = {
    val already = cursor.lock.synchronized { val was = closed; closed = true; was }
    if (own && !already) in.close()
  }
}

// One append's share of a source. It has no release of its own, so the end
// of one append's body never lets the caller's stream go.
private final class SessionSlice(cursor: SessionCursor, start: Long, length: Long)
    extends BinarySourceBase(cursor.source.name, cursor.source.mediaType) {

  def kind: String = "bytes"

  def size: Long = length

  def replayable: Boolean = cursor.replayable

  def open(ctx: Context): InputStream = cursor.read(ctx, start, length)

  override def openAt(ctx: Context, offset: Long): InputStream = {
    val from = Math.min(Math.max(0L, offset), length)
    cursor.read(ctx, start + from, length - from)
  }
}
