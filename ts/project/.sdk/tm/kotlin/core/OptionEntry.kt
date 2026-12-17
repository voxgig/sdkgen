package KOTLINPACKAGE.core

/**
 * One option of the table make-options builds: its slot, the path a caller
 * sets it at, the earlier paths a caller is refused at, and its flags.
 */
data class OptionEntry(
  val slot: Int,
  val path: String,
  val home: String?,
  val was: List<String>,
  val active: Boolean,
  val required: Boolean,
  val secret: Boolean,
  val retired: String?,
  val default: Any?,
  val feature: String?,
  val key: String?,
) {
  companion object {
    /** An entry as the generated schema carries it. */
    fun of(entry: Any?): OptionEntry? {
      val m = entry as? Map<*, *> ?: return null
      return OptionEntry(
        slot = (m["slot"] as? Number)?.toInt() ?: -1,
        path = m["path"] as? String ?: "",
        home = m["home"] as? String,
        was = (m["was"] as? List<*>)?.filterIsInstance<String>() ?: listOf(),
        active = true == m["active"],
        required = true == m["required"],
        secret = true == m["secret"],
        retired = m["retired"] as? String,
        default = m["default"],
        feature = m["feature"] as? String,
        key = m["key"] as? String,
      )
    }
  }
}
