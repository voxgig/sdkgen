// ProjectName SDK utility: transfer - what a file transfer is held to on the
// wire: the hop rule for a redirect, connect and idle limits instead of a
// deadline, a retry that never replays a spent stream, and the bytes it moved.

import Foundation

let transferConnect = 10000
let transferIdle = 30000

private let loopbackHosts: Set<String> = ["127.0.0.1", "[::1]", "::1", "localhost"]

private let idempotentMethods: Set<String> = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"]

private let nullBodyStatus: Set<Int64> = [101, 103, 204, 205, 304]

// The transfer record a request carries: the fetch definition's mark, else
// the call's own.
func transferOf(_ ctx: Context?, _ fetchdef: VMap? = nil) -> VMap? {
  return gp(fetchdef, "transfer").asMap ?? ctx?.transfer ?? ctx?.ctrl.transfer
}

private func binaryOption(_ ctx: Context?, _ name: String) -> Value {
  let options = ctx?.options ?? ctx?.client?.optionsMap()
  return gpath(options, "feature", "binary", name)
}

private func limit(_ value: Value, _ fallback: Int) -> Int {
  switch value {
  case .int(let n) where 0 <= n:
    return Int(n)
  case .double(let d) where 0 <= d && d.isFinite:
    return Int(d)
  default:
    return fallback
  }
}

// Zero switches a limit off.
func transferLimits(_ ctx: Context?) -> (connect: Int, idle: Int) {
  return (limit(binaryOption(ctx, "connect"), transferConnect),
    limit(binaryOption(ctx, "idle"), transferIdle))
}

func transferHosts(_ ctx: Context?) -> [String] {
  return (binaryOption(ctx, "hosts").asList?.items ?? []).compactMap { host -> String? in
    guard let name = host.asString?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
      return nil
    }
    return name.lowercased()
  }
}

func isUpload(_ transfer: VMap?, _ fetchdef: VMap?) -> Bool {
  return gp(transfer, "direction").asString == "write" || !isNil(gp(fetchdef, "body"))
}

// The bytes a transfer moved, for a record of it; never the bytes themselves.
func transferMoved(_ ctx: Context) -> (slot: String, direction: String, bytes: Int64)? {
  guard let transfer = transferOf(ctx) else {
    return nil
  }
  let direction = gp(transfer, "direction").asString ?? ""
  var bytes: Int64 = 0
  if let count = gp(transfer, "count").asInt {
    bytes = count
  } else {
    let body = direction == "read" ? gp(transfer, "bytes") : (ctx.spec?.body ?? .noval)
    if let text = body.asString {
      bytes = Int64(text.utf8.count)
    } else if let data = bytesOf(body) {
      bytes = Int64(data.count)
    }
  }
  return (slot: gp(transfer, "slot").asString ?? "", direction: direction, bytes: bytes)
}

// A capability URL on another origin is a secret from the moment it is
// seen: the whole of it, and what its query carries.
func registerCapability(_ ctx: Context?, _ url: String) {
  guard let ctx = ctx, let add = ctx.utility?.cleanAdd, let parts = URLComponents(string: url) else {
    return
  }
  add(ctx, .string(url))
  let host = (parts.host ?? "") + (parts.port.map { ":\($0)" } ?? "")
  let query = parts.percentEncodedQuery ?? ""
  add(ctx, .string(host + parts.percentEncodedPath + (query.isEmpty ? "" : "?" + query)))
  if !query.isEmpty {
    add(ctx, .string(query))
    for item in parts.queryItems ?? [] {
      if let value = item.value, !value.isEmpty {
        add(ctx, .string(value))
      }
    }
  }
}

private func isLoopback(_ parts: URLComponents) -> Bool {
  return loopbackHosts.contains((parts.host ?? "").lowercased())
}

private func originKey(_ parts: URLComponents) -> String {
  let scheme = parts.scheme?.lowercased() ?? ""
  return scheme + "://" + (parts.host ?? "").lowercased() + ":" +
    String(parts.port ?? (scheme == "https" ? 443 : 80))
}

// Why a file transfer may not take a redirect hop, or nil.
func hopRefusal(_ ctx: Context?, _ transfer: VMap?, _ fetchdef: VMap?, _ from: String, _ to: String)
  -> String?
{
  guard let source = URLComponents(string: from), let target = URLComponents(string: to) else {
    return "it leaves http and https"
  }
  let scheme = target.scheme?.lowercased() ?? ""
  if scheme != "http" && scheme != "https" {
    return "it leaves http and https"
  }
  if source.scheme?.lowercased() == "https" && scheme == "http" {
    return "it leaves https for http"
  }
  if originKey(source) == originKey(target) {
    return nil
  }
  let hosts = transferHosts(ctx)
  let host = (target.host ?? "").lowercased()
  let listed = hosts.contains(host) || hosts.contains(host + (target.port.map { ":\($0)" } ?? ""))
  if isUpload(transfer, fetchdef) && !listed {
    return "an upload never follows a redirect to another origin"
  }
  if !hosts.isEmpty && !listed {
    return "its host is not one the binary feature's hosts option names"
  }
  if scheme == "http" && !listed && !(isLoopback(source) && isLoopback(target)) {
    return "another origin is reached only over https"
  }
  return nil
}

func redirectRefused(_ ctx: Context?, _ status: Int64, _ why: String) -> ProjectNameError {
  let message = "The file transfer was answered by a redirect (\(status)) that it does not follow: " +
    why + "."
  return ctx?.makeError("binary_redirect_refused", message) ??
    ProjectNameError("binary_redirect_refused", message, nil)
}

