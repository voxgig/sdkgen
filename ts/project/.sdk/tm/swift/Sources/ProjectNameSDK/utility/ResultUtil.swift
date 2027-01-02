// ProjectName SDK utility: result shaping (status/error, headers, body) and
// request/response transforms; plus clean + done.

import Foundation

// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the set takes that the client has not set,
// and the feature it lacked, or says auth is switched off. No mark, no hint.
func credentialHint(_ ctx: Context, _ status: Int) -> String {
  let mark = ctx.out["credential"] as? VMap
  var needs: [String] = []
  if case .list(let listed) = gp(mark, "needs") { needs = listed.items.map { stringify($0) } }
  var unset: [String] = []
  if case .list(let listed) = gp(mark, "unset") { unset = listed.items.map { stringify($0) } }
  guard 401 == status || 403 == status, case .bool(false) = gp(mark, "sent"), !needs.isEmpty else {
    return ""
  }
  if case .bool(true) = gp(mark, "off") {
    return ": auth is switched off for this client"
  }
  let last = unset.count - 1
  let named = 1 < last
    ? unset[0..<last].joined(separator: ", ") + " and " + unset[last]
    : unset.joined(separator: " and ")
  var missing: [String] = []
  if !unset.isEmpty {
    missing.append("the " + named + (1 < unset.count ? " options are" : " option is") + " not set")
  }
  if case .string(let feature) = gp(mark, "feature") {
    missing.append("the " + feature + " feature is not active")
  }
  return missing.isEmpty ? "" : ": " + missing.joined(separator: 1 < unset.count ? ", and " : " and ")
}

func resultBasicUtil(_ ctx: Context) -> Result {
  let response = ctx.response
  let result = ctx.result

  if let result = result, let response = response {
    result.status = response.status
    result.statusText = response.statusText

    if result.status >= 400 {
      let msg = "request: \(result.status): \(result.statusText)" + credentialHint(ctx, result.status)
      if let e = result.err {
        result.err = ctx.makeError("request_status", errMessage(e) + ": " + msg)
      } else {
        result.err = ctx.makeError("request_status", msg)
      }
    } else if let re = response.err {
      result.err = re
    }
  }

  return result!
}

func resultBodyUtil(_ ctx: Context) -> Result {
  let response = ctx.response
  let result = ctx.result

  if let result = result {
    let reader = response.map { answerReader(ctx, result.status, $0.headers).reader } ?? ""
    let raw = "text" == reader || "file" == reader
    if let resp = response, raw, result.err == nil, resp.err == nil,
      let readRaw = ctx.utility?.codec["raw"] as? ((Context) throws -> Void)
    {
      do {
        try readRaw(ctx)
      } catch {
        result.err = error
      }
      return result
    }
    // An answer still unread, a file point's error among them, is read to a
    // bound for its preview, and the rest let go.
    var previewed = false
    if let resp = response, resp.stream != nil, raw || "failed" == reader {
      previewed = true
      let preview = boundedText(resp, errorBodyMax)
      resp.stream = nil
      resp.body = .string(preview)
      if let parsed = try? readJson(preview) {
        result.body = parsed
      }
    }
    if let resp = response, result.err == nil, resp.stream != nil || !isNil(resp.body),
      "events" == reader
    {
      do {
        try readEvents(ctx, resp, result)
      } catch {
        result.err = error
      }
      return result
    }
    if let jf = response?.jsonFunc, let resp = response, !isNil(resp.body) || resp.jsonOnly {
      result.body = jf()
    } else if let resp = response, result.err != nil, !previewed {
      resp.cancel?()
    }
    if let text = response?.body.asString { result.text = text }
    if let resp = response, resp.unreadable {
      let sent: Value = ctx.spec == nil ? .noval : .map(ctx.spec!.headers)
      result.err = Response.unreadableBody(
        ctx, result.status, .map(result.headers), resp.body, sent, result.err)
    }
  }

  return result!
}

// Which reader takes an answer's body, and the most bytes it takes: none of a
// text whose stated length is past the bound, and of a longer one the byte
// that refuses it. A raw request reads every answer whole.
func answerReader(_ ctx: Context, _ status: Int, _ headers: Value) -> (reader: String, takes: Int64) {
  if 400 <= status {
    return ("failed", Int64(errorBodyMax))
  }
  let raw = gpath(ctx.point, "response", "kind").asString == "raw"
  if raw, gpath(ctx.point, "response", "binary") == .bool(true) {
    return ("file", 0)
  }
  if !raw, ctx.out["direct"] != nil || !isEventAnswer(ctx, status, headers) {
    return ("json", Int64.max)
  }
  let max = maxBuffer(ctx)
  let fits: Bool
  switch headerInteger(headers, "content-length") {
  case .value(let stated): fits = stated <= max
  case .unfit: fits = false
  case .undeclared: fits = true
  }
  return (raw ? "text" : "events", fits ? max + 1 : 0)
}

// An answer whose body is read now, as far as its reader takes it, and read
// again by whoever comes next, the failure of this read included. The body is
// let go once: by the pipeline, or when lapse ends.
func readAhead(_ ctx: Context, _ res: Value, _ lapse: Lapse) -> Value {
  guard let answer = res.asMap, !lapse.ended else { return res }
  let status = toInt(gp(answer, "status"))
  let headers = gp(answer, "headers")
  let (reader, takes) = answerReader(ctx, status, headers)
  if 204 == status || 304 == status || "file" == reader { return res }
  if case .value(0) = headerInteger(headers, "content-length") { return res }

  let again = VMap(answer.entries)
  if let source = gp(answer, "stream").asNative as? (() throws -> Data?) {
    if 0 == takes { return res }
    let held = HeldBody(source, gp(answer, "cancel").asNative as? (() -> Void))
    let next: () throws -> Data? = { try held.next() }
    let release: () -> Void = { held.release() }
    lapse.hold(release)
    again.entries["stream"] = .nat(next)
    again.entries["cancel"] = .nat(release)
    if "json" != reader {
      held.fill(takes)
      return .map(again)
    }
  }
  if "text" != reader, Response.hasBody(answer), !Response.TextJson.unread(answer),
    let read = gp(answer, "json").asNative as? NativeCall0
  {
    let value = read()
    again.entries["json"] = .nat({ () -> Value in value } as NativeCall0)
  }
  return .map(again)
}

// Tells a worker that no one waits for its answer any more: the body it reads
// is let go then, or as soon as it holds one.
final class Lapse: @unchecked Sendable {
  private let lock = NSLock()
  private var gone = false
  private var release: (() -> Void)?

  var ended: Bool {
    lock.lock()
    defer { lock.unlock() }
    return gone
  }

  func hold(_ release: @escaping () -> Void) {
    lock.lock()
    let late = gone
    self.release = late ? nil : release
    lock.unlock()
    if late {
      release()
    }
  }

  // On a queue of its own: a body's cancel may wait for the read it would end.
  func end() {
    lock.lock()
    gone = true
    let held = release
    release = nil
    lock.unlock()
    if let held = held {
      DispatchQueue.global().async { held() }
    }
  }
}

// What was read of a body, then the failure that came or what is still
// unread. Its source is let go once.
private final class HeldBody: @unchecked Sendable {
  private let source: () throws -> Data?
  private let cancel: (() -> Void)?
  private let lock = NSLock()
  private var released = false
  private var ahead = Data()
  private var failed: Error?
  private var ended = false

  init(_ source: @escaping () throws -> Data?, _ cancel: (() -> Void)?) {
    self.source = source
    self.cancel = cancel
  }

  func fill(_ max: Int64) {
    do {
      while !ended && Int64(ahead.count) < max {
        if let chunk = try source() {
          ahead.append(chunk)
        } else {
          ended = true
        }
      }
    } catch {
      failed = error
    }
  }

  func next() throws -> Data? {
    if !ahead.isEmpty {
      defer { ahead = Data() }
      return ahead
    }
    if let failed = failed {
      throw failed
    }
    return ended ? nil : try source()
  }

  func release() {
    lock.lock()
    let first = !released
    released = true
    lock.unlock()
    if first {
      cancel?()
    }
  }
}

