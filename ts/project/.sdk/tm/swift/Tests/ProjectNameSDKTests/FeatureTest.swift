// Offline feature-test harness plus behavioural tests for the enterprise
// features (retry, cache, rbac, telemetry, ...). Each feature is driven through
// a faithful miniature of the real operation pipeline against a configurable
// mock transport. Swift twin of the go feature_test.go.

import Foundation
import XCTest

@testable import ProjectNameSdk

// FhClock: a deterministic virtual clock (now advances only on sleep).
final class FhClock {
  var t: Int64 = 0
  func now() -> Int64 { t }
  func sleep(_ ms: Int) { t += Int64(ms) }
  func advance(_ ms: Int) { t += Int64(ms) }
}

// FhRecorder: a mock transport recording every call.
final class FhRecorder {
  var calls: [VMap] = []
  var reply: ((Int, VMap) -> Value)?

  func fetch(_ ctx: Context, _ url: String, _ fetchdef: VMap) throws -> Value {
    let c = VMap()
    c.entries["url"] = .string(url)
    c.entries["fetchdef"] = .map(fetchdef)
    calls.append(c)
    if let reply = reply { return reply(calls.count, fetchdef) }
    return Fh.response(200, mapv(("ok", .bool(true)), ("n", .int(Int64(calls.count)))), nil)
  }

  func headers(_ i: Int) -> VMap {
    calls[i].entries["fetchdef"]?.asMap?.entries["headers"]?.asMap ?? VMap()
  }
  func fetchdef(_ i: Int) -> VMap { calls[i].entries["fetchdef"]?.asMap ?? VMap() }
  func url(_ i: Int) -> String { calls[i].entries["url"]?.asString ?? "" }
}

// FhLetGo: answers whose let-go is counted, from any thread.
final class FhLetGo: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return n
  }

  func held(_ status: Int) -> Value {
    let res = Fh.response(status, mapv(("ok", .bool(status < 400))), nil)
    let cancel: () -> Void = { self.letGo() }
    res.asMap!.entries["cancel"] = .nat(cancel)
    return res
  }

  func letGo() {
    lock.lock()
    n += 1
    lock.unlock()
  }

  // Waits some seconds at most for a let-go another thread owes.
  func settle(_ seconds: Int = 1) -> Int {
    for _ in 0..<(200 * seconds) where 0 == count {
      Thread.sleep(forTimeInterval: 0.005)
    }
    return count
  }
}

struct FhOpSpec {
  var entity = ""
  var op = ""
  var method = ""
  var path = ""
  var point: VMap?
  var query: VMap?
  var headers: VMap?
  var body: Value?
  var ctrl: VMap?
  var reqmatch: VMap?
  var reqdata: VMap?
}

struct FhOpResult {
  var ok = false
  var data: Value = .noval
  var err: Error?
  var result: Result?
  var ctx: Context?
}

final class FhHarness {
  var client: ProjectNameSDK!
  var utility: Utility!
  var rootctx: Context!
  var base = "http://api.test"
  var recorder: FhRecorder?

  private static func defaultMethod(_ op: String) -> String {
    switch op {
    case "create": return "POST"
    case "update", "patch": return "PATCH"
    case "remove": return "DELETE"
    default: return "GET"
    }
  }

  // Which request argument an operation reads, as the generated Context decides.
  private static func opInput(_ op: String) -> String {
    switch op {
    case "create", "update", "patch": return "data"
    default: return "match"
    }
  }

  private static func buildUrl(_ spec: Spec) -> String {
    let keys = spec.query.entries.filter { !isNil($0.value) }.map { $0.key }.sorted()
    let qs = keys.map {
      escurl(.string($0)) + "=" + escurl(.string(stringify(spec.query.entries[$0]!)))
    }.joined(separator: "&")
    var url = spec.base + spec.path
    if qs != "" { url += "?" + qs }
    return url
  }

  func op(_ o: FhOpSpec) -> FhOpResult {
    let entity = o.entity == "" ? "widget" : o.entity
    let opname = o.op == "" ? "load" : o.op
    let method = o.method == "" ? FhHarness.defaultMethod(opname) : o.method
    let ctrl = o.ctrl ?? VMap()

    let ctx = utility.makeContext(["opname": opname, "ctrl": ctrl], rootctx)
    ctx.op = Operation(vm(("entity", .string(entity)), ("name", .string(opname)),
      ("input", .string(FhHarness.opInput(opname)))))
    ctx.point = o.point
    ctx.reqmatch = o.reqmatch ?? VMap()
    ctx.reqdata = o.reqdata ?? VMap()

    utility.featureHook(ctx, "PostConstructEntity")

    utility.featureHook(ctx, "PrePoint")
    if let pointOuter = ctx.out["point"], let pointOut = pointOuter, let perr = pointOut as? Error {
      return fail(ctx, perr)
    }

    utility.featureHook(ctx, "PreSpec")
    let path = o.path == "" ? "/" + entity : o.path
    let headers = VMap()
    if let oh = o.headers { for (k, v) in oh.entries { headers.entries[k] = v } }
    let query = VMap()
    if let oq = o.query { for (k, v) in oq.entries { query.entries[k] = v } }
    let specmap = VMap()
    specmap.entries["method"] = .string(method)
    specmap.entries["base"] = .string(base)
    specmap.entries["path"] = .string(path)
    specmap.entries["headers"] = .map(headers)
    specmap.entries["query"] = .map(query)
    specmap.entries["step"] = .string("start")
    ctx.spec = Spec(specmap)
    if let body = o.body, !isNil(body) { ctx.spec!.body = body }

    utility.featureHook(ctx, "PreRequest")
    ctx.spec!.url = FhHarness.buildUrl(ctx.spec!)

    let fetchdef = VMap()
    fetchdef.entries["url"] = .string(ctx.spec!.url)
    fetchdef.entries["method"] = .string(ctx.spec!.method)
    fetchdef.entries["headers"] = .map(ctx.spec!.headers)
    // Serialised, as makeFetchDef serialises a structured body.
    if !isNil(ctx.spec!.body) {
      fetchdef.entries["body"] = ctx.spec!.body.isNode
        ? Value.string(jsonify(ctx.spec!.body, indent: 0)) : ctx.spec!.body
    }
    if let signal = ctx.ctrl.signal { fetchdef.entries["signal"] = .nat(signal) }
    ctx.out["fetchdef"] = fetchdef

    var response: Value = .noval
    var fetchErr: Error?
    if let reqOuter = ctx.out["request"], let reqOut = reqOuter,
      let canned = reqOut as? Value, !isNil(canned) {
      response = canned
    } else {
      do {
        response = try utility.fetcher(ctx, ctx.spec!.url, fetchdef)
      } catch {
        fetchErr = error
      }
    }
    if let rm = response.asMap { ctx.response = Response(rm) }

    utility.featureHook(ctx, "PreResponse")
    populateResult(ctx, response, fetchErr)
    utility.featureHook(ctx, "PreResult")
    utility.featureHook(ctx, "PreDone")

    if let result = ctx.result, result.ok {
      return FhOpResult(ok: true, data: result.resdata, err: nil, result: result, ctx: ctx)
    }

    let err = ctx.result?.err ?? ctx.makeError("op_failed", "operation failed")
    return fail(ctx, err)
  }

  private func fail(_ ctx: Context, _ err: Error) -> FhOpResult {
    ctx.ctrl.err = err
    utility.featureHook(ctx, "PreUnexpected")
    return FhOpResult(ok: false, data: .noval, err: err, result: ctx.result, ctx: ctx)
  }

  private func populateResult(_ ctx: Context, _ response: Value, _ fetchErr: Error?) {
    let result = Result(nil)
    ctx.result = result
    if let fe = fetchErr { result.err = fe; return }
    guard let rm = response.asMap else {
      result.err = ctx.makeError("request_no_response", "response: undefined")
      return
    }
    let resp = Response(rm)
    result.status = resp.status
    result.statusText = resp.statusText
    if let hm = resp.headers.asMap { result.headers = hm }
    if let jf = resp.jsonFunc { result.body = jf() }
    result.resdata = result.body
    if result.status >= 400 {
      result.err = ctx.makeError("request_status", "request: \(result.status): \(result.statusText)")
    } else if let re = resp.err {
      result.err = re
    }
    if result.err == nil { result.ok = true }
  }
}

enum Fh {
  static func hasFeature(_ name: String) -> Bool {
    gp(SdkConfig.makeConfig(), "feature").asMap?.entries[name] != nil
  }
  static func skipWithout(_ names: String...) -> Bool {
    guard let absent = names.first(where: { !hasFeature($0) }) else { return false }
    print("skip: feature not present in this SDK: \(absent)")
    return true
  }
  static func errCode(_ e: Error?) -> String { SdkRunner.errCode(e) }

  static func response(_ status: Int, _ data: Value, _ headers: VMap?) -> Value {
    let h = VMap()
    if let headers = headers { for (k, v) in headers.entries { h.entries[k.lowercased()] = v } }
    let m = VMap()
    m.entries["status"] = .int(Int64(status))
    m.entries["statusText"] = .string(status >= 400 ? "ERR" : "OK")
    m.entries["body"] = .string("not-used")
    m.entries["json"] = .nat({ () -> Value in data } as NativeCall0)
    m.entries["headers"] = .map(h)
    return .map(m)
  }

  // texted is response as the SDK's own transport answers: the text it read,
  // and the values it parsed from it.
  static func texted(_ text: String, _ headers: VMap? = nil) -> Value {
    let res = response(200, .noval, headers)
    Response.TextJson.set(res.asMap!, text, (try? readJson(text)) ?? .noval)
    res.asMap?.entries["unreadable"] = .bool(false)
    return res
  }

  static func make(_ server: FetcherFunc?, _ features: (BaseFeature, VMap?)...) -> FhHarness {
    makeWith(nil, server, features)
  }

  // makeWith also passes SDK options to the client, so a test can reach the
  // real clean utility with a registered secret.
  static func makeWith(_ sdkopts: VMap?, _ server: FetcherFunc?,
                       _ features: [(BaseFeature, VMap?)]) -> FhHarness {
    // The client's base is the harness's own, the origin its requests go to.
    let opts = vm(("base", .string("http://api.test")))
    for (k, v) in sdkopts?.entries ?? [:] { opts.entries[k] = v }
    let client = try! ProjectNameSDK.testSDK(nil, SdkRunner.atPath(opts))
    client.features = []

    let utility = client.getUtility()
    let h = FhHarness()
    if let server = server {
      utility.fetcher = server
    } else {
      let rec = FhRecorder()
      h.recorder = rec
      utility.fetcher = rec.fetch
    }

    let rootctx = utility.makeContext(["client": client, "utility": utility], client.getRootCtx())

    for (f, options) in features {
      let fopts = VMap()
      fopts.entries["active"] = .bool(true)
      if let options = options { for (k, v) in options.entries { fopts.entries[k] = v } }
      f.initFeature(rootctx, fopts)
      client.features.append(f)
    }

    utility.featureHook(rootctx, "PostConstruct")

    h.client = client
    h.utility = utility
    h.rootctx = rootctx
    return h
  }
}

// What a feature that lists its records on the client keeps of them: the
// records made, those kept, and its max. The default keeps a thousand.
enum FhMax {
  static let cases: [(records: Int, kept: Int, max: Int?)] = [
    (3, 2, 2), (3, 0, 0), (1001, 1000, nil),
  ]

  static func with(_ max: Int?, _ options: VMap) -> VMap {
    if let max = max { options.entries["max"] = .int(Int64(max)) }
    return options
  }

  // What the oldest record the feature still has says under a key.
  static func oldest(_ records: [VMap], _ key: String) -> Value {
    return records.first?.entries[key] ?? .noval
  }
}

// --- netsim ------------------------------------------------------------------

final class FeatureNetsimTest: XCTestCase {
  func testKeepsTheLastMaxRecords() {
    if Fh.skipWithout("netsim") { return }
    for (records, kept, max) in FhMax.cases {
      let f = NetsimFeature()
      let h = Fh.make(nil, (f, FhMax.with(max, vm(
        ("errorTimes", .int(1)), ("failTimes", .int(2))))))
      for _ in 0..<records { _ = h.op(FhOpSpec(op: "load")) }
      XCTAssertEqual(f.calls, records)
      XCTAssertEqual(f.applied.count, kept)
      XCTAssertEqual(FhMax.oldest(f.applied, "failStatus"), 0 < kept ? .int(503) : .noval)
    }
  }

  func testFixedLatencyThenDelegate() {
    if Fh.skipWithout("netsim") { return }
    let clock = FhClock()
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("latency", .int(250)), ("sleep", .nat(clock.sleep)))))
    let res = h.op(FhOpSpec(op: "load", ctrl: vm(("explain", .map(VMap())))))
    XCTAssertTrue(res.ok, "expected ok, got err: \(String(describing: res.err))")
    XCTAssertEqual(clock.t, 250)
    XCTAssertEqual(f.calls, 1)
  }

  func testRangedLatencyInMinMax() {
    if Fh.skipWithout("netsim") { return }
    let clock = FhClock()
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(
      ("latency", .map(vm(("min", .int(100)), ("max", .int(300))))),
      ("seed", .int(7)), ("sleep", .nat(clock.sleep)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(clock.t >= 100 && clock.t < 300, "expected latency in [100,300), got \(clock.t)")
  }

  func testEqualMinMaxLatencyExact() {
    if Fh.skipWithout("netsim") { return }
    let clock = FhClock()
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(
      ("latency", .map(vm(("min", .int(50)), ("max", .int(50))))),
      ("sleep", .nat(clock.sleep)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(clock.t, 50)
  }

  func testFailTimesReturnsRetryableStatus() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("failTimes", .int(2)), ("failStatus", .int(503)))))
    XCTAssertEqual(h.op(FhOpSpec(op: "load")).result!.status, 503)
    XCTAssertEqual(h.op(FhOpSpec(op: "load")).result!.status, 503)
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok, "expected third call to succeed")
  }

  func testFailEveryFailsEveryNth() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("failEvery", .int(2)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok, "call 1 should succeed")
    XCTAssertFalse(h.op(FhOpSpec(op: "load")).ok, "call 2 should fail")
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok, "call 3 should succeed")
  }

  func testFailRateWithSeedDeterministic() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("failRate", .int(1)), ("seed", .int(5)))))
    XCTAssertFalse(h.op(FhOpSpec(op: "load")).ok, "expected deterministic failure")
  }

  func testErrorTimesConnectionError() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("errorTimes", .int(1)))))
    XCTAssertEqual(Fh.errCode(h.op(FhOpSpec(op: "load")).err), "netsim_conn")
  }

  func testOfflineFailsEveryCall() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("offline", .bool(true)))))
    XCTAssertEqual(Fh.errCode(h.op(FhOpSpec(op: "load")).err), "netsim_offline")
  }

  func testRateLimitTimes429RetryAfter() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("rateLimitTimes", .int(1)), ("retryAfter", .int(3)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(res.result!.status, 429)
    XCTAssertEqual(res.result!.headers.entries["retry-after"], .string("3"))
  }

  func testInactiveDoesNotWrap() {
    if Fh.skipWithout("netsim") { return }
    let f = NetsimFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)), ("offline", .bool(true)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(res.ok, "inactive netsim must not simulate")
    XCTAssertEqual(f.calls, 0)
  }
}

// --- retry -------------------------------------------------------------------

final class FeatureRetryTest: XCTestCase {
  func testKeepsTheLastMaxRecords() {
    if Fh.skipWithout("retry") { return }
    for (records, kept, max) in FhMax.cases {
      let clock = FhClock()
      let rec = FhRecorder()
      rec.reply = { n, _ in Fh.response(n <= records ? 503 : 200, .map(VMap()), nil) }
      let f = RetryFeature()
      let h = Fh.make(rec.fetch, (f, FhMax.with(max, vm(
        ("retries", .int(Int64(records))), ("minDelay", .int(1)), ("factor", .int(1)),
        ("jitter", .bool(false)), ("sleep", .nat(clock.sleep))))))
      let res = h.op(FhOpSpec(op: "load"))
      XCTAssertTrue(res.ok, "expected success after \(records) retries: \(String(describing: res.err))")
      XCTAssertEqual(f.attempts, records)
      XCTAssertEqual(f.retries.count, kept)
      XCTAssertEqual(FhMax.oldest(f.retries, "attempt"), 0 < kept ? .int(2) : .noval)
    }
  }

