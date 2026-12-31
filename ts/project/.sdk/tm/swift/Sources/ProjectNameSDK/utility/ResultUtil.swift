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
    if let resp = response, let unread = resp.stream, raw || "failed" == reader {
      previewed = true
      let preview = boundedText(unread, errorBodyMax)
      resp.cancel?()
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
    return ctx.makeError("request_aborted", "request aborted")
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

func boundedText(_ reader: () throws -> Data?, _ max: Int) -> String {
  var all = Data()
  while all.count < max {
    guard let chunk = try? reader() else {
      break
    }
    all.append(chunk.prefix(max - all.count))
  }
  return String(decoding: all, as: UTF8.self)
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
    private var registry: [String] = []

    public var values: [String] {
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

    public init() {}

    // The forms not yet registered are added, longest first, in one step.
    func register(_ forms: [String]) {
      lock.lock()
      defer { lock.unlock() }
      var changed = false
      for form in forms where form.count >= min && !registry.contains(form) {
        registry.append(form)
        changed = true
      }
      if changed {
        registry.sort { $0.count > $1.count }
      }
    }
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
private let cleanCircular = "[circular]"

// The key of what stands in for a body of bytes; its value is the kind.
private let cleanBinary = "binary$"

// encodeURIComponent's unreserved set.
private let cleanUnreserved = CharacterSet(
  charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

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

// The encoded forms a value travels in.
private func cleanForms(_ value: String) -> [String] {
  var out = [value]
  func add(_ s: String) {
    if s != "" && !out.contains(s) { out.append(s) }
  }
  add(Data(value.utf8).base64EncodedString())
  add(value.addingPercentEncoding(withAllowedCharacters: cleanUnreserved) ?? "")
  add(String(JSON.quoted(value).dropFirst().dropLast()))
  return out
}

func cleanAddUtil(_ ctx: Context, _ value: Value) {
  let cfg = cleanConfigOf(ctx)
  guard let s = value.asString, s.count >= cfg.min else { return }
  cfg.register(cleanForms(s))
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
  if 0 < cfg.hint && value.count > 2 * cfg.hint {
    return cfg.mask + String(value.suffix(cfg.hint))
  }
  return cfg.mask
}

private func cleanString(_ cfg: Utility.CleanConfig, _ text: String) -> String {
  var out = text
  for value in cfg.values where out.contains(value) {
    out = out.replacingOccurrences(of: value, with: cleanMaskValue(cfg, value))
  }
  return out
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
      if let text = v.asString, text.count < cfg.min { return false }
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
    if Response.isBinary(ctx.point, type) {
      bodies.append(Utility.CleanBinaryBody(
        live: known([response.body, ctx.result?.text.map { Value.string($0) } ?? .noval]), media: type.isEmpty ? nil : type, sized: false))
    }
  }

  return bodies.filter { !$0.live.isEmpty }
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
  case .noval, .null:
    return val
  case .sentinel:
    return ringMark(val) ? .string(cleanCircular) : val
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
  let cfg = cleanConfigOf(ctx)

  if !cfg.active {
    return val
  }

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
  return cleanSnapshot(cfg, bin, ringCut(val), nil, 0, &seen)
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
  guard let explain = ctx.ctrl.explain else { return }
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

// Whether a named value is a secret: by its name, or by a registered value
// it holds. Answered with clean off too: a redirect asks, not a diagnostic.
func cleanSecretUtil(_ ctx: Context, _ key: String, _ value: Value) -> Bool {
  let cfg = cleanConfigOf(ctx)
  if cleanSensitiveKey(cfg, key) {
    return true
  }
  guard let text = value.asString else { return false }
  return cfg.values.contains { text.contains($0) }
}
