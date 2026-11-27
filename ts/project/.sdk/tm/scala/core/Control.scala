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

  // Called as a binary transfer moves, at most every 100 ms and once at the
  // end: a Scala function or a java Consumer of the progress map.
  var progress: Object = null

  // Cancels a binary transfer. The JVM transport has no abort signal, so the
  // caller's flag is read between chunks: a `() => Boolean` that answers true
  // once cancelled, or an AtomicBoolean.
  var signal: Object = null

  def aborted(): Boolean = signal match {
    case f: Function0[_] => java.lang.Boolean.TRUE == f.asInstanceOf[Function0[Object]]()
    case b: java.util.concurrent.atomic.AtomicBoolean => b.get()
    case _ => false
  }
}

object Control {
  def abortedError(ctx: Context): SdkError =
    ctx.makeError("request_aborted", "The request was cancelled by its signal.")
}