  func testRetriesTransientThenSucceeds() {
    if Fh.skipWithout("retry", "netsim") { return }
    let clock = FhClock()
    let rf = RetryFeature()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("failTimes", .int(2)), ("failStatus", .int(503)))),
      (rf, vm(("retries", .int(3)), ("minDelay", .int(10)), ("jitter", .bool(false)),
        ("sleep", .nat(clock.sleep)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(res.ok, "expected success after retries: \(String(describing: res.err))")
    XCTAssertEqual(rf.attempts, 2)
  }

  func testGivesUpAfterBudget() {
    if Fh.skipWithout("retry", "netsim") { return }
    let clock = FhClock()
    let rf = RetryFeature()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("failTimes", .int(9)), ("failStatus", .int(500)))),
      (rf, vm(("retries", .int(2)), ("minDelay", .int(1)), ("jitter", .bool(false)),
        ("sleep", .nat(clock.sleep)))))
    XCTAssertEqual(h.op(FhOpSpec(op: "load")).result!.status, 500)
  }

  func testDoesNotRetryNonRetryableStatus() {
    if Fh.skipWithout("retry") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(404, .noval, nil) }
    let h = Fh.make(rec.fetch, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(0)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(rec.calls.count, 1)
  }

  func testRetriesTransportErrorThenReturnsIt() {
    if Fh.skipWithout("retry") { return }
    let clock = FhClock()
    var n = 0
    let server: FetcherFunc = { ctx, _, _ in n += 1; throw ctx.makeError("boom", "boom") }
    let h = Fh.make(server, (RetryFeature(), vm(
      ("retries", .int(2)), ("minDelay", .int(1)), ("jitter", .bool(false)),
      ("sleep", .nat(clock.sleep)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertFalse(res.ok, "expected failure")
    XCTAssertEqual(n, 3)
  }

  func testARefusalOfTheSdksOwnIsNotRepeatedAFailureIs() {
    if Fh.skipWithout("retry") { return }
    for code in ["fetch_getonly_block", "fetch_tls", "hmac_secret", "request_aborted"] {
      XCTAssertEqual(retried(code), "\(code): 1 sent, 0 records, 0 ms")
    }
    for code in ["timeout", "netsim_conn", ""] {
      XCTAssertEqual(retried(code), "\(code): 3 sent, 2 records, 3 ms")
    }
  }

  func testAFingerprintThatIsNoneIsRefusedOnce() throws {
    if Fh.skipWithout("retry") { return }
    let clock = FhClock()
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(("base", .string("https://127.0.0.1:1")),
      ("auth", .map(vm(("active", .bool(false))))), ("tls", .map(vm(("fingerprint", .string("none"))))),
      ("feature", .map(vm(("retry", .map(vm(("active", .bool(true)), ("sleep", .nat(clock.sleep)))))))))))
    let ctx = client.getUtility().makeContext(["opname": "load"], client.getRootCtx())
    var code = "answered"
    do {
      _ = try client.getUtility().fetcher(ctx, "https://127.0.0.1:1/w",
        vm(("method", .string("GET")), ("headers", .map(VMap()))))
    } catch let err as ProjectNameError {
      code = err.code
    }
    XCTAssertEqual("\(code) after \(clock.t) ms", "fetch_tls after 0 ms")
  }

  // What a call with retry on does where the transport fails with `code`.
  private func retried(_ code: String) -> String {
    let clock = FhClock()
    let rf = RetryFeature()
    var n = 0
    let server: FetcherFunc = { ctx, _, _ in
      n += 1
      if code.isEmpty { throw NSError(domain: "test", code: 1) }
      throw ctx.makeError(code, "no answer")
    }
    let h = Fh.make(server, (rf, vm(
      ("retries", .int(2)), ("minDelay", .int(1)), ("jitter", .bool(false)),
      ("sleep", .nat(clock.sleep)))))
    XCTAssertFalse(h.op(FhOpSpec(op: "load")).ok, "expected failure")
    return "\(code): \(n) sent, \(rf.retries.count) records, \(clock.t) ms"
  }

  func testTheRecordMasksASecretItsErrorQuotes() {
    if Fh.skipWithout("retry") { return }
    let server: FetcherFunc = { ctx, url, _ in
      throw ctx.makeError("boom", "no answer from \(url)?key=\(actionSecret)")
    }
    let rf = RetryFeature()
    let h = Fh.make(server, (rf, vm(("retries", .int(1)), ("minDelay", .int(0)))))
    h.utility.cleanAdd(h.rootctx, .string(actionSecret))
    _ = h.op(FhOpSpec(op: "load"))
    let kept = rf.retries.first?.entries["error"]?.asString ?? ""
    XCTAssertTrue(kept.hasSuffix("?key=" + actionMask), "the record reads \(kept)")
  }

  func testRetriesNullTransportResult() {
    if Fh.skipWithout("retry") { return }
    var n = 0
    let server: FetcherFunc = { _, _, _ in
      n += 1
      if n < 2 { return .noval }
      return Fh.response(200, mapv(("ok", .bool(true))), nil)
    }
    let h = Fh.make(server, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(0)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(res.ok, "expected success")
    XCTAssertEqual(n, 2)
  }

  func testHonoursServerRetryAfter() {
    if Fh.skipWithout("retry", "netsim") { return }
    let clock = FhClock()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("rateLimitTimes", .int(1)), ("retryAfter", .int(2)))),
      (RetryFeature(), vm(("retries", .int(2)), ("minDelay", .int(10)), ("maxDelay", .int(60000)),
        ("jitter", .bool(false)), ("sleep", .nat(clock.sleep)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(res.ok, "expected success: \(String(describing: res.err))")
    XCTAssertEqual(clock.t, 2000)
  }

  func testInactiveDoesNotWrap() {
    if Fh.skipWithout("retry") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(503, .noval, nil) }
    let h = Fh.make(rec.fetch, (RetryFeature(), vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(rec.calls.count, 1)
  }

  func testAnAnswerRetryTriesAgainAfterIsLetGoOnce() {
    if Fh.skipWithout("retry") { return }
    let clock = FhClock()
    var bodies: [FhLetGo] = []
    let server: FetcherFunc = { _, _, _ in
      bodies.append(FhLetGo())
      return bodies.last!.held(bodies.count < 3 ? 503 : 200)
    }
    let h = Fh.make(server, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(1)),
      ("jitter", .bool(false)), ("sleep", .nat(clock.sleep)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(res.ok, "expected success after retries: \(String(describing: res.err))")
    XCTAssertEqual(bodies.map { $0.count }, [1, 1, 0])
  }

  func testAnAnswerASpentStreamIsNotSentAgainForIsLetGoOnce() {
    if Fh.skipWithout("retry") { return }
    let body = FhLetGo()
    let server: FetcherFunc = { _, _, _ in body.held(503) }
    let h = Fh.make(server, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(0)))))
    var sent = false
    let stream: () throws -> Data? = {
      if sent { return nil }
      sent = true
      return Data([1])
    }
    let def = vm(("method", .string("PUT")), ("headers", .map(VMap())), ("body", .nat(stream)))
    var err: Error? = nil
    do {
      _ = try h.utility.fetcher!(h.rootctx, "http://api.test/x", def)
    } catch {
      err = error
    }
    XCTAssertEqual(Fh.errCode(err), "binary_source_spent")
    XCTAssertEqual(body.count, 1)
  }

  func testAnAnswerInHandWhenTheWaitIsAbortedIsLetGoOnce() {
    if Fh.skipWithout("retry") { return }
    let body = FhLetGo()
    var aborted = false
    let server: FetcherFunc = { _, _, _ in body.held(503) }
    let h = Fh.make(server, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(1)),
      ("jitter", .bool(false)), ("sleep", .nat({ (_: Int) in aborted = true } as (Int) -> Void)))))
    let def = vm(("method", .string("GET")), ("signal", .nat({ aborted } as () -> Bool)))
    var err: Error? = nil
    do {
      _ = try h.utility.fetcher!(h.rootctx, "http://api.test/widget", def)
    } catch {
      err = error
    }
    XCTAssertEqual(Fh.errCode(err), "request_aborted")
    XCTAssertEqual(body.count, 1)
  }
}

// --- timeout -----------------------------------------------------------------

final class FeatureTimeoutTest: XCTestCase {
  func testSlowRequestTimesOut() {
    if Fh.skipWithout("timeout") { return }
    let server: FetcherFunc = { _, _, _ in
      Thread.sleep(forTimeInterval: 0.06)
      return Fh.response(200, mapv(("ok", .bool(true))), nil)
    }
    let f = TimeoutFeature()
    let h = Fh.make(server, (f, vm(("ms", .int(10)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(Fh.errCode(res.err), "timeout")
    XCTAssertEqual(f.count, 1)
  }

  // The deadline runs from the request's start, not from the wait: a response
  // that arrives after it is a timeout even when the caller only looks once it
  // is complete. The clock stands at the start for the caller and 300 ms later
  // for the worker.
  func testLateResponseTimesOutHoweverLateTheCallerLooks() {
    if Fh.skipWithout("timeout") { return }
    let f = TimeoutFeature()
    let h = Fh.make(nil, (f, vm(("ms", .int(20)), ("now", .nat(workerClock(300))))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(Fh.errCode(res.err), "timeout")
    XCTAssertEqual(f.count, 1)
  }

  // A transport failure after the deadline is a timeout too, not the failure.
  func testLateFailureTimesOut() {
    if Fh.skipWithout("timeout") { return }
    let f = TimeoutFeature()
    let failing: FetcherFunc = { ctx, _, _ in throw ctx.makeError("socket_closed", "socket closed") }
    let h = Fh.make(failing, (f, vm(("ms", .int(20)), ("now", .nat(workerClock(300))))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(Fh.errCode(res.err), "timeout")
    XCTAssertEqual(f.count, 1)
  }

  // The caller's cancel, fired on the worker's thread.
  private final class Cancel: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func fire() {
      lock.lock()
      done = true
      lock.unlock()
    }

    var fired: Bool {
      lock.lock()
      defer { lock.unlock() }
      return done
    }
  }

  // What runs beneath a deadline ends with it: its request, whose connection the
  // far end then loses, and a retry, which would ask again for a call that has
  // its answer.
  func testADeadlineEndsTheRequestAndTheRetryBeneathIt() {
    if Fh.skipWithout("timeout", "retry") { return }
    let (fd, base) = SdkRunner.listener()
    let gone = FhLetGo()
    let asked = FhLetGo()
    Thread.detachNewThread {
      while true {
        let conn = accept(fd, nil, nil)
        if conn < 0 { return }
        asked.letGo()
        var one: UInt8 = 0
        while 0 < recv(conn, &one, 1, 0) {}
        close(conn)
        gone.letGo()
      }
    }
    let server: FetcherFunc = { ctx, _, def in try defaultHttpFetch(base + "/mute", def, ctx) }
    let h = Fh.make(server, (RetryFeature(), vm(("minDelay", .int(1)), ("jitter", .bool(false)))),
      (TimeoutFeature(), vm(("ms", .int(300)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(Fh.errCode(res.err), "timeout")
    XCTAssertEqual(1, gone.settle(20), "the far end still holds the connection")
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertEqual(1, asked.count)
    shutdown(fd, Int32(SHUT_RDWR))
    close(fd)
  }

  // An answer no one waits for any more is let go, now or when it lands: one
  // late by the clock, one after the deadline, one after the caller's cancel,
  // each from a transport that does not heed the cancel.
  func testAnAnswerThatComesTooLateIsLetGoOnce() {
    if Fh.skipWithout("timeout") { return }
    var shapes: [String: Int] = [:]
    for shape in ["late by the clock", "after the deadline", "after the cancel"] {
      let body = FhLetGo()
      let caller = Cancel()
      let returned = DispatchSemaphore(value: 0)
      let opts = "late by the clock" == shape
        ? vm(("ms", .int(20)), ("now", .nat(workerClock(300))))
        : vm(("ms", .int("after the deadline" == shape ? 10 : 2000)))
      let server: FetcherFunc = { _, _, _ in
        if "after the cancel" == shape {
          caller.fire()
        }
        if "late by the clock" != shape {
          _ = returned.wait(timeout: .now() + 5)
        }
        return body.held(200)
      }
      let h = Fh.make(server, (TimeoutFeature(), opts))
      let def = vm(("method", .string("GET")), ("signal", .nat({ caller.fired } as () -> Bool)))
      var err: Error? = nil
      do {
        _ = try h.utility.fetcher!(h.rootctx, "http://api.test/widget", def)
      } catch {
        err = error
      }
      returned.signal()
      XCTAssertEqual(Fh.errCode(err), "after the cancel" == shape ? "request_aborted" : "timeout")
      shapes[shape] = body.settle()
    }
    XCTAssertEqual(shapes, ["late by the clock": 1, "after the deadline": 1, "after the cancel": 1])
  }

  // A clock standing at 0 for the calling thread and at `later` for any other.
  private func workerClock(_ later: Int64) -> () -> Int64 {
    let caller = Thread.current
    return { Thread.current == caller ? 0 : later }
  }

  func testFastRequestPasses() {
    if Fh.skipWithout("timeout") { return }
    let h = Fh.make(nil, (TimeoutFeature(), vm(("ms", .int(1000)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok)
  }

  func testMsZeroDisables() {
    if Fh.skipWithout("timeout") { return }
    let h = Fh.make(nil, (TimeoutFeature(), vm(("ms", .int(0)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok)
  }

  // The attempt the deadline gave up on is priced with no answer to read.
  func testCostNamesTheSourceOfAnAnsweredAttempt() {
    if Fh.skipWithout("timeout", "cost", "retry") { return }
    let release = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var sent = 0
    let server: FetcherFunc = { _, _, _ in
      lock.lock()
      sent += 1
      let held = 1 == sent
      lock.unlock()
      if held { release.wait() }
      return Fh.response(200, mapv(("ok", .bool(true))), vm(("x-cost", .string("2"))))
    }
    let f = CostFeature()
    let h = Fh.make(server,
      (f, vm(("header", .string("x-cost")), ("perUnit", .int(1)), ("unit", .int(5)))),
      (TimeoutFeature(), vm(("ms", .int(250)))),
      (RetryFeature(), vm(("retries", .int(1)), ("minDelay", .int(0)))))
    let res = h.op(FhOpSpec(op: "load"))
    release.signal()
    XCTAssertTrue(res.ok, "expected the second attempt to answer")
    XCTAssertEqual(f.last?.source, "header")
    XCTAssertEqual(f.last?.amount, 7)
    XCTAssertEqual(f.last?.attempts, 2)
  }

  func testInactiveDoesNotWrap() {
    if Fh.skipWithout("timeout") { return }
    let h = Fh.make(nil, (TimeoutFeature(), vm(("active", .bool(false)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok)
  }
}

// The headers of an answer come at once and its body later: the deadline and
// the caller's cancel hold until the body has been read.
final class FeatureTimeoutBodyTest: XCTestCase {
  private static let fill = String(repeating: "x", count: 20)

  // An answer, what its point declares, and the body the pipeline gives.
  private struct Kind {
    let name: String
    let status: Int
    let type: String
    let text: String
    let response: VMap
    let body: Value

    func answer(_ more: (String, Value)..., length: String = "") -> Value {
      let res = vm(
        ("status", .int(Int64(status))), ("statusText", .string("OK")),
        ("headers", mapv(("content-type", .string(type)), ("content-length", .string(length)))))
      for (name, value) in more { res.entries[name] = value }
      return .map(res)
    }
  }

  private static let json = Kind(
    name: "a JSON body", status: 200, type: "application/json", text: "{}",
    response: vm(("kind", .string("json"))), body: .map(VMap()))
  private static let text = Kind(
    name: "a declared text", status: 200, type: "text/csv", text: fill,
    response: vm(("kind", .string("raw")), ("media", .string("text/csv"))),
    body: mapv(("$body", .string(fill))))
  private static let events = Kind(
    name: "an event stream", status: 200, type: "text/event-stream", text: fill,
    response: vm(("kind", .string("json"))), body: mapv(("$body", .string(fill))))
  private static let failed = Kind(
    name: "a file point's error", status: 500, type: "application/json", text: "{\"why\":\"\(fill)\"}",
    response: vm(("kind", .string("raw")), ("media", .string("image/png")), ("binary", .bool(true))),
    body: mapv(("why", .string(fill))))

  // The kinds read as they arrive: a declared text, which comes first, only
  // where an operation of this SDK answers one.
  private func kinds() -> [Kind] {
    let raw = Fh.make(nil).utility.codec["raw"]
    return (nil == raw ? [] : [Self.text]) + [Self.events, Self.failed]
  }

  private struct Cut: Error {}

  // A body in parts, one at once and one every ms, until it is let go.
  private final class Slow: @unchecked Sendable {
    private let moved = NSCondition()
    private let ms: Int
    private let after: Error?
    private var parts: [Data]
    private var begun = false
    private var sent = 0
    private var gone = 0

    init(_ text: String, _ count: Int = 1, _ ms: Int = 0, after: Error? = nil) {
      let bytes = Array(text.utf8)
      let size = (bytes.count + count - 1) / count
      parts = stride(from: 0, to: bytes.count, by: size).map {
        Data(bytes[$0..<min($0 + size, bytes.count)])
      }
      self.ms = ms
      self.after = after
    }

    var read: Int {
      moved.lock()
      defer { moved.unlock() }
      return sent
    }

    // The times it was let go, once another thread had time to.
    var released: Int {
      moved.lock()
      defer { moved.unlock() }
      let until = Date().addingTimeInterval(1)
      while 0 == gone, moved.wait(until: until) {}
      _ = moved.wait(until: Date().addingTimeInterval(0.01))
      return gone
    }

    func next() throws -> Data? {
      moved.lock()
      defer { moved.unlock() }
      let until = Date().addingTimeInterval(begun ? Double(ms) / 1000 : 0)
      while 0 == gone, moved.wait(until: until) {}
      begun = true
      if 0 < gone { throw Cut() }
      if parts.isEmpty, let after = after { throw after }
      let part = parts.isEmpty ? nil : parts.removeFirst()
      sent += part?.count ?? 0
      return part
    }

    func cancel() {
      moved.lock()
      gone += 1
      moved.broadcast()
      moved.unlock()
    }

    func answer(_ kind: Kind, length: String = "") -> Value {
      let read: () throws -> Data? = { try self.next() }
      let release: () -> Void = { self.cancel() }
      return kind.answer(("stream", .nat(read)), ("cancel", .nat(release)), length: length)
    }
  }

  // One request through the pipeline's own steps, under a deadline of ms.
  private func read(
    _ kind: Kind, _ ms: Int, _ more: [(BaseFeature, VMap?)] = [], signal: (() -> Bool)? = nil,
    buffer: Int64? = nil, _ reply: @escaping () -> Value
  ) throws -> Result {
    var features: [(BaseFeature, VMap?)] = [(TimeoutFeature(), vm(("ms", .int(Int64(ms)))))]
    features += more
    let opts = buffer.map { vm(("limit", mapv(("buffer", .int($0))))) }
    let h = Fh.makeWith(opts, { _, _, _ in reply() }, features)
    let ctrl = VMap()
    if let signal = signal { ctrl.entries["signal"] = .nat(signal) }
    let ctx = h.utility.makeContext(["opname": "load", "ctrl": ctrl], h.rootctx)
    ctx.op = Operation(vm(("name", .string("load"))))
    ctx.point = vm(
      ("response", .map(kind.response)), ("transform", mapv(("res", .string("`body`")))))
    ctx.spec = Spec(vm(
      ("base", .string("http://h")), ("path", .string("a")), ("method", .string("GET")),
      ("headers", .map(VMap())), ("step", .string("s"))))
    _ = try h.utility.makeRequest(ctx)
    _ = try h.utility.makeResponse(ctx)
    return try XCTUnwrap(ctx.result)
  }

  func testABodyThatComesBeforeTheDeadlineIsReadAsEver() throws {
    if Fh.skipWithout("timeout") { return }
    for kind in kinds() {
      let body = Slow(kind.text, 5, 5)
      let result = try read(kind, 20000) { body.answer(kind) }
      XCTAssertEqual(400 <= kind.status, nil != result.err, kind.name)
      XCTAssertEqual(kind.body, result.body, kind.name)
    }
  }

  func testABodyThatStallsOrTricklesFailsAtTheDeadlineAndIsLetGoOnce() throws {
    if Fh.skipWithout("timeout") { return }
    for kind in kinds() {
      for (parts, ms) in [(2, 3000), (20, 20)] {
        let body = Slow(kind.text, parts, ms)
        let began = Date()
        let result = try read(kind, 100) { body.answer(kind) }
        let took = Date().timeIntervalSince(began)
        XCTAssertEqual("timeout", Fh.errCode(result.err), "\(kind.name) in \(parts) parts")
        XCTAssertLessThan(took, 2, "\(kind.name) in \(parts) parts")
        XCTAssertEqual(1, body.released, "\(kind.name) in \(parts) parts")
      }
    }
  }

  func testABodyUnderWayEndsAtTheCallersCancel() throws {
    if Fh.skipWithout("timeout") { return }
    for kind in kinds() {
      let body = Slow(kind.text, 2, 3000)
      let result = try read(kind, 20000, signal: { 0 < body.read }) { body.answer(kind) }
      XCTAssertEqual("request_aborted", Fh.errCode(result.err), kind.name)
      XCTAssertEqual(1, body.released, kind.name)
    }
  }

  func testATransportWhoseAnswerReadsItsBodyLateIsHeldToTheDeadline() throws {
    if Fh.skipWithout("timeout") { return }
    let late: NativeCall0 = {
      Thread.sleep(forTimeInterval: 1)
      return .noval
    }
    for kind in [Self.json, Self.failed] {
      let answer = kind.answer(("body", .string("late")), ("json", .nat(late)))
      let result = try read(kind, 20) { answer }
      XCTAssertEqual("timeout", Fh.errCode(result.err), kind.name)
    }
  }

  func testABodyThatBreaksOffKeepsItsError() throws {
    if Fh.skipWithout("timeout") { return }
    let kind = kinds()[0]
    let body = Slow("x", after: Cut())
    let result = try read(kind, 20000) { body.answer(kind) }
    XCTAssertEqual("response_body_read", Fh.errCode(result.err))
    XCTAssertTrue((result.err as? ProjectNameError)?.cause is Cut, String(describing: result.err))
  }

  // A long text stops at the bound, and a file is not the pipeline's to read.
  func testABodyIsReadNoFurtherThanThePipelineReadsIt() throws {
    if Fh.skipWithout("timeout") { return }
    let text = kinds()[0]
    let file = Kind(
      name: "a file", status: 200, type: "image/png", text: "", response: Self.failed.response,
      body: .noval)
    var cases = [(text, "", 70, "response_too_large"), (text, "1000", 0, "response_too_large")]
    if text.name == Self.text.name { cases.append((file, "", 0, "")) }
    for (kind, length, most, code) in cases {
      let body = Slow(String(repeating: "x", count: 1000), 100)
      let result = try read(kind, 20000, buffer: 64) { body.answer(kind, length: length) }
      XCTAssertEqual(code, Fh.errCode(result.err), kind.name + length)
      XCTAssertLessThanOrEqual(body.read, most, kind.name + length)
      XCTAssertEqual(1, body.released, kind.name + length)
    }
  }

  func testRetryTriesAnAttemptAgainWhoseBodyStalls() throws {
    if Fh.skipWithout("timeout", "retry") { return }
    let kind = kinds()[0]
    let bodies = [Slow(kind.text, 2, 3000), Slow(kind.text)]
    let again = vm(("retries", .int(1)), ("minDelay", .int(0)))
    let result = try read(kind, 100, [(RetryFeature(), again)]) {
      (0 == bodies[0].read ? bodies[0] : bodies[1]).answer(kind)
    }
    XCTAssertNil(result.err)
    XCTAssertEqual(kind.text, result.text)
    XCTAssertEqual(kind.text.count, bodies[1].read)
  }
}

// --- ratelimit ---------------------------------------------------------------

final class FeatureRatelimitTest: XCTestCase {
  func testThrottlesOnceBurstSpent() {
    if Fh.skipWithout("ratelimit") { return }
    let clock = FhClock()
    let f = RatelimitFeature()
    let h = Fh.make(nil, (f, vm(
      ("rate", .int(1)), ("burst", .int(2)),
      ("now", .nat(clock.now)), ("sleep", .nat(clock.sleep)))))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.throttled, 1)
    XCTAssertTrue(clock.t > 0, "expected the clock to advance while throttled")
  }

  func testBurstDefaultsToRateAndRefills() {
    if Fh.skipWithout("ratelimit") { return }
    let clock = FhClock()
    let f = RatelimitFeature()
    let h = Fh.make(nil, (f, vm(
      ("rate", .int(2)), ("now", .nat(clock.now)), ("sleep", .nat(clock.sleep)))))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "load"))
    clock.advance(1000)
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.throttled, 0)
  }

  func testInactiveDoesNotWrap() {
    if Fh.skipWithout("ratelimit") { return }
    let f = RatelimitFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok)
    XCTAssertEqual(f.throttled, 0)
  }
}

// --- cancel ------------------------------------------------------------------

// A cancelled signal ends each wait at once, and the call fails as
// request_aborted.
final class FeatureCancelTest: XCTestCase {
  private func cancelling(_ ms: Double) -> VMap {
    let at = Date().addingTimeInterval(ms / 1000.0)
    return vm(("signal", .nat({ Date() >= at } as () -> Bool)))
  }

  private func aborted(_ res: FhOpResult, _ started: Date) {
    XCTAssertFalse(res.ok, "a cancelled call succeeded")
    XCTAssertEqual(Fh.errCode(res.err), "request_aborted")
    XCTAssertLessThan(Date().timeIntervalSince(started), 5.0)
  }

  func testCancelEndsTheRetryBackoff() {
    if Fh.skipWithout("retry") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(503, .noval, nil) }
    let h = Fh.make(rec.fetch, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(20000)),
      ("maxDelay", .int(20000)), ("jitter", .bool(false)))))
    let started = Date()
    aborted(h.op(FhOpSpec(op: "load", ctrl: cancelling(50))), started)
    XCTAssertEqual(rec.calls.count, 1)
  }

  func testCancelEndsTheNetsimLatency() {
    if Fh.skipWithout("netsim") { return }
    let h = Fh.make(nil, (NetsimFeature(), vm(("latency", .int(20000)))))
    let started = Date()
    aborted(h.op(FhOpSpec(op: "load", ctrl: cancelling(50))), started)
  }

  func testCancelEndsTheRatelimitWait() {
    if Fh.skipWithout("ratelimit") { return }
    let h = Fh.make(nil, (RatelimitFeature(), vm(("rate", .double(0.05)), ("burst", .int(1)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok)
    let started = Date()
    aborted(h.op(FhOpSpec(op: "load", ctrl: cancelling(50))), started)
  }

  func testCancelEndsTheTimeoutWait() {
    if Fh.skipWithout("timeout") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Thread.sleep(forTimeInterval: 3); return Fh.response(200, .noval, nil) }
    let h = Fh.make(rec.fetch, (TimeoutFeature(), vm(("ms", .int(20000)))))
    let started = Date()
    aborted(h.op(FhOpSpec(op: "load", ctrl: cancelling(50))), started)
    XCTAssertLessThan(Date().timeIntervalSince(started), 2.0)
  }
}

// --- cache -------------------------------------------------------------------

final class FeatureCacheTest: XCTestCase {
  func testServesRepeatedReadFromCache() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, vm(("ttl", .int(10000)))))
    let a = h.op(FhOpSpec(op: "load", path: "/w/1"))
    let b = h.op(FhOpSpec(op: "load", path: "/w/1"))
    XCTAssertEqual(rec.calls.count, 1)
    XCTAssertTrue(SdkRunner.deepEqual(a.data, b.data), "expected identical cached data")
    XCTAssertEqual(f.hit, 1)
  }

  func testDoesNotCacheNonGet() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (CacheFeature(), nil))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    XCTAssertEqual(rec.calls.count, 2)
  }

  func testDoesNotCacheNon2xx() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(500, .noval, nil) }
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, nil))
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    XCTAssertEqual(rec.calls.count, 2)
    XCTAssertEqual(f.bypass, 2)
  }

  func testRefetchesAfterTtl() {
    if Fh.skipWithout("cache") { return }
    let clock = FhClock()
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(1000)), ("now", .nat(clock.now)))))
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    clock.advance(1500)
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    XCTAssertEqual(rec.calls.count, 2)
  }

