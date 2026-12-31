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
  let body = sources.entries[rawBodyKey] ?? .noval
  if let source = body.asNative as? BinarySource {
    return .nat(source.data)
  }
  if let streamed = body.asNative as? BinarySourceBase {
    return .nat(BodyPlan([streamed], streamed.type))
  }
  var next: (() throws -> Data?)? = body.asNative as? () throws -> Data?
  if let input = body.asNative as? InputStream {
    input.open()
    next = {
      var buf = [UInt8](repeating: 0, count: 65536)
      let got = input.read(&buf, maxLength: buf.count)
      if got < 0 {
        throw input.streamError ?? ctx.makeError("binary_source_refused", "The stream given as the body failed.")
      }
      return 0 == got ? nil : Data(buf[0..<got])
    }
  }
  guard let reader = next else {
    try refuseFormless(ctx, body)
    return numberText(body).map { Value.string($0) } ?? body
  }
  let max = maxBuffer(ctx)
  var all = Data()
  while let chunk = try reader() {
    if max < Int64(all.count + chunk.count) {
      (body.asNative as? InputStream)?.close()
      throw ctx.makeError("binary_too_large", "A stream given as the body is read into memory before " +
        "it is sent, and this one is longer than " + optionPath("limit.buffer") +
        " (\(max) bytes): send it as BinarySource.stream(...), which the binary feature streams.")
    }
    all.append(chunk)
  }
  (body.asNative as? InputStream)?.close()
  return .nat(all)
}
