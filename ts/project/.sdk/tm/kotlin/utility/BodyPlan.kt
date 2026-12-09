package KOTLINPACKAGE.utility

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream

import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context

/**
 * A body that streams from its sources, read part by part per attempt. Only
 * a source of the binary feature's plugins makes one.
 */
class BodyPlan(val parts: List<Any>, val type: String?) {

  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  @Volatile
  var failure: RuntimeException? = null

  // Every reader an attempt opened, closed when the request ends.
  private val readers = java.util.concurrent.CopyOnWriteArrayList<InputStream>()

  /** The sum of the parts' sizes, or -1 when one is not known. */
  val size: Long
    get() {
      var size = 0L
      for (part in this.parts) {
        val n = if (part is BinarySourceBase) part.size else (part as ByteArray).size.toLong()
        if (n < 0) return -1
        size += n
      }
      return size
    }

  val replayable: Boolean get() = this.parts.all { it !is BinarySourceBase || it.replayable }

  val spent: Boolean get() = this.parts.any { it is BinarySourceBase && it.spent }

  /** One attempt's body, at constant memory, counted into the transfer. */
  @Suppress("UNCHECKED_CAST")
  fun open(ctx: Context?): InputStream {
    val transfer = ctx?.transfer
    if (transfer != null) {
      transfer["attempt"] = ((transfer["attempt"] as? Number)?.toInt() ?: 0) + 1
      transfer["count"] = 0L
    }
    val tick = transfer?.get("tick") as? (Boolean) -> Unit
    val plan = this

    val body = object : InputStream() {
      private var at = 0
      private var reader: InputStream? = null

      private fun current(): InputStream? {
        while (this.reader == null && this.at < plan.parts.size) {
          val part = plan.parts[this.at++]
          if (part is BinarySourceBase) {
            this.reader = part.open(ctx)
          } else if ((part as ByteArray).isNotEmpty()) {
            this.reader = ByteArrayInputStream(part)
          }
        }
        return this.reader
      }

      override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n < 0) -1 else one[0].toInt() and 0xff
      }

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        try {
          var input = current()
          while (input != null) {
            val n = input.read(buf, off, len)
            if (0 <= n) {
              if (transfer != null && 0 < n) {
                transfer["count"] = (transfer["count"] as Number).toLong() + n
                tick?.invoke(false)
              }
              return n
            }
            input.close()
            this.reader = null
            input = current()
          }
          return -1
        } catch (err: RuntimeException) {
          plan.failure = err
          throw IOException(err.message, err)
        } catch (err: IOException) {
          plan.failure = err.cause as? RuntimeException ?: java.io.UncheckedIOException(err.message, err)
          throw err
        }
      }

      override fun close() {
        this.reader?.close()
        this.reader = null
      }
    }
    this.readers.add(body)
    return body
  }

  /** The request has ended: every reader it opened is closed, every source released. */
  fun release() {
    for (reader in this.readers) {
      try {
        reader.close()
      } catch (err: Exception) {
        // Nothing more is read from it either way.
      }
    }
    this.readers.clear()
    for (part in this.parts) {
      if (part is BinarySourceBase) {
        try {
          part.release()
        } catch (err: RuntimeException) {
          // Released as far as it can be.
        }
      }
    }
  }

  fun describe(): MutableMap<String, Any?> {
    val desc = linkedMapOf<String, Any?>("binary\$" to "stream")
    val size = this.size
    if (0 <= size) {
      desc["size"] = if (size <= Int.MAX_VALUE) size.toInt() else size
    }
    if (this.type != null) {
      desc["type"] = this.type
    }
    return desc
  }

  override fun toString(): String = describe().toString()
}
