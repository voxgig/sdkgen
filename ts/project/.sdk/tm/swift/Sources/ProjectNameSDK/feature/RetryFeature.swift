// Automatic retry of transient failures with exponential backoff and
// jitter. Wraps the active transport so a single operation call may make
// several HTTP attempts. A failure is retryable when the transport throws,
// returns no value, or responds with a status in `statuses`
// (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
// `Retry-After` header overrides the computed backoff.

import Foundation

public final class RetryFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._retry record).
  private let lock = NSLock()
  public var attempts = 0
  public var retries: [VMap] = []

  public override init() {
    super.init()
    version = "0.0.1"
    name = "retry"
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
      try self.withRetry(ctx2, url, fetchdef, inner)
    }
  }

  private func withRetry(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                         _ inner: FetcherFunc) throws -> Value {
    let max = foptInt(options, "retries", 2)
    let minDelay = foptInt(options, "minDelay", 50)
    let maxDelay = foptInt(options, "maxDelay", 2000)
    let factor = foptNum(options, "factor", 2)

    var attempt = 0
    var def = fetchdef

    while true {
      var res: Value = .noval
      var err: Error? = nil
      do {
        res = try inner(ctx, url, def)
      } catch {
        err = error
      }

      if fcancelled(fetchdef) || !retryable(res, err) || attempt >= max {
        // Out of attempts (or not retryable): return the last response as-is
        // (or rethrow) to preserve pipeline semantics.
        if let err = err {
          throw err
        }
        return res
      }

      // A stream body is sent again only from its reopen, and only where the
      // method may be repeated; nothing buffers it to make it so. A file sent to
      // a link by a POST or a PATCH could be there twice, and an append to an
      // upload session is sent again from the offset that the session reads.
      let streamed = isStreamBody(gp(def, "body"))
      let moved = transferOf(ctx, def)
      let once = gp(moved, "via").asString == "link" && (gp(moved, "append").asBool == true ||
        ["PATCH", "POST"].contains((gp(def, "method").asString ?? "").uppercased()))
      if once || (streamed && !isIdempotent(ctx, def)) {
        if let err = err {
          throw err
        }
        return res
      }
      if streamed && !(gp(def, "reopen").asNative is () -> (() throws -> Data?)) {
        releaseBody(res)
        throw bodySpent(ctx, res, err, "retried")
      }

      let wait = backoff(res, attempt, minDelay, maxDelay, factor)
      track(ctx, attempt + 1, res, err, wait)
      releaseBody(res)
      try sleepMs(ctx, fetchdef, wait)
      attempt += 1

      if streamed {
        def = VMap(def.entries)
        def.entries["body"] = resendBody(fetchdef).body
      }
    }
  }

  // The SDK's own refusals: another attempt would be refused the same way.
  private static let refused: Set<String> = [
    "binary_link_refused", "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
    "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_no_client", "fetch_test_block",
    "fetch_tls", "hmac_body", "hmac_credential", "hmac_digest", "hmac_secret", "request_aborted",
  ]

  private func retryable(_ res: Value, _ err: Error?) -> Bool {
    if let err = err {
      return !RetryFeature.refused.contains((err as? ProjectNameError)?.code ?? "")
    }
    if isNil(res) {
      return true
    }
    let (status, has) = fresStatus(res)
    if !has {
      return false
    }
    let statuses: [Int]
    if let list = foptList(options, "statuses") {
      statuses = list.items.map { toInt($0) }
    } else {
      statuses = [408, 425, 429, 500, 502, 503, 504]
    }
    for s in statuses {
      if s == status {
        return true
      }
    }
    return false
  }

  private func backoff(_ res: Value, _ attempt: Int, _ minDelay: Int, _ maxDelay: Int,
                       _ factor: Double) -> Int {
    // A server-provided Retry-After wins over the computed backoff.
    let (ra, has) = retryAfter(res)
    if has {
      return ra > maxDelay ? maxDelay : ra
    }
    let baseWait = Double(minDelay) * pow(factor, Double(attempt))
    var jitter = 0
    if foptBool(options, "jitter", true) && minDelay > 0 {
      jitter = Int.random(in: 0..<minDelay)
    }
    let wait = Int(baseWait) + jitter
    return wait > maxDelay ? maxDelay : wait
  }

  private func retryAfter(_ res: Value) -> (Int, Bool) {
    let (v, has) = fresHeader(res, "retry-after")
    if !has {
      return (0, false)
    }
    let ms = retryAfterMs(v, Int64(Date().timeIntervalSince1970 * 1000))
    return ms < 0 ? (0, false) : (Int(Swift.min(Int64(Int32.max), ms)), true)
  }

  private func sleepMs(_ ctx: Context, _ fetchdef: VMap, _ ms: Int) throws {
    if fwait(options, fetchdef, ms) {
      throw abortError(ctx)
    }
  }

  private func track(_ ctx: Context, _ attempt: Int, _ res: Value, _ err: Error?, _ wait: Int) {
    let entry = VMap()
    entry.entries["attempt"] = .int(Int64(attempt))
    entry.entries["wait"] = .int(Int64(wait))
    let (status, has) = fresStatus(res)
    if has {
      entry.entries["status"] = .int(Int64(status))
    }
    if let err = err {
      entry.entries["error"] = .string(fcleanStr(ctx, errMessage(err)))
    }

    let mx = max(0, foptInt(options, "max", 1000))
    lock.lock()
    attempts += 1
    retries.append(entry)
    while retries.count > mx {
      retries.removeFirst()
    }
    lock.unlock()
  }
}
