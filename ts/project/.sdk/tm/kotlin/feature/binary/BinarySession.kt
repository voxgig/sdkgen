@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary

import java.io.IOException
import java.io.InputStream
import java.io.UncheckedIOException
import java.net.URI
import java.security.MessageDigest
import java.util.Base64
import java.util.Collections
import java.util.WeakHashMap
import java.util.concurrent.Future

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Sources
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.dropHeaders
import KOTLINPACKAGE.utility.nameMap
import KOTLINPACKAGE.utility.resolveLocation
import KOTLINPACKAGE.utility.serverUrl
import KOTLINPACKAGE.utility.struct.Struct

private val PLUGIN = mapOf("tus" to "session-tus", "ietf" to "session-rufh",
  "graph" to "session-graph", "google" to "session-google")

private const val CHUNK = 8388608L

// The least a server may hold an append to while more than that is left.
private const val APPEND_FLOOR = 1024L

private const val SAFE = 9007199254740991L

// The codes of what the SDK itself refuses, which no second try mends.
private val REFUSAL = Regex("^(?:binary|cost|fetch|hmac|spec|url)_.*")

// What the path of a value holds before a name, where the value is a header's.
internal const val HEADER = "header:"

// The refusals that say how long to wait before another request.
private val WAITED = listOf(429, 503)

/**
 * What the SDK knows of one session, kept for as long as its entity instance
 * lives: where the create said it is, and how far it has gone.
 */
internal class SessionState {
  var location: String? = null
  var origin: String? = null
  var size: Long? = null
  var offset: Long? = null
  var sha256: String? = null
  var resumed = false
  var refused: Int? = null

  // Of an upload in parts: its record's key, the arguments that found the record, and
  // what of the body that opened it another operation requires as well.
  var of: String? = null
  var given: Map<String, Any?>? = null
  var sent: Map<String, Any?>? = null

  // The size of each part but the last, and what the completion lists of each.
  var part: Long? = null
  var parts: MutableList<Any?>? = null

  // Whether the upload is complete, and the record of another entity that send()
  // resolved to. The entity itself is none: a weak map's value must not hold its key.
  var answered = false
  var answer: SdkEntity? = null
}

private fun scalar(v: Any?): Boolean = v == null || v is String || v is Number || v is Boolean

private fun asMap(v: Any?): Map<String, Any?> = v as? Map<String, Any?> ?: mapOf()

// SHA-256 where the runtime has it; without it a session keeps no digest.
private fun sha256(): MessageDigest? = try {
  MessageDigest.getInstance("SHA-256")
} catch (e: Exception) {
  null
}

private fun copyOf(hash: MessageDigest): MessageDigest = hash.clone() as MessageDigest

