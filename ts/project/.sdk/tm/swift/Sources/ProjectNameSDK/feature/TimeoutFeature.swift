// Per-request timeout. Wraps the active transport and races each attempt, its
// answer's body included, against a deadline; if the deadline wins, the
// request resolves to a `timeout` error instead of hanging. The inner
// transport works on its own thread and its own copy of the call; past the
// deadline its signal is set, and an answer that still comes is let go.

import Foundation

public final class TimeoutFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._timeout record).
  private let lock = NSLock()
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

  // Captures the inner transport's outcome from the worker. The caller may
  // look, after the deadline, as the losing racer writes. An answer no one
  // waits for any more is let go by whichever of landing and abandoning comes
  // second.
  private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var gone = false
    private var landed: (result: Value, err: Error?, arrived: Int64)?

    func land(_ result: Value, _ err: Error?, _ arrived: Int64) {
      lock.lock()
      landed = (result, err, arrived)
      let abandoned = gone
      lock.unlock()
      if abandoned {
        releaseBody(result)
      }
    }

    func look() -> (result: Value, err: Error?, arrived: Int64)? {
      lock.lock()
      defer { lock.unlock() }
      return landed
    }

    func abandon() {
      lock.lock()
      gone = true
      let held = landed?.result
      lock.unlock()
      if let held = held {
        releaseBody(held)
      }
    }
  }

  // An attempt's own copy of what a transport writes on a call: past the
  // deadline it goes on writing while the caller reads the call. keep hands
  // those writes back, once the caller has taken the attempt's answer.
  private final class Apart: @unchecked Sendable {
    let ctx: Context
    let fetchdef: VMap
    private let live: Context
    private var kept: [(live: VMap, own: VMap)] = []

    init(_ live: Context, _ fetchdef: VMap) {
      self.live = live
      ctx = Context(copying: live)
      ctx.links = cleanCallLinks(live)
      self.fetchdef = VMap(fetchdef.entries)
      ctx.ctrl = Control(copying: live.ctrl)
      ctx.ctrl.explain = live.ctrl.explain.map(mine)
      let headers = fetchdef.entries["headers"]?.asMap
      let own = headers.map(mine)
      if let own = own {
        self.fetchdef.entries["headers"] = .map(own)
      }
      if let spec = live.spec {
        ctx.spec = Spec(copying: spec)
        if let own = own, spec.headers === headers {
          ctx.spec?.headers = own
        }
      }
    }

    private func mine(_ live: VMap) -> VMap {
      let own = VMap(live.entries)
      kept.append((live, own))
      return own
    }

    func keep() {
      live.out = ctx.out
      for hand in kept {
        hand.live.entries = hand.own.entries
      }
    }
  }

  // The attempt holds its context, and so the client. The worker takes the
  // call out of it before it signals, since its thread can release the block
  // after the caller has woken and let the client go.
  private final class Attempt: @unchecked Sendable {
    private var run: (() throws -> Value)?

    init(_ run: @escaping () throws -> Value) {
      self.run = run
    }

    func take() -> (() throws -> Value)? {
      defer { run = nil }
      return run
    }
  }

  private static func perform(_ attempt: Attempt, _ box: Box?, _ now: () -> Int64) {
    guard let run = attempt.take() else { return }
    do {
      let result = try run()
      // No box is left once the caller has gone, so no one takes the answer.
      guard let box = box else { return releaseBody(result) }
      box.land(result, nil, now())
    } catch {
      box?.land(.noval, error, now())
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
    let apart = Apart(ctx, fetchdef)
    let lapse = Lapse()
    let signal = fsignal(fetchdef)
    let done: () -> Bool = { lapse.ended || true == signal?() }
    apart.fetchdef.entries["signal"] = .nat(done)
    let attempt = Attempt { try readAhead(apart.ctx, inner(apart.ctx, url, apart.fetchdef), lapse) }

    // A thread of its own: callers can hold every thread of the global queue.
    // An error in the box holds the context too, so the worker holds the box
    // weakly.
    Thread.detachNewThread { [weak box] in
      TimeoutFeature.perform(attempt, box, now)
      sem.signal()
    }

    let remaining = max(Int64(0), Int64(msLimit) - (now() - start))
    // The signal ends the body too, whose text may then look whole.
    if waitOrCancel(sem, remaining, signal) || true == signal?() {
      lapse.end()
      box.abandon()
      throw ctx.makeError("request_aborted", "request aborted")
    }
    guard let landed = box.look(), landed.arrived - start <= Int64(msLimit) else {
      lapse.end()
      box.abandon()
      throw timeout(ctx, msLimit)
    }
    apart.keep()

    // Unwraps any inner exception.
    if let err = landed.err {
      throw err
    }
    return landed.result
  }

  // Waits for the worker up to ms, or until the caller cancels; true when
  // the caller did.
  private func waitOrCancel(_ sem: DispatchSemaphore, _ ms: Int64, _ signal: (() -> Bool)?) -> Bool {
    guard let signal = signal else {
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
    lock.lock()
    count += 1
    ms = msLimit
    lock.unlock()
  }
}
