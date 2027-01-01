@file:Suppress("UNCHECKED_CAST")

package KOTLINPACKAGE.feature.binary.plugin.stream

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer

import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature

/** The binary feature's stream plugin: stream sources, stream() readers, pipe() sinks. */
class StreamPlugin : BinaryFeature.Streams {

  override val name: String = "stream"

  override fun source(ctx: Context, stream: Any?, opts: Map<String, Any?>?): BinarySourceBase =
    BinaryStreamSource(ctx, stream, opts)

  override fun readable(chunks: InputStream, transfer: MutableMap<String, Any?>): InputStream =
    BinaryReadStream(chunks, transfer)

  // Where pipe() writes: an OutputStream, or a function called per chunk.
  override fun sink(ctx: Context?, target: Any?): BinaryFeature.Sink = when (target) {
    is OutputStream -> object : BinaryFeature.Sink {
      override fun write(buf: ByteArray, off: Int, len: Int) = target.write(buf, off, len)

      override fun commit() = target.flush()

      override fun abort() {}
    }
    is Function1<*, *> -> object : BinaryFeature.Sink {
      override fun write(buf: ByteArray, off: Int, len: Int) {
        (target as (ByteArray) -> Unit)(buf.copyOfRange(off, off + len))
      }

      override fun commit() {}

      override fun abort() {}
    }
    else -> throw ctx?.makeError("binary_sink_required",
      "pipe() takes an OutputStream or a function of ByteArray.")
      ?: SdkError("binary_sink_required", "pipe() takes an OutputStream or a function of ByteArray.", null)
  }
}

val binaryStream: BinaryFeature.Streams = StreamPlugin()

/**
 * Content read as it is sent, once: an InputStream, or an Iterable, Iterator
 * or Sequence of ByteArray, ByteBuffer or String. It is never buffered to be
 * sent again.
 */
class BinaryStreamSource(ctx: Context, stream: Any?, opts: Map<String, Any?>?) :
  BinarySourceBase("stream", opts?.get("name") as? String, opts?.get("type") as? String) {

  private val stream: Any
  private val declared: Long

  @Volatile
  private var read = false

  init {
    if (stream !is InputStream && stream !is Iterable<*> && stream !is Iterator<*> &&
      stream !is Sequence<*>) {
      throw ctx.makeError("binary_source_refused", "binary.stream() takes an InputStream, " +
        "or an Iterable, Iterator or Sequence of bytes.")
    }
    val given = opts?.get("size")
    if (given != null && !((given is Int || given is Long) && 0 <= (given as Number).toLong())) {
      throw ctx.makeError("binary_source_refused", "The size given to binary.stream() is not " +
        "a whole number of bytes.")
    }
    this.stream = stream
    this.declared = (given as? Number)?.toLong() ?: -1L
  }

  override val size: Long get() = this.declared

  override val replayable: Boolean get() = false

  override val spent: Boolean get() = this.read

  // The caller's stream is closed when its request ends, read or not.
  override fun release() {
    val given = this.stream
    if (given is AutoCloseable) {
      try {
        given.close()
      } catch (err: Exception) {
        // Released as far as it can be.
      }
    }
  }

  // From an offset, the bytes before it are read and dropped: a stream
  // cannot seek, and is read once either way.
  override fun openAt(ctx: Context?, offset: Long): InputStream {
    if (this.read) {
      val msg = "A stream source is read once, and this one has been: build a new one to send " +
        "it again."
      throw ctx?.makeError("binary_source_spent", msg) ?: SdkError("binary_source_spent", msg, null)
    }
    this.read = true
    val input = when (val s = this.stream) {
      is InputStream -> s
      is Iterable<*> -> chunked(s.iterator())
      is Sequence<*> -> chunked(s.iterator())
      else -> chunked(s as Iterator<*>)
    }
    val declared = this.declared

    val counted = object : InputStream() {
      private var count = 0L
      private var ended = false

      override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n < 0) -1 else one[0].toInt() and 0xff
      }

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        val n = if (this.ended) -1 else pull(buf, off, len)
        if (n < 0) {
          if (0 <= declared && this.count != declared) {
            throw refused(ctx, "A stream source gave ${this.count} of the $declared bytes it " +
              "declared.")
          }
          return -1
        }
        this.count += n
        // A request is whole with the bytes declared, so the last go once the source has ended.
        if (0 < n && this.count == declared) {
          val more = pull(ByteArray(1), 0, 1)
          this.ended = more < 0
          this.count += maxOf(0, more)
        }
        if (0 <= declared && declared < this.count) {
          throw refused(ctx, "A stream source gave more than the $declared bytes it declared.")
        }
        return n
      }

      private fun pull(buf: ByteArray, off: Int, len: Int): Int = try {
        input.read(buf, off, len)
      } catch (err: SdkError) {
        throw err
      } catch (err: Exception) {
        // The caller's own text is not repeated, nor kept as a printed cause.
        throw refused(ctx, "The stream source failed while it was sent (" +
          err.javaClass.simpleName + ").")
      }

      override fun close() = input.close()
    }
    var skip = maxOf(0L, offset)
    val drop = ByteArray(minOf(skip, 65536L).toInt().coerceAtLeast(1))
    while (0 < skip) {
      val n = counted.read(drop, 0, minOf(skip, drop.size.toLong()).toInt())
      if (n < 0) break
      skip -= n
    }
    return counted
  }

  private fun refused(ctx: Context?, msg: String): SdkError =
    ctx?.makeError("binary_source_refused", msg) ?: SdkError("binary_source_refused", msg, null)
}

private fun chunked(chunks: Iterator<*>): InputStream = object : InputStream() {
  private var current: InputStream = InputStream.nullInputStream()

  override fun read(): Int {
    val one = ByteArray(1)
    val n = read(one, 0, 1)
    return if (n < 0) -1 else one[0].toInt() and 0xff
  }

  override fun read(buf: ByteArray, off: Int, len: Int): Int {
    while (true) {
      val n = this.current.read(buf, off, len)
      if (0 <= n) return n
      if (!chunks.hasNext()) return -1
      this.current = ByteArrayInputStream(when (val chunk = chunks.next()) {
        is ByteArray -> chunk
        is ByteBuffer -> ByteArray(chunk.remaining()).also { chunk.duplicate().get(it) }
        else -> chunk.toString().toByteArray(Charsets.UTF_8)
      })
    }
  }
}

/**
 * A download as it arrives, one chunk in memory. Its last read verifies the
 * length and the digest; it does not resume.
 */
class BinaryReadStream(private val chunks: InputStream, private val transfer: MutableMap<String, Any?>) :
  InputStream() {

  private var ended = false

  /** What the server said of this download, at its headers. */
  val info: Map<String, Any?>? get() = this.transfer["info"] as? Map<String, Any?>

  fun cancel() {
    this.ended = true
    try {
      this.chunks.close()
    } catch (e: IOException) {
      // Nothing more is read from it either way.
    }
  }

  override fun read(): Int {
    val one = ByteArray(1)
    val n = read(one, 0, 1)
    return if (n < 0) -1 else one[0].toInt() and 0xff
  }

  override fun read(buf: ByteArray, off: Int, len: Int): Int {
    if (this.ended) return -1
    val n = this.chunks.read(buf, off, len)
    if (n < 0) {
      this.ended = true
      (this.transfer["tick"] as? (Boolean) -> Unit)?.invoke(true)
    }
    return n
  }

  override fun close() = cancel()
}
