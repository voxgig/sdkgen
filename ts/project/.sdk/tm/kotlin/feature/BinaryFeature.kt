package KOTLINPACKAGE.feature

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.UncheckedIOException
import java.lang.ref.WeakReference
import java.util.Collections
import java.util.WeakHashMap
import java.util.concurrent.Future

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.feature.binary.SessionState
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Sources
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.struct.Struct

private const val PROGRESS_INTERVAL = 100L

private const val CHUNK = 65536

private val DIGESTS = listOf("sha-512", "sha-256")

/**
 * Moves an entity's bytes through its binary handle: ranges, conditional
 * requests, verified downloads into memory or a plugin's sink, uploads from
 * any source, progress and cancellation. Each call is one run of the
 * entity's own operation. Its plugins arrive through Config.featurePlugins;
 * this class never names one, so a trimmed plugin leaves nothing behind.
 */
@Suppress("UNCHECKED_CAST")
open class BinaryFeature : BaseFeature(), BinaryDelegate {

  /** What a download is written into: memory, a caller's sink, a file. */
  interface Sink {
    fun write(buf: ByteArray, off: Int, len: Int)

    fun commit()

    fun abort()
  }

  /** A hash fed chunk by chunk, read once as base64. */
  interface Hasher {
    fun update(buf: ByteArray, off: Int, len: Int)

    fun digest(): String
  }

  /** One that is read as often as an upload in parts states it. */
  interface Checksum : Hasher {
    fun digest(hex: Boolean): String

    override fun digest(): String = digest(false)
  }

  interface Plugin {
    val name: String
  }

  /** The stream plugin: stream sources, stream() readers and pipe() sinks. */
  interface Streams : Plugin {
    fun source(ctx: Context, stream: Any?, opts: Map<String, Any?>?): BinarySourceBase

    fun readable(chunks: InputStream, transfer: MutableMap<String, Any?>): InputStream

    fun sink(ctx: Context?, target: Any?): Sink
  }

  /** The fs plugin: path sources and the files save() and saveInto() write. */
  interface Files : Plugin {
    fun source(ctx: Context, path: Any?, opts: Map<String, Any?>?): BinarySourceBase

    fun target(ctx: Context?, path: Any?, opts: Map<String, Any?>?): Any

    fun directory(ctx: Context?, dir: Any?): Any

    fun inside(ctx: Context?, dir: Any, name: String): Any

    /** The partial a resume token names, opened and checked before any request. */
    fun resumePart(ctx: Context?, file: Any, token: Map<String, Any?>): AutoCloseable

    /** A fresh partial beside the file, or the kept one resumePart opened. */
    fun sink(ctx: Context?, file: Any, opts: Map<String, Any?>?, kept: AutoCloseable?): Sink
  }

  /** A sink whose partial file can be kept for a later resume. */
  interface PartSink : Sink {
    /** The partial's base name. */
    val part: String

    fun size(): Long

    fun truncate()

    /** The partial's bytes so far. */
    fun read(): InputStream

    /** Closed, the file left in place. */
    fun keep()

    /** The SHA-256 of what the partial holds, base64. */
    fun sha256(): String
  }

  /** The resume plugin: the token check and the loop of a save() that survives a broken body. */
  interface Resumes : Plugin {
    fun check(ctx: Context, token: Any?, call: BinaryDelegate.Call): Map<String, Any?>

    fun receive(env: ResumeEnv, ctx: Context, response: Response, transfer: MutableMap<String, Any?>,
      expect: Expect, out: PartSink)
  }

  /** The indirect plugin: files at links, and the upload sessions that links open. */
  interface Indirect : Plugin, BinaryDelegate.Links {
    fun read(feature: BinaryFeature, call: BinaryDelegate.Call, opts: Map<String, Any?>?,
      ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>)

    fun write(feature: BinaryFeature, call: BinaryDelegate.Call, source: Any?,
      opts: Map<String, Any?>?, ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>)

    /** The link as data, in the transfer's `stated`; no byte moves. */
    fun show(feature: BinaryFeature, call: BinaryDelegate.Call, opts: Map<String, Any?>?,
      ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>)
  }

  /**
   * What the resume plugin's loop needs of this feature for one call, as plain
   * values, so the plugin never names the feature's own methods.
   */
  class ResumeEnv(
    val options: Map<String, Any?>,
    val digests: Boolean,
    val hasher: (String) -> Hasher?,
    val expect: (Context, Response, MutableMap<String, Any?>) -> Expect,
    val offeredDigest: (String) -> Pair<String, String?>?,
    val bodyOf: (Response?) -> InputStream,
    val cancelBody: (Response?) -> Unit,
    val entity: String?,
    val url: String?,
    val match: Map<String, Any?>,
    val keepToken: (Map<String, Any?>) -> Unit,
    val dropToken: (String?) -> Unit,
  )

  /** A protocol of upload sessions, and the revision of it that a plugin speaks. */
  interface Protocol : Plugin {
    val dialect: String

    val revision: String
  }

  /**
   * An upload session dialect spoken by an entity's operations: what its offset
   * reads and appends carry, and how its answers read, over header maps with
   * lowercased names. An offset or size reads -1 where the answer states none,
   * and Transfer.UNFIT where it does not fit a safe integer.
   */
  interface Dialect : Protocol {
    /** Whether the dialect says completion in its own field (Upload-Complete). */
    val signals: Boolean get() = false

    fun offsetHeaders(): Map<String, String>

    fun appendHeaders(offset: Long, length: Long, last: Boolean): Map<String, String>

    fun offsetOf(headers: Map<String, String>): Long

    fun sizeOf(headers: Map<String, String>): Long

    /** The most one append may carry, or null. */
    fun limitOf(headers: Map<String, String>): Long? = null

    /** What the answer says of completion: true, false, or null for nothing. */
    fun completeOf(headers: Map<String, String>): Boolean? = null
  }

  /** A request of an upload session at a link's URL. */
  class Asked(val method: String, val headers: Map<String, String>)

