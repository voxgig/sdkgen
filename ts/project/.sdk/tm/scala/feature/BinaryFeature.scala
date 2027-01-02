package SCALAPACKAGE.feature

import java.io.{ByteArrayOutputStream, InputStream}
import java.lang.ref.WeakReference
import java.nio.charset.StandardCharsets
import java.util.{Collections, LinkedHashMap, WeakHashMap, List => JList, Map => JMap}
import java.util.concurrent.Future
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.binary.{BinarySessions, SessionState}
import SCALAPACKAGE.utility.{Binary, Fetcher, Media, OptionUtility, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// Where a download is written: a plugin's file, a caller's stream, memory.
trait BinarySink {
  def write(chunk: Array[Byte]): Unit
  def commit(): Unit
  def abort(): Unit
}

// A sink whose partial file can be kept for a later resume.
trait BinaryPartSink extends BinarySink {
  // The partial's base name.
  def part: String
  def size: Long
  def truncate(): Unit
  // The partial's bytes so far.
  def read(): InputStream
  // Closed, the file left in place.
  def keep(): Unit
  // The SHA-256 of what the partial holds, base64.
  def sha256(): String
}

// A hash fed chunk by chunk, read once as base64.
trait BinaryHasher {
  def update(buf: Array[Byte], off: Int, len: Int): Unit
  def update(chunk: Array[Byte]): Unit = update(chunk, 0, chunk.length)
  def digest(): String
}

// One that is read as often as an upload in parts states it.
trait BinaryChecksum extends BinaryHasher {
  def digest(hex: Boolean): String
  def digest(): String = digest(false)
}

// The plugins reach the feature through Config.featurePlugins("binary"); the
// feature names only these traits, so a trimmed plugin leaves nothing behind.
trait BinaryPlugin {
  def name: String
}

trait BinaryStreamPlugin extends BinaryPlugin {
  def source(ctx: Context, stream: Object, size: Long, name: String, mediaType: String): BinarySourceBase
  def readable(chunks: BinaryChunks, transfer: JMap[String, Object]): InputStream
  def sink(ctx: Context, target: Object): BinarySink
}

trait BinaryFsPlugin extends BinaryPlugin {
  def source(ctx: Context, path: Object, name: String, mediaType: String): BinarySourceBase
  def target(ctx: Context, path: Object, opts: JMap[String, Object]): String
  def directory(ctx: Context, dir: Object): String
  def inside(ctx: Context, dir: String, name: String): String
  // The partial a resume token names, opened and checked before any request.
  def resumePart(ctx: Context, file: String, token: JMap[String, Object]): AutoCloseable
  // A fresh partial beside the file, or the kept one resumePart opened.
  def sink(ctx: Context, file: String, opts: JMap[String, Object], kept: AutoCloseable): BinarySink
}

// SHA-256 and SHA-512 for a file, and the hashes that an API asks for.
trait BinaryDigestPlugin extends BinaryPlugin {
  def hasher(algorithm: String): BinaryHasher
  def checksum(name: String): BinaryChecksum
}

// A file at a link, and the upload session that a link opens.
trait BinaryIndirectPlugin extends BinaryPlugin with BinaryLinks {
  def read(feature: BinaryFeature, call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object],
      transfer: JMap[String, Object]): Unit
  def write(feature: BinaryFeature, call: BinaryCall, source: Object, opts: JMap[String, Object],
      ctrl: JMap[String, Object], transfer: JMap[String, Object]): Unit
  // The link as data, in the transfer's `stated`; no byte moves.
  def show(feature: BinaryFeature, call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object],
      transfer: JMap[String, Object]): Unit
}

// A protocol of upload sessions, and the revision of it that a plugin speaks.
trait BinaryProtocol extends BinaryPlugin {
  def dialect: String
  def revision: String
  // Whether the dialect says completion itself.
  def signals: Boolean = false
}

// A request of an upload session at a link's URL.
final class BinaryAsked(val method: String, val headers: JMap[String, String] = java.util.Map.of())

// The answer to one: its `record` is the JSON that a `bodied` dialect speaks,
// its size the file's, or -1.
final class BinaryAnswer(val phase: String, val status: Int, val headers: JMap[String, String],
    val record: Object, val size: Long)

// What an answer says of a session: an offset, size or limit is
// Transfer.Undeclared when absent and Transfer.Unfit when it cannot be read,
// `complete` is null where nothing is said, and `expires` is when the session ends.
final class BinaryTold(val offset: Long = Transfer.Undeclared, val size: Long = Transfer.Undeclared,
    val limit: Long = Transfer.Undeclared, val complete: java.lang.Boolean = null, val expires: Object = null)

// An upload session dialect spoken at a URL that an answer hands out. A size
// is -1 where it is not known.
trait BinaryLinkDialect extends BinaryProtocol with BinaryMock.SessionFar {
  override def signals: Boolean = false
  def offset(size: Long): BinaryAsked
  def append(offset: Long, length: Long, size: Long, last: Boolean): BinaryAsked
  def abandon(): BinaryAsked
  def told(answer: BinaryAnswer): BinaryTold
  // Each append but the last is a multiple of this, and none is over `most`.
  def grain: Long = 1L
  def most: Long = Long.MaxValue
  // False where it takes no empty file.
  def empty: Boolean = true
  // Whether each of its requests states the size of the file.
  def sized: Boolean = false
  def bodied: Boolean = false
  // Whether a status outside 2xx says that a part of the file is held.
  def partial(status: Int): Boolean = false
}

// One send() of an upload in parts.
final class BinarySending(val feature: BinaryFeature, val entity: SdkEntity, val ctx: Context,
    val state: SessionState, val source: BinarySourceBase, val transfer: JMap[String, Object],
    val ctrl: JMap[String, Object])

// What a token holds beside the names of its entity and dialect, and the record's key.
final class BinaryPartsToken(val token: JMap[String, Object], val key: Object)

final class BinaryPartsResumed(val next: SdkEntity, val state: SessionState, val key: Object)

// Uploads in numbered parts, which count for themselves.
trait BinaryPartsPlugin extends BinaryPlugin {
  def way(to: BinarySending): BinarySessions.Way
  // The state of an entity after a create or a load of its record.
  def found(ctx: Context, state: SessionState): SessionState
  // The state of the record that an entity stands for now.
  def counted(entity: SdkEntity, ctx: Context, state: SessionState): SessionState
  def token(entity: SdkEntity, ctx: Context, state: SessionState): BinaryPartsToken
  def resume(entity: SdkEntity, ctx: Context, token: JMap[String, Object],
      invalid: String => SdkError): BinaryPartsResumed
  def far: BinaryMock.PartsFar
}

