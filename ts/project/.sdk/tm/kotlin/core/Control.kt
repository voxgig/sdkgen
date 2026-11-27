package KOTLINPACKAGE.core

/** Per-call control state: throw behaviour, explain capture, actor, paging. */
class Control {

  // Tri-state: null (default: throw), true, or false (return fallback data).
  var throwing: Boolean? = null

  var err: RuntimeException? = null

  var explain: MutableMap<String, Any?>? = null

  var actor: String = ""

  var paging: MutableMap<String, Any?>? = null

  // Set by an entity's binary handle: the slot, the direction its bytes move
  // (`read` or `write`), and after a read the bytes themselves.
  var transfer: MutableMap<String, Any?>? = null

  // Called as a binary transfer moves, at most every 100 ms and once at the end.
  var progress: ((Map<String, Any?>) -> Unit)? = null

  // Cancels a binary transfer: a flag the transfer checks between chunks.
  var signal: (() -> Boolean)? = null
}