// An event stream where the model gives JSON. A list keeps its error: a
// stream is no list of records.
private func isEventAnswer(_ ctx: Context, _ status: Int, _ headers: Value) -> Bool {
  return ctx.op?.name != "list" && gpath(ctx.point, "response", "kind").asString != "raw"
    && isEventStream(status, headers)
}

// An event stream's text as the record. JSON sent under this type is read as
// JSON. A stream is read once, so its text comes first.
private func readEvents(_ ctx: Context, _ response: Response, _ result: Result) throws {
  if response.stream == nil, let read = response.jsonFunc {
    let body = read()
    if !isNil(body) {
      result.body = body
      result.text = response.body.asString
      return
    }
  }
  let text = try readText(ctx, response)
  result.text = text
  if let body = try? readJson(text), !isNil(body) {
    result.body = body
  } else {
    result.body = textRecord(text)
  }
}

// Whether the record is an event stream's text, which no response transform reads.
private func isEventRecord(_ ctx: Context, _ result: Result) -> Bool {
  guard let response = ctx.response, gp(result.body, rawBodyKey).asString != nil else { return false }
  return isEventAnswer(ctx, result.status, response.headers)
}

// The whole body as text, within the bound.
func readText(_ ctx: Context, _ response: Response?) throws -> String {
  let bytes: Data
  do {
    bytes = try readBounded(ctx, response, maxBuffer(ctx), "response_too_large")
  } catch {
    throw readError(ctx, response, error)
  }
  var text = String(decoding: bytes, as: UTF8.self)
  if text.hasPrefix("\u{FEFF}") {
    text.removeFirst()
  }
  return text
}

// A body that stopped before its end, named by the failure's kind alone: its
// message can carry a value.
private func readError(_ ctx: Context, _ response: Response?, _ raised: Error) -> Error {
  if raised is ProjectNameError {
    return raised
  }
  if ctx.ctrl.cancelled {
    return abortError(ctx)
  }
  let type = Response.headerValue(response?.headers ?? .noval, "content-type")
  let failed = ctx.makeError("response_body_read", "response: body could not be read (\(Swift.type(of: raised))) "
    + "(HTTP \(response?.status ?? -1), content-type \(type.isEmpty ? "none" : type))")
  failed.cause = raised
  return failed
}

func textRecord(_ text: String) -> Value {
  return .map(vm((rawBodyKey, .string(text))))
}

private func bodyTooLarge(_ ctx: Context, _ code: String, _ max: Int64, _ declared: Int64?)
  -> ProjectNameError
{
  let what = declared.map { "of \($0) bytes exceeds" } ?? "is longer than"
  return ctx.makeError(code, "response: body \(what) " + optionPath("limit.buffer") + " (\(max) bytes)")
}

// The whole body, refused past the bound: by its declared length before a
// byte is read, else by the count as it arrives. A file's is also held to the
// length it declares, and a read that fails is a truncated transfer.
func readBounded(_ ctx: Context, _ response: Response?, _ max: Int64, _ code: String, _ file: Bool = false)
  throws -> Data
{
  var declared: Int64? = nil
  switch headerInteger(response?.headers ?? .noval, "content-length") {
  case .value(let n):
    declared = n
  case .unfit:
    response?.cancel?()
    throw file ? ctx.makeError("binary_too_large", "response: body declares a length that does not " +
      "fit a safe integer") : bodyTooLarge(ctx, code, max, nil)
  case .undeclared:
    break
  }
  if let declared = declared, max < declared {
    response?.cancel?()
    throw bodyTooLarge(ctx, code, max, declared)
  }
  let length = file ? declared : nil

  if let reader = response?.stream {
    var all = Data()
    do {
      while true {
        let chunk: Data?
        do {
          chunk = try reader()
        } catch {
          throw file ? bodyFailure(ctx, error, Int64(all.count), length) : error
        }
        guard let got = chunk else {
          break
        }
        all.append(got)
        if let failed = lengthFailure(ctx, Int64(all.count), length, false) {
          throw failed
        }
        if max < Int64(all.count) {
          throw bodyTooLarge(ctx, code, max, nil)
        }
      }
    } catch {
      response?.cancel?()
      throw error
    }
    if let failed = lengthFailure(ctx, Int64(all.count), length, true) {
      throw failed
    }
    return all
  }

  let body = response?.body ?? .noval
  let bytes: Data
  switch body {
  case .noval, .null:
    bytes = Data()
  case .string(let text):
    bytes = Data(text.utf8)
  default:
    bytes = bytesOf(body) ?? Data(itemText(body).utf8)
  }

  if max < Int64(bytes.count) {
    throw bodyTooLarge(ctx, code, max, nil)
  }
  if let failed = lengthFailure(ctx, Int64(bytes.count), length, true) {
    throw failed
  }
  return bytes
}

// The most of an error answer's body read for its preview.
let errorBodyMax = 65536

// A body's first `max` bytes, or those that came before it failed. Nothing is
// read past them: a server that has sent them may send no more.
func head(_ response: Response, _ max: Int) -> Data {
  guard let next = response.stream else {
    return isNil(response.body) ? Data() : toBytes(response.body).prefix(max)
  }
  var all = Data()
  while all.count < max, let chunk = try? next() {
    all.append(chunk.prefix(max - all.count))
  }
  response.cancel?()
  return all
}

// A body's first `max` bytes as text; the rest is never read.
func boundedText(_ response: Response, _ max: Int) -> String {
  return String(decoding: head(response, max), as: UTF8.self)
}

// What an answer that carries no file says of it: the start of a text body, and
// none of any other.
func answerDetail(_ ctx: Context, _ response: Response) -> String {
  let type = Response.headerValue(response.headers, "content-type")
  var text = ""
  if Response.isBinary(nil, type) {
    response.cancel?()
  } else {
    text = boundedText(response, errorBodyMax)
  }
  return "HTTP \(response.status), content-type " + (type.isEmpty ? "none" : type) +
    (text.allSatisfy { $0.isWhitespace } ? "" : ", body: " + Response.preview(ctx, .string(text)))
}

func resultHeadersUtil(_ ctx: Context) -> Result {
  let response = ctx.response
  let result = ctx.result

  if let result = result {
    if let hm = response?.headers.asMap {
      result.headers = hm
    } else {
      result.headers = VMap()
    }
  }

  return result!
}

// `$action` selects the point (see makePointUtil); it is never an API field,
// so the body is a copy without it. The caller's map is left untouched.
private func stripAction(_ reqdata: Value) -> Value {
  return omitKeys(reqdata, ["$action"])
}

// A header, cookie or query argument travels where prepareHeadersUtil or
// prepareQueryUtil sends it, and a `path` one in the URL, so the body is built
// from the request data without it, unless the point marks it as a field the
// body keeps.
private func routedArgNames(_ ctx: Context) -> [String] {
  return ["header", "cookie", "query", "path"].flatMap { callArgs(ctx, $0) }.map { $0.name }
    .filter { !fieldArg(ctx, $0) }
}

private func fieldArg(_ ctx: Context, _ name: String) -> Bool {
  return ["header", "cookie", "query"].contains { kind in
    guard let defs = gpath(ctx.point, "args", kind).asList else { return false }
    return defs.items.contains { gp($0, "name").asString == name && gp($0, "field").asBool == true }
  }
}

private func omitKeys(_ reqdata: Value, _ names: [String]) -> Value {
  guard let src = reqdata.asMap, names.contains(where: { src.entries[$0] != nil }) else {
    return reqdata
  }
  let body = VMap()
  for (key, val) in src.entries where !names.contains(key) {
    body.entries[key] = val
  }
  return .map(body)
}

func transformRequestUtil(_ ctx: Context) -> Value {
  if let sp = ctx.spec { sp.step = "reqform" }

  let reqdata = omitKeys(.map(ctx.reqdata), routedArgNames(ctx))

  guard let tfm = gp(ctx.point, "transform").asMap else { return stripAction(reqdata) }
  let reqform = gp(tfm, "req")
  if isNil(reqform) { return stripAction(reqdata) }

  // A copy, since a step or a hook may write into the body.
  if let path = formPath(reqform) {
    return stripAction(clone(getpath(.map(vm(("reqdata", reqdata))), .string(path))))
  }

  let fields = bodyFields(reqform)
  let body = transformKept(.map(vm(("reqdata", canonicalData(reqdata, fields)))), reqform)
  return stripAction(passThrough(ctx, reqdata, body, fields))
}