  func testEvictsOldestPastMax() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)), ("max", .int(1)))))
    _ = h.op(FhOpSpec(op: "load", path: "/a"))
    _ = h.op(FhOpSpec(op: "load", path: "/b"))
    _ = h.op(FhOpSpec(op: "load", path: "/a"))
    XCTAssertEqual(rec.calls.count, 3)
  }

  func testBodyOfAnotherTypeThanJsonPassesByUnread() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    var sent: [VMap?] = []
    rec.reply = { _, _ in
      let res = Fh.response(200, .noval, vm(("content-type", .string("audio/wav"))))
      res.asMap?.entries["body"] = .string("RIFF")
      sent.append(res.asMap?.entries["headers"]?.asMap)
      return res
    }
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, nil))
    let a = h.op(FhOpSpec(op: "load", path: "/w/1/audio"))
    let b = h.op(FhOpSpec(op: "load", path: "/w/1/audio"))
    XCTAssertEqual(rec.calls.count, 2, "the body was stored")
    XCTAssertTrue(a.ctx?.response?.headers.asMap === sent[0],
      "the cache handed on a copy it had read")
    XCTAssertTrue(sent.count == 2 && b.ctx?.response?.headers.asMap === sent[1])
    XCTAssertEqual(f.bypass, 2)
  }

  // The answer a replay stands in for, its body unread, is let go once; one
  // read by its json or its text, or passed by unread for another type, is not.
  func testAnAnswerTheReplayStandsInForItsBodyUnreadIsLetGoOnce() {
    if Fh.skipWithout("cache") { return }
    var shapes: [String: Int] = [:]
    for shape in [
      "no reader", "a null body", "read by its json", "read by its text", "another type than JSON",
    ] {
      let held = FhLetGo()
      let rec = FhRecorder()
      rec.reply = { _, _ in
        let res = held.held(200)
        let m = res.asMap!
        if "a null body" == shape {
          m.entries["body"] = .null
          return res
        }
        if "read by its json" != shape {
          m.entries.removeValue(forKey: "json")
        }
        if "read by its text" == shape {
          m.entries["body"] = .string("{}")
        } else if "read by its json" != shape {
          m.entries.removeValue(forKey: "body")
          let reader: () throws -> Data? = { nil }
          m.entries["stream"] = .nat(reader)
        }
        if "another type than JSON" == shape {
          m.entries["headers"] = .map(vm(("content-type", .string("audio/wav"))))
        }
        return res
      }
      let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)))))
      _ = h.op(FhOpSpec(op: "load", path: "/w/1"))
      shapes[shape] = held.count
    }
    XCTAssertEqual(shapes, [
      "no reader": 1, "a null body": 1, "read by its json": 0, "read by its text": 0,
      "another type than JSON": 0,
    ])
  }

  func testInactiveDoesNotWrap() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (CacheFeature(), vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load", path: "/x"))
    _ = h.op(FhOpSpec(op: "load", path: "/x"))
    XCTAssertEqual(rec.calls.count, 2)
  }

  private func shown(_ data: Value) -> String { jsonify(data, indent: 0) }

  // Changes an answer where a later one would show it: at its top and below it.
  private func change(_ data: Value) {
    let seen = data.asMap
    seen?.entries["list"]?.asList?.items[1].asMap?.entries["deep"] = .string("changed")
    seen?.entries["id"] = .string("changed")
  }

  private func readBody(_ res: Value) -> Value {
    guard let read = gp(res, "json").asNative as? NativeCall0 else { return .noval }
    return read()
  }

  func testEachAnswerHasABodyOfItsOwn() {
    if Fh.skipWithout("cache") { return }
    let text = "{\"id\":\"w1\",\"list\":[1,{\"deep\":true}],\"whole\":3,\"part\":1.5,"
      + "\"none\":null,\"empty\":[],\"bare\":{}}"
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.texted(text) }
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, vm(("ttl", .int(10000)))))
    let load = { () -> FhOpResult in h.op(FhOpSpec(op: "load", path: "/w/1")) }
    let miss = load()
    let hit = load()
    for answer in [miss, hit] {
      XCTAssertEqual(shown(answer.data), text)
      change(answer.data)
      XCTAssertEqual(shown(load().data), text)
    }
    XCTAssertEqual(rec.calls.count, 1)
    XCTAssertEqual(hit.ctx?.response?.body.asString, text)
    // An entry counts the values it holds beside its text.
    XCTAssertEqual(f.size, text.utf8.count)
  }

  func testAByteOrderMarkStaysInTheTextAlone() {
    if Fh.skipWithout("cache") { return }
    let text = "\u{FEFF}{\"id\":\"w1\"}"
    let rec = FhRecorder()
    rec.reply = { _, _ in
      let res = Fh.texted("{\"id\":\"w1\"}")
      res.asMap?.entries["body"] = .string(text)
      return res
    }
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, vm(("ttl", .int(10000)))))
    for _ in 0..<2 {
      let answer = h.op(FhOpSpec(op: "load", path: "/w/1"))
      XCTAssertEqual(shown(answer.data), "{\"id\":\"w1\"}")
      XCTAssertEqual(answer.ctx?.response?.body.asString, text)
    }
    XCTAssertEqual(rec.calls.count, 1)
    XCTAssertEqual(f.size, text.utf8.count)
  }

  // Read from its text, each number would be an int.
  func testValuesComeBackAsTheTransportGaveThem() {
    if Fh.skipWithout("cache") { return }
    let made = { () -> Value in
      mapv(("id", .string("w1")), ("moons", .double(3)),
        ("list", .list([.int(1), mapv(("deep", .bool(true)))])))
    }
    let want = shown(made())
    for text in ["not-used", "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}"] {
      let seed = made()
      let rec = FhRecorder()
      rec.reply = { _, _ in
        let res = Fh.response(200, seed, nil)
        res.asMap?.entries["body"] = .string(text)
        return res
      }
      let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)))))
      let load = { () -> Value in h.op(FhOpSpec(op: "load", path: "/w/1")).data }
      for _ in 0..<2 {
        let seen = load()
        XCTAssertEqual(shown(seen), want)
        XCTAssertTrue(gp(seen, "moons").isDouble, "a number changed its kind, beside " + text)
        change(seen)
        XCTAssertEqual(shown(seed), want, "a change reached the transport's own value")
      }
      seed.asMap?.entries["id"] = .string("theirs")
      XCTAssertEqual(shown(load()), want, "the entry holds the transport's own value")
      XCTAssertEqual(rec.calls.count, 1)
    }
  }

  // The text is no JSON, so that a reading of it shows.
  func testAMissTakesTheValueTheTransportReadAndReadsNoText() {
    if Fh.skipWithout("cache") { return }
    let value = vm(("id", .string("w1")))
    let server: FetcherFunc = { _, _, _ in
      let res = Fh.response(200, .noval, nil)
      Response.TextJson.set(res.asMap!, "unread", .map(value))
      return res
    }
    for timed in [false, true] {
      if timed && Fh.skipWithout("timeout") { return }
      let f = CacheFeature()
      let cache: (BaseFeature, VMap?) = (f, vm(("ttl", .int(10000))))
      let h = timed
        ? Fh.make(server, (TimeoutFeature(), vm(("ms", .int(10000)))), cache) : Fh.make(server, cache)
      let data = h.op(FhOpSpec(op: "load", path: "/w/1")).data
      XCTAssertTrue(value === data.asMap, "timeout \(timed): the value was copied")
      XCTAssertEqual(f.size, 6, "timeout \(timed): the entry is the text alone")
    }
  }

  func testKeepsWhatAWrapperBeneathItChanged() {
    if Fh.skipWithout("cache") { return }
    let ours = "{\"id\":\"w1\",\"name\":\"ours\"}"
    for how in ["in place", "its own json", "in place, once read"] {
      let rec = FhRecorder()
      rec.reply = { _, _ in
        let res = Fh.texted("{\"id\":\"w1\",\"name\":\"theirs\"}")
        let theirs = Value.map(VMap(res.asMap!.entries))
        let renamed = { () -> Value in
          let data = self.readBody(theirs)
          data.asMap?.entries["name"] = .string("ours")
          return data
        }
        if "in place" == how {
          _ = renamed()
        } else {
          let own: NativeCall0 = "its own json" == how ? { (try? readJson(ours)) ?? .noval } : renamed
          res.asMap?.entries["json"] = .nat(own)
        }
        return res
      }
      let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)))))
      for _ in 0..<2 {
        XCTAssertEqual(shown(h.op(FhOpSpec(op: "load", path: "/w/1")).data), ours, how)
      }
      XCTAssertEqual(rec.calls.count, 1, how)
    }
  }

  func testHandsOnUnreadWhatItWillNotStore() throws {
    if Fh.skipWithout("cache") { return }
    let over = String(repeating: "x", count: 99)
    let cases: [(what: String, res: Value, reads: Int)] = [
      ("a text over the bound", Fh.texted("\"" + over + "\""), 0),
      ("no lifetime", Fh.texted("\"x\"", vm(("cache-control", .string("no-store")))), 0),
      // How long values are shows only once they are read.
      ("values over the bound", Fh.response(200, .string(over), nil), 1),
    ]
    for (what, res, reads) in cases {
      let want = readBody(res)
      var seen = 0
      let counted: NativeCall0 = {
        seen += 1
        return want
      }
      res.asMap?.entries["json"] = .nat(counted)
      let f = CacheFeature()
      let server: FetcherFunc = { _, _, _ in res }
      let h = Fh.make(server, (f, vm(("ttl", .int(10000)), ("size", .map(vm(("max", .int(100))))))))
      let answer = try h.utility.fetcher(
        h.rootctx, "http://api.test/w/1", vm(("method", .string("GET"))))
      XCTAssertEqual(seen, reads, what)
      XCTAssertEqual(readBody(answer), want, what)
      XCTAssertEqual(f.bypass, 1, what)
      XCTAssertEqual(f.size, 0, what)
    }
  }

  func testTheAnswerOfAPointThatHandsOutALinkToAFileIsAskedForEachTime() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    rec.reply = { n, _ in Fh.texted("{\"url\":\"https://files.example.test/e1?sig=\(n)\"}") }
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, nil))
    let link = mapv(("url", .string("url")), ("slot", .string("audio")), ("dir", .string("read")))
    let linked = vm(("links", .list([link])))
    for n in 1...2 {
      let answer = h.op(FhOpSpec(op: "load", path: "/episode/e1/audio-link", point: linked))
      XCTAssertEqual(gp(answer.data, "url").asString, "https://files.example.test/e1?sig=\(n)")
    }
    XCTAssertEqual([f.bypass, f.size], [2, 0], "a link was stored")

    // Another point's answer is stored as before.
    for _ in 1...2 {
      _ = h.op(FhOpSpec(op: "load", path: "/episode/e1/audio-link", point: VMap()))
    }
    XCTAssertEqual(rec.calls.count, 3)
  }

  func testAMaxOfZeroOrBelowStoresNothing() {
    if Fh.skipWithout("cache") { return }
    for max in [0, -1] {
      var calls = 0
      let server: FetcherFunc = { _, _, _ in
        calls += 1
        return Fh.texted("\"\(calls)\"")
      }
      let f = CacheFeature()
      let h = Fh.make(server, (f, vm(("max", .int(Int64(max))))))
      for read in ["1", "2"] {
        XCTAssertEqual(h.op(FhOpSpec(op: "load")).data, .string(read), "max \(max)")
      }
      XCTAssertEqual([f.hit, f.miss, f.bypass, f.size], [0, 0, 2, 0], "max \(max)")
    }
  }

  func testBoundsTheTextOfTheStore() {
    if Fh.skipWithout("cache") { return }
    let sizes = ["/a": 40, "/b": 40, "/c": 40, "/large": 90, "/over": 101]
    var calls = 0
    let server: FetcherFunc = { _, url, _ in
      calls += 1
      let size = sizes[String(url.dropFirst("http://api.test".count))] ?? 2
      return Fh.texted("\"" + String(repeating: "x", count: size - 2) + "\"")
    }
    let f = CacheFeature()
    let h = Fh.make(server, (f, vm(("ttl", .int(10000)), ("size", .map(vm(("max", .int(100))))))))
    let steps: [(path: String, calls: Int, size: Int)] = [
      ("/a", 1, 40), ("/b", 2, 80),
      // The oldest goes, and the two newest stay.
      ("/c", 3, 80), ("/b", 3, 80), ("/c", 3, 80),
      // Longer than the bound by itself: handed on whole, and nothing goes.
      ("/over", 4, 80), ("/b", 4, 80),
      ("/large", 5, 90), ("/large", 5, 90), ("/b", 6, 40),
    ]
    for (path, wanted, size) in steps {
      let data = h.op(FhOpSpec(op: "load", path: path)).data.asString ?? ""
      XCTAssertEqual(data.count + 2, sizes[path], path)
      XCTAssertEqual(calls, wanted, path)
      XCTAssertEqual(f.size, size, path)
    }
    XCTAssertEqual(f.bypass, 1)
  }

  func testAnEntryGivesItsTextBack() {
    if Fh.skipWithout("cache") { return }
    let clock = FhClock()
    let rec = FhRecorder()
    rec.reply = { n, _ in
      n == 9 ? Fh.response(500, .noval, nil) : Fh.texted("\"" + String(n) + "\"")
    }
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, vm(
      ("ttl", .int(10000)), ("max", .int(2)), ("now", .nat(clock.now)))))
    let steps: [(op: String, path: String, wait: Int, size: Int)] = [
      ("load", "/a", 0, 3),
      ("load", "/a", 20000, 3),  // replaces the expired one
      ("load", "/b", 0, 6),
      ("load", "/c", 0, 6),  // evicts /a
      ("update", "/b", 0, 3),
      ("update", "/c", 0, 0),
      ("load", "/d", 0, 3),
      ("load", "/e", 20000, 6),
      ("load", "/d", 0, 3),  // expired, and the read then failed
    ]
    for (op, path, wait, size) in steps {
      clock.advance(wait)
      _ = h.op(FhOpSpec(op: op, path: path))
      XCTAssertEqual(f.size, size, op + " " + path)
    }
  }

  func testKeysOnRequestHeaders() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)))))
    _ = h.op(FhOpSpec(op: "load", path: "/w/1", headers: vm(("x-tenant", .string("tenant-a")))))
    _ = h.op(FhOpSpec(op: "load", path: "/w/1", headers: vm(("X-Tenant", .string("tenant-b")))))
    XCTAssertEqual(rec.calls.count, 2, "a second tenant was served the first tenant's entry")
    _ = h.op(FhOpSpec(op: "load", path: "/w/1", headers: vm(("x-tenant", .string("tenant-b")))))
    XCTAssertEqual(rec.calls.count, 2, "the same headers did not share an entry")
  }

  func testAHeaderWrittenAnewForEachCallStaysOutOfTheKey() {
    if Fh.skipWithout("cache", "clienttrack", "telemetry") { return }
    // Each writer, under names of its own as well, and a header of the caller's.
    let cases: [(BaseFeature, VMap, String)] = [
      (ClienttrackFeature(), vm(), "X-Client-Id"),
      (ClienttrackFeature(), vm(("request", .string("X-Call"))), "X-Request-Id"),
      (TelemetryFeature(), vm(), "X-Mine"),
      (TelemetryFeature(),
       vm(("trace", .string("X-A")), ("span", .string("X-B")), ("parent", .string("X-C"))),
       "traceparent"),
    ]
    for (writer, names, own) in cases {
      let rec = FhRecorder()
      let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)))),
                      (writer, vm(("headers", .map(names)))))
      var sent: [Int] = []
      for mine in ["", "", "a", "b", "b"] {
        let headers = VMap()
        if "" != mine { headers.entries[own] = .string(mine) }
        _ = h.op(FhOpSpec(op: "load", path: "/w/1", headers: headers))
        sent.append(rec.calls.count)
      }
      XCTAssertEqual(sent, [1, 1, 2, 3, 3], "beside " + own)
    }
  }

  func testIdempotencyKeysKeepTwoEqualWritesApart() {
    if Fh.skipWithout("cache", "idempotency") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch,
                    (CacheFeature(), vm(("methods", .list(VList([.string("GET"), .string("POST")]))))),
                    (IdempotencyFeature(), nil))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    XCTAssertEqual(rec.calls.count, 2, "the second write was served from the cache")
  }

  func testAWriteDropsItsCollection() {
    if Fh.skipWithout("cache") { return }
    let rec = FhRecorder()
    let f = CacheFeature()
    let h = Fh.make(rec.fetch, (f, vm(("ttl", .int(10000)))))
    let paths = ["/w/1", "/w", "/w/1/part", "/other/1", "/w/2"]
    for p in paths { _ = h.op(FhOpSpec(op: "load", path: p)) }
    _ = h.op(FhOpSpec(op: "update", method: "PUT", path: "/w/1"))
    for p in paths { _ = h.op(FhOpSpec(op: "load", path: p)) }
    XCTAssertEqual(rec.calls.count, 9)
    XCTAssertEqual(f.hit, 2)
  }

  func testCacheControlPreventsStoring() {
    if Fh.skipWithout("cache") { return }
    for control in ["no-store", "private", "No-Cache", "max-age=60, private"] {
      let rec = FhRecorder()
      rec.reply = { _, _ in
        Fh.response(200, mapv(("ok", .bool(true))), vm(("Cache-Control", .string(control))))
      }
      let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)))))
      _ = h.op(FhOpSpec(op: "load", path: "/w"))
      _ = h.op(FhOpSpec(op: "load", path: "/w"))
      XCTAssertEqual(rec.calls.count, 2, control + " was stored")
    }
  }

  func testMaxAgeCapsTheTtl() {
    if Fh.skipWithout("cache") { return }
    let clock = FhClock()
    let rec = FhRecorder()
    rec.reply = { _, _ in
      Fh.response(200, mapv(("ok", .bool(true))), vm(("cache-control", .string("max-age=1"))))
    }
    let h = Fh.make(rec.fetch, (CacheFeature(), vm(("ttl", .int(10000)), ("now", .nat(clock.now)))))
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    clock.advance(500)
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    XCTAssertEqual(rec.calls.count, 1, "expected a hit inside max-age")
    clock.advance(600)
    _ = h.op(FhOpSpec(op: "load", path: "/w"))
    XCTAssertEqual(rec.calls.count, 2, "expected max-age=1 to expire the entry before the ttl")
  }
}