private fun spent(ctx: Context?): SdkError {
  val msg = "A stream source is read once: an append that failed after its bytes left cannot " +
    "be sent again. Send a source that can be read again (bytes or a file) to resume."
  return ctx?.makeError("binary_source_spent", msg) ?: SdkError("binary_source_spent", msg, null)
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
internal class Prefix(hash: MessageDigest) {
  private var base: MessageDigest = hash
  private var run: MessageDigest = copyOf(hash)
  private var at = 0L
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
  fun settle(ctx: Context?, cursor: SourceCursor, offset: Long): Boolean {
    if (offset == this.at) {
      this.run = copyOf(this.base)
      this.runAt = offset
      return true
    }
    if (offset != this.runAt) {
      if (!cursor.replayable) return false
      val from = if (offset < this.at) 0L else this.at
      this.run = if (0L == from) sha256() ?: return false else copyOf(this.base)
      this.runAt = from
      try {
        cursor.source.openAt(ctx, from).use { input ->
          val buf = ByteArray(65536)
          while (this.runAt < offset) {
            val n = input.read(buf, 0, minOf(buf.size.toLong(), offset - this.runAt).toInt())
            if (n < 0) break
            this.run.update(buf, 0, n)
            this.runAt += n
          }
        }
      } catch (err: IOException) {
        return false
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
// turn, and is spent the moment a slice it fed fails. What a transport still
// reads of a closed slice, after its answer, counts for nothing.
internal class SourceCursor(val source: BinarySourceBase) {
  val lock = Any()

  // Each takes every byte once and in order, however often it is read.
  val taps = mutableListOf<BinaryFeature.Hasher>()
  var prefix: Prefix? = null
  @Volatile var failed = false
  private var reader: InputStream? = null
  private var at = 0L
  private var tapped = 0L
  private var held: ByteArray? = null
  private var heldAt = 0L

  val replayable: Boolean get() = this.source.replayable

  fun slice(start: Long, length: Long): BinarySourceBase = SliceSource(this, start, length)

  /** The bytes of one append, which are kept until those of another are asked for. */
  fun hold(ctx: Context?, start: Long, length: Long): ByteArray {
    val kept = this.held
    if (kept != null && start == this.heldAt && length == kept.size.toLong()) {
      synchronized(this.lock) { this.prefix?.feed(start, kept, 0, kept.size) }
      return kept
    }
    this.held = null
    val bytes = ByteArray(Math.toIntExact(length))
    if (0 < length) {
      try {
        read(ctx, start, length).use { it.readNBytes(bytes, 0, bytes.size) }
      } catch (err: IOException) {
        throw UncheckedIOException(err.message, err)
      }
    }
    this.held = bytes
    this.heldAt = start
    return bytes
  }

  /** Whether an append from this offset can be made again. */
  fun again(at: Long): Boolean = this.replayable ||
    true == this.held?.let { at == this.heldAt || at == this.heldAt + it.size }

  /** The digest of the bytes before an offset, for as long as one can be kept. */
  fun settled(ctx: Context?, at: Long): String? = synchronized(this.lock) {
    if (false == this.prefix?.settle(ctx, this, at)) this.prefix = null
    this.prefix?.digest()
  }

  fun feed(at: Long, buf: ByteArray, off: Int, len: Int) {
    this.prefix?.feed(at, buf, off, len)
    if (at <= this.tapped && this.tapped < at + len) {
      val skip = (this.tapped - at).toInt()
      this.taps.forEach { it.update(buf, off + skip, len - skip) }
      this.tapped = at + len
    }
  }

  fun read(ctx: Context?, start: Long, length: Long): InputStream = synchronized(this.lock) {
    val own = this.replayable
    if (!own) {
      if (this.reader == null && !this.failed) {
        this.reader = this.source.openAt(ctx, start)
        this.at = start
      }
      if (this.failed || start != this.at) throw spent(ctx)
    }
    SliceReader(this, ctx, if (own) this.source.openAt(ctx, start) else this.reader!!, own, start, length)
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
    val reader = synchronized(this.lock) {
      val held = this.reader
      this.reader = null
      this.failed = true
      held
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
        this.cursor.feed(this.at, buf, off, n)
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
  private val length: Long) : BinarySourceBase("bytes", cursor.source.name, cursor.source.type) {

  override val size: Long get() = this.length

  override val replayable: Boolean get() = this.cursor.replayable

  override fun openAt(ctx: Context?, offset: Long): InputStream {
    val from = offset.coerceIn(0L, this.length)
    return this.cursor.read(ctx, this.start + from, this.length - from)
  }
}

/**
 * An upload session's driver: send() is a loop that reads the offset and
 * appends from it in chunks, whichever way the session is reached. An entity's
 * own operations reach one, each request one run of the pipeline; the dialect's
 * plugin, read from the feature's plugin table, says what goes on the wire.
 */
internal class BinarySessions(private val feature: BinaryFeature) {

  /**
   * Where a session says it is. An offset is `own` where the SDK counted it,
   * which says nothing of a lost answer.
   */
  class Read(val offset: Long, val size: Long?, val limit: Long?, val complete: Boolean?,
    val own: Boolean)

  /**
   * What an append's answer says of the session: its offset, as a dialect reads
   * it; its refusal as `err`, and as `after` the time that the refusal asks to
   * wait.
   */
  class Said(val offset: Long, val complete: Boolean?, val err: RuntimeException?, val after: String?)

  /** How the loop reaches a session. */
  interface Way {
    val ctx: Context

    /** The call that the loop runs for, as its messages name it. */
    val call: String

    /** Whether the dialect says when an upload is complete. */
    val signals: Boolean

    /** Each append but the last is a multiple of this, and none is over `most`. */
    val grain: Long get() = 1L

    val most: Long get() = Long.MAX_VALUE

    /** False where the dialect has no empty append. */
    val empty: Boolean get() = true

    /** The size of each append but the last, or null where the way has no say in it. */
    fun cut(size: Long, chunk: Long): Long? = null

    fun offset(): Read

    fun append(cursor: SourceCursor, offset: Long, length: Long, last: Boolean): Said

    /** Told of each offset that the loop goes on from. */
    fun keep(state: SessionState) {}
  }

  private val states: MutableMap<Any, SessionState> = Collections.synchronizedMap(WeakHashMap())

  private fun state(entity: Any): SessionState = synchronized(this.states) {
    this.states.getOrPut(entity) { SessionState() }
  }

  private fun keep(entity: Any, state: SessionState): SessionState {
    this.states[entity] = state
    return state
  }

  // An upload in parts counts for itself, and its plugin says of which record.
  private fun stateOf(entity: SdkEntity, ctx: Context, def: Map<String, Any?>, what: String):
    SessionState {
    val state = state(entity)
    return if (PARTS != def["dialect"]) state
    else keep(entity, spoken<BinaryFeature.Parts>(ctx, def, what).counted(entity, ctx, state))
  }

  // A call that is one of a loop's says what it was answered, and a create of a
  // session entity where the session is.
  fun done(ctx: Context) {
    ctx.ctrl.heard?.let {
      it.sent = ctx.out["fetchdef"] != null
      it.status = ctx.result?.status ?: -1
      it.record = ctx.result?.resdata
      it.headers = lowered(ctx.response?.headers)
    }
    val entity = ctx.entity as? BinaryDelegate.SessionEntity ?: return
    val result = ctx.result ?: return
    val url = ctx.spec?.url ?: return
    if (!result.ok) return
    if (PARTS == Struct.getpath(ctx.config, listOf("entity", entity.name, "session", "dialect"))) {
      (this.feature.plugin(PARTS_PLUGIN) as? BinaryFeature.Parts)?.let {
        keep(entity, it.found(ctx, state(entity)))
      }
      return
    }
    if ("create" != ctx.op.name) return
    val state = state(entity)
    try {
      val from = URI(url)
      state.origin = Transfer.origin(from)
      val location = Response.headerValue(result.headers, "location")
      if (location.isNotEmpty()) {
        val at = resolveLocation(from, location)
        state.location = at.toString()
        // The session keeps this URL, so its mask outlives the call that met it.
        if (Transfer.origin(at) != state.origin) capability(ctx, mapOf("url" to state.location))
      }
    } catch (e: Exception) {
      // A Location that is not a URL names no session.
    }
  }

  fun token(entity: SdkEntity, ctx: Context, def: Map<String, Any?>): Map<String, Any?> {
    val state = stateOf(entity, ctx, def, "token()")
    if (PARTS == def["dialect"]) {
      val kept = spoken<BinaryFeature.Parts>(ctx, def, "token()").token(entity, ctx, state)
      registerKey(ctx, kept.key)
      return linkedMapOf<String, Any?>("binary\$" to TOKEN, "entity" to entity.name,
        "dialect" to PARTS).also { it.putAll(kept.token) }
    }
    val record = asMap(entity.data())
    val match = linkedMapOf<String, Any?>()
    record["id"]?.let { match["id"] = it }
    match.putAll(asMap(entity.match()))
    // resume() takes no list and no map in a token's match.
    match.values.removeAll { !scalar(it) }
    val token = linkedMapOf<String, Any?>("binary\$" to TOKEN, "entity" to entity.name,
      "dialect" to def["dialect"], "match" to match)
    synchronized(state) {
      token["offset"] = state.offset ?: 0L
      (state.size ?: wholeOf(record["size"]))?.let { token["size"] = it }
      state.location?.let { token["url"] = it }
      if (state.sha256 != null && state.offset != null) token["sha256"] = state.sha256
    }
    state.refused?.let { token["refused"] = it }
    capability(ctx, token)
    return token
  }

  fun resume(entity: SdkEntity, ctx: Context, def: Map<String, Any?>, given: Any?): SdkEntity {
    val invalid = { why: String ->
      ctx.makeError("binary_resume_invalid", "The resume token $why.")
    }
    val token = given as? Map<String, Any?>
    if (token == null || TOKEN != token["binary\$"]) throw invalid("is not an upload session's")
    if (token.containsKey("slot")) {
      throw invalid("is a binary slot's: give it to the slot's put() as its resume option")
    }
    if (entity.name != token["entity"] || def["dialect"] != token["dialect"]) {
      throw invalid("is for another entity or dialect")
    }
    val match = token["match"] as? Map<String, Any?>
    if (match == null || !match.values.all { scalar(it) }) throw invalid("names no record")
    val offset = wholeOf(token["offset"])
    val size = wholeOf(token["size"])
    if (offset == null || (token["size"] != null && size == null)) {
      throw invalid("holds no whole offset and size")
    }
    if (size != null && size < offset) throw invalid("holds an offset past its size")
    val digest = token["sha256"]
    if (digest != null && !(digest is String && DIGEST.matches(digest))) {
      throw invalid("holds a digest that is not a SHA-256 value")
    }
    if (token["refused"] != null) throw invalid("is of an upload that was refused: open a new one")
    if (PARTS == def["dialect"]) {
      val found = spoken<BinaryFeature.Parts>(ctx, def, "resume()").resume(entity, ctx, token, invalid)
      registerKey(ctx, found.key)
      keep(found.next, found.state)
      return found.next
    }
    val url = token["url"]?.let { text ->
      val at = try {
        (text as? String)?.let { URI(it) }
      } catch (e: Exception) {
        null
      }
      if (at == null || at.scheme?.lowercase() !in listOf("http", "https") || at.host == null) {
        throw invalid("holds a session URL that is not http or https")
      }
      if (at.rawUserInfo != null) throw invalid("holds a session URL with credentials in it")
      if (!reachable(ctx, ownOrigin(ctx, entity.name, text as String), at)) {
        throw invalid("holds a session URL on an origin this client does not reach")
      }
      at
    }
    capability(ctx, token)

    val next = entity.make() as SdkEntity
    next.match(LinkedHashMap(match))
    next.data(LinkedHashMap(match))
    val state = state(next)
    state.offset = offset
    state.size = size
    state.sha256 = digest as String?
    state.location = url?.toString()
    state.origin = url?.let { Transfer.origin(it) }
    state.resumed = true
    return next
  }

  fun send(entity: SdkEntity, ctx: Context, def: Map<String, Any?>, source: Any?,
    opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): SdkEntity {
    val dialect: BinaryFeature.Plugin = if (PARTS == def["dialect"])
      spoken<BinaryFeature.Parts>(ctx, def, "send()") else spoken<BinaryFeature.Dialect>(ctx, def, "send()")
    if (false == this.feature.options()["write"]) throw this.feature.denied(ctx, "write")

    val state = stateOf(entity, ctx, def, "send()")
    origins(ctx, state)

    val src = Sources.asSource(source) ?: throw ctx.makeError("binary_source_refused",
      "send() takes bytes, a String or a source built by client.binary.")
    if (state.answered) {
      SourceCursor(src).release()
      return state.answer ?: entity
    }
    val transfer = this.feature.transfer("", "write", null, ctrl)
    val way = if (dialect is BinaryFeature.Parts)
      dialect.way(BinaryFeature.Sending(this.feature, entity, ctx, state, src, transfer, ctrl))
    else EntityWay(this.feature, entity, ctx, def, dialect as BinaryFeature.Dialect, ctrl)
    drive(way, state, src, transfer, opts, ctrl)
    (transfer["tick"] as BodyPlan.Tick)(true)
    return state.answer ?: entity
  }

  private inline fun <reified P : BinaryFeature.Plugin> spoken(ctx: Context, def: Map<String, Any?>,
    what: String): P {
    val name = if (PARTS == def["dialect"]) PARTS_PLUGIN else plugin(def["dialect"])
    return name?.let { this.feature.plugin(it) } as? P
      ?: throw ctx.makeError("binary_feature_inactive", "$what needs the binary feature's " +
        (name ?: "session") + " plugin, which this SDK does not have active.")
  }

  /** Sends a source to a session, however it is reached, and lets the source go. */
  fun drive(way: Way, state: SessionState, source: BinarySourceBase,
    transfer: MutableMap<String, Any?>, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?) {
    val cursor = SourceCursor(source)
    try {
      Loop(way, state, cursor, transfer, ctrl).send(opts)
    } finally {
      cursor.release()
    }
  }

  // One send(): the offset it holds, the furthest it sent, the furthest the
  // server acknowledged, and the failures and rewinds counted.
  private inner class Loop(
    private val way: Way,
    private val state: SessionState,
    private val cursor: SourceCursor,
    // The whole upload's: what it has moved is what was acknowledged.
    private val transfer: MutableMap<String, Any?>,
    ctrl: Map<String, Any?>?,
  ) {
    private val ctx = way.ctx
    private val signal = ctrl?.get("signal") as? Future<*>
    private var attempts = ATTEMPTS
    private var size = 0L
    private var offset = 0L
    private var acked = 0L
    private var sent = 0L
    private var attempt = 1
    private var failures = 0L
    private var rewinds = 0L
    private var complete = false

    // Whether the session may hold the file's last bytes: they were sent to it.
    private var tail = 1L <= (state.size ?: 0L) && state.size == state.offset

    private fun read(): Read = try {
      this.way.offset()
    } catch (err: SdkError) {
      throw if (404 == err.status || 410 == err.status) gone(this.ctx, err.status, this.tail) else err
    }

    fun send(opts: Map<String, Any?>?) {
      this.state.refused?.let {
        throw conflict(this.ctx, "ended with HTTP $it and takes no more bytes: open a new one")
      }
      val options = asMap(feature.options()["session"])
      this.attempts = option(options["attempts"], ATTEMPTS)
      var chunk = option(opts?.get("chunk"), option(options["chunk"], CHUNK))

      val first = read()
      this.size = sizeOf(opts?.get("size"), first)
      if (this.size < first.offset) {
        throw conflict(this.ctx, "answered an offset past the size of the upload")
      }
      first.limit?.let { limit ->
        if (limit < APPEND_FLOOR && limit < this.size - first.offset) {
          throw conflict(this.ctx, "limits an append to $limit bytes, below the least this SDK " +
            "sends ($APPEND_FLOOR)")
        }
        chunk = minOf(chunk, limit)
      }
      val grain = this.way.grain
      chunk = minOf(chunk, this.way.most)
      chunk = this.way.cut(this.size, chunk) ?: maxOf(grain, chunk - chunk % grain)
      this.state.size = this.size

      verify(this.ctx, this.state, this.cursor, first.offset)
      this.cursor.checkEmpty(this.ctx, this.signal)
      this.way.keep(this.state)

      this.offset = first.offset
      this.acked = this.offset
      this.sent = this.offset
      judge(first.complete)

      var refusal: RuntimeException? = null
      while (!this.complete) {
        val length = minOf(chunk, this.size - this.offset)
        if (0L == length && !this.way.empty) {
          throw refusal ?: conflict(this.ctx, "holds the whole file and has not completed it")
        }
        val end = this.offset + length
        val last = end == this.size
        val before = this.tail
        this.tail = this.tail || last
        this.sent = maxOf(this.sent, end)
        val said = this.way.append(this.cursor, this.offset, length, last)
        if (said.err != null) {
          refusal = refused(said, said.err, before)
          continue
        }

        var moved = said.offset
        // An answer that says only whether the upload is complete took the whole append.
        if (-1L == moved && !last && said.complete != null) moved = end
        if (-1L == moved) {
          if (!(this.way.signals && last)) {
            throw conflict(this.ctx, "answered an append without the offset it reached")
          }
          if (true != said.complete) {
            confirmed()
            break
          }
          moved = this.size
        }
        val was = this.offset
        settle(stated(moved))
        if (true == said.complete) judge(true)
        if (last && this.offset == this.size) {
          if (!this.way.signals || false != said.complete) this.complete = true else confirmed()
        } else if (this.offset <= was) {
          this.failures++
          this.attempt++
          if (this.attempts <= this.failures) {
            throw conflict(this.ctx, "took no bytes of an append, more often than the attempts " +
              "option allows")
          }
          continue
        } else {
          this.failures = 0
        }
        counted()
        (this.transfer["tick"] as BodyPlan.Tick)(false)
      }
      counted()
    }

    private fun counted() {
      this.transfer["count"] = this.offset
      this.transfer["total"] = this.size
      this.transfer["attempt"] = this.attempt
    }

    // The size that the caller, the source and the session agree on.
    private fun sizeOf(asked: Any?, first: Read): Long {
      val known = listOfNotNull(wholeOf(asked), this.cursor.source.size.takeIf { 0 <= it },
        this.state.size, first.size)
      if (known.isEmpty()) {
        throw this.ctx.makeError("binary_source_refused", this.way.call + " needs the size of " +
          "what it sends: give a source that knows it, or the size option.")
      }
      if (known.any { it != known[0] }) {
        throw if (this.state.resumed) this.ctx.makeError("binary_resume_invalid", "The source is " +
          "not the file the session holds: their sizes differ.")
        else this.ctx.makeError("binary_source_refused", "The source's size, the size option and " +
          "the session's size do not agree.")
      }
      return known[0]
    }

    // After a refused append: the error it ends with, or the offset is read
    // again and what is left goes on from there. Returns the server's refusal,
    // null for a failure of another kind.
    private fun refused(said: Said, err: RuntimeException, before: Boolean): RuntimeException? {
      val code = (err as? SdkError)?.code
      if ("request_aborted" == code || true == this.signal?.isDone) throw err
      val status = (err as? SdkError)?.status ?: -1
      // The upload is whole, and what it was for refused it: no append changes that.
      if (400 <= status && true == said.complete) {
        this.state.refused = status
        throw err
      }
      if (404 == status || 410 == status) throw gone(this.ctx, status, before)
      if (!this.cursor.again(this.offset)) {
        this.cursor.failed = true
        throw if ("binary_source_spent" == code) err else spent(this.ctx)
      }
      this.failures++
      this.attempt++
      if (this.attempts <= this.failures) throw err
      pause(status, said.after)
      reread()
      return err.takeIf { 400 <= status }
    }

    // The time that a refusal names passes before the session is asked again, by
    // a request that fails at once where the call was given up on.
    private fun pause(status: Int, after: String?) {
      val ms = if (status in WAITED) Media.retryAfterMs(after ?: "", System.currentTimeMillis()) else -1L
      if (ms < 0) return
      try {
        feature.pause(this.ctx, ms, this.signal)
      } catch (err: SdkError) {
        // The request that comes next says so.
      }
    }

    // An offset the server states: whole, within what was sent and the
    // size; one behind what it acknowledged is a rewind, which no later
    // success forgives.
    private fun stated(told: Long): Long {
      if (Transfer.UNFIT == told) throw unfit(this.ctx)
      if (told < 0 || this.size < told || maxOf(this.sent, this.acked) < told) {
        throw conflict(this.ctx, "answered an offset past the bytes sent or the size of the upload")
      }
      if (told < this.acked) {
        this.rewinds++
        if (this.attempts <= this.rewinds) {
          throw conflict(this.ctx, "moved its offset back behind bytes it had acknowledged, more " +
            "often than the attempts option allows")
        }
      }
      this.acked = maxOf(this.acked, told)
      return told
    }

    private fun settle(at: Long) {
      val digest = this.cursor.settled(this.ctx, at)
      this.offset = at
      synchronized(this.state) {
        this.state.offset = at
        this.state.sha256 = digest
      }
      this.way.keep(this.state)
    }

    // The server's word completes an upload at its last byte, and refuses one before it.
    private fun judge(said: Boolean?) {
      if (true == said && this.offset < this.size) {
        throw conflict(this.ctx, "marked the upload complete before its last byte")
      }
      this.complete = this.offset == this.size && (!this.way.signals || true == said)
    }

    private fun reread() {
      val again = read()
      settle(stated(again.offset))
      judge(again.complete)
      this.tail = this.offset == this.size || (again.own && this.tail)
    }

    private fun confirmed() {
      reread()
      if (!this.complete) throw conflict(this.ctx, "did not confirm the upload complete")
    }
  }

  companion object {

    /** The dialect of an upload whose session is an entity of numbered parts. */
    const val PARTS = "parts"

    const val PARTS_PLUGIN = "session-parts"

    const val ATTEMPTS = 5L

    const val TOKEN = "session"

    val DIGEST = Regex("^[A-Za-z0-9+/]{43}=$")

    /** The plugin that speaks a dialect, null for one that this SDK does not know. */
    fun plugin(dialect: Any?): String? = PLUGIN[dialect]

    /** The record a session transfer's answer leaves for the driver. */
    fun answer(transfer: Map<String, Any?>?, headers: Any?) {
      (transfer?.get("session") as? MutableMap<String, Any?>)?.let { it["answer"] = lowered(headers) }
    }

    /** An answer's headers, their names in lower case. */
    fun lowered(headers: Any?): Map<String, String> {
      val out = linkedMapOf<String, String>()
      for ((name, value) in headers as? Map<*, *> ?: mapOf<Any?, Any?>()) {
        if (name != null && value != null) out[name.toString().lowercase()] = value.toString()
      }
      return out
    }

    /** The value at a path of an answer: in its record, or among its headers. */
    fun valueAt(path: Any?, record: Any?, headers: Any?): Any? {
      val text = path as? String ?: ""
      if (text.startsWith(HEADER)) {
        return Response.headerValue(headers, text.substring(HEADER.length)).ifEmpty { null }
      }
      if (text.isEmpty()) return null
      return text.split(".").fold(record) { at, name -> Struct.getprop(at, name, null) }
    }

    fun keyHeader(ctx: Context): String =
      (Option.featureOption(ctx, "idempotency", "header") as? String)?.ifEmpty { null } ?: "Idempotency-Key"

    /**
     * What the caller's control says to a call that the SDK makes for another
     * one: all but what is that one's own, such as its idempotency key.
     */
    fun innerCtrl(ctx: Context, ctrl: Map<String, Any?>?): MutableMap<String, Any?> {
      val passed = LinkedHashMap<String, Any?>(ctrl ?: mapOf())
      listOf("accept", "explain", "progress", "transfer", "heard").forEach { passed.remove(it) }
      nameMap(passed["headers"])?.let {
        val headers = LinkedHashMap(it)
        dropHeaders(headers, listOf(keyHeader(ctx)))
        passed["headers"] = headers
      }
      return passed
    }

    /** An instance with an entity's record and match, which a call changes in its place. */
    fun copyOf(entity: SdkEntity): SdkEntity = (entity.make() as SdkEntity).also {
      it.hold(Struct.clone(entity.heldData()), Struct.clone(entity.heldMatch()))
    }

    /** Whether an error is a refusal of the SDK's own. */
    fun refusal(err: Throwable?): Boolean = err is SdkError && REFUSAL.matches(err.code)

    fun wholeOf(n: Any?): Long? = when (n) {
      is Int, is Long, is Short -> (n as Number).toLong().takeIf { it in 0..SAFE }
      is Double, is Float -> {
        val d = (n as Number).toDouble()
        if (d.isFinite() && Math.floor(d) == d && 0 <= d && d <= SAFE) d.toLong() else null
      }
      else -> null
    }

    // A whole option at least 1; anything else takes the default.
    fun option(value: Any?, fallback: Long): Long =
      Transfer.numericOption(value, fallback).let { if (it < 1) fallback else it }

    // `sent` says that the file's last bytes went to the session before.
    private fun gone(ctx: Context, status: Int, sent: Boolean): SdkError =
      ctx.makeError("binary_session_expired", "The upload session is gone (HTTP $status): it " +
        "expired or was abandoned; open a new one." + (if (!sent) "" else " The last bytes of " +
        "the file had been sent to it, so the file may have arrived.")).also { it.status = status }

    fun conflict(ctx: Context, why: String): SdkError =
      ctx.makeError("binary_session_conflict", "The session $why.").also { it.status = 409 }

    fun unfit(ctx: Context): SdkError = conflict(ctx, "answered no offset that can be read, or an " +
      "offset or a length that does not fit a safe integer")

    // The URL is on an origin the entity's operations go to: the client's base, or
    // a server that one of them declares.
    private fun ownOrigin(ctx: Context, entity: String, url: String): Boolean {
      val servers = asMap(Struct.getpath(ctx.config, listOf("entity", entity, "op"))).values
        .flatMap { Struct.getprop(it, "points") as? List<*> ?: listOf() }
        .flatMap { Struct.getprop(it, "servers") as? List<*> ?: listOf() }
      return apiOrigin(ctx, url, mapOf("origins" to servers.map { serverUrl(ctx, it).url }))
    }

    // The API's own origin, or a host the hosts option names.
    private fun reachable(ctx: Context, own: Boolean, url: URI): Boolean =
      own || Transfer.hostListed(ctx, url)

    // A session URL is a capability and no request follows it. One on another
    // origin refuses the session unless the hosts option names its host.
    private fun origins(ctx: Context, state: SessionState) {
      val location = state.location ?: return
      val ok = try {
        URI(location).let { reachable(ctx, Transfer.origin(it) == state.origin, it) }
      } catch (e: Exception) {
        false
      }
      if (!ok) {
        throw ctx.makeError("binary_redirect_refused", "The upload session is on another " +
          "origin, which no append reaches unless the binary feature's hosts option names it.")
      }
    }

    // A source that can be read from its start must begin with the bytes the
    // session already holds, as far as a digest of them was kept.
    private fun verify(ctx: Context, state: SessionState, cursor: SourceCursor, offset: Long) {
      cursor.prefix = sha256()?.let { Prefix(it) }
      val held = state.offset
      if (cursor.prefix != null && state.sha256 != null && held != null && cursor.replayable &&
        state.sha256 != cursor.settled(ctx, held)) {
        throw ctx.makeError("binary_resume_invalid", "The source is not the file the session " +
          "holds: its first $held bytes differ.")
      }
      val digest = cursor.settled(ctx, offset)
      synchronized(state) {
        state.offset = offset
        state.sha256 = digest
      }
    }

    private fun registerKey(ctx: Context, key: Any?) =
      capability(ctx, mapOf("match" to mapOf("key" to key)))

    private fun capability(ctx: Context, token: Map<String, Any?>) {
      val utility = ctx.utility ?: return
      (token["url"] as? String)?.let { url ->
        Transfer.capabilityForms(ctx, URI(url)).forEach { utility.cleanAdd(ctx, it) }
      }
      for (value in asMap(token["match"]).values) {
        if (value is String && value.isNotEmpty()) utility.cleanAdd(ctx, value)
      }
    }
  }
}

// A session reached by its entity's own operations, each request one run of
// the pipeline.
private class EntityWay(private val feature: BinaryFeature, private val entity: SdkEntity,
  override val ctx: Context, private val def: Map<String, Any?>,
  private val dialect: BinaryFeature.Dialect, private val ctrl: Map<String, Any?>?) :
  BinarySessions.Way {

  override val call: String get() = "send()"

  override val signals: Boolean get() = this.dialect.signals

  override fun offset(): BinarySessions.Read {
    val transfer = transfer("offset", this.dialect.offsetHeaders())
    run("offset", linkedMapOf(), transfer)
    val answer = answerOf(transfer)
    val record = asMap(this.entity.data())
    val told = this.dialect.offsetOf(answer)
    val stated = this.dialect.sizeOf(answer)
    if (Transfer.UNFIT == told || Transfer.UNFIT == stated) throw BinarySessions.unfit(this.ctx)
    return BinarySessions.Read(
      if (0 <= told) told else BinarySessions.wholeOf(record["offset"]) ?: 0L,
      if (0 <= stated) stated else BinarySessions.wholeOf(record["size"]),
      this.dialect.limitOf(answer), completeOf(answer), false)
  }

  override fun append(cursor: SourceCursor, offset: Long, length: Long, last: Boolean):
    BinarySessions.Said {
    val transfer = transfer("append", this.dialect.appendHeaders(offset, length, last))
    transfer["total"] = length
    val err = try {
      run("append", linkedMapOf(Media.RAW_BODY to cursor.slice(offset, length)), transfer)
      null
    } catch (thrown: RuntimeException) {
      thrown
    }
    val answer = answerOf(transfer)
    return BinarySessions.Said(this.dialect.offsetOf(answer), completeOf(answer), err,
      answer["retry-after"])
  }

  private fun completeOf(answer: Map<String, String>): Boolean? =
    if (this.signals) this.dialect.completeOf(answer) else null

  // The caller's control for one run of an operation, less its progress,
  // which only send() reports to.
  private fun run(phase: String, arg: MutableMap<String, Any?>, transfer: MutableMap<String, Any?>) {
    val passed = LinkedHashMap<String, Any?>(this.ctrl ?: mapOf())
    passed.remove("progress")
    passed["transfer"] = transfer
    BinaryDelegate.run(this.entity, this.def[phase].toString(), arg, passed)
  }

  private fun transfer(phase: String, headers: Map<String, String>): MutableMap<String, Any?> =
    this.feature.transfer("", "write", null, null).also {
      it["session"] = linkedMapOf<String, Any?>("dialect" to this.dialect.dialect,
        "phase" to phase, "headers" to headers)
    }

  private fun answerOf(transfer: Map<String, Any?>): Map<String, String> =
    asMap(transfer["session"])["answer"] as? Map<String, String> ?: mapOf()
}