// The field a `reqdata.<name>` reference reads, where the name is an identifier.
private func fieldRef(_ val: Value) -> String? {
  guard let ref = val.asString, ref.hasPrefix("`reqdata."), ref.hasSuffix("`") else { return nil }
  let name = ref.dropFirst("`reqdata.".count).dropLast()
  guard let first = name.first, first == "_" || (first.isASCII && first.isLetter),
    name.allSatisfy({ $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }) else { return nil }
  return String(name)
}

// The (original, canonical) name pairs of a request transform that maps each
// top-level body field to one request data field; nil for any other shape.
private func bodyFields(_ reqform: Value) -> [(String, String)]? {
  guard let form = reqform.asMap, !form.entries.isEmpty else { return nil }
  var fields: [(String, String)] = []
  for (key, val) in form.entries {
    guard let canon = fieldRef(val) else { return nil }
    fields.append((key, canon))
  }
  return fields
}

// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
private func canonicalData(_ data: Value, _ fields: [(String, String)]?) -> Value {
  guard let fields = fields, let src = data.asMap else { return data }
  var out: VMap? = nil
  for (orig, canon) in fields {
    if orig != canon && isNil(src.entries[canon] ?? .noval), let val = src.entries[orig], !isNil(val) {
      if out == nil { out = VMap(src.entries) }
      out!.entries[canon] = val
    }
  }
  return out == nil ? data : .map(out!)
}

// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
func canonicalRequest(_ point: VMap?, _ data: Value) -> Value {
  guard let tfm = gp(point, "transform").asMap, let fields = bodyFields(gp(tfm, "req")),
    let src = canonicalData(data, fields).asMap else { return data }
  let out = VMap(src.entries)
  let canons = Set(fields.map { $0.1 })
  for (orig, _) in fields where !canons.contains(orig) {
    out.entries.removeValue(forKey: orig)
  }
  return .map(out)
}

// A field the point neither sends nor routes keeps the name the caller gave.
private func passThrough(_ ctx: Context, _ data: Value, _ body: Value, _ fields: [(String, String)]?) -> Value {
  let kind = gpath(ctx.point, "body", "kind").asString
  guard let fields = fields, let src = data.asMap, let out = body.asMap,
    kind != "form", kind != "multipart" else { return body }
  var known = pointNames(ctx.point)
  for (orig, canon) in fields {
    known.insert(orig)
    known.insert(canon)
  }
  for (key, val) in src.entries where out.entries[key] == nil && !known.contains(key) && !key.hasPrefix("$") {
    out.entries[key] = val
  }
  return body
}

// Every name, in either spelling, of a point's arguments and its id alias.
private func pointNames(_ point: VMap?) -> Set<String> {
  var names = Set<String>()
  for kind in ["params", "header", "cookie", "query"] {
    for ad in gpath(point, "args", kind).asList?.items ?? [] {
      for key in ["name", "orig"] {
        if let n = gp(ad, key).asString { names.insert(n) }
      }
    }
  }
  for (key, val) in gp(point, "alias").asMap?.entries ?? [:] {
    names.insert(key)
    if let n = val.asString { names.insert(n) }
  }
  return names
}

private let formPathRef = try! NSRegularExpression(pattern: "^`([^`$.]+(?:\\.[^`$.]+)*)`\\z")

// The path of a transform that is one plain path: it reads a value and shapes
// none, so its reader takes the value as it stands.
private func formPath(_ form: Value) -> String? {
  guard let text = form.asString else { return nil }
  let whole = NSRange(text.startIndex..., in: text)
  return formPathRef.firstMatch(in: text, range: whole)
    .flatMap { Range($0.range(at: 1), in: text) }.map { String(text[$0]) }
}

func transformResponseUtil(_ ctx: Context) -> Value {
  if let sp = ctx.spec { sp.step = "resform" }

  guard let result = ctx.result, result.ok else { return .noval }

  if isEventRecord(ctx, result) {
    result.resdata = result.body
    return result.body
  }

  guard let tfm = gp(ctx.point, "transform").asMap else { return .noval }
  let resform = gp(tfm, "res")
  if isNil(resform) { return .noval }

  let dataMap = vm(
    ("ok", .bool(result.ok)),
    ("status", .int(Int64(result.status))),
    ("statusText", .string(result.statusText)),
    ("headers", .map(result.headers)),
    ("body", result.body),
    ("err", result.err == nil ? .noval : .nat(result.err!)),
    ("resdata", result.resdata),
    ("resmatch", result.resmatch == nil ? .noval : .map(result.resmatch!))
  )

  let resdata = formPath(resform).map { getpath(.map(dataMap), .string($0)) }
    ?? transformKept(.map(dataMap), resform)
  result.resdata = resdata
  return resdata
}

// MARK: - clean

// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.

// The clean registry, MUTABLE after makeOptions since features register
// values later. Held on the context beside the options, never in them.
// Nested in Utility, whose registry it is, so no entity type can collide
// with it.
extension Utility {
  public final class CleanConfig {
    public var active = true
    public var keys: [String] = []
    public var mask = "[redacted]"
    public var hint = 0
    public var min = 4

    // Requests on other threads clean while one registers, so the registry
    // is read and written under its own lock.
    private let lock = NSLock()
    private var registry: [[UInt8]] = []

    // What one call holds beside the registry; see cleanCallConfig.
    fileprivate let links: CleanLinks

    public var values: [String] {
      get { secrets.map { String(decoding: $0, as: UTF8.self) } }
      set { secrets = newValue.map { Array($0.utf8) } }
    }

    // The values in the bytes they are searched for in: an index into a String
    // is a walk, and none holds half of a surrogate pair.
    fileprivate var secrets: [[UInt8]] {
      get {
        lock.lock()
        defer { lock.unlock() }
        return registry
      }
      set {
        lock.lock()
        defer { lock.unlock() }
        registry = newValue
      }
    }

    public init() {
      links = CleanLinks()
    }

    fileprivate init(_ client: CleanConfig, _ secrets: [[UInt8]], _ links: CleanLinks) {
      active = client.active
      keys = client.keys
      mask = client.mask
      hint = client.hint
      min = client.min
      registry = secrets
      self.links = links
    }

    // The forms not yet registered are added, longest first, in one step.
    fileprivate func register(_ value: Value) {
      lock.lock()
      defer { lock.unlock() }
      registry = cleanRegister(registry, min, value)
    }
  }

  // The links that a call holds, in every form each travels in: the URLs
  // sorted, each with the place of the longest other that it begins with, and
  // the ones that name no host, which are told by standing alone.
  struct CleanLinks {
    var urls: [[UInt8]] = []
    var inner: [Int] = []
    var alone: Set<ArraySlice<UInt8>> = []
  }

  // What stands in a text from one place to another, and what to write there.
  struct CleanSpan {
    let from: Int
    let to: Int
    let clear: [UInt8]
  }

  // A live body of this call that is bytes, and its type. A response read
  // as text does not say how many bytes it was, so it is not sized.
  struct CleanBinaryBody {
    let live: [Value]
    let media: String?
    let sized: Bool
  }
}

private let cleanMaxDepth = 32

// How deep JSON inside JSON strings is read: each level that is written back
// doubles the backslashes inside it.
private let cleanMaxNest = 8

private let cleanCircular = "[circular]"

// The key of what stands in for a body of bytes; its value is the kind.
private let cleanBinary = "binary$"

private let cleanQuoteMark = UInt8(ascii: "\"")
private let cleanBackslash = UInt8(ascii: "\\")

// The letters that escape a character in a JSON string, and what each says.
private let cleanEscapes = Array("\"\\/bfnrt".utf8)
private let cleanControls = Array("\"\\/\u{8}\u{c}\n\r\t".utf8)

// Where a URL begins in a text, as it stands, percent-encoded or in base64:
// each group lists the small letters one place takes, in either case.
private let cleanSchemes: [[[UInt8]]] = [
  "h t t p : / /", "h t t p s : / /", "h t t p % 3 a % 2 f % 2 f", "h t t p s % 3 a % 2 f % 2 f",
  "as hf r 0u cu hf m 6 l y", "as hf r 0u cu d o v l",
].map { $0.split(separator: " ").map { Array($0.utf8) } }

