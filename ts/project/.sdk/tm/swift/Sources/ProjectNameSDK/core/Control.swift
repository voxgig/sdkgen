// ProjectName SDK - per-call control block.

import Foundation

public final class Control {
  // `throw` is a Swift keyword; the pipeline reads `throwErr == false`.
  public var throwErr: Bool? = nil
  public var err: Error? = nil
  // Explain and paging carry loose data + typed products (stored via .nat).
  public var explain: VMap? = nil
  public var actor: String = ""
  public var paging: VMap? = nil
  // Set by an entity's binary handle: the slot, the direction its bytes
  // move, and the bytes a read leaves.
  public var transfer: VMap? = nil
  // Set by an upload in parts on the calls that it makes, and told their answers.
  var heard: Heard? = nil
  // Called as a binary transfer moves, at most every 100 ms and once at the end.
  public var progress: ((VMap) -> Void)? = nil

  // Cancels the request, and a binary transfer between its chunks: true once
  // cancelled. A Task bridges its own cancel to it with
  // withTaskCancellationHandler.
  public var signal: (() -> Bool)? = nil

  public var cancelled: Bool { signal?() == true }
  // One of the point's declared response types, sent as Accept.
  public var accept: String? = nil
  // Headers for this call alone, over the client's headers option.
  public var headers: VMap? = nil

  public init() {}

  // Field for field: what a field holds is shared.
  init(copying ctrl: Control) {
    throwErr = ctrl.throwErr
    err = ctrl.err
    explain = ctrl.explain
    actor = ctrl.actor
    paging = ctrl.paging
    transfer = ctrl.transfer
    heard = ctrl.heard
    progress = ctrl.progress
    signal = ctrl.signal
    accept = ctrl.accept
    headers = ctrl.headers
  }
}
