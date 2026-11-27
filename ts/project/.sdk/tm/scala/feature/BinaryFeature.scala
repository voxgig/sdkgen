package SCALAPACKAGE.feature

import java.io.{ByteArrayOutputStream, InputStream}
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Collections, LinkedHashMap, WeakHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.Media
import SCALAPACKAGE.utility.struct.Struct

// Where a download is written: a plugin's file, a caller's stream, memory.
trait BinarySink {
  def write(chunk: Array[Byte]): Unit
  def commit(): Unit
  def abort(): Unit
}

trait BinaryHasher {
  def update(chunk: Array[Byte]): Unit
  def digest(): String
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
  def sink(ctx: Context, file: String, opts: JMap[String, Object]): BinarySink
}

trait BinaryDigestPlugin extends BinaryPlugin {
  def hasher(algorithm: String): BinaryHasher
}


// What a body must add up to: its declared length (-1 when not), else a
// bound named by the option that sets it.
final class BinaryExpect(val length: Long, val cap: Long, val capName: String,
    val algorithm: String, val value: String)


// A response body's chunks, counted and hashed as they pass; the last read
// fails when the count or the digest is not what the answer declared. The
// caller's cancel flag is read before each chunk.
final class BinaryChunks(ctx: Context, response: Response, transfer: JMap[String, Object],
    expect: BinaryExpect, hasher: BinaryHasher) {

  private val CHUNK = 65536
  private var input: InputStream = null
  private var whole: Array[Byte] = null
  private var finished = false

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

  // The next chunk, or null once the body has ended and verified.
  def next(): Array[Byte] = {
    if (finished) return null
    if (ctx.ctrl != null && ctx.ctrl.aborted()) {
      close()
      throw Control.abortedError(ctx)
    }
    val chunk: Array[Byte] =
      if (input != null) {
        val buf = new Array[Byte](CHUNK)
        val n = input.read(buf)
        if (n < 0) null else java.util.Arrays.copyOf(buf, n)
      }
      else if (whole != null) { val w = whole; whole = null; if (0 < w.length) w else null }
      else null

    if (chunk == null) {
      finish()
      return null
    }

    val count = BinaryFeature.num(transfer.get("count")) + chunk.length
    transfer.put("count", java.lang.Long.valueOf(count))
    if (0 <= expect.length && expect.length < count) {
      close()
      throw ctx.makeError("binary_truncated", "The server sent more than the " +
        expect.length + " bytes it declared.")
    }
    if (0 <= expect.cap && expect.cap < count) {
      close()
      throw ctx.makeError("binary_too_large", "response: body is longer than " +
        expect.capName + " (" + expect.cap + " bytes)")
    }
    if (hasher != null) hasher.update(chunk)
    BinaryFeature.tick(transfer, false)
    chunk
  }

  private def finish(): Unit = {
    finished = true
    close()
    val count = BinaryFeature.num(transfer.get("count"))
    if (0 <= expect.length && count != expect.length) {
      throw ctx.makeError("binary_truncated", "The server sent " + count +
        " of the " + expect.length + " bytes it declared.")
    }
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
    if (input != null) try input.close() catch { case _: Exception => }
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

  // The tick of a transfer this feature made, which marks the transfer as its own.
  private final class Tick(transfer: JMap[String, Object], progress: Object) extends Function1[Boolean, Unit] {
    val owner: BinaryFeature = BinaryFeature.this
    private var last = 0L
    def apply(last0: Boolean): Unit = {
      val now = System.currentTimeMillis()
      if (progress != null && (last0 || BinaryFeature.Interval <= now - last)) {
        last = now
        val p = new LinkedHashMap[String, Object]()
        p.put("slot", transfer.get("slot"))
        p.put("direction", transfer.get("direction"))
        p.put("count", java.lang.Long.valueOf(BinaryFeature.num(transfer.get("count"))))
        p.put("total", transfer.get("total"))
        val attempt = BinaryFeature.num(transfer.get("attempt"))
        p.put("attempt", java.lang.Integer.valueOf(attempt.toInt))
        p.put("restarted", java.lang.Boolean.valueOf(1 < attempt))
        progress match {
          case f: Function1[_, _] => f.asInstanceOf[JMap[String, Object] => Any](p)
          case c: java.util.function.Consumer[_] => c.asInstanceOf[java.util.function.Consumer[JMap[String, Object]]].accept(p)
          case _ =>
        }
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

  def info(entity: Object, slot: String): JMap[String, Object] = {
    val slots = infos.get(entity)
    val one = if (slots == null) null else slots.get(slot)
    if (one == null) null else Helpers.toMapAny(Struct.clone(one))
  }

  private def mine(transfer: JMap[String, Object]): Boolean =
    transfer != null && (transfer.get("tick") match {
      case t: Tick => t.owner eq this
      case _ => false
    })

  // A plain operation that moves bytes is held to the switches too; a
  // transfer of this feature's also gets its headers.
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

    if ("read" == transfer.get("direction")) {
      Helpers.toMapAny(transfer.get("range")) match {
        case null =>
        case range => set("range", BinaryFeature.rangeHeader(range))
      }
      if (java.lang.Boolean.FALSE != options.get("identity")) set("accept-encoding", "identity")
    }
    else transfer.get("reprDigest") match {
      case d: String => set("repr-digest", d)
      case _ =>
    }

    transfer.get("ifMatch") match { case s: String => set("if-match", s); case _ => }
    transfer.get("ifNoneMatch") match { case s: String => set("if-none-match", s); case _ => }
  }

  // What an upload's answer says of the stored version.
  override def preDone(ctx: Context): Unit = {
    val transfer = ctx.transfer
    if (!mine(transfer) || "write" != transfer.get("direction")) return
    val info = new LinkedHashMap[String, Object]()
    val status = if (ctx.result == null) -1 else ctx.result.status
    info.put("status", java.lang.Integer.valueOf(status))
    info.put("size", java.lang.Long.valueOf(BinaryFeature.num(transfer.get("count"))))
    val etag = Response.headerValue(if (ctx.result == null) null else ctx.result.headers, "etag")
    if (etag.nonEmpty) info.put("etag", etag)
    transfer.put("status", java.lang.Integer.valueOf(status))
    transfer.put("info", info)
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
    val transfer = read(call, opts, ctrl, null, "defer")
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
    call.entity
  }

  def save(call: BinaryCall, path: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val plugin = pluginOf[BinaryFsPlugin](call, "fs", "save()")
    allowed(call)
    val file = plugin.target(call.entctx, path, opts)
    read(call, opts, ctrl, (ctx, _) => plugin.sink(ctx, file, opts), "sink")
    call.entity
  }

  def saveInto(call: BinaryCall, dir: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    val plugin = pluginOf[BinaryFsPlugin](call, "fs", "saveInto()")
    allowed(call)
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
      val file = plugin.target(ctx, plugin.inside(ctx, into, chosen), opts)
      plugin.sink(ctx, file, opts)
    }, "sink")
    call.entity
  }

  def put(call: BinaryCall, source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    allowed(call)
    val transfer = newTransfer(call, opts, ctrl)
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
    run(call, reqdata, withTransfer(ctrl, transfer))

    if (0 == BinaryFeature.num(transfer.get("attempt"))) {
      transfer.put("attempt", java.lang.Integer.valueOf(1))
      transfer.put("count", java.lang.Long.valueOf(BinaryFeature.num(transfer.get("total"))))
    }
    finish(call, transfer)
    call.entity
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

  private def denied(ctx: Context, way: String): SdkError =
    ctx.makeError("binary_denied", "This SDK's binary feature is set not to " +
      (if ("read" == way) "download" else "upload") + " bytes (option " + way + ": false).")

  private def allowed(call: BinaryCall): Unit =
    if (java.lang.Boolean.FALSE == options.get(call.direction)) throw denied(call.entctx, call.direction)

  private def pluginOf[P](call: BinaryCall, name: String, what: String): P = {
    val p = plugins.get(name)
    if (p == null) {
      throw call.entctx.makeError("binary_feature_inactive", what + " needs the binary " +
        "feature's " + name + " plugin, which this SDK does not have active.")
    }
    p.asInstanceOf[P]
  }

  private def run(call: BinaryCall, args: JMap[String, Object], ctrl: JMap[String, Object]): Object =
    call.op match {
      case "load" => call.entity.load(args, ctrl)
      case "create" => call.entity.create(args, ctrl)
      case "update" => call.entity.update(args, ctrl)
      case "patch" => call.entity.patch(args, ctrl)
      case op => throw Helpers.unsupportedOp(op, call.entity.getName())
    }

  private def withTransfer(ctrl: JMap[String, Object], transfer: JMap[String, Object]): JMap[String, Object] = {
    val merged = if (ctrl == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](ctrl)
    merged.put("transfer", transfer)
    merged
  }

  private def newTransfer(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): JMap[String, Object] = {
    val transfer = new LinkedHashMap[String, Object]()
    transfer.put("slot", call.slot)
    transfer.put("direction", call.direction)
    transfer.put("count", java.lang.Long.valueOf(0L))
    transfer.put("attempt", java.lang.Integer.valueOf(0))
    if (opts != null) {
      for (key <- Seq("ifMatch", "ifNoneMatch")) opts.get(key) match {
        case s: String => transfer.put(key, s)
        case _ =>
      }
    }
    transfer.put("tick", new Tick(transfer, if (ctrl == null) null else ctrl.get("progress")))
    transfer
  }

  private def read(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object],
      sink: (Context, JMap[String, Object]) => BinarySink, mode: String): JMap[String, Object] = {
    allowed(call)
    val range = if (opts == null) null else Helpers.toMapAny(opts.get("range"))
    if (opts != null && opts.get("range") != null && !BinaryFeature.validRange(range)) {
      throw call.entctx.makeError("binary_range_invalid", "A range is { start, length } " +
        "or { last }, in whole bytes, with length and last at least 1.")
    }
    val transfer = newTransfer(call, opts, ctrl)
    if (range != null) transfer.put("range", new LinkedHashMap[String, Object](range))
    transfer.put("acceptWhole", java.lang.Boolean.valueOf(opts != null &&
      java.lang.Boolean.TRUE == opts.get("acceptWhole")))
    val receive: (Context, Response) => Unit = (ctx, response) => this.receive(ctx, response, transfer, sink, mode)
    transfer.put("receive", receive)

    run(call, call.select, withTransfer(ctrl, transfer))

    if ("defer" != mode) finish(call, transfer)
    transfer
  }

  private def finish(call: BinaryCall, transfer: JMap[String, Object]): Unit = {
    BinaryFeature.tick(transfer, true)
    record(call, transfer)
  }

  private def record(call: BinaryCall, transfer: JMap[String, Object]): Unit = {
    val info = Helpers.toMapAny(transfer.get("info"))
    if (info != null) {
      infos.synchronized {
        var slots = infos.get(call.entity)
        if (slots == null) {
          slots = new LinkedHashMap[String, Object]()
          infos.put(call.entity, slots)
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
    val chunks = new BinaryChunks(ctx, response, transfer, expect, hasher)
    if ("defer" == mode || sink == null) {
      transfer.put("chunks", chunks)
      return
    }

    val out =
      try sink(ctx, transfer)
      catch { case err: Throwable => chunks.close(); throw err }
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

    val encoding = BinaryFeature.essence(header("content-encoding"))
    val encoded = encoding.nonEmpty && "identity" != encoding
    if (encoded && java.lang.Boolean.FALSE != options.get("identity")) {
      throw ctx.makeError("binary_type_unexpected", "The server answered a file compressed (" +
        "content-encoding " + encoding + "), which a file transfer never decodes.")
    }

    val mediaType = BinaryFeature.essence(header("content-type"))
    if (!BinaryFeature.declaredType(ctx.point, mediaType)) {
      throw ctx.makeError("binary_type_unexpected", "The server answered " +
        (if (mediaType.isEmpty) "no media type" else mediaType) + " where the operation declares " +
        BinaryFeature.essence(Struct.getprop(Struct.getprop(ctx.point, "response"), "media")) + ".")
    }
    info.put("type", mediaType)

    val etag = header("etag")
    if (etag.nonEmpty) info.put("etag", etag)
    val name = BinaryFeature.dispositionName(header("content-disposition"))
    if (name != null) info.put("name", name)

    val lengthText = header("content-length").trim
    val declared = if (lengthText.matches("[0-9]+") && !encoded) BinaryFeature.parseLong(lengthText) else -1L
    var length = declared
    val range = Helpers.toMapAny(transfer.get("range"))

    if (206 == status) {
      val m = "(?i)^bytes\\s+(\\d+)-(\\d+)/(\\d+|\\*)$".r.findFirstMatchIn(header("content-range").trim)
      val first = m.map(x => BinaryFeature.parseLong(x.group(1))).getOrElse(-1L)
      val lastbyte = m.map(x => BinaryFeature.parseLong(x.group(2))).getOrElse(-1L)
      val total = m.map(x => if ("*" == x.group(3)) -1L else BinaryFeature.parseLong(x.group(3))).getOrElse(-1L)
      val asked = m.isDefined && range != null && {
        if (range.get("last") != null) {
          val last = BinaryFeature.num(range.get("last"))
          if (total < 0) lastbyte - first + 1 <= last
          else lastbyte == total - 1 && lastbyte - first + 1 == Math.min(last, total)
        }
        else {
          val start = BinaryFeature.num(range.get("start"))
          val end = start + BinaryFeature.num(range.get("length")) - 1
          first == start && first <= lastbyte &&
            (lastbyte == end || (0 <= total && lastbyte == total - 1 && lastbyte < end))
        }
      }
      if (!asked) {
        throw ctx.makeError("binary_truncated", if (range == null)
          "The server answered part of a file where the whole was asked for."
        else "The server answered a range other than the one asked for (" +
          BinaryFeature.rangeHeader(range).replace("bytes=", "") + ").")
      }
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
        " bytes exceeds maxBuffer (" + max + " bytes)")
    }

    val content = BinaryFeature.offeredDigest(header("content-digest"))
    val digest = if (content != null) content
      else if (206 == status) null else BinaryFeature.offeredDigest(header("repr-digest"))
    val require = java.lang.Boolean.TRUE == options.get("requireDigest")
    if (digest == null && require) {
      throw ctx.makeError("binary_digest_required", "The server offered no SHA-256 or SHA-512 " +
        "digest, and this SDK requires one (option requireDigest).")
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

    val maxBytes = options.get("maxBytes") match {
      case n: java.lang.Number => n.longValue
      case _ => BinaryFeature.MaxBytes
    }
    val verify = digest != null && plugins.containsKey("digest")
    new BinaryExpect(length,
      if (memory) max else if (length < 0) maxBytes else -1L,
      if (memory) "maxBuffer" else "maxBytes",
      if (verify) digest._1 else null, if (verify) digest._2 else null)
  }

  private def uploadDigest(call: BinaryCall, source: Object, algorithm: Object): String = {
    val plugin = this.pluginOf[BinaryDigestPlugin](call, "digest", "put() with a digest")
    val ctx = call.entctx
    val alg = algorithm match { case s: String if BinaryFeature.Digests.contains(s) => s; case _ => null }
    if (alg == null) throw ctx.makeError("binary_source_refused", "A digest is sha-256 or sha-512.")
    val src: BinarySourceBase = source match {
      case s: BinarySourceBase => s
      case b: Array[Byte] => BinarySource.bytes(b)
      case s: String => BinarySource.bytes(s)
      case _ => null
    }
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
        if (0 < n) hasher.update(java.util.Arrays.copyOf(buf, n))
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

  def parseLong(s: String): Long =
    try s.toLong catch { case _: NumberFormatException => Long.MaxValue }

  def cancel(response: Response): Unit = if (response != null) {
    for (body <- Seq(response.stream, response.body)) body match {
      case in: InputStream => try in.close() catch { case _: Exception => }
      case _ =>
    }
  }

  def maxBuffer(ctx: Context): Long = {
    for (v <- Seq(Struct.getprop(ctx.options, "maxBuffer"), Schema.optspec.get("maxBuffer"))) v match {
      case n: java.lang.Number if 0 <= n.doubleValue => return n.longValue
      case _ =>
    }
    16777216L
  }

  // The name a server gives a file, made safe to join to a directory: its base
  // name, without control or reserved characters, never `.` or `..`.
  def safeName(name: Object): String = name match {
    case s: String =>
      var base = s.split("[\\\\/]", -1).last
        .replaceAll("[\\u0000-\\u001f\\u007f:*?\"<>|]", "")
        .replaceAll("[. ]+$", "")
      if (base.replace(".", "").trim.isEmpty) null
      else {
        if (base.matches("(?i)^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\..*)?$")) base = "_" + base
        while (255 < base.getBytes(StandardCharsets.UTF_8).length) {
          base = base.substring(0, base.offsetByCodePoints(base.length, -1))
        }
        base
      }
    case _ => null
  }

  // RFC 6266: an extended `filename*` wins over a plain `filename`.
  def dispositionName(header: String): String = {
    val ext = "(?i)filename\\*\\s*=\\s*[^']*'[^']*'([^;]*)".r.findFirstMatchIn(header)
    if (ext.isDefined) {
      val decoded = try java.net.URLDecoder.decode(ext.get.group(1).trim.replace("+", "%2B"),
        StandardCharsets.UTF_8) catch { case _: IllegalArgumentException => null }
      if (decoded != null) return safeName(decoded)
    }
    "(?i)filename\\s*=\\s*(?:\"((?:[^\"\\\\]|\\\\.)*)\"|([^;]*))".r.findFirstMatchIn(header) match {
      case Some(m) =>
        safeName(if (m.group(1) != null) m.group(1).replaceAll("\\\\(.)", "$1") else m.group(2).trim)
      case None => null
    }
  }

  // Digest fields: the strongest SHA-2 digest offered, if any.
  def offeredDigest(header: String): (String, String) = {
    val found = new LinkedHashMap[String, String]()
    for (item <- header.split(",")) {
      "(?i)^\\s*([a-z0-9-]+)\\s*=\\s*:([A-Za-z0-9+/=]*):\\s*$".r.findFirstMatchIn(item) match {
        case Some(m) => found.put(m.group(1).toLowerCase(java.util.Locale.ROOT), m.group(2))
        case None =>
      }
    }
    Digests.find(found.containsKey).map(alg => (alg, found.get(alg))).orNull
  }

  def essence(mediaType: Object): String =
    (if (mediaType == null) "" else String.valueOf(mediaType)).split(";", 2)(0).trim.toLowerCase(java.util.Locale.ROOT)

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

  def rangeHeader(range: JMap[String, Object]): String =
    if (range.get("last") != null) "bytes=-" + num(range.get("last"))
    else "bytes=" + num(range.get("start")) + "-" + (num(range.get("start")) + num(range.get("length")) - 1)

  private def whole(v: Object, min: Long): Boolean = v match {
    case n @ (_: java.lang.Integer | _: java.lang.Long | _: java.lang.Short) => min <= n.asInstanceOf[java.lang.Number].longValue
    case d: java.lang.Double => !d.isInfinite && d == Math.floor(d) && Math.abs(d) < 9007199254740992.0 && min <= d
    case _ => false
  }

  def validRange(range: JMap[String, Object]): Boolean =
    range != null && (
      (whole(range.get("last"), 1) && range.get("start") == null && range.get("length") == null) ||
        (whole(range.get("start"), 0) && whole(range.get("length"), 1) && range.get("last") == null))
}