// The search of a text for held links stays linear while no link holds more
// URLs than this.
private let cleanMostURLs = 8

// encodeURIComponent's unreserved set, by byte.
private let cleanUnreserved: [Bool] = {
  let kept = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()".utf8)
  return (0...255).map { kept.contains($0) }
}()

private func cleanNormKey(_ key: String) -> String {
  return key.lowercased()
    .replacingOccurrences(of: "-", with: "")
    .replacingOccurrences(of: "_", with: "")
}

// The names a list of keys gives, each as a key is compared.
private func cleanKeys(_ v: Value) -> [String] {
  cleanValues(v).map(cleanNormKey).filter { "" != $0 }
}

func cleanValues(_ v: Value) -> [String] {
  v.asList?.items.compactMap { $0.asString } ?? []
}

private func cleanCount(_ v: Value, _ dflt: Int) -> Int {
  switch v {
  case .int(let i):
    return 0 <= i ? Int(i) : dflt
  case .double(let d):
    return d.rounded(.down) == d && 0 <= d && d < 9.0e15 ? Int(d) : dflt
  default:
    return dflt
  }
}

// Each clean setting's default: the table's where the spec holds a type, else the spec's.
func cleanDefaults() -> VMap {
  let out = VMap()
  for key in ["active", "keys", "values", "mask", "hint", "min"] {
    let entry = OPTION["clean." + key]
    let dflt = entry?.dflt ?? .noval
    out.entries[key] = dflt.isNoval
      ? optionWalk(SdkSchema.optspec, entry?.path ?? "clean." + key) : clone(dflt)
  }
  return out
}

func makeCleanConfig(_ cleanopts: Value) -> Utility.CleanConfig {
  let opts = cleanopts.asMap ?? VMap()
  let cfg = Utility.CleanConfig()
  cfg.active = gp(opts, "active") != .bool(false)
  cfg.keys = cleanKeys(gp(opts, "keys"))
  cfg.values = []
  cfg.mask = gp(opts, "mask").asString ?? "[redacted]"
  cfg.hint = cleanCount(gp(opts, "hint"), 0)
  cfg.min = max(1, cleanCount(gp(opts, "min"), 4))
  return cfg
}

// A context without a registry (makeError accepts a bare one) still masks by
// the defaults.
func cleanConfigOf(_ ctx: Context) -> Utility.CleanConfig {
  if let cfg = ctx.cleancfg {
    return cfg
  }
  return makeCleanConfig(.map(cleanDefaults()))
}

// The client's registry, and what this call alone masks beside it.
private func cleanCallConfig(_ ctx: Context) -> Utility.CleanConfig {
  let cfg = cleanConfigOf(ctx)
  let own = cleanOwn(ctx)
  let links = cleanCallLinks(ctx, cfg.min)
  return own.isEmpty && links.urls.isEmpty && links.alone.isEmpty ? cfg :
    Utility.CleanConfig(cfg, cleanLongestFirst(cfg.secrets + own), links)
}

private func cleanOwn(_ ctx: Context) -> [[UInt8]] {
  return ctx.out["clean"] as? [[UInt8]] ?? []
}

// The links a call holds, for a copy of it: an attempt that outlives its
// deadline must not walk records its caller may change.
func cleanCallLinks(_ ctx: Context) -> Utility.CleanLinks {
  return cleanCallLinks(ctx, cleanConfigOf(ctx).min)
}

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
private func cleanCallLinks(_ ctx: Context, _ min: Int) -> Utility.CleanLinks {
  if let links = ctx.links {
    return links
  }
  guard let entity = ctx.entity,
    let paths = gpath(ctx.config, "entity", entity.getName(), "links").asList
  else {
    return Utility.CleanLinks()
  }

  var met: Set<[UInt8]> = []
  var held: Set<[UInt8]> = []
  var alone: Set<ArraySlice<UInt8>> = []
  func add(_ link: [UInt8]) {
    guard min <= cleanLength(link), link.contains(where: { UInt8(ascii: "/") == $0 || UInt8(ascii: "?") == $0 }),
      met.insert(link).inserted
    else {
      return
    }
    for form in cleanForms(link) {
      let starts = cleanURLStarts(form)
      if 0 == starts.first && starts.count <= cleanMostURLs { held.insert(form) } else { alone.insert(form[...]) }
    }
  }

  var fields: [[String]] = []
  for path in cleanValues(.list(paths)) {
    if path.hasPrefix("header:") {
      let name = path.dropFirst("header:".count).lowercased()
      add(Array(Response.headerValue(ctx.response?.headers ?? .noval, name).utf8))
    } else {
      fields.append(path.components(separatedBy: "."))
    }
  }

  // The list grows as it is walked, and takes each map and list once.
  var nodes: [Value] = []
  var walked: Set<ObjectIdentifier> = []
  func walk(_ val: Value) {
    if let node: AnyObject = val.asMap ?? val.asList, walked.insert(ObjectIdentifier(node)).inserted {
      nodes.append(val)
    }
  }
  walk(cleanHeld(entity) ?? .noval)
  walk(.map(ctx.reqdata))
  let result = ctx.result
  let body = result?.body ?? .noval
  let resdata = result?.resdata ?? .noval
  walk(body)
  for record in resdata.asList?.items ?? [resdata] {
    walk(record.asNative.flatMap(cleanHeld) ?? record)
  }
  var i = 0
  while i < nodes.count {
    let node = nodes[i]
    i += 1
    if let map = node.asMap {
      for path in fields {
        if let link = path.reduce(node, { gp($0, $1) }).asString { add(Array(link.utf8)) }
      }
      map.entries.values.forEach(walk)
    }
    node.asList?.items.forEach(walk)
  }

  // An answer already read has its text on the response before a result is made.
  let type = Response.headerValue(ctx.response?.headers ?? .noval, "content-type")
  let read = Response.isBinary(ctx.point, type) ? nil : ctx.response?.body.asString
  // An event stream, or an answer that did not parse, has its fields there alone.
  if let text = result?.text ?? read, isNil(body) || !isNil(gp(body, rawBodyKey)) {
    let names = Set(fields.map { Array($0[$0.count - 1].utf8) })
    cleanFieldTexts(Array(text.utf8), names).forEach(add)
  }

  return cleanSortLinks(held, alone)
}

// The record an entity holds: data() would copy it, and fire a hook that can
// clean in its turn.
private func cleanHeld(_ any: Any) -> Value? {
  return (any as? ProjectNameEntityBase)?.data
}

private func cleanSortLinks(
  _ held: Set<[UInt8]>, _ alone: Set<ArraySlice<UInt8>>
) -> Utility.CleanLinks {
  let urls = held.sorted { $0.lexicographicallyPrecedes($1) }
  var inner: [Int] = []
  for (i, url) in urls.enumerated() {
    var at = i - 1
    while -1 < at && cleanSame(urls[at], url, 0) < urls[at].count { at = inner[at] }
    inner.append(at)
  }
  return Utility.CleanLinks(urls: urls, inner: inner, alone: alone)
}

// The longest URL held that a text goes on with from a place. Each one that it
// does begins the last of them sorted before the text as well.
private func cleanLinkAt(_ links: Utility.CleanLinks, _ text: [UInt8], _ from: Int) -> [UInt8]? {
  var at = -1
  var end = links.urls.count
  while at + 1 < end {
    let mid = (at + 1 + end) / 2
    let url = links.urls[mid]
    let same = cleanSame(url, text, from)
    if same == url.count || (from + same < text.count && url[same] < text[from + same]) {
      at = mid
    } else {
      end = mid
    }
  }
  let same = at < 0 ? 0 : cleanSame(links.urls[at], text, from)
  while -1 < at && same < links.urls[at].count { at = links.inner[at] }
  return at < 0 ? nil : links.urls[at]
}

// How much of a URL a text goes on with, compared where it stands: the rest of
// the text would be a copy.
private func cleanSame(_ url: [UInt8], _ text: [UInt8], _ from: Int) -> Int {
  let end = min(url.count, text.count - from)
  var at = 0
  while at < end && url[at] == text[from + at] { at += 1 }
  return at
}