// An upload session dialect spoken by an entity's operations: what its offset
// reads and appends carry, and how its answers read, over header maps with
// lowercase names. An offset or size is Transfer.Undeclared when absent and
// Transfer.Unfit past a safe integer.
trait BinarySessionPlugin extends BinaryProtocol {
  def offsetHeaders(): JMap[String, String]
  def appendHeaders(offset: Long, length: Long, last: Boolean): JMap[String, String]
  def offsetOf(headers: JMap[String, String]): Long
  def sizeOf(headers: JMap[String, String]): Long
  // The largest append the server takes, or -1.
  def limitOf(headers: JMap[String, String]): Long = -1L
  def completeOf(headers: JMap[String, String]): java.lang.Boolean = null
}

// The token check and the loop of a save() that survives a broken body.
trait BinaryResumePlugin extends BinaryPlugin {
  def check(ctx: Context, token: Object, call: BinaryCall): JMap[String, Object]
  def receive(env: BinaryResumeEnv, ctx: Context, response: Response, transfer: JMap[String, Object],
      expect: BinaryExpect, out: BinaryPartSink): Unit
}

// What the resume plugin's loop needs of this feature for one call, as plain
// values, so the plugin never names the feature's own methods.
final class BinaryResumeEnv(val options: JMap[String, Object], val digests: Boolean,
    val hasher: String => BinaryHasher,
    val expect: (Context, Response, JMap[String, Object]) => BinaryExpect,
    val offeredDigest: String => (String, String),
    val bodyOf: Response => InputStream,
    val readSome: (Context, InputStream, Array[Byte]) => Int,
    val cancelBody: Response => Unit,
    val entity: String, val url: String, val matchData: JMap[String, Object],
    val keepToken: JMap[String, Object] => Unit, val dropToken: String => Unit)


// What a body must add up to: its declared length (-1 when not), else a
// bound named by the option that sets it; the digest to verify; whether the
// answer is coded.
final class BinaryExpect(val length: Long, val cap: Long, val capName: String,
    val algorithm: String, val value: String, val coded: Boolean = false)


// A response body's chunks, counted and hashed as they pass; the last read
// fails when the count or the digest is not what the answer declared. A read
// waits on the network under the caller's signal: cancelled, the body is
// closed and the read fails at once.
final class BinaryChunks(ctx: Context, response: Response, transfer: JMap[String, Object],
    expect: BinaryExpect, hasher: BinaryHasher) {

  private val CHUNK = 65536
  private var input: InputStream = null
  private var whole: Array[Byte] = null
  @volatile private var finished = false

  locally {
    BinaryFeature.bump(transfer, "attempt", 1)
    transfer.put("count", java.lang.Long.valueOf(0L))
    val stream = if (response == null) null else response.stream
    stream match {
      case in: InputStream => input = in
      case _ =>
        val body = if (response == null) null else response.body
        whole = body match {
          case null => Array.emptyByteArray
          case in: InputStream => input = in; null
          case b: Array[Byte] => b
          case s: String => s.getBytes(StandardCharsets.UTF_8)
          case other if Struct.isnode(other) =>
            Struct.jsonify(other, java.util.Map.of("indent", 0)).getBytes(StandardCharsets.UTF_8)
          case other => String.valueOf(other).getBytes(StandardCharsets.UTF_8)
        }
    }
  }

  private def cancelled: Boolean = ctx.ctrl != null && ctx.ctrl.cancelled

  private def readSome(buf: Array[Byte]): Int = BinaryFeature.readSome(ctx, input, buf, () => close())

  // The next chunk, or null once the body has ended and verified.
  def next(): Array[Byte] = {
    if (finished) return null
    try {
      if (cancelled) throw Control.abortedError(ctx)
      val chunk: Array[Byte] =
        if (input != null) {
          val buf = new Array[Byte](CHUNK)
          val n =
            try readSome(buf)
            catch { case err: Throwable =>
              throw Transfer.bodyFailure(ctx, err, BinaryFeature.num(transfer.get("count")), expect.length) }
          if (n < 0) null else java.util.Arrays.copyOf(buf, n)
        }
        else if (whole != null) { val w = whole; whole = null; if (0 < w.length) w else null }
        else null
      if (cancelled) throw Control.abortedError(ctx)

      if (chunk == null) {
        finish()
        return null
      }

      val count = BinaryFeature.num(transfer.get("count")) + chunk.length
      transfer.put("count", java.lang.Long.valueOf(count))
      val more = Transfer.lengthFailure(ctx, count, expect.length, false)
      if (more != null) throw more
      if (0 <= expect.cap && expect.cap < count) {
        throw ctx.makeError("binary_too_large", "response: body is longer than " +
          expect.capName + " (" + expect.cap + " bytes)")
      }
      if (hasher != null) hasher.update(chunk)
      BinaryFeature.tick(transfer, false)
      chunk
    }
    catch { case err: Throwable => close(); throw err }
  }

  private def finish(): Unit = {
    finished = true
    close()
    val short = Transfer.lengthFailure(ctx, BinaryFeature.num(transfer.get("count")), expect.length, true)
    if (short != null) throw short
    if (hasher != null) {
      if (hasher.digest() != expect.value) {
        throw ctx.makeError("binary_digest_mismatch", "The file does not match its " +
          expect.algorithm + " digest.")
      }
      Helpers.toMapAny(Helpers.toMapAny(transfer.get("info")).get("digest"))
        .put("verified", java.lang.Boolean.TRUE)
    }
  }

  def close(): Unit = {
    finished = true
    BinaryFeature.cancel(response)
  }
}


// Moves an entity's bytes through its binary handle: ranges, conditional
// requests, verified downloads into memory or a plugin's sink, uploads from
// any source, progress and cancellation. Each call is one run of the
// entity's own operation.
class BinaryFeature extends BaseFeature("binary", "0.1.0", true) with BinaryTransfers {

  private var options: JMap[String, Object] = new LinkedHashMap[String, Object]()
  private val plugins = new LinkedHashMap[String, BinaryPlugin]()
  private val infos: JMap[Object, JMap[String, Object]] =
    Collections.synchronizedMap(new WeakHashMap[Object, JMap[String, Object]]())

  // A token, in a holder that each slot which keeps the same upload session
  // shares: what ends the session empties it.
  private final class Kept(var token: JMap[String, Object] = null)

  // The token of a slot: `own` is what of it is this slot's, whoever filled the holder.
  private final class SlotToken(val kept: Kept, val own: JMap[String, Object])

  // Also the lock of what is open.
  private val tokens = new WeakHashMap[Object, JMap[String, SlotToken]]()
  private val open = new LinkedHashMap[String, WeakReference[Kept]]()

  // The driver of this client's upload sessions.
  private[feature] val sessions = new BinarySessions(this)

