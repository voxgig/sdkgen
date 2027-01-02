// ProjectName SDK utility: media - the media types a point declares:
// `response` (the model's `rs`) for the Accept header, and `body` (the
// model's `rb`) for the request body.

import Foundation

// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
let rawBodyKey = "$body"

func isJsonMedia(_ v: Value) -> Bool {
  let m = (v.asString ?? "").components(separatedBy: ";")[0]
    .trimmingCharacters(in: .whitespaces).lowercased()
  return m == "application/json" || m == "text/json" || m.hasSuffix("+json")
}

// The json of an answer whose text its transport has read already.
extension Response {
  final class TextJson: @unchecked Sendable {
    private static let key = "read$"
    private let text: String
    private weak var json: NativeRef? = nil
    private var taken = false

    private init(_ text: String) {
      self.text = text
    }

    static func set(_ answer: VMap, _ text: String, _ value: Value) {
      let read = TextJson(text)
      let json = NativeRef({ () -> Value in
        read.taken = true
        return value
      } as NativeCall0)
      read.json = json
      answer.entries["json"] = .native(json)
      answer.entries["body"] = .string(text)
      answer.entries[key] = .nat(read)
    }

    // Whether a reading of the answer's text would give what its json is to
    // give. One who took that value may have changed it, so not once it is taken.
    static func unread(_ answer: VMap) -> Bool {
      guard let read = answer.entries[key]?.asNative as? TextJson, !read.taken,
        case .native(let json)? = answer.entries["json"], json === read.json,
        case .string(let text)? = answer.entries["body"]
      else { return false }
      return sameBytes(text, read.text)
    }

    // A String's `==` takes two spellings of a letter for one.
    private static func sameBytes(_ a: String, _ b: String) -> Bool {
      return a.utf8.withContiguousStorageIfAvailable { x in
        b.utf8.withContiguousStorageIfAvailable { y -> Bool in
          guard x.count == y.count, let one = x.baseAddress, let other = y.baseAddress
          else { return x.isEmpty && y.isEmpty }
          return 0 == memcmp(one, other, x.count)
        } ?? false
      } ?? false
    }
  }
}

// A server's event stream: text, and no record. A 204 or a 304 has no body.
func isEventStream(_ status: Int, _ headers: Value) -> Bool {
  return status < 400 && status != 204 && status != 304
    && essence(Response.headerValue(headers, "content-type")) == "text/event-stream"
}

// Days since 1970 of a date in the calendar, whose year begins in March here.
private func daysOf(_ year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
  let y = month <= 2 ? year - 1 : year
  let era = (y >= 0 ? y : y - 399) / 400
  let yoe = y - era * 400
  let doy = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
  return era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
}

private func dateOf(_ days: Int64) -> (year: Int64, month: Int64, day: Int64) {
  let z = days + 719468
  let era = (z >= 0 ? z : z - 146096) / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let month = mp < 10 ? mp + 3 : mp - 9
  return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, doy - (153 * mp + 2) / 5 + 1)
}

private func padded(_ number: Int64, _ width: Int) -> String {
  let text = String(number)
  return String(repeating: "0", count: Swift.max(0, width - text.utf8.count)) + text
}

// The milliseconds since 1970 of a time in UTC, or nil where no clock shows it.
func timeOf(_ year: Int64, _ month: Int64, _ day: Int64, _ hour: Int64, _ minute: Int64, _ second: Int64)
  -> Int64?
{
  guard 1...12 ~= month, 0...23 ~= hour, 0...59 ~= minute, 0...60 ~= second, 0...9999 ~= year, 1 <= day,
    day <= daysOf(month == 12 ? year + 1 : year, month % 12 + 1, 1) - daysOf(year, month, 1)
  else {
    return nil
  }
  return (((daysOf(year, month, day) * 24 + hour) * 60 + minute) * 60 + second) * 1000
}

// A time in UTC to the millisecond, as an answer states one. A year past 9999
// has a sign and six digits.
func timeText(_ at: Int64) -> String {
  let days = (at >= 0 ? at : at - 86_399_999) / 86_400_000
  let rest = at - days * 86_400_000
  let (year, month, day) = dateOf(days)
  return (9999 < year ? "+" + padded(year, 6) : padded(year, 4)) + "-" + padded(month, 2) + "-" +
    padded(day, 2) + "T" + padded(rest / 3_600_000, 2) + ":" + padded(rest / 60_000 % 60, 2) + ":" +
    padded(rest / 1000 % 60, 2) + "." + padded(rest % 1000, 3) + "Z"
}

