@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary

import java.io.IOException
import java.io.InputStream
import java.net.URI
import java.security.MessageDigest
import java.util.Base64
import java.util.Collections
import java.util.WeakHashMap
import java.util.concurrent.Future

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.resolveLocation
import KOTLINPACKAGE.utility.serverUrl
import KOTLINPACKAGE.utility.struct.Struct

private val PLUGIN = mapOf("tus" to "session-tus", "ietf" to "session-rufh")

private const val CHUNK = 8388608L

private const val ATTEMPTS = 5L

private const val PROGRESS_INTERVAL = 100L

private const val TOKEN = "session"

// The least a server may hold an append to while more than that is left.
private const val APPEND_FLOOR = 1024L

private const val SAFE = 9007199254740991L

private val DIGEST = Regex("^[A-Za-z0-9+/]{43}=$")

// What the SDK knows of one session, kept for as long as its entity instance
// lives: where the create said it is, and how far it has gone.
internal class SessionState {
  var location: String? = null
  var origin: String? = null
  var size: Long? = null
  var offset: Long? = null
  var sha256: String? = null
  var resumed = false
  var refused: Int? = null
}

private class SessionDef(val dialect: String, val append: String, val offset: String)

private class Read(val offset: Long, val size: Long?, val limit: Long?, val complete: Boolean?)

private fun defOf(def: Map<String, Any?>): SessionDef = SessionDef(
  def["dialect"]?.toString() ?: "", def["append"]?.toString() ?: "",
  (def["offset"] as? String)?.takeIf { it.isNotEmpty() } ?: "load")

private fun wholeOf(n: Any?): Long? = when (n) {
  is Int, is Long, is Short -> (n as Number).toLong().takeIf { it in 0..SAFE }
  is Double, is Float -> {
    val d = (n as Number).toDouble()
    if (d.isFinite() && Math.floor(d) == d && 0 <= d && d <= SAFE) d.toLong() else null
  }
  else -> null
}

private fun scalar(v: Any?): Boolean = v == null || v is String || v is Number || v is Boolean

// A whole option at least 1; anything else takes the default.
private fun atLeastOne(value: Any?, fallback: Long): Long {
  val n = Transfer.numericOption(value, fallback)
  return if (n < 1) fallback else n
}

// SHA-256 where the runtime has it; without it a session keeps no digest.
private fun sha256(): MessageDigest? = try {
  MessageDigest.getInstance("SHA-256")
} catch (e: Exception) {
  null
}

private fun copyOf(hash: MessageDigest): MessageDigest = hash.clone() as MessageDigest

private fun gone(ctx: Context, status: Int): SdkError =
  ctx.makeError("binary_session_expired", "The upload session is gone (HTTP $status): it " +
    "expired or was abandoned; open a new one.").also { it.status = status }

private fun conflict(ctx: Context, why: String): SdkError =
  ctx.makeError("binary_session_conflict", "The session $why.").also { it.status = 409 }

private fun unfit(ctx: Context): SdkError =
  conflict(ctx, "answered an offset or a length that does not fit a safe integer")

private fun spent(ctx: Context?): SdkError {
  val msg = "A stream source is read once: an append that failed after its bytes left cannot " +
    "be sent again. Send a source that can be read again (bytes or a file) to resume."
  return ctx?.makeError("binary_source_spent", msg) ?: SdkError("binary_source_spent", msg, null)
}

private fun statusOf(err: Throwable): Int = (err as? SdkError)?.status ?: -1

private fun codeOf(err: Throwable): String = (err as? SdkError)?.code ?: ""

private fun originOf(uri: URI): String {
  val scheme = uri.scheme.lowercase()
  val port = if (uri.port < 0) (if ("https" == scheme) 443 else 80) else uri.port
  return scheme + "://" + uri.host.lowercase() + ":" + port
}

