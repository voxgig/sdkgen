@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary.plugin.session_parts

import java.io.IOException
import java.io.UncheckedIOException
import java.util.concurrent.Future

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinaryMock
import KOTLINPACKAGE.core.BinarySource
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Heard
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.feature.binary.SessionState
import KOTLINPACKAGE.feature.binary.SourceCursor
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Filed
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.callArgs
import KOTLINPACKAGE.utility.declaredArgs
import KOTLINPACKAGE.utility.plain
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.wireText

private const val MAX_BUFFER = 16777216L

// What one array can hold, whatever the option says.
private const val ARRAY_MAX = Int.MAX_VALUE - 8L

// The answers after which the same request can succeed, beside a 5xx and none.
private val PASSING = listOf(408, 425, 429)

// The refusals of a completion that no list of parts explains.
private val UNEXPLAINED = listOf(401, 403, 404, 410)

private val WRITES = listOf("create", "update", "patch")

private val HASHES = listOf("md5", "sha1", "sha256", "sha512")

// The values that the model names in braces. One alone is sent as the number it is.
private val BRACES = Regex("\\{(\\w+)(:hex)?\\}")
private val LONE = Regex("\\{(number|offset|size)\\}")

private val ARGUMENTS = listOf("params", "query", "header", "cookie")

private val DIGITS = Regex("[0-9]+")

private val WEAK = Regex("^W/")
private val QUOTED = Regex("^\"(.*)\"\\z")

// One operation of a session, as the generated config resolves it.
private class Op(val role: String, val op: String, val entity: String? = null,
  val action: String? = null, val args: List<String> = listOf(),
  val fields: Map<String, Any?> = mapOf(), val text: List<String> = listOf()) {

  val select: Map<String, Any?>
    get() = if (this.action == null) mapOf() else mapOf("\$action" to this.action)
}

// What the braces stand for: of one part, or of the whole file.
private class Values(val plain: Map<String, Any?>, val sums: Map<String, BinaryFeature.Checksum>) {
  fun filled(text: String): Any? {
    LONE.matchEntire(text)?.let { return this.plain[it.groupValues[1]] }
    return BRACES.replace(text) { found ->
      val (name, hex) = found.destructured
      if (name in HASHES) this.sums.getValue(name).digest(hex.isNotEmpty())
      else this.plain[name].toString()
    }
  }
}

private fun scalar(value: Any?): Boolean = value is String || value is Number || value is Boolean

private fun asMap(value: Any?): Map<String, Any?> = value as? Map<String, Any?> ?: mapOf()

private fun asList(value: Any?): List<Any?> = value as? List<Any?> ?: listOf()

private fun counted(value: Any?): Long? = BinarySessions.wholeOf(
  if (value is String && DIGITS.matches(value)) value.toLongOrNull() else value)

private fun braced(text: Any?): Boolean = BRACES.containsMatchIn(text.toString())

private fun hashesIn(texts: List<String>): List<String> {
  val names = texts.flatMap { text -> BRACES.findAll(text).map { it.groupValues[1] }.toList() }
  return HASHES.filter { it in names }
}

private fun textsOf(item: Any?): List<String> = when (item) {
  is String -> listOf(item)
  is List<*> -> item.filterIsInstance<String>()
  else -> asMap(item).values.filterIsInstance<String>()
}

// The paths of the values that operations take from the session's record.
private fun recordPaths(ops: List<Op>): List<String> =
  ops.flatMap { textsOf(it.fields) }.filter { !braced(it) }

// The size of the parts that an upload has begun with, which the rest of it keeps.
private fun begun(state: SessionState): Long? =
  if (state.resumed || 0 < (state.offset ?: 0L)) state.part else null

private fun statusOf(err: RuntimeException): Int = (err as? SdkError)?.status ?: -1

// Whether another request can be answered otherwise: none answered this one, or
// its answer says so.
private fun passing(err: RuntimeException): Boolean {
  val status = statusOf(err)
  return status in PASSING || 500 <= status || (status < 300 && !BinarySessions.refusal(err))
}

