// Client-side rate limiting via a token bucket. Each request consumes a
// token; when the bucket is empty the request waits until the bucket refills
// at `rate` tokens per second (with capacity `burst`, default: rate). This
// keeps the client under a server's published quota rather than discovering
// it via 429s. The clock (`now`) and the wait (`sleep`) are injectable so the
// accounting can be tested deterministically.

import Foundation

public final class RatelimitFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?
  private let lock = NSLock()
  private var tokens: Double = 0
  private var last: Int64 = 0

  // Activity tracking (mirrors the ts client._ratelimit record).
  public var throttled = 0
  public var waitMs = 0

  public override init() {
    super.init()
    version = "0.0.1"
    name = "ratelimit"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    if !active {
      return
    }

    let rate = foptNum(options, "rate", 5)
    let burst = foptNum(options, "burst", rate)
    tokens = burst
    last = foptNow(options)()

    let inner = ctx.utility!.fetcher!

    // A request to another origin is not the API's to pace.
    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      if nil == bareOf(ctx2, url, fetchdef) && fwait(self.options, fetchdef, self.reserve()) {
        throw ctx2.makeError("request_aborted", "request aborted")
      }
      return try inner(ctx2, url, fetchdef)
    }
  }

  // Refill, then reserve this call's token before any wait, under the lock:
  // a negative count is the calls already queued, so overlapping calls pace
  // in turn.
  private func reserve() -> Int {
    let rate = foptNum(options, "rate", 5)
    let burst = foptNum(options, "burst", rate)

    lock.lock()
    defer { lock.unlock() }

    let now = foptNow(options)()
    let elapsed = now - last
    last = now
    tokens = min(burst, tokens + (Double(elapsed) / 1000.0) * rate) - 1

    if tokens >= 0 {
      return 0
    }

    let wait = Int(ceil((-tokens / rate) * 1000))
    track(wait)
    return wait
  }

  private func track(_ wait: Int) {
    throttled += 1
    waitMs += wait
  }
}