// The URL is on an origin the entity's operations go to: the client's base, or
// a server that one of them declares.
private fun ownOrigin(ctx: Context, entity: String, url: URI): Boolean {
  val ops = (Struct.getpath(ctx.config, listOf("entity", entity, "op")) as? Map<*, *>)?.values ?: listOf()
  val servers = ops.flatMap { Struct.getprop(it, "points") as? List<*> ?: listOf() }
    .flatMap { Struct.getprop(it, "servers") as? List<*> ?: listOf() }
  return apiOrigin(ctx, url.toString(), mapOf("origins" to servers.map { serverUrl(ctx, it).url }))
}

// The API's own origin, or a host the hosts option names.
private fun reachable(ctx: Context, own: Boolean, url: URI): Boolean {
  if (url.host == null || url.scheme == null) return false
  if (own) return true
  val hosts = Transfer.hosts(ctx)
  val authority = url.host.lowercase() + (if (url.port < 0) "" else ":" + url.port)
  return hosts.contains(url.host.lowercase()) || hosts.contains(authority)
}

private fun cancelled(ctrl: Map<String, Any?>?): Boolean = (ctrl?.get("signal") as? Future<*>)?.isDone == true

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
internal class Prefix(hash: MessageDigest) {
  private var base: MessageDigest = hash
  private var run: MessageDigest = copyOf(hash)
  var at = 0L
  private var runAt = 0L

  fun feed(at: Long, buf: ByteArray, off: Int, len: Int) {
    if (at <= this.runAt && this.runAt < at + len) {
      val skip = (this.runAt - at).toInt()
      this.run.update(buf, off + skip, len - skip)
      this.runAt = at + len
    }
  }

  // The digest moves to a stated offset; false when the bytes up to it
  // cannot be read again.
  fun settle(ctx: Context?, cursor: SourceCursor, offset: Long): Boolean = synchronized(cursor.lock) {
    if (offset != this.runAt) {
      if (!cursor.replayable) return false
      val from = if (offset < this.at) 0L else this.at
      this.run = if (0L == from) sha256() ?: return false else copyOf(this.base)
      this.runAt = from
      cursor.source.openAt(ctx, from).use { input ->
        val buf = ByteArray(65536)
        while (this.runAt < offset) {
          val n = input.read(buf, 0, minOf(buf.size.toLong(), offset - this.runAt).toInt())
          if (n < 0) break
          this.run.update(buf, 0, n)
          this.runAt += n
        }
      }
      if (offset != this.runAt) return false
    }
    this.base = copyOf(this.run)
    this.at = offset
    return true
  }

  fun digest(): String = Base64.getEncoder().encodeToString(copyOf(this.base).digest())
}

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails. A transport may read a
// body after its answer: what a closed slice reader would read is refused
// under the lock.
internal class SourceCursor(val source: BinarySourceBase) {
  val lock = Any()
  var prefix: Prefix? = null
  private var reader: InputStream? = null
  private var at = 0L
  @Volatile var failed = false

  val replayable: Boolean get() = this.source.replayable

  fun slice(start: Long, length: Long): BinarySourceBase = SliceSource(this, start, length)

  fun read(ctx: Context?, start: Long, length: Long): InputStream {
    val own: Boolean
    val inner: InputStream
    synchronized(this.lock) {
      if (this.replayable) {
        own = true
        inner = this.source.openAt(ctx, start)
      } else {
        own = false
        if (this.reader == null && !this.failed) {
          this.reader = this.source.openAt(ctx, start)
          this.at = start
        }
        if (this.failed || start != this.at) throw spent(ctx)
        inner = this.reader!!
      }
    }
    return SliceReader(this, ctx, inner, own, start, length)
  }

  fun advance(by: Long) {
    this.at += by
  }

  // No append reads a source that declares no bytes: what it gives is seen here.
  fun checkEmpty(ctx: Context, signal: Future<*>?) {
    if (0L != this.source.size) return
    val plan = BodyPlan(listOf(this.source), null)
    try {
      Transfer.readOut(ctx, plan.open(ctx), signal)
    } finally {
      plan.release()
    }
    if (!this.replayable) this.reader = InputStream.nullInputStream()
  }