private fun ceilDiv(value: Long, by: Long): Long = value / by + (if (0L == value % by) 0 else 1)

// A value as it is compared: an entity tag without its quotes or its mark as weak.
private fun compared(value: Any?): String =
  if (value is Map<*, *> || value is List<*>) Struct.jsonify(value, mapOf("indent" to 0))
  else wireText(value).replaceFirst(WEAK, "").replaceFirst(QUOTED, "$1")

private fun valuesIn(record: Any?): List<String> {
  val values: Collection<Any?> = record as? List<Any?> ?: asMap(record).values
  return values.flatMap { listOf(compared(it)) + if (it is Map<*, *>) valuesIn(it) else listOf() }
}

// Whether a record of the API's own list is of the part that an entry names.
private fun lists(record: Any?, entry: Any?): Boolean {
  val values = valuesIn(record)
  if (entry !is Map<*, *>) return compared(entry) in values
  return entry.all { (name, value) ->
    val stated = Struct.getprop(record, name, null)
    value == null || (if (stated == null) compared(value) in values else compared(stated) == compared(value))
  }
}

// An entity as the upload's operations see it.
private class Upload(val entity: SdkEntity, val ctx: Context) {
  private val fact: Any? = Struct.getpath(ctx.config, listOf("entity", entity.name))
  private val id: Any? = Struct.getprop(this.fact, "id", null)

  val session = asMap(Struct.getprop(this.fact, "session", null))

  // The entity's key: its name in a match, and its field in a record.
  val name: String = named("name") ?: "id"
  val field: String = named("field") ?: this.name

  private fun named(which: String): String? =
    (Struct.getprop(this.id, which, null) as? String)?.ifEmpty { null }

  /** The operation that has this role in the upload, else null. */
  fun op(role: String): Op? = asMap(this.session[role]).takeIf { it.isNotEmpty() }?.let {
    Op(role, it["op"] as String, it["entity"] as? String, it["action"] as? String,
      textsOf(it["args"]), asMap(it["fields"]), textsOf(it["text"]))
  }

  private fun pointsOf(op: Op): List<Map<String, Any?>> = asList(Struct.getpath(this.ctx.config,
    listOf("entity", op.entity ?: this.entity.name, "op", op.op, "points"))).map { asMap(it) }

  // The arguments of an operation's endpoints.
  private fun argsOf(op: Op): List<Any?> =
    pointsOf(op).filter { op.action == asMap(it["select"])["\$action"] }
      .flatMap { point -> ARGUMENTS.flatMap { declaredArgs(point, it) } }

  /** The plain load of the entity, with those of its arguments that are kept. */
  fun load(keeps: (Any?) -> Boolean): Op = Op("load", "load",
    args = argsOf(Op("load", "load")).filter(keeps).map { Struct.getprop(it, "name", null) as String })

  /** The operations of an upload, and the plain load of its entity with what that requires. */
  fun operations(): List<Op> = listOf("part", "complete", "abort", "held").mapNotNull { op(it) } +
    load { true == Struct.getprop(it, "reqd", null) }

  /** The key of the record that an entity stands for, which its match names first. */
  fun key(): Any? = listOf(Struct.getprop(this.entity.heldMatch(), this.name, null),
    Struct.getprop(this.entity.heldData(), this.field, null)).map { plain(it) }.find { scalar(it) }

  // The record that an entity holds, unless its match names another.
  private fun record(): Any? = this.entity.heldData().takeIf { record ->
    val key = Struct.getprop(record, this.field, null)
    !scalar(key) || wireText(key) == wireText(key())
  }

  /**
   * The value at a path of the session's record, from the entity or else from what a
   * load told. A token holds each under the whole of its path.
   */
  fun value(path: String, told: Any?): Any? = (if (path == this.field) key() else null)
    ?: listOf(record(), told).firstNotNullOfOrNull {
      Struct.getprop(it, path, null) ?: BinarySessions.valueAt(path, it, null)
    }

  /** The size of each part that the API fixes, by a number or in the session's record. */
  fun fixed(told: Any?): Long? {
    val part = asMap(this.session["size"])["part"]
    return counted(if (part is String) value(part, told) else part)?.takeIf { 1 <= it }
  }