// A method whose request may be sent again with the same effect, or one the
// idempotency feature keyed.
func isIdempotent(_ ctx: Context?, _ fetchdef: VMap?) -> Bool {
  let given = (gp(fetchdef, "method").asString ?? "GET").uppercased()
  if idempotentMethods.contains(given.isEmpty ? "GET" : given) {
    return true
  }
  let options = ctx?.options ?? ctx?.client?.optionsMap()
  let configured = gpath(options, "feature", "idempotency", "header").asString ?? ""
  let name = (configured.isEmpty ? "idempotency-key" : configured).lowercased()
  return (gp(fetchdef, "headers").asMap?.entries.keys ?? []).contains { $0.lowercased() == name }
}

// A body read as it is sent, which cannot be read again.
func isStreamBody(_ body: Value) -> Bool {
  return body.asNative is (() throws -> Data?)
}

// The body for another attempt: a stream only from its reopen, never a
// stream read twice and never one buffered to make it re-sendable.
func resendBody(_ fetchdef: VMap?) -> (body: Value, spent: Bool) {
  let body = gp(fetchdef, "body")
  if !isStreamBody(body) {
    return (body: body, spent: false)
  }
  if let reopen = gp(fetchdef, "reopen").asNative as? () -> (() throws -> Data?) {
    return (body: .nat(reopen()), spent: false)
  }
  return (body: .noval, spent: true)
}

func transferTimeout(_ ctx: Context?, _ kind: String, _ ms: Int) -> ProjectNameError {
  let message = "File transfer " + (kind == "connect" ?
    "did not start within its connect timeout" : "moved no byte within its idle timeout") +
    " of \(ms)ms"
  let err = ctx?.makeError("timeout", message) ?? ProjectNameError("timeout", message, nil)
  err.timeout = vm(("kind", .string(kind)), ("ms", .int(Int64(ms))))
  return err
}

// The clock of one timed exchange: connect until the first byte moves either
// way, then idle between bytes. Each wait in the exchange asks it whether a
// limit has lapsed, so an expiry fails the read waiting on it.
final class TransferWatch {
  private let lock = NSLock()
  private let ctx: Context?
  private let connect: Int
  private let idle: Int
  private var last = Date()
  private var started = false
  private(set) var expired: ProjectNameError? = nil

  init(_ ctx: Context?, _ connect: Int, _ idle: Int) {
    self.ctx = ctx
    self.connect = connect
    self.idle = idle
  }

  func moved() {
    lock.lock()
    started = true
    last = Date()
    lock.unlock()
  }

  // The lapsed limit, once and for good.
  func lapsed() -> ProjectNameError? {
    lock.lock()
    defer { lock.unlock() }
    if expired == nil {
      let ms = started ? idle : connect
      if 0 < ms && Double(ms) / 1000 <= Date().timeIntervalSince(last) {
        expired = transferTimeout(ctx, started ? "idle" : "connect", ms)
      }
    }
    return expired
  }
}

// A reader pumped on a thread of its own, so a read that never returns
// still lets its waiter see a lapsed limit.
private final class TimedReader {
  private let lock = NSLock()
  private let ready = DispatchSemaphore(value: 0)
  private var chunks: [Data] = []
  private var done = false
  private var failure: Error? = nil

  init(_ source: @escaping () throws -> Data?) {
    Thread.detachNewThread { [self] in
      while true {
        do {
          let chunk = try source()
          lock.lock()
          if let chunk = chunk {
            chunks.append(chunk)
          } else {
            done = true
          }
          lock.unlock()
          ready.signal()
          if chunk == nil {
            return
          }
        } catch {
          lock.lock()
          failure = error
          done = true
          lock.unlock()
          ready.signal()
          return
        }
      }
    }
  }

  func next(_ watch: TransferWatch) throws -> Data? {
    while true {
      if let lapsed = watch.lapsed() {
        throw lapsed
      }
      lock.lock()
      if !chunks.isEmpty {
        let chunk = chunks.removeFirst()
        lock.unlock()
        watch.moved()
        return chunk
      }
      if done {
        let failed = failure
        lock.unlock()
        if let failed = failed {
          throw failed
        }
        return nil
      }
      lock.unlock()
      _ = ready.wait(timeout: .now() + .milliseconds(50))
    }
  }
}

// One exchange of a file transfer through a supplied fetch, under its
// connect and idle limits: the call waits for its answer within connect,
// and the answer's reader waits for each chunk within idle. The platform
// transport keeps its own watch (Response.Exchange).
func timedTransfer(_ ctx: Context?, _ fetchdef: VMap, _ send: @escaping (VMap) throws -> Value) throws
  -> Value
{
  let limits = transferLimits(ctx)
  if 0 >= limits.connect && 0 >= limits.idle {
    return try send(fetchdef)
  }
  let watch = TransferWatch(ctx, limits.connect, limits.idle)

  final class Answer: @unchecked Sendable {
    var value: Value = .noval
    var error: Error? = nil
  }
  let answer = Answer()
  let arrived = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    do {
      answer.value = try send(fetchdef)
    } catch {
      answer.error = error
    }
    arrived.signal()
  }
  while arrived.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
    if let lapsed = watch.lapsed() {
      throw lapsed
    }
  }
  if let error = answer.error {
    throw error
  }
  watch.moved()

  guard let res = answer.value.asMap,
    let reader = gp(res, "stream").asNative as? (() throws -> Data?),
    !nullBodyStatus.contains(gp(res, "status").asInt ?? 0)
  else {
    return answer.value
  }
  let pumped = TimedReader(reader)
  let cancel = gp(res, "cancel").asNative as? () -> Void
  let timed: () throws -> Data? = {
    do {
      return try pumped.next(watch)
    } catch {
      cancel?()
      throw error
    }
  }
  let out = VMap(res.entries)
  out.entries["stream"] = .nat(timed)
  return .map(out)
}