  // The caller's source is let go: its reader closed, and a stream never read
  // released.
  fun release() {
    val reader: InputStream?
    synchronized(this.lock) {
      reader = this.reader
      this.reader = null
      this.failed = true
    }
    try {
      reader?.close()
    } catch (e: Exception) {
      // Released as far as it can be.
    }
    try {
      this.source.release()
    } catch (e: Exception) {
      // Released as far as it can be.
    }
  }
}

private class SliceReader(
  private val cursor: SourceCursor,
  private val ctx: Context?,
  private val inner: InputStream,
  private val own: Boolean,
  private var at: Long,
  private var left: Long,
) : InputStream() {
  private var closed = false

  override fun read(): Int {
    val one = ByteArray(1)
    val n = read(one, 0, 1)
    return if (n < 0) -1 else one[0].toInt() and 0xff
  }

  override fun read(buf: ByteArray, off: Int, len: Int): Int {
    if (0 == len) return 0
    synchronized(this.cursor.lock) {
      if (this.closed) throw IOException("closed")
      if (0L == this.left) return -1
    }
    val n = this.inner.read(buf, off, minOf(len.toLong(), this.left).toInt())
    synchronized(this.cursor.lock) {
      if (this.closed) throw IOException("closed")
      if (0 < n) {
        this.cursor.prefix?.feed(this.at, buf, off, n)
        this.at += n
        this.left -= n
        if (!this.own) this.cursor.advance(n.toLong())
        return n
      }
    }
    if (0 < this.left) {
      val msg = "The source ended ${this.left} bytes before the size the session was given."
      throw this.ctx?.makeError("binary_source_refused", msg) ?: SdkError("binary_source_refused", msg, null)
    }
    return -1
  }

  override fun close() {
    val already = synchronized(this.cursor.lock) {
      val was = this.closed
      this.closed = true
      was
    }
    if (this.own && !already) this.inner.close()
  }
}

// One append's share of a source. It has no release of its own, so a
// request that ends never lets the caller's stream go between appends.
private class SliceSource(private val cursor: SourceCursor, private val start: Long,
  private val length: Long) : BinarySourceBase("bytes", null, cursor.source.type) {

  override val size: Long get() = this.length

  override val replayable: Boolean get() = this.cursor.replayable

  override fun openAt(ctx: Context?, offset: Long): InputStream {
    val from = offset.coerceIn(0L, this.length)
    return this.cursor.read(ctx, this.start + from, this.length - from)
  }
}

/**
 * An upload session's driver: send() is a loop over the entity's own
 * operations, reading the offset and appending from it in chunks, each one
 * run of the pipeline; the dialect's plugin says what goes on the wire.
 */