  /** Whether a call must give an argument, for each endpoint that takes one of that name. */
  fun named(op: Op, name: String): List<Boolean> =
    argsOf(op).filter { name == Struct.getprop(it, "name", null) }
      .map { true == Struct.getprop(it, "reqd", null) }

  /**
   * What the caller gave for an argument that the session leaves open. One that the
   * operation requires can also stand in the record, or in what opened the upload.
   */
  fun arg(state: SessionState, op: Op, name: String): Any? {
    if (name == this.name) return key()
    val given = Struct.getprop(this.entity.heldMatch(), name, null)
      ?: Struct.getprop(state.given, name, null)
    val required = named(op, name)
    if (given != null || !(required.isEmpty() || true in required)) return given
    return Struct.getprop(record(), name, null) ?: Struct.getprop(state.sent, name, null)
  }

  /** A record without its link, which is a secret that no receipt holds. */
  fun unlinked(op: Op, record: Any?): Any? {
    val out = Struct.clone(record)
    val paths = pointsOf(op).flatMap { asList(it["links"]) }.flatMap { fact ->
      listOf("url", "expires", "method", "fields", "digest").map { Struct.getprop(fact, it, null) } +
        textsOf(Struct.getprop(fact, "headers", null))
    }
    for (path in paths.filterIsInstance<String>()) {
      val at = if ("." in path) Struct.getpath(out, path.substringBeforeLast(".")) else out
      (at as? MutableMap<String, Any?>)?.remove(path.substringAfterLast("."))
    }
    return out
  }

  /** An instance that runs an operation in the entity's place. */
  fun instance(op: Op): SdkEntity = if (op.entity == null) BinarySessions.copyOf(this.entity)
  else (this.entity as BinaryDelegate.SessionEntity).sessionEntity(op.entity)!!
}

private class PartsWay(private val to: BinaryFeature.Sending) : BinarySessions.Way {
  override val ctx: Context = to.ctx

  override val call: String = "send()"

  override val signals: Boolean = true

  private val feature = to.feature
  private val state = to.state
  private val upload = Upload(to.entity, to.ctx)
  private val part: Op = this.upload.op("part")!!
  private val complete: Op? = this.upload.op("complete")
  private val bytes = asMap(asMap(this.upload.session["part"])["bytes"])
  private val first = counted(asMap(this.upload.session["part"])["first"]) ?: 1L
  private val buffer = minOf(ARRAY_MAX,
    Transfer.numericOption(Option.option(to.ctx, Option.OPTION["limit.buffer"]), MAX_BUFFER))
  private var size = 0L

  // The session's record as a load told it, for what the entity does not hold.
  private var record: Any? = null
  private var ready = false

  // The hashes of the whole file, once the first append has begun them.
  private var sums: Map<String, BinaryFeature.Checksum>? = null
  private var heard = Heard()
  private var failures = 0
  private var emptied = false
  private var last: SdkEntity? = null

  // The parts that the API does not hold, and those of them that are still to go again.
  private var lacked = listOf<Long>()
  private val owed = ArrayDeque<Int>()

  private fun stated(name: String): Any? = asMap(this.upload.session["complete"])[name]

  private fun sizes(name: String): Any? = asMap(this.upload.session["size"])[name]

  private fun held(): Long = this.state.offset ?: 0L

  // How far the SDK itself has counted: no request asks the API for it.
  override fun offset(): BinarySessions.Read {
    if (!this.ready) {
      plugins()
      reach(recordPaths(listOfNotNull(this.part, this.complete)) +
        (if (begun(this.state) == null) textsOf(sizes("part")) else listOf()) +
        (if (this.to.source.size < 0 && this.state.size == null) textsOf(sizes("total")) else listOf()))
      this.ready = true
    }
    val total = (sizes("total") as? String)?.let { this.upload.value(it, this.record) }
    return BinarySessions.Read(held(), counted(total), null, null, true)
  }