// --- idempotency -------------------------------------------------------------

final class FeatureIdempotencyTest: XCTestCase {
  func testAddsKeyToMutatingOps() {
    if Fh.skipWithout("idempotency") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (IdempotencyFeature(), nil))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    XCTAssertNotNil(rec.headers(0).entries["Idempotency-Key"], "expected Idempotency-Key on create")
  }

  func testAddsKeyByHttpMethod() {
    if Fh.skipWithout("idempotency") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (IdempotencyFeature(), nil))
    _ = h.op(FhOpSpec(op: "act", method: "PUT", path: "/w"))
    XCTAssertNotNil(rec.headers(0).entries["Idempotency-Key"], "expected Idempotency-Key on PUT")
  }

  func testLeavesReadsUntouched() {
    if Fh.skipWithout("idempotency") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (IdempotencyFeature(), nil))
    _ = h.op(FhOpSpec(op: "load", path: "/w/1"))
    XCTAssertNil(rec.headers(0).entries["Idempotency-Key"], "expected no key on load")
  }

  func testPreservesCallerKeyCustomHeader() {
    if Fh.skipWithout("idempotency") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (IdempotencyFeature(), vm(("header", .string("X-Idem")))))
    _ = h.op(FhOpSpec(op: "create", path: "/w", headers: vm(("X-Idem", .string("caller-1")))))
    XCTAssertEqual(rec.headers(0).entries["X-Idem"], .string("caller-1"))
  }

  func testInjectedKeygen() {
    if Fh.skipWithout("idempotency") { return }
    let rec = FhRecorder()
    let f = IdempotencyFeature()
    let keygen: () -> String = { "K1" }
    let h = Fh.make(rec.fetch, (f, vm(("keygen", .nat(keygen)))))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    XCTAssertEqual(rec.headers(0).entries["Idempotency-Key"], .string("K1"))
    XCTAssertEqual(f.last, "K1")
    XCTAssertEqual(f.issued, 1)
  }

  func testInactiveIsNoop() {
    if Fh.skipWithout("idempotency") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (IdempotencyFeature(), vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "create", path: "/w"))
    XCTAssertNil(rec.headers(0).entries["Idempotency-Key"], "inactive must not add a key")
  }
}

// --- rbac --------------------------------------------------------------------

final class FeatureRbacTest: XCTestCase {
  func testDeniesBeforeAnyCall() {
    if Fh.skipWithout("rbac") { return }
    let rec = FhRecorder()
    let f = RbacFeature()
    let h = Fh.make(rec.fetch, (f, vm(
      ("rules", .map(vm(("widget.remove", .string("admin"))))),
      ("permissions", .list([])))))
    let res = h.op(FhOpSpec(op: "remove", path: "/w/1"))
    XCTAssertEqual(Fh.errCode(res.err), "rbac_denied")
    XCTAssertEqual(rec.calls.count, 0)
    XCTAssertEqual(f.denied, 1)
  }

  func testAllowsHeldPermission() {
    if Fh.skipWithout("rbac") { return }
    let h = Fh.make(nil, (RbacFeature(), vm(
      ("rules", .map(vm(("widget.remove", .string("admin"))))),
      ("permissions", .list([.string("admin")])))))
    XCTAssertTrue(h.op(FhOpSpec(op: "remove", path: "/w/1")).ok)
  }

