package KOTLINPACKAGE.core

/** One entry of a point's `args.params`, as the model declares it. */
data class ParamDef(
  val name: String?,
  val orig: String? = null,
  val type: String? = null,
  val kind: String? = null,
  val reqd: Boolean = false,
  val example: Any? = null,
) {
  companion object {
    /** One entry of a point's `args.params`; null for one that is not a map. */
    fun of(entry: Any?): ParamDef? {
      val m = entry as? Map<*, *> ?: return null
      return ParamDef(
        m["name"] as? String, m["orig"] as? String, m["type"] as? String,
        m["kind"] as? String, true == m["reqd"], m["example"],
      )
    }

    /** A point's `args.params` as records: the one place the map form becomes them. */
    fun list(point: Map<*, *>?): List<ParamDef> {
      val params = (point?.get("args") as? Map<*, *>)?.get("params") as? List<*> ?: return emptyList()
      return params.mapNotNull { of(it) }
    }
  }
}
