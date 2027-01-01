package KOTLINPACKAGE.core

/** Per-call control state: throw behaviour, explain capture, actor, paging. */
class Control : Cloneable {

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

  // Cancels the request: done, by cancel or completion, cancels the call,
  // and a binary transfer between its chunks.
  var signal: java.util.concurrent.Future<*>? = null

  val cancelled: Boolean get() = signal?.isDone == true

  // Set by an upload in parts on the calls that it makes, and told their answers.
  var heard: Heard? = null

  // One of the point's declared response types, sent as Accept.
  var accept: String? = null

  // Headers for this call alone, over the client's headers option.
  var headers: MutableMap<String, Any?>? = null

  // Field for field: what a field holds is shared.
  public override fun clone(): Control = super.clone() as Control
}