internal class BinarySessions(
  private val options: () -> Map<String, Any?>,
  private val dialect: (String) -> BinaryFeature.Dialect?,
  private val denied: (Context) -> SdkError,
  private val transfer: (BinaryFeature.Dialect, String, Map<String, String>) -> MutableMap<String, Any?>,
) {
  private val states: MutableMap<Any, SessionState> = Collections.synchronizedMap(WeakHashMap())

  fun state(entity: Any): SessionState = synchronized(this.states) {
    this.states.getOrPut(entity) { SessionState() }
  }

  // A create of a session entity says where the session is.
  fun done(ctx: Context) {
    val entity = ctx.entity as? BinaryDelegate.SessionEntity ?: return
    val result = ctx.result ?: return
    val url = ctx.spec?.url ?: return
    if ("create" != ctx.op.name || !result.ok) return
    val state = state(entity)
    try {
      val from = URI(url)
      if (from.scheme == null || from.host == null) return
      state.origin = originOf(from)
      val location = KOTLINPACKAGE.core.Response.headerValue(result.headers, "location").trim()
      if (location.isNotEmpty()) {
        val at = resolveLocation(from, location)
        state.location = at.toString()
        // The session keeps this URL, so its mask outlives the call that met it.
        if (originOf(at) != state.origin) capability(ctx, mapOf("url" to state.location))
      }
    } catch (e: Exception) {
      // A Location that is not a URL names no session.
    }
  }

  fun token(entity: SdkEntity, ctx: Context, given: Map<String, Any?>): Map<String, Any?> {
    val def = defOf(given)
    val state = state(entity)
    val record = entity.data() as? Map<String, Any?> ?: mapOf()
    val match = linkedMapOf<String, Any?>()
    record["id"]?.let { match["id"] = it }
    (entity.match() as? Map<String, Any?>)?.let { match.putAll(it) }
    // resume() takes no list and no map in a token's match.
    match.values.removeAll { !scalar(it) }
    val token = linkedMapOf<String, Any?>("binary\$" to TOKEN, "entity" to entity.name,
      "dialect" to def.dialect, "match" to match, "offset" to (state.offset ?: 0L))
    (state.size ?: wholeOf(record["size"]))?.let { token["size"] = it }
    state.location?.let { token["url"] = it }
    if (state.sha256 != null && state.offset != null) token["sha256"] = state.sha256
    state.refused?.let { token["refused"] = it }
    capability(ctx, token)
    return token
  }

  fun resume(entity: SdkEntity, ctx: Context, given: Map<String, Any?>, token: Any?): SdkEntity {
    val def = defOf(given)
    val invalid = { why: String -> ctx.makeError("binary_resume_invalid", "The resume token $why.") }
    val tok = token as? Map<String, Any?>
    if (tok == null || TOKEN != tok["binary\$"]) throw invalid("is not an upload session's")
    if (entity.name != tok["entity"] || def.dialect != tok["dialect"]) {
      throw invalid("is for another entity or dialect")
    }
    val match = tok["match"] as? Map<String, Any?>
    if (match == null || !match.values.all { scalar(it) }) throw invalid("names no record")
    val offset = wholeOf(tok["offset"])
    val size = tok["size"]?.let { wholeOf(it) ?: throw invalid("holds no whole offset and size") }
    if (offset == null) throw invalid("holds no whole offset and size")
    if (size != null && size < offset) throw invalid("holds an offset past its size")
    val digest = tok["sha256"]?.let {
      if (it !is String || !DIGEST.matches(it)) throw invalid("holds a digest that is not a SHA-256 value")
      it
    }
    if (tok["refused"] != null) throw invalid("is of an upload that was refused: open a new one")
    var url: URI? = null
    tok["url"]?.let { text ->
      url = try {
        URI(text.toString())
      } catch (e: Exception) {
        null
      }
      val u = url
      val scheme = u?.scheme?.lowercase()
      if (u == null || ("http" != scheme && "https" != scheme) || u.host == null) {
        throw invalid("holds a session URL that is not http or https")
      }
      if (u.rawUserInfo != null) throw invalid("holds a session URL with credentials in it")
      if (!reachable(ctx, ownOrigin(ctx, entity.name, u), u)) {
        throw invalid("holds a session URL on an origin this client does not reach")
      }
    }
    capability(ctx, tok)

    val next = entity.make() as SdkEntity
    next.match(LinkedHashMap(match))
    next.data(LinkedHashMap(match))
    val state = state(next)
    state.offset = offset
    state.size = size
    state.sha256 = digest
    state.location = url?.toString()
    state.origin = url?.let { originOf(it) }
    state.resumed = true
    return next
  }

  fun send(entity: SdkEntity, ctx: Context, given: Map<String, Any?>, source: Any?,
    opts: Map<String, Any?>?, ctrl: Map<String, Any?>?) {
    val def = defOf(given)
    val name = PLUGIN[def.dialect]
    val dialect = name?.let { this.dialect(it) }
      ?: throw ctx.makeError("binary_feature_inactive", "send() needs the binary feature's " +
        (name ?: "session") + " plugin, which this SDK does not have active.")
    if (false == this.options()["write"]) throw this.denied(ctx)

    val state = state(entity)
    state.location?.let { location ->
      val u = try {
        URI(location)
      } catch (e: Exception) {
        null
      }
      if (u == null || u.host == null || u.scheme == null || !reachable(ctx, originOf(u) == state.origin, u)) {
        throw ctx.makeError("binary_redirect_refused", "The upload session is on another " +
          "origin, which no append reaches unless the binary feature's hosts option names it.")
      }
    }

    val src = when (source) {
      is BinarySourceBase -> source
      is ByteArray, is String, is java.nio.ByteBuffer -> ctx.client?.binary?.bytes(source)
      else -> null
    } ?: throw ctx.makeError("binary_source_refused", "send() takes bytes, a string or a " +
      "source built by client.binary.")
    val cursor = SourceCursor(src)
    try {
      loop(entity, ctx, def, dialect, state, cursor, opts, ctrl)
    } finally {
      cursor.release()
    }
  }

  private fun loop(entity: SdkEntity, ctx: Context, def: SessionDef, dialect: BinaryFeature.Dialect,
    state: SessionState, cursor: SourceCursor, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?) {
    if (state.refused != null) {
      throw conflict(ctx, "ended with HTTP ${state.refused} and takes no more bytes: open a new one")
    }
    val options = this.options()["session"] as? Map<String, Any?> ?: mapOf()
    val attempts = atLeastOne(options["attempts"], ATTEMPTS)
    var chunk = atLeastOne(opts?.get("chunk"), atLeastOne(options["chunk"], CHUNK))

    val progress = ctrl?.get("progress") as? (Map<String, Any?>) -> Unit
    var last = 0L
    var attempt = 1
    // A report to the caller never changes the upload it reports on.
    val report = { offset: Long, size: Long, final: Boolean ->
      val now = System.currentTimeMillis()
      if (progress != null && (final || PROGRESS_INTERVAL <= now - last)) {
        last = now
        try {
          progress(linkedMapOf("slot" to "", "direction" to "write", "count" to offset,
            "total" to size, "attempt" to attempt, "restarted" to (1 < attempt)))
        } catch (err: Exception) {
          // Ignored.
        }
      }
    }

    val first = offsetRead(entity, ctx, def, dialect, ctrl)
    val known = listOfNotNull(wholeOf(opts?.get("size")), cursor.source.size.takeIf { 0 <= it },
      state.size, first.size)
    if (known.isEmpty()) {
      throw ctx.makeError("binary_source_refused", "send() needs the size of what it sends: " +
        "give a source that knows it, or the size option.")
    }
    val size = known[0]
    if (known.any { it != size }) {
      throw if (state.resumed) ctx.makeError("binary_resume_invalid", "The source is not the " +
        "file the session holds: their sizes differ.")
      else ctx.makeError("binary_source_refused", "The source's size, the size option and the " +
        "session's size do not agree.")
    }
    if (size < first.offset) throw conflict(ctx, "answered an offset past the size of the upload")
    first.limit?.let { limit ->
      if (limit < APPEND_FLOOR && limit < size - first.offset) {
        throw conflict(ctx, "limits an append to $limit bytes, below the least this SDK sends " +
          "($APPEND_FLOOR)")
      }
      chunk = minOf(chunk, limit)
    }
    state.size = size

    verify(ctx, state, cursor, first.offset)
    cursor.checkEmpty(ctx, ctrl?.get("signal") as? Future<*>)

    var offset = first.offset
    var acked = offset
    var sent = offset
    var failures = 0L
    var rewinds = 0L
    var complete = false

    // An offset the server states: whole, within what was sent and the size;
    // one behind what it acknowledged is a rewind, which no later success
    // forgives.
    val stated = { told: Long ->
      if (Transfer.UNFIT == told) throw unfit(ctx)
      if (told < 0 || size < told || maxOf(sent, acked) < told) {
        throw conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
      }
      if (told < acked) {
        rewinds++
        if (attempts <= rewinds) {
          throw conflict(ctx, "moved its offset back behind bytes it had acknowledged, more " +
            "often than the attempts option allows")
        }
      }
      acked = maxOf(acked, told)
      told
    }
    // The server's word completes an upload at its last byte, and refuses one before it.
    val judge = { said: Boolean? ->
      if (true == said && offset < size) {
        throw conflict(ctx, "marked the upload complete before its last byte")
      }
      complete = offset == size && (!dialect.signals || true == said)
    }
    val settle = { at: Long ->
      offset = at
      state.offset = at
      val prefix = cursor.prefix
      state.sha256 = if (prefix != null && prefix.settle(ctx, cursor, at)) prefix.digest() else null
      if (state.sha256 == null) cursor.prefix = null
    }
    val reread = {
      val read = offsetRead(entity, ctx, def, dialect, ctrl)
      settle(stated(read.offset))
      judge(read.complete)
    }
    judge(first.complete)

    while (!complete) {
      val length = minOf(chunk, size - offset)
      val end = offset + length
      val final = end == size
      sent = maxOf(sent, end)
      val transfer = this.transfer(dialect, "append", dialect.appendHeaders(offset, length, final))
      try {
        append(entity, def, transfer, cursor, offset, length, ctrl)
      } catch (err: RuntimeException) {
        if ("request_aborted" == codeOf(err) || cancelled(ctrl)) throw err
        val status = statusOf(err)
        // The upload is whole, and what it was for refused it: no append changes that.
        if (400 <= status && dialect.signals && true == dialect.completeOf(answerOf(transfer))) {
          state.refused = status
          throw err
        }
        if (404 == status || 410 == status) throw gone(ctx, status)
        if (!cursor.replayable) {
          cursor.failed = true
          if ("binary_source_spent" == codeOf(err)) throw err
          throw spent(ctx)
        }
        failures++
        attempt++
        if (attempts <= failures) throw err
        reread()
        continue
      }

      val answer = answerOf(transfer)
      var moved = dialect.offsetOf(answer)
      val confirms = if (dialect.signals) dialect.completeOf(answer) else null
      // An answer that says only whether the upload is complete took the whole append.
      if (moved < 0 && Transfer.UNFIT != moved && !final && null != confirms) moved = end
      if (moved < 0 && Transfer.UNFIT != moved) {
        if (!(dialect.signals && final)) {
          throw conflict(ctx, "answered an append without the offset it reached")
        }
        if (true != confirms) {
          reread()
          if (!complete) throw conflict(ctx, "did not confirm the upload complete")
          break
        }
        moved = size
      }
      val was = offset
      settle(stated(moved))
      if (true == confirms) judge(true)
      if (final && offset == size) {
        if (lastConfirms(dialect, confirms)) {
          complete = true
        } else {
          reread()
          if (!complete) throw conflict(ctx, "did not confirm the upload complete")
        }
      } else if (offset <= was) {
        failures++
        attempt++
        if (attempts <= failures) {
          throw conflict(ctx, "took no bytes of an append, more often than the attempts option " +
            "allows")
        }
        continue
      } else {
        failures = 0
      }
      report(offset, size, false)
    }

    report(offset, size, true)
  }

  // The last append's answer completes the upload unless it says
  // Upload-Complete: ?0; one that states the whole size without the field
  // counts as complete.
  private fun lastConfirms(dialect: BinaryFeature.Dialect, confirms: Boolean?): Boolean =
    !dialect.signals || false != confirms

  // A source that can be read from its start must begin with the bytes the
  // session already holds, as far as a digest of them was kept.
  private fun verify(ctx: Context, state: SessionState, cursor: SourceCursor, offset: Long) {
    val hash = sha256() ?: return
    val prefix = Prefix(hash)
    cursor.prefix = prefix
    val held = state.offset
    if (state.sha256 != null && held != null && cursor.replayable) {
      if (!prefix.settle(ctx, cursor, held) || state.sha256 != prefix.digest()) {
        throw ctx.makeError("binary_resume_invalid", "The source is not the file the session " +
          "holds: its first $held bytes differ.")
      }
    }
    state.offset = offset
    state.sha256 = if (prefix.settle(ctx, cursor, offset)) prefix.digest() else null
    if (state.sha256 == null) cursor.prefix = null
  }

  private fun capability(ctx: Context, token: Map<String, Any?>) {
    val utility = ctx.utility ?: return
    (token["url"] as? String)?.let { url ->
      Transfer.capabilityForms(ctx, URI(url)).forEach { utility.cleanAdd(ctx, it) }
    }
    for (value in (token["match"] as? Map<String, Any?>)?.values ?: listOf()) {
      if (value is String && value.isNotEmpty()) utility.cleanAdd(ctx, value)
    }
  }

  // The caller's control for one run, without its progress: send() reports
  // its own.
  private fun control(ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>):
    MutableMap<String, Any?> = LinkedHashMap<String, Any?>(ctrl ?: mapOf()).also {
      it.remove("progress")
      it["transfer"] = transfer
    }

  private fun run(entity: SdkEntity, op: String, arg: MutableMap<String, Any?>,
    ctrl: MutableMap<String, Any?>) {
    when (op) {
      "load" -> entity.load(arg, ctrl)
      "create" -> entity.create(arg, ctrl)
      "update" -> entity.update(arg, ctrl)
      else -> entity.patch(arg, ctrl)
    }
  }

  private fun answerOf(transfer: Map<String, Any?>): Map<String, String> =
    ((transfer["session"] as Map<String, Any?>)["answer"] as? Map<String, String>) ?: mapOf()

  private fun offsetRead(entity: SdkEntity, ctx: Context, def: SessionDef,
    dialect: BinaryFeature.Dialect, ctrl: Map<String, Any?>?): Read {
    val transfer = this.transfer(dialect, "offset", dialect.offsetHeaders())
    try {
      run(entity, def.offset, linkedMapOf(), control(ctrl, transfer))
    } catch (err: RuntimeException) {
      val status = statusOf(err)
      throw if (404 == status || 410 == status) gone(ctx, status) else err
    }
    val answer = answerOf(transfer)
    val record = entity.data() as? Map<String, Any?> ?: mapOf()
    val told = dialect.offsetOf(answer)
    val stated = dialect.sizeOf(answer)
    if (Transfer.UNFIT == told || Transfer.UNFIT == stated) throw unfit(ctx)
    val offset = if (0 <= told) told else wholeOf(record["offset"]) ?: 0L
    val size = if (0 <= stated) stated else wholeOf(record["size"])
    return Read(offset, size, dialect.limitOf(answer), dialect.completeOf(answer))
  }

  private fun append(entity: SdkEntity, def: SessionDef, transfer: MutableMap<String, Any?>,
    cursor: SourceCursor, offset: Long, length: Long, ctrl: Map<String, Any?>?) {
    transfer["total"] = length
    run(entity, def.append, linkedMapOf("\$body" to cursor.slice(offset, length)),
      control(ctrl, transfer))
  }
}

// The record a session transfer's answer leaves for the driver.
internal fun sessionAnswer(transfer: MutableMap<String, Any?>?, headers: Map<String, Any?>?) {
  val session = transfer?.get("session") as? MutableMap<String, Any?> ?: return
  val out = linkedMapOf<String, String>()
  for ((key, value) in headers ?: mapOf()) out[key.lowercase()] = value.toString()
  session["answer"] = out
}
