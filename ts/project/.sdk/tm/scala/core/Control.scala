package SCALAPACKAGE.core

import java.util.{Map => JMap}

// Per-call control state: throw behaviour, explain capture, actor, paging.
class Control {

  // Tri-state: null (default: throw), TRUE, or FALSE (return fallback data).
  var throwing: java.lang.Boolean = null

  var err: RuntimeException = null

  var explain: JMap[String, Object] = null

  var actor: String = ""

  var paging: JMap[String, Object] = null

  // Set by an entity's binary handle: the slot, the direction its bytes
  // move, and the bytes a read leaves.
  var transfer: JMap[String, Object] = null

  // Cancels the request: done, by cancel or completion, cancels the call.
  var signal: java.util.concurrent.Future[_] = null

  def cancelled: Boolean = signal != null && signal.isDone
  // One of the point's declared response types, sent as Accept.
  var accept: String = null
}
