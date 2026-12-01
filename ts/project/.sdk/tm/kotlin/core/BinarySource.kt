package KOTLINPACKAGE.core

import java.io.ByteArrayInputStream
import java.io.InputStream
import java.nio.ByteBuffer

/**
 * File content a caller hands the SDK, held as given. A String is content,
 * sent encoded as UTF-8: nothing here reads a path.
 */
class BinarySource(data: ByteArray?, name: String?, type: String?) :
  BinarySourceBase("bytes", name, type) {

  val data: ByteArray = data ?: ByteArray(0)

  override val size: Long get() = this.data.size.toLong()

  override val replayable: Boolean get() = true

  override fun openAt(ctx: Context?, offset: Long): InputStream {
    val at = offset.coerceIn(0L, this.data.size.toLong()).toInt()
    return ByteArrayInputStream(this.data, at, this.data.size - at)
  }

  companion object {
    internal fun toBytes(data: Any?): ByteArray = when (data) {
      is ByteArray -> data
      is ByteBuffer -> {
        val buf = data.duplicate()
        ByteArray(buf.remaining()).also { buf.get(it) }
      }
      else -> data.toString().toByteArray(Charsets.UTF_8)
    }
  }
}
