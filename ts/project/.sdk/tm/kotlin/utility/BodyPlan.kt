package KOTLINPACKAGE.utility

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import kotlin.concurrent.thread

import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context

/**
 * A body that streams from its sources, read part by part per attempt. Only
 * a source of the binary feature's plugins makes one.
 */
class BodyPlan(val parts: List<Any>, val type: String?) {

  /**
   * A transfer's progress counter. Its report is due in two steps: the numbers
   * are taken at once, and running it calls the caller.
   */
  interface Tick : (Boolean) -> Unit {
    fun due(last: Boolean): () -> Unit

    override fun invoke(last: Boolean) = due(last)()
  }

  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  @Volatile
  var failure: RuntimeException? = null

  // The attempt whose reads count: one that lands after its request is over
  // changes nothing.
  private var attempt = 0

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
  @Synchronized
  fun open(ctx: Context?): InputStream {
    val attempt = ++this.attempt
    val transfer = ctx?.transfer
    if (transfer != null) {
      transfer["attempt"] = ((transfer["attempt"] as? Number)?.toInt() ?: 0) + 1
      transfer["count"] = 0L
    }
    val tick = transfer?.get("tick") as? Tick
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

      private fun counted(n: Int) {
        val report = synchronized(plan) {
          if (transfer != null && 0 < n && attempt == plan.attempt) {
            transfer["count"] = (transfer["count"] as Number).toLong() + n
            tick?.due(false)
          } else null
        }
        // The caller's callback runs outside the lock: one that waits never
        // holds up the call.
        report?.invoke()
      }

      private fun failed(err: RuntimeException) = synchronized(plan) {
        if (attempt == plan.attempt) {
          plan.failure = err
        }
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
              counted(n)
              return n
            }
            input.close()
            this.reader = null
            input = current()
          }
          return -1
        } catch (err: RuntimeException) {
          failed(err)
          throw IOException(err.message, err)
        } catch (err: IOException) {
          failed(err.cause as? RuntimeException ?: java.io.UncheckedIOException(err.message, err))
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

  /**
   * A request that declares no bytes is whole with its headers, so what its
   * sources give is seen before they go.
   */
  fun checkEmpty(ctx: Context, body: InputStream, signal: java.util.concurrent.Future<*>?) {
    if (0L != this.size) return
    val seen = java.util.concurrent.CompletableFuture<Int>()
    thread(isDaemon = true) {
      try {
        seen.complete(body.read())
      } catch (err: Throwable) {
        seen.completeExceptionally(err)
      }
    }
    try {
      awaitUntil(seen, signal)
    } catch (err: Exception) {
      throw this.failure ?: ctx.makeError("request_aborted", "request aborted")
    }
  }

  /** The request has ended: every reader it opened is closed, every source released. */
  fun release() {
    synchronized(this) { this.attempt++ }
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