  /** The answer to one: its `record` is the JSON that a `bodied` dialect speaks. */
  class Answer(val phase: String, val status: Int, val headers: Map<String, String>,
    val record: Any?, val size: Long?)

  /**
   * What an answer says of a session: an offset, size or limit is -1 when
   * absent and Transfer.UNFIT when it cannot be read, `complete` is null where
   * nothing is said, and `expires` is when the session ends.
   */
  class Told(val offset: Long = -1, val size: Long = -1, val limit: Long = -1,
    val complete: Boolean? = null, val expires: Any? = null)

  /** An upload session dialect spoken at a URL that an answer hands out. */
  interface LinkDialect : Protocol, BinaryMock.SessionFar {
    override val signals: Boolean get() = false

    fun offset(size: Long?): Asked

    fun append(offset: Long, length: Long, size: Long?, last: Boolean): Asked

    fun abandon(): Asked

    fun told(answer: Answer): Told

    /** Each append but the last is a multiple of this, and none is over `most`. */
    val grain: Long get() = 1L

    val most: Long get() = Long.MAX_VALUE

    /** False where it takes no empty file. */
    val empty: Boolean get() = true

    /** Whether each of its requests states the size of the file. */
    val sized: Boolean get() = false

    val bodied: Boolean get() = false

    /** Whether a status outside 2xx says that a part of the file is held. */
    fun partial(status: Int): Boolean = false
  }

  /** One send() of an upload in parts. */
  internal class Sending(val feature: BinaryFeature, val entity: SdkEntity, val ctx: Context,
    val state: SessionState, val source: BinarySourceBase, val transfer: MutableMap<String, Any?>,
    val ctrl: Map<String, Any?>?)

  /** What a token holds beside the names of its entity and dialect, and the record's key. */
  internal class PartsToken(val token: Map<String, Any?>, val key: Any?)

  internal class PartsResumed(val next: SdkEntity, val state: SessionState, val key: Any?)

  /** The plugin of uploads in parts, which counts for itself. */
  internal interface Parts : Plugin {
    fun way(to: Sending): BinarySessions.Way

    /** The state of an entity after a create or a load of its record. */
    fun found(ctx: Context, state: SessionState): SessionState

    /** The state of the record that an entity stands for now. */
    fun counted(entity: SdkEntity, ctx: Context, state: SessionState): SessionState

    fun token(entity: SdkEntity, ctx: Context, state: SessionState): PartsToken

    fun resume(entity: SdkEntity, ctx: Context, token: Map<String, Any?>,
      invalid: (String) -> SdkError): PartsResumed

    val far: BinaryMock.PartsFar
  }

  /** The digest plugin: SHA-256 and SHA-512 for a file, and the hashes that an API asks for. */
  interface Digests : Plugin {
    fun hasher(algorithm: String): Hasher

    fun checksum(name: String): Checksum
  }

  /**
   * What a body must add up to: its declared length, else a bound named by
   * the option that sets it; the digest to verify; whether it is coded.
   */
  class Expect(val length: Long?, val cap: Long?, val capName: String,
    val digest: Pair<String, String>?, val coded: Boolean)

  // The progress counter of a transfer this feature made; its presence on a
  // transfer is how the feature knows the transfer is its own.
  private inner class Tick(
    val transfer: MutableMap<String, Any?>,
    val progress: ((Map<String, Any?>) -> Unit)?,
  ) : BodyPlan.Tick {
    private var last = 0L

    val owner: BinaryFeature get() = this@BinaryFeature

    override fun due(last: Boolean): () -> Unit {
      val now = System.currentTimeMillis()
      val progress = this.progress
      if (progress == null || !(last || PROGRESS_INTERVAL <= now - this.last)) return {}
      this.last = now
      val p = linkedMapOf(
        "slot" to transfer["slot"], "direction" to transfer["direction"],
        "count" to transfer["count"], "total" to transfer["total"],
        "attempt" to transfer["attempt"],
        "restarted" to ((transfer["restarted"] as? Boolean)
          ?: (1 < (transfer["attempt"] as Number).toInt())),
      )
      transfer["part"]?.let { p["part"] = it }
      return {
        // A report to the caller never changes the transfer it reports on.
        try {
          progress(p)
        } catch (err: Exception) {
          // Ignored.
        }
      }
    }
  }

  private var options: Map<String, Any?> = mapOf()
  private val plugins = linkedMapOf<String, Plugin>()
  private val infos: MutableMap<Any, MutableMap<String, Map<String, Any?>>> =
    Collections.synchronizedMap(WeakHashMap())

  // Also the lock of what is open.
  private val tokens: MutableMap<Any, MutableMap<String, SlotToken>> = WeakHashMap()
  private val open = linkedMapOf<String, WeakReference<Kept>>()

  /** The driver of this client's upload sessions. */
  internal val sessions = BinarySessions(this)

  // A token, in a holder that each slot which keeps the same upload session
  // shares: what ends the session empties it.
  private class Kept(var token: Map<String, Any?>? = null)

  // The token of a slot: `own` is what of it is this slot's, whoever filled the holder.
  private class SlotToken(val kept: Kept, val own: Map<String, Any?>)