  // The tick of a transfer this feature made, which marks the transfer as its own.
  private final class Tick(transfer: JMap[String, Object], progress: Object) extends BodyPlan.Tick {
    val owner: BinaryFeature = BinaryFeature.this
    private var last = 0L
    def due(last0: Boolean): () => Unit = {
      val now = System.currentTimeMillis()
      if (progress == null || !(last0 || BinaryFeature.Interval <= now - last)) () => ()
      else {
        last = now
        val p = new LinkedHashMap[String, Object]()
        p.put("slot", transfer.get("slot"))
        p.put("direction", transfer.get("direction"))
        p.put("count", java.lang.Long.valueOf(BinaryFeature.num(transfer.get("count"))))
        p.put("total", transfer.get("total"))
        val attempt = BinaryFeature.num(transfer.get("attempt"))
        p.put("attempt", java.lang.Integer.valueOf(attempt.toInt))
        p.put("restarted", transfer.get("restarted") match {
          case b: java.lang.Boolean => b
          case _ => java.lang.Boolean.valueOf(1 < attempt)
        })
        if (transfer.get("part") != null) p.put("part", transfer.get("part"))
        // A report to the caller never changes the transfer it reports on.
        () => try progress match {
          case f: Function1[_, _] => f.asInstanceOf[JMap[String, Object] => Any](p)
          case c: java.util.function.Consumer[_] => c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(p)
          case _ =>
        }
        catch { case e: Throwable if scala.util.control.NonFatal(e) => }
      }
    }
  }

  override def init(ctx: Context, options0: JMap[String, Object]): Unit = {
    this.options = if (options0 == null) new LinkedHashMap[String, Object]() else options0
    this.active = FeatureOptions.foptBool(this.options, "active", false)
    plugins.clear()
    Config.featurePlugins(this.name).foreach {
      case p: BinaryPlugin => plugins.put(p.name, p)
      case _ =>
    }
    if (this.active && ctx.client != null) ctx.client.binaryFeature = this
  }

  def hasSource(kind: String): Boolean =
    ("stream" == kind && plugins.containsKey("stream")) || ("path" == kind && plugins.containsKey("fs"))

  def streamSource(ctx: Context, stream: Object, size: Long, name: String, mediaType: String): BinarySourceBase =
    plugins.get("stream").asInstanceOf[BinaryStreamPlugin].source(ctx, stream, size, name, mediaType)

  def pathSource(ctx: Context, path: Object, name: String, mediaType: String): BinarySourceBase =
    plugins.get("fs").asInstanceOf[BinaryFsPlugin].source(ctx, path, name, mediaType)

  def session(entity: SdkEntity, entctx: Context, defn: JMap[String, Object]): BinarySessionDriver =
    sessions.driver(entity, entctx, defn)

  private def indirect: BinaryIndirectPlugin = plugins.get("indirect") match {
    case p: BinaryIndirectPlugin => p
    case _ => null
  }

  def links(): BinaryLinks = indirect

  def spoken(dialect: Object): BinaryMock.SessionFar = plugins.get(BinarySessions.pluginOf(dialect)) match {
    case p: BinaryLinkDialect => p
    case _ => null
  }

  def parts(): BinaryMock.PartsFar = plugins.get(BinarySessions.PartsPlugin) match {
    case p: BinaryPartsPlugin => p.far
    case _ => null
  }

  private[feature] def optionsOf: JMap[String, Object] = options

  private[feature] def plugin(name: String): BinaryPlugin = plugins.get(name)

  def info(entity: Object, slot: String): JMap[String, Object] = {
    val slots = infos.get(entity)
    val one = if (slots == null) null else slots.get(slot)
    if (one == null) null else Helpers.toMapAny(Struct.clone(one))
  }

  def token(entity: Object, slot: String): JMap[String, Object] = tokens.synchronized {
    val slots = tokens.get(entity)
    val one = if (slots == null) null else slots.get(slot)
    if (one == null || one.kept.token == null) null
    else {
      val token = Helpers.toMapAny(Struct.clone(one.kept.token))
      one.own.forEach((name, value) => if (value == null) token.remove(name) else token.put(name, Struct.clone(value)))
      token
    }
  }

  // The slot's last kept partial, a convenience: the call that kept it also
  // has it on its error.
  private def keepToken(entity: Object, slot: String, token: JMap[String, Object], kept: Kept,
      own: JMap[String, Object]): Unit =
    if (entity != null) tokens.synchronized {
      kept.token = token
      tokens.computeIfAbsent(entity, _ => new LinkedHashMap[String, SlotToken]()).put(slot, new SlotToken(kept, own))
    }

  // An upload session's token, which its URL alone finds again. One that is
  // `begun`, so of bytes that this call has not sent, gives way to any that is
  // there, which may hold their digest. A holder that no slot has any more is
  // let go as the next session opens.
  private[feature] def keepSession(entity: Object, slot: String, token: JMap[String, Object], begun: Boolean): Unit =
    tokens.synchronized {
      val url = String.valueOf(token.get("url"))
      val known = open.get(url)
      var kept = if (known == null) null else known.get()
      if (kept == null) {
        kept = new Kept()
        open.values().removeIf(held => held.get() == null)
        open.put(url, new WeakReference[Kept](kept))
      }
      val own = new LinkedHashMap[String, Object]()
      for (name <- Seq("entity", "slot", "match", "completes")) own.put(name, token.get(name))
      keepToken(entity, slot, if (begun && kept.token != null) kept.token else token, kept, own)
    }

  private[feature] def dropSession(url: String): Unit = tokens.synchronized {
    val known = open.remove(url)
    val kept = if (known == null) null else known.get()
    if (kept != null) kept.token = null
  }

  // A call forgets the slot's token only when it is that call's own partial.
  private def dropToken(entity: Object, slot: String, part: String): Unit =
    if (entity != null && part != null) tokens.synchronized {
      val slots = tokens.get(entity)
      val one = if (slots == null) null else slots.get(slot)
      if (one != null && part == prop(one.kept.token, "part")) slots.remove(slot)
    }

  private def prop(v: Object, key: String): Object = Helpers.toMapAny(v) match {
    case null => null
    case m => m.get(key)
  }

  private def mine(transfer: JMap[String, Object]): Boolean =
    transfer != null && (transfer.get("tick") match {
      case t: Tick => t.owner eq this
      case _ => false
    })

