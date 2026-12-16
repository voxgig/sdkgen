// Per-request timeout. Wraps the active transport and races each attempt
// against a deadline; if the deadline wins, the request resolves to a
// `timeout` error instead of hanging. The inner transport is left to finish
// on its own background queue, and the answer it still delivers is let go.

import Foundation

public final class TimeoutFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._timeout record).
  public var count = 0
  public var ms = 0

  public override init() {
    super.init()
    version = "0.0.1"
    name = "timeout"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    if !active {
      return
    }

    let inner = ctx.utility!.fetcher!

    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      try self.withTimeout(ctx2, url, fetchdef, inner)
    }
  }

  // Captures the inner transport's outcome from the background queue. An
  // answer no one waits for any more is let go by whichever of landing and
  // abandoning comes second.
  private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var gone = false
    var result: Value = .noval
    var err: Error? = nil
    var arrived: Int64 = Int64.max

    func land(_ result: Value, _ err: Error?, _ arrived: Int64) {
      lock.lock()
      self.result = result
      self.err = err
      self.arrived = arrived
      let abandoned = gone
      lock.unlock()
      if abandoned {
        releaseBody(result)
      }
    }

    func landed() -> Int64 {
      lock.lock()
      defer { lock.unlock() }
      return arrived
    }

    func abandon() {
      lock.lock()
      gone = true
      let held = result
      lock.unlock()
      releaseBody(held)
    }
  }

  private func withTimeout(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                           _ inner: @escaping FetcherFunc) throws -> Value {
    // A file transfer is held to its connect and idle limits instead, which
    // the core fetcher applies.
    if transferOf(ctx, fetchdef) != nil {
      return try inner(ctx, url, fetchdef)
    }

    let msLimit = foptInt(options, "ms", 30000)
    if msLimit <= 0 {
      return try inner(ctx, url, fetchdef)
    }

    // The deadline runs from here, not from the wait below: a caller paused
    // between the two would otherwise find a late response complete and take
    // it. The worker notes when it finished, so a response or a failure after
    // the deadline is a timeout however late the caller looks.
    let now = foptNow(options)
    let start = now()
    let box = Box()
    let sem = DispatchSemaphore(value: 0)

    DispatchQueue.global().async {
      var result: Value = .noval
      var err: Error? = nil
      do {
        result = try inner(ctx, url, fetchdef)
      } catch {
        err = error
      }
      box.land(result, err, now())
      sem.signal()
    }

    let remaining = max(Int64(0), Int64(msLimit) - (now() - start))
    if waitOrCancel(sem, remaining, fetchdef) {
      box.abandon()
      throw ctx.makeError("request_aborted", "request aborted")
    }
    let arrived = box.landed()
    if Int64.max == arrived || Int64(msLimit) < arrived - start {
      box.abandon()
      throw timeout(ctx, msLimit)
    }

    // Unwraps any inner exception.
    if let err = box.err {
      throw err
    }
    return box.result
  }

  // Waits for the worker up to ms, or until the caller cancels; true when
  // the caller did.
  private func waitOrCancel(_ sem: DispatchSemaphore, _ ms: Int64, _ fetchdef: VMap) -> Bool {
    guard let signal = fsignal(fetchdef) else {
      _ = sem.wait(timeout: .now() + .milliseconds(Int(ms)))
      return false
    }
    let end = DispatchTime.now() + .milliseconds(Int(ms))
    while DispatchTime.now() < end {
      if signal() { return true }
      if sem.wait(timeout: Swift.min(end, .now() + .milliseconds(10))) == .success {
        return false
      }
    }
    return signal()
  }

  private func timeout(_ ctx: Context, _ msLimit: Int) -> Error {
    track(msLimit)
    return ctx.makeError("timeout", "Request exceeded timeout of \(msLimit)ms")
  }

  private func track(_ msLimit: Int) {
    count += 1
    ms = msLimit
  }
}
