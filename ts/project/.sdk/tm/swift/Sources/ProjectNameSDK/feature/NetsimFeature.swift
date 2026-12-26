// Network behaviour simulation. Wraps the active transport (the live HTTP
// fetch or the `test` feature's in-memory mock) and injects realistic network
// conditions so offline unit tests can exercise slowness, transient failures,
// rate limiting and outages deterministically.
//
// Every injection mode is counter-driven (per client instance) so tests are
// reproducible without mocking timers. `failRate` adds optional pseudo-random
// failures via a seeded LCG for coverage-style testing.

import Foundation

public final class NetsimFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?
  private var faults: (Context, Value, VMap?) -> Value = { _, res, _ in res }

  // The generator's seed and the activity tracking (mirrors the ts
  // client._netsim record) change under the lock.
  private let lock = NSLock()
  private var seed: Int64 = 0
  public var calls = 0
  public var applied: [VMap] = []

  public override init() {
    super.init()
    version = "0.0.1"
    name = "netsim"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    seed = Int64(foptInt(options, "seed", 0))
    if seed == 0 {
      seed = 1
    }
    faults = bodyFaults(gp(options, "body").asMap, foptSleep(options))

    if !active {
      return
    }

    let inner = ctx.utility!.fetcher!

    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      try self.simulate(ctx2, url, fetchdef, inner)
    }
  }

  private func simulate(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                        _ inner: FetcherFunc) throws -> Value {
    let opts = options
    lock.lock()
    calls += 1
    let call = calls
    lock.unlock()

    // Record the simulated conditions for test/debug inspection.
    let applied = VMap()

    // Total outage: every call fails at the transport level.
    if foptBool(opts, "offline", false) {
      try sleepMs(ctx, fetchdef, pickLatency())
      applied.entries["offline"] = .bool(true)
      track(ctx, applied)
      throw ctx.makeError("netsim_offline",
        "Simulated network offline (URL was: \"\(url)\")")
    }

    // Connection-level errors for the first N calls (e.g. ECONNRESET).
    if call <= foptInt(opts, "errorTimes", 0) {
      try sleepMs(ctx, fetchdef, pickLatency())
      applied.entries["error"] = .bool(true)
      track(ctx, applied)
      throw ctx.makeError("netsim_conn",
        "Simulated connection error (call \(call))")
    }

    // Rate-limit responses (HTTP 429 + Retry-After) for the first N calls.
    if call <= foptInt(opts, "rateLimitTimes", 0) {
      try sleepMs(ctx, fetchdef, pickLatency())
      applied.entries["rateLimited"] = .bool(true)
      track(ctx, applied)
      let extra = VMap()
      extra.entries["statusText"] = .string("Too Many Requests")
      let headers = VMap()
      headers.entries["retry-after"] = .string(String(foptInt(opts, "retryAfter", 0)))
      extra.entries["headers"] = .map(headers)
      return NetsimFeature.respond(429, .noval, extra)
    }

    // Retryable failure status for the first N calls, or every Nth call,
    // or pseudo-randomly at `failRate`.
    let failStatus = foptInt(opts, "failStatus", 503)
    let failEvery = foptInt(opts, "failEvery", 0)
    let failByCount = call <= foptInt(opts, "failTimes", 0)
    let failByEvery = failEvery > 0 && call % failEvery == 0
    let failRate = foptNum(opts, "failRate", 0)
    let failByRate = failRate > 0 && rand() < failRate
    if failByCount || failByEvery || failByRate {
      try sleepMs(ctx, fetchdef, pickLatency())
      applied.entries["failStatus"] = .int(Int64(failStatus))
      track(ctx, applied)
      let extra = VMap()
      extra.entries["statusText"] = .string("Simulated Failure")
      return NetsimFeature.respond(failStatus, .noval, extra)
    }

    // Otherwise: apply latency then delegate to the real transport.
    let latency = pickLatency()
    applied.entries["latency"] = .int(Int64(latency))
    track(ctx, applied)
    try sleepMs(ctx, fetchdef, latency)
    let answered = try inner(ctx, url, fetchdef)
    return faults(ctx, answered, fetchdef)
  }

  // PickLatency yields ms: a fixed number, or a uniform sample from {min,max}.
  private func pickLatency() -> Int {
    let l = gp(options, "latency")
    if isNil(l) {
      return 0
    }
    if let lm = l.asMap {
      let mn = foptInt(lm, "min", 0)
      let mx = foptInt(lm, "max", mn)
      if mx <= mn {
        return mn
      }
      return mn + Int(rand() * Double(mx - mn))
    }
    let fixedMs = foptInt(options, "latency", 0)
    return fixedMs < 0 ? 0 : fixedMs
  }

  private func sleepMs(_ ctx: Context, _ fetchdef: VMap, _ ms: Int) throws {
    if fwait(options, fetchdef, ms) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  // Rand yields a deterministic 0..1 pseudo-random via a linear congruential
  // generator. `&*`/`&+` avoid overflow traps on the 64-bit accumulator.
  private func rand() -> Double {
    lock.lock()
    defer { lock.unlock() }
    seed = (seed &* 1103515245 &+ 12345) & 0x7fffffff
    return Double(seed) / Double(0x7fffffff)
  }

  private func track(_ ctx: Context, _ applied: VMap) {
    let mx = max(0, foptInt(options, "max", 1000))
    lock.lock()
    self.applied.append(applied)
    while self.applied.count > mx {
      self.applied.removeFirst()
    }
    let (calls, all) = (self.calls, self.applied)
    lock.unlock()
    if let explain = ctx.ctrl.explain {
      let obj = VMap()
      obj.entries["calls"] = .int(Int64(calls))
      let list = VList()
      for a in all {
        list.items.append(.map(a))
      }
      obj.entries["applied"] = .list(list)
      explain.entries["netsim"] = .map(obj)
    }
  }

  // Respond builds a transport-shaped response (matching the test feature's
  // mock) that the result pipeline understands.
  private static func respond(_ status: Int, _ data: Value, _ extra: VMap?) -> Value {
    let res = VMap()
    res.entries["status"] = .int(Int64(status))
    res.entries["statusText"] = .string("OK")
    let captured = data
    res.entries["json"] = .nat({ () -> Value in captured } as NativeCall0)
    res.entries["body"] = .nat(Data("not-used".utf8))
    res.entries["headers"] = .map(VMap())
    if let extra = extra {
      for (k, v) in extra.entries {
        res.entries[k] = v
      }
    }
    return .map(res)
  }
}