  func testOpRuleAndWildcardGrant() {
    if Fh.skipWithout("rbac") { return }
    let h = Fh.make(nil, (RbacFeature(), vm(
      ("rules", .map(vm(("load", .string("read"))))),
      ("permissions", .list([.string("*")])))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok)
  }

  func testDefaultAllowAndDenyTrue() {
    if Fh.skipWithout("rbac") { return }
    let allow = Fh.make(nil, (RbacFeature(), vm(("permissions", .list([])))))
    XCTAssertTrue(allow.op(FhOpSpec(op: "load")).ok, "expected default allow")

    let deny = Fh.make(nil, (RbacFeature(), vm(("deny", .bool(true)), ("permissions", .list([])))))
    XCTAssertEqual(Fh.errCode(deny.op(FhOpSpec(op: "load")).err), "rbac_denied")
  }

  func testInactiveIsNoop() {
    if Fh.skipWithout("rbac") { return }
    let h = Fh.make(nil, (RbacFeature(), vm(("active", .bool(false)), ("deny", .bool(true)))))
    XCTAssertTrue(h.op(FhOpSpec(op: "load")).ok, "inactive rbac must not deny")
  }
}

// --- metrics -----------------------------------------------------------------

final class FeatureMetricsTest: XCTestCase {
  func testCountsOkAndErrPerOp() {
    if Fh.skipWithout("metrics", "netsim") { return }
    let f = MetricsFeature()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("failTimes", .int(1)), ("failStatus", .int(500)))),
      (f, nil))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "list"))
    XCTAssertTrue(f.total.count == 3 && f.total.ok == 2 && f.total.err == 1,
      "expected total 3/2/1, got \(f.total.count)/\(f.total.ok)/\(f.total.err)")
    XCTAssertTrue(f.ops["widget.load"]?.count == 2, "expected widget.load count 2")
  }

  func testInjectedClock() {
    if Fh.skipWithout("metrics") { return }
    let clock = FhClock()
    let f = MetricsFeature()
    let h = Fh.make(nil, (f, vm(("now", .nat(clock.now)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.total.count, 1)
    XCTAssertEqual(f.total.totalMs, 0)
  }

  func testInactiveRecordsNothing() {
    if Fh.skipWithout("metrics") { return }
    let f = MetricsFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.total.count, 0)
  }
}

// --- sensitive names ---------------------------------------------------------
// clean masks a value by the name of its field, and an operation or an actor is
// no field: a name holding a sensitive word reaches the sink in full.

final class FeatureSensitiveNamesTest: XCTestCase {
  func testMetricsSinkGetsTheCountersOfEachSuchOperation() {
    if Fh.skipWithout("metrics") { return }
    var seen: [VMap] = []
    let sink: (VMap) -> Void = { seen.append($0) }
    let f = MetricsFeature()
    let h = Fh.make(nil, (f, vm(("sink", .nat(sink)))))
    _ = h.op(FhOpSpec(entity: "api_key_scope", op: "list"))
    _ = h.op(FhOpSpec(entity: "token", op: "load"))
    XCTAssertEqual(seen.count, 2)
    let ops = seen.last?.entries["ops"]?.asMap
    XCTAssertEqual(ops?.entries["api_key_scope.list"]?.asMap?.entries["count"], .int(1))
    XCTAssertEqual(ops?.entries["token.load"]?.asMap?.entries["count"], .int(1))
    XCTAssertEqual(seen.last?.entries["total"]?.asMap?.entries["count"], .int(2))
  }

  func testCostSinkGetsEachSuchActorAndOperation() {
    if Fh.skipWithout("cost") { return }
    var sunk: [CostRecord] = []
    let sink: (CostRecord) -> Void = { sunk.append($0) }
    let f = CostFeature()
    let h = Fh.make(nil, (f, vm(("unit", .int(1)), ("sink", .nat(sink)))))
    _ = h.op(FhOpSpec(entity: "api_key_scope", op: "list", ctrl: vm(("actor", .string("token-bot")))))
    XCTAssertEqual(sunk.first?.entity, "api_key_scope")
    XCTAssertEqual(sunk.first?.actor, "token-bot")
    XCTAssertEqual(f.ops["api_key_scope.list"]?.calls, 1)
    XCTAssertEqual(f.ops["api_key_scope.list"]?.amount, 1)
    XCTAssertEqual(f.actors["token-bot"]?.calls, 1)
    XCTAssertEqual(f.actors["token-bot"]?.amount, 1)
  }
}

// --- telemetry ---------------------------------------------------------------

final class FeatureTelemetryTest: XCTestCase {
  func testKeepsTheLastMaxSpans() {
    if Fh.skipWithout("telemetry") { return }
    for (records, kept, max) in FhMax.cases {
      var exported = 0
      let exporter: (VMap) -> Void = { _ in exported += 1 }
      let f = TelemetryFeature()
      let h = Fh.make(nil, (f, FhMax.with(max, vm(("exporter", .nat(exporter))))))
      for n in 1...records { _ = h.op(FhOpSpec(entity: "w" + String(n), op: "load")) }
      XCTAssertEqual(exported, records)
      XCTAssertEqual(f.spans.count, kept)
      XCTAssertEqual(f.activeSpans, 0)
      XCTAssertEqual(FhMax.oldest(f.spans, "name"), 0 < kept ? .string("w2.load") : .noval)
    }
  }

  func testOpensSpansAndPropagatesHeaders() {
    if Fh.skipWithout("telemetry") { return }
    let rec = FhRecorder()
    var exported: [VMap] = []
    let exporter: (VMap) -> Void = { exported.append($0) }
    let f = TelemetryFeature()
    let h = Fh.make(rec.fetch, (f, vm(("exporter", .nat(exporter)))))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(res.ok, "expected success")
    XCTAssertTrue(f.spans.count == 1 && exported.count == 1,
      "expected 1 span + 1 export, got \(f.spans.count)/\(exported.count)")
    let sent = rec.headers(0)
    XCTAssertEqual(f.spans[0].entries["traceId"], sent.entries["X-Trace-Id"])
    let traceparent = sent.entries["traceparent"]?.asString ?? ""
    XCTAssertTrue(SdkRunner.matchString("/^00-.+-.+-01$/", traceparent), "traceparent: \(traceparent)")
  }

  func testRecordsFailedSpan() {
    if Fh.skipWithout("telemetry", "netsim") { return }
    let f = TelemetryFeature()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("failTimes", .int(1)), ("failStatus", .int(500)))),
      (f, nil))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(f.spans.count == 1 && f.spans[0].entries["ok"] == .bool(false), "expected 1 failed span")
  }

  func testInjectedIdgenAndClock() {
    if Fh.skipWithout("telemetry") { return }
    let clock = FhClock()
    let f = TelemetryFeature()
    let idgen: (String) -> String = { kind in kind + "-X" }
    let h = Fh.make(nil, (f, vm(("idgen", .nat(idgen)), ("now", .nat(clock.now)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.spans[0].entries["traceId"], .string("trace-X"))
    XCTAssertEqual(f.spans[0].entries["durationMs"], .int(0))
  }

  func testInactiveRecordsNothing() {
    if Fh.skipWithout("telemetry") { return }
    let f = TelemetryFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.spans.count, 0)
  }
}

// --- debug -------------------------------------------------------------------

final class FeatureDebugTest: XCTestCase {
  func testAMaxOfZeroOrBelowKeepsNothing() {
    if Fh.skipWithout("debug") { return }
    for max in [0, -1] {
      var seen = 0
      let onEntry: (VMap) -> Void = { _ in seen += 1 }
      let f = DebugFeature()
      let h = Fh.make(nil, (f, vm(("max", .int(Int64(max))), ("onEntry", .nat(onEntry)))))
      _ = h.op(FhOpSpec(op: "load"))
      _ = h.op(FhOpSpec(op: "list"))
      XCTAssertEqual([f.entries.count, seen], [0, 2], "max \(max)")
    }
  }

  func testRedactsAndHonoursOnentryMax() {
    if Fh.skipWithout("debug") { return }
    var seen: [VMap] = []
    let onEntry: (VMap) -> Void = { seen.append($0) }
    let f = DebugFeature()
    let h = Fh.make(nil, (f, vm(("max", .int(1)), ("onEntry", .nat(onEntry)))))
    _ = h.op(FhOpSpec(op: "load", headers: vm(("authorization", .string("Bearer secret")))))
    _ = h.op(FhOpSpec(op: "list"))
    XCTAssertEqual(f.entries.count, 1)
    XCTAssertEqual(seen.count, 2)
    let headers = seen[0].entries["headers"]?.asMap
    XCTAssertEqual(headers?.entries["authorization"], .string("[redacted]"))
  }

  func testCapturesFailures() {
    if Fh.skipWithout("debug", "netsim") { return }
    let f = DebugFeature()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("failTimes", .int(1)), ("failStatus", .int(500)))),
      (f, nil))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertTrue(f.entries.count == 1 && f.entries[0].entries["ok"] == .bool(false), "expected 1 failed entry")
  }

  func testInjectedClockAndCustomRedact() {
    if Fh.skipWithout("debug") { return }
    let clock = FhClock()
    let f = DebugFeature()
    let h = Fh.make(nil, (f, vm(("now", .nat(clock.now)), ("redact", .list([.string("x-secret")])))))
    _ = h.op(FhOpSpec(op: "load", headers: vm(("x-secret", .string("hide")), ("x-ok", .string("show")))))
    let headers = f.entries[0].entries["headers"]?.asMap
    XCTAssertEqual(headers?.entries["x-secret"], .string("[redacted]"))
    XCTAssertEqual(headers?.entries["x-ok"], .string("show"))
  }

  func testInactiveRecordsNothing() {
    if Fh.skipWithout("debug") { return }
    let f = DebugFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.entries.count, 0)
  }

  func testTraceOffByDefaultAndOnRecordsContextSpecFetchdef() {
    if Fh.skipWithout("debug") { return }
    let off = DebugFeature()
    _ = Fh.make(nil, (off, nil)).op(FhOpSpec(op: "load"))
    XCTAssertNil(off.entries[0].entries["trace"], "expected no trace by default")

    let f = DebugFeature()
    let h = Fh.make(nil, (f, vm(("trace", .bool(true)))))
    _ = h.op(FhOpSpec(op: "create", query: vm(("q", .string("x"))),
      headers: vm(("authorization", .string("Bearer secret")), ("x-plain", .string("kept"))),
      body: .map(vm(("name", .string("w1")))),
      reqdata: vm(("name", .string("w1")))))
    let trace = f.entries[0].entries["trace"]?.asMap
    let context = trace?.entries["context"]?.asMap
    let spec = trace?.entries["spec"]?.asMap
    let fetchdef = trace?.entries["fetchdef"]?.asMap
    XCTAssertEqual(context?.entries["op"], .string("create"))
    XCTAssertEqual(context?.entries["reqdata"]?.asList?.items, [Value.string("name")])
    XCTAssertEqual(spec?.entries["method"], .string("POST"))
    XCTAssertEqual(spec?.entries["query"]?.asMap?.entries["q"], .string("x"))
    XCTAssertEqual(spec?.entries["body"]?.asMap?.entries["name"], .string("w1"))
    XCTAssertEqual(spec?.entries["headers"]?.asMap?.entries["authorization"], .string("[redacted]"))
    XCTAssertEqual(fetchdef?.entries["method"], .string("POST"))
    XCTAssertTrue((fetchdef?.entries["url"]?.asString ?? "").contains("q=x"))
    XCTAssertEqual(fetchdef?.entries["headers"]?.asMap?.entries["x-plain"], .string("kept"))
  }

  func testTraceKeepsTheBodySizeNeverASensitiveField() {
    if Fh.skipWithout("debug") { return }
    let field = "CANARY-PW-j4k8m2n6p0"
    var seen: [VMap] = []
    let onEntry: (VMap) -> Void = { seen.append($0) }
    let rec = FhRecorder()
    let f = DebugFeature()
    let h = Fh.make(rec.fetch, (f, vm(("trace", .bool(true)), ("onEntry", .nat(onEntry)))))
    let data = vm(("name", .string("w1")), ("password", .string(field)))
    _ = h.op(FhOpSpec(op: "create", body: .map(data), reqdata: data))
    let sent = rec.fetchdef(0).entries["body"]?.asString ?? ""
    XCTAssertTrue(sent.contains(field), "expected the transport to be handed the field, got \(sent)")
    for out in [f.entries, seen] {
      let text = jsonify(.list(out.map { Value.map($0) }), indent: 0)
      XCTAssertTrue(text.contains("fetchdef"), "the trace recorded nothing: \(text)")
      XCTAssertFalse(text.contains(field), "the field left the trace: \(text)")
    }
    let fetchdef = f.entries[0].entries["trace"]?.asMap?.entries["fetchdef"]?.asMap
    XCTAssertEqual(fetchdef?.entries["bodySize"], .int(Int64(sent.count)))
    XCTAssertNil(fetchdef?.entries["body"], "expected no body in the fetch definition")
  }
}

// --- audit -------------------------------------------------------------------

final class FeatureAuditTest: XCTestCase {
  func testAMaxOfZeroOrBelowKeepsNothing() {
    if Fh.skipWithout("audit") { return }
    for max in [0, -1] {
      var sunk = 0
      let sink: (VMap) -> Void = { _ in sunk += 1 }
      let f = AuditFeature()
      let h = Fh.make(nil, (f, vm(("max", .int(Int64(max))), ("sink", .nat(sink)))))
      _ = h.op(FhOpSpec(op: "load"))
      _ = h.op(FhOpSpec(op: "list"))
      XCTAssertEqual([f.records.count, sunk], [0, 2], "max \(max)")
    }
  }

  func testOneRecordPerOpSinkActor() {
    if Fh.skipWithout("audit", "netsim") { return }
    var sunk: [VMap] = []
    let sink: (VMap) -> Void = { sunk.append($0) }
    let f = AuditFeature()
    let h = Fh.make(nil,
      (NetsimFeature(), vm(("failTimes", .int(1)), ("failStatus", .int(500)))),
      (f, vm(("actor", .string("svc")), ("max", .int(5)), ("sink", .nat(sink)))))
    _ = h.op(FhOpSpec(op: "remove", path: "/w/1"))
    _ = h.op(FhOpSpec(op: "load", ctrl: vm(("actor", .string("per-call")))))
    XCTAssertEqual(f.records.count, 2)
    XCTAssertEqual(f.records[0].entries["outcome"], .string("error"))
    XCTAssertEqual(f.records[0].entries["actor"], .string("svc"))
    XCTAssertEqual(f.records[1].entries["actor"], .string("per-call"))
    XCTAssertEqual(sunk.count, 2)
  }

  func testDefaultActorAnonymous() {
    if Fh.skipWithout("audit") { return }
    let f = AuditFeature()
    let h = Fh.make(nil, (f, nil))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.records[0].entries["actor"], .string("anonymous"))
  }

  func testInjectedClock() {
    if Fh.skipWithout("audit") { return }
    let f = AuditFeature()
    let nowFn: () -> Int64 = { 42 }
    let h = Fh.make(nil, (f, vm(("now", .nat(nowFn)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.records[0].entries["ts"], .int(42))
  }

  func testInactiveRecordsNothing() {
    if Fh.skipWithout("audit") { return }
    let f = AuditFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(f.records.count, 0)
  }
}

// --- action keys -------------------------------------------------------------

private let actionSecret = "ACTION-SECRET-q7w8e9r0"
private let actionMask = "[redacted]"

// A custom action is `$action` in the request argument, and its keys name it:
// `<entity>.<op>:<action>`, most specific first.

final class FeatureActionKeysTest: XCTestCase {
  private func audioArg() -> VMap { vm(("$action", .string("audio")), ("id", .string("e1"))) }
  private func recordArg() -> VMap { vm(("id", .string("e1"))) }

  private func load(_ h: FhHarness, _ reqmatch: VMap) -> FhOpResult {
    h.op(FhOpSpec(entity: "episode", op: "load", reqmatch: reqmatch))
  }

  private func audioRules() -> Value {
    .map(vm(("episode.load", .string("read")), ("episode.load:audio", .string("audio"))))
  }

  func testRbacRecordGrantedActionRefused() {
    if Fh.skipWithout("rbac") { return }
    let rec = FhRecorder()
    let f = RbacFeature()
    let h = Fh.make(rec.fetch, (f, vm(
      ("rules", audioRules()),
      ("permissions", .list([.string("read")])))))
    XCTAssertTrue(load(h, recordArg()).ok)
    let res = load(h, audioArg())
    XCTAssertEqual(Fh.errCode(res.err), "rbac_denied")
    XCTAssertTrue((res.err as? ProjectNameError)?.message.contains("operation \"load:audio\"") ?? false)
    XCTAssertEqual(rec.calls.count, 1)
    XCTAssertEqual(f.last?.entries["action"], .string("audio"))
  }

  func testRbacActionGrantedRecordRefused() {
    if Fh.skipWithout("rbac") { return }
    let f = RbacFeature()
    let h = Fh.make(nil, (f, vm(
      ("rules", audioRules()),
      ("permissions", .list([.string("audio")])))))
    XCTAssertEqual(Fh.errCode(load(h, recordArg()).err), "rbac_denied")
    XCTAssertNil(f.last?.entries["action"])
    XCTAssertTrue(load(h, audioArg()).ok)
  }

  func testRbacActionFallsBackToItsOperation() {
    if Fh.skipWithout("rbac") { return }
    let h = Fh.make(nil, (RbacFeature(), vm(
      ("rules", .map(vm(("episode.load", .string("read"))))),
      ("permissions", .list([])))))
    XCTAssertEqual(Fh.errCode(load(h, audioArg()).err), "rbac_denied")
  }

  func testRbacDataOpReadsReqdataOnly() {
    if Fh.skipWithout("rbac") { return }
    let h = Fh.make(nil, (RbacFeature(), vm(
      ("rules", .map(vm(("episode.create:upload", .string("write"))))),
      ("permissions", .list([])))))
    let upload = vm(("$action", .string("upload")))
    XCTAssertEqual(Fh.errCode(
      h.op(FhOpSpec(entity: "episode", op: "create", reqdata: upload)).err), "rbac_denied")
    XCTAssertTrue(h.op(FhOpSpec(entity: "episode", op: "create", reqmatch: upload)).ok)
  }

  func testMetricsCountsActionApart() {
    if Fh.skipWithout("metrics") { return }
    let f = MetricsFeature()
    let h = Fh.make(nil, (f, nil))
    _ = load(h, recordArg())
    _ = load(h, audioArg())
    _ = load(h, audioArg())
    XCTAssertEqual(f.total.count, 3)
    XCTAssertEqual(f.ops["episode.load"]?.count, 1)
    XCTAssertEqual(f.ops["episode.load:audio"]?.count, 2)
  }

  func testAuditRecordNamesItsAction() {
    if Fh.skipWithout("audit") { return }
    let f = AuditFeature()
    let h = Fh.make(nil, (f, nil))
    _ = load(h, recordArg())
    _ = load(h, audioArg())
    XCTAssertEqual(f.records.count, 2)
    XCTAssertNil(f.records[0].entries["action"])
    XCTAssertEqual(f.records[0].entries["op"], .string("load"))
    XCTAssertEqual(f.records[1].entries["action"], .string("audio"))
    XCTAssertEqual(f.records[1].entries["op"], .string("load"))
  }

  func testCostPricesActionApart() {
    if Fh.skipWithout("cost") { return }
    var sunk: [CostRecord] = []
    let sink: (CostRecord) -> Void = { sunk.append($0) }
    let f = CostFeature()
    let h = Fh.make(nil, (f, vm(
      ("rates", .map(vm(("episode.load", .int(1)), ("episode.load:audio", .int(5))))),
      ("sink", .nat(sink)))))
    _ = load(h, recordArg())
    _ = load(h, audioArg())
    XCTAssertEqual(f.total.amount, 6)
    XCTAssertEqual(f.ops["episode.load"]?.calls, 1)
    XCTAssertEqual(f.ops["episode.load"]?.amount, 1)
    XCTAssertEqual(f.ops["episode.load:audio"]?.calls, 1)
    XCTAssertEqual(f.ops["episode.load:audio"]?.amount, 5)
    XCTAssertEqual(sunk.count, 2)
    XCTAssertNil(sunk[0].action)
    XCTAssertEqual(sunk[1].action, "audio")
    XCTAssertEqual(f.last?.action, "audio")
  }

  // A caller's action may hold a registered secret: what a consumer reads is
  // cleaned, while the lookup still matches the raw action.
  private func secretOpts() -> VMap { vm(("clean", .map(vm(("values", .list([.string(actionSecret)])))))) }
  private func secretArg() -> VMap { vm(("$action", .string(actionSecret)), ("id", .string("e1"))) }

  func testRbacRecordCleansTheAction() {
    if Fh.skipWithout("rbac") { return }
    let f = RbacFeature()
    let h = Fh.makeWith(secretOpts(), nil, [(f, vm(
      ("rules", .map(vm(("episode.load", .string("read")),
        ("episode.load:" + actionSecret, .string("secret"))))),
      ("permissions", .list([.string("read")]))))])
    XCTAssertEqual(Fh.errCode(load(h, secretArg()).err), "rbac_denied")
    XCTAssertEqual(f.last?.entries["action"], .string(actionMask))
    XCTAssertEqual(f.last?.entries["required"], .string("secret"))
    XCTAssertEqual(f.denied, 1)
  }

  func testMetricsBucketCleansTheAction() {
    if Fh.skipWithout("metrics") { return }
    let f = MetricsFeature()
    let h = Fh.makeWith(secretOpts(), nil, [(f, nil)])
    _ = load(h, secretArg())
    _ = load(h, audioArg())
    XCTAssertFalse(f.ops.keys.contains { $0.contains(actionSecret) })
    XCTAssertEqual(f.ops["episode.load:" + actionMask]?.count, 1)
    XCTAssertEqual(f.ops["episode.load:audio"]?.count, 1)
  }

  func testMetricsBucketKeepsTheActionWithCleanOff() {
    if Fh.skipWithout("metrics") { return }
    let f = MetricsFeature()
    let opts = secretOpts()
    opts.entries["clean"] = .map(vm(("active", .bool(false))))
    let h = Fh.makeWith(opts, nil, [(f, nil)])
    _ = load(h, secretArg())
    XCTAssertEqual(f.ops["episode.load:" + actionSecret]?.count, 1)
  }

  func testCostBucketCleansTheAction() {
    if Fh.skipWithout("cost") { return }
    let f = CostFeature()
    let h = Fh.makeWith(secretOpts(), nil, [(f, vm(
      ("rates", .map(vm(("episode.load", .int(1)), ("episode.load:" + actionSecret, .int(7)))))))])
    _ = load(h, secretArg())
    _ = load(h, audioArg())
    XCTAssertFalse(f.ops.keys.contains { $0.contains(actionSecret) })
    XCTAssertEqual(f.ops["episode.load:" + actionMask]?.amount, 7)
    XCTAssertEqual(f.ops["episode.load:audio"]?.amount, 1)
    XCTAssertEqual(f.total.amount, 8)
  }

  func testSensitiveActionKeyMasksTheAction() {
    if Fh.skipWithout("rbac", "metrics", "cost") { return }
    let rbac = RbacFeature()
    let metrics = MetricsFeature()
    let cost = CostFeature()
    let h = Fh.makeWith(vm(("clean", .map(vm(("keys", .list([.string("action")])))))), nil, [
      (rbac, vm(
        ("rules", .map(vm(("episode.load:audio", .string("audio"))))),
        ("permissions", .list([.string("audio")])))),
      (metrics, nil),
      (cost, vm(("rates", .map(vm(("episode.load:audio", .int(5))))))),
    ])
    XCTAssertTrue(load(h, audioArg()).ok)
    XCTAssertEqual(rbac.last?.entries["action"], .string(actionMask))
    XCTAssertEqual(metrics.ops["episode.load:" + actionMask]?.count, 1)
    XCTAssertEqual(cost.ops["episode.load:" + actionMask]?.amount, 5)
    XCTAssertEqual(metrics.ops.count, 1)
    XCTAssertEqual(cost.ops.count, 1)
  }

  func testCostActionRateFallsBackToItsOperation() {
    if Fh.skipWithout("cost") { return }
    let f = CostFeature()
    let h = Fh.make(nil, (f, vm(
      ("rates", .map(vm(("episode.load", .int(2)), ("*", .int(9))))))))
    _ = load(h, audioArg())
    XCTAssertEqual(f.ops["episode.load:audio"]?.calls, 1)
    XCTAssertEqual(f.ops["episode.load:audio"]?.amount, 2)
  }
}

// --- one call, one id --------------------------------------------------------

final class FeatureCorrelationTest: XCTestCase {
  func testTelemetryDebugAndAuditCarryOneCallsContextId() {
    if Fh.skipWithout("telemetry", "debug", "audit") { return }
    let telemetry = TelemetryFeature()
    let debug = DebugFeature()
    let audit = AuditFeature()
    let h = Fh.make(nil, (telemetry, nil), (debug, nil), (audit, nil))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "list"))
    func ids(_ recs: [VMap]) -> [Value?] { recs.map { $0.entries["correlationId"] } }
    let calls = ids(audit.records)
    guard calls.count == 2 else {
      XCTFail("expected one audit record per call, got \(calls.count)")
      return
    }
    XCTAssertTrue(calls.allSatisfy { ($0?.asString ?? "") != "" }, "context ids: \(calls)")
    XCTAssertNotEqual(calls[0], calls[1])
    XCTAssertEqual(ids(telemetry.spans), calls)
    XCTAssertEqual(ids(debug.entries), calls)
  }
}