  // The size of each part but the last: the token's, the one that the API fixes, or
  // one that its limits allow.
  override fun cut(size: Long, chunk: Long): Long {
    val part = begun(this.state) ?: this.upload.fixed(this.record) ?: chosen(size, chunk)
    if (this.buffer < minOf(part, size - held()) && !this.to.source.replayable) {
      throw this.ctx.makeError("binary_source_refused", "A stream is sent in parts that " +
        Option.path("limit.buffer") + " (" + this.buffer + " bytes) can hold, and each of this " +
        "upload has " + part + ": raise it, or give a source that can be read again (bytes " +
        "or a file).")
    }
    if (0L == size && statedOfPart().any { "{range}" in it }) {
      throw this.ctx.makeError("binary_source_refused", "This upload states the range of each " +
        "part, and an empty file has none.")
    }
    this.size = size
    this.state.part = part
    return part
  }

  override fun append(cursor: SourceCursor, offset: Long, length: Long, last: Boolean):
    BinarySessions.Said {
    this.heard = Heard()
    try {
      sum(cursor, offset)
      if (0 < length || (0L == this.size && !this.emptied && this.state.parts.isNullOrEmpty())) {
        send(cursor, Math.toIntExact(offset / this.state.part!!))
      } else if (!cursor.again(offset)) cursor.hold(this.ctx, offset, 0)
      if (last) finish(cursor)
    } catch (err: RuntimeException) {
      return failed(err)
    }
    return BinarySessions.Said(offset + length, last, null, null)
  }

  // A failure that another request can mend goes to the loop, as does a session that
  // is gone. Any other ends the call, and the token stays as good as it was.
  private fun failed(err: RuntimeException): BinarySessions.Said {
    val link = true == (err as? SdkError)?.code?.startsWith("binary_link_")
    if (!this.heard.sent || !(passing(err) || (!link && statusOf(err) in listOf(404, 410)))) throw err
    this.failures++
    return BinarySessions.Said(-1, null, err, answered("retry-after"))
  }

  private fun answered(name: String): String? = this.heard.headers?.get(name)

  // What the model says of one part, to its own operation and to the completion.
  private fun statedOfPart(): List<String> = textsOf(this.part.fields) + textsOf(stated("item"))

  private fun plugins() {
    val call = BinaryDelegate.Call(this.upload.entity, null, this.ctx, "", this.part.op, mapOf(), "write")
    if (hashesIn(statedOfPart() + textsOf(stated("fields"))).isNotEmpty()) {
      this.feature.plugin(call, "digest", "An upload in parts that states a hash")
    }
    if ("link" == this.bytes["kind"]) {
      this.feature.plugin(call, "indirect", "An upload whose parts go to a link")
    }
  }

  // Loads the session once where the entity lacks one of these values.
  private fun reach(paths: List<String>) {
    if (true == this.upload.session["loads"] && paths.any { this.upload.value(it, null) == null }) {
      val load = this.upload.load { true }
      this.record = (ask(load, args(load, null), control()) as SdkEntity).heldData()
    }
  }

  private fun chosen(size: Long, chunk: Long): Long {
    val limit = { name: String -> counted(sizes(name)) }
    val max = limit("max") ?: Long.MAX_VALUE
    val multiple = limit("multiple") ?: 1L
    val least = multiple * ceilDiv(
      maxOf(limit("min") ?: 1L, ceilDiv(size, limit("count") ?: Long.MAX_VALUE), 1L), multiple)
    val most = multiple * (max / multiple)
    if (least <= most) return minOf(most, maxOf(least, chunk - chunk % multiple))
    if (size <= max) return maxOf(size, 1L)
    val limits = listOf(Triple("min", "at least ", " bytes"), Triple("max", "at most ", " bytes"),
      Triple("multiple", "a multiple of ", " bytes"), Triple("count", "at most ", " of them"))
      .mapNotNull { (name, before, after) -> limit(name)?.let { before + it + after } }
    throw this.ctx.makeError("binary_source_refused", "No size of a part suits a file of $size " +
      "bytes here: this upload takes parts of " + limits.joinToString(", ") + ".")
  }