// The encoded forms a value travels in.
private func cleanForms(_ value: [UInt8]) -> [[UInt8]] {
  var out = [value]
  func add(_ form: [UInt8]) {
    if !form.isEmpty && !out.contains(form) { out.append(form) }
  }
  add(Array(Data(value).base64EncodedData()))
  add(cleanPercent(value))
  add(Array(cleanQuote(value).dropFirst().dropLast()))
  return out
}

private func cleanPercent(_ value: [UInt8]) -> [UInt8] {
  let digits = Array("0123456789ABCDEF".utf8)
  var out: [UInt8] = []
  for byte in value {
    if cleanUnreserved[Int(byte)] {
      out.append(byte)
    } else {
      out += [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]]
    }
  }
  return out
}

// Longest first, so a prefix of one value cannot break another.
private func cleanLongestFirst(_ values: [[UInt8]]) -> [[UInt8]] {
  return values.map { (cleanLength($0), $0) }.sorted { $1.0 < $0.0 }.map { $0.1 }
}

// The settings count a text as every target does, by its UTF-16 units.
private func cleanLength(_ text: [UInt8]) -> Int {
  return text.reduce(0) { 0x80 == $1 & 0xC0 ? $0 : $0 + ($1 < 0xF0 ? 1 : 2) }
}

private func cleanRegister(_ held: [[UInt8]], _ min: Int, _ value: Value) -> [[UInt8]] {
  guard let text = value.asString, min <= text.utf16.count else {
    return held
  }
  let met = cleanForms(Array(text.utf8)).filter { min <= cleanLength($0) && !held.contains($0) }
  return met.isEmpty ? held : cleanLongestFirst(held + met)
}

func cleanAddUtil(_ ctx: Context, _ value: Value) {
  cleanConfigOf(ctx).register(value)
}

// For a value that is a secret of this call alone, which ends with it: a client
// that kept each would hold and search more with every download.
func cleanAddCallUtil(_ ctx: Context, _ value: Value) {
  ctx.out["clean"] = cleanRegister(cleanOwn(ctx), cleanConfigOf(ctx).min, value)
}

// Every scalar under a sensitive name, at any depth and of any shape: a
// credential mistyped as a map or a number is still a credential, and the
// validation error that rejects it quotes it.
func cleanAddSensitiveUtil(_ ctx: Context, _ val: Value, _ under: Bool = false) {
  var seen: [ObjectIdentifier] = []
  cleanAddSensitiveAt(ctx, val, under, 0, &seen, nil)
}

private func cleanAddSensitiveAt(
  _ ctx: Context, _ val: Value, _ under: Bool, _ depth: Int, _ seen: inout [ObjectIdentifier],
  _ parent: String?
) {
  if cleanMaxDepth <= depth { return }
  switch val {
  case .string(let s):
    if under { cleanAddUtil(ctx, .string(s)) }
  case .int(let i):
    if under { cleanAddUtil(ctx, .string(String(i))) }
  case .double(let d):
    if under { for text in [String(d), stringify(val)] { cleanAddUtil(ctx, .string(text)) } }
  case .list(let l):
    if seen.contains(ObjectIdentifier(l)) { return }
    seen.append(ObjectIdentifier(l))
    for (i, item) in l.items.enumerated() {
      cleanAddSensitiveAt(ctx, item, under, depth + 1, &seen, String(i))
    }
  case .map(let m):
    if seen.contains(ObjectIdentifier(m)) { return }
    seen.append(ObjectIdentifier(m))
    // The keys under `feature` name features, not fields: `secrets` is no secret.
    let named = !(1 == depth && "feature" == parent)
    for (k, item) in m.entries {
      cleanAddSensitiveAt(ctx, item, under || (named && cleanKeyUtil(ctx, k)), depth + 1, &seen, k)
    }
  default:
    return
  }
}

private func cleanMaskValue(_ cfg: Utility.CleanConfig, _ value: String) -> String {
  if 0 < cfg.hint && value.utf16.count > 2 * cfg.hint {
    return cfg.mask + String(decoding: value.utf16.suffix(cfg.hint), as: UTF16.self)
  }
  return cfg.mask
}

private func cleanMaskText(_ cfg: Utility.CleanConfig, _ value: [UInt8]) -> [UInt8] {
  return Array(cleanMaskValue(cfg, String(decoding: value, as: UTF8.self)).utf8)
}

private func cleanString(_ cfg: Utility.CleanConfig, _ text: String) -> String {
  let bytes = Array(text.utf8)
  let clear = cleanText(cfg, bytes)
  return clear == bytes ? text : String(decoding: clear, as: UTF8.self)
}

private func cleanText(_ cfg: Utility.CleanConfig, _ text: [UInt8], _ nest: Int = 0) -> [UInt8] {
  if cfg.links.alone.contains(text[...]) {
    return cleanMaskText(cfg, text)
  }
  var out = cleanMaskSpans(cfg, text, cleanFieldSpans(cfg, text, nest) + cleanLinkSpans(cfg, text))
  for value in cfg.secrets {
    let spans = cleanValueSpans(cfg, out, value)
    out = cleanWithSpans(cfg, out, spans)
  }
  return out
}

