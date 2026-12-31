import {
  cleanSkips,
  cmp,
  each,
  entityCollection,
  File,
  Content,
  targetFeatures,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import { swiftString } from './utility_swift'
import { swiftAccessor } from './Language_swift'


// The canary sweep, the swift twin of TestClean_ts.ts. The entity accessors
// and their operations are typed methods, so the candidates the sweep drives
// are emitted from the model rather than found by walking the client at run
// time. The helper types nest in the test case: the swift type guard reads
// top-level declarations, and the Tests module is a namespace of its own.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  // CostRecord is declared by the cost feature's source, which ships only
  // when the model selects the feature.
  const cost = null != targetFeatures(model, target).cost

  // Same order the ts sweep tries: list, then load, then the rest.
  const rank: Record<string, number> = { list: 0, load: 1 }
  const candidates = each(entityCollection(model))
    .filter((e: any) => false !== e.active)
    .map((e: any) => ({
      name: e.name,
      Name: e.Name,
      ops: Object.keys(e.op || {})
        .sort((a, b) => (rank[a] ?? 2) - (rank[b] ?? 2)),
      params: Object.fromEntries(Object.keys(e.op || {})
        .map((op: string) => [op, pointParams(e.op[op])])),
    }))
    .filter((c: any) => 0 < c.ops.length)

  // Inside Tests/<Name>SdkTests already: Test_swift.ts opens those folders.
  File({ name: 'CleanTest.' + target.ext }, () =>
    Content(render(model.const.Name, auth, candidates, cost, cleanSkips(model))))
})


// The path parameters an operation's points declare, as the runtime config
// carries them under points[].args.params.
function pointParams(opdef: any): string[] {
  const names: string[] = []
  for (const point of each(opdef?.points || [])) {
    if (false === point?.a) continue
    for (const arg of each(point?.g?.params || [])) {
      if (false !== arg?.a && 'string' === typeof arg?.n && !names.includes(arg.n)) {
        names.push(arg.n)
      }
    }
  }
  return names
}


