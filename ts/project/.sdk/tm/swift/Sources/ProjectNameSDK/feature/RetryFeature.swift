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
      // method may be repeated; nothing buffers it to make it so.
      let streamed = isStreamBody(gp(def, "body"))
      if streamed && !isIdempotent(ctx, def) {
        if let err = err {
          throw err
        }
        return res
      }
      if streamed && !(gp(def, "reopen").asNative is () -> (() throws -> Data?)) {
        releaseBody(res)
        throw spent(ctx, res, err)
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

  private func spent(_ ctx: Context, _ res: Value, _ err: Error?) -> ProjectNameError {
    let (status, _) = fresStatus(res)
    let failed = err.map { errMessage($0) } ?? "status \(status)"
    let out = ctx.makeError("binary_source_spent", "The request failed (" + failed +
      ") and is not retried: its body is a stream, which cannot be sent again.")
    out.cause = err.map { $0 as Any } ?? res
    return out
  }

  // The SDK's own refusals: another attempt would be refused the same way.
  private static let refused: Set<String> = [
    "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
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
    let ms = RetryFeature.retryAfterMs(v, Int64(Date().timeIntervalSince1970 * 1000))
    return ms < 0 ? (0, false) : (ms, true)
  }

  private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                               "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

  private static let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

  // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else -1.
  static func retryAfterMs(_ value: String, _ now: Int64) -> Int {
    let s = Array(value.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).utf8)
    let isDigit = { (c: UInt8) in c >= 48 && c <= 57 }
    if !s.isEmpty && s.allSatisfy(isDigit) {
      return s.count > 6 ? Int(Int32.max) : Int(String(decoding: s, as: UTF8.self))! * 1000
    }
    let text = { (from: Int, to: Int) in String(decoding: s[from..<to], as: UTF8.self) }
    let num = { (from: Int, to: Int) -> Int in
      s[from..<to].allSatisfy(isDigit) ? Int(text(from, to))! : -1
    }
    guard s.count == 29, text(3, 5) == ", ", s[7] == 32, s[11] == 32, s[16] == 32,
          s[19] == 58, s[22] == 58, text(25, 29) == " GMT", days.contains(text(0, 3)),
          let mi = months.firstIndex(of: text(8, 11)) else {
      return -1
    }
    let (day, year, hour, min, sec) = (num(5, 7), num(12, 16), num(17, 19), num(20, 22), num(23, 25))
    if day < 1 || day > 31 || year < 0 || hour < 0 || hour > 23 || min < 0 || min > 59 ||
      sec < 0 || sec > 60 {
      return -1
    }
    var y = year
    let m = mi + 1
    if m <= 2 { y -= 1 }
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let epochDays = Int64(era * 146097 + doe - 719468)
    let at = (((epochDays * 24 + Int64(hour)) * 60 + Int64(min)) * 60 + Int64(sec)) * 1000
    return Int(Swift.min(Int64(Int32.max), Swift.max(0, at - now)))
  }

  private func sleepMs(_ ctx: Context, _ fetchdef: VMap, _ ms: Int) throws {
    if fwait(options, fetchdef, ms) {
      throw ctx.makeError("request_aborted", "request aborted")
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