  private fun checksums(names: List<String>): Map<String, BinaryFeature.Checksum> =
    names.associateWith { (this.feature.plugin("digest") as BinaryFeature.Digests).checksum(it) }

  // Begins the hashes of the whole file, of which another call can have sent the first parts.
  private fun sum(cursor: SourceCursor, offset: Long) {
    if (this.sums != null) return
    val sums = checksums(hashesIn(textsOf(stated("fields"))))
    this.sums = sums
    cursor.taps.addAll(sums.values)
    if (sums.isNotEmpty() && 0 < offset) through(cursor.slice(0, offset), listOf())
  }

  private fun through(source: BinarySourceBase, sums: Collection<BinaryFeature.Hasher>) {
    val buf = ByteArray(65536)
    try {
      source.open(this.ctx).use { input ->
        var n = input.read(buf)
        while (0 <= n) {
          for (sum in sums) sum.update(buf, 0, n)
          n = input.read(buf)
        }
      }
    } catch (err: IOException) {
      throw UncheckedIOException(err.message, err)
    }
  }

  // Sends one part, from memory where it fits there. What it counts as it lands is
  // set at once, so that a token taken at any time is whole.
  private fun send(cursor: SourceCursor, index: Int) {
    val source = this.to.source
    val step = this.state.part!!
    val offset = index * step
    val size = minOf(step, this.size - offset)
    val end = offset + size
    val number = this.first + index
    this.heard = Heard()
    val piece = if (size <= this.buffer) BinarySource(cursor.hold(this.ctx, offset, size), source.name, source.type)
    else cursor.slice(offset, size)
    val sums = checksums(hashesIn(statedOfPart()))
    if (sums.isNotEmpty()) through(piece, sums.values)
    val values = Values(mapOf("number" to number, "offset" to offset, "size" to size,
      "range" to "bytes $offset-${end - 1}/${this.size}"), sums)
    val transfer = this.to.transfer
    transfer.putAll(mapOf("part" to number, "count" to held(), "total" to this.size,
      "attempt" to 1 + this.failures))
    (transfer["tick"] as BodyPlan.Tick)(true)

    val told = ask(this.part, args(this.part, values), control(), piece, index)
    val entry = if (stated("list") == null) null else entry(values)
    val sha256 = if (held() < end) cursor.settled(this.ctx, end) else null
    synchronized(this.state) {
      if (held() < end) {
        this.state.offset = end
        this.state.sha256 = sha256
      }
      if (entry != null) {
        val parts = this.state.parts.orEmpty().toMutableList()
        while (parts.size <= index) parts.add(null)
        parts[index] = entry
        this.state.parts = parts
      }
    }
    transfer.remove("part")
    this.last = told
    this.emptied = 0L == this.size
  }

  // What the completion will list of the part that has just been answered.
  private fun entry(values: Values): Any? {
    val record = this.heard.record
    val lacks = { what: String -> BinarySessions.conflict(this.ctx, "answered part " +
      values.plain["number"] + " without " + what + ", which the completion lists") }
    val at = { path: Any? ->
      (if (braced(path)) values.filled(path.toString())
      else BinarySessions.valueAt(path, record, this.heard.headers)) ?: throw lacks("its $path")
    }
    return when (val item = stated("item")) {
      is String -> at(item)
      is Map<*, *> -> item.entries.associateTo(linkedMapOf<String, Any?>()) { it.key.toString() to at(it.value) }
      else -> this.upload.unlinked(this.part, record ?: throw lacks("a record"))
    }
  }

  // What an operation is given: what found the upload, then what the model names.
  private fun args(op: Op, values: Values?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    op.args.forEach { out[it] = this.upload.arg(this.state, op, it) }
    for ((name, stated) in op.fields) {
      val text = stated.toString()
      val value = if (values != null && braced(text)) values.filled(text)
      else this.upload.value(text, this.record)
      out[name] = if (value != null && name in op.text) wireText(value) else value
    }
    out.values.removeAll { it == null }
    return out
  }

  // The entity that the operation made, or the list that it answered.
  private fun ask(op: Op, args: Map<String, Any?>, control: MutableMap<String, Any?>): Any {
    val told = told(op, 0, control)
    return BinaryDelegate.run(told, op.op, LinkedHashMap(args + op.select), control) as? List<*> ?: told
  }