  // A plain operation that moves bytes is held to the switches too; a
  // transfer of this feature's also gets its headers. By a link, those of the
  // file are the leg's, and this request is only the one that asks for it.
  override def preRequest(ctx: Context): Unit = {
    val way = moves(ctx)
    if (way != null && java.lang.Boolean.FALSE == options.get(way)) throw denied(ctx, way)

    val transfer = ctx.transfer
    if (!mine(transfer) || ctx.spec == null) return

    if (ctx.spec.headers == null) ctx.spec.headers = new LinkedHashMap[String, Object]()
    val headers = ctx.spec.headers
    def set(name: String, value: Object): Unit = {
      headers.keySet().removeIf(k => k != null && name == k.toLowerCase(java.util.Locale.ROOT))
      headers.put(name, String.valueOf(value))
    }

    Helpers.toMapAny(prop(transfer.get("session"), "headers")) match {
      case null =>
      case sent => sent.forEach((k, v) => set(k, v))
    }

    if ("link" == transfer.get("via")) transfer.get("before").asInstanceOf[Context => Unit](ctx)
    else if ("read" == transfer.get("direction")) fileHeaders(transfer).forEach((name, value) => set(name, value))
    else transfer.get("reprDigest") match {
      case d: String => set("repr-digest", d)
      case _ =>
    }

    transfer.get("ifMatch") match { case s: String => set("if-match", s); case _ => }
    transfer.get("ifNoneMatch") match { case s: String => set("if-none-match", s); case _ => }
  }

  // What a request for a file asks of it: a part, unchanged, uncoded.
  private[feature] def fileHeaders(transfer: JMap[String, Object]): JMap[String, Object] = {
    val headers = new LinkedHashMap[String, Object]()
    val range = Helpers.toMapAny(transfer.get("range"))
    if (range != null) headers.put("range", BinaryFeature.rangeHeader(range))
    if (java.lang.Boolean.FALSE != options.get("identity")) headers.put("accept-encoding", "identity")
    transfer.get("ifRange") match { case s: String => headers.put("if-range", s); case _ => }
    headers
  }

  override def preDone(ctx: Context): Unit = {
    val transfer = ctx.transfer
    val headers = if (ctx.result == null) null else ctx.result.headers
    BinarySessions.answer(transfer, headers)
    sessions.done(ctx)
    if (!mine(transfer) || "write" != transfer.get("direction") || "link" == transfer.get("via")) return
    BinaryFeature.sent(transfer)
    stored(transfer, if (ctx.result == null) -1 else ctx.result.status, headers)
  }

  // What an upload's answer says of the stored version.
  private[feature] def stored(transfer: JMap[String, Object], status: Int, headers: Object): Unit = {
    val info = new LinkedHashMap[String, Object]()
    info.put("status", java.lang.Integer.valueOf(status))
    info.put("size", java.lang.Long.valueOf(BinaryFeature.num(transfer.get("count"))))
    val etag = Response.headerValue(headers, "etag")
    if (etag.nonEmpty) info.put("etag", etag)
    transfer.put("status", java.lang.Integer.valueOf(status))
    transfer.put("info", info)
  }

  def link(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): JMap[String, Object] = {
    allowed(call)
    val transfer = newTransfer(call.slot, call.direction, opts, ctrl)
    indirect.show(this, call, opts, ctrl, transfer)
    transfer.get("stated").asInstanceOf[JMap[String, Object]]
  }

  def bytes(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): Array[Byte] = {
    val transfer = read(call, opts, ctrl, (_, into) => new BinarySink {
      private val out = new ByteArrayOutputStream()
      def write(chunk: Array[Byte]): Unit = out.write(chunk)
      def commit(): Unit = into.put("bytes", out.toByteArray)
      def abort(): Unit = out.reset()
    }, "memory")
    transfer.get("bytes") match {
      case b: Array[Byte] => b
      case _ => Array.emptyByteArray
    }
  }

  def stream(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): InputStream = {
    val plugin = pluginOf[BinaryStreamPlugin](call, "stream", "stream()")
    val transfer = read(call, opts, ctrl, null, "defer", streamed = true)
    record(call, transfer)
    transfer.get("chunks") match {
      case chunks: BinaryChunks => plugin.readable(chunks, transfer)
      case _ => new java.io.ByteArrayInputStream(Array.emptyByteArray)
    }
  }

  def pipe(call: BinaryCall, sink: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val plugin = pluginOf[BinaryStreamPlugin](call, "stream", "pipe()")
    val target = plugin.sink(call.entctx, sink)
    read(call, opts, ctrl, (_, _) => target, "sink")
    call.owner
  }

  def save(call: BinaryCall, path: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val plugin = pluginOf[BinaryFsPlugin](call, "fs", "save()")
    allowed(call)
    val token = resumeFrom(call, opts)
    val file = plugin.target(call.entctx, path, opts)
    val kept = if (token == null) null else plugin.resumePart(call.entctx, file, token)
    try {
      var asked = opts
      var resuming: JMap[String, Object] = null
      if (token != null) {
        val offset = BinaryFeature.num(token.get("offset"))
        asked = new LinkedHashMap[String, Object](opts)
        val range = new LinkedHashMap[String, Object]()
        range.put("start", java.lang.Long.valueOf(offset))
        range.put("length", java.lang.Long.valueOf(BinaryFeature.num(token.get("size")) - offset))
        asked.put("range", range)
        asked.put("acceptWhole", java.lang.Boolean.TRUE)
        resuming = new LinkedHashMap[String, Object]()
        resuming.put("ifRange", token.get("etag"))
        resuming.put("resumeFrom", token)
      }
      read(call, asked, ctrl, (ctx, _) => plugin.sink(ctx, file, opts, kept), "sink", resuming = resuming)
    }
    finally if (kept != null) try kept.close() catch { case _: Exception => }
    call.owner
  }

  // A save asked to continue a kept partial: its token checked against this
  // call, before any file is touched or request made.
  private def resumeFrom(call: BinaryCall, opts: JMap[String, Object]): JMap[String, Object] = {
    if (opts == null || opts.get("resume") == null) return null
    val plugin = pluginOf[BinaryResumePlugin](call, "resume", "save() with a resume token")
    plugin.check(call.entctx, opts.get("resume"), call)
  }

  def saveInto(call: BinaryCall, dir: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val plugin = pluginOf[BinaryFsPlugin](call, "fs", "saveInto()")
    allowed(call)
    if (opts != null && opts.get("resume") != null) {
      throw call.entctx.makeError("binary_resume_invalid", "saveInto() takes no resume token: " +
        "resume with save() and the path the partial belongs to.")
    }
    val into = plugin.directory(call.entctx, dir)
    read(call, opts, ctrl, (ctx, transfer) => {
      val chosen = Helpers.toMapAny(transfer.get("info")).get("name") match {
        case s: String => s
        case _ => BinaryFeature.safeName(if (opts == null) null else opts.get("name"))
      }
      if (chosen == null) {
        throw ctx.makeError("binary_path_refused", "The server gave no usable file name, and " +
          "saveInto() was given none in its name option.")
      }
      // overwrite is the caller's say over the caller's own name only.
      val served = Helpers.toMapAny(transfer.get("info")).get("name").isInstanceOf[String]
      val own = if (!served) opts else {
        val o = if (opts == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](opts)
        o.put("overwrite", java.lang.Boolean.FALSE)
        o
      }
      val file =
        try plugin.target(ctx, plugin.inside(ctx, into, chosen), own)
        catch {
          case err: SdkError if served && "binary_exists" == err.code =>
            throw ctx.makeError("binary_exists", "The server named the file \"" + chosen + "\", and a file of " +
              "that name exists: a name the server gives never replaces a file.")
        }
      plugin.sink(ctx, file, own, null)
    }, "sink")
    call.owner
  }