// --- clienttrack -------------------------------------------------------------

final class FeatureClienttrackTest: XCTestCase {
  func testStableClientIdUniqueRequestIdsUa() {
    if Fh.skipWithout("clienttrack") { return }
    let rec = FhRecorder()
    let f = ClienttrackFeature()
    let h = Fh.make(rec.fetch, (f, vm(("clientName", .string("Acme")), ("clientVersion", .string("2.0.0")))))
    _ = h.op(FhOpSpec(op: "load"))
    _ = h.op(FhOpSpec(op: "load"))
    let h0 = rec.headers(0)
    let h1 = rec.headers(1)
    XCTAssertEqual(h0.entries["User-Agent"], .string("Acme/2.0.0"))
    XCTAssertEqual(h0.entries["X-Client-Id"], h1.entries["X-Client-Id"])
    XCTAssertNotEqual(h0.entries["X-Request-Id"], h1.entries["X-Request-Id"])
    XCTAssertEqual(f.requests, 2)
  }

  func testDoesNotClobberCallerUa() {
    if Fh.skipWithout("clienttrack") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ClienttrackFeature(), nil))
    _ = h.op(FhOpSpec(op: "load", headers: vm(("User-Agent", .string("mine")))))
    XCTAssertEqual(rec.headers(0).entries["User-Agent"], .string("mine"))
  }

  func testInjectedIdgenFixedSession() {
    if Fh.skipWithout("clienttrack") { return }
    let rec = FhRecorder()
    let idgen: (String) -> String = { kind in kind + "-1" }
    let h = Fh.make(rec.fetch, (ClienttrackFeature(), vm(
      ("sessionId", .string("S1")), ("idgen", .nat(idgen)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(rec.headers(0).entries["X-Client-Id"], .string("S1"))
    XCTAssertEqual(rec.headers(0).entries["X-Request-Id"], .string("request-1"))
  }

  func testInactiveStampsNothing() {
    if Fh.skipWithout("clienttrack") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ClienttrackFeature(), vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertNil(rec.headers(0).entries["X-Client-Id"], "inactive must not stamp headers")
  }
}

// --- paging ------------------------------------------------------------------

final class FeaturePagingTest: XCTestCase {
  // What the config says of a list's paging, the answer the list gets, the
  // requests it sends and the record it leaves. One with `answers` gets them in
  // turn, and its record is that of the last one.
  private static let pagingCases = """
    [
      {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
        "res": {"cursor": "c1", "meta": {"after": "c2"}},
        "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
      {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
        "res": {"cursor": "c1", "meta": {"after": ""}},
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
        "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
        "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
        "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
      {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
        "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
        "bodies": [{"page": 1}, {"page": 2}]},
      {"name": "a more flag that wins over a cursor",
        "page": {"cursor": "body.page.end", "more": "body.page.more"},
        "res": {"has_more": true, "page": {"end": "c9", "more": false}},
        "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
      {"name": "a total", "page": {"total": "body.meta.count"},
        "res": {"meta": {"count": 240}},
        "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
      {"name": "a total the header states", "page": {"total": "body.meta.count"},
        "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
        "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
      {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
        "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
        "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
      {"name": "a route that takes a cursor", "query": ["cursor"],
        "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
      {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
        "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
      {"name": "a blank cursor",
        "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
        "urls": ["/w", "/w?cursor=c2"],
        "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
      {"name": "a blank header",
        "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
          {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
        "urls": ["/w", "/w?page=2"],
        "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
      {"name": "a cursor of 0", "query": ["cursor"],
        "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
        "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a next page of 0",
        "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
          {"res": {}, "headers": {"x-next-page": "0"}}],
        "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "a next page of false",
        "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
        "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "more pages by their number", "query": ["page"],
        "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
          {"res": {"has_more": false}}],
        "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "more pages by their number in the body", "fields": ["page"],
        "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
        "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
        "bodies": [{"page": 1}, {"page": 2}]},
      {"name": "more pages and nothing to ask with",
        "answers": [{"res": {"has_more": true}}],
        "urls": ["/w"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
      {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
        "answers": [{"res": {"next": "/w?page=1"}}],
        "urls": ["/w?limit=5&page=1"],
        "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
      {"name": "the page number just asked for", "query": ["page"],
        "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
        "urls": ["/w?page=1", "/w?page=2"],
        "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
      {"name": "a cursor that comes back",
        "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
        "urls": ["/w", "/w?cursor=c2"],
        "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
      {"name": "a scroll until a page is empty", "query": ["cursor"],
        "page": {"cursor": "headers.x-cursor"},
        "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
          {"res": [2], "headers": {"x-cursor": "s1"}},
          {"res": [], "headers": {"x-cursor": "s1"}}],
        "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
        "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
      {"name": "an empty page with a new cursor", "query": ["cursor"],
        "page": {"cursor": "headers.x-cursor"},
        "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
        "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a link beside the cursor just asked for", "query": ["cursor"],
        "answers": [{"res": {"next_cursor": "c2"}},
          {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
        "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
        "paging": {"cursor": null, "hasMore": false}},
      {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
        "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
      {"name": "a cursor beside an empty next cursor",
        "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a link to another origin",
        "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
        "urls": ["/w"],
        "paging": {"next": null, "foreign": "https://other.test/w?page=2",
          "hasMore": false, "unreachable": true}},
      {"name": "a URL for the next page",
        "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
        "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
      {"name": "a path for the next page",
        "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
        "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
      {"name": "a page number where a next is a link", "options": {"next": "url"},
        "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
        "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
      {"name": "a next that is a page number", "query": ["page"],
        "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
        "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
        "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
      {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
        "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
        "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
        "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
        "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
        "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a link inside a next",
        "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
          {"res": {"next": {"page": 4}}}],
        "urls": ["/w", "/w?after=2", "/w?after=3"],
        "paging": {"next": null, "cursor": null, "hasMore": false}},
      {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
        "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
        "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
      {"name": "a next that is a flag", "query": ["page"],
        "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
      {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
        "answers": [{"res": {"meta": {"after": true}}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "an object where a cursor goes in the query", "query": ["cursor"],
        "answers": [{"res": {"next_cursor": {"id": 5}}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
        "body": {"about": "x"},
        "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
          {"res": {"next_cursor": {}}}],
        "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
        "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
      {"name": "a page count", "query": ["page"],
        "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
        "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
        "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
        "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
        "bodies": [{"page": 1}, {"page": 2}]},
      {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
        "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
          {"res": {"pages": [3], "limit": 2, "total": 4}}],
        "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
      {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
        "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
          {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
      {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
        "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
        "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
      {"name": "a page size of 0", "query": ["page"],
        "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
        "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
      {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
        "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
        "urls": ["/w?page=1", "/w?page=2"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a next link whose URL holds a comma", "query": ["page"],
        "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
        "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a next page given as an object", "query": ["page"],
        "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
          {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
        "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
        "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
        "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside a link that is not next", "query": ["page"],
        "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside an empty header", "query": ["page"],
        "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside a next of null", "query": ["page"],
        "answers": [{"res": {"totalPages": 3, "next": null}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
        "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count on a route that takes no page",
        "answers": [{"res": {"totalPages": 3}}],
        "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
        "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
          {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
        "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
        "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
          {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
        "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "a cursor under the name the model records", "query": ["marker"],
        "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
        "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
        "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
        "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
        "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
        "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
        "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
        "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
        "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a first page an option sets over the one the model records", "query": ["page"],
        "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
        "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
        "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
      {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
        "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
        "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
        "answers": [{"res": {"next_page": 2}}, {"res": {}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
        "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
        "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
          {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
        "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
        "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
      {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
        "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
      {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
        "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
        "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
    ]
    """

  // A point as the generated config writes it.
  private func pagingPoint(_ c: Value) -> VMap {
    if let names = gp(c, "vars").asList?.items {
      let vars: [Value] = names.map { mapv(("name", $0)) }
      let places = mapv(("connpath", .string("data.w")), ("cursor", .string("pageInfo.endCursor")),
        ("more", .string("pageInfo.hasNextPage")))
      return vm(("kind", .string("graphql")), ("method", .string("POST")),
        ("graphql", mapv(("vars", .list(vars)), ("page", places))))
    }
    let transform = vm(("res", .string("`body.items`")))
    if let page = gp(c, "page").asMap {
      let parts = VMap()
      for (part, held) in page.entries {
        if let path = held.asString {
          parts.entries[part] = .string("`\(path)`")
        } else {
          parts.entries[part] = held
        }
      }
      transform.entries["page"] = .map(parts)
    }
    let query: [Value] = (gp(c, "query").asList?.items ?? []).map {
      mapv(("name", $0), ("orig", $0), ("kind", .string("query")))
    }
    let point = vm(("kind", .string("http")), ("method", .string("GET")),
      ("args", mapv(("query", .list(query)))), ("transform", .map(transform)))
    let fields = gp(c, "fields")
    if !isNil(fields) {
      point.entries["method"] = .string("POST")
      point.entries["fields"] = fields
    }
    return point
  }

  private func numbered() -> VMap { pagingPoint(mapv(("query", listv(.string("page"))))) }

  func testFollowsWhatTheConfigSays() throws {
    if Fh.skipWithout("paging") { return }
    for c in try JSON.parse(FeaturePagingTest.pagingCases).asList!.items {
      let name = gp(c, "name").asString!
      let rec = FhRecorder()
      let answers = gp(c, "answers").asList?.items ?? [c]
      rec.reply = { n, _ in
        let answer = answers[min(n, answers.count) - 1]
        return Fh.response(200, gp(answer, "res"), gp(answer, "headers").asMap)
      }
      let h = Fh.make(rec.fetch, (PagingFeature(), gp(c, "options").asMap))
      let pg = VMap()
      for (n, url) in gp(c, "urls").asList!.items.enumerated() {
        let point = pagingPoint(c)
        _ = h.op(FhOpSpec(op: "list", method: point.entries["method"]!.asString!, path: "/w",
          point: point, body: clone(gp(c, "body")), ctrl: vm(("paging", .map(pg)))))
        XCTAssertEqual(rec.url(n), "http://api.test" + url.asString!, name)
        if let bodies = gp(c, "bodies").asList?.items {
          let sent = try JSON.parse(rec.fetchdef(n).entries["body"]!.asString!)
          XCTAssertEqual(sent, bodies[n], name)
        }
        if n + 1 < answers.count { XCTAssertEqual(gp(pg, "hasMore"), .bool(true), name) }
        if n + 1 == answers.count {
          for (part, want) in gp(c, "paging").asMap!.entries {
            let got = gp(pg, part)
            XCTAssertTrue(isNil(want) ? isNil(got) : want == got, "\(name): \(part) is \(got)")
          }
        }
      }
    }
  }

  func testStampsPageLimitAndReadsHeaders() {
    if Fh.skipWithout("paging") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in
      Fh.response(200, mapv(("items", .list([.int(1), .int(2)]))), vm(
        ("x-next-page", .string("2")), ("x-total-count", .string("5")),
        ("link", .string("</w?page=2>; rel=\"next\""))))
    }
    let f = PagingFeature()
    let h = Fh.make(rec.fetch, (f, vm(("limit", .int(2)))))
    let res = h.op(FhOpSpec(op: "list", path: "/w", point: numbered()))
    XCTAssertTrue(rec.url(0).contains("page=1"))
    XCTAssertTrue(rec.url(0).contains("limit=2"))
    let paging = res.result!.paging!
    XCTAssertEqual(toInt(gp(paging, "nextPage")), 2)
    XCTAssertEqual(toInt(gp(paging, "totalCount")), 5)
    XCTAssertEqual(paging.entries["next"], .string("/w?page=2"))
  }

  func testBodyCursorAndExplicitCursor() {
    if Fh.skipWithout("paging") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in
      Fh.response(200, mapv(("nextCursor", .string("abc")), ("hasMore", .bool(true))), nil)
    }
    let h = Fh.make(rec.fetch, (PagingFeature(), nil))
    let res = h.op(FhOpSpec(op: "list", path: "/w",
      ctrl: vm(("paging", .map(vm(("cursor", .string("xyz"))))))))
    XCTAssertTrue(rec.url(0).contains("cursor=xyz"))
    XCTAssertEqual(res.result!.paging!.entries["cursor"], .string("abc"))
    XCTAssertEqual(res.result!.paging!.entries["hasMore"], .bool(true))
  }

  // The documented hasMore loop, one request per page.
  private func walk(_ reply: @escaping (Int) -> Value, _ options: VMap? = nil) -> ([String], VMap) {
    let rec = FhRecorder()
    rec.reply = { n, _ in reply(n) }
    let h = Fh.make(rec.fetch, (PagingFeature(), options))
    let paging = VMap()
    let ctrl = vm(("paging", .map(paging)))
    let page = FhOpSpec(op: "list", path: "/w", point: numbered(), ctrl: ctrl)
    _ = h.op(page)
    while paging.entries["hasMore"] == .bool(true) && rec.calls.count < 4 {
      _ = h.op(page)
    }
    return ((0..<rec.calls.count).map { rec.url($0) }, paging)
  }

  func testBodyNextIsSentAsTheCursor() {
    if Fh.skipWithout("paging") { return }
    let pages: [Value] = [.string("c3"), .string("c6"), .null]
    let (urls, paging) = walk { n in Fh.response(200, mapv(("next", pages[n - 1])), nil) }
    XCTAssertEqual(urls, [
      "http://api.test/w?page=1", "http://api.test/w?cursor=c3", "http://api.test/w?cursor=c6",
    ])
    XCTAssertEqual(paging.entries["hasMore"], .bool(false))
  }

  func testBodyNextUrlIsTheNextRequest() {
    if Fh.skipWithout("paging") { return }
    let pages: [Value] = [
      .string("http://api.test/v2/w?cursor=c%2F3&limit=3"), .string("/v2/w?cursor=c6"), .null,
    ]
    let (urls, paging) = walk { n in Fh.response(200, mapv(("next", pages[n - 1])), nil) }
    XCTAssertEqual(urls, [
      "http://api.test/w?page=1", "http://api.test/v2/w?cursor=c%2F3&limit=3",
      "http://api.test/v2/w?cursor=c6",
    ])
    XCTAssertEqual(paging.entries["hasMore"], .bool(false))
  }

  func testLinkNextUrlIsTheNextRequest() {
    if Fh.skipWithout("paging") { return }
    let links = ["<http://api.test/w?after=b3>; rel=\"next\"", "</w?after=b6>; rel=\"next\""]
    let (urls, paging) = walk { n in
      Fh.response(200, .list([]), n <= links.count ? vm(("link", .string(links[n - 1]))) : nil)
    }
    XCTAssertEqual(urls, [
      "http://api.test/w?page=1", "http://api.test/w?after=b3", "http://api.test/w?after=b6",
    ])
    XCTAssertEqual(paging.entries["hasMore"], .bool(false))
  }

  func testQueryOnlyLinkKeepsThePath() {
    if Fh.skipWithout("paging") { return }
    let links = ["</v1/items?page=2>; rel=\"next\"", "<?page=3>; rel=\"next\""]
    let (urls, _) = walk { n in
      Fh.response(200, .list([]), n <= links.count ? vm(("link", .string(links[n - 1]))) : nil)
    }
    XCTAssertEqual(urls, [
      "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/items?page=3",
    ])
  }

  func testPathRelativeLinkResolvesAgainstTheRequest() {
    if Fh.skipWithout("paging") { return }
    let links = ["</v1/items?page=2>; rel=\"next\"", "<more?page=3>; rel=\"next\""]
    let (urls, _) = walk { n in
      Fh.response(200, .list([]), n <= links.count ? vm(("link", .string(links[n - 1]))) : nil)
    }
    XCTAssertEqual(urls, [
      "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/more?page=3",
    ])
  }

  func testForeignLinkEndsTheWalk() {
    if Fh.skipWithout("paging") { return }
    let (urls, paging) = walk { _ in
      Fh.response(200, .list([]), vm(("link", .string("<https://elsewhere.test/w?after=b3>; rel=\"next\""))))
    }
    XCTAssertEqual(urls, ["http://api.test/w?page=1"])
    XCTAssertEqual(paging.entries["hasMore"], .bool(false))
    XCTAssertEqual(paging.entries["foreign"], .string("https://elsewhere.test/w?after=b3"))
  }

  func testCursorModeSendsASlashCursor() {
    if Fh.skipWithout("paging") { return }
    let pages: [Value] = [.string("/c3"), .null]
    let (urls, paging) = walk({ n in Fh.response(200, mapv(("next", pages[n - 1])), nil) },
      vm(("next", .string("cursor"))))
    XCTAssertEqual(urls, ["http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3"])
    XCTAssertEqual(paging.entries["hasMore"], .bool(false))
  }

  func testNonListNotPaged() {
    if Fh.skipWithout("paging") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (PagingFeature(), nil))
    _ = h.op(FhOpSpec(op: "load", path: "/w/1", point: numbered()))
    XCTAssertFalse(rec.url(0).contains("page="))
  }

  func testInactiveStampsNothing() {
    if Fh.skipWithout("paging") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (PagingFeature(), vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "list", path: "/w", point: numbered()))
    XCTAssertFalse(rec.url(0).contains("page="))
  }

  func testALinkToAServerTheOperationDeclaresIsFollowedThere() {
    if Fh.skipWithout("paging") { return }
    let point = vm(("servers", .list([.map(vm(("url", .string("https://files.api.test/v1"))))])))
    let link = vm(("link", .string("<https://files.api.test/v1/widget?after=b3>; rel=\"next\"")))
    let rec = FhRecorder()
    rec.reply = { n, _ in
      1 == n ? Fh.response(200, .list([.int(1)]), link) : Fh.response(200, .list([.int(2)]), nil)
    }
    let h = Fh.make(rec.fetch, (PagingFeature(), nil))
    let pg = VMap()
    let ctrl = vm(("paging", .map(pg)))
    _ = h.op(FhOpSpec(op: "list", path: "/widget", point: point, ctrl: ctrl))
    XCTAssertNil(pg.entries["foreign"], "a declared server's link was not followed")
    XCTAssertEqual(.bool(true), pg.entries["hasMore"])
    _ = h.op(FhOpSpec(op: "list", path: "/widget", point: point, ctrl: ctrl))
    XCTAssertEqual(["http://api.test/widget", "https://files.api.test/v1/widget?after=b3"],
      [rec.url(0), rec.url(1)])
    XCTAssertEqual(.bool(false), pg.entries["hasMore"])

    let other = FhRecorder()
    other.reply = { _, _ in Fh.response(200, .list([.int(1)]), link) }
    let without = Fh.make(other.fetch, (PagingFeature(), nil))
    let alone = VMap()
    _ = without.op(FhOpSpec(op: "list", path: "/widget", ctrl: vm(("paging", .map(alone)))))
    XCTAssertEqual(.string("https://files.api.test/v1/widget?after=b3"), alone.entries["foreign"])
    XCTAssertEqual(.bool(false), alone.entries["hasMore"])
  }

  func testAPathInALinkFromADeclaredServerItFollowedStaysOnThatServer() {
    if Fh.skipWithout("paging") { return }
    let point = vm(("servers", .list([.map(vm(("url", .string("https://files.api.test/v1"))))])))
    let links = ["<https://files.api.test/v1/widget?after=b3>; rel=\"next\"",
                 "</v1/widget?after=c4>; rel=\"next\""]
    let rec = FhRecorder()
    rec.reply = { n, _ in
      Fh.response(200, .list([.int(Int64(n))]), n <= links.count ? vm(("link", .string(links[n - 1]))) : nil)
    }
    let h = Fh.make(rec.fetch, (PagingFeature(), nil))
    let pg = VMap()
    let ctrl = vm(("paging", .map(pg)))
    _ = h.op(FhOpSpec(op: "list", path: "/widget", point: point, ctrl: ctrl))
    _ = h.op(FhOpSpec(op: "list", path: "/widget", point: point, ctrl: ctrl))
    XCTAssertEqual(.string("https://files.api.test/v1/widget?after=c4"), pg.entries["next"])
    _ = h.op(FhOpSpec(op: "list", path: "/widget", point: point, ctrl: ctrl))
    XCTAssertEqual(["http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
                    "https://files.api.test/v1/widget?after=c4"], [rec.url(0), rec.url(1), rec.url(2)])
    XCTAssertEqual(.bool(false), pg.entries["hasMore"])
  }
}

