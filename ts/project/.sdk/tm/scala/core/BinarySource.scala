package SCALAPACKAGE.core

import java.io.{ByteArrayInputStream, IOException, InputStream}
import java.nio.charset.StandardCharsets
import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.utility.{Fetcher, Transfer}
import SCALAPACKAGE.utility.struct.Struct

// What every source answers: its size when known (-1 when not), whether it
// can be read again for another attempt, and a fresh reader of its content.
// A source serialised anywhere is described, never copied, and never names
// a path.
abstract class BinarySourceBase(val name: String, mediaType0: String) {

  def kind: String

  val mediaType: String = if (mediaType0 == null || mediaType0.isEmpty) null else mediaType0

  def size: Long

  def replayable: Boolean

  // A source that is not replayable and has been read.
  def spent: Boolean = false

  def open(ctx: Context): InputStream

  // A fresh reader of the content from an offset, for one attempt. This one
  // reads the bytes before it and drops them; a source that can seek says so.
  def openAt(ctx: Context, offset: Long): InputStream = {
    val in = open(ctx)
    val buf = new Array[Byte](8192)
    var left = offset
    try {
      while (0 < left) {
        val n = in.read(buf, 0, Math.min(buf.length.toLong, left).toInt)
        if (n < 0) left = 0 else left -= n
      }
    }
    catch {
      case e: java.io.IOException =>
        in.close()
        throw ctx.makeError("binary_source_refused", "The source could not be read to the offset " +
          offset + ".")
    }
    in
  }

  // Lets go of what the source holds once its sending has ended.
  def release(): Unit = {}

  def describe(): JMap[String, Object] = {
    val desc = new LinkedHashMap[String, Object]()
    desc.put("binary$", kind)
    if (0 <= size) desc.put("size", java.lang.Long.valueOf(size))
    if (mediaType != null) desc.put("type", mediaType)
    desc
  }

  override def toString: String = Struct.jsonify(describe(), java.util.Map.of("indent", 0))
}

// File content a caller hands the SDK, held as given. A string is content,
// sent encoded as UTF-8: nothing here reads a path.
final class BinarySource private (val data: Array[Byte], name0: String, mediaType0: String)
    extends BinarySourceBase(name0, mediaType0) {

  def kind: String = "bytes"

  def size: Long = data.length.toLong

  def replayable: Boolean = true

  def open(ctx: Context): InputStream = new ByteArrayInputStream(data)

  override def openAt(ctx: Context, offset: Long): InputStream = {
    val from = Math.min(Math.max(0L, offset), data.length.toLong).toInt
    new ByteArrayInputStream(data, from, data.length - from)
  }
}

// The JVM has no Blob or File value that is content rather than a path, so
// a source is built from bytes or a string alone.
object BinarySource {

  def bytes(data: Array[Byte] | String, name: String = null, mediaType: String = null): BinarySource =
    data match {
      case text: String => new BinarySource(text.getBytes(StandardCharsets.UTF_8), name, mediaType)
      case raw: Array[Byte] => new BinarySource(raw, name, mediaType)
    }
}

// An encoded request body and the content type it must be sent with.
final class BodyEncoded(val mediaType: String, val body: Object)

// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
final class BodyPlan(val parts: Seq[Object], val mediaType: String) {

  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  @volatile var failure: Throwable = null

  // The attempt whose reads count: one that lands after its request is over
  // changes nothing.
  private var attempt = 0

  def size: Long = parts.foldLeft(0L) { (sum, part) =>
    if (sum < 0) sum
    else part match {
      case s: BinarySourceBase => if (s.size < 0) -1L else sum + s.size
      case b: Array[Byte] => sum + b.length
      case _ => sum
    }
  }

  def replayable: Boolean = parts.forall {
    case s: BinarySourceBase => s.replayable
    case _ => true
  }

  def spent: Boolean = parts.exists {
    case s: BinarySourceBase => s.spent
    case _ => false
  }

  private val opened = new java.util.concurrent.ConcurrentLinkedQueue[InputStream]()

  def refusal(ctx: Context): RuntimeException = BodyPlan.refusal(ctx, failure)

  // Lets go of every attempt's reader: a file closed, the caller's stream closed.
  def release(): Unit = {
    synchronized { attempt += 1 }
    var in = opened.poll()
    while (in != null) {
      try in.close() catch { case _: Exception => }
      in = opened.poll()
    }
  }

  def open(ctx: Context): InputStream = open(ctx, ctx.transfer)