  def put(call: BinaryCall, source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    allowed(call)
    val transfer = newTransfer(call.slot, call.direction, opts, ctrl)
    if (call.filed != null) {
      indirect.write(this, call, source, opts, ctrl, transfer)
      finish(call, transfer)
      return call.owner
    }
    source match {
      case s: BinarySourceBase if 0 <= s.size => transfer.put("total", java.lang.Long.valueOf(s.size))
      case b: Array[Byte] => transfer.put("total", java.lang.Long.valueOf(b.length.toLong))
      case _ =>
    }

    if (opts != null && opts.get("digest") != null) {
      transfer.put("reprDigest", uploadDigest(call, source, opts.get("digest")))
    }

    val reqdata = new LinkedHashMap[String, Object](call.select)
    reqdata.put(Media.RawBody, source)
    call.run(reqdata, withTransfer(ctrl, transfer))

    BinaryFeature.sent(transfer)
    finish(call, transfer)
    call.owner
  }

  private def moves(ctx: Context): String = {
    val response = Struct.getprop(ctx.point, "response")
    if ("raw" == Struct.getprop(response, "kind") &&
        java.lang.Boolean.TRUE == Struct.getprop(response, "binary") && ctx.transfer != null) return "read"
    val body = Struct.getprop(ctx.point, "body")
    if (("raw" == Struct.getprop(body, "kind") && java.lang.Boolean.TRUE == Struct.getprop(body, "binary")) ||
        (ctx.sources != null && !ctx.sources.isEmpty)) return "write"
    null
  }

  private[feature] def denied(ctx: Context, way: String): SdkError =
    ctx.makeError("binary_denied", "This SDK's binary feature is set not to " +
      (if ("read" == way) "download" else "upload") + " bytes (option " + way + ": false).")

  private def allowed(call: BinaryCall): Unit =
    if (java.lang.Boolean.FALSE == options.get(call.direction)) throw denied(call.entctx, call.direction)

  private[feature] def pluginOf[P](call: BinaryCall, name: String, what: String): P = {
    val p = plugins.get(name)
    if (p == null) {
      throw call.entctx.makeError("binary_feature_inactive", what + " needs the binary " +
        "feature's " + name + " plugin, which this SDK does not have active.")
    }
    p.asInstanceOf[P]
  }

  private def withTransfer(ctrl: JMap[String, Object], transfer: JMap[String, Object]): JMap[String, Object] = {
    val merged = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    merged.put("transfer", transfer)
    merged
  }

  // A transfer record of this feature's.
  private[feature] def newTransfer(slot: String, direction: String, opts: JMap[String, Object],
      ctrl: JMap[String, Object]): JMap[String, Object] = {
    val transfer = new LinkedHashMap[String, Object]()
    transfer.put("slot", slot)
    transfer.put("direction", direction)
    transfer.put("count", java.lang.Long.valueOf(0L))
    transfer.put("attempt", java.lang.Integer.valueOf(0))
    if (opts != null) {
      for (key <- Seq("ifMatch", "ifNoneMatch")) opts.get(key) match {
        case s: String => transfer.put(key, s)
        case _ =>
      }
    }
    if ("read" == direction) {
      val waits: Transfer.Ready = (ctx, method, send) => ready(ctx, transfer, method, send)
      transfer.put("ready", waits)
    }
    transfer.put("tick", new Tick(transfer, if (ctrl == null) null else ctrl.get("progress")))
    transfer
  }

  // The API answers for a file that is still to be made with status 202 and a
  // time to wait. A GET is then sent again, after `idle` at the latest, and in
  // one call fewer times than `attempts`.
  private[feature] def ready(ctx: Context, transfer: JMap[String, Object], method: String, send: () => Object): Object = {
    val attempts = BinarySessions.option(options.get("attempts"), BinarySessions.Attempts)
    var answer = send()
    var waits = 1 + BinaryFeature.num(transfer.get("waits"))
    def wait(): Long = if (202 != FeatureOptions.fresStatus(answer) || !"GET".equalsIgnoreCase(method)) -1L
      else Media.retryAfterMs(Response.headerValue(Struct.getprop(answer, "headers", null), "retry-after"),
        System.currentTimeMillis())
    var ms = wait()
    while (0 <= ms && waits < attempts) {
      transfer.put("waits", java.lang.Long.valueOf(waits))
      Fetcher.closeBody(answer)
      pause(ctx, ms, if (ctx.ctrl == null) null else ctx.ctrl.signal)
      answer = send()
      waits = 1 + BinaryFeature.num(transfer.get("waits"))
      ms = wait()
    }
    answer
  }

  // Waits as long as an answer asks, after `idle` at the latest.
  private[feature] def pause(ctx: Context, asked: Long, signal: Future[_]): Unit = {
    val idle = Transfer.limits(ctx)._2
    val ms = Math.min(if (0 < idle) Math.min(asked, idle) else asked, Int.MaxValue.toLong).toInt
    val def0 = new LinkedHashMap[String, Object]()
    def0.put("signal", signal)
    if (FeatureOptions.fwait(null, def0, ms)) throw ctx.makeError("request_aborted", "request aborted")
  }