private func cleanValueSpans(
  _ cfg: Utility.CleanConfig, _ text: [UInt8], _ value: [UInt8]
) -> [Utility.CleanSpan] {
  var spans: [Utility.CleanSpan] = []
  var found = cleanFind(text, value, 0)
  while let from = found {
    let to = from + value.count
    spans.append(Utility.CleanSpan(from: from, to: to, clear: spans.first?.clear ?? cleanMaskText(cfg, value)))
    found = cleanFind(text, value, to)
  }
  return spans
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
private func cleanMaskSpans(
  _ cfg: Utility.CleanConfig, _ text: [UInt8], _ spans: [Utility.CleanSpan]
) -> [UInt8] {
  if spans.isEmpty {
    return text
  }
  let all = cfg.secrets.reduce(into: spans) { $0 += cleanValueSpans(cfg, text, $1) }
  return cleanWithSpans(cfg, text, all.sorted { $0.from != $1.from ? $0.from < $1.from : $1.to < $0.to })
}

private func cleanWithSpans(
  _ cfg: Utility.CleanConfig, _ text: [UInt8], _ spans: [Utility.CleanSpan]
) -> [UInt8] {
  if spans.isEmpty {
    return text
  }
  var out: [UInt8] = []
  var last = Utility.CleanSpan(from: 0, to: 0, clear: [])
  for span in spans {
    if last.to <= span.from {
      out += last.clear
      out += text[last.to..<span.from]
      last = span
    } else if last.to < span.to {
      last = Utility.CleanSpan(from: last.from, to: span.to, clear: Array(cfg.mask.utf8))
    }
  }
  return out + last.clear + text[last.to...]
}

private func cleanLinkSpans(_ cfg: Utility.CleanConfig, _ text: [UInt8]) -> [Utility.CleanSpan] {
  if cfg.links.urls.isEmpty {
    return []
  }
  return cleanURLStarts(text).compactMap { at in
    cleanLinkAt(cfg.links, text, at).map {
      Utility.CleanSpan(from: at, to: at + $0.count, clear: cleanMaskText(cfg, $0))
    }
  }
}

private func cleanURLStarts(_ text: [UInt8]) -> [Int] {
  var starts: [Int] = []
  var at = 0
  while at < text.count {
    let past = cleanURLStart(text, at)
    if nil != past { starts.append(at) }
    at = past ?? at + 1
  }
  return starts
}

// Past the letters that begin a URL at a place; nil where none begins there.
private func cleanURLStart(_ text: [UInt8], _ at: Int) -> Int? {
  let first = cleanSmall(text[at])
  guard UInt8(ascii: "h") == first || UInt8(ascii: "a") == first || UInt8(ascii: "s") == first else {
    return nil
  }
  return cleanSchemes.first { start in
    at + start.count <= text.count && start.indices.allSatisfy { start[$0].contains(cleanSmall(text[at + $0])) }
  }.map { at + $0.count }
}

private func cleanSmall(_ byte: UInt8) -> UInt8 {
  return UInt8(ascii: "A") <= byte && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
private func cleanFieldSpans(
  _ cfg: Utility.CleanConfig, _ text: [UInt8], _ nest: Int
) -> [Utility.CleanSpan] {
  var spans: [Utility.CleanSpan] = []
  var named: [ArraySlice<UInt8>: Bool] = [:]
  let alone = cfg.links.alone
  var masked = [0, 0]
  var reading = 0
  var found = text.firstIndex(of: cleanQuoteMark)
  while let at = found {
    let next = cleanStringEnd(text, at)
    let token = text[at..<next]
    if let from = cleanFieldValue(text, next), masked[reading] <= from {
      let secret = named[token] ?? cleanSensitiveKey(cfg, cleanUnquote(token).map { String(decoding: $0, as: UTF8.self) })
      named[token] = secret
      if secret {
        let to = cleanValueEnd(text, from)
        masked[reading] = to
        let value = text[from..<to]
        if !value.isEmpty && !value.elementsEqual("null".utf8) {
          let clear = cleanUnquote(value).map { cleanMaskText(cfg, $0) } ?? Array(cfg.mask.utf8)
          spans.append(Utility.CleanSpan(from: from, to: to, clear: cleanQuote(clear)))
        }
      }
    }
    if cleanEscaped(token), let held = cleanUnquoteCut(token) {
      let clear = nest < cleanMaxNest ? cleanText(cfg, held, nest + 1) : Array(cfg.mask.utf8)
      if held != clear {
        spans.append(Utility.CleanSpan(from: at, to: next, clear: cleanQuote(clear)))
      }
    }
    let link = cleanBetween(token)
    if alone.contains(link) {
      spans.append(Utility.CleanSpan(from: at + 1, to: at + 1 + link.count, clear: cleanMaskText(cfg, Array(link))))
    }
    reading = 1 - reading
    found = text[max(at + 1, next - 1)...].firstIndex(of: cleanQuoteMark)
  }
  return spans
}

// Where bytes stand in a text, from a place on.
private func cleanFind(_ text: [UInt8], _ part: [UInt8], _ from: Int) -> Int? {
  return text.withUnsafeBytes { text in
    part.withUnsafeBytes { part in
      guard let start = text.baseAddress, let first = part.first else {
        return nil
      }
      var at = from
      while at + part.count <= text.count,
        let found = memchr(start + at, Int32(first), text.count - part.count - at + 1)
      {
        at = start.distance(to: UnsafeRawPointer(found))
        if 0 == memcmp(found, part.baseAddress!, part.count) {
          return at
        }
        at += 1
      }
      return nil
    }
  }
}

// Whether an escape can hide what a JSON string says from a search of the text.
private func cleanEscaped(_ token: ArraySlice<UInt8>) -> Bool {
  return token.indices.dropLast().contains { at in
    cleanBackslash == token[at] && (cleanQuoteMark == token[at + 1] || cleanBackslash == token[at + 1]
      || UInt8(ascii: "/") == token[at + 1] || UInt8(ascii: "u") == token[at + 1])
  }
}

// Where the value of a JSON field begins, for a name that ends at `end`; nil
// where no value follows it.
private func cleanFieldValue(_ text: [UInt8], _ end: Int) -> Int? {
  let colon = cleanPastSpace(text, end)
  return colon < text.count && UInt8(ascii: ":") == text[colon] ? cleanPastSpace(text, colon + 1) : nil
}

// What a text states, as JSON does, for each field of these names, however it
// spells them.
private func cleanFieldTexts(_ text: [UInt8], _ names: Set<[UInt8]>) -> [[UInt8]] {
  var out: [[UInt8]] = []
  var found = text.firstIndex(of: cleanQuoteMark)
  while let at = found {
    let next = cleanStringEnd(text, at)
    if let from = cleanFieldValue(text, next), from < text.count, cleanQuoteMark == text[from],
      let name = cleanUnquote(text[at..<next]), names.contains(name),
      let held = cleanUnquoteCut(text[from..<cleanStringEnd(text, from)])
    {
      out.append(held)
    }
    found = text[max(at + 1, next - 1)...].firstIndex(of: cleanQuoteMark)
  }
  return out
}

private func cleanPastSpace(_ text: [UInt8], _ at: Int) -> Int {
  var past = at
  while past < text.count && text[past] <= UInt8(ascii: " ") { past += 1 }
  return past
}

// Past the JSON string that begins at `at`.
private func cleanStringEnd(_ text: [UInt8], _ at: Int) -> Int {
  var i = at + 1
  while i < text.count {
    let c = text[i]
    i += 1
    if cleanQuoteMark == c { return i }
    if cleanBackslash == c { i += 1 }
  }
  return text.count
}

// Past the JSON value that begins at `at`, a list or a map whole.
private func cleanValueEnd(_ text: [UInt8], _ at: Int) -> Int {
  var depth = 0
  var i = at
  while i < text.count {
    let c = text[i]
    if cleanQuoteMark == c {
      i = cleanStringEnd(text, i)
      if 0 == depth { return i }
      continue
    }
    if UInt8(ascii: "{") == c || UInt8(ascii: "[") == c {
      depth += 1
    } else if UInt8(ascii: "}") == c || UInt8(ascii: "]") == c {
      if 0 == depth { return i }
      depth -= 1
      if 0 == depth { return i + 1 }
    } else if 0 == depth && (UInt8(ascii: ",") == c || c <= UInt8(ascii: " ")) {
      return i
    }
    i += 1
  }
  return text.count
}

// What a JSON string says; nil where the text is no whole one. The SDK's own
// reader takes a String, which would lose half of a surrogate pair: here it
// stays, as the bytes UTF-8 would give it, so that cleanQuote can write it back.
private func cleanUnquote(_ token: ArraySlice<UInt8>) -> [UInt8]? {
  guard 2 <= token.count, cleanQuoteMark == token.first, cleanQuoteMark == token.last else {
    return nil
  }
  let body = token.dropFirst().dropLast()
  if !body.contains(cleanBackslash) {
    return Array(body)
  }
  var out: [UInt8] = []
  var i = body.startIndex
  while i < body.endIndex {
    let c = body[i]
    i += 1
    if c < UInt8(ascii: " ") || cleanQuoteMark == c {
      return nil
    }
    if cleanBackslash != c {
      out.append(c)
      continue
    }
    guard i < body.endIndex else {
      return nil
    }
    if let at = cleanEscapes.firstIndex(of: body[i]) {
      out.append(cleanControls[at])
      i += 1
      continue
    }
    guard var code = cleanEscapedCode(body, i) else {
      return nil
    }
    i += 5
    if 0xD800 == code & 0xFC00, i < body.endIndex, cleanBackslash == body[i],
      let low = cleanEscapedCode(body, i + 1), 0xDC00 == low & 0xFC00
    {
      code = 0x10000 + ((code & 0x3FF) << 10) + (low & 0x3FF)
      i += 6
    }
    cleanEncode(code, &out)
  }
  return out
}

// The code that `u` and its digits stand for, where they stand at a place.
private func cleanEscapedCode(_ text: ArraySlice<UInt8>, _ at: Int) -> UInt32? {
  guard at + 5 <= text.endIndex, UInt8(ascii: "u") == text[at] else {
    return nil
  }
  var code: UInt32 = 0
  for byte in text[(at + 1)..<(at + 5)] {
    guard let digit = Character(UnicodeScalar(byte)).hexDigitValue else {
      return nil
    }
    code = code << 4 | UInt32(digit)
  }
  return code
}

private func cleanEncode(_ code: UInt32, _ out: inout [UInt8]) {
  if code < 0x80 {
    out.append(UInt8(code))
    return
  }
  let past = code < 0x800 ? 1 : code < 0x10000 ? 2 : 3
  let lead: [UInt32] = [0, 0xC0, 0xE0, 0xF0]
  out.append(UInt8(lead[past] | code >> (6 * past)))
  for left in (0..<past).reversed() {
    out.append(UInt8(0x80 | (code >> (6 * left)) & 0x3F))
  }
}

// A JSON string as JSON.stringify writes it, half of a surrogate pair too.
private func cleanQuote(_ text: [UInt8]) -> [UInt8] {
  var out = [cleanQuoteMark]
  var i = 0
  while i < text.count {
    let c = text[i]
    i += 1
    if UInt8(ascii: "/") != c, let at = cleanControls.firstIndex(of: c) {
      out += [cleanBackslash, cleanEscapes[at]]
    } else if c < UInt8(ascii: " ") {
      out += String(format: "\\u%04x", UInt32(c)).utf8
    } else if 0xED == c, i + 1 < text.count, 0xA0 == text[i] & 0xE0 {
      out += String(format: "\\u%04x", 0xD000 | UInt32(text[i] & 0x3F) << 6 | UInt32(text[i + 1] & 0x3F)).utf8
      i += 2
    } else {
      out.append(c)
    }
  }
  return out + [cleanQuoteMark]
}

// What stands between a string's quotes, the last of which a cut text lacks.
private func cleanBetween(_ token: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
  let body = token.dropFirst()
  return cleanQuoteMark == body.last ? body.dropLast() : body
}

// As cleanUnquote, for a string that may run past the end of its text.
private func cleanUnquoteCut(_ token: ArraySlice<UInt8>) -> [UInt8]? {
  return cleanUnquote(token) ?? cleanUnquote(token + [cleanQuoteMark])
    ?? cleanUnquote(cleanUncut(token) + [cleanQuoteMark])
}

// The text without an escape that its end cuts short.
private func cleanUncut(_ token: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
  let digits = token.suffix(3).reversed().prefix { nil != Character(UnicodeScalar($0)).hexDigitValue }.count
  let coded = token.dropLast(digits)
  let start = UInt8(ascii: "u") == coded.last.map(cleanSmall) ? coded.dropLast() : token
  return cleanBackslash == start.last ? start.dropLast() : token
}

private func cleanSensitiveKey(_ cfg: Utility.CleanConfig, _ key: String?) -> Bool {
  guard let key = key else { return false }
  let nk = cleanNormKey(key)
  return cfg.keys.contains { nk.contains($0) }
}

// The request body of a point the model marks binary, and a response body
// that is bytes. A string shorter than the registry accepts is not told from
// ordinary text.
private func cleanBinaryBodiesOf(
  _ ctx: Context, _ cfg: Utility.CleanConfig
) -> [Utility.CleanBinaryBody] {
  func known(_ held: [Value]) -> [Value] {
    held.filter { v in
      if let text = v.asString, text.utf16.count < cfg.min { return false }
      return !isNil(v)
    }
  }
  var bodies: [Utility.CleanBinaryBody] = []

  let body = gp(ctx.point, "body")
  if gp(body, "kind").asString == "raw", gp(body, "binary").asBool == true {
    let raw = ctx.sources?.entries[rawBodyKey] ?? ctx.reqdata.entries[rawBodyKey] ?? Value.noval
    let held: Value = (raw.asNative as? BinarySource).map { Value.nat($0.data) } ?? Value.noval
    bodies.append(Utility.CleanBinaryBody(
      live: known([ctx.spec?.body ?? Value.noval, raw, held]),
      media: gp(body, "media").asString, sized: true))
  }

  // An encoded multipart body, and a form body that carries a file.
  let kind = gp(body, "kind").asString
  let files = gp(body, "fields").asList?.items.contains { gp($0, "binary").asBool == true } ?? false
  if kind == "multipart" || (kind == "form" && files) {
    let sent = ctx.spec.map { Response.headerValue(.map($0.headers), "content-type") } ?? ""
    bodies.append(Utility.CleanBinaryBody(
      live: known([ctx.spec?.body ?? Value.noval]),
      media: sent.isEmpty ? nil : sent, sized: true))
  }

  if let response = ctx.response {
    let type = Response.headerValue(response.headers, "content-type")
    if untakenLink(ctx) || Response.isBinary(ctx.point, type) {
      bodies.append(Utility.CleanBinaryBody(
        live: known([response.body, ctx.result?.text.map { Value.string($0) } ?? .noval]), media: type.isEmpty ? nil : type, sized: false))
    }
  }

  return bodies.filter { !$0.live.isEmpty }
}

// What a link states for itself is secret, so its answer's text is not shown
// until it is taken.
private func untakenLink(_ ctx: Context) -> Bool {
  return gp(ctx.transfer, "answered").asNative is (Context) throws -> Void && isNil(ctx.result?.body ?? .noval)
}

// The size of a value that is bytes. The array is matched by its exact
// type: an empty array of any element casts to an empty [UInt8].
private func cleanByteCount(_ any: Any) -> Int? {
  if let data = any as? Data { return data.count }
  if type(of: any) == [UInt8].self, let bytes = any as? [UInt8] { return bytes.count }
  return nil
}

private func cleanBytes(_ size: Int?, _ media: String?) -> Value {
  let desc = VMap()
  desc.entries[cleanBinary] = .string("bytes")
  if let size = size { desc.entries["size"] = .int(Int64(size)) }
  if let media = media { desc.entries["type"] = .string(media) }
  return .map(desc)
}

// Bytes are described, never copied (ADR-006): the kind, and the size and
// media type where they are known. A string is bytes only as a live body,
// and is sized as UTF-8.
private func cleanDescribeBinary(_ val: Value, _ bins: [Utility.CleanBinaryBody]) -> Value? {
  let bin = bins.first(where: { $0.live.contains(val) })
  switch val {
  case .string(let s):
    guard let bin = bin else { return nil }
    return cleanBytes(bin.sized ? s.utf8.count : nil, bin.media)
  case .native(let ref):
    guard let size = cleanByteCount(ref.value) else { return nil }
    return cleanBytes(size, bin?.media)
  default:
    return nil
  }
}

// A masked plain-data copy: closures dropped, cycles cut, and nothing shared
// with the live value, whose spec must stay raw. A typed pipeline product
// carried as a native (a Spec, a Result, a feature record) reads through its
// stored properties, the way `dump` would; the context reads through its
// own record so its client, options and config never enter.
private func cleanSnapshot(
  _ cfg: Utility.CleanConfig, _ bin: [Utility.CleanBinaryBody], _ val: Value, _ key: String?,
  _ depth: Int, _ seen: inout [ObjectIdentifier]
) -> Value {
  switch val {
  case .noval, .null, .sentinel:
    return val
  case .string(let s):
    if cleanSensitiveKey(cfg, key) {
      return .string(cleanMaskValue(cfg, s))
    }
    return cleanDescribeBinary(val, bin) ?? .string(cleanString(cfg, s))
  case .function:
    return .noval
  case .bool, .int, .double:
    return cleanSensitiveKey(cfg, key) ? .string(cfg.mask) : val
  case .native(let ref):
    if cleanMaxDepth <= depth || seen.contains(ObjectIdentifier(ref)) {
      return .string(cleanCircular)
    }
    if cleanSensitiveKey(cfg, key) {
      return .string(cfg.mask)
    }
    if let desc = cleanDescribeBinary(val, bin) {
      return desc
    }
    seen.append(ObjectIdentifier(ref))
    defer { seen.removeLast() }
    return cleanNative(cfg, bin, ref.value, key, depth, &seen)
  case .list(let l):
    if cleanMaxDepth <= depth || seen.contains(ObjectIdentifier(l)) {
      return .string(cleanCircular)
    }
    if cleanSensitiveKey(cfg, key) {
      return .string(cfg.mask)
    }
    seen.append(ObjectIdentifier(l))
    defer { seen.removeLast() }
    let out = VList()
    for item in l.items {
      out.items.append(cleanSnapshot(cfg, bin, item, nil, depth + 1, &seen))
    }
    return .list(out)
  case .map(let m):
    if cleanMaxDepth <= depth || seen.contains(ObjectIdentifier(m)) {
      return .string(cleanCircular)
    }
    if cleanSensitiveKey(cfg, key) {
      return .string(cfg.mask)
    }
    seen.append(ObjectIdentifier(m))
    defer { seen.removeLast() }
    let out = VMap()
    for (k, item) in m.entries {
      let v = cleanSnapshot(cfg, bin, item, k, depth + 1, &seen)
      if !v.isNoval { out.entries[cleanName(cfg, out, k)] = v }
    }
    return .map(out)
  }
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
private func cleanName(_ cfg: Utility.CleanConfig, _ out: VMap, _ key: String) -> String {
  let name = cleanString(cfg, key)
  if name == key || out.entries[name] == nil {
    return name
  }
  var i = 1
  while out.entries[name + "#" + String(i)] != nil { i += 1 }
  return name + "#" + String(i)
}

private func cleanErrorRecord(
  _ cfg: Utility.CleanConfig, _ bin: [Utility.CleanBinaryBody], _ err: Error, _ depth: Int,
  _ seen: inout [ObjectIdentifier]
) -> Value {
  let out = VMap()
  out.entries["message"] = .string(cleanString(cfg, errMessage(err)))
  if let se = err as? ProjectNameError {
    out.entries["sdk"] = .string(se.sdk)
    out.entries["code"] = .string(cleanString(cfg, se.code))
    out.entries["status"] = .int(Int64(se.status))
    out.entries["result"] = cleanSnapshot(cfg, bin, se.resultVal, "result", depth + 1, &seen)
    out.entries["spec"] = cleanSnapshot(cfg, bin, se.specVal, "spec", depth + 1, &seen)
  }
  return .map(out)
}

// A native the loose model carries. The pipeline's own products are read
// through their stored properties; anything else (a closure, a foreign
// object) is dropped, as a function is.
private func cleanNative(
  _ cfg: Utility.CleanConfig, _ bin: [Utility.CleanBinaryBody], _ any: Any, _ key: String?,
  _ depth: Int, _ seen: inout [ObjectIdentifier]
) -> Value {
  if let v = any as? Value {
    return cleanSnapshot(cfg, bin, v, key, depth, &seen)
  }
  if let m = any as? VMap {
    return cleanSnapshot(cfg, bin, .map(m), key, depth, &seen)
  }
  if let l = any as? VList {
    return cleanSnapshot(cfg, bin, .list(l), key, depth, &seen)
  }
  if let s = any as? String {
    return cleanSnapshot(cfg, bin, .string(s), key, depth, &seen)
  }
  if let b = any as? Bool {
    return cleanSnapshot(cfg, bin, .bool(b), key, depth, &seen)
  }
  if let i = any as? Int {
    return cleanSnapshot(cfg, bin, .int(Int64(i)), key, depth, &seen)
  }
  if let i = any as? Int64 {
    return cleanSnapshot(cfg, bin, .int(i), key, depth, &seen)
  }
  if let d = any as? Double {
    return cleanSnapshot(cfg, bin, .double(d), key, depth, &seen)
  }
  let number = knownNumber(.nat(any))
  if number.isNumber {
    return cleanSnapshot(cfg, bin, number, key, depth, &seen)
  }
  if let err = any as? Error {
    return cleanErrorRecord(cfg, bin, err, depth, &seen)
  }
  if let ctx = any as? Context {
    return cleanSnapshot(cfg, bin, .map(ctx.rawRecord()), key, depth, &seen)
  }
  if let source = any as? BinarySourceBase {
    return cleanSensitiveKey(cfg, key) ? .string(cfg.mask) : .map(source.describe())
  }
  if let plan = any as? BodyPlan {
    return cleanSensitiveKey(cfg, key) ? .string(cfg.mask) : .map(plan.describe())
  }
  if let ent = any as? Entity {
    return .string(ent.getName())
  }
  if any is ProjectNameSDK {
    return .noval
  }
  // Bytes a typed product holds in a stored property are never mirrored.
  if let size = cleanByteCount(any) {
    return cleanSensitiveKey(cfg, key) ? .string(cfg.mask) : cleanBytes(size, nil)
  }

  let mirror = Mirror(reflecting: any)
  if mirror.displayStyle == .optional {
    guard let inner = mirror.children.first?.value else { return .null }
    return cleanNative(cfg, bin, inner, key, depth, &seen)
  }
  if mirror.displayStyle == .collection || mirror.displayStyle == .set {
    let out = VList()
    for child in mirror.children {
      let v = cleanNative(cfg, bin, child.value, nil, depth + 1, &seen)
      out.items.append(v)
    }
    return .list(out)
  }
  if mirror.displayStyle == .dictionary {
    // Sorted, so colliding masked names number the same way every run.
    var pairs: [(String, Any)] = []
    for child in mirror.children {
      let pair = Mirror(reflecting: child.value).children.map { $0.value }
      guard 2 == pair.count else { continue }
      pairs.append((String(describing: pair[0]), pair[1]))
    }
    let out = VMap()
    for (k, item) in pairs.sorted(by: { $0.0 < $1.0 }) {
      let v = cleanNative(cfg, bin, item, k, depth + 1, &seen)
      if !v.isNoval { out.entries[cleanName(cfg, out, k)] = v }
    }
    return .map(out)
  }
  if mirror.displayStyle == .class || mirror.displayStyle == .struct {
    let out = VMap()
    for child in mirror.children {
      guard let label = child.label else { continue }
      let v = cleanNative(cfg, bin, child.value, label, depth + 1, &seen)
      if !v.isNoval { out.entries[label] = v }
    }
    return .map(out)
  }
  return .noval
}

// The SDK's own error is cleaned in place, since it is about to be thrown.
func cleanUtil(_ ctx: Context, _ val: Value) -> Value {
  if !cleanConfigOf(ctx).active {
    return val
  }

  let cfg = cleanCallConfig(ctx)

  if let s = val.asString {
    return .string(cleanString(cfg, s))
  }

  let bin = cleanBinaryBodiesOf(ctx, cfg)

  if let err = val.asNative as? ProjectNameError {
    var seen: [ObjectIdentifier] = []
    err.message = cleanString(cfg, err.message)
    err.code = cleanString(cfg, err.code)
    if !isNil(err.resultVal) {
      err.resultVal = cleanSnapshot(cfg, bin, err.resultVal, "result", 1, &seen)
    }
    if !isNil(err.specVal) {
      err.specVal = cleanSnapshot(cfg, bin, err.specVal, "spec", 1, &seen)
    }
    return val
  }

  if val.asNative is Error {
    return val
  }

  var seen: [ObjectIdentifier] = []
  return cleanSnapshot(cfg, bin, val, nil, 0, &seen)
}

func cleanKeyUtil(_ ctx: Context, _ key: String) -> Bool {
  return cleanSensitiveKey(cleanConfigOf(ctx), key)
}

func doneUtil(_ ctx: Context) throws -> Value {
  cleanExplain(ctx)

  if let result = ctx.result, result.ok {
    return result.resdata
  }

  return try makeErrorUtil(ctx, nil)
}

// Refilled in place: the caller holds this very map (the Context took it out of
// the ctrl map), so a replacement would leave them reading the raw one.
func cleanExplain(_ ctx: Context) {
  guard let explain = ctx.ctrl.explain else {
    return
  }
  if let cleaned = cleanUtil(ctx, .map(explain)).asMap, cleaned !== explain {
    if let live = explain.entries["fetchdef"]?.asMap, let copied = cleaned.entries["fetchdef"]?.asMap {
      cleaned.entries["fetchdef"] = .map(sentFetchdef(copied, live))
    }
    explain.entries = cleaned.entries
  }
  if let rm = explain.entries["result"]?.asMap {
    rm.entries.removeValue(forKey: "err")
  }
  // With clean off it is the live result, whose data the entity holds.
  if let live = explain.entries["result"]?.asNative as? Result {
    explain.entries["result"] = .nat(Result(copying: live))
  }
}

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
private func sentFetchdef(_ cleaned: VMap, _ live: VMap) -> VMap {
  let fetchdef = VMap()
  for key in ["url", "method", "headers"] {
    if let val = cleaned.entries[key] {
      fetchdef.entries[key] = val
    }
  }
  switch live.entries["body"] ?? .noval {
  case .string(let text):
    fetchdef.entries["bodySize"] = .int(Int64(text.count))
  case .native(let ref):
    if let data = ref.value as? Data {
      fetchdef.entries["bodySize"] = .int(Int64(data.count))
    } else if let bytes = ref.value as? [UInt8] {
      fetchdef.entries["bodySize"] = .int(Int64(bytes.count))
    }
  default:
    if let size = live.entries["bodySize"] {
      fetchdef.entries["bodySize"] = size
    }
  }
  return fetchdef
}

// Whether a named value is a secret: by its name, or by what it holds.
// Answered with clean off too: a redirect asks, not a diagnostic.
func cleanSecretUtil(_ ctx: Context, _ key: String, _ value: Value) -> Bool {
  let cfg = cleanCallConfig(ctx)
  if cleanSensitiveKey(cfg, key) {
    return true
  }
  guard let text = value.asString.map({ Array($0.utf8) }) else { return false }
  return text != cleanText(cfg, text)
}
