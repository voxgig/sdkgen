// ProjectName SDK utility: transfer - what a file transfer is held to on the
// wire: the hop rule for a redirect, connect and idle limits instead of a
// deadline, a retry that never replays a spent stream, and the bytes it moved.

import Foundation

let transferConnect = 10000
let transferIdle = 30000

private let loopbackHosts: Set<String> = ["127.0.0.1", "[::1]", "::1", "localhost"]

private let idempotentMethods: Set<String> = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"]

private let nullBodyStatus: Set<Int64> = [101, 103, 204, 205, 304]

// The shortest texts, in a URL's query and in what a link states for itself,
// that are taken for a secret by their length. A number never is.
private let secretLength = 16
private let statedLength = 8

private let mediaTypes = [
  "application/", "audio/", "font/", "image/", "message/", "model/", "multipart/", "text/", "video/",
]

// The body that a mock answers beside a record: neither a text nor a file.
let standIn: Value = .nat(Data("not-used".utf8))

// The transfer record a request carries: the fetch definition's mark, else
// the call's own. A call by a link also sends the request that asks for the
// link, which carries none: its record is the leg's, while one is on its way.
func transferOf(_ ctx: Context?, _ fetchdef: VMap? = nil) -> VMap? {
  if let mark = gp(fetchdef, "transfer").asMap {
    return mark
  }
  let own = callTransfer(ctx)
  return gp(own, "via").asString == "link" && gp(own, "leg").asBool != true ? nil : own
}

func callTransfer(_ ctx: Context?) -> VMap? {
  return ctx?.transfer ?? ctx?.ctrl.transfer
}

private func binaryOptions(_ ctx: Context?) -> VMap {
  return featureOptions(ctx, "binary")
}

// The largest integer every target holds exactly: 2^53 - 1.
let safeIntegerMax: Int64 = 9007199254740991

// A whole number of at least min and at most 2^53 - 1, else the fallback.
func numericOption(_ value: Value, _ fallback: Int64, _ min: Int64 = 0) -> Int64 {
  switch value {
  case .int(let n) where min <= n && n <= safeIntegerMax:
    return n
  case .double(let d) where d.isFinite && d == d.rounded() && Double(min) <= d &&
    d <= Double(safeIntegerMax):
    return Int64(d)
  default:
    return fallback
  }
}

// What a numeric header says, read the same way wherever one is read.
enum HeaderInteger: Equatable {
  case undeclared
  case unfit
  case value(Int64)

  var value: Int64? {
    if case .value(let n) = self {
      return n
    }
    return nil
  }
}

func headerInteger(_ headers: Value, _ name: String) -> HeaderInteger {
  let text = Response.headerValue(headers, name).trimmingCharacters(in: .whitespaces)
  guard let read = wholeNumber(text) else {
    return .undeclared
  }
  guard let n = read else {
    return .unfit
  }
  return .value(n)
}

// ASCII digits only: nil when it is not, .some(nil) when it does not fit a
// safe integer.
func wholeNumber(_ text: String) -> Int64?? {
  if text.isEmpty || !text.utf8.allSatisfy({ 0x30 <= $0 && $0 <= 0x39 }) {
    return nil
  }
  var n: Int64 = 0
  for digit in text.utf8 {
    let next = n.multipliedReportingOverflow(by: 10)
    if next.overflow {
      return .some(nil)
    }
    let sum = next.partialValue.addingReportingOverflow(Int64(digit - 0x30))
    if sum.overflow || safeIntegerMax < sum.partialValue {
      return .some(nil)
    }
    n = sum.partialValue
  }
  return .some(n)
}