  private fun ask(op: Op, args: Map<String, Any?>, control: MutableMap<String, Any?>,
    piece: BinarySourceBase, index: Int): SdkEntity {
    val told = told(op, index, control)
    val transfer = this.feature.transfer("", "write", null, null)
    transfer["total"] = piece.size
    if ("link" == this.bytes["kind"]) {
      val filed = Filed(if (op.op in WRITES) op.op else "update", op.action)
      (this.feature.plugin("indirect") as BinaryFeature.Indirect).write(this.feature,
        BinaryDelegate.Call(told, null, this.ctx, this.bytes["slot"] as String, op.op, op.select,
          "write", filed, true), piece, mapOf("args" to args), control, transfer)
      return told
    }
    val given = LinkedHashMap(args + op.select)
    given[if ("raw" == this.bytes["kind"]) Media.RAW_BODY else this.bytes["field"] as String] = piece
    BinaryDelegate.run(told, op.op, given, LinkedHashMap(control + ("transfer" to transfer)))
    return told
  }

  // The instance that runs an operation of the upload, which the caller's entity
  // learns nothing from, and whose answer is heard.
  private fun told(op: Op, index: Int, control: Map<String, Any?>): SdkEntity {
    this.heard = control["heard"] as Heard
    this.heard.of = Heard.Of(this.upload.entity.name, this.upload.key(), op.role, index, count())
    return this.upload.instance(op)
  }

  // How many parts the file has. An empty one is a part.
  private fun count(): Long = this.state.part?.let { maxOf(1L, ceilDiv(this.size, it)) } ?: 1L

  private fun control(): MutableMap<String, Any?> {
    val ctrl = this.to.ctrl
    val out = BinarySessions.innerCtrl(this.ctx, ctrl)
    out.remove("paging")
    out["throw"] = true
    out["heard"] = Heard()
    ctrl?.get("explain")?.let { out["explain"] = it }
    return out
  }

  // The end of the upload: its completion where it has one, else its last part.
  private fun finish(cursor: SourceCursor) {
    val complete = this.complete
    var told = if (complete == null) this.last else null
    while (complete != null && told == null) {
      while (this.owed.isNotEmpty()) {
        send(cursor, this.owed.first())
        this.owed.removeFirst()
      }
      try {
        told = completed(complete)
      } catch (err: RuntimeException) {
        lack(cursor, err)
      }
    }
    val entity = this.upload.entity
    if ((complete ?: this.part).entity != null) {
      this.state.answer = if (complete == null) null else told
    } else if (told != null) {
      val match = LinkedHashMap(asMap(entity.heldMatch()))
      this.upload.key()?.let { match[this.upload.name] = it }
      entity.hold(told.heldData(), match)
    }
    this.state.answered = true
  }

  // An API that still puts the parts together says when to ask again.
  private fun completed(complete: Op): SdkEntity {
    val attempts = BinarySessions.option(asMap(this.feature.options()["session"])["attempts"],
      BinarySessions.ATTEMPTS)
    val args = args(complete, Values(mapOf("size" to this.size), this.sums!!))
    stated("list")?.let { args[it.toString()] = this.state.parts ?: listOf<Any?>() }
    var asked = 1L
    while (true) {
      val told = ask(complete, args, control()) as SdkEntity
      val after = answered("retry-after")
      val wait = if (202 != this.heard.status || after == null) -1L
      else Media.retryAfterMs(after, System.currentTimeMillis())
      if (wait < 0) return told
      if (attempts <= asked) {
        throw BinarySessions.conflict(this.ctx, "holds every part, and the API still works on " +
          "them: send again later, with the token, to ask it once more")
          .also { it.status = this.heard.status }
      }
      asked++
      pause(wait)
    }
  }

  // A call that was given up on meanwhile says so in its next request.
  private fun pause(wait: Long) {
    try {
      this.feature.pause(this.ctx, wait, this.to.ctrl?.get("signal") as? Future<*>)
    } catch (err: SdkError) {
      // The request that comes next says so.
    }
  }