  init {
    this.version = "0.1.0"
    this.name = "binary"
    this.active = true
  }

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.options = options
    this.active = true == options["active"]
    this.plugins.clear()
    for (plugin in Config.featurePlugins(this.name)) {
      if (plugin is Plugin) this.plugins[plugin.name] = plugin
    }
    if (this.active) ctx.client?.binaryFeature = this
  }

  /** The plugins this SDK was generated with, by name. */
  fun plugins(): List<String> = this.plugins.keys.toList()

  override fun source(kind: String): ((Context, Any?, Map<String, Any?>?) -> BinarySourceBase)? =
    when {
      "stream" == kind && this.plugins["stream"] is Streams ->
        (this.plugins["stream"] as Streams)::source
      "path" == kind && this.plugins["fs"] is Files -> (this.plugins["fs"] as Files)::source
      else -> null
    }

  override fun links(): BinaryDelegate.Links? = indirect()

  private fun indirect(): Indirect? = this.plugins["indirect"] as? Indirect

  override fun spoken(dialect: Any?): BinaryMock.SessionFar? =
    this.plugins[BinarySessions.plugin(dialect)] as? LinkDialect

  override fun parts(): BinaryMock.PartsFar? =
    (this.plugins[BinarySessions.PARTS_PLUGIN] as? Parts)?.far

  fun options(): Map<String, Any?> = this.options

  /** An active plugin by name, or null. */
  fun plugin(name: String): Plugin? = this.plugins[name]

  override fun info(entity: Any, slot: String): Map<String, Any?>? =
    this.infos[entity]?.get(slot)?.let { copy(it) as Map<String, Any?> }

  override fun token(entity: Any, slot: String): Map<String, Any?>? = synchronized(this.tokens) {
    val held = this.tokens[entity]?.get(slot)
    held?.kept?.token?.let { token ->
      copy((token + held.own).filterValues { it != null }) as Map<String, Any?>
    }
  }

  override fun sessionSend(entity: SdkEntity, entctx: Context, def: Map<String, Any?>,
    source: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): SdkEntity =
    this.sessions.send(entity, entctx, def, source, opts, ctrl)

  override fun sessionToken(entity: SdkEntity, entctx: Context, def: Map<String, Any?>):
    Map<String, Any?> = this.sessions.token(entity, entctx, def)

  override fun sessionResume(entity: SdkEntity, entctx: Context, def: Map<String, Any?>,
    token: Any?): SdkEntity = this.sessions.resume(entity, entctx, def, token)

  // The slot's last kept partial, a convenience: the call that kept it also
  // has it on its error.
  private fun keepToken(entity: Any?, slot: String, token: Map<String, Any?>, kept: Kept,
    own: Map<String, Any?>) {
    if (entity == null) return
    synchronized(this.tokens) {
      kept.token = token
      this.tokens.getOrPut(entity) { linkedMapOf() }[slot] = SlotToken(kept, own)
    }
  }

  /**
   * An upload session's token, which its URL alone finds again. One that is
   * `begun`, so of bytes that this call has not sent, gives way to any that is
   * there, which may hold their digest. A holder that no slot has any more is
   * let go as the next session opens.
   */
  internal fun keepSession(entity: Any, slot: String, token: Map<String, Any?>, begun: Boolean) {
    synchronized(this.tokens) {
      val url = token["url"].toString()
      val kept = this.open[url]?.get() ?: Kept().also {
        this.open.values.removeIf { held -> held.get() == null }
        this.open[url] = WeakReference(it)
      }
      val own = listOf("entity", "slot", "match", "completes").associateWith { token[it] }
      keepToken(entity, slot, kept.token.takeIf { begun } ?: token, kept, own)
    }
  }

  internal fun dropSession(url: String) {
    synchronized(this.tokens) { this.open.remove(url)?.get()?.token = null }
  }

  // A call forgets the slot's token only when it is that call's own partial.
  private fun dropToken(entity: Any?, slot: String, part: String?) {
    if (entity == null || part == null) return
    synchronized(this.tokens) {
      val slots = this.tokens[entity] ?: return
      if (part == slots[slot]?.kept?.token?.get("part")) slots.remove(slot)
    }
  }

  private fun copy(v: Any?): Any? = when (v) {
    is Map<*, *> -> v.entries.associateTo(linkedMapOf()) { it.key.toString() to copy(it.value) }
    is List<*> -> v.map { copy(it) }
    else -> v
  }

  // A plain operation that moves bytes is held to the switches too; a
  // transfer of this feature's also gets its headers. By a link, those of the
  // file are the leg's, and this request is only the one that asks for it.
  override fun preRequest(ctx: Context) {
    val way = moves(ctx)
    if (way != null && false == this.options[way]) throw denied(ctx, way)

    val transfer = ctx.transfer
    if (!mine(transfer) || ctx.spec == null) return
    val headers = ctx.spec!!.headers
    for ((name, value) in (transfer!!["session"] as? Map<String, Any?>)?.get("headers")
      as? Map<String, Any?> ?: mapOf()) {
      set(headers, name, value)
    }
    if ("link" == transfer["via"]) {
      (transfer["before"] as (Context) -> Unit)(ctx)
    } else if ("read" == transfer["direction"]) {
      fileHeaders(transfer).forEach { (name, value) -> set(headers, name, value) }
    } else if (transfer["reprDigest"] != null) {
      set(headers, "repr-digest", transfer["reprDigest"])
    }
    transfer["ifMatch"]?.let { set(headers, "if-match", it) }
    transfer["ifNoneMatch"]?.let { set(headers, "if-none-match", it) }
  }

  /** What a request for a file asks of it: a part, unchanged, uncoded. */
  internal fun fileHeaders(transfer: Map<String, Any?>): Map<String, Any?> {
    val headers = linkedMapOf<String, Any?>()
    (transfer["range"] as? Map<String, Any?>)?.let { headers["range"] = rangeHeader(it) }
    if (false != this.options["identity"]) headers["accept-encoding"] = "identity"
    transfer["ifRange"]?.let { headers["if-range"] = it }
    return headers
  }

  override fun preDone(ctx: Context) {
    val transfer = ctx.transfer
    BinarySessions.answer(transfer, ctx.result?.headers)
    this.sessions.done(ctx)
    if (!mine(transfer) || "write" != transfer!!["direction"] || "link" == transfer["via"]) return
    sent(transfer)
    stored(transfer, ctx.result?.status, ctx.result?.headers)
  }

  /** What an upload's answer says of the stored version. */
  internal fun stored(transfer: MutableMap<String, Any?>, status: Int?, headers: Any?) {
    val info = linkedMapOf<String, Any?>("status" to status, "size" to transfer["count"])
    val etag = Response.headerValue(headers, "etag")
    if (etag.isNotEmpty()) info["etag"] = etag
    transfer["status"] = status
    transfer["info"] = info
  }

  override fun bytes(call: BinaryDelegate.Call, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): ByteArray {
    val transfer = read(call, opts, ctrl, null, { _, into ->
      val out = ByteArrayOutputStream()
      object : Sink {
        override fun write(buf: ByteArray, off: Int, len: Int) = out.write(buf, off, len)

        override fun commit() {
          into["bytes"] = out.toByteArray()
        }

        override fun abort() = out.reset()
      }
    }, "memory")
    return transfer["bytes"] as? ByteArray ?: ByteArray(0)
  }

  override fun link(call: BinaryDelegate.Call, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): Map<String, Any?> {
    allowed(call)
    val transfer = transfer(call.slot, call.direction, opts, ctrl)
    indirect()!!.show(this, call, opts, ctrl, transfer)
    return transfer["stated"] as Map<String, Any?>
  }

  override fun stream(call: BinaryDelegate.Call, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): InputStream {
    val plugin = plugin(call, "stream", "stream()") as Streams
    val transfer = read(call, opts, ctrl, null, null, "defer")
    record(call, transfer)
    val chunks = (transfer.remove("chunks") as? InputStream)?.let { reported(call, it) }
      ?: InputStream.nullInputStream()
    return plugin.readable(chunks, transfer)
  }

  override fun pipe(call: BinaryDelegate.Call, sink: Any?, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): Any {
    val plugin = plugin(call, "stream", "pipe()") as Streams
    val target = plugin.sink(call.entctx, sink)
    read(call, opts, ctrl, null, { _, _ -> target }, "sink")
    return call.owner
  }

  override fun save(call: BinaryDelegate.Call, path: Any?, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): Any {
    val plugin = plugin(call, "fs", "save()") as Files
    allowed(call)
    val token = resumeFrom(call, opts)
    val file = plugin.target(call.entctx, path, opts)
    val kept = token?.let { plugin.resumePart(call.entctx, file, it) }
    try {
      var asked = opts
      var resuming: Map<String, Any?>? = null
      if (token != null) {
        val offset = (token["offset"] as Number).toLong()
        asked = LinkedHashMap<String, Any?>(opts ?: mapOf()).also {
          it["range"] = linkedMapOf<String, Any?>("start" to offset,
            "length" to (token["size"] as Number).toLong() - offset)
          it["acceptWhole"] = true
        }
        resuming = linkedMapOf("ifRange" to token["etag"], "resumeFrom" to token)
      }
      read(call, asked, ctrl, resuming, { ctx, _ -> plugin.sink(ctx, file, opts, kept) }, "sink")
    } finally {
      try {
        kept?.close()
      } catch (e: Exception) {
        // Closed as far as it can be.
      }
    }
    return call.owner
  }

  // A save asked to continue a kept partial: its token checked against this
  // call, before any file is touched or request made.
  private fun resumeFrom(call: BinaryDelegate.Call, opts: Map<String, Any?>?): Map<String, Any?>? {
    val given = opts?.get("resume") ?: return null
    val plugin = plugin(call, "resume", "save() with a resume token") as Resumes
    return plugin.check(call.entctx, given, call)
  }

  override fun saveInto(call: BinaryDelegate.Call, dir: Any?, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): Any {
    val plugin = plugin(call, "fs", "saveInto()") as Files
    allowed(call)
    if (opts?.get("resume") != null) {
      throw call.entctx.makeError("binary_resume_invalid", "saveInto() takes no resume token: " +
        "resume with save() and the path the partial belongs to.")
    }
    val into = plugin.directory(call.entctx, dir)
    read(call, opts, ctrl, null, { ctx, transfer ->
      val given = (transfer["info"] as Map<String, Any?>)["name"] as? String
      val name = given ?: safeName(opts?.get("name"))
        ?: throw ctx.makeError("binary_path_refused", "The server gave no usable file name, " +
          "and saveInto() was given none in its name option.")
      // overwrite is the caller's say over the caller's own name only.
      val own = if (given == null) opts
      else LinkedHashMap<String, Any?>(opts ?: mapOf()).also { it["overwrite"] = false }
      val file = try {
        plugin.target(ctx, plugin.inside(ctx, into, name), own)
      } catch (e: SdkError) {
        if (given != null && "binary_exists" == e.code) {
          throw ctx.makeError("binary_exists", "The server named the file \"$name\", and a " +
            "file of that name exists: a name the server gives never replaces a file.")
        }
        throw e
      }
      plugin.sink(ctx, file, own, null)
    }, "sink")
    return call.owner
  }

  override fun put(call: BinaryDelegate.Call, source: Any?, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): Any {
    allowed(call)
    val transfer = transfer(call.slot, call.direction, opts, ctrl)
    if (call.filed != null) {
      indirect()!!.write(this, call, source, opts, ctrl, transfer)
      finish(call, transfer)
      return call.owner
    }
    val size = when (source) {
      is BinarySourceBase -> source.size
      is ByteArray -> source.size.toLong()
      else -> -1L
    }
    transfer["total"] = if (0 <= size) size else null

    opts?.get("digest")?.let { transfer["reprDigest"] = uploadDigest(call, source, it) }

    val data = LinkedHashMap(call.select)
    data["\$body"] = source
    call.run(data, withTransfer(ctrl, transfer))

    sent(transfer)
    finish(call, transfer)
    return call.owner
  }

  // An upload whose body went from memory counts its bytes as sent once the
  // answer arrives, before anything records the count.
  private fun sent(transfer: MutableMap<String, Any?>) {
    if (0 == (transfer["attempt"] as Number).toInt()) {
      transfer["attempt"] = 1
      transfer["count"] = (transfer["total"] as? Number)?.toLong() ?: 0L
    }
  }

  private fun mine(transfer: Map<String, Any?>?): Boolean =
    (transfer?.get("tick") as? Tick)?.owner === this

  private fun set(headers: MutableMap<String, Any?>, name: String, value: Any?) {
    headers.keys.removeIf { name.equals(it, ignoreCase = true) }
    headers[name] = value.toString()
  }

  private fun moves(ctx: Context): String? {
    val response = ctx.point?.get("response") as? Map<String, Any?>
    if ("raw" == response?.get("kind") && true == response["binary"] && ctx.transfer != null) {
      return "read"
    }
    val body = ctx.point?.get("body") as? Map<String, Any?>
    if (("raw" == body?.get("kind") && true == body["binary"]) ||
      ctx.sources?.isNotEmpty() == true) {
      return "write"
    }
    return null
  }

  internal fun denied(ctx: Context, way: String): SdkError = ctx.makeError("binary_denied",
    "This SDK's binary feature is set not to " + (if ("read" == way) "download" else "upload") +
      " bytes (option $way: false).")

  private fun allowed(call: BinaryDelegate.Call) {
    if (false == this.options[call.direction]) throw denied(call.entctx, call.direction)
  }

  /** An active plugin, or the refusal of what needs it. */
  internal fun plugin(call: BinaryDelegate.Call, name: String, what: String): Plugin =
    this.plugins[name] ?: throw call.entctx.makeError("binary_feature_inactive", what +
      " needs the binary feature's $name plugin, which this SDK does not have active.")

  /** A transfer record of this feature's. */
  internal fun transfer(slot: String, direction: String, opts: Map<String, Any?>?,
    ctrl: Map<String, Any?>?): MutableMap<String, Any?> {
    val transfer = linkedMapOf<String, Any?>("slot" to slot, "direction" to direction,
      "count" to 0L, "attempt" to 0)
    for (key in listOf("ifMatch", "ifNoneMatch")) {
      (opts?.get(key) as? String)?.let { transfer[key] = it }
    }
    if ("read" == direction) {
      transfer["ready"] = Transfer.Ready { ctx, method, ask -> ready(ctx, transfer, method, ask) }
    }
    transfer["tick"] = Tick(transfer, ctrl?.get("progress") as? (Map<String, Any?>) -> Unit)
    return transfer
  }

  /**
   * The API answers for a file that is still to be made with status 202 and a
   * time to wait. A GET is then sent again, after `idle` at the latest, and in
   * one call fewer times than `attempts`.
   */
  internal fun ready(ctx: Context, transfer: MutableMap<String, Any?>, method: String,
    ask: () -> Any?): Any? {
    val attempts = BinarySessions.option(this.options["attempts"], BinarySessions.ATTEMPTS)
    while (true) {
      val answer = ask()
      val wait = if (202 != FeatureOptions.fresStatus(answer) || !"GET".equals(method, ignoreCase = true)) -1L
      else Media.retryAfterMs(Response.headerValue(Struct.getprop(answer, "headers", null),
        "retry-after"), System.currentTimeMillis())
      val waits = 1 + ((transfer["waits"] as? Number)?.toInt() ?: 0)
      if (wait < 0 || attempts <= waits) return answer
      transfer["waits"] = waits
      release(answer)
      pause(ctx, wait, ctx.ctrl.signal)
    }
  }

  /** Waits as long as an answer asks, after `idle` at the latest. */
  internal fun pause(ctx: Context, wait: Long, signal: Future<*>?) {
    val idle = Transfer.limits(ctx)[1]
    val ms = minOf(if (0 < idle) minOf(wait, idle) else wait, Int.MAX_VALUE.toLong()).toInt()
    if (FeatureOptions.fwait(null, signal?.let { mapOf("signal" to it) }, ms)) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  private fun withTransfer(ctrl: Map<String, Any?>?, transfer: MutableMap<String, Any?>) =
    LinkedHashMap<String, Any?>(ctrl ?: mapOf()).also { it["transfer"] = transfer }

  private fun read(call: BinaryDelegate.Call, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?,
    resuming: Map<String, Any?>?, sink: ((Context, MutableMap<String, Any?>) -> Sink)?,
    mode: String):
    MutableMap<String, Any?> {
    allowed(call)
    val range = opts?.get("range")
    if (range != null && !validRange(range)) {
      throw call.entctx.makeError("binary_range_invalid", "A range is { start, length } or " +
        "{ last }, in whole bytes, with length and last at least 1.")
    }
    val transfer = transfer(call.slot, call.direction, opts, ctrl)
    if (range != null) transfer["range"] = LinkedHashMap(range as Map<String, Any?>)
    resuming?.let { transfer.putAll(it) }
    transfer["acceptWhole"] = true == opts?.get("acceptWhole")
    transfer["keepPartial"] = true == opts?.get("keepPartial")
    // A stream is handed to the caller: its operation records the exchange,
    // not the reading.
    if ("defer" == mode) transfer["streamed"] = true
    transfer["receive"] = { ctx: Context, response: Response? ->
      receive(ctx, response, transfer, sink, mode)
    }

    if (call.filed != null) indirect()!!.read(this, call, opts, ctrl, transfer)
    else call.run(call.select, withTransfer(ctrl, transfer))

    if ("defer" != mode) finish(call, transfer)
    return transfer
  }

  // The record first, so the last report sees it.
  private fun finish(call: BinaryDelegate.Call, transfer: MutableMap<String, Any?>) {
    record(call, transfer)
    (transfer["tick"] as Tick)(true)
  }

  private fun record(call: BinaryDelegate.Call, transfer: MutableMap<String, Any?>) {
    val info = transfer["info"] as? Map<String, Any?> ?: return
    this.infos.getOrPut(call.owner) { linkedMapOf() }[call.slot] = info
  }

  private fun receive(ctx: Context, response: Response?, transfer: MutableMap<String, Any?>,
    sink: ((Context, MutableMap<String, Any?>) -> Sink)?, mode: String) {
    val expect = try {
      expect(ctx, response, transfer, mode)
    } catch (e: RuntimeException) {
      cancelBody(response)
      throw e
    }

    if ("defer" == mode || sink == null) {
      transfer["chunks"] = verified(ctx, response, transfer, expect)
      return
    }

    val out = try {
      sink(ctx, transfer)
    } catch (e: RuntimeException) {
      cancelBody(response)
      throw e
    }

    // A sink that can be kept is resumed through, where the plugin is.
    val resume = this.plugins["resume"]
    if (resume is Resumes && out is PartSink && response != null) {
      resume.receive(resumeEnv(ctx, transfer), ctx, response, transfer, expect, out)
      return
    }
    val chunks = verified(ctx, response, transfer, expect)
    try {
      val buf = ByteArray(CHUNK)
      var n = chunks.read(buf)
      while (0 <= n) {
        out.write(buf, 0, n)
        n = chunks.read(buf)
      }
      out.commit()
    } catch (e: IOException) {
      out.abort()
      closeQuietly(chunks)
      throw UncheckedIOException(e)
    } catch (e: RuntimeException) {
      out.abort()
      closeQuietly(chunks)
      throw e
    }
  }

  // Built per call from the call's context, so a transfer record never holds
  // the entity.
  private fun resumeEnv(ctx: Context, transfer: MutableMap<String, Any?>): ResumeEnv {
    val digests = this.plugins["digest"] as? Digests
    val far = transfer["owner"] as? BinaryDelegate.Far
    val owner: Any? = far ?: ctx.entity
    val slot = transfer["slot"].toString()
    return ResumeEnv(this.options, digests != null, { algorithm -> digests?.hasher(algorithm) },
      { c, response, t -> expect(c, response, t, "sink") },
      { header -> offeredDigest(header) }, { r -> bodyOf(r) }, { r -> cancelBody(r) },
      if (far != null) "link" else ctx.entity?.name, far?.url,
      copy(ctx.match) as Map<String, Any?>,
      { token -> keepToken(owner, slot, token, Kept(), mapOf()) },
      { part -> dropToken(owner, slot, part) })
  }

  // The checks an answer must pass before a byte of it is taken, and what
  // its body must then add up to.
  private fun expect(ctx: Context, response: Response?, transfer: MutableMap<String, Any?>,
    mode: String): Expect {
    val headers = response?.headers
    val status = response?.status ?: -1
    val info = linkedMapOf<String, Any?>("status" to status)
    transfer["status"] = status
    transfer["info"] = info

    // Only a 200, or a 206 to a range, carries the file; any other answer is
    // its status's error, before a sink exists.
    if (200 != status && 206 != status) {
      val failed = ctx.makeError("request_status", "request: $status: " + (response?.statusText ?: ""))
      failed.status = status
      throw failed
    }

    val type = Transfer.answeredFile(ctx, headers, false != this.options["identity"],
      transfer["media"] as? String)
    val encoded = Transfer.contentCoding(headers).isNotEmpty()
    info["type"] = type

    val etag = Response.headerValue(headers, "etag")
    if (etag.isNotEmpty()) info["etag"] = etag
    dispositionName(Response.headerValue(headers, "content-disposition"))?.let { info["name"] = it }

    val stated = if (encoded) -1L else Transfer.headerInteger(headers, "content-length")
    if (Transfer.UNFIT == stated) {
      throw ctx.makeError("binary_too_large", "response: body declares a length that does not " +
        "fit a safe integer")
    }
    val declared = if (stated < 0) null else stated
    var length = declared

    val range = transfer["range"] as? Map<String, Any?>
    if (206 == status) {
      val answered = Transfer.contentRange(Response.headerValue(headers, "content-range"))
      if (!Transfer.rangeAnswered(range, answered)) {
        if (transfer["resumeFrom"] != null) {
          throw ctx.makeError("binary_resume_invalid", "The resume token does not fit this " +
            "download: the server answered a range other than the rest of the file.")
        }
        throw ctx.makeError("binary_truncated", if (range == null)
          "The server answered part of a file where the whole was asked for."
        else "The server answered a range other than the one asked for (" +
          rangeHeader(range).replace("bytes=", "") + ").")
      }
      length = answered!![1] - answered[0] + 1
      val got = linkedMapOf<String, Any?>("start" to answered[0], "end" to answered[1])
      if (0 <= answered[2]) {
        got["total"] = answered[2]
        info["size"] = answered[2]
      }
      info["range"] = got
    } else if (range != null && true != transfer["acceptWhole"]) {
      throw ctx.makeError("binary_range_ignored", "The server answered the whole file where a " +
        "range was asked for; pass acceptWhole: true to take it.")
    } else if (declared != null) {
      info["size"] = declared
    }

    transfer["total"] = length

    val memory = "memory" == mode
    val max = Transfer.numericOption(Option.option(ctx, Option.OPTION["limit.buffer"]),
      Transfer.numericOption(Option.walk(Schema.optspec, Option.path("limit.buffer")), 16777216L))
    if (memory && length != null && length > max) {
      throw ctx.makeError("binary_too_large", "response: body of $length bytes exceeds " +
        Option.path("limit.buffer") + " ($max bytes)")
    }

    // Of the whole file: what its link states, and a Repr-Digest.
    val whole = 200 == status
    val named = (if (whole) transfer["digest"] as? Pair<String, String?> else null)
      ?: offeredDigest(Response.headerValue(headers, "content-digest"))
      ?: if (whole) offeredDigest(Response.headerValue(headers, "repr-digest")) else null
    // Both digest fields cover the coded bytes (RFC 9530), and a coded answer
    // reaches the SDK decoded: neither can be compared.
    val digest = if (encoded) null else named
    if (digest != null && digest.second == null) {
      throw ctx.makeError("binary_digest_mismatch", "The server's ${digest.first} digest is " +
        "not a base64 value.")
    }
    val require = true == this.options["requireDigest"]
    // A resume's partial answer: the plugin asks for a digest of the whole file.
    val resuming = 206 == status && transfer["resumeFrom"] != null
    if (digest == null && require && !resuming) {
      throw ctx.makeError("binary_digest_required", if (encoded) "The server answered a coded " +
        "file, whose digest cannot be verified, and this SDK requires one (option " +
        Option.featurePath("binary", "requireDigest") + ")." else "The server offered no SHA-256 " +
        "or SHA-512 digest, and this SDK requires one (option " +
        Option.featurePath("binary", "requireDigest") + ").")
    }
    if (encoded && named?.second != null) {
      info["digest"] = linkedMapOf<String, Any?>("algorithm" to named.first, "verified" to false,
        "reason" to "coded")
    }
    if (digest != null) {
      if (this.plugins["digest"] == null && require) {
        throw ctx.makeError("binary_feature_inactive", "A digest cannot be verified without the " +
          "binary feature's digest plugin, which this SDK does not have active.")
      }
      info["digest"] = linkedMapOf<String, Any?>("algorithm" to digest.first, "verified" to false)
    }

    val cap = if (memory) max else if (length == null)
      Transfer.numericOption(this.options["maxBytes"], 1073741824L) else null
    return Expect(length, cap,
      if (memory) Option.path("limit.buffer") else Option.featurePath("binary", "maxBytes"),
      if (this.plugins["digest"] == null) null else digest?.let { it.first to it.second!! }, encoded)
  }

  // The body's chunks, counted and hashed as they pass; the last read fails
  // when the count or the digest is not what the answer declared, and a read
  // after the caller's signal fails request_aborted.
  private fun verified(ctx: Context, response: Response?, transfer: MutableMap<String, Any?>,
    expect: Expect): InputStream {
    val hasher = expect.digest?.let { (this.plugins["digest"] as Digests).hasher(it.first) }
    val body = bodyOf(response)
    val tick = transfer["tick"] as Tick
    val ctrl = ctx.ctrl
    transfer["attempt"] = (transfer["attempt"] as Number).toInt() + 1
    transfer["count"] = 0L

    return object : InputStream() {
      private var done = false

      override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n < 0) -1 else one[0].toInt() and 0xff
      }

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        if (this.done) return -1
        val n = try {
          body.read(buf, off, len)
        } catch (e: Exception) {
          this.done = true
          closeQuietly(body)
          throw Transfer.bodyFailure(ctx, e, (transfer["count"] as Number).toLong(), expect.length)
        }
        if (n < 0) {
          this.done = true
          close()
          finished()
          return -1
        }
        val count = (transfer["count"] as Number).toLong() + n
        transfer["count"] = count
        Transfer.lengthFailure(ctx, count, expect.length, false)?.let { fail(it) }
        if (expect.cap != null && expect.cap < count) {
          fail(ctx.makeError("binary_too_large", "response: body is longer than " +
            "${expect.capName} (${expect.cap} bytes)"))
        }
        hasher?.update(buf, off, n)
        tick(false)
        if (ctrl.cancelled) {
          fail(ctx.makeError("request_aborted", "The request was cancelled."))
        }
        return n
      }

      private fun fail(e: SdkError): Nothing {
        this.done = true
        closeQuietly(body)
        throw e
      }

      private fun finished() {
        Transfer.lengthFailure(ctx, (transfer["count"] as Number).toLong(), expect.length, true)
          ?.let { throw it }
        if (hasher != null) {
          if (hasher.digest() != expect.digest!!.second) {
            throw ctx.makeError("binary_digest_mismatch", "The file does not match its " +
              "${expect.digest.first} digest.")
          }
          ((transfer["info"] as Map<String, Any?>)["digest"] as MutableMap<String, Any?>)["verified"] =
            true
        }
      }

      override fun close() = closeQuietly(body)
    }
  }

  private fun uploadDigest(call: BinaryDelegate.Call, source: Any?, algorithm: Any): String {
    val plugin = plugin(call, "digest", "put() with a digest") as Digests
    val ctx = call.entctx
    if (algorithm !in DIGESTS) {
      throw ctx.makeError("binary_source_refused", "A digest is sha-256 or sha-512.")
    }
    val src = Sources.asSource(source)
    if (src == null || !src.replayable) {
      throw ctx.makeError("binary_source_refused", "A digest is sent only for a source that can " +
        "be read twice: bytes or a file.")
    }
    val hasher = plugin.hasher(algorithm as String)
    src.open(ctx).use { input ->
      val buf = ByteArray(CHUNK)
      var n = input.read(buf)
      while (0 <= n) {
        hasher.update(buf, 0, n)
        n = input.read(buf)
      }
    }
    return "$algorithm=:" + hasher.digest() + ":"
  }

  companion object {

    private fun closeQuietly(body: Any?) {
      if (body is Closeable) {
        try {
          body.close()
        } catch (e: IOException) {
          // Nothing more is read from it either way.
        }
      }
    }

    private fun cancelBody(response: Response?) {
      closeQuietly(response?.stream)
      if (response?.body !== response?.stream) closeQuietly(response?.body)
    }

    // Every chunk of a response body: from its reader where it has one.
    private fun bodyOf(response: Response?): InputStream = when (val stream = response?.stream) {
      is InputStream -> stream
      else -> when (val body = response?.body) {
        is InputStream -> body
        is ByteArray -> ByteArrayInputStream(body)
        null -> ByteArrayInputStream(ByteArray(0))
        else -> ByteArrayInputStream(body.toString().toByteArray(Charsets.UTF_8))
      }
    }

    // Controls (C0, C1), line and paragraph separators, format characters (the
    // bidirectional and zero-width ones among them), and the characters a file
    // system reserves.
    private val UNSAFE_NAME = Regex("[\\u0000-\\u001f\\u007f-\\u009f\\u2028\\u2029\\p{Cf}:*?\"<>|]")

    // The name a server gives a file, made safe to join to a directory: its base
    // name, without control or reserved characters, never a dotfile, `.` or `..`.
    fun safeName(name: Any?): String? {
      if (name !is String) return null
      var base = name.substring(maxOf(name.lastIndexOf('/'), name.lastIndexOf('\\')) + 1)
        .replace(UNSAFE_NAME, "")
        .replace(Regex("^\\.+"), "")
        .replace(Regex("[. ]+$"), "")
      if (base.replace(Regex("(?U)[\\s.]"), "").isEmpty()) return null
      if (Regex("^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\.|$)", RegexOption.IGNORE_CASE)
          .containsMatchIn(base)) {
        base = "_$base"
      }
      return Sources.cutUtf8(base, 255)
    }

    // The parameters after a Content-Disposition type, by lowercased name: each
    // value a token or a quoted string, so a quoted value never holds a
    // parameter. The first of a repeated name counts.
    fun dispositionParams(header: String): Map<String, String> {
      val params = linkedMapOf<String, String>()
      var at = header.indexOf(';')
      while (0 <= at) {
        val eq = header.indexOf('=', at + 1)
        val semi = header.indexOf(';', at + 1)
        if (eq < 0) break
        if (0 <= semi && semi < eq) {
          at = semi
          continue
        }
        val name = header.substring(at + 1, eq).trim().lowercase()
        var i = eq + 1
        while (i < header.length && (' ' == header[i] || '\t' == header[i])) i++
        val value = StringBuilder()
        if (i < header.length && '"' == header[i]) {
          i++
          while (i < header.length && '"' != header[i]) {
            if ('\\' == header[i] && i + 1 < header.length) i++
            value.append(header[i])
            i++
          }
          at = header.indexOf(';', i)
        } else {
          at = header.indexOf(';', i)
          value.append(header.substring(minOf(i, header.length),
            if (at < 0) header.length else at).trim())
        }
        params.putIfAbsent(name, value.toString())
      }
      return params
    }

    // RFC 6266: an extended `filename*` wins over a plain `filename`.
    fun dispositionName(header: String): String? {
      val params = dispositionParams(header)
      Regex("^utf-8'[^']*'(.*)$", RegexOption.IGNORE_CASE).matchEntire(params["filename*"] ?: "")
        ?.let { m -> percentDecode(m.groupValues[1])?.let { return safeName(it) } }
      return safeName(params["filename"])
    }

    // Strict UTF-8: a bad escape or a byte sequence that is not UTF-8 is null.
    private fun percentDecode(text: String): String? {
      val out = ByteArrayOutputStream()
      var i = 0
      while (i < text.length) {
        val c = text[i]
        if ('%' == c) {
          if (text.length < i + 3 || !text.substring(i + 1, i + 3).matches(Regex("[0-9A-Fa-f]{2}"))) {
            return null
          }
          out.write(text.substring(i + 1, i + 3).toInt(16))
          i += 3
        } else {
          out.writeBytes(c.toString().toByteArray(Charsets.UTF_8))
          i++
        }
      }
      return try {
        Charsets.UTF_8.newDecoder()
          .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
          .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
          .decode(java.nio.ByteBuffer.wrap(out.toByteArray())).toString()
      } catch (e: java.nio.charset.CharacterCodingException) {
        null
      }
    }

    private val DIGEST_VALUE = Regex(
      "^:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$")

    // Digest fields: the strongest SHA-2 digest offered, as (algorithm, base64).
    // An offered SHA-2 value that is not `:<base64>:` fails closed: it is
    // answered as (algorithm, null), never as no digest. The last of a
    // repeated key counts.
    fun offeredDigest(header: String): Pair<String, String?>? {
      val found = linkedMapOf<String, String>()
      for (item in header.split(",")) {
        Regex("^\\s*([a-z0-9-]+)\\s*=\\s*(.*?)\\s*$", RegexOption.IGNORE_CASE)
          .matchEntire(item)?.let { found[it.groupValues[1].lowercase()] = it.groupValues[2] }
      }
      DIGESTS.firstOrNull { found.containsKey(it) && !DIGEST_VALUE.matches(found[it]!!) }
        ?.let { return it to null }
      return DIGESTS.firstOrNull { found.containsKey(it) }
        ?.let { it to found[it]!!.let { v -> v.substring(1, v.length - 1) } }
    }

    // A stream's read failure, once coded, is the SDK's error with its prefix.
    private fun reported(call: BinaryDelegate.Call, chunks: InputStream): InputStream {
      val prefix = "ProjectNameSDK: " + call.op + ": "
      return object : InputStream() {
        override fun read(): Int {
          val one = ByteArray(1)
          val n = read(one, 0, 1)
          return if (n < 0) -1 else one[0].toInt() and 0xff
        }

        override fun read(buf: ByteArray, off: Int, len: Int): Int {
          try {
            return chunks.read(buf, off, len)
          } catch (e: SdkError) {
            if (!e.msg.startsWith(prefix)) e.msg = prefix + e.msg
            throw e
          }
        }

        override fun close() = chunks.close()
      }
    }

    private fun rangeHeader(range: Map<String, Any?>): String {
      range["last"]?.let { return "bytes=-" + (it as Number).toLong() }
      val start = (range["start"] as Number).toLong()
      return "bytes=$start-" + (start + (range["length"] as Number).toLong() - 1)
    }

    private fun whole(n: Any?, min: Long): Boolean = when (n) {
      is Int, is Long, is Short -> min <= (n as Number).toLong()
      is Double, is Float -> {
        val d = (n as Number).toDouble()
        Math.floor(d) == d && Math.abs(d) <= 9007199254740991.0 && min <= d
      }
      else -> false
    }

    private fun validRange(given: Any?): Boolean {
      val range = given as? Map<String, Any?> ?: return false
      return (whole(range["last"], 1) && range["start"] == null && range["length"] == null) ||
        (whole(range["start"], 0) && whole(range["length"], 1) && range["last"] == null &&
          (range["start"] as Number).toDouble() <=
          9007199254740991.0 - (range["length"] as Number).toDouble() + 1)
    }
  }
}
