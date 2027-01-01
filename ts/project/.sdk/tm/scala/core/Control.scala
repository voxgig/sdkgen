package SCALAPACKAGE.core

import java.util.{Map => JMap}

// Per-call control state: throw behaviour, explain capture, actor, paging.
class Control extends Cloneable {

  // Tri-state: null (default: throw), TRUE, or FALSE (return fallback data).
  var throwing: java.lang.Boolean = null

  var err: RuntimeException = null

  var explain: JMap[String, Object] = null

  var actor: String = ""

  var paging: JMap[String, Object] = null

  // Set by an entity's binary handle: the slot, the direction its bytes
  // move, and the bytes a read leaves.
  var transfer: JMap[String, Object] = null

  // Called as a binary transfer moves, at most every 100 ms and once at the
  // end: a Scala function or a java Consumer of the progress map.
  var progress: Object = null

  // Cancels the request: done, by cancel or completion, cancels the call,
  // and a binary transfer between its chunks.
  var signal: java.util.concurrent.Future[_] = null

  def cancelled: Boolean = signal != null && signal.isDone

  // Set by an upload in parts on the calls that it makes, and told their answers.
  var heard: Heard = null

  // One of the point's declared response types, sent as Accept.
  var accept: String = null

  // Headers for this call alone, over the client's headers option.
  var headers: JMap[String, Object] = null

  // Field for field: what a field holds is shared.
  override def clone(): Control = super.clone().asInstanceOf[Control]
}

object Control {
  def abortedError(ctx: Context): SdkError =
    ctx.makeError("request_aborted", "The request was cancelled by its signal.")
}