  // One attempt's body, at constant memory, stopped between chunks when the
  // caller cancels. Counts the bytes of its sources into the transfer, not those
  // of a form around them.
  def open(ctx: Context, transfer: JMap[String, Object]): InputStream = synchronized {
    attempt += 1
    val mine = attempt
    if (transfer != null) {
      transfer.put("attempt", java.lang.Integer.valueOf(BodyPlan.num(transfer.get("attempt")).toInt + 1))
      transfer.put("count", java.lang.Long.valueOf(0L))
    }
    val plan = this
    val body = new InputStream {
      private val it = parts.iterator
      @volatile private var current: InputStream = null
      private var sourced = false
      @volatile private var closed = false

      private def counted(n: Int): Unit = {
        val report: () => Unit = plan.synchronized {
          if (transfer != null && 0 < n && mine == plan.attempt) {
            transfer.put("count", java.lang.Long.valueOf(BodyPlan.num(transfer.get("count")) + n))
            transfer.get("tick") match {
              case tick: BodyPlan.Tick => tick.due(false)
              case _ => null
            }
          }
          else null
        }
        // The caller's callback runs outside the lock: one that waits never
        // holds up the call.
        if (report != null) report()
      }

      private def next(): InputStream = {
        val part = it.next()
        sourced = part.isInstanceOf[BinarySourceBase]
        val in = part match {
          case s: BinarySourceBase => s.open(ctx)
          case b: Array[Byte] => new ByteArrayInputStream(b)
          case _ => InputStream.nullInputStream()
        }
        current = in
        if (closed) close()
        in
      }

      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
      }

      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        // A transport may read on after its answer, when the source is let go.
        if (closed) throw new IOException("closed")
        try {
          if (ctx.ctrl != null && ctx.ctrl.cancelled) throw Control.abortedError(ctx)
          var got = -1
          while (got < 0) {
            val held = current
            val in = if (held != null) held else if (it.hasNext) next() else return -1
            got = in.read(buf, off, len)
            if (got < 0) {
              in.close()
              current = null
            }
            else if (0 == got && 0 < len) got = -1
          }
          if (sourced) counted(got)
          got
        }
        catch {
          case err: Throwable =>
            plan.synchronized { if (mine == plan.attempt) plan.failure = err }
            throw err
        }
      }

      override def close(): Unit = {
        closed = true
        val in = current
        if (in != null) in.close()
      }
    }
    opened.add(body)
    body
  }

  def describe(): JMap[String, Object] = {
    val desc = new LinkedHashMap[String, Object]()
    desc.put("binary$", "stream")
    if (0 <= size) desc.put("size", java.lang.Long.valueOf(size))
    if (mediaType != null) desc.put("type", mediaType)
    desc
  }

  override def toString: String = Struct.jsonify(describe(), java.util.Map.of("indent", 0))
}

object BodyPlan {
  // A transfer's progress counter. Its report is due in two steps: the numbers
  // are taken at once, and running it calls the caller.
  trait Tick extends Function1[Boolean, Unit] {
    def due(last: Boolean): () => Unit
    def apply(last: Boolean): Unit = due(last)()
  }

  def num(v: Object): Long = v match {
    case n: java.lang.Number => n.longValue
    case _ => 0L
  }

  // What a source threw, as the SDK's error.
  def refusal(ctx: Context, failure: Throwable): RuntimeException = failure match {
    case null => null
    case e: RuntimeException => e
    case e => ctx.makeError("binary_source_refused", "The stream source failed while it was sent (" +
      e.getClass.getSimpleName + ").")
  }
}

// A file at a link as the binary feature knows it. Its URL is a secret.
trait BinaryFarAt extends BinaryFar {
  def url: String
}

// One handle call, as the binary feature runs it: the entity or the file at a
// link, its slot, the operation and its selector. `filed` is set where a link
// moves the bytes, and names the call that would move them directly; `parts`
// marks one of an upload in parts.
final class BinaryCall(val entity: SdkEntity, val far: BinaryFarAt, val entctx: Context, val slot: String,
    val op: String, val select: JMap[String, Object], val direction: String,
    val filed: Filed = null, val parts: Boolean = false) {

  // Whose bytes the call moves, and what is kept of them is kept for.
  def owner: Object = if (far == null) entity else far

  def name: String = if (far == null) entity.getName() else "link"

  def matchData: Object = if (far == null) entity.matchArgs() else new LinkedHashMap[String, Object]()

  // One run of the entity's own operation for this call.
  def run(arg: JMap[String, Object], ctrl: JMap[String, Object]): Object =
    BinaryCall.run(entity, op, new LinkedHashMap[String, Object](arg), ctrl)
}