  private def read(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object],
      sink: (Context, JMap[String, Object]) => BinarySink, mode: String,
      streamed: Boolean = false, resuming: JMap[String, Object] = null): JMap[String, Object] = {
    allowed(call)
    val range = if (opts == null) null else Helpers.toMapAny(opts.get("range"))
    if (opts != null && opts.get("range") != null && !BinaryFeature.validRange(range)) {
      throw call.entctx.makeError("binary_range_invalid", "A range is { start, length } " +
        "or { last }, in whole bytes, with length and last at least 1.")
    }
    val transfer = newTransfer(call.slot, call.direction, opts, ctrl)
    if (range != null) transfer.put("range", new LinkedHashMap[String, Object](range))
    if (resuming != null) transfer.putAll(resuming)
    transfer.put("acceptWhole", java.lang.Boolean.valueOf(opts != null &&
      java.lang.Boolean.TRUE == opts.get("acceptWhole")))
    transfer.put("keepPartial", java.lang.Boolean.valueOf(opts != null &&
      java.lang.Boolean.TRUE == opts.get("keepPartial")))
    if (streamed) transfer.put("streamed", java.lang.Boolean.TRUE)
    val receive: (Context, Response) => Unit = (ctx, response) => this.receive(ctx, response, transfer, sink, mode)
    transfer.put("receive", receive)

    if (call.filed != null) indirect.read(this, call, opts, ctrl, transfer)
    else call.run(call.select, withTransfer(ctrl, transfer))

    if ("defer" != mode) finish(call, transfer)
    transfer
  }

  // The record first, so the last report sees info().
  private def finish(call: BinaryCall, transfer: JMap[String, Object]): Unit = {
    record(call, transfer)
    BinaryFeature.tick(transfer, true)
  }

  private def record(call: BinaryCall, transfer: JMap[String, Object]): Unit = {
    val info = Helpers.toMapAny(transfer.get("info"))
    if (info != null) {
      infos.synchronized {
        var slots = infos.get(call.owner)
        if (slots == null) {
          slots = new LinkedHashMap[String, Object]()
          infos.put(call.owner, slots)
        }
        slots.put(call.slot, info)
      }
    }
  }

  private def receive(ctx: Context, response: Response, transfer: JMap[String, Object],
      sink: (Context, JMap[String, Object]) => BinarySink, mode: String): Unit = {
    val expect =
      try expectOf(ctx, response, transfer, mode)
      catch { case err: Throwable => BinaryFeature.cancel(response); throw err }

    val hasher = if (expect.algorithm == null) null
      else plugins.get("digest").asInstanceOf[BinaryDigestPlugin].hasher(expect.algorithm)
    if ("defer" == mode || sink == null) {
      transfer.put("chunks", new BinaryChunks(ctx, response, transfer, expect, hasher))
      return
    }

    val out =
      try sink(ctx, transfer)
      catch { case err: Throwable => BinaryFeature.cancel(response); throw err }

    // A sink that can be kept is resumed through, where the plugin is.
    (plugins.get("resume"), out) match {
      case (resume: BinaryResumePlugin, part: BinaryPartSink) =>
        resume.receive(resumeEnv(ctx, transfer), ctx, response, transfer, expect, part)
        return
      case _ =>
    }

    val chunks = new BinaryChunks(ctx, response, transfer, expect, hasher)
    try {
      var chunk = chunks.next()
      while (chunk != null) {
        out.write(chunk)
        chunk = chunks.next()
      }
      out.commit()
    }
    catch {
      case err: Throwable =>
        try out.abort() catch { case _: Throwable => }
        chunks.close()
        throw err
    }
  }

  // Built per call from the call's context, so a transfer record never holds
  // the entity.
  private def resumeEnv(ctx: Context, transfer: JMap[String, Object]): BinaryResumeEnv = {
    val digests = plugins.get("digest") match { case d: BinaryDigestPlugin => d; case _ => null }
    val far = transfer.get("owner") match { case f: BinaryFarAt => f; case _ => null }
    val owner: Object = if (far == null) ctx.entity else far
    val slot = String.valueOf(transfer.get("slot"))
    new BinaryResumeEnv(options, digests != null,
      alg => if (digests == null) null else digests.hasher(alg),
      (c, response, t) => expectOf(c, response, t, "sink"),
      BinaryFeature.offeredDigest, BinaryFeature.bodyOf,
      (c, in, buf) => BinaryFeature.readSome(c, in, buf, () => try in.close() catch { case _: Exception => }),
      BinaryFeature.cancel,
      if (far != null) "link" else if (ctx.entity == null) null else ctx.entity.getName(),
      if (far == null) null else far.url,
      if (ctx.matchData == null) new LinkedHashMap[String, Object]() else Helpers.toMapAny(Struct.clone(ctx.matchData)),
      token => keepToken(owner, slot, token, new Kept(), new LinkedHashMap[String, Object]()),
      part => dropToken(owner, slot, part))
  }

  // The checks an answer must pass before a byte of it is taken, and what
  // its body must then add up to.
  private def expectOf(ctx: Context, response: Response, transfer: JMap[String, Object],
      mode: String): BinaryExpect = {
    val headers = if (response == null) null else response.headers
    def header(name: String) = Response.headerValue(headers, name)
    val status = if (response == null) -1 else response.status
    val info = new LinkedHashMap[String, Object]()
    info.put("status", java.lang.Integer.valueOf(status))
    transfer.put("status", java.lang.Integer.valueOf(status))
    transfer.put("info", info)

    // Only a 200, or a 206 to a range, carries the file; any other answer is
    // its status's error, before a sink exists.
    if (200 != status && 206 != status) {
      val err = ctx.makeError("request_status", "request: " + status + ": " +
        (if (response == null) "" else response.statusText))
      err.status = status
      throw err
    }

    val mediaType = Transfer.answeredFile(ctx, headers, java.lang.Boolean.FALSE != options.get("identity"),
      transfer.get("media") match { case s: String => s; case _ => null })
    val encoded = Transfer.contentCoding(headers).nonEmpty
    info.put("type", mediaType)

    val etag = header("etag")
    if (etag.nonEmpty) info.put("etag", etag)
    val name = BinaryFeature.dispositionName(header("content-disposition"))
    if (name != null) info.put("name", name)

    val stated = if (encoded) Transfer.Undeclared else Transfer.headerInteger(headers, "content-length")
    if (Transfer.Unfit == stated) {
      throw ctx.makeError("binary_too_large", "response: body declares a length that does not fit " +
        "a safe integer")
    }
    val declared = stated
    var length = declared
    val range = Helpers.toMapAny(transfer.get("range"))

    if (206 == status) {
      val answered = Transfer.contentRange(header("content-range"))
      if (!Transfer.rangeAnswered(range, answered)) {
        if (transfer.get("resumeFrom") != null) {
          throw ctx.makeError("binary_resume_invalid", "The resume token does not fit this download: " +
            "the server answered a range other than the rest of the file.")
        }
        throw ctx.makeError("binary_truncated", if (range == null)
          "The server answered part of a file where the whole was asked for."
        else "The server answered a range other than the one asked for (" +
          BinaryFeature.rangeHeader(range).replace("bytes=", "") + ").")
      }
      val (first, lastbyte, total) = answered
      length = lastbyte - first + 1
      val r = new LinkedHashMap[String, Object]()
      r.put("start", java.lang.Long.valueOf(first))
      r.put("end", java.lang.Long.valueOf(lastbyte))
      if (0 <= total) r.put("total", java.lang.Long.valueOf(total))
      info.put("range", r)
      if (0 <= total) info.put("size", java.lang.Long.valueOf(total))
    }
    else if (range != null && java.lang.Boolean.TRUE != transfer.get("acceptWhole")) {
      throw ctx.makeError("binary_range_ignored", "The server answered the whole file where a " +
        "range was asked for; pass acceptWhole: true to take it.")
    }
    else if (0 <= declared) info.put("size", java.lang.Long.valueOf(declared))

    if (0 <= length) transfer.put("total", java.lang.Long.valueOf(length))

    val memory = "memory" == mode
    val max = BinaryFeature.maxBuffer(ctx)
    if (memory && 0 <= length && length > max) {
      throw ctx.makeError("binary_too_large", "response: body of " + length +
        " bytes exceeds " + OptionUtility.path("limit.buffer") + " (" + max + " bytes)")
    }

    // Of the whole file: what its link states, and a Repr-Digest.
    val whole = 200 == status
    val named = Seq[() => (String, String)](
      () => if (whole) transfer.get("digest").asInstanceOf[(String, String)] else null,
      () => BinaryFeature.offeredDigest(header("content-digest")),
      () => if (whole) BinaryFeature.offeredDigest(header("repr-digest")) else null)
      .iterator.map(_()).find(_ != null).orNull
    // Both digest fields cover the coded bytes, and a coded answer is read
    // decoded: neither can be compared.
    val digest = if (encoded) null else named
    if (digest != null && digest._2 == null) {
      throw ctx.makeError("binary_digest_mismatch", "The server's " + digest._1 +
        " digest is not a base64 value.")
    }
    val require = java.lang.Boolean.TRUE == options.get("requireDigest")
    // A resume's partial answer: the plugin asks for a digest of the whole file.
    val resuming = 206 == status && transfer.get("resumeFrom") != null
    if (digest == null && require && !resuming) {
      throw ctx.makeError("binary_digest_required", if (encoded) "The server answered a coded file, " +
        "whose digest cannot be verified, and this SDK requires one (option " +
        OptionUtility.featurePath("binary", "requireDigest") + ")."
        else "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option " +
          OptionUtility.featurePath("binary", "requireDigest") + ").")
    }
    if (encoded && named != null && named._2 != null) {
      val d = new LinkedHashMap[String, Object]()
      d.put("algorithm", named._1)
      d.put("verified", java.lang.Boolean.FALSE)
      d.put("reason", "coded")
      info.put("digest", d)
    }
    if (digest != null) {
      if (!plugins.containsKey("digest") && require) {
        throw ctx.makeError("binary_feature_inactive", "A digest cannot be verified without the " +
          "binary feature's digest plugin, which this SDK does not have active.")
      }
      val d = new LinkedHashMap[String, Object]()
      d.put("algorithm", digest._1)
      d.put("verified", java.lang.Boolean.FALSE)
      info.put("digest", d)
    }

    val maxBytes = Transfer.numericOption(options.get("maxBytes"), BinaryFeature.MaxBytes)
    val verify = digest != null && plugins.containsKey("digest")
    new BinaryExpect(length,
      if (memory) max else if (length < 0) maxBytes else -1L,
      if (memory) OptionUtility.path("limit.buffer") else OptionUtility.featurePath("binary", "maxBytes"),
      if (verify) digest._1 else null, if (verify) digest._2 else null, encoded)
  }

  private def uploadDigest(call: BinaryCall, source: Object, algorithm: Object): String = {
    val plugin = this.pluginOf[BinaryDigestPlugin](call, "digest", "put() with a digest")
    val ctx = call.entctx
    val alg = algorithm match { case s: String if BinaryFeature.Digests.contains(s) => s; case _ => null }
    if (alg == null) throw ctx.makeError("binary_source_refused", "A digest is sha-256 or sha-512.")
    val src = Binary.asSource(source)
    if (src == null || !src.replayable) {
      throw ctx.makeError("binary_source_refused", "A digest is sent only for a source that can " +
        "be read twice: bytes or a file.")
    }
    val hasher = plugin.hasher(alg)
    val in = src.open(ctx)
    try {
      val buf = new Array[Byte](65536)
      var n = in.read(buf)
      while (0 <= n) {
        if (0 < n) hasher.update(buf, 0, n)
        n = in.read(buf)
      }
    }
    finally in.close()
    alg + "=:" + hasher.digest() + ":"
  }
}


