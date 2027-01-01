package SCALAPACKAGE.feature.binary

import java.io.{InputStream, OutputStream}
import java.nio.charset.StandardCharsets
import java.util.{Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.feature.{BinaryChunks, BinaryFeature, BinarySink, BinaryStreamPlugin}

// Content read as it is sent, once: an InputStream, or a java or Scala
// iterator of bytes or strings. It is never buffered to be sent again.
final class BinaryStreamSource(ctx: Context, stream: Object, size0: Long, name0: String, mediaType0: String)
    extends BinarySourceBase(name0, mediaType0) {

  if (!StreamPlugin.accepts(stream)) {
    throw ctx.makeError("binary_source_refused", "binary.stream() takes an InputStream or " +
      "an iterator of bytes or strings.")
  }
  if (size0 < -1) {
    throw ctx.makeError("binary_source_refused", "The size given to binary.stream() is not " +
      "a whole number of bytes.")
  }

  @volatile private var used = false

  def kind: String = "stream"

  def size: Long = size0

  def replayable: Boolean = false

  override def spent: Boolean = used

  // The caller's stream is closed when its sending ends, read or not.
  override def release(): Unit = stream match {
    case c: AutoCloseable => try c.close() catch { case _: Exception => }
    case _ =>
  }

  def open(octx: Context): InputStream = {
    if (used) {
      throw octx.makeError("binary_source_spent", "A stream source is read once, and this one " +
        "has been: build a new one to send it again.")
    }
    used = true
    val chunks = StreamPlugin.chunks(stream)
    val declared = size0
    new InputStream {
      private var current: Array[Byte] = Array.emptyByteArray
      private var at = 0
      private var count = 0L
      private var ended = false

      // A caller's stream that fails is reported by what failed, never by
      // its text.
      private def guarded[T](step: => T): T =
        try step
        catch {
          case e: SdkError => throw e
          case e: Throwable =>
            throw octx.makeError("binary_source_refused", "The stream source failed while it was sent (" +
              e.getClass.getSimpleName + ").")
        }

      private def more(): Boolean = guarded(chunks.hasNext)

      override def read(): Int = {
        val one = new Array[Byte](1)
        if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
      }

      override def read(buf: Array[Byte], off: Int, len: Int): Int = {
        while (at >= current.length) {
          if (ended || !more()) {
            ended = true
            if (0 <= declared && count != declared) {
              throw octx.makeError("binary_source_refused", "A stream source gave " + count +
                " of the " + declared + " bytes it declared.")
            }
            return -1
          }
          current = guarded(chunks.next())
          at = 0
          count += current.length
          // A request is whole with the bytes declared, so the last go once the source has ended,
          // kept as they are: it may fill the same array again.
          if (count == declared && !ended) current = current.clone()
          while (count == declared && !ended) {
            if (more()) count += guarded(chunks.next()).length else ended = true
          }
          if (0 <= declared && declared < count) {
            throw octx.makeError("binary_source_refused", "A stream source gave more than the " +
              declared + " bytes it declared.")
          }
        }
        val n = Math.min(len, current.length - at)
        System.arraycopy(current, at, buf, off, n)
        at += n
        n
      }

      override def close(): Unit = stream match {
        case in: InputStream => in.close()
        case c: AutoCloseable => c.close()
        case _ =>
      }
    }
  }
}

// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
final class BinaryReadStream(chunks: BinaryChunks, transfer: JMap[String, Object]) extends InputStream {

  private var current: Array[Byte] = Array.emptyByteArray
  private var at = 0
  private var ended = false

  def info: JMap[String, Object] = Helpers.toMapAny(transfer.get("info"))

  override def read(): Int = {
    val one = new Array[Byte](1)
    if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
  }

  override def read(buf: Array[Byte], off: Int, len: Int): Int = {
    while (at >= current.length) {
      if (ended) return -1
      val next =
        try chunks.next()
        catch { case e: SdkError => ended = true; throw StreamPlugin.reported(e) }
      if (next == null) {
        ended = true
        BinaryFeature.tick(transfer, true)
        return -1
      }
      current = next
      at = 0
    }
    val n = Math.min(len, current.length - at)
    System.arraycopy(current, at, buf, off, n)
    at += n
    n
  }

  def cancel(): Unit = {
    ended = true
    chunks.close()
  }

  override def close(): Unit = cancel()
}

object StreamPlugin extends BinaryStreamPlugin {

  val name: String = "stream"

  // A stream() completes its operation before it is read, so a failure while
  // it is read takes the operation's prefix here, as any other call's does.
  def reported(e: SdkError): SdkError = {
    val prefix = "ProjectNameSDK: load: "
    if (e.getMessage != null && e.getMessage.startsWith(prefix)) e
    else {
      val out = new SdkError(e.code, prefix + e.getMessage, e.ctx)
      out.status = e.status
      out
    }
  }

  def accepts(stream: Object): Boolean = stream match {
    case _: InputStream | _: java.util.Iterator[_] | _: Iterator[_] | _: java.lang.Iterable[_] | _: Iterable[_] => true
    case _ => false
  }

  private def bytesOf(chunk: Any): Array[Byte] = chunk match {
    case b: Array[Byte] => b
    case s: String => s.getBytes(StandardCharsets.UTF_8)
    case null => Array.emptyByteArray
    case other => String.valueOf(other).getBytes(StandardCharsets.UTF_8)
  }

  def chunks(stream: Object): Iterator[Array[Byte]] = stream match {
    case in: InputStream => new Iterator[Array[Byte]] {
      private var next0: Array[Byte] = null
      private var ended = false
      def hasNext: Boolean = {
        if (next0 == null && !ended) {
          val buf = new Array[Byte](65536)
          val n = in.read(buf)
          if (n < 0) ended = true else next0 = java.util.Arrays.copyOf(buf, n)
        }
        next0 != null
      }
      def next(): Array[Byte] = { hasNext; val out = next0; next0 = null; out }
    }
    case it: java.util.Iterator[_] => new Iterator[Array[Byte]] {
      def hasNext: Boolean = it.hasNext
      def next(): Array[Byte] = bytesOf(it.next())
    }
    case it: Iterator[_] => it.map(bytesOf)
    case it: java.lang.Iterable[_] => chunks(it.iterator())
    case it: Iterable[_] => it.iterator.map(bytesOf)
    case _ => Iterator.empty
  }

  def source(ctx: Context, stream: Object, size: Long, name: String, mediaType: String): BinarySourceBase =
    new BinaryStreamSource(ctx, stream, size, name, mediaType)

  def readable(chunks: BinaryChunks, transfer: JMap[String, Object]): InputStream =
    new BinaryReadStream(chunks, transfer)

  // Where pipe() writes: an OutputStream, or a function called per chunk.
  def sink(ctx: Context, target: Object): BinarySink = target match {
    case out: OutputStream => new BinarySink {
      def write(chunk: Array[Byte]): Unit = out.write(chunk)
      def commit(): Unit = out.close()
      def abort(): Unit = ()
    }
    case f: Function1[_, _] => new BinarySink {
      def write(chunk: Array[Byte]): Unit = f.asInstanceOf[Array[Byte] => Any](chunk)
      def commit(): Unit = ()
      def abort(): Unit = ()
    }
    case c: java.util.function.Consumer[_] => new BinarySink {
      def write(chunk: Array[Byte]): Unit = c.asInstanceOf[java.util.function.Consumer[Array[Byte]]].accept(chunk)
      def commit(): Unit = ()
      def abort(): Unit = ()
    }
    case _ => throw ctx.makeError("binary_sink_required", "pipe() takes an OutputStream or a function.")
  }
}