object BinaryCall {
  // One run of an entity's operation by its name.
  def run(entity: SdkEntity, op: String, arg: JMap[String, Object], ctrl: JMap[String, Object]): Object = op match {
    case "load" => entity.load(arg, ctrl)
    case "list" => entity.list(arg, ctrl)
    case "create" => entity.create(arg, ctrl)
    case "update" => entity.update(arg, ctrl)
    case "remove" => entity.remove(arg, ctrl)
    case "patch" => entity.patch(arg, ctrl)
    case other => throw Helpers.unsupportedOp(other, entity.getName())
  }
}

// An entity whose model declares an upload session.
trait BinarySessionEntity {
  // A new instance of another entity whose operation the upload runs, or null.
  def sessionEntity(name: String): SdkEntity = null
}

// An upload session entity's send(), token() and resume().
trait BinarySessionDriver {
  def send(source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): SdkEntity
  def token(): JMap[String, Object]
  def resume(token: Object): SdkEntity
}

// Files at a caller's own links, and the end of an upload session.
trait BinaryLinks {
  def source(ctx: Context, url: Object, opts: JMap[String, Object]): BinaryFar
  def abort(ctx: Context, token: Object, ctrl: JMap[String, Object]): Unit
}

// The active binary feature, as the client holds it while it is on. Core
// names only this, so the feature's source may be trimmed away.
trait BinaryTransfers {
  def session(entity: SdkEntity, entctx: Context, defn: JMap[String, Object]): BinarySessionDriver
  // The active plugin that moves files by links, or null.
  def links(): BinaryLinks
  // What plays a session dialect's far end in the mock, or null where none speaks it at a link.
  def spoken(dialect: Object): BinaryMock.SessionFar
  // What plays the far end of uploads in parts there, or null.
  def parts(): BinaryMock.PartsFar
  // Where a slot's bytes move, as its link states it; none of them moves.
  def link(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): JMap[String, Object]
  def hasSource(kind: String): Boolean
  def bytes(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): Array[Byte]
  def stream(call: BinaryCall, opts: JMap[String, Object], ctrl: JMap[String, Object]): InputStream
  def pipe(call: BinaryCall, sink: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object
  def save(call: BinaryCall, path: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object
  def saveInto(call: BinaryCall, dir: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object
  def put(call: BinaryCall, source: Object, opts: JMap[String, Object], ctrl: JMap[String, Object]): Object
  def info(entity: Object, slot: String): JMap[String, Object]
  def token(entity: Object, slot: String): JMap[String, Object]
  def streamSource(ctx: Context, stream: Object, size: Long, name: String, mediaType: String): BinarySourceBase
  def pathSource(ctx: Context, path: Object, name: String, mediaType: String): BinarySourceBase
}

// A client's source constructors, the file at a link, and the end of an upload
// session. Those beyond bytes belong to a plugin of the binary feature,
// reached through the client while it is active.
final class BinarySources(client: SdkClient) {

  def bytes(data: Array[Byte] | String, name: String = null, mediaType: String = null): BinarySource =
    BinarySource.bytes(data, name, mediaType)

  // An InputStream, a java Iterator or a Scala Iterator of bytes or strings,
  // read once as it is sent; size -1 is not known.
  def stream(stream: Object, size: Long = -1L, name: String = null, mediaType: String = null): BinarySourceBase =
    feature("stream", "stream plugin").streamSource(client.getRootCtx(), stream, size, name, mediaType)

  def path(path: Object, name: String = null, mediaType: String = null): BinarySourceBase =
    feature("path", "fs plugin").pathSource(client.getRootCtx(), path, name, mediaType)

  // The file at a URL the caller holds: a String or a URI.
  def link(url: Object, opts: JMap[String, Object] = null): BinaryFar =
    feature("link", "indirect plugin").links().source(client.getRootCtx(), url, opts)

  // Ends the upload session that a slot's token names, with what it holds.
  def abort(token: Object, ctrl: JMap[String, Object] = null): Unit =
    feature("abort", "indirect plugin").links().abort(client.getRootCtx(), token, ctrl)

  private def feature(kind: String, plugin: String): BinaryTransfers = {
    val f = client.binaryFeature
    val active = f != null && (if ("link" == kind || "abort" == kind) f.links() != null else f.hasSource(kind))
    if (!active) {
      throw client.getRootCtx().makeError("binary_feature_inactive", "client.binary." + kind +
        "() needs the binary feature's " + plugin + ", which this SDK does not have active.")
    }
    f
  }
}
