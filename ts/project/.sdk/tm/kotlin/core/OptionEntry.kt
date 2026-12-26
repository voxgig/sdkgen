package KOTLINPACKAGE.core

/**
 * One option of the table make-options builds: its slot, the path a caller
 * sets it at, the earlier paths and form a caller is refused at, its flags,
 * and why no scheme of the SDK reads it, where none does.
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
  val earlier: OptionEarlier?,
  val default: Any?,
  val example: Any?,
  val feature: String?,
  val key: String?,
  val unused: String? = null,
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
        earlier = OptionEarlier.of(m["earlier"]),
        default = m["default"],
        example = m["example"],
        feature = m["feature"] as? String,
        key = m["key"] as? String,
        unused = m["unused"] as? String,
      )
    }
  }
}

/** A former form of an option, refused before validation: where, what kind, and the words. */
data class OptionEarlier(
  val at: String,
  val from: String,
  val code: String,
  val text: String,
) {
  companion object {
    fun of(earlier: Any?): OptionEarlier? {
      val m = earlier as? Map<*, *> ?: return null
      return OptionEarlier(
        at = m["at"] as? String ?: "",
        from = m["from"] as? String ?: "",
        code = m["code"] as? String ?: "",
        text = m["text"] as? String ?: "",
      )
    }
  }
}