object BinaryFeature {

  val Interval = 100L

  val MaxBytes = 1073741824L

  // Strongest first.
  val Digests: Seq[String] = Seq("sha-512", "sha-256")

  def num(v: Object): Long = v match {
    case n: java.lang.Number => n.longValue
    case _ => 0L
  }

  def bump(transfer: JMap[String, Object], key: String, by: Int): Unit =
    transfer.put(key, java.lang.Integer.valueOf(num(transfer.get(key)).toInt + by))

  def tick(transfer: JMap[String, Object], last: Boolean): Unit = transfer.get("tick") match {
    case f: Function1[_, _] => f.asInstanceOf[Boolean => Unit](last)
    case _ =>
  }

  // An upload whose body went from memory counts its bytes as sent once the
  // answer arrives, before anything records the count.
  def sent(transfer: JMap[String, Object]): Unit =
    if (0 == num(transfer.get("attempt"))) {
      transfer.put("attempt", java.lang.Integer.valueOf(1))
      transfer.put("count", java.lang.Long.valueOf(num(transfer.get("total"))))
    }

  // One read of a body under the caller's signal: cancelled, the body is
  // closed and the read fails at once.
  def readSome(ctx: Context, input: InputStream, buf: Array[Byte], close: () => Unit): Int = {
    val signal = if (ctx.ctrl == null) null else ctx.ctrl.signal
    if (signal == null) return input.read(buf)
    val task = Transfer.pool.submit(new java.util.concurrent.Callable[Integer] {
      def call(): Integer = java.lang.Integer.valueOf(input.read(buf))
    })
    while (true) {
      try return task.get(10, java.util.concurrent.TimeUnit.MILLISECONDS).intValue
      catch {
        case _: java.util.concurrent.TimeoutException =>
          if (ctx.ctrl.cancelled) {
            close()
            task.cancel(true)
            throw Control.abortedError(ctx)
          }
        case e: java.util.concurrent.ExecutionException => throw e.getCause
      }
    }
    -1
  }

  def bodyOf(response: Response): InputStream = {
    val raw = if (response == null) null else if (response.stream != null) response.stream else response.body
    raw match {
      case in: InputStream => in
      case b: Array[Byte] => new java.io.ByteArrayInputStream(b)
      case null => new java.io.ByteArrayInputStream(Array.emptyByteArray)
      case other => new java.io.ByteArrayInputStream(String.valueOf(other).getBytes(StandardCharsets.UTF_8))
    }
  }