private let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                      "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

private let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

func monthOf(_ name: String) -> Int64? {
  months.firstIndex { $0.lowercased() == name.lowercased() }.map { Int64($0 + 1) }
}

// RFC 9110 Retry-After in milliseconds: delay-seconds or an IMF-fixdate, else -1.
func retryAfterMs(_ value: String, _ now: Int64) -> Int64 {
  let s = Array(value.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).utf8)
  let isDigit = { (c: UInt8) in c >= 48 && c <= 57 }
  let text = { (from: Int, to: Int) in String(decoding: s[from..<to], as: UTF8.self) }
  if !s.isEmpty && s.allSatisfy(isDigit) {
    let plain = s.drop { $0 == 48 }
    return 12 < plain.count ? Int64.max : (Int64(String(decoding: plain, as: UTF8.self)) ?? 0) * 1000
  }
  let num = { (from: Int, to: Int) -> Int64 in
    s[from..<to].allSatisfy(isDigit) ? Int64(text(from, to))! : -1
  }
  guard s.count == 29, text(3, 5) == ", ", s[7] == 32, s[11] == 32, s[16] == 32,
    s[19] == 58, s[22] == 58, text(25, 29) == " GMT", days.contains(text(0, 3)),
    let month = months.firstIndex(of: text(8, 11)),
    let at = timeOf(num(12, 16), Int64(month + 1), num(5, 7), num(17, 19), num(20, 22), num(23, 25))
  else {
    return -1
  }
  return Swift.max(0, at - now)
}

// Every response type a point declares, in model order.
func declaredMedia(_ point: VMap?) -> [String] {
  let res = gp(point, "response")
  var types: [String] = []
  if let media = gp(res, "media").asString, media != "" { types.append(media) }
  for alt in gp(res, "alternatives").asList?.items ?? [] {
    if let m = gp(alt, "media").asString, m != "" { types.append(m) }
  }
  return types
}

// The declared type a call names with ctrl.accept, in its declared spelling.
func chosenMedia(_ point: VMap?, _ accept: String) -> String? {
  let want = accept.trimmingCharacters(in: .whitespaces).lowercased()
  return declaredMedia(point).first { want == $0.lowercased() }
}

// The declared JSON type alone, else every declared type in the model's
// order; nil when no success response declares a body.
func acceptOf(_ point: VMap?) -> String? {
  let res = gp(point, "response")
  guard let media = gp(res, "media").asString, media != "" else { return nil }
  if gp(res, "kind").asString == "json" { return media }
  var types = [media]
  for alt in gp(res, "alternatives").asList?.items ?? [] {
    if let m = gp(alt, "media").asString, m != "" { types.append(m) }
  }
  return types.joined(separator: ", ")
}

func isRawRequest(_ point: VMap?) -> Bool {
  gpath(point, "body", "kind").asString == "raw"
}

func isJsonRequest(_ point: VMap?) -> Bool {
  gpath(point, "body", "kind").asString == "json"
}

// Bytes or a stream go as given, and so does a text unless the point declares a
// JSON body. Any other value is JSON, a number's own text.
func requestBody(_ point: VMap?, _ body: Value) -> Value {
  if case .native = body, nil == numberText(body) { return body }
  if body.asString != nil && !isJsonRequest(point) { return body }
  return .string(jsonText(body))
}

// What the transport sends for a definition's body: its bytes, or the JSON of a
// value that has none, which only a hook puts there. nil for a stream.
func sentBytes(_ body: Value) -> Data? {
  if case .native(let ref) = body {
    return (ref.value as? Data) ?? (ref.value as? [UInt8]).map { Data($0) }
  }
  return isNil(body) ? Data() : Data((body.asString ?? jsonify(body, indent: 0)).utf8)
}

private func hasMediaHeader(_ headers: VMap, _ name: String) -> Bool {
  headers.entries.keys.contains { $0.lowercased() == name }
}

// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
func mediaHeaders(_ point: VMap?, _ headers: VMap) -> VMap {
  if let accept = acceptOf(point), !hasMediaHeader(headers, "accept") {
    headers.entries["accept"] = .string(accept)
  }

  let body = gp(point, "body")
  let kind = gp(body, "kind").asString
  if kind == "raw" || kind == "json", let media = gp(body, "media").asString, media != "" {
    for k in headers.entries.keys
    where k.lowercased() == "content-type" && isJsonMedia(headers.entries[k] ?? .noval) {
      _ = headers.entries.removeValue(forKey: k)
    }
    if !hasMediaHeader(headers, "content-type") {
      headers.entries["content-type"] = .string(media)
    }
  }
  return headers
}

