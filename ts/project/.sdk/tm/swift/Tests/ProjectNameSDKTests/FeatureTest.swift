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
    let cancel: () -> Void = {
      self.lock.lock()
      self.n += 1
      self.lock.unlock()
    }
    res.asMap!.entries["cancel"] = .nat(cancel)
    return res
  }

  // Waits a second at most for a let-go another thread owes.
  func settle() -> Int {
    for _ in 0..<200 where 0 == count {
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
  var query: VMap?
  var headers: VMap?
  var body: Value?
  var ctrl: VMap?
  var reqmatch: VMap?
  var reqdata: VMap?
  var point: VMap?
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

// --- netsim ------------------------------------------------------------------

final class FeatureNetsimTest: XCTestCase {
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
    for shape in ["no reader", "read by its json", "read by its text", "another type than JSON"] {
      let held = FhLetGo()
      let rec = FhRecorder()
      rec.reply = { _, _ in
        let res = held.held(200)
        let m = res.asMap!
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
      "no reader": 1, "read by its json": 0, "read by its text": 0, "another type than JSON": 0,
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
    let res = h.op(FhOpSpec(op: "list", path: "/w"))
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
    _ = h.op(FhOpSpec(op: "list", path: "/w", ctrl: ctrl))
    while paging.entries["hasMore"] == .bool(true) && rec.calls.count < 4 {
      _ = h.op(FhOpSpec(op: "list", path: "/w", ctrl: ctrl))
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
    _ = h.op(FhOpSpec(op: "load", path: "/w/1"))
    XCTAssertFalse(rec.url(0).contains("page="))
  }

  func testInactiveStampsNothing() {
    if Fh.skipWithout("paging") { return }
    let rec = FhRecorder()
    let h = Fh.make(rec.fetch, (PagingFeature(), vm(("active", .bool(false)))))
    _ = h.op(FhOpSpec(op: "list", path: "/w"))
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
    _ = h.op(FhOpSpec(op: "list", path: "/widget", ctrl: ctrl, point: point))
    XCTAssertNil(pg.entries["foreign"], "a declared server's link was not followed")
    XCTAssertEqual(.bool(true), pg.entries["hasMore"])
    _ = h.op(FhOpSpec(op: "list", path: "/widget", ctrl: ctrl, point: point))
    XCTAssertEqual(["http://api.test/widget?page=1", "https://files.api.test/v1/widget?after=b3"],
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
    _ = h.op(FhOpSpec(op: "list", path: "/widget", ctrl: ctrl, point: point))
    _ = h.op(FhOpSpec(op: "list", path: "/widget", ctrl: ctrl, point: point))
    XCTAssertEqual(.string("https://files.api.test/v1/widget?after=c4"), pg.entries["next"])
    _ = h.op(FhOpSpec(op: "list", path: "/widget", ctrl: ctrl, point: point))
    XCTAssertEqual(["http://api.test/widget?page=1", "https://files.api.test/v1/widget?after=b3",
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