  // A body that is not read is let go.
  def cancel(response: Response): Unit = if (response != null) {
    val bodies = if (response.body eq response.stream) Seq(response.stream) else Seq(response.stream, response.body)
    for (body <- bodies) body match {
      case in: InputStream => try in.close() catch { case _: Exception => }
      case _ =>
    }
  }

  def maxBuffer(ctx: Context): Long =
    Transfer.numericOption(OptionUtility.option(ctx, OptionUtility.OPTION.get("limit.buffer")),
      Transfer.numericOption(OptionUtility.walk(Schema.optspec, OptionUtility.path("limit.buffer")), 16777216L))

  private def unsafe(cp: Int): Boolean =
    cp <= 0x1f || (0x7f <= cp && cp <= 0x9f) || cp == 0x2028 || cp == 0x2029 ||
      Character.getType(cp) == Character.FORMAT || (cp < 0x80 && ":*?\"<>|".indexOf(cp) >= 0)

  private def space(cp: Int): Boolean =
    (0x9 <= cp && cp <= 0xd) || cp == 0x20 || cp == 0xa0 || cp == 0x1680 || (0x2000 <= cp && cp <= 0x200a) ||
      cp == 0x2028 || cp == 0x2029 || cp == 0x202f || cp == 0x205f || cp == 0x3000 || cp == 0xfeff

  // The name a server gives a file, made safe to join to a directory: its base
  // name, without control, format or reserved characters, never a dotfile,
  // `.` or `..`.
  def safeName(name: Object): String = name match {
    case s: String =>
      val kept = new java.lang.StringBuilder
      s.split("[\\\\/]", -1).last.codePoints.forEach(cp => if (!unsafe(cp)) kept.appendCodePoint(cp))
      var base = kept.toString.replaceAll("^\\.+", "").replaceAll("[. ]+$", "")
      if (base.codePoints.allMatch(cp => cp == '.' || space(cp))) null
      else {
        if (base.matches("(?i)^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\..*)?$")) base = "_" + base
        Transfer.cutUtf8(base, 255)
      }
    case _ => null
  }

  // The parameters after a Content-Disposition type, by lowercased name: each
  // value a token or a quoted string, so a quoted value never holds a
  // parameter. The first of a repeated name counts.
  def dispositionParams(header: String): JMap[String, String] = {
    val params = new LinkedHashMap[String, String]()
    var at = header.indexOf(';')
    while (0 <= at) {
      val eq = header.indexOf('=', at + 1)
      val semi = header.indexOf(';', at + 1)
      if (eq < 0) at = -1
      else if (0 <= semi && semi < eq) at = semi
      else {
        val name = header.substring(at + 1, eq).trim.toLowerCase(java.util.Locale.ROOT)
        var i = eq + 1
        while (i < header.length && (header.charAt(i) == ' ' || header.charAt(i) == '\t')) i += 1
        val value = new java.lang.StringBuilder
        if (i < header.length && header.charAt(i) == '"') {
          i += 1
          while (i < header.length && header.charAt(i) != '"') {
            if (header.charAt(i) == '\\' && i + 1 < header.length) i += 1
            value.append(header.charAt(i))
            i += 1
          }
          at = header.indexOf(';', i)
        }
        else {
          at = header.indexOf(';', i)
          value.append(header.substring(i, if (at < 0) header.length else at).trim)
        }
        if (!params.containsKey(name)) params.put(name, value.toString)
      }
    }
    params
  }

  // Each `%` with two hex digits, and the result strict UTF-8; null else.
  private def decodeStrict(text: String): String = {
    val out = new java.io.ByteArrayOutputStream()
    var i = 0
    while (i < text.length) {
      val c = text.charAt(i)
      if (c == '%') {
        if (i + 2 >= text.length) return null
        val h = Character.digit(text.charAt(i + 1), 16)
        val l = Character.digit(text.charAt(i + 2), 16)
        if (h < 0 || l < 0) return null
        out.write(h * 16 + l)
        i += 3
      }
      else {
        out.write(String.valueOf(c).getBytes(StandardCharsets.UTF_8))
        i += 1
      }
    }
    try StandardCharsets.UTF_8.newDecoder()
      .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
      .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
      .decode(java.nio.ByteBuffer.wrap(out.toByteArray)).toString
    catch { case _: java.nio.charset.CharacterCodingException => null }
  }

  // RFC 6266: an extended `filename*` wins over a plain `filename`.
  def dispositionName(header: String): String = {
    val params = dispositionParams(header)
    val ext = params.get("filename*")
    if (ext != null && ext.toLowerCase(java.util.Locale.ROOT).startsWith("utf-8'")) {
      val q = ext.indexOf('\'', 6)
      if (0 <= q) {
        val decoded = decodeStrict(ext.substring(q + 1))
        if (decoded != null) return safeName(decoded)
      }
    }
    safeName(params.get("filename"))
  }

  private val DigestValue =
    "^:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$".r

  // Digest fields: the strongest SHA-2 digest offered, if any. A value that
  // is not `:<base64>:` fails closed (its value null); the last of a
  // repeated key counts.
  def offeredDigest(header: String): (String, String) = {
    val found = new LinkedHashMap[String, String]()
    for (item <- header.split(",")) {
      "(?i)^\\s*([a-z0-9-]+)\\s*=\\s*(.*?)\\s*$".r.findFirstMatchIn(item) match {
        case Some(m) => found.put(m.group(1).toLowerCase(java.util.Locale.ROOT), m.group(2))
        case None =>
      }
    }
    val offered = Digests.filter(found.containsKey)
    offered.find(alg => DigestValue.findFirstIn(found.get(alg)).isEmpty) match {
      case Some(bad) => (bad, null)
      case None => offered.headOption.map(alg => (alg, found.get(alg).drop(1).dropRight(1))).orNull
    }
  }

  def rangeHeader(range: JMap[String, Object]): String =
    if (range.get("last") != null) "bytes=-" + num(range.get("last"))
    else "bytes=" + num(range.get("start")) + "-" + (num(range.get("start")) + num(range.get("length")) - 1)

  def validRange(range: JMap[String, Object]): Boolean = {
    def whole(key: String, min: Long): Boolean =
      range.get(key) != null && 0 <= Transfer.numericOption(range.get(key), -1L, min)
    range != null && (
      (whole("last", 1) && range.get("start") == null && range.get("length") == null) ||
        (whole("start", 0) && whole("length", 1) && range.get("last") == null &&
          Transfer.numericOption(range.get("start"), 0L) <=
            Transfer.MaxSafe - Transfer.numericOption(range.get("length"), 0L) + 1))
  }
}