// The bound on a body held in memory: the client's limit.buffer, else the schema's.
private let rawMaxBuffer: Int64 = 16777216

func maxBuffer(_ ctx: Context) -> Int64 {
  for val in [option(ctx, OPTION["limit.buffer"]),
              optionWalk(SdkSchema.optspec, optionPath("limit.buffer"))] {
    let n = numericOption(val, -1)
    if 0 <= n {
      return n
    }
  }
  return rawMaxBuffer
}

// Whether a value can be read once, as a stream a caller holds.
func isStream(_ value: Value) -> Bool {
  guard let held = value.asNative else { return false }
  return held is InputStream || held is (() throws -> Data?)
}

// A String, or Data or [UInt8] as a native value, sent as it is; a source as
// its bytes. A caller's bare stream (a () throws -> Data? or an InputStream)
// can be read once, so it is read here, within maxBuffer, before the first attempt, and a
// retry sends the same bytes again. A source's stream is never buffered.
func rawBodyOf(_ ctx: Context, _ sources: VMap) throws -> Value {
  return try rawContent(ctx, sources.entries[rawBodyKey] ?? .noval, ctx.ctrl.signal)
}

func rawContent(_ ctx: Context, _ body: Value, _ signal: (() -> Bool)?) throws -> Value {
  if let source = body.asNative as? BinarySource {
    return .nat(source.data)
  }
  if let streamed = body.asNative as? BinarySourceBase {
    return .nat(BodyPlan([streamed], streamed.type))
  }
  guard isStream(body) else {
    try refuseFormless(ctx, body)
    return numberText(body).map { Value.string($0) } ?? body
  }
  let max = maxBuffer(ctx)
  guard let all = try readWithin(ctx, body, max, signal) else {
    throw ctx.makeError("binary_too_large", "A stream given as the body is read into memory before " +
      "it is sent, and this one is longer than " + optionPath("limit.buffer") +
      " (\(max) bytes): send it as BinarySource.stream(...), which the binary feature streams.")
  }
  return .nat(all)
}

// The whole of a bare stream, or nil once past `max` bytes, read no further.
// Once the call's signal is set the read fails, however long the stream stalls.
private func readWithin(_ ctx: Context, _ body: Value, _ max: Int64, _ signal: (() -> Bool)?) throws -> Data? {
  let input = body.asNative as? InputStream
  input?.open()
  let next: () throws -> Data? = body.asNative as? () throws -> Data? ?? {
    var buf = [UInt8](repeating: 0, count: 65536)
    let got = input?.read(&buf, maxLength: buf.count) ?? 0
    if got < 0 {
      throw input?.streamError ?? ctx.makeError("binary_source_refused", "The stream given as the body failed.")
    }
    return 0 == got ? nil : Data(buf[0..<got])
  }
  let whole: (() -> Bool) throws -> Data? = { stopped in
    defer { input?.close() }
    var all = Data()
    while !stopped(), let chunk = try next() {
      if max < Int64(all.count + chunk.count) {
        return nil
      }
      all.append(chunk)
    }
    return all
  }
  guard let signal = signal else {
    return try whole { false }
  }
  return try attended(ctx, signal, whole)
}

// Runs a wait of a caller's own beside the call's signal, which ends the call
// whatever the wait does.
func attended<T>(_ ctx: Context, _ signal: @escaping () -> Bool, _ run: @escaping (() -> Bool) throws -> T) throws
  -> T
{
  let box = Attended<T>()
  DispatchQueue.global().async {
    box.land { try run { box.gone } }
  }
  while true {
    if signal() {
      box.leave()
      throw abortError(ctx)
    }
    if box.landed.wait(timeout: .now() + .milliseconds(10)) == .success {
      return try box.take()
    }
  }
}

private final class Attended<T>: @unchecked Sendable {
  let landed = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var left = false
  private var value: T?
  private var failure: Error?

  var gone: Bool {
    lock.lock()
    defer { lock.unlock() }
    return left
  }

  func leave() {
    lock.lock()
    left = true
    lock.unlock()
  }

  func land(_ run: () throws -> T) {
    do {
      value = try run()
    } catch {
      failure = error
    }
    landed.signal()
  }

  func take() throws -> T {
    if let failure = failure {
      throw failure
    }
    return value!
  }
}