function render(
  Name: string,
  auth: { suppressed: boolean, where: string, name: string, basic: boolean },
  candidates: { name: string, Name: string, ops: string[], params: Record<string, string[]> }[],
  cost: boolean,
  skips: { body: string, raw: string[], answer: string },
): string {
  const swiftList = (items: string[]) => '[' + items.map((i) => swiftString(i)).join(', ') + ']'
  const candidateLines = candidates.map((c) =>
    `    Candidate(name: ${swiftString(c.name)}, accessor: { $0.${swiftAccessor(c.Name)}(nil) }, ` +
    `ops: ${swiftList(c.ops)}, params: [${c.ops.map((o) =>
      swiftString(o) + ': ' + swiftList(c.params[o] || [])).join(', ')}]),`)
    .join('\n')

  return `// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// the SDK is searched for the canaries and their encoded forms; a second
// sweep does the same for a body of bytes. With clean off the canary MUST show.

import Foundation
import XCTest

@testable import ${Name}Sdk

// Generated: the credential's wire placement is fixed when the SDK is built.
private let authSuppressed = ${auth.suppressed ? 'true' : 'false'}
private let authWhere = ${swiftString(auth.where)}
private let authName = ${swiftString(auth.name)}

// Generated: why no body of bytes is swept, "" where a write sends one, and why
// no answer is.
private let noBody = ${swiftString(skips.body)}
private let noAnswer = ${swiftString(skips.answer)}

// Generated: the operations that answer a plain call with text or bytes.
private let rawAnswers: Set<String> = [${skips.raw.map(swiftString).join(', ')}]

// The skip of a sweep of a body of bytes, where no write sends one.
private func skippedBody() -> XCTSkip {
  XCTAssertFalse(noBody.isEmpty, "a write of this SDK sends a binary body, and no accessor reaches it")
  return XCTSkip(noBody)
}

private let canaryCredential = "CANARY-APIKEY-k9x2m7q4p1"
private let canarySecret = "CANARY-SECRET-w3e8r5t2y6"
private let canaryHeader = "CANARY-HEADER-z1x4c7v0b3"
private let canaryValue = "CANARY-VALUE-n5m8b2v9c4"
private let canaryConfig = "CANARY-CONFIG-h6j3k8l2m5"

// The options the client's set binds, its credential's first.
private let KEYS: [String] = SdkRunner.setIds(SdkRunner.setOf())

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
private let VALUES: [Value] = [Value.string(canaryValue)] + (KEYS.isEmpty ? [Value.string(canaryCredential)] : [Value]())

private let mask = "[redacted]"

// encodeURIComponent's unreserved set.
private let unreserved = CharacterSet(
  charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

private func base64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

private func percent(_ s: String) -> String {
  s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
}

// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
private let FILLED: [String] = {
  let given = Value.map(SdkRunner.credential(.string(canaryCredential), .string(canarySecret)))
  return OPTION_ENTRIES.map { $0.id }.filter { !optionWalk(given, SdkRunner.settingPath($0)).isNoval }
}()

// A record's canary: its place among them, and its id's letters and digits.
private func recordCanary(_ index: Int, _ id: String) -> String {
  let token = id.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
  return "CANARY-RECORD\\(index)-\\(token)-q7w3e1"
}

private let RECORDS: [(id: String, value: String)] = OPTION_ENTRIES
  .filter { $0.active && $0.secret && !FILLED.contains($0.id) }
  .enumerated()
  .map { (id: $0.element.id, value: recordCanary($0.offset, $0.element.id)) }

// Every form a canary can travel in.
private let forms: [String] = {
  var out: [String] = []
  for v in [canaryCredential, canarySecret, canaryHeader, canaryValue, canaryConfig] {
    out.append(v)
    out.append(base64(v))
    out.append(percent(v))
  }
  out.append(base64(canaryCredential + ":" + canarySecret))
  for record in RECORDS {
    out.append(record.value)
    out.append(base64(record.value))
    out.append(percent(record.value))
  }
  return out
}()

private func leaks(_ text: String) -> [String] {
  forms.filter { text.contains($0) }
}

// The marker a body of bytes carries.
private let canaryContent = "CANARY-CONTENT-b7n3v9x1c5"
private let canaryContentBytes: [UInt8] = Array(canaryContent.utf8)

// The marker a response of bytes carries, as a transport that read the body
// into text hands it on.
private let canaryResponse = "CANARY-RESPONSE-k2m8q4w6z0"

// A secret that the SDK is never told of, which only its field's name gives away.
private let canaryField = "CANARY-FIELD-h4g7j2k9l1"

// The forms bytes travel in once copied: text, a list of byte values
// however it is separated, hex, base64.
private func contentLeaks(_ text: String, _ marker: String = canaryContent) -> [String] {
  let bytes: [UInt8] = Array(marker.utf8)
  let flat = text.filter { !$0.isWhitespace }
  let runs = text.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
  let numbers = "," + runs.joined(separator: ",") + ","
  let values = bytes.map { String($0) }.joined(separator: ",")
  let hex = bytes.map { String(format: "%02x", $0) }.joined()
  var found: [String] = []
  if text.contains(marker) { found.append("text") }
  if numbers.contains("," + values + ",") { found.append("byte values") }
  if flat.lowercased().contains(hex) { found.append("hex") }
  if flat.contains(Data(bytes).base64EncodedString()) { found.append("base64") }
  return found
}

// Header maps keep the caller's spelling; the assertion should not care.
private func header(_ map: Value, _ name: String) -> Value {
  guard let m = map.asMap else { return .noval }
  for (k, v) in m.entries where k.caseInsensitiveCompare(name) == .orderedSame {
    return v
  }
  return .noval
}

private func response(_ status: Int, _ data: Value, _ headers: [(String, String)] = []) -> Value {
  let h = VMap()
  h.entries["content-type"] = .string("application/json")
  for (k, v) in headers { h.entries[k.lowercased()] = .string(v) }
  let m = VMap()
  m.entries["status"] = .int(Int64(status))
  m.entries["statusText"] = .string(status < 400 ? "OK" : "ERR")
  m.entries["json"] = .nat({ () -> Value in data } as NativeCall0)
  m.entries["body"] = .string(jsonify(data, indent: 0))
  m.entries["headers"] = .map(h)
  return .map(m)
}

// A response under the type it declares, as the default transport hands it
// on: decoded into text, and marked where that is not JSON. Bytes unless the
// caller says what it holds.
private func textResponse(_ status: Int, _ type: String, _ text: String = canaryResponse) -> Value {
  let data = try? readJson(text)
  let m = VMap()
  m.entries["status"] = .int(Int64(status))
  m.entries["statusText"] = .string(status < 400 ? "OK" : "ERR")
  m.entries["json"] = .nat({ () -> Value in data ?? .noval } as NativeCall0)
  m.entries["body"] = .string(text)
  m.entries["unreadable"] = .bool(nil == data)
  m.entries["headers"] = .map(vm(("content-type", .string(type))))
  return .map(m)
}

// The typed pipeline products read through their stored properties, so the
// raw spec and response are visible when clean is off - the sensitivity
// checks depend on it.
private func render(_ any: Any?, _ depth: Int = 0) -> String {
  guard let any = any, depth < 8 else { return "null" }
  if let v = any as? Value {
    if let n = v.asNative { return render(n, depth + 1) }
    return jsonify(v, indent: 0)
  }
  if let m = any as? VMap { return jsonify(.map(m), indent: 0) }
  if let s = any as? String { return s }
  if let sp = any as? Spec {
    let m = VMap()
    m.entries["method"] = .string(sp.method)
    m.entries["url"] = .string(sp.url)
    m.entries["path"] = .string(sp.path)
    m.entries["headers"] = .map(sp.headers)
    m.entries["query"] = .map(sp.query)
    m.entries["params"] = .map(sp.params)
    m.entries["body"] = sp.body
    return jsonify(.map(m), indent: 0)
  }
  if let rs = any as? Response {
    let m = VMap()
    m.entries["status"] = .int(Int64(rs.status))
    m.entries["headers"] = rs.headers
    m.entries["body"] = rs.body
    return jsonify(.map(m), indent: 0)
  }
  if let ent = any as? Entity { return jsonify(ent.data(), indent: 0) }
  if let ctx = any as? Context {
    let rec = ctx.record()
    return "{" + rec.entries.keys.sorted().map { k in
      "\\"" + k + "\\":" + render(rec.entries[k], depth + 1)
    }.joined(separator: ",") + "}"
  }
  if let e = any as? ${Name}Error { return jsonify(.map(e.record()), indent: 0) }
  var out = ""
  dump(any, to: &out, maxDepth: 8)
  return out
}

final class ${Name}CleanTest: XCTestCase {

  struct Sink {
    let name: String
    let text: String
  }

  // A reference the capturing closures share.
  final class SinkBox {
    var sinks: [Sink] = []
  }

  struct Candidate {
    let name: String
    let accessor: (${Name}SDK) -> ${Name}EntityBase
    let ops: [String]
    let params: [String: [String]]
  }

  struct Target {
    let candidate: Candidate
    let op: String
    let params: [String]
  }

  struct PointTarget {
    let target: Target
    let point: Value
  }

  // What the transport was handed, by run.
  final class SentBox {
    var bodies: [String: Value] = [:]
  }

  // Every value this SDK accepts as a raw body.
  static let carriers: [(String, () -> Value)] = [
    ("Data", { Value.nat(Data(canaryContentBytes)) }),
    ("bytes", { Value.nat(canaryContentBytes) }),
    ("string", { Value.string(canaryContent) }),
  ]

  static let variants: [(String, () -> VMap)] = [
    ("throw", { VMap() }),
    ("explain", { vm(("explain", .map(VMap()))) }),
    ("nothrow", { vm(("throw", .bool(false)), ("explain", .map(VMap()))) }),
  ]

  struct TransportError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
  }

  struct Scenario {
    let name: String
    let respond: (String, VMap) throws -> Value
  }

  // Every default print a value has, plus the SDK's own record of it.
  static func formsOf(_ name: String, _ val: Any?) -> [Sink] {
    var out: [Sink] = []
    func push(_ kind: String, _ fn: () -> String) {
      out.append(Sink(name: name + ":" + kind, text: fn()))
    }
    guard let val = val else { return out }
    push("describing") { String(describing: val) }
    push("reflecting") { String(reflecting: val) }
    push("dump") {
      var s = ""
      dump(val, to: &s, maxDepth: 8)
      return s
    }
    push("render") { render(val) }
    if let v = val as? Value { push("json") { jsonify(v, indent: 0) } }
    if let m = val as? VMap { push("json") { jsonify(.map(m), indent: 0) } }
    if let e = val as? ${Name}Error {
      push("message") { e.message }
      push("record") { jsonify(.map(e.record()), indent: 0) }
    }
    if let e = val as? Error { push("message") { errMessage(e) } }
    if let c = val as? Context { push("record") { jsonify(.map(c.record()), indent: 0) } }
    return out
  }

  // Captures the serialised context from inside the pipeline: what a hook
  // author would hand to a logger.
  final class CaptureFeature: BaseFeature {
    let box: SinkBox
    init(_ box: SinkBox) {
      self.box = box
      super.init()
      name = "capture"
      version = "0.0.1"
      active = true
    }
    override func preRequest(_ ctx: Context) { box.sinks += ${Name}CleanTest.formsOf("ctx@PreRequest", ctx) }
    override func preResponse(_ ctx: Context) { box.sinks += ${Name}CleanTest.formsOf("ctx@PreResponse", ctx) }

    // The SDK's own error as a hook reads it, which an observability feature
    // logs.
    override func preUnexpected(_ ctx: Context) {
      box.sinks += ${Name}CleanTest.formsOf("ctx@PreUnexpected", ctx)
      if let err = ctx.ctrl.err as? ${Name}Error {
        box.sinks += ${Name}CleanTest.formsOf("ctrl.err@PreUnexpected", err)
      }
    }
  }

  // A feature that fails the operation from inside the pipeline, quoting the
  // request it saw. A swift hook cannot throw, so it fails the response the
  // way a hook can, and the error never came from makeError.
  final class FailFeature: BaseFeature {
    override init() {
      super.init()
      name = "throwhook"
      version = "0.0.1"
      active = true
    }
    override func preResponse(_ ctx: Context) {
      ctx.response?.err = TransportError(message: "hook saw " + render(ctx.spec))
    }
  }

  // A stream that succeeds, yielding the result's items.
  final class StreamOkFeature: BaseFeature {
    override init() {
      super.init()
      name = "streamok"
      version = "0.0.1"
      active = true
    }
    override func preDone(_ ctx: Context) {
      guard let result = ctx.result else { return }
      let items: [Value] = result.resdata.asList?.items ?? (isNil(result.resdata) ? [] : [result.resdata])
      result.stream = { items }
    }
  }

  static let scenarios: [Scenario] = [
    Scenario(name: "ok", respond: { _, _ in
      response(200, .map(vm(("id", .string("i1")), ("name", .string("n1")))),
        [("x-session-token", "RESP-TOKEN-a1b2c3d4e5")])
    }),
    Scenario(name: "notfound", respond: { _, _ in
      response(404, .map(vm(("error", .string("no such record")))))
    }),
    Scenario(name: "server", respond: { _, _ in
      response(500, .map(vm(("error", .string("boom")))))
    }),
    Scenario(name: "transport", respond: { url, _ in
      throw TransportError(message: "socket hang up (URL was: \\"" + url + "\\")")
    }),
    // The SDK's own error, its code quoting a registered value.
    Scenario(name: "coded", respond: { _, _ in
      throw ${Name}Error("denied_" + canaryCredential, "coded failure", nil)
    }),
    Scenario(name: "notjson", respond: { _, _ in
      let m = VMap()
      m.entries["status"] = .int(200)
      m.entries["statusText"] = .string("OK")
      m.entries["json"] = .nat({ () -> Value in .noval } as NativeCall0)
      m.entries["body"] = .string("<html>")
      m.entries["headers"] = .map(VMap())
      return .map(m)
    }),
  ]

  // True when this SDK was generated with the named feature.
  static func hasFeature(_ name: String) -> Bool {
    gp(SdkConfig.makeConfig(), "feature").asMap?.entries[name] != nil
  }

  // Offline, as every generated suite is: test mode resolves a required
  // server variable to test-<name>, and with the test feature off the
  // scenario's own transport answers.
  static func offline(_ opts: VMap) -> VMap {
    let out = VMap()
    for (k, v) in opts.entries { out.entries[k] = v }
    if hasFeature("test") {
      let feature = VMap()
      for (k, v) in gp(opts, "feature").asMap?.entries ?? [:] { feature.entries[k] = v }
      let test = vm(("active", .bool(false)))
      for (k, v) in gp(feature, "test").asMap?.entries ?? [:] { test.entries[k] = v }
      feature.entries["test"] = .map(test)
      out.entries["feature"] = .map(feature)
    }
    out.entries["test"] = .map(vm(("active", .bool(true))))
    return out
  }

  // A set that only signs places no credential in the request: its signature
  // is written on the transport's own copy, which no diagnostic reads.
  static let signing: Bool = {
    let given = SdkRunner.credential(.string(canaryCredential), .string(canarySecret))
    let schemes = setSchemes(SdkRunner.setOf(given)?.asMap)
    return !schemes.isEmpty && schemes.allSatisfy { "hmac" == gp($0, "kind").asString }
  }()

  static func signs() -> Bool {
    signing
  }

  // Every diagnostic feature this SDK ships, each with a capturing sink.
  static func diagnostics(_ box: SinkBox) -> VMap {
    func capture(_ name: String) -> (VMap) -> Void {
      return { rec in box.sinks += formsOf(name, rec) }
    }

    let feature = VMap()
    if hasFeature("log") {
      let logger: (String, String, VMap) -> Void = { level, _, attrs in
        box.sinks += formsOf("log." + level, attrs)
      }
      feature.entries["log"] = .map(vm(("active", .bool(true)), ("logger", .nat(logger))))
    }
    if hasFeature("debug") {
      feature.entries["debug"] = .map(vm(("active", .bool(true)), ("trace", .bool(true)), ("sink", .nat(capture("debug")))))
    }
    if hasFeature("audit") {
      feature.entries["audit"] = .map(vm(("active", .bool(true)), ("sink", .nat(capture("audit")))))
    }
    if hasFeature("telemetry") {
      feature.entries["telemetry"] = .map(vm(("active", .bool(true)), ("exporter", .nat(capture("telemetry")))))
    }
${cost ? `    if hasFeature("cost") {
      let sink: (CostRecord) -> Void = { rec in box.sinks += formsOf("cost", rec) }
      feature.entries["cost"] = .map(vm(("active", .bool(true)), ("sink", .nat(sink))))
    }
` : ''}    if hasFeature("metrics") {
      feature.entries["metrics"] = .map(vm(("active", .bool(true))))
    }
    if hasFeature("clienttrack") {
      feature.entries["clienttrack"] = .map(vm(("active", .bool(true))))
    }
    return feature
  }

  static func makeSdk(
    _ scenario: Scenario, _ box: SinkBox, _ cleanopts: VMap? = nil, _ extra: [BaseFeature] = [],
    auth: VMap? = nil
  ) throws -> ${Name}SDK {
    let feature = diagnostics(box)

    let clean = VMap()
    clean.entries["values"] = .list(VALUES)
    if let extra = cleanopts {
      for (k, v) in extra.entries { clean.entries[k] = v }
    }

    let fetch: FetcherFunc = { _, url, fetchdef in try scenario.respond(url, fetchdef) }

    let opts = SdkRunner.credential(.string(canaryCredential), .string(canarySecret))
    for record in RECORDS {
      SdkRunner.place(opts, SdkRunner.settingPath(record.id), .string(record.value))
    }
    opts.entries["headers"] = .map(vm(("X-Custom-Token", .string(canaryHeader))))
    opts.entries["clean"] = .map(clean)
    opts.entries["feature"] = .map(feature)
    var extend: [Value] = [.nat(CaptureFeature(box))]
    for f in extra { extend.append(.nat(f)) }
    opts.entries["extend"] = .list(VList(extend))
    opts.entries["utility"] = .map(vm(("fetcher", .nat(fetch))))
    if let a = auth { opts.entries["auth"] = .map(a) }
    return try SdkRunner.extendedClient(${Name}CleanTest.offline(opts))
  }

  // Emitted from the model: every active entity with the operations it
  // declares, list and load first.
  static let candidates: [Candidate] = [
${candidateLines}
  ]

  static func invoke(
    _ ent: ${Name}EntityBase, _ op: String, _ params: [String], _ ctrl: VMap?,
    _ extra: VMap? = nil
  ) throws -> Value {
    let args = VMap()
    for p in params { args.entries[p] = .string("p1") }
    if let extra = extra {
      for (k, v) in extra.entries { args.entries[k] = v }
    }
    switch op {
    case "list": return try ent.list(args, ctrl)
    case "load": return try ent.load(args, ctrl)
    case "create": return try ent.create(args, ctrl)
    case "update": return try ent.update(args, ctrl)
    case "patch": return try ent.patch(args, ctrl)
    case "remove": return try ent.remove(args, ctrl)
    default: throw TransportError(message: "unknown operation: " + op)
    }
  }

  // The first operation that completes against a plain 200: with no
  // arguments, else with every path parameter its points declare filled in.
  // With data asked for, the first whose answer the SDK reads.
  static func usableOp(data: Bool = false) throws -> Target? {
    let fetch: FetcherFunc = { _, _, _ in response(200, .map(vm(("id", .string("i1"))))) }
    let opts = SdkRunner.credential(.string(canaryCredential))
    opts.entries["utility"] = .map(vm(("fetcher", .nat(fetch))))
    let plain = try ${Name}SDK(SdkRunner.atPath(${Name}CleanTest.offline(opts)))
    for candidate in candidates {
      for op in candidate.ops where !data || !rawAnswers.contains(candidate.name + "." + op) {
        let filled: [String] = candidate.params[op] ?? []
        for params in [[], filled] {
          if (try? invoke(candidate.accessor(plain), op, params, nil)) != nil {
            return Target(candidate: candidate, op: op, params: params)
          }
        }
      }
    }
    return nil
  }

  // The first operation with a point that is wanted, with all that a call on
  // that point needs filled in.
  static func pointOp(_ wanted: (Value, String) -> Bool) -> PointTarget? {
    let config = SdkConfig.makeConfig()
    for candidate in candidates {
      for op in candidate.ops.sorted() {
        let points = gpath(config, "entity", candidate.name, "op", op, "points").asList?.items ?? []
        for point in points where wanted(point, op) {
          return PointTarget(
            target: Target(candidate: candidate, op: op, params: pointMatch(point).entries.keys),
            point: point)
        }
      }
    }
    return nil
  }

  // A write that sends a raw body the model marks binary.
  static func binaryOp() -> PointTarget? {
    return pointOp { ["create", "patch", "update"].contains($1) && rawBinary(gp($0, "body")) }
  }

  // One whose answer hands out a link to a file.
  static func linkOp() -> PointTarget? {
    return pointOp { point, _ in gp(point, "links").asList != nil }
  }

  // The request data beside the path parameters: the action, and a body.
  static func pointData(_ target: PointTarget, _ body: Value = .noval) -> VMap {
    let data = VMap()
    let action = gpath(target.point, "select", "$action")
    if !isNil(action) { data.entries["$action"] = action }
    if !isNil(body) { data.entries["$body"] = body }
    return data
  }

  static func textOf(_ body: Value) -> String {
    if let text = body.asString { return text }
    if let data = body.asNative as? Data { return String(decoding: data, as: UTF8.self) }
    if let bytes = body.asNative as? [UInt8] { return String(decoding: bytes, as: UTF8.self) }
    return ""
  }

  // What stands where a body was: the kind, and the size and type when known.
  static func described(_ size: Int, _ media: String?) -> Value {
    let desc = VMap()
    desc.entries["binary$"] = .string("bytes")
    desc.entries["size"] = .int(Int64(size))
    if let media = media { desc.entries["type"] = .string(media) }
    return .map(desc)
  }

  static func drive(
    _ sdk: ${Name}SDK, _ target: Target, _ ctrl: VMap, _ box: SinkBox, _ extra: VMap? = nil
  ) -> Error? {
    // A caller may keep the record it passed rather than read ctrl["explain"].
    let held = ctrl.entries["explain"]?.asMap
    let entity = target.candidate.accessor(sdk)
    var out: Value = .noval
    var err: Error? = nil
    do {
      out = try invoke(entity, target.op, target.params, ctrl, extra)
    } catch {
      err = error
    }
    if let e = err { box.sinks += formsOf("error", e) }
    if !isNil(out) { box.sinks += formsOf("result", out) }
    // Raw, as a caller copying the match into another query reads it.
    box.sinks += formsOf("match", entity.matchv(nil))
    if let explain = ctrl.entries["explain"]?.asMap { box.sinks += formsOf("explain", explain) }
    if let h = held, h !== ctrl.entries["explain"]?.asMap { box.sinks += formsOf("explain:held", h) }
    return err
  }

  // A capability URL: another origin's presigned address, with a marker in
  // its path and in a query value.
  static let capHost = "files.example.net"
  static let capPath = "CANARY-CAPPATH-r6t1y8u3i5"
  static let capSig = "CANARY-CAPSIG-o2p7a4s9d3"
  // What a signed URL states beside its signature, which no mask may hide.
  static let plain = ["host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin"]
  static let capability = "https://" + capHost + "/" + capPath + "/object.bin?sig=" + capSig
    + plain.enumerated().map { "&x\\($0.offset)=" + percent($0.element) }.joined()

  static func capabilityLeaks(_ text: String) -> [String] {
    var found: [String] = []
    for v in [capPath, capSig] {
      for f in [v, base64(v), percent(v)] where text.contains(f) {
        found.append(f)
      }
    }
    return found
  }

  // The texts a client masks that are ones the capability URL holds.
  static func kept(_ sdk: ${Name}SDK) -> [String] {
    return sdk.getRootCtx().cleancfg!.values.filter { text in
      (plain + [capability]).contains { $0.contains(text) }
    }
  }

  // A slot's read or write, as the config declares its point.
  struct CapSlot {
    let entity: String
    let slot: String
    let way: String
    let match: VMap
    let media: String?
  }

  // The URLs the transport was asked for, in order.
  final class HopBox {
    var urls: [String] = []
  }

  // What each call makes of the plain words.
  final class SeenBox {
    var texts: [String] = []
  }

  // Asks each call, once it has its answer, whether it hides the plain words.
  final class PlainFeature: BaseFeature {
    let seen: SeenBox
    init(_ seen: SeenBox) {
      self.seen = seen
      super.init()
      name = "plain"
      version = "0.0.1"
      active = true
    }
    override func preResponse(_ ctx: Context) {
      let words = Value.string(${Name}CleanTest.plain.joined(separator: " "))
      seen.texts.append(ctx.utility!.clean(ctx, words).asString ?? "")
    }
  }

  // What a call on a point needs: a value for each path parameter and each
  // field its selector requires.
  static func pointMatch(_ point: Value) -> VMap {
    let match = VMap()
    for arg in gpath(point, "args", "params").asList?.items ?? [] {
      if let pname = gp(arg, "name").asString { match.entries[pname] = .string("p1") }
    }
    for field in gpath(point, "select", "exist").asList?.items ?? [] {
      if let fname = field.asString { match.entries[fname] = .string("p1") }
    }
    return match
  }

  static func rawBinary(_ part: Value) -> Bool {
    return gp(part, "kind").asString == "raw" && gp(part, "binary").asBool == true
  }

  // Every transfer this SDK can make, by its slots as the generator makes
  // them: a raw binary load is a read slot, by its action or ''; a raw binary
  // write is one by its action, and an unnamed one only beside an unnamed
  // read. Any other raw binary write is an operation's own body, or an upload
  // session's append. The handle is reached through CodecEntities.
  static func binarySlots() throws -> [CapSlot] {
    let entities = gp(SdkConfig.makeConfig(), "entity").asMap?.entries ?? [:]
    let plainopts = SdkRunner.credential(.string(canaryCredential))
    let plain = try ${Name}SDK(SdkRunner.atPath(${Name}CleanTest.offline(plainopts)))
    var out: [CapSlot] = []
    for name in entities.keys.sorted() {
      guard let make = CodecEntities.entities[name] else { continue }
      let made = make(plain)
      var unnamedRead = false
      for load in gpath(entities[name] ?? .noval, "op", "load", "points").asList?.items ?? [] {
        if rawBinary(gp(load, "response")) && gpath(load, "select", "$action").asString == nil {
          unnamedRead = true
        }
      }
      for op in ["load", "update", "patch", "create"] {
        for point in gpath(entities[name] ?? .noval, "op", op, "points").asList?.items ?? [] {
          let part = gp(point, "load" == op ? "response" : "body")
          guard rawBinary(part) else {
            continue
          }
          let action = gpath(point, "select", "$action").asString ?? ""
          if "load" != op && action.isEmpty && !unnamedRead { continue }
          // The handle sends by a slot's first writer.
          if "load" != op && out.contains(where: { $0.entity == name && $0.slot == action && "write" == $0.way }) {
            continue
          }
          if CodecEntities.handle(made, action.isEmpty ? nil : action) == nil { continue }
          let match = pointMatch(point)
          out.append(CapSlot(entity: name, slot: action,
            way: "load" == op ? "read" : "write", match: match, media: gp(part, "media").asString))
        }
      }
    }
    return out
  }

  // What the other origin answers once the redirect is followed, carrying its
  // own URL as the platform's would: a read's body as the transport streams a
  // raw point's, a write's as JSON.
  static func farAnswer(_ far: String, _ url: String, _ slot: CapSlot) -> Value {
    if "transport" == far {
      return .map(vm(("err", .nat(TransportError(message: "connection reset (URL was: \\"" + url + "\\")")))))
    }
    let ok = "ok" == far
    let type = ok && "read" == slot.way ? (slot.media ?? "application/octet-stream") : "application/json"
    // The denied body is written unescaped, so the URL in it is exactly the URL.
    let text = ok ? ("read" == slot.way ? canaryContent : "{\\"id\\":\\"p1\\"}") :
      "{\\"error\\":\\"signature expired\\",\\"url\\":\\"" + url + "\\"}"
    let m = VMap()
    m.entries["status"] = .int(ok ? 200 : 403)
    m.entries["statusText"] = .string(ok ? "OK" : "Forbidden")
    m.entries["headers"] = .map(vm(("content-type", .string(type)), ("content-location", .string(url))))
    m.entries["url"] = .string(url)
    if "read" == slot.way {
      var pending: Data? = Data(text.utf8)
      let reader: () throws -> Data? = {
        let chunk = pending
        pending = nil
        return chunk
      }
      m.entries["stream"] = .nat(reader)
    } else {
      let data: Value = ok ? .map(vm(("id", .string("p1")))) :
        .map(vm(("error", .string("signature expired")), ("url", .string(url))))
      m.entries["json"] = .nat({ () -> Value in data } as NativeCall0)
      m.entries["body"] = .string(text)
    }
    return .map(m)
  }

  // The transport beneath the hop rule: the API redirects every transfer to
  // the capability URL, and that origin answers as far does.
  static func capFetch(_ far: String, _ slot: CapSlot, _ hops: HopBox) -> SystemFetch {
    return { url, def in
      hops.urls.append(url)
      if !url.hasPrefix("https://" + capHost + "/") {
        let get = (gp(def, "method").asString ?? "GET").uppercased() == "GET"
        let m = VMap()
        m.entries["status"] = .int(get ? 302 : 307)
        m.entries["statusText"] = .string("Redirect")
        m.entries["headers"] = .map(vm(("location", .string(capability))))
        m.entries["body"] = .string("")
        m.entries["json"] = .nat({ () -> Value in .noval } as NativeCall0)
        return .map(m)
      }
      return farAnswer(far, url, slot)
    }
  }

  // A live client, as a transfer's redirect is followed only live; the other
  // origin is one a write may follow to when listed.
  static func capabilitySdk(
    _ fetch: @escaping SystemFetch, _ box: SinkBox, _ listed: Bool, _ cleanopts: VMap? = nil,
    _ seen: SeenBox = SeenBox()
  ) throws -> ${Name}SDK {
    let feature = diagnostics(box)
    let hosts: [Value] = listed ? [.string(capHost)] : []
    feature.entries["binary"] = .map(vm(("active", .bool(false)), ("hosts", .list(VList(hosts)))))
    if signs() {
      feature.entries["hmac"] = .map(vm(("active", .bool(true))))
    }
    let clean = VMap()
    clean.entries["values"] = .list(VALUES)
    for (k, v) in cleanopts?.entries ?? [:] { clean.entries[k] = v }
    let opts = SdkRunner.credential(.string(canaryCredential), .string(canarySecret))
    opts.entries["base"] = .string("https://api.example.test")
    opts.entries["clean"] = .map(clean)
    opts.entries["feature"] = .map(feature)
    opts.entries["extend"] = .list(VList([.nat(CaptureFeature(box)), .nat(PlainFeature(seen))]))
    opts.entries["system"] = .map(vm(("fetch", .nat(fetch))))
    return try SdkRunner.extendedClient(opts)
  }

  static func capTransfer(_ sdk: ${Name}SDK, _ slot: CapSlot, _ ctrl: VMap, _ box: SinkBox) -> Error? {
    let held = ctrl.entries["explain"]?.asMap
    guard let make = CodecEntities.entities[slot.entity] else {
      return TransportError(message: "no accessor for " + slot.entity)
    }
    let entity = make(sdk)
    _ = entity.data(.map(VMap(slot.match.entries)))
    _ = entity.matchv(.map(VMap(slot.match.entries)))
    guard let handle = CodecEntities.handle(entity, slot.slot.isEmpty ? nil : slot.slot) else {
      return TransportError(message: "no binary handle on " + slot.entity)
    }
    var out: Any? = nil
    var err: Error? = nil
    do {
      if "read" == slot.way {
        out = try handle.bytes(nil, ctrl)
      } else {
        out = try handle.put(Data(canaryContentBytes), nil, ctrl)
      }
    } catch {
      err = error
    }
    if let e = err { box.sinks += formsOf("error", e) }
    if let o = out { box.sinks += formsOf("result", o) }
    box.sinks += formsOf("match", entity.matchv(nil))
    if let explain = ctrl.entries["explain"]?.asMap { box.sinks += formsOf("explain", explain) }
    if let h = held, h !== ctrl.entries["explain"]?.asMap { box.sinks += formsOf("explain:held", h) }
    box.sinks += formsOf("sdk", sdk)
    return err
  }

  func testNoCredentialLeavesTheSdkInAnyForm() throws {
    guard let target = try ${Name}CleanTest.usableOp() else {
      throw XCTSkip("no operation of this SDK completes against a plain 200; nothing to sweep")
    }

    let box = SinkBox()
    var errors: [String: Error] = [:]
    var explains: [String: VMap] = [:]

    for scenario in ${Name}CleanTest.scenarios {
      for (vname, makeCtrl) in ${Name}CleanTest.variants {
        let sdk = try ${Name}CleanTest.makeSdk(scenario, box)
        let ctrl = makeCtrl()
        let err = ${Name}CleanTest.drive(sdk, target, ctrl, box)
        let key = scenario.name + "/" + vname
        if let e = err { errors[key] = e }
        if let ex = ctrl.entries["explain"]?.asMap { explains[key] = ex }
        box.sinks += ${Name}CleanTest.formsOf("sdk", sdk)
      }
    }

    // A name given at run time replaces the declared one: the match leaves
    // out whichever name prepareAuth placed. A set of several schemes takes
    // no name.
    if setSchemes(SdkRunner.setOf()?.asMap).count < 2 {
      _ = try ${Name}CleanTest.drive(
        ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[0], box, auth: vm(("name", .string("zzcred")))),
        target, VMap(), box)
    }

    // A credential mistyped as a map is refused by validation, whose message
    // quotes the value it refused; with and without a clean block.
    let cleanblocks: [VMap] = KEYS.isEmpty ? [] : [vm(("clean", .map(vm(("values", .list([.string(canaryValue)])))))), VMap()]
    for cleanblock in cleanblocks {
      let mistyped = SdkRunner.credential(.map(vm(("value", .string(canaryCredential)))))
      for (k, v) in cleanblock.entries { mistyped.entries[k] = v }
      var rejected: Error? = nil
      do {
        _ = try ${Name}SDK(SdkRunner.atPath(${Name}CleanTest.offline(mistyped)))
      } catch {
        rejected = error
      }
      XCTAssertNotNil(rejected, "a credential mistyped as a map should be refused")
      if let e = rejected { box.sinks += ${Name}CleanTest.formsOf("rejected", e) }
    }

    // An error a feature hook raises, quoting the request, skips makeError.
    // A swift hook cannot throw, so no variant fails from PreUnexpected.
    let hooked = try ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[0], box, nil, [FailFeature()])
    let hookerr = ${Name}CleanTest.drive(hooked, target, vm(("explain", .map(VMap()))), box)
    XCTAssertNotNil(hookerr, "the failing hook should fail the operation")

    // The explain record a stream call carries is cleaned however the stream
    // is fed. A swift stream cannot raise, so there is no failing variant,
    // and the record is complete once stream() returns.
    let streams: [(String, [BaseFeature])] = [("stream-ok", [StreamOkFeature()]), ("stream-plain", [])]
    for (label, extra) in streams {
      let explain = VMap()
      let streamed = try ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[0], box, nil, extra)
      let reqmatch = VMap()
      for p in target.params { reqmatch.entries[p] = .string("p1") }
      XCTAssertNoThrow(try target.candidate.accessor(streamed).stream(
        target.op, vm(("reqmatch", .map(reqmatch))),
        vm(("ctrl", .map(vm(("explain", .map(explain))))))), label + ": the stream should not fail")
      XCTAssertFalse(explain.entries.isEmpty, label + ": the explain record was not filled")
      box.sinks += ${Name}CleanTest.formsOf(label + ":explain", explain)
    }

    // The generated config's own clean block is read beside the caller's,
    // and is not changed by it. In test mode, where a required option is not
    // asked for.
    let config = vm(("options", .map(SdkRunner.atPath(vm(("clean", .map(vm(
      ("keys", .list([.string("zzsens")])), ("values", .list([.string(canaryConfig)]))))))))))
    let cfgctx = Context(["config": config,
      "options": SdkRunner.atPath(vm(("clean", .map(vm(("values", .list([.string(canaryValue)]))))),
        ("test", .map(vm(("active", .bool(true)))))))], nil)
    cfgctx.options = try makeOptionsUtil(cfgctx)
    let seeded = cleanUtil(cfgctx, .string("config " + canaryConfig + " caller " + canaryValue)).asString ?? ""
    box.sinks.append(Sink(name: "config-clean", text: seeded))
    XCTAssertEqual(seeded, "config " + mask + " caller " + mask)
    let bykey = cleanUtil(cfgctx, .map(vm(("my_zzsens", .string("x")), ("other", .string("y"))))).asMap
    XCTAssertEqual(bykey?.entries["my_zzsens"], Value.string(mask))
    XCTAssertEqual(bykey?.entries["other"], Value.string("y"))
    let cfgheld = SdkRunner.atHome(gp(config, "options").asMap)
    XCTAssertEqual(gpath(cfgheld, "clean", "values"), .list([.string(canaryConfig)]))
    XCTAssertEqual(gpath(cfgheld, "clean", "keys"), .list([.string("zzsens")]))

    // A coded SDK error inside a structure is cleaned like any other field.
    let nested = cleanUtil(cfgctx, .map(vm(
      ("err", .nat(${Name}Error("denied_" + canaryValue, "coded failure", nil))))))
    box.sinks += ${Name}CleanTest.formsOf("coded-nested", nested)

    // With no clean option at all, the schema defaults still apply.
    let fetch404: FetcherFunc = { _, url, fetchdef in
      try ${Name}CleanTest.scenarios[1].respond(url, fetchdef)
    }
    let bareopts = SdkRunner.credential(.string(canaryCredential), .string(canarySecret))
    bareopts.entries["headers"] = .map(vm(("X-Custom-Token", .string(canaryHeader))))
    bareopts.entries["utility"] = .map(vm(("fetcher", .nat(fetch404))))
    let bareerr = try ${Name}CleanTest.drive(${Name}SDK(SdkRunner.atPath(${Name}CleanTest.offline(bareopts))),
      target, vm(("explain", .map(VMap()))), box)
    XCTAssertNotNil(bareerr, "the 404 should fail")

    // A feature's name is not a field name: only the sensitive names inside
    // its settings register. The test feature's seeded records, keyed by
    // entity name and id, are not read at all, and nor are rbac's rules,
    // keyed by entity and operation names.
    let record = vm(("zztoken", .map(vm(("ZZTOKEN01", .map(vm(("note", .string("PLAINRECORD-t5r3e1w9")))))))))
    let featopts = SdkRunner.credential(.string(canaryCredential))
    featopts.entries["feature"] = .map(vm(
      ("zzsecrets", .map(vm(("active", .bool(false)), ("kind", .string("PLAINSETTING-q8w2e4r6"))))),
      ("zzfeat", .map(vm(("active", .bool(false)), ("apitoken", .string("FEATTOKEN-z9y8x7w6"))))),
      ("rbac", .map(vm(("active", .bool(false)),
        ("rules", .map(vm(("zztoken.load", .string("PLAINRULE-k7j5h3g1")))))))),
      ("test", .map(vm(("active", .bool(false)), ("entity", .map(record)))))))
    let fctx = Context(["options": SdkRunner.atPath(featopts)], nil)
    fctx.options = try makeOptionsUtil(fctx)
    let fplain = cleanUtil(fctx, .string("kind PLAINSETTING-q8w2e4r6")).asString
    let ftoken = cleanUtil(fctx, .string("token FEATTOKEN-z9y8x7w6")).asString
    let frecord = cleanUtil(fctx, .string("record PLAINRECORD-t5r3e1w9")).asString
    let frule = cleanUtil(fctx, .string("rule PLAINRULE-k7j5h3g1")).asString

    // direct() returns its error rather than throwing it. Only the SDK's own
    // error can be cleaned in place, so the coded transport is the one used.
    let raw = try ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[4], box).direct(vm(("path", .string("raw"))))
    XCTAssertEqual(gp(raw, "ok"), .bool(false))
    let rawerr = gp(raw, "err").asNative as? ${Name}Error
    box.sinks += ${Name}CleanTest.formsOf("direct", rawerr)

    // The clean registry holds every credential in plain form, and is no option.
    let heldopts = SdkRunner.credential(.string(canaryCredential))
    let held = try SdkRunner.atHome(${Name}SDK(SdkRunner.atPath(${Name}CleanTest.offline(heldopts))).options())
    var helddump = ""
    dump(held, to: &helddump, maxDepth: 16)
    if let key = KEYS.first {
      XCTAssertEqual(optionWalk(.map(held), key), .string(canaryCredential))
    }
    let heldrest = helddump.range(of: canaryCredential).map { helddump.replacingCharacters(in: $0, with: "") } ?? helddump
    XCTAssertEqual(leaks(heldrest), [], "options() carries a credential beyond the option the caller set: " + helddump)

    let leaked = box.sinks
      .map { (name: $0.name, found: leaks($0.text)) }
      .filter { !$0.found.isEmpty }

    print("clean: swept \\(box.sinks.count) surface(s), \\(leaked.count) leak(s)")
    print("clean: \\(RECORDS.count) other credential record(s) carried a canary"
      + (RECORDS.isEmpty ? "" : ": " + RECORDS.map { SdkRunner.pathOf($0.id) }.joined(separator: ", ")))

    XCTAssertEqual(leaked.count, 0, "credential leaked through: " +
      leaked.map { $0.name + " [" + $0.found.joined(separator: ", ") + "]" }.joined(separator: "; "))

    // The positive half: the slot the credential travelled in is masked,
    // and an unregistered token in a response header is masked by name.
    guard let notfound = errors["notfound/throw"] as? ${Name}Error else {
      XCTFail("the 404 scenario must throw")
      return
    }
    XCTAssertEqual(notfound.status, 404)
    let spec = notfound.specVal
    if !authSuppressed && !${Name}CleanTest.signs() {
      if "query" == authWhere {
        XCTAssertEqual(header(gp(spec, "query"), authName), .string(mask))
      } else if "cookie" == authWhere {
        let cookie = header(gp(spec, "headers"), "cookie").asString ?? ""
        XCTAssertTrue(cookie.contains(mask), "cookie: " + cookie)
      } else {
        let cred = header(gp(spec, "headers"), authName).asString ?? ""
        XCTAssertTrue(cred.hasSuffix(mask), authName + ": " + cred)
      }
    }
    XCTAssertEqual(header(gp(spec, "headers"), "x-custom-token"), .string(mask))

    XCTAssertEqual((errors["coded/throw"] as? ${Name}Error)?.code, "denied_" + mask)

    XCTAssertEqual(fplain, "kind PLAINSETTING-q8w2e4r6")
    XCTAssertEqual(ftoken, "token " + mask)
    XCTAssertEqual(frecord, "record PLAINRECORD-t5r3e1w9")
    XCTAssertEqual(frule, "rule PLAINRULE-k7j5h3g1")
    XCTAssertEqual(rawerr?.code, "denied_" + mask)

    let explained = explains["ok/explain"] ?? VMap()
    let result = gp(explained, "result")
    XCTAssertFalse(isNil(result), "the explain record should carry the result")
    XCTAssertEqual(header(gp(result, "headers"), "x-session-token"), .string(mask))
  }

  func testTheSweepCanSeeALeakCleanSwitchedOffShowsTheCredential() throws {
    guard let target = try ${Name}CleanTest.usableOp() else {
      throw XCTSkip("no operation of this SDK completes against a plain 200; nothing to sweep")
    }

    let box = SinkBox()
    let sdk = try ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[1], box, vm(("active", .bool(false))))
    let err = ${Name}CleanTest.drive(sdk, target, VMap(), box)
    XCTAssertNotNil(err, "the 404 scenario must throw")

    // Explaining a failure must not cost it its error.
    let explained = try ${Name}CleanTest.drive(
      ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[1], SinkBox(), vm(("active", .bool(false)))),
      target, vm(("explain", .map(VMap()))), SinkBox())
    XCTAssertEqual(explained.map { errMessage($0) }, err.map { errMessage($0) },
      "with clean off, explain lost the error")

    let leaked = box.sinks.filter { !leaks($0.text).isEmpty }
    XCTAssertTrue(!leaked.isEmpty, "with clean off, nothing showed the canary: the sweep is blind")

    if !authSuppressed, !${Name}CleanTest.signs(), let e = err as? ${Name}Error {
      let text = render(e.specVal)
      // Of two schemes that share a name, only the later one's value goes out.
      let given = [canaryCredential, canarySecret, base64(canaryCredential + ":" + canarySecret)]
        + RECORDS.map { $0.value }
      XCTAssertTrue(given.contains { text.contains($0) },
        "the raw spec should carry the credential when clean is off")
    }
  }

  func testARegisteredValueUsedAsAPropertyNameIsMaskedCollisionsKept() {
    let cfg = cleanConfigOf(Context([:], nil))
    let ctx = Context(["cleancfg": cfg], nil)
    cleanAddUtil(ctx, .string("ZZVAL-abc123"))
    cleanAddUtil(ctx, .string("ZZVAL-xyz789"))
    let src = vm(("ZZVAL-abc123", .int(1)), ("ZZVAL-xyz789", .int(2)), ("plain", .int(3)))
    guard let out = cleanUtil(ctx, .map(src)).asMap else {
      XCTFail("clean of a map should be a map")
      return
    }
    XCTAssertEqual(out.entries[mask], Value.int(1))
    XCTAssertEqual(out.entries[mask + "#1"], Value.int(2))
    XCTAssertEqual(out.entries["plain"], Value.int(3))
    XCTAssertNil(out.entries["ZZVAL-abc123"])
  }

  func testCleanAddSensitiveRegistersEveryScalarUnderASensitiveName() {
    let cfg = cleanConfigOf(Context([:], nil))
    let ctx = Context(["cleancfg": cfg], nil)
    cleanAddSensitiveUtil(ctx, .map(vm(
      ("apikey", .map(vm(("value", .string("NESTED-SECRET-1"))))),
      ("headers", .map(vm(("X-Api-Token", .list(VList([.string("LISTED-SECRET-2")])))))),
      ("secret", .int(123456789)),
      ("name", .string("not-a-secret")))))
    XCTAssertTrue(cfg.values.contains("NESTED-SECRET-1"))
    XCTAssertTrue(cfg.values.contains("LISTED-SECRET-2"))
    XCTAssertTrue(cfg.values.contains("123456789"))
    XCTAssertFalse(cfg.values.contains("not-a-secret"))
  }

  func testACleanSettingRegistersNothingWhereTheModelPlacesIt() throws {
    let ctx = Context(["config": vm(("options", .map(VMap()))),
      "options": SdkRunner.atPath(vm(("clean", .map(vm(("keys", .list([.string("key"), .string("pass")])))))))], nil)
    ctx.options = try makeOptionsUtil(ctx)

    XCTAssertEqual(cleanUtil(ctx, .string("a key pass b")), .string("a key pass b"))
    XCTAssertEqual(gp(cleanUtil(ctx, .map(vm(("pass", .string("v"))))), "pass"), .string(mask))
  }

  func testNoBodyOfBytesLeavesTheSdkInAnyForm() throws {
    guard let upload = ${Name}CleanTest.binaryOp() else {
      throw skippedBody()
    }

    let box = SinkBox()
    let sent = SentBox()
    var errors: [String: Error] = [:]
    var explains: [String: VMap] = [:]

    for (carrier, make) in ${Name}CleanTest.carriers {
      for scenario in ${Name}CleanTest.scenarios.prefix(4) {
        for (vname, makeCtrl) in ${Name}CleanTest.variants {
          let key = carrier + "/" + scenario.name + "/" + vname
          // The transport is where the bytes are meant to arrive, whole.
          let seen = Scenario(name: scenario.name, respond: { url, fetchdef in
            sent.bodies[key] = gp(fetchdef, "body")
            return try scenario.respond(url, fetchdef)
          })
          let sdk = try ${Name}CleanTest.makeSdk(seen, box)
          let ctrl = makeCtrl()
          let err = ${Name}CleanTest.drive(
            sdk, upload.target, ctrl, box, ${Name}CleanTest.pointData(upload, make()))
          if let e = err { errors[key] = e }
          if let ex = ctrl.entries["explain"]?.asMap { explains[key] = ex }
          box.sinks += ${Name}CleanTest.formsOf("sdk", sdk)
        }
      }
    }

    let leaked = box.sinks
      .map { (name: $0.name, found: contentLeaks($0.text)) }
      .filter { !$0.found.isEmpty }

    print("clean: content swept \\(box.sinks.count) surface(s), \\(leaked.count) leak(s)")

    XCTAssertEqual(leaked.count, 0, "a body of bytes leaked through: " +
      leaked.map { $0.name + " [" + $0.found.joined(separator: ", ") + "]" }.joined(separator: "; "))

    // The request itself is untouched: what the transport was handed is the body.
    for (carrier, _) in ${Name}CleanTest.carriers {
      let handed = sent.bodies[carrier + "/notfound/throw"] ?? Value.noval
      XCTAssertEqual(${Name}CleanTest.textOf(handed), canaryContent,
        carrier + ": the transport was handed something else")
    }

    // The positive half: where the body was, what describes it now is.
    let desc = ${Name}CleanTest.described(
      canaryContentBytes.count, gpath(upload.point, "body", "media").asString)
    for (carrier, _) in ${Name}CleanTest.carriers {
      guard let failed = errors[carrier + "/notfound/throw"] as? ${Name}Error else {
        XCTFail(carrier + ": the 404 scenario must throw")
        continue
      }
      XCTAssertEqual(gp(failed.specVal, "body"), desc, carrier + ": the thrown spec")
      let explained = explains[carrier + "/ok/explain"] ?? VMap()
      XCTAssertEqual(gpath(explained, "spec", "body"), desc, carrier + ": the explain record")
      // The explained fetch keeps the size of what was sent, never the body.
      let fetched = explained.entries["fetchdef"]?.asMap
      XCTAssertNil(fetched?.entries["body"], carrier + ": the explained fetch definition keeps the body")
      XCTAssertEqual(fetched?.entries["bodySize"], .int(Int64(canaryContentBytes.count)),
        carrier + ": the explained fetch definition")
    }
  }

  // JSON prints a native as "<function>", whatever it holds, so only a
  // string body is sure to show.
  func testTheSweepCanSeeABodyCleanSwitchedOffShowsTheBytes() throws {
    guard let upload = ${Name}CleanTest.binaryOp() else {
      throw skippedBody()
    }

    let box = SinkBox()
    let sdk = try ${Name}CleanTest.makeSdk(${Name}CleanTest.scenarios[1], box, vm(("active", .bool(false))))
    let err = ${Name}CleanTest.drive(
      sdk, upload.target, vm(("explain", .map(VMap()))), box,
      ${Name}CleanTest.pointData(upload, .string(canaryContent)))
    XCTAssertNotNil(err, "the 404 scenario must throw")

    let leaked = box.sinks.filter { !contentLeaks($0.text).isEmpty }
    XCTAssertTrue(!leaked.isEmpty, "with clean off, nothing showed the bytes: the sweep is blind")

    if let e = err as? ${Name}Error {
      XCTAssertTrue(render(e.specVal).contains(canaryContent),
        "the raw spec should carry the body when clean is off")
    }
  }

  func testBytesAreDescribedWhereverTheySit() {
    let cfg = cleanConfigOf(Context([:], nil))
    let ctx = Context(["cleancfg": cfg], nil)
    let bytes = ${Name}CleanTest.described(canaryContentBytes.count, nil)

    let live = Value.nat(Data(canaryContentBytes))
    let held = VMap()
    held.entries["deep"] = live
    let src = VMap()
    src.entries["held"] = .list(VList([.map(held)]))
    src.entries["array"] = .nat(canaryContentBytes)
    src.entries["x-upload-token"] = .nat(Data(canaryContentBytes))
    src.entries["note"] = .string(canaryContent)
    let cleaned = cleanUtil(ctx, .map(src))
    XCTAssertEqual(gpath(cleaned, "held", "0", "deep"), bytes)
    XCTAssertEqual(gp(cleaned, "array"), bytes)
    XCTAssertEqual(gp(cleaned, "x-upload-token"), .string(mask))
    XCTAssertEqual(gp(cleaned, "note"), .string(canaryContent))
    XCTAssertEqual(held.entries["deep"], live)
    XCTAssertEqual(cleanUtil(ctx, .nat(canaryContentBytes)), bytes)
    XCTAssertEqual(cleanUtil(ctx, .string(canaryContent)), .string(canaryContent))

    let offcfg = makeCleanConfig(.map(vm(("active", .bool(false)))))
    let offctx = Context(["cleancfg": offcfg], nil)
    XCTAssertEqual(cleanUtil(offctx, live), live)

    // By the model: only at a point marked binary is a string body bytes.
    func cleanedAt(_ declared: VMap, _ body: Value) -> Value {
      let pctx = Context([
        "cleancfg": cfg,
        "point": vm(("body", .map(declared))),
        "spec": Spec(vm(("body", body))),
        "reqdata": vm(("$body", body)),
      ], nil)
      let seen = VMap()
      seen.entries["spec"] = pctx.spec == nil ? .noval : .nat(pctx.spec!)
      seen.entries["reqdata"] = .map(pctx.reqdata)
      seen.entries["copy"] = .string(canaryContent)
      seen.entries["x-copy-token"] = .string(canaryContent)
      seen.entries["other"] = .string("unrelated")
      return cleanUtil(pctx, .map(seen))
    }

    let binary = vm(("kind", .string("raw")), ("media", .string("audio/wav")), ("binary", .bool(true)))
    let typed = ${Name}CleanTest.described(canaryContentBytes.count, "audio/wav")

    let text = cleanedAt(binary, .string(canaryContent))
    XCTAssertEqual(gpath(text, "spec", "body"), typed)
    XCTAssertEqual(gpath(text, "reqdata", "$body"), typed)
    XCTAssertEqual(gp(text, "copy"), typed)
    XCTAssertEqual(gp(text, "x-copy-token"), .string(mask))
    XCTAssertEqual(gp(text, "other"), .string("unrelated"))

    let native = cleanedAt(binary, live)
    XCTAssertEqual(gpath(native, "spec", "body"), typed)
    XCTAssertEqual(gpath(native, "reqdata", "$body"), typed)
    XCTAssertEqual(gp(native, "copy"), .string(canaryContent))

    let plain = cleanedAt(vm(("kind", .string("raw")), ("media", .string("text/vtt"))), .string(canaryContent))
    XCTAssertEqual(gpath(plain, "spec", "body"), .string(canaryContent))
    XCTAssertEqual(gpath(plain, "reqdata", "$body"), .string(canaryContent))

    let record = Value.map(vm(("name", .string("n1"))))
    let json = cleanedAt(vm(("kind", .string("json")), ("media", .string("application/json"))), record)
    XCTAssertEqual(gpath(json, "spec", "body", "name"), .string("n1"))
  }

  func testNoResponseOfBytesLeavesTheSdkInAnyForm() throws {
    guard let target = try ${Name}CleanTest.usableOp(data: true) else {
      throw XCTSkip(noAnswer)
    }

    let box = SinkBox()
    var errors: [String: Error] = [:]

    for status in [200, 404, 500] {
      for (vname, makeCtrl) in ${Name}CleanTest.variants {
        let scenario = Scenario(name: "bytes", respond: { _, _ in textResponse(status, "audio/wav") })
        let sdk = try ${Name}CleanTest.makeSdk(scenario, box)
        let err = ${Name}CleanTest.drive(sdk, target, makeCtrl(), box)
        if let e = err { errors[String(status) + "/" + vname] = e }
        box.sinks += ${Name}CleanTest.formsOf("sdk", sdk)
      }
    }

    let leaked = box.sinks
      .map { (name: $0.name, found: contentLeaks($0.text, canaryResponse)) }
      .filter { !$0.found.isEmpty }

    print("clean: response swept \\(box.sinks.count) surface(s), \\(leaked.count) leak(s)")

    XCTAssertEqual(leaked.count, 0, "a response of bytes leaked through: " +
      leaked.map { $0.name + " [" + $0.found.joined(separator: ", ") + "]" }.joined(separator: "; "))

    // The failure still names what it could not read.
    guard let failed = errors["200/throw"] as? ${Name}Error else {
      XCTFail("a response of bytes must fail the operation")
      return
    }
    XCTAssertEqual(failed.code, "response_content_type")
    XCTAssertTrue(failed.message.contains("audio/wav"), "the error does not name the type: " + failed.message)
  }

  func testTheSweepCanSeeAResponseCleanSwitchedOffShowsTheBytes() throws {
    guard let target = try ${Name}CleanTest.usableOp(data: true) else {
      throw XCTSkip(noAnswer)
    }

    let box = SinkBox()
    let scenario = Scenario(name: "bytes", respond: { _, _ in textResponse(200, "audio/wav") })
    let sdk = try ${Name}CleanTest.makeSdk(scenario, box, vm(("active", .bool(false))))
    let err = ${Name}CleanTest.drive(sdk, target, VMap(), box)
    XCTAssertNotNil(err, "a response of bytes must fail the operation")
    let leaked = box.sinks.filter { !contentLeaks($0.text, canaryResponse).isEmpty }
    XCTAssertTrue(!leaked.isEmpty, "with clean off, nothing showed the response: the sweep is blind")
  }

  // Each text states the canary in a field that a cleaned structure masks by name.
  static let answers: [(name: String, type: String, text: String)] = [
    ("json", "application/json",
      #"{ "id":"i1", "access_token" : "\\#(canaryField)", "size": 12345678901234567890 }"#),
    ("nested", "application/json",
      #"{"id":"i1","note":"{\\"password\\":\\"\\#(canaryField)\\"}"}"#),
    ("events", "text/event-stream",
      #"data: {"token":"\\#(canaryField)"}\\#n\\#ndata: {"id":"i1"}\\#n"#),
    ("lines", "application/json", #"{"id":"i1"}\\#n{"apikey":"\\#(canaryField)"}\\#n"#),
    ("cut", "application/json", #"{"id":"i1","access_token":"\\#(canaryField)"#),
  ]

  // The entity that a call resolves to is the caller's data, not a diagnostic.
  static func withoutResult(_ sinks: [Sink]) -> [Sink] {
    return sinks.filter { !$0.name.hasPrefix("result:") }
  }

  func testNoFieldOfAnAnswerLeavesTheSdkInItsText() throws {
    guard let target = try ${Name}CleanTest.usableOp(data: true) else {
      throw XCTSkip(noAnswer)
    }

    let box = SinkBox()
    var texts: [String: String] = [:]

    for (name, type, text) in ${Name}CleanTest.answers {
      for status in [200, 404] {
        for (_, makeCtrl) in ${Name}CleanTest.variants {
          let ctrl = makeCtrl()
          let scenario = Scenario(name: name, respond: { _, _ in textResponse(status, type, text) })
          let sdk = try ${Name}CleanTest.makeSdk(scenario, box)
          _ = ${Name}CleanTest.drive(sdk, target, ctrl, box)
          let result = gpath(ctrl, "explain", "result")
          if !isNil(result) { texts["\\(name)/\\(status)"] = gp(result, "text").asString }
        }
      }
    }

    let left = ${Name}CleanTest.withoutResult(box.sinks)
    let leaked = left
      .map { (name: $0.name, found: contentLeaks($0.text, canaryField)) }
      .filter { !$0.found.isEmpty }

    print("clean: answer swept \\(left.count) surface(s), \\(leaked.count) leak(s)")

    XCTAssertEqual(leaked.count, 0, "a field of an answer leaked through: " +
      leaked.map { $0.name + " [" + $0.found.joined(separator: ", ") + "]" }.joined(separator: "; "))

    // The rest of the text is kept as the server wrote it.
    for status in [200, 404] {
      XCTAssertEqual(texts["json/\\(status)"],
        ${Name}CleanTest.answers[0].text.replacingOccurrences(of: canaryField, with: mask))
    }
  }

  func testTheSweepCanSeeAFieldCleanSwitchedOffShowsIt() throws {
    guard let target = try ${Name}CleanTest.usableOp(data: true) else {
      throw XCTSkip(noAnswer)
    }

    for (name, type, text) in ${Name}CleanTest.answers {
      let box = SinkBox()
      let scenario = Scenario(name: name, respond: { _, _ in textResponse(404, type, text) })
      let sdk = try ${Name}CleanTest.makeSdk(scenario, box, vm(("active", .bool(false))))
      _ = ${Name}CleanTest.drive(sdk, target, vm(("explain", .map(VMap()))), box)
      XCTAssertTrue(box.sinks.contains { !contentLeaks($0.text, canaryField).isEmpty },
        name + ": with clean off, nothing showed the field: the sweep is blind")
    }
  }

  // An answer that holds the link wherever the point says one stands, in the
  // record its response transform takes.
  static func handed(_ target: PointTarget, _ status: Int) -> Value {
    let record = vm(("id", .string("i1")))
    var headers: [(String, String)] = []
    for link in gp(target.point, "links").asList?.items ?? [] {
      let at = gp(link, "url").asString ?? ""
      if at.hasPrefix("header:") {
        // Another URL than the record's, which its mask would hide.
        headers.append((String(at.dropFirst("header:".count)),
          capability.replacingOccurrences(of: capHost, with: "other.example.net")))
      } else {
        SdkRunner.place(record, at, .string(capability))
      }
    }
    let answer: Value = "list" == target.target.op ? .list(VList([.map(record)])) : .map(record)
    let part = gpath(target.point, "transform", "res").asString ?? ""
    guard part.hasPrefix("\`body."), part.hasSuffix("\`") else {
      return response(status, answer, headers)
    }
    let body = VMap()
    SdkRunner.place(body, String(part.dropFirst("\`body.".count).dropLast()), answer)
    return response(status, .map(body), headers)
  }

  func testNoLinkToAFileLeavesTheSdkInAnyForm() throws {
    guard let target = ${Name}CleanTest.linkOp() else {
      print("clean: link skipped, no answer of this SDK hands out a link to a file")
      print("clean: link swept 0 surface(s), 0 leak(s)")
      throw XCTSkip("no answer of this SDK hands out a link to a file; nothing to sweep")
    }

    let box = SinkBox()
    var kept: [String] = []

    for status in [200, 404] {
      for (_, makeCtrl) in ${Name}CleanTest.variants {
        let scenario = Scenario(name: "link", respond: { _, _ in ${Name}CleanTest.handed(target, status) })
        let sdk = try ${Name}CleanTest.makeSdk(scenario, box)
        _ = ${Name}CleanTest.drive(sdk, target.target, makeCtrl(), box, ${Name}CleanTest.pointData(target))
        box.sinks += ${Name}CleanTest.formsOf("sdk", sdk)
        kept += ${Name}CleanTest.kept(sdk)
      }
    }

    let left = ${Name}CleanTest.withoutResult(box.sinks)
    let leaked = left
      .map { (name: $0.name, found: ${Name}CleanTest.capabilityLeaks($0.text)) }
      .filter { !$0.found.isEmpty }

    print("clean: link swept \\(left.count) surface(s), \\(leaked.count) leak(s)")

    XCTAssertEqual(leaked.count, 0, "a link to a file leaked through: " +
      leaked.map { $0.name + " [" + $0.found.joined(separator: ", ") + "]" }.joined(separator: "; "))
    XCTAssertEqual(kept, [], "a client kept what a link holds after its call")
  }

  func testTheSweepCanSeeALinkCleanSwitchedOffShowsIt() throws {
    guard let target = ${Name}CleanTest.linkOp() else {
      throw XCTSkip("no answer of this SDK hands out a link to a file; nothing to sweep")
    }

    let box = SinkBox()
    let scenario = Scenario(name: "link", respond: { _, _ in ${Name}CleanTest.handed(target, 200) })
    let sdk = try ${Name}CleanTest.makeSdk(scenario, box, vm(("active", .bool(false))))
    _ = ${Name}CleanTest.drive(
      sdk, target.target, vm(("explain", .map(VMap()))), box, ${Name}CleanTest.pointData(target))
    XCTAssertTrue(
      ${Name}CleanTest.withoutResult(box.sinks).contains { !${Name}CleanTest.capabilityLeaks($0.text).isEmpty },
      "with clean off, nothing showed the link: the sweep is blind")
  }

  func testNoCapabilityUrlLeavesTheSdkInAnyForm() throws {
    let slots = try ${Name}CleanTest.binarySlots()
    if slots.isEmpty {
      print("clean: capability skipped, this SDK declares no binary slot")
      print("clean: capability swept 0 surface(s), 0 leak(s)")
      throw XCTSkip("no slot of this SDK moves bytes; nothing to sweep")
    }

    let box = SinkBox()
    let hops = HopBox()
    let seen = SeenBox()
    var errors: [String: Error] = [:]
    var kept: [String] = []

    for slot in slots {
      // A write follows to another origin only where its host is listed.
      for listed in "write" == slot.way ? [true, false] : [false] {
        for far in ["ok", "denied", "transport"] {
          for (vname, makeCtrl) in ${Name}CleanTest.variants {
            let listing = listed ? "listed" : "unlisted"
            let key = "\\(slot.entity)/\\(slot.slot)/\\(slot.way)/\\(listing)/\\(far)/\\(vname)"
            let fetch = ${Name}CleanTest.capFetch(far, slot, hops)
            let sdk = try ${Name}CleanTest.capabilitySdk(fetch, box, listed, nil, seen)
            if let e = ${Name}CleanTest.capTransfer(sdk, slot, makeCtrl(), box) { errors[key] = e }
            kept += ${Name}CleanTest.kept(sdk)
          }
        }
      }
    }

    let leaked = box.sinks
      .map { (name: $0.name, found: ${Name}CleanTest.capabilityLeaks($0.text)) }
      .filter { !$0.found.isEmpty }

    print("clean: capability swept \\(box.sinks.count) surface(s), \\(leaked.count) leak(s)")

    XCTAssertEqual(leaked.count, 0, "a capability URL leaked through: " +
      leaked.map { $0.name + " [" + $0.found.joined(separator: ", ") + "]" }.joined(separator: "; "))

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    let hid = seen.texts.filter { ${Name}CleanTest.plain.joined(separator: " ") != $0 }
    print("clean: capability left \\(kept.count) value(s) with the client, "
      + "hid plain words in \\(hid.count) call(s)")
    XCTAssertEqual(kept, [], "a client kept what a capability URL holds after its call")
    XCTAssertFalse(seen.texts.isEmpty, "no call was asked what it hides")
    XCTAssertEqual(hid, [], "a call hides plain words")

    // The positive half: the redirect was followed, and what was refused says so.
    XCTAssertTrue(hops.urls.contains(${Name}CleanTest.capability),
      "no transfer reached the other origin: the sweep followed nothing")
    for slot in slots where "write" == slot.way {
      let refused = errors[slot.entity + "/" + slot.slot + "/write/unlisted/ok/throw"] as? ${Name}Error
      XCTAssertEqual(refused?.code, "binary_redirect_refused", "an unlisted write must refuse the redirect")
    }
  }

  func testTheSweepCanSeeACapabilityUrlCleanSwitchedOffShowsIt() throws {
    guard let slot = try ${Name}CleanTest.binarySlots().first else {
      throw XCTSkip("no slot of this SDK moves bytes; nothing to sweep")
    }

    let box = SinkBox()
    let fetch = ${Name}CleanTest.capFetch("transport", slot, HopBox())
    let sdk = try ${Name}CleanTest.capabilitySdk(fetch, box, true, vm(("active", .bool(false))))
    let err = ${Name}CleanTest.capTransfer(sdk, slot, vm(("explain", .map(VMap()))), box)
    XCTAssertNotNil(err, "a transport failure at the other origin must fail the transfer")
    let leaked = box.sinks.filter { !${Name}CleanTest.capabilityLeaks($0.text).isEmpty }
    XCTAssertTrue(!leaked.isEmpty, "with clean off, nothing showed the capability URL: the sweep is blind")
  }
}
`
}


export {
  TestClean
}