  // A completion that was refused goes again after the parts that the API's own list
  // lacks. Without one, or where it lacks none, the refusal stands.
  private fun lack(cursor: SourceCursor, refusal: RuntimeException) {
    val held = this.upload.op("held")
    val heard = this.heard
    val status = statusOf(refusal)
    if (status !in 400..499 || passing(refusal) || status in UNEXPLAINED) throw refusal
    if (this.lacked.isNotEmpty()) throw incomplete(refusal, "also after they were sent again")
    if (held == null) throw refusal
    val records = try {
      listed(held)
    } catch (err: RuntimeException) {
      if (this.heard.sent && passing(err)) throw err
      this.heard = heard
      throw refusal
    }
    this.heard = heard
    val lacked = (0 until Math.toIntExact(count())).filter { index ->
      val entry = if (stated("list") == null) this.first + index else this.state.parts!![index]
      records.none { lists(it, entry) }
    }
    if (lacked.isEmpty()) throw refusal
    this.lacked = lacked.map { this.first + it }
    if (lacked.any { !cursor.again(it * this.state.part!!) }) {
      throw incomplete(refusal, "and the source, a stream, cannot give them again")
    }
    this.owed.addAll(lacked)
  }

  // The API's own list of the parts. Each page holds one at least, which bounds how
  // many are asked for.
  private fun listed(held: Op): List<Any?> {
    val control = control()
    val paging = linkedMapOf<String, Any?>()
    control["paging"] = paging
    val args = args(held, null)
    val records = mutableListOf<Any?>()
    var asked = 0L
    do {
      val page = ask(held, args, control)
      (page as? List<*> ?: listOf(page)).forEach { records.add((it as SdkEntity).data()) }
      asked++
    } while (true == paging["hasMore"] && asked < count())
    return records
  }

  private fun incomplete(refusal: RuntimeException, why: String): SdkError {
    val status = statusOf(refusal)
    return this.ctx.makeError("binary_parts_incomplete", "The API does not hold these parts of " +
      "the upload: " + this.lacked.joinToString(", ") + ". It refused to complete it (HTTP " +
      status + "), " + why + ".").also {
      it.status = status
      it.initCause(refusal)
    }
  }
}

/**
 * The binary feature's session-parts plugin: an entity whose upload goes in
 * parts. Each append is one part, run as an operation of its own, and the last
 * is followed by the operation that completes the file.
 */
internal class PartsPlugin : BinaryFeature.Parts {

  override val name: String = BinarySessions.PARTS_PLUGIN

  override val far: BinaryMock.PartsFar = PartsFar

  override fun way(to: BinaryFeature.Sending): BinarySessions.Way = PartsWay(to)

  // An upload begins with a create, or goes on with the record that a load finds, and
  // its other operations take what either was given, but for the key of that call.
  override fun found(ctx: Context, state: SessionState): SessionState {
    val op = ctx.op.name
    if (op !in listOf("create", "load") ||
      Struct.getprop(Struct.getprop(ctx.point, "select", null), "\$action", null) != null) return state
    val entity = ctx.entity as SdkEntity
    val upload = Upload(entity, ctx)
    val key = plain(Struct.getprop(ctx.result!!.resdata, upload.field, null))
    val of = if (scalar(key)) wireText(key) else null
    val args = listOf("query", "header", "cookie").flatMap { callArgs(ctx, it) }
    val keys = args.filter { it.wire.equals(BinarySessions.keyHeader(ctx), ignoreCase = true) }.map { it.name }
    val given = (asMap(ctx.spec?.params) + args.associate { it.name to it.v })
      .filter { (name, value) -> name !in keys && scalar(value) }
    val next = SessionState().also {
      it.of = of
      it.given = given
    }
    if ("create" == op) {
      // A match from before this create would name another record.
      if (of != null && Struct.getprop(entity.heldMatch(), upload.name, null) != null) {
        entity.hold(entity.heldData(),
          LinkedHashMap(asMap(entity.heldMatch())).also { it[upload.name] = key })
      }
      next.sent = upload.operations().flatMap { it.args }.filter { it !in keys }
        .associateWith { plain(Struct.getprop(ctx.reqdata, it, null)) }.filterValues { it != null }
      return next
    }
    if (of != null && state.of != null && of != state.of) return next
    state.of = state.of ?: of
    state.given = state.given.orEmpty() + given
    return state
  }