// `bytes <first>-<last>/<total or *>`, digits only and within a safe integer,
// first <= last < total; nil for anything else.
func contentRange(_ header: String) -> (first: Int64, last: Int64, total: Int64?)? {
  let text = header.trimmingCharacters(in: .whitespaces)
  guard text.hasPrefix("bytes ") else {
    return nil
  }
  let rest = text.dropFirst("bytes ".count)
  let halves = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
  guard 2 == halves.count else {
    return nil
  }
  let span = halves[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
  guard 2 == span.count, let first = wholeNumber(String(span[0])) ?? nil,
    let last = wholeNumber(String(span[1])) ?? nil, first <= last
  else {
    return nil
  }
  if halves[1] == "*" {
    return (first: first, last: last, total: nil)
  }
  guard let total = wholeNumber(String(halves[1])) ?? nil, last < total else {
    return nil
  }
  return (first: first, last: last, total: total)
}

// A 206's range is the one asked for: `{ start, length }` from its start to
// its end, or the file's end; `{ last }` the file's last bytes, all of them.
func rangeAnswered(_ asked: VMap?, _ answered: (first: Int64, last: Int64, total: Int64?)?) -> Bool {
  guard let asked = asked, let answered = answered else {
    return false
  }
  if let last = asked.entries["last"]?.asInt {
    guard let total = answered.total else {
      return false
    }
    return answered.last == total - 1 && answered.first == max(0, total - last)
  }
  guard let start = asked.entries["start"]?.asInt, let length = asked.entries["length"]?.asInt,
    0 <= start, 1 <= length, length <= safeIntegerMax - start + 1
  else {
    return false
  }
  let end = start + length - 1
  return answered.first == start &&
    answered.last == (answered.total.map { Swift.min(end, $0 - 1) } ?? end)
}

// A failure while a body was read, as the SDK's own: one it already coded
// stands; anything else is a truncated transfer, the cause kept unseen.
func bodyFailure(_ ctx: Context, _ err: Error, _ count: Int64, _ total: Int64?) -> Error {
  if let own = err as? ProjectNameError,
    own.code.hasPrefix("binary_") || own.code == "timeout" || own.code == "request_aborted"
  {
    return own
  }
  let failed = ctx.makeError("binary_truncated", "The transfer stopped after \(count)" +
    (total.map { " of \($0)" } ?? "") + " bytes.")
  failed.cause = err
  return failed
}

func essence(_ type: String) -> String {
  return (type.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
    .map(String.init) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
}

// The codings an answer lists, "" where it lists none but identity.
func contentCoding(_ headers: Value) -> String {
  return Response.headerValue(headers, "content-encoding").split(separator: ",")
    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    .filter { !$0.isEmpty && $0 != "identity" }.joined(separator: ", ")
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
func declaredType(_ point: VMap?, _ answered: String) -> Bool {
  var declared = [essence(gpath(point, "response", "media").asString ?? "")]
  for alt in gpath(point, "response", "alternatives").asList?.items ?? [] {
    declared.append(essence(gp(alt, "media").asString ?? ""))
  }
  return !answered.isEmpty && declared.filter { !$0.isEmpty }.contains { media in
    media == answered || media == "*/*" ||
      (media.hasSuffix("/*") && answered.hasPrefix(String(media.dropLast())))
  }
}

// What a file answer must be before a byte of it is taken: uncoded where
// identity holds, and of a type the operation, or its link, declares. A link
// that takes any type takes a file whose server states none. Its essence.
func answeredFile(
  _ ctx: Context, _ headers: Value, _ identity: Bool, _ linked: String? = nil
) throws -> String {
  let coding = contentCoding(headers)
  if !coding.isEmpty && identity {
    throw ctx.makeError("binary_type_unexpected", "The server answered a file compressed " +
      "(content-encoding " + coding + "), which a file transfer never decodes.")
  }
  let type = essence(Response.headerValue(headers, "content-type"))
  let point = linked.map { vm(("response", mapv(("media", .string($0))))) } ?? ctx.point
  if linked != "*/*" && !declaredType(point, type) {
    throw ctx.makeError("binary_type_unexpected", "The server answered " +
      (type.isEmpty ? "no media type" : type) + " where the " +
      (linked == nil ? "operation" : "link") + " declares " +
      essence(gpath(point, "response", "media").asString ?? "") + ".")
  }
  return type
}

// A body's count against its declared length: past it as it arrives, short
// of it at the end.
func lengthFailure(_ ctx: Context, _ count: Int64, _ length: Int64?, _ ended: Bool) -> Error? {
  guard let length = length else {
    return nil
  }
  if length < count {
    return ctx.makeError("binary_truncated", "The server sent more than the \(length) bytes it declared.")
  }
  if ended && count != length {
    return ctx.makeError("binary_truncated", "The server sent \(count) of the \(length) bytes it declared.")
  }
  return nil
}

// Only a 200, or a 206 where a part may be asked for, carries a file: any
// other answer is the ordinary error for its status, before anything is written.
func fileStatus(_ ctx: Context, _ response: Response, _ partial: Bool) throws {
  if 200 == response.status || (partial && 206 == response.status) {
    return
  }
  response.cancel?()
  let err = ctx.makeError("request_status", "request: \(response.status): \(response.statusText)")
  err.status = response.status
  throw err
}

// A transfer, or a request whose body was built from a binary source.
func carriesFile(_ ctx: Context?) -> Bool {
  return 0 < (ctx?.sources?.entries.count ?? 0)
}

func governed(_ ctx: Context?, _ fetchdef: VMap?) -> Bool {
  return transferOf(ctx, fetchdef) != nil || carriesFile(ctx)
}

// Zero switches a limit off.
func transferLimits(_ ctx: Context?) -> (connect: Int, idle: Int) {
  let opts = binaryOptions(ctx)
  return (Int(numericOption(gp(opts, "connect"), Int64(transferConnect))),
    Int(numericOption(gp(opts, "idle"), Int64(transferIdle))))
}

func transferHosts(_ ctx: Context?) -> [String] {
  return (gp(binaryOptions(ctx), "hosts").asList?.items ?? []).compactMap { host -> String? in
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
// A stream handed to the caller is read after the record: it has no count.
func transferMoved(_ ctx: Context)
  -> (slot: String, direction: String, via: String?, bytes: Int64?, streamed: Bool)?
{
  guard let transfer = callTransfer(ctx) else {
    return nil
  }
  let slot = gp(transfer, "slot").asString ?? ""
  let direction = gp(transfer, "direction").asString ?? ""
  let via = gp(transfer, "via").asString
  if gp(transfer, "streamed").asBool == true {
    return (slot: slot, direction: direction, via: via, bytes: nil, streamed: true)
  }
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
  return (slot: slot, direction: direction, via: via, bytes: bytes, streamed: false)
}

// What a capability URL holds that is a secret: the whole of it, its query,
// and each value there that may be one, as it came and as it goes out.
func capabilityForms(_ ctx: Context, _ url: String) -> [String] {
  guard let read = readUrl(nil, url) else {
    return [url]
  }
  var forms = [read.text, read.authority + read.path + read.query, url]
  if 1 < read.query.utf8.count {
    let came = url.utf8.drop { $0 != UInt8(ascii: "?") }.dropFirst().prefix { $0 != UInt8(ascii: "#") }
    forms += [String(read.query.dropFirst()), String(decoding: came, as: UTF8.self)]
    for pair in read.query.dropFirst().split(separator: "&") {
      let field = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let value = field.count < 2 ? "" : decoded(field[1])
      if secretValue(ctx, decoded(field[0]), value, secretLength) {
        forms.append(value)
      }
    }
  }
  var seen: Set<String> = []
  return forms.filter { seen.insert($0).inserted }
}

private func decoded(_ text: Substring) -> String {
  let spaced = text.replacingOccurrences(of: "+", with: " ")
  return spaced.removingPercentEncoding ?? spaced
}

// A capability URL on another origin is a secret of this call from the
// moment it is seen.
func registerCapability(_ ctx: Context?, _ url: String) {
  guard let ctx = ctx, let add = ctx.utility?.cleanAddCall else {
    return
  }
  capabilityForms(ctx, url).forEach { add(ctx, .string($0)) }
}

// Digits, with a fraction or without one.
private func plainNumber(_ text: Substring) -> Bool {
  let parts = text.utf8.split(separator: UInt8(ascii: "."), maxSplits: 1, omittingEmptySubsequences: false)
  return parts.allSatisfy { part in !part.isEmpty && part.allSatisfy { 0x30 <= $0 && $0 <= 0x39 } }
}

// What a link states as a header or a form field is a secret of its call too,
// but for a media type, a short word, or a number whose name does not say so.
func registerStated(_ ctx: Context?, _ stated: VMap?) {
  guard let ctx = ctx, let add = ctx.utility?.cleanAddCall else {
    return
  }
  for (name, given) in stated?.entries ?? [:] {
    let value = headerText(name, given)
    let held = value.split { $0.isWhitespace }.filter {
      secretValue(ctx, name, String($0), plainNumber($0) ? Int.max : statedLength)
    }
    if !held.isEmpty {
      add(ctx, .string(value))
      held.forEach { add(ctx, .string(String($0))) }
    }
  }
}

// By its name, or as text too long for a word. A signed URL states plain
// values too, such as `host` and `3600`, which a mask would hide wherever
// they occur.
private func secretValue(_ ctx: Context, _ name: String, _ value: String, _ length: Int) -> Bool {
  return ctx.utility!.cleanSecret(ctx, name, .string("")) || (length <= value.utf16.count
    && !value.contains { $0.isWhitespace }
    && !mediaTypes.contains { value.utf8.starts(with: $0.utf8) })
}

// A Location an answer gives on another origin than the request's names a
// resource there, such as an upload session: a capability from the moment
// the answer arrives.
func registerLocation(_ ctx: Context?, _ requested: String, _ answer: Value) {
  let location = Response.headerValue(gp(answer, "headers"), "location")
  if !location.isEmpty, let from = readUrl(nil, requested), let to = readUrl(from, location),
    from.origin != to.origin
  {
    registerCapability(ctx, to.text)
  }
}

func hostListed(_ ctx: Context?, _ url: WireUrl) -> Bool {
  let hosts = transferHosts(ctx)
  return hosts.contains(url.host) || hosts.contains(url.authority)
}

private func schemeRefusal(_ from: WireUrl?, _ to: WireUrl) -> String? {
  if to.scheme != "http" && to.scheme != "https" {
    return "it leaves http and https"
  }
  return from?.scheme == "https" && to.scheme == "http" ? "it leaves https for http" : nil
}

// Why a file transfer may not reach a URL on another origin.
private func hostRefusal(_ ctx: Context?, _ from: WireUrl?, _ to: WireUrl) -> String? {
  let listed = hostListed(ctx, to)
  if !transferHosts(ctx).isEmpty && !listed {
    return "its host is not one the binary feature's hosts option names"
  }
  let local = loopbackHosts.contains(from?.host ?? "") && loopbackHosts.contains(to.host)
  return to.scheme == "http" && !listed && !local ? "another origin is reached only over https" : nil
}

// Why a file transfer may not take a redirect hop, or nil.
func hopRefusal(
  _ ctx: Context?, _ transfer: VMap?, _ fetchdef: VMap?, _ from: WireUrl, _ to: WireUrl
) -> String? {
  let scheme = schemeRefusal(from, to)
  if scheme != nil || from.origin == to.origin {
    return scheme
  }
  return isUpload(transfer, fetchdef) && !hostListed(ctx, to) ?
    "an upload never follows a redirect to another origin" : hostRefusal(ctx, from, to)
}

// Why a file transfer may not go to the URL a link states, or nil. `from` is
// the request that answered the link, where its URL can be read. An upload may
// go to another origin: the API's own answer names it.
func linkRefusal(_ ctx: Context?, _ from: WireUrl?, _ to: WireUrl) -> String? {
  return schemeRefusal(from, to) ??
    (to.user.isEmpty ? nil : "it holds a user name or a password") ??
    (from?.origin == to.origin ? nil : hostRefusal(ctx, from, to))
}

// Whether a token's match is the call's, whatever its keys' order and its
// numbers' types. The token that an error carries is a cleaned copy, its
// match too.
func sameMatch(_ ctx: Context, _ held: Value, _ match: Value) -> Bool {
  let plain = { (value: Value) -> Value in
    isNil(value) ? mapv() : (try? JSON.parse(jsonText(value))) ?? value
  }
  return [match, ctx.utility!.clean(ctx, match)].map(plain).contains(plain(held))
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
  let configured = featureOption(ctx, "idempotency", "header").asString ?? ""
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

// A request that failed and cannot go again, with its failure as the cause.
func bodySpent(_ ctx: Context, _ res: Value, _ err: Error?, _ again: String) -> ProjectNameError {
  let failed = err.map { errMessage($0) } ?? "status \(gp(res, "status").asInt ?? 0)"
  let out = ctx.makeError("binary_source_spent", "The request failed (" + failed + ") and is not " +
    again + ": its body is a stream, which cannot be sent again.")
  out.cause = err.map { $0 as Any } ?? res
  return out
}

// A request that states no bytes is whole with its headers, so what its body
// gives is read before they go.
func checkEmpty(_ ctx: Context, _ fetchdef: VMap) throws {
  guard let next = gp(fetchdef, "body").asNative as? () throws -> Data?,
    gp(gp(fetchdef, "headers"), "content-length").asString == "0"
  else {
    return
  }
  try readOut(ctx, next, gp(fetchdef, "signal").asNative as? () -> Bool,
    transferOf(ctx, fetchdef) == nil ? 0 : transferLimits(ctx).connect)
}

private final class ReadOut: @unchecked Sendable {
  let ended = DispatchSemaphore(value: 0)
  var failure: Error?
}

// Reads a body that should hold nothing, on a thread of its own, until the
// caller's signal or `limit` milliseconds end the wait.
func readOut(
  _ ctx: Context, _ next: @escaping () throws -> Data?, _ cancelled: (() -> Bool)?, _ limit: Int
) throws {
  let read = ReadOut()
  Thread.detachNewThread {
    do {
      _ = try next()
    } catch {
      read.failure = error
    }
    read.ended.signal()
  }
  let start = Date()
  while read.ended.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
    if cancelled?() == true {
      throw abortError(ctx)
    }
    if 0 < limit && Double(limit) / 1000 <= Date().timeIntervalSince(start) {
      throw transferTimeout(ctx, "connect", limit)
    }
  }
  if let failure = read.failure {
    throw failure
  }
}

func transferTimeout(_ ctx: Context?, _ kind: String, _ ms: Int) -> ProjectNameError {
  let message = "File transfer " + (kind == "connect" ?
    "did not start within its connect timeout" : "moved no byte within its idle timeout") +
    " of \(ms)ms"
  let err = ctx?.makeError("timeout", message) ?? ProjectNameError("timeout", message, nil)
  err.timeout = vm(("kind", .string(kind)), ("ms", .int(Int64(ms))))
  return err
}

// The bytes that a body in memory counts as one piece by.
private let pieceSize = 1 << 16

// The clock of one timed exchange: connect until the first byte moves either
// way, then idle between bytes. Each wait in the exchange asks it whether a
// limit has lapsed, so an expiry fails the read waiting on it. Nothing tells
// how far a supplied fetch has got with a body held in memory, `unseen` pieces
// of it, so its answer has the time that its bytes may take.
final class TransferWatch {
  private let lock = NSLock()
  // Weak: the context holds the response whose reader holds this watch.
  private weak var ctx: Context?
  private let connect: Int
  private let idle: Int
  private let unseen: Int
  private var last = Date()
  private var started = false
  private var expired: ProjectNameError? = nil

  init(_ ctx: Context?, _ connect: Int, _ idle: Int, _ unseen: Int = 0) {
    self.ctx = ctx
    self.connect = connect
    self.idle = idle
    self.unseen = unseen
  }

  // The limit that has ended the exchange.
  var ended: ProjectNameError? {
    lock.lock()
    defer { lock.unlock() }
    return expired
  }

  func moved() {
    lock.lock()
    started = true
    last = Date()
    lock.unlock()
  }

  // A read begins to wait on the network: the idle limit counts from here,
  // never across a reader that took its time before asking.
  func waiting() {
    lock.lock()
    if started {
      last = Date()
    }
    lock.unlock()
  }

  // The lapsed limit, once and for good.
  func lapsed() -> ProjectNameError? {
    lock.lock()
    defer { lock.unlock() }
    if expired == nil {
      let sending = !started && 0 < unseen
      let ms = started || sending ? idle : connect
      let limit = sending ? Double(idle) * Double(unseen) + Double(connect) : Double(ms)
      if 0 < ms && limit / 1000 <= Date().timeIntervalSince(last) {
        expired = transferTimeout(ctx, started || sending ? "idle" : "connect", ms)
      }
    }
    return expired
  }
}

// A reader asked on a thread of its own, one chunk for each read, so a read
// that never returns still lets its waiter see a lapsed limit, and nothing is
// read ahead of the caller.
private final class TimedReader {
  // What the asking thread shares with the reads, never the reader itself.
  private final class Shared {
    let lock = NSLock()
    let wanted = DispatchSemaphore(value: 0)
    let ready = DispatchSemaphore(value: 0)
    var chunk: Data? = nil
    var failure: Error? = nil
    var answered = false
    var done = false
    var stopped = false
  }

  private let shared = Shared()
  private var asked = false

  init(_ source: @escaping () throws -> Data?) {
    let shared = self.shared
    Thread.detachNewThread {
      while true {
        shared.wanted.wait()
        shared.lock.lock()
        let stop = shared.stopped
        shared.lock.unlock()
        if stop {
          return
        }
        var got: Data? = nil
        var failed: Error? = nil
        do {
          got = try source()
        } catch {
          failed = error
        }
        shared.lock.lock()
        shared.chunk = got
        shared.failure = failed
        shared.answered = true
        if got == nil {
          shared.done = true
        }
        shared.lock.unlock()
        shared.ready.signal()
        if got == nil {
          return
        }
      }
    }
  }

  deinit {
    stop()
  }

  func stop() {
    shared.lock.lock()
    let running = !shared.done && !shared.stopped
    shared.stopped = true
    shared.lock.unlock()
    if running {
      shared.wanted.signal()
    }
  }

  func next(_ ended: () -> Error?, _ watch: TransferWatch) throws -> Data? {
    shared.lock.lock()
    let over = shared.done && !shared.answered
    shared.lock.unlock()
    if over {
      return nil
    }
    if !asked {
      asked = true
      shared.wanted.signal()
    }
    watch.waiting()
    while true {
      if let ended = ended() {
        throw ended
      }
      shared.lock.lock()
      if shared.answered {
        let chunk = shared.chunk
        let failure = shared.failure
        shared.answered = false
        shared.chunk = nil
        shared.failure = nil
        shared.lock.unlock()
        asked = false
        if let failure = failure {
          throw failure
        }
        if chunk != nil {
          watch.moved()
        }
        return chunk
      }
      shared.lock.unlock()
      _ = shared.ready.wait(timeout: .now() + .milliseconds(50))
    }
  }
}

// One exchange of a file transfer through a supplied fetch, under its
// connect and idle limits: the call waits for its answer within connect, or
// within idle as the fetch takes the body, and the answer's reader waits for
// each chunk within idle. The platform transport keeps its own watch
// (Response.Exchange). What the fetch is given is its own, and the signal there
// is done once a limit has ended the exchange.
func timedTransfer(_ ctx: Context?, _ fetchdef: VMap, _ send: @escaping (VMap) throws -> Value) throws
  -> Value
{
  let limits = transferLimits(ctx)
  let body = gp(fetchdef, "body")
  let size = bytesOf(body)?.count ?? body.asString?.utf8.count ?? 0
  let watch = TransferWatch(ctx, limits.connect, limits.idle, (size + pieceSize - 1) / pieceSize)
  let cancelled = gp(fetchdef, "signal").asNative as? () -> Bool
  let done: () -> Bool = { nil != watch.ended || true == cancelled?() }
  let ended: () -> Error? = { watch.lapsed() ?? (true == cancelled?() ? abortError(ctx) : nil) }
  let ticking = { (next: @escaping () throws -> Data?) -> (() throws -> Data?) in
    return {
      if let ended = watch.ended {
        throw ended
      }
      let chunk = try next()
      if chunk != nil {
        watch.moved()
      }
      return chunk
    }
  }

  let def = VMap(fetchdef.entries)
  def.entries["signal"] = .nat(done)
  if let headers = gp(fetchdef, "headers").asMap {
    def.entries["headers"] = .map(VMap(headers.entries))
  }
  if let next = body.asNative as? () throws -> Data? {
    def.entries["body"] = .nat(ticking(next))
  }
  if let reopen = gp(fetchdef, "reopen").asNative as? () -> (() throws -> Data?) {
    let again: () -> (() throws -> Data?) = { ticking(reopen()) }
    def.entries["reopen"] = .nat(again)
  }

  // An answer that lands once the call has given up on it is let go, by
  // whichever of the two comes second.
  final class Answer: @unchecked Sendable {
    let lock = NSLock()
    var gone = false
    var value: Value = .noval
    var error: Error? = nil
  }
  let answer = Answer()
  let arrived = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    var value: Value = .noval
    var failure: Error? = nil
    do {
      value = try send(def)
    } catch {
      failure = error
    }
    answer.lock.lock()
    answer.value = value
    answer.error = failure
    let abandoned = answer.gone
    answer.lock.unlock()
    if abandoned {
      releaseBody(value)
    }
    arrived.signal()
  }
  while arrived.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
    if let ended = ended() {
      answer.lock.lock()
      answer.gone = true
      let held = answer.value
      answer.lock.unlock()
      releaseBody(held)
      throw ended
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
  let lock = NSLock()
  var released = false
  let release: () -> Void = {
    lock.lock()
    let first = !released
    released = true
    lock.unlock()
    pumped.stop()
    if first {
      cancel?()
    }
  }
  let timed: () throws -> Data? = {
    do {
      return try pumped.next(ended, watch)
    } catch {
      release()
      throw error
    }
  }
  let out = VMap(res.entries)
  out.entries["stream"] = .nat(timed)
  out.entries["cancel"] = .nat(release)
  return .map(out)
}

// Faults inside a body, for netsim and the test feature's `net` block alike:
// `cut` fails the body once `after` bytes have passed, `stall` waits `ms`
// after `after` bytes, `corrupt` flips the byte `at`. Each counts down its
// `times` per answer it applied to: a 2xx with a body, of a transfer.
func bodyFaults(_ spec: VMap?, _ sleep: @escaping (Int) -> Void) -> (Context, Value, VMap?) -> Value {
  let kinds = ["cut", "stall", "corrupt"]
  let lock = NSLock()
  var left: [String: Int64] = [:]
  for kind in kinds {
    left[kind] = gp(spec, kind).asMap == nil ? 0 : numericOption(gpath(spec, kind, "times"), 1)
  }
  return { ctx, answered, fetchdef in
    guard let spec = spec, let res = answered.asMap, transferOf(ctx, fetchdef) != nil else {
      return answered
    }
    let status = gp(res, "status").asInt ?? 0
    let reader = gp(res, "stream").asNative as? () throws -> Data?
    let bytes = reader == nil && gp(res, "body") != standIn ? bytesOf(gp(res, "body")) : nil
    guard 200 <= status && status < 300, reader != nil || bytes != nil else {
      return answered
    }
    var apply: [String: VMap] = [:]
    lock.lock()
    for kind in kinds {
      if let n = left[kind], 0 < n, let fault = gp(spec, kind).asMap {
        left[kind] = n - 1
        apply[kind] = fault
      }
    }
    lock.unlock()
    if apply.isEmpty {
      return answered
    }
    var pending = bytes
    var source: () throws -> Data? = {
      let chunk = pending
      pending = nil
      return chunk
    }
    if let given = reader {
      source = given
    }
    let out = VMap(res.entries)
    _ = out.entries.removeValue(forKey: "body")
    out.entries["stream"] = .nat(faultyBody(ctx, source, apply, sleep))
    return .map(out)
  }
}

// Each chunk split at the marks, so a cut or a stall falls on its byte.
private func faultyBody(
  _ ctx: Context, _ source: @escaping () throws -> Data?, _ apply: [String: VMap],
  _ sleep: @escaping (Int) -> Void
) -> () throws -> Data? {
  let cut = apply["cut"].map { numericOption(gp($0, "after"), 0) }
  let stall = apply["stall"].map { numericOption(gp($0, "after"), 0) }
  let pause = Int(apply["stall"].map { numericOption(gp($0, "ms"), 0) } ?? 0)
  let corrupt = apply["corrupt"].map { numericOption(gp($0, "at"), 0) }
  let marks = [cut, stall].compactMap { $0 }
  var at: Int64 = 0
  var rest = Data()
  var stalled = false
  var finished = false
  let severed = { ctx.makeError("netsim_cut", "Simulated connection cut after \(cut ?? 0) bytes") }
  return {
    if finished {
      return nil
    }
    while rest.isEmpty {
      guard let next = try source() else {
        finished = true
        if let cut = cut, cut <= at {
          throw severed()
        }
        return nil
      }
      rest = next
    }
    let end = at + Int64(rest.count)
    var piece = rest
    if let mark = marks.filter({ at < $0 && $0 < end }).min() {
      let n = Int(mark - at)
      piece = Data(rest.prefix(n))
      rest = Data(rest.dropFirst(n))
    } else {
      rest = Data()
    }
    if let corrupt = corrupt, at <= corrupt && corrupt < at + Int64(piece.count) {
      var flipped = [UInt8](piece)
      flipped[Int(corrupt - at)] ^= 0xff
      piece = Data(flipped)
    }
    if let cut = cut, cut <= at {
      finished = true
      throw severed()
    }
    if let stall = stall, !stalled && stall <= at {
      stalled = true
      sleep(pause)
    }
    at += Int64(piece.count)
    return piece
  }
}
