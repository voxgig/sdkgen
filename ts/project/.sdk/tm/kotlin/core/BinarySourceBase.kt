package KOTLINPACKAGE.core

import java.io.InputStream

/**
 * What every source answers: its size when known, whether it can be read
 * again for another attempt, and a fresh reader of its content. A source
 * serialised anywhere is described, never copied, and never names a path.
 */
abstract class BinarySourceBase(val kind: String, val name: String?, type: String?) {

  val type: String? = if (type.isNullOrEmpty()) null else type

  /** The size in bytes, or -1 when it is not known. */
  abstract val size: Long

  abstract val replayable: Boolean

  // A source that is not replayable and has been read.
  open val spent: Boolean get() = false

  /** A fresh reader of the content, for one attempt. */
  open fun open(ctx: Context?): InputStream = openAt(ctx, 0)

  /** A reader of the content from an offset, for one attempt. */
  abstract fun openAt(ctx: Context?, offset: Long): InputStream

  /** Lets go of what the source holds once its request has ended. */
  open fun release() {}

  fun describe(): MutableMap<String, Any?> {
    val desc = linkedMapOf<String, Any?>("binary\$" to this.kind)
    if (0 <= this.size) {
      desc["size"] = if (this.size <= Int.MAX_VALUE) this.size.toInt() else this.size
    }
    if (this.type != null) {
      desc["type"] = this.type
    }
    return desc
  }

  override fun toString(): String = describe().toString()
}