  // The count of an upload is that of one record: an entity that stands for another
  // begins afresh.
  override fun counted(entity: SdkEntity, ctx: Context, state: SessionState): SessionState {
    val of = Upload(entity, ctx).key()?.let { wireText(it) }
    if (of != null && state.of != null && of != state.of) return SessionState().also { it.of = of }
    state.of = state.of ?: of
    return state
  }

  // What another client needs to go on: all that the operations take from this entity.
  override fun token(entity: SdkEntity, ctx: Context, state: SessionState): BinaryFeature.PartsToken {
    val upload = Upload(entity, ctx)
    val ops = upload.operations()
    val key = upload.key()
    val match = linkedMapOf<String, Any?>()
    ops.forEach { op -> op.args.forEach { match[it] = upload.arg(state, op, it) } }
    recordPaths(ops).forEach { match[it] = upload.value(it, null) }
    match[upload.name] = key
    match.putAll(asMap(entity.match()))
    match.replaceAll { _, value -> plain(value) }
    match.values.removeAll { !scalar(it) }

    val total = asMap(upload.session["size"])["total"] as? String
    val size = state.size ?: total?.let { counted(upload.value(it, null)) }
    val token = synchronized(state) {
      linkedMapOf("match" to match, "offset" to (state.offset ?: 0L), "size" to size,
        "sha256" to state.sha256, "part" to (state.part ?: upload.fixed(null)),
        "parts" to state.parts?.let { Struct.clone(it) })
    }
    token.values.removeAll { it == null }
    return BinaryFeature.PartsToken(token, key)
  }

  // The entity that a token stands for. Its match takes what found the upload alone, so
  // that a value of the record fills no argument that happens to have its name.
  override fun resume(entity: SdkEntity, ctx: Context, token: Map<String, Any?>,
    invalid: (String) -> SdkError): BinaryFeature.PartsResumed {
    val upload = Upload(entity, ctx)
    val offset = BinarySessions.wholeOf(token["offset"])!!
    val size = BinarySessions.wholeOf(token["size"])
    val part = BinarySessions.wholeOf(token["part"])
    if (token["part"] != null && (part == null || part < 1)) {
      throw invalid("holds a size of its parts that is no whole number above 0")
    }
    if (if (part == null) 0 < offset else 0L != offset % part && offset != size) {
      throw invalid("holds an offset that no part ends at")
    }
    val parts = token["parts"] as? List<Any?>
    if (token["parts"] != null && (parts == null || parts.any { it == null })) {
      throw invalid("holds parts that are no list of what each was answered")
    }
    val sent = if (part == null) 0L else ceilDiv(offset, part)
    val empty = 0L == size && part != null && 1 == parts?.size
    if (if (parts == null) 0 < sent && asMap(upload.session["complete"])["list"] != null
      else sent != parts.size.toLong() && !empty) {
      throw invalid("holds another number of parts than its offset says")
    }
    val state = SessionState().also {
      it.offset = offset
      it.size = size
      it.sha256 = token["sha256"] as String?
      it.resumed = true
      it.part = part
      it.parts = parts?.let { list -> Struct.clone(list) as MutableList<Any?> }
    }

    val ops = upload.operations()
    val recorded = recordPaths(ops) + ops.flatMap { op -> op.args.filter { upload.named(op, it).isEmpty() } }
    val match = LinkedHashMap(asMap(token["match"]))
    val next = entity.make() as SdkEntity
    next.data(LinkedHashMap(match))
    match.keys.removeAll { upload.name != it && it in recorded }
    next.match(match)
    return BinaryFeature.PartsResumed(next, counted(next, ctx, state), Upload(next, ctx).key())
  }
}

val binarySessionParts: BinaryFeature.Plugin = PartsPlugin()