// --- requests to other origins -----------------------------------------------

final class FeatureOriginTest: XCTestCase {
  private func call(_ h: FhHarness, _ point: VMap?) -> Context {
    let ctx = h.utility.makeContext(["opname": "load"], h.rootctx)
    ctx.point = point
    return ctx
  }

  // As a transport that followed a redirect reports the answer: with the URL
  // it came from.
  private func landed(_ url: String?, _ cost: Int) -> Value {
    let res = Fh.response(200, mapv(("ok", .bool(true))), vm(("x-cost", .string(String(cost)))))
    if let url = url {
      res.asMap!.entries["url"] = .string(url)
    }
    return res
  }

  private func get() -> VMap {
    vm(("method", .string("GET")), ("headers", .map(VMap())))
  }

  private func sent(_ rec: FhRecorder) -> [String] {
    rec.calls.indices.map { (isBare(rec.fetchdef($0)) ? "bare " : "api ") + rec.url($0) }
  }

  func testCostRatelimitAndCacheLeaveABareRequestOutOfWhatTheyCount() throws {
    if Fh.skipWithout("cost", "ratelimit", "cache") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in self.landed(nil, 5) }
    let clock = FhClock()
    let cost = CostFeature()
    let ratelimit = RatelimitFeature()
    let cache = CacheFeature()
    let h = Fh.make(rec.fetch,
      (cost, vm(("header", .string("x-cost")))),
      (ratelimit, vm(("rate", .int(1)), ("burst", .int(3)),
        ("now", .nat(clock.now)), ("sleep", .nat(clock.sleep)))),
      (cache, vm(("ttl", .int(10000)))))

    for _ in 0..<4 {
      let res = try bareRequest(call(h, nil), "http://files.elsewhere.test/file",
        vm(("method", .string("GET"))))
      XCTAssertEqual(200, gp(res, "status").asInt)
    }
    XCTAssertEqual(Array(repeating: "bare http://files.elsewhere.test/file", count: 4), sent(rec))
    XCTAssertEqual(0, cost.total.attempts)
    XCTAssertNil(cost.last)
    XCTAssertEqual(0, ratelimit.throttled)
    XCTAssertEqual(0, cache.hit + cache.miss)

    for _ in 0..<4 {
      _ = try h.utility.fetcher(call(h, nil), "http://api.test/ok", get())
    }
    XCTAssertEqual(["api http://api.test/ok"], Array(sent(rec).dropFirst(4)))
    XCTAssertEqual(1, cost.total.attempts)
    XCTAssertEqual("header", cost.last?.source)
    XCTAssertEqual(3, cache.hit)
    XCTAssertEqual(1, cache.miss)
  }

  func testRatelimitPacesTheApisRequestsAlone() throws {
    if Fh.skipWithout("ratelimit") { return }
    let clock = FhClock()
    let ratelimit = RatelimitFeature()
    let h = Fh.make({ _, _, _ in self.landed(nil, 0) },
      (ratelimit, vm(("rate", .int(1)), ("burst", .int(3)),
        ("now", .nat(clock.now)), ("sleep", .nat(clock.sleep)))))
    for _ in 0..<4 {
      _ = try bareRequest(call(h, nil), "http://files.elsewhere.test/file", vm(("method", .string("GET"))))
    }
    XCTAssertEqual(0, ratelimit.throttled)
    for _ in 0..<4 {
      _ = try h.utility.fetcher(call(h, nil), "http://api.test/ok", get())
    }
    XCTAssertEqual(1, ratelimit.throttled)
  }

  func testEveryFeatureThatWrapsTheTransportPassesABareRequestOnUntouched() throws {
    let features: [(String, () -> (BaseFeature, VMap?))] = [
      ("cache", { (CacheFeature(), nil) }),
      ("cost", { (CostFeature(), vm(("header", .string("x-cost")))) }),
      ("netsim", { (NetsimFeature(), nil) }),
      ("proxy", { (ProxyFeature(), vm(("url", .string("http://proxy.example.test:3128")))) }),
      ("ratelimit", { (RatelimitFeature(), vm(("rate", .int(100)))) }),
      ("retry", { (RetryFeature(), nil) }),
      ("timeout", { (TimeoutFeature(), vm(("ms", .int(5000)))) }),
    ]
    for (name, made) in features {
      if Fh.skipWithout(name) { return }
      let rec = FhRecorder()
      rec.reply = { _, _ in Fh.response(403, mapv(), nil) }
      let h = Fh.makeWith(nil, rec.fetch, [made()])
      let stated = vm(("content-type", .string("application/octet-stream")), ("range", .string("bytes=0-9")))
      let res = try bareRequest(call(h, nil), "http://files.elsewhere.test/denied",
        vm(("method", .string("GET")), ("headers", .map(VMap(stated.entries)))))
      XCTAssertEqual(403, gp(res, "status").asInt, name)
      XCTAssertEqual(1, rec.calls.count, name + ": sent \(rec.calls.count) times")
      if 1 == rec.calls.count {
        XCTAssertTrue(SdkRunner.deepEqual(.map(stated), .map(rec.headers(0))), name)
        XCTAssertTrue(isBare(rec.fetchdef(0)), name)
      }
    }
  }

  func testCostReadsAPriceOnlyFromAnAnswerOnTheApisOrigins() throws {
    if Fh.skipWithout("cost") { return }
    let point = vm(("servers", .list([.map(vm(("url", .string("https://files.api.test/v1"))))])))
    let cases: [(String, VMap, String)] = [
      ("http://api.test/landed", point, "header"),
      ("https://files.api.test/landed", point, "header"),
      ("https://elsewhere.test/landed", point, "unit"),
      ("https://files.api.test/landed", VMap(), "unit"),
    ]
    for (answered, declares, source) in cases {
      let cost = CostFeature()
      let h = Fh.make({ _, _, _ in self.landed(answered, 5) },
        (cost, vm(("header", .string("x-cost")), ("unit", .int(1)))))
      _ = try h.utility.fetcher(call(h, declares), "http://api.test/up", get())
      XCTAssertEqual(source, cost.last?.source, answered + " " + stringify(.map(declares)))
    }
  }

  func testCostReadsAPriceFromAnAnswerThatNamesNoOrigin() throws {
    if Fh.skipWithout("cost") { return }
    for base in ["", "http://api.test"] {
      let cost = CostFeature()
      let h = Fh.makeWith(vm(("base", .string(base))), { _, _, _ in self.landed(nil, 5) },
        [(cost, vm(("header", .string("x-cost")), ("unit", .int(1))))])
      _ = try h.utility.fetcher(call(h, nil), "/widget/w1", get())
      XCTAssertEqual("header", cost.last?.source, base)
    }
  }

  func testBehindTheCacheCostStillReadsNoPriceFromAnAnswerAnotherOriginGave() throws {
    if Fh.skipWithout("cost", "cache") { return }
    let cost = CostFeature()
    let cache = CacheFeature()
    let h = Fh.make({ _, _, _ in self.landed("https://elsewhere.test/landed", 5) },
      (cache, vm(("ttl", .int(10000)))),
      (cost, vm(("header", .string("x-cost")), ("unit", .int(1)))))
    for round in ["stored", "replayed"] {
      let res = try h.utility.fetcher(call(h, nil), "http://api.test/up-other", get())
      XCTAssertEqual(200, gp(res, "status").asInt, round)
      XCTAssertEqual("https://elsewhere.test/landed", gp(res, "url").asString, round)
      XCTAssertEqual("unit", cost.last?.source, round)
    }
    XCTAssertEqual(1, cache.hit)
  }
}

// --- streaming ---------------------------------------------------------------

final class FeatureStreamingTest: XCTestCase {
  func testStreamsListItems() {
    if Fh.skipWithout("streaming") { return }
    let clock = FhClock()
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(200, .list([.string("a"), .string("b"), .string("c")]), nil) }
    let h = Fh.make(rec.fetch, (StreamingFeature(), vm(("chunkDelay", .int(5)), ("sleep", .nat(clock.sleep)))))
    let res = h.op(FhOpSpec(op: "list", path: "/w"))
    XCTAssertTrue(res.result!.streaming, "expected streaming result")
    let seen = res.result!.stream!()
    XCTAssertTrue(SdkRunner.deepEqual(.list(seen), .list([.string("a"), .string("b"), .string("c")])))
    XCTAssertEqual(clock.t, 15)
  }

  func testBatchesWithChunksize() {
    if Fh.skipWithout("streaming") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(200, .list([.int(1), .int(2), .int(3), .int(4), .int(5)]), nil) }
    let h = Fh.make(rec.fetch, (StreamingFeature(), vm(("chunkSize", .int(2)))))
    let res = h.op(FhOpSpec(op: "list", path: "/w"))
    let batches = res.result!.stream!()
    let want: Value = .list([
      .list([.int(1), .int(2)]), .list([.int(3), .int(4)]), .list([.int(5)]),
    ])
    XCTAssertTrue(SdkRunner.deepEqual(.list(batches), want))
  }

  func testFailedResultIsNotStreamed() {
    if Fh.skipWithout("streaming") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(503, .list([]), nil) }
    let f = StreamingFeature()
    let h = Fh.make(rec.fetch, (f, nil))
    let res = h.op(FhOpSpec(op: "list", path: "/w"))
    XCTAssertFalse(res.ok)
    XCTAssertFalse(res.result!.streaming || res.result!.stream != nil, "a failed result must keep no stream")
    XCTAssertEqual(f.opened, 0)
  }

  func testEmptyListStreamsNothing() {
    if Fh.skipWithout("streaming") { return }
    let rec = FhRecorder()
    rec.reply = { _, _ in Fh.response(200, .list([]), nil) }
    let h = Fh.make(rec.fetch, (StreamingFeature(), nil))
    let res = h.op(FhOpSpec(op: "list", path: "/w"))
    XCTAssertEqual(res.result!.stream!().count, 0)
  }

  func testNonListNotStreamed() {
    if Fh.skipWithout("streaming") { return }
    let h = Fh.make(nil, (StreamingFeature(), nil))
    let res = h.op(FhOpSpec(op: "load"))
    XCTAssertFalse(res.result!.streaming || res.result!.stream != nil, "expected no stream on non-list op")
  }

  func testInactiveIsNoop() {
    if Fh.skipWithout("streaming") { return }
    let f = StreamingFeature()
    let h = Fh.make(nil, (f, vm(("active", .bool(false)))))
    let res = h.op(FhOpSpec(op: "list", path: "/w"))
    XCTAssertFalse(res.result!.streaming, "inactive streaming must not attach")
    XCTAssertEqual(f.opened, 0)
  }
}

// --- proxy -------------------------------------------------------------------

final class FeatureProxyTest: XCTestCase {
  func testRoutesThroughProxy() {
    if Fh.skipWithout("proxy") { return }
    let rec = FhRecorder()
    let f = ProxyFeature()
    let h = Fh.make(rec.fetch, (f, vm(("url", .string("http://proxy:8080")))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(rec.fetchdef(0).entries["proxy"], .string("http://proxy:8080"))
    XCTAssertEqual(f.routed, 1)
  }

  func testBypassesNoproxyHosts() {
    if Fh.skipWithout("proxy") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ProxyFeature(), vm(
      ("url", .string("http://proxy:8080")), ("noProxy", .list([.string("api.test")])))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertNil(rec.fetchdef(0).entries["proxy"], "expected noProxy bypass")
  }

  func testFromenvReadsHttpsProxy() {
    if Fh.skipWithout("proxy") { return }
    let prev = ProcessInfo.processInfo.environment["HTTPS_PROXY"]
    setenv("HTTPS_PROXY", "http://env-proxy:8080", 1)
    defer { if let prev = prev { setenv("HTTPS_PROXY", prev, 1) } else { unsetenv("HTTPS_PROXY") } }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ProxyFeature(), vm(("fromEnv", .bool(true)))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertEqual(rec.fetchdef(0).entries["proxy"], .string("http://env-proxy:8080"))
  }

  func testFromenvFillsAnEmptyOption() {
    if Fh.skipWithout("proxy") { return }
    let prev = ProcessInfo.processInfo.environment
    for (key, value) in [("HTTPS_PROXY", "http://env-proxy:8080"), ("NO_PROXY", "api.test")] {
      setenv(key, value, 1)
    }
    defer {
      for key in ["HTTPS_PROXY", "NO_PROXY"] {
        if let value = prev[key] { setenv(key, value, 1) } else { unsetenv(key) }
      }
    }
    let cases: [([Value], Value?)] = [([], nil), ([.string("other.test")], .string("http://env-proxy:8080"))]
    for (noProxy, expected) in cases {
      let rec = FhRecorder()
      let h = Fh.make(rec.fetch, (ProxyFeature(), vm(
        ("fromEnv", .bool(true)), ("url", .string("")), ("noProxy", .list(VList(noProxy))))))
      _ = h.op(FhOpSpec(op: "load"))
      XCTAssertEqual(rec.fetchdef(0).entries["proxy"], expected)
    }
  }

  func testAnEmptyUrlIsNoUrl() {
    if Fh.skipWithout("proxy") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ProxyFeature(), vm(("url", .string("")), ("noProxy", .list(VList())))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertNil(rec.fetchdef(0).entries["proxy"], "an empty url must not route")
  }

  func testNoUrlIsNoop() {
    if Fh.skipWithout("proxy") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ProxyFeature(), nil))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertNil(rec.fetchdef(0).entries["proxy"], "expected no proxy annotation")
  }

  func testInactiveDoesNotWrap() {
    if Fh.skipWithout("proxy") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (ProxyFeature(), vm(("active", .bool(false)), ("url", .string("http://proxy:8080")))))
    _ = h.op(FhOpSpec(op: "load"))
    XCTAssertNil(rec.fetchdef(0).entries["proxy"], "inactive proxy must not route")
  }
}

// --- composition -------------------------------------------------------------

final class FeatureCompositionTest: XCTestCase {
  func testCacheHitSkipsSimulatedFailure() {
    if Fh.skipWithout("cache", "netsim") { return }
    let nf = NetsimFeature()
    let h = Fh.make(nil,
      (nf, vm(("failEvery", .int(2)))),
      (CacheFeature(), vm(("ttl", .int(10000)))))
    let first = h.op(FhOpSpec(op: "load", path: "/w"))
    XCTAssertTrue(first.ok, "first load should succeed")
    let second = h.op(FhOpSpec(op: "load", path: "/w"))
    XCTAssertTrue(second.ok, "second load should hit the cache")
    XCTAssertEqual(nf.calls, 1)
  }
}

// --- file transfers ------------------------------------------------------------------
// What retry, metrics, audit and validate do around a file transfer.

final class FeatureFileTransferTest: XCTestCase {
  static let abc = Data("abc".utf8)

  // A transport answering each call in turn, keeping the body each one sent.
  final class Answers {
    var bodies: [Data] = []
    let statuses: [Int]

    init(_ statuses: Int...) {
      self.statuses = statuses
    }

    func fetch(_ ctx: Context, _ url: String, _ def: VMap) throws -> Value {
      let body = gp(def, "body")
      if let reader = body.asNative as? () throws -> Data? {
        var all = Data()
        while let chunk = try reader() {
          all.append(chunk)
        }
        bodies.append(all)
      } else {
        bodies.append(bytesOf(body) ?? Data())
      }
      return Fh.response(statuses[Swift.min(bodies.count - 1, statuses.count - 1)], .noval, nil)
    }
  }

  static func reader(_ data: Data) -> () throws -> Data? {
    var sent = false
    return {
      if sent {
        return nil
      }
      sent = true
      return data
    }
  }

  static func retrying(_ answers: Answers) -> FhHarness {
    return Fh.make(answers.fetch, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(0)),
      ("jitter", .bool(false)), ("sleep", .nat({ (_: Int) in })))))
  }

  static func def(_ method: String, _ body: Value, _ reopen: (() -> (() throws -> Data?))? = nil,
    _ headers: VMap = VMap()) -> VMap
  {
    let out = vm(("method", .string(method)), ("headers", .map(headers)), ("body", body))
    if let reopen = reopen {
      out.entries["reopen"] = .nat(reopen)
    }
    return out
  }

  func testAStreamIsSentAgainOnlyFromItsReopen() throws {
    if Fh.skipWithout("retry") { return }
    let answers = Answers(503, 503, 200)
    let h = FeatureFileTransferTest.retrying(answers)
    var reopened = 0
    let res = try h.utility.fetcher(h.rootctx, "http://api.test/x", FeatureFileTransferTest.def("PUT",
      .nat(FeatureFileTransferTest.reader(FeatureFileTransferTest.abc)), {
        reopened += 1
        return FeatureFileTransferTest.reader(FeatureFileTransferTest.abc)
      }))
    XCTAssertEqual(gp(res, "status").asInt, 200)
    XCTAssertEqual(reopened, 2)
    XCTAssertEqual(answers.bodies, [FeatureFileTransferTest.abc, FeatureFileTransferTest.abc, FeatureFileTransferTest.abc])
  }

  func testAStreamWithNoReopenIsSpent() {
    if Fh.skipWithout("retry") { return }
    let answers = Answers(503)
    let h = FeatureFileTransferTest.retrying(answers)
    var spent: ProjectNameError? = nil
    do {
      _ = try h.utility.fetcher(h.rootctx, "http://api.test/x",
        FeatureFileTransferTest.def("PUT", .nat(FeatureFileTransferTest.reader(FeatureFileTransferTest.abc))))
    } catch let err as ProjectNameError {
      spent = err
    } catch {
    }
    XCTAssertEqual(answers.bodies.count, 1)
    XCTAssertEqual(spent?.code, "binary_source_spent")
    XCTAssertTrue(spent?.message.contains("status 503") == true)
    XCTAssertTrue(spent?.message.contains("cannot be sent again") == true)
    XCTAssertEqual(gp((spent?.cause as? Value) ?? .noval, "status").asInt, 503)
  }

  func testAStreamIsRetriedOnlyWhereTheMethodMayBeRepeated() throws {
    if Fh.skipWithout("retry") { return }
    let reopen = { FeatureFileTransferTest.reader(FeatureFileTransferTest.abc) }
    let once = Answers(503, 200)
    var h = FeatureFileTransferTest.retrying(once)
    var res = try h.utility.fetcher(h.rootctx, "http://api.test/x",
      FeatureFileTransferTest.def("POST", .nat(reopen()), reopen))
    XCTAssertEqual(gp(res, "status").asInt, 503)
    XCTAssertEqual(once.bodies.count, 1)

    let keyed = Answers(503, 200)
    h = FeatureFileTransferTest.retrying(keyed)
    res = try h.utility.fetcher(h.rootctx, "http://api.test/x",
      FeatureFileTransferTest.def("POST", .nat(reopen()), reopen, vm(("Idempotency-Key", .string("k1")))))
    XCTAssertEqual(gp(res, "status").asInt, 200)
    XCTAssertEqual(keyed.bodies.count, 2)
  }

  func testBytesAreRetriedAsEver() throws {
    if Fh.skipWithout("retry") { return }
    let answers = Answers(503, 503, 200)
    let h = FeatureFileTransferTest.retrying(answers)
    let res = try h.utility.fetcher(h.rootctx, "http://api.test/x",
      FeatureFileTransferTest.def("POST", .nat(FeatureFileTransferTest.abc)))
    XCTAssertEqual(gp(res, "status").asInt, 200)
    XCTAssertEqual(answers.bodies.count, 3)
  }

  func testADownloadThatFailsInsideItsBodyIsNotRequestedAgain() throws {
    if Fh.skipWithout("retry") { return }
    var calls = 0
    let server: FetcherFunc = { _, _, _ in
      calls += 1
      var sent = false
      let breaking: () throws -> Data? = {
        if sent {
          throw ProjectNameError("broken", "the body broke", nil)
        }
        sent = true
        return Data("half".utf8)
      }
      let res = Fh.response(200, .noval, nil).asMap!
      res.entries["stream"] = .nat(breaking)
      return .map(res)
    }
    let h = Fh.make(server, (RetryFeature(), vm(("retries", .int(3)), ("minDelay", .int(0)))))
    let got = try h.utility.fetcher(h.rootctx, "http://api.test/x", FeatureFileTransferTest.def("GET", .noval))
    XCTAssertEqual(calls, 1)
    let stream = gp(got, "stream").asNative as? () throws -> Data?
    XCTAssertNotNil(try stream?())
    XCTAssertThrowsError(try stream?())
  }

  static func transfers(_ h: FhHarness) {
    func ctrl(_ pairs: (String, Value)...) -> VMap {
      let transfer = VMap()
      for (key, value) in pairs {
        transfer.entries[key] = value
      }
      return vm(("transfer", .map(transfer)))
    }
    let audio = vm(("$action", .string("audio")))
    _ = h.op(FhOpSpec(entity: "episode", op: "load", ctrl: ctrl(("slot", .string("audio")),
      ("direction", .string("read")), ("count", .int(5))), reqmatch: audio))
    _ = h.op(FhOpSpec(entity: "episode", op: "load", ctrl: ctrl(("slot", .string("audio")),
      ("direction", .string("read")), ("bytes", .nat(Data(count: 3)))), reqmatch: audio))
    _ = h.op(FhOpSpec(entity: "episode", op: "update", body: .string("abcd"), ctrl: ctrl(("slot", .string("audio")),
      ("direction", .string("write"))), reqdata: audio))
    _ = h.op(FhOpSpec(entity: "episode", op: "list"))
  }

  func testMetricsCountTheBytesATransferMoved() {
    if Fh.skipWithout("metrics") { return }
    let f = MetricsFeature()
    FeatureFileTransferTest.transfers(Fh.make(nil, (f, nil)))
    XCTAssertEqual(f.total.bytes?.read, 8)
    XCTAssertEqual(f.total.bytes?.written, 4)
    XCTAssertEqual(f.ops["episode.load:audio"]?.bytes?.read, 8)
    XCTAssertEqual(f.ops["episode.load:audio"]?.bytes?.written, 0)
    XCTAssertNil(f.ops["episode.list"]?.bytes)
  }

  func testAuditRecordsTheSlotAndBytesOfATransfer() {
    if Fh.skipWithout("audit") { return }
    let f = AuditFeature()
    FeatureFileTransferTest.transfers(Fh.make(nil, (f, nil)))
    let seen = f.records.map { [gp($0, "op").asString ?? "", gp($0, "slot").asString ?? "-",
      String(gp($0, "bytes").asInt ?? -1)] }
    XCTAssertEqual(seen, [["load", "audio", "5"], ["load", "audio", "3"], ["update", "audio", "4"], ["list", "-", "-1"]])
  }

  static let str = String(UnicodeScalar(96)) + "$STRING" + String(UnicodeScalar(96))
  static let open = String(UnicodeScalar(96)) + "$OPEN" + String(UnicodeScalar(96))

  // validate's verdict on a create whose `audio` field was lifted.
  static func validated(_ audio: Value?, strict: Bool = false, mode: String = "throw",
                        title: Value = .string("t")) -> (err: ProjectNameError?, invalid: [VMap]) {
    final class Seen {
      var all: [VMap] = []
    }
    let seen = Seen()
    let f = ValidateFeature()
    let h = Fh.make(nil, (f, vm(("strict", .bool(strict)), ("mode", .string(mode)))))
    f.onInvalid = { seen.all.append($0) }
    let create = vm(("title", .string(str)), ("audio", .string(str)))
    if !strict {
      create.entries[open] = .bool(true)
    }
    f.spec = .map(vm(("doc", .map(vm(("op", .map(vm(("create", .map(create))))))))))
    let ctx = h.utility.makeContext(["opname": "create"], h.rootctx)
    ctx.op = Operation(vm(("entity", .string("doc")), ("name", .string("create"))))
    ctx.reqdata = vm(("title", title))
    if !strict {
      ctx.reqdata.entries["password"] = .string("hunter22")
    }
    ctx.sources = audio.map { vm(("audio", $0)) } ?? VMap()
    f.preSpec(ctx)
    return (err: ctx.out["spec"].flatMap { $0 as? ProjectNameError }, invalid: seen.all)
  }

  func testValidateHoldsAnActionToWhatItsOwnRouteTakes() {
    if Fh.skipWithout("validate") { return }
    let str = Value.string(FeatureFileTransferTest.str)
    let f = ValidateFeature()
    let h = Fh.make(nil, (f, nil))
    f.spec = .map(vm(("doc", .map(vm(
      ("op", .map(vm(("create", .map(vm((FeatureFileTransferTest.open, .bool(true)), ("title", str))))))),
      ("action", .map(vm(("create", .map(vm(("publish", .map(vm(("title", .string("`$ANY`")),
        ("shelf", str)))))))))))))))
    for (action, given, lacks) in [("publish", "shelf", ""), ("publish", "title", "shelf"),
      ("", "shelf", "title"), ("copy", "title", "")] {
      let ctx = h.utility.makeContext(["opname": "create"], h.rootctx)
      ctx.op = Operation(vm(("entity", .string("doc")), ("name", .string("create"))))
      ctx.point = action.isEmpty ? VMap() : vm(("select", .map(vm(("$action", .string(action))))))
      ctx.reqdata = vm((given, .string("a")))
      f.preSpec(ctx)
      let said = (ctx.out["spec"] as? ProjectNameError)?.message
      XCTAssertEqual(said == nil, lacks.isEmpty, "\(action) given \(given)")
      XCTAssertTrue(said?.contains("field " + lacks) != false, said ?? "")
    }
  }

  func testValidateChecksABinaryFieldAsFileContent() {
    if Fh.skipWithout("validate") { return }
    XCTAssertNil(FeatureFileTransferTest.validated(.nat(BinarySource.bytes("x"))).err)
    XCTAssertNil(FeatureFileTransferTest.validated(.nat(BinarySource.bytes("x")), strict: true).err)
    XCTAssertNil(FeatureFileTransferTest.validated(.list([.nat(BinarySource.bytes("x")),
      .nat(Data([1])), .string("text")])).err)
    let wrong = FeatureFileTransferTest.validated(.int(7)).err
    XCTAssertEqual(wrong?.code, "validate_failed")
    XCTAssertTrue(wrong?.message.contains("audio to be file content") == true)
    XCTAssertTrue(FeatureFileTransferTest.validated(nil).err?.message.contains("audio") == true)
    let invalid = FeatureFileTransferTest.validated(.nat(BinarySource.bytes("SECRET-CONTENT-x1y2")),
      title: .int(5)).invalid
    XCTAssertEqual(invalid.count, 1)
    XCTAssertFalse(invalid.contains { jsonify(.map($0), indent: 0).contains("SECRET-CONTENT") })

    for mode in ["throw", "report"] {
      for (title, count) in [(Value.string("t"), 1), (Value.int(5), 2)] {
        let told = FeatureFileTransferTest.validated(.int(7), mode: mode, title: title)
        XCTAssertEqual("report" == mode, told.err == nil)
        XCTAssertEqual(told.invalid.count, 1, mode)
        let report = Value.map(told.invalid.first ?? VMap())
        let errs = (gp(report, "errs").asList?.items ?? []).map { $0.asString ?? "" }
        XCTAssertEqual(errs.count, count, mode)
        XCTAssertTrue(errs.first?.contains("audio to be file content") == true, mode)
        XCTAssertEqual(gp(gp(report, "data"), "password").asString, "[redacted]", mode)
      }
    }
  }
}
