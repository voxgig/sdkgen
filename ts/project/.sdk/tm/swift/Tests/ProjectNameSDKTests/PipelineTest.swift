// Direct unit tests for the operation-pipeline utilities: the error and edge
// branches (missing spec/response/result, 4xx handling, transport failures,
// featureAdd ordering, auth placement) a normal success-path op never
// reaches. API-agnostic. Swift twin of the go pipeline_test.go.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class PipelineTest: XCTestCase {
  // --- helpers ------------------------------------------------------------

  private func plClient(_ sdkopts: VMap?) -> (ProjectNameSDK, Utility) {
    let client = try! ProjectNameSDK.testSDK(nil, SdkRunner.atPath(sdkopts))
    return (client, client.getUtility())
  }

  private func plCtx(_ client: ProjectNameSDK, _ utility: Utility, _ ctrl: VMap?) -> Context {
    var ctxmap: [String: Any?] = ["opname": "load", "client": client, "utility": utility]
    if let ctrl = ctrl { ctxmap["ctrl"] = ctrl }
    return utility.makeContext(ctxmap, client.getRootCtx())
  }

  private func errCode(_ act: () throws -> Void) -> String {
    do { try act(); return "" } catch let e as ProjectNameError { return e.code } catch { return "" }
  }

  private func plResponse(_ status: Int, _ data: Value, _ headers: VMap?) -> VMap {
    let h = VMap()
    if let headers = headers {
      for (k, v) in headers.entries { h.entries[k.lowercased()] = v }
    }
    let m = VMap()
    m.entries["status"] = .int(Int64(status))
    m.entries["statusText"] = .string(status >= 400 ? "ERR" : "OK")
    m.entries["body"] = .string("not-used")
    m.entries["json"] = .nat({ () -> Value in data } as NativeCall0)
    m.entries["headers"] = .map(h)
    return m
  }

  // --- makePoint allow list ----------------------------------------------

  func testAllowListEntryMayNameAnAction() {
    let (client, utility) = plClient(nil)
    let plain = vm(
      ("method", .string("GET")),
      ("parts", .list([.string("episode"), .string("{id}")])),
      ("select", .map(vm(("exist", .list([.string("id")]))))))
    let audio = vm(
      ("method", .string("GET")),
      ("parts", .list([.string("episode"), .string("{id}"), .string("audio")])),
      ("select", .map(vm(("exist", .list([.string("id")])), ("$action", .string("audio"))))))

    // The selected point, or the error code.
    func point(_ allow: String, _ reqmatch: VMap) -> Any? {
      let ctx = plCtx(client, utility, nil)
      ctx.op = Operation(vm(
        ("name", .string("load")),
        ("entity", .string("episode")),
        ("input", .string("match")),
        ("points", .list([.map(plain), .map(audio)]))))
      // Options of its own, read as given: a context with no table.
      ctx.optable = nil
      ctx.options = SdkRunner.atPath(vm(("allow", .map(vm(("op", .list([.string(allow)])))))))
      ctx.reqmatch = reqmatch
      ctx.match = VMap()
      do {
        return try utility.makePoint(ctx)
      } catch let e as ProjectNameError {
        return e.code
      } catch {
        return nil
      }
    }

    func audioArg() -> VMap { vm(("$action", .string("audio")), ("id", .string("e1"))) }
    func recordArg() -> VMap { vm(("id", .string("e1"))) }

    XCTAssertTrue(point("episode.load:audio", audioArg()) as? VMap === audio)
    XCTAssertEqual(point("episode.load:audio", recordArg()) as? String, "point_op_allow")
    XCTAssertTrue(point("Episode.Load:AUDIO", audioArg()) as? VMap === audio)
    XCTAssertEqual(point("episode.load:video", audioArg()) as? String, "point_op_allow")
    XCTAssertTrue(point("episode.load", audioArg()) as? VMap === audio)
    XCTAssertTrue(point("load", audioArg()) as? VMap === audio)
    XCTAssertTrue(point("load", recordArg()) as? VMap === plain)
    XCTAssertEqual(point("list", recordArg()) as? String, "point_op_allow")
  }

  // --- feature order ------------------------------------------------------

  // resolveOpts runs makeOptions over an options.feature value (map or list),
  // returning the options and the context whose table holds the order it
  // derives. The config declares each feature named here, and the server the
  // options name: makeOptions refuses any other.
  private func resolveOpts(_ feature: Value) throws -> (opts: VMap, ctx: Context) {
    let (client, utility) = plClient(nil)
    let options = SdkRunner.atPath(vm(("feature", feature)))
    let server = vm(
      ("name", optionWalk(.map(options), SdkRunner.pathOf("server.name"))),
      ("url", .string("https://order.example.test")))
    let cfg = VMap()
    cfg.entries["options"] = .map(VMap())
    cfg.entries["servers"] = .list(VList([.map(server)]))
    let generated = VMap()
    for name in ["cache", "metrics", "retry", "test"] { generated.entries[name] = .map(VMap()) }
    cfg.entries["feature"] = .map(generated)
    let ctxmap: [String: Any?] = [
      "client": client, "utility": utility, "options": options, "config": cfg,
    ]
    let ctx = utility.makeContext(ctxmap, client.getRootCtx())
    let made = try utility.makeOptions(ctx)
    return (SdkRunner.atHome(made), ctx)
  }

  // Of the active ones, as the constructor reads it: an option filled in names
  // its feature too.
  private func featureOrder(_ resolved: (opts: VMap, ctx: Context)) -> String {
    guard let list = option(resolved.ctx, DERIVED.featureorder).asList else { return "" }
    return list.items.compactMap { $0.asString }
      .filter { featureOption(resolved.ctx, $0, "active") == .bool(true) }.joined(separator: ",")
  }

  func testFeatureOrderMapIsTestFirst() {
    let feature = vm(
      ("metrics", .map(vm(("active", .bool(true))))),
      ("test", .map(vm(("active", .bool(true))))))
    XCTAssertEqual(try featureOrder(resolveOpts(.map(feature))), "test,metrics")
  }

  func testFeatureOrderArrayPreservesExplicitOrder() throws {
    let e1 = vm(("name", .string("metrics")), ("active", .bool(true)))
    let e2 = vm(("name", .string("test")), ("active", .bool(true)))
    let o = try resolveOpts(.list(VList([.map(e1), .map(e2)])))
    XCTAssertEqual(featureOrder(o), "metrics,test")
    // The list is normalized to a map for merge/init; opts are preserved.
    XCTAssertEqual(gpath(o.opts, "feature", "metrics", "active"), .bool(true))
    XCTAssertEqual(gpath(o.opts, "feature", "test", "active"), .bool(true))
  }

  func testFeatureOrderMapNoTestIsSorted() {
    let feature = vm(
      ("retry", .map(vm(("active", .bool(true))))),
      ("cache", .map(vm(("active", .bool(true))))))
    XCTAssertEqual(try featureOrder(resolveOpts(.map(feature))), "cache,retry")
  }

  // PlEntity is a minimal fake entity for the list-wrap test.
  final class PlEntity: Entity {
    let nm: String
    let made: VList
    init(_ name: String, _ made: VList) { nm = name; self.made = made }
    func getName() -> String { nm }
    func make() -> Entity { PlEntity(nm, made) }
    func data(_ newdata: Value?) -> Value {
      if let nd = newdata, !isNil(nd) { made.items.append(nd) }
      return .noval
    }
    func matchv(_ newmatch: Value?) -> Value { .noval }
  }

  // --- MakeResponse -------------------------------------------------------

  func testMakeResponseGuardsMissingSpecResponseResult() {
    let (client, utility) = plClient(nil)

    var ctx = plCtx(client, utility, nil)
    ctx.spec = nil
    ctx.response = Response(VMap())
    ctx.result = Result(nil)
    XCTAssertEqual(errCode { _ = try utility.makeResponse(ctx) }, "response_no_spec")

    ctx = plCtx(client, utility, nil)
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.response = nil
    ctx.result = Result(nil)
    XCTAssertEqual(errCode { _ = try utility.makeResponse(ctx) }, "response_no_response")

    ctx = plCtx(client, utility, nil)
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.response = Response(VMap())
    ctx.result = nil
    XCTAssertEqual(errCode { _ = try utility.makeResponse(ctx) }, "response_no_result")
  }

  func testMakeResponse4xxSetsResultErrAndCopiesHeaders() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.response = Response(plResponse(404, .noval, vm(("x-a", .string("1")))))
    ctx.result = Result(nil)
    _ = try? utility.makeResponse(ctx)
    XCTAssertNotNil(ctx.result!.err)
    XCTAssertEqual(ctx.result!.status, 404)
    XCTAssertEqual(ctx.result!.headers.entries["x-a"], .string("1"))
  }

  func testMakeResponse2xxParsesBodyAndMarksOk() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.response = Response(plResponse(200, .map(vm(("v", .int(1)))), nil))
    ctx.result = Result(nil)
    _ = try? utility.makeResponse(ctx)
    XCTAssertTrue(ctx.result!.ok)
    XCTAssertEqual(ctx.result!.body.asMap?.entries["v"], .int(1))
  }

  // A failed call's answer that offers no json(): no step reads its body.
  func testMakeResponseLetsGoAnUnreadAnswerToAFailedCallOnce() {
    var shapes: [String: Int] = [:]
    for shape in ["its own error", "a failed status", "read by its json"] {
      let (client, utility) = plClient(nil)
      let ctx = plCtx(client, utility, nil)
      var released = 0
      let answer = plResponse("its own error" == shape ? 200 : 503, .noval, nil)
      if "read by its json" != shape {
        answer.entries.removeValue(forKey: "json")
      }
      if "its own error" == shape {
        answer.entries["err"] = .nat(ctx.makeError("own", "own"))
      }
      let cancel: () -> Void = { released += 1 }
      answer.entries["cancel"] = .nat(cancel)
      ctx.spec = Spec(vm(("step", .string("s"))))
      ctx.point = vm(("response", .map(vm(("kind", .string("its own error" == shape ? "raw" : "json"))))))
      ctx.response = Response(answer)
      ctx.result = Result(nil)
      _ = try? utility.makeResponse(ctx)
      XCTAssertNotNil(ctx.result?.err, shape + ": the call did not fail")
      shapes[shape] = released
    }
    XCTAssertEqual(shapes, ["its own error": 1, "a failed status": 1, "read by its json": 0])
  }

  func testMakeResponseRecordsToCtrlExplain() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, vm(("explain", .map(VMap()))))
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.response = Response(plResponse(200, .map(vm(("v", .int(2)))), nil))
    ctx.result = Result(nil)
    _ = try? utility.makeResponse(ctx)
    XCTAssertNotNil(ctx.ctrl.explain?.entries["result"])
  }

  // --- MakeResult ----------------------------------------------------------

  func testMakeResultGuardsMissingSpecResult() {
    let (client, utility) = plClient(nil)

    var ctx = plCtx(client, utility, nil)
    ctx.spec = nil
    ctx.result = Result(nil)
    XCTAssertEqual(errCode { _ = try utility.makeResult(ctx) }, "result_no_spec")

    ctx = plCtx(client, utility, nil)
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.result = nil
    XCTAssertEqual(errCode { _ = try utility.makeResult(ctx) }, "result_no_result")
  }

  func testMakeResultListOpWrapsResdataIntoEntities() {
    let (client, utility) = plClient(nil)
    let made = VList()
    let ctx = plCtx(client, utility, nil)
    ctx.op = Operation(vm(("entity", .string("x")), ("name", .string("list"))))
    let ent = PlEntity("x", made)
    ctx.entity = ent
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.result = Result(vm(("resdata",
      .list([.map(vm(("a", .int(1)))), .map(vm(("a", .int(2))))]))))
    let result = withExtendedLifetime(ent) { try! utility.makeResult(ctx) }
    XCTAssertEqual(result.resdata.asList?.items.count, 2)
    XCTAssertEqual(made.items.count, 2)
  }

  func testMakeResultEmptyListYieldsEmptyResdata() {
    let (client, utility) = plClient(nil)
    let made = VList()
    let ctx = plCtx(client, utility, nil)
    ctx.op = Operation(vm(("entity", .string("x")), ("name", .string("list"))))
    let ent = PlEntity("x", made)
    ctx.entity = ent
    ctx.spec = Spec(vm(("step", .string("s"))))
    ctx.result = Result(vm(("resdata", .list([]))))
    let result = withExtendedLifetime(ent) { try! utility.makeResult(ctx) }
    XCTAssertEqual(result.resdata.asList?.items.count, 0)
  }

  // An entity of this API, made through the base every entity extends.
  private func plAnEntity(_ client: ProjectNameSDK) throws -> ProjectNameEntityBase {
    guard let name = client.getRootCtx().config?.entries["entity"]?.asMap?.entries.keys.first else {
      throw XCTSkip("this SDK has no entity")
    }
    return ProjectNameEntityBase(client, nil, name)
  }

  final class PlFired {
    var names: [String] = []
  }

  // A hook that records each name it fires, in front of the utility's own.
  private func plRecording(_ utility: Utility) -> PlFired {
    let fired = PlFired()
    let hook = utility.featureHook!
    utility.featureHook = { ctx, name in
      fired.names.append(name)
      hook(ctx, name)
    }
    return fired
  }

  // These records as a list operation's result, shaped by makeResult.
  private func plListed(_ client: ProjectNameSDK, _ ent: Entity, _ records: [Value]) throws -> [Value] {
    let utility = client.getRootCtx().utility!
    let ctx = utility.makeContext(["opname": "list", "entity": ent], client.getRootCtx())
    ctx.spec = Spec(vm(("step", .string(""))))
    ctx.result = Result(vm(("resdata", .list(VList(records)))))
    return try withExtendedLifetime(ent) { try utility.makeResult(ctx).resdata.asList?.items ?? [] }
  }

  private func plEntity(_ v: Value) -> ProjectNameEntityBase? {
    guard case .native(let ref) = v else { return nil }
    return ref.value as? ProjectNameEntityBase
  }

  private func plItems() -> [Value] {
    (0..<3).map { .map(vm(("id", .string("item\($0)")))) }
  }

  func testListedRecordIsOneEntityOnTheClientUtilityWithEachHookOnce() throws {
    let client = try ProjectNameSDK.testSDK(nil, nil)
    let ent = try plAnEntity(client)
    let utility = client.getRootCtx().utility!
    let fired = plRecording(utility)
    let listed = try plListed(client, ent, plItems())
    let counts = ["PostConstructEntity", "SetData", "GetData"].map { name in
      fired.names.filter { $0 == name }.count
    }
    XCTAssertEqual(counts, [3, 3, 3], "PostConstructEntity, SetData and GetData fired \(counts) times for 3 records")
    XCTAssertEqual(listed.count, 3)
    for (i, v) in listed.enumerated() {
      let held = plEntity(v)
      XCTAssertTrue(held?.utility === utility, "listed record \(i) holds a utility of its own, not the client's")
      XCTAssertEqual(jsonify(held?.data(nil) ?? .noval), jsonify(plItems()[i]))
    }
  }

  func testEntitySeesAUtilityMemberTheClientSetsAfterTheEntityWasMade() throws {
    let client = try ProjectNameSDK.testSDK(nil, nil)
    let ent = try plAnEntity(client)
    let fired = plRecording(client.getRootCtx().utility!)
    ent.data(.map(vm(("id", .string("item0")))))
    XCTAssertEqual(fired.names, ["SetData", "GetData"],
      "expected SetData and GetData through the client's hook, got \(fired.names)")
  }

  // --- MakeRequest ----------------------------------------------------------

  private func utilWith(_ client: ProjectNameSDK, _ fetcher: @escaping FetcherFunc) -> Utility {
    let u = client.getUtility()
    u.fetcher = fetcher
    return u
  }

  private func reqSpec() -> Spec {
    return Spec(vm(
      ("base", .string("http://h")), ("path", .string("a")), ("method", .string("GET")),
      ("headers", .map(VMap())), ("step", .string("s"))))
  }

  func testMakeRequestGuardsMissingSpec() {
    let (client, _) = plClient(nil)
    let utility = utilWith(client) { _, _, _ in .map(self.plResponse(200, .noval, nil)) }
    let ctx = plCtx(client, utility, nil)
    ctx.spec = nil
    XCTAssertEqual(errCode { _ = try utility.makeRequest(ctx) }, "request_no_spec")
  }

  func testMakeRequestTransportErrorCarriedOnResponse() {
    let (client, _) = plClient(nil)
    let utility = utilWith(client) { ctx2, _, _ in throw ctx2.makeError("boom", "boom") }
    let ctx = plCtx(client, utility, nil)
    ctx.spec = reqSpec()
    let resp = try! utility.makeRequest(ctx)
    XCTAssertEqual((resp.err as? ProjectNameError)?.code, "boom")
  }

  func testMakeRequestNullTransportResultBecomesResponseError() {
    let (client, _) = plClient(nil)
    let utility = utilWith(client) { _, _, _ in .noval }
    let ctx = plCtx(client, utility, nil)
    ctx.spec = reqSpec()
    let resp = try! utility.makeRequest(ctx)
    XCTAssertNotNil(resp.err)
  }

  func testMakeRequestNormalTransportResponseWrapped() {
    let (client, _) = plClient(nil)
    let utility = utilWith(client) { _, _, _ in .map(self.plResponse(200, .map(vm(("a", .int(1)))), nil)) }
    let ctx = plCtx(client, utility, nil)
    ctx.spec = reqSpec()
    let resp = try! utility.makeRequest(ctx)
    XCTAssertEqual(resp.status, 200)
  }

  func testMakeRequestRecordsFetchdefToCtrlExplain() {
    let (client, _) = plClient(nil)
    let utility = utilWith(client) { _, _, _ in .map(self.plResponse(200, .noval, nil)) }
    let ctx = plCtx(client, utility, vm(("explain", .map(VMap()))))
    ctx.spec = reqSpec()
    _ = try! utility.makeRequest(ctx)
    XCTAssertNotNil(ctx.ctrl.explain?.entries["fetchdef"])
  }

  func testAFilePointsJsonErrorIsReadPastAByteOrderMark() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    var chunks = [Data("\u{FEFF}{\"id\":\"e1\"}".utf8)]
    let read: () throws -> Data? = { chunks.isEmpty ? nil : chunks.removeFirst() }
    ctx.point = vm(("response", .map(vm(("kind", .string("raw")), ("binary", .bool(true))))))
    ctx.response = Response(vm(("status", .int(422)), ("stream", .nat(read))))
    ctx.result = Result(vm(("status", .int(422))))
    _ = utility.resultBody(ctx)
    XCTAssertEqual(ctx.result?.body.asMap?.entries["id"]?.asString, "e1")
  }

  // --- an answer and its body ---------------------------------------------
  // A transport may answer with its json alone, as the README's does.

  private func plOutcome(_ ok: Bool, _ body: Value, _ code: String) -> Value {
    return .list([.bool(ok), isNil(body) ? .null : body, .string(code)])
  }

  // What an operation and a raw request make of an answer, twice each, and the
  // calls of its json.
  private func readAnswer(_ more: VMap, _ feature: VMap) throws -> ([Value], Int) {
    var calls = 0
    let fetch: SystemFetch = { _, _ in
      let res = vm(("status", .int(200)), ("statusText", .string("OK")), ("headers", .map(VMap())))
      res.entries["json"] = .nat({ () -> Value in
        calls += 1
        return .map(vm(("id", .string("mock01"))))
      } as NativeCall0)
      for (k, v) in more.entries { res.entries[k] = v }
      return .map(res)
    }
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string("http://h")), ("auth", .map(vm(("active", .bool(false))))),
      ("feature", .map(feature)), ("system", .map(vm(("fetch", .nat(fetch))))))))
    let utility = client.getUtility()
    var out: [Value] = []
    for _ in 0..<2 {
      let ctx = plCtx(client, utility, nil)
      ctx.spec = reqSpec()
      _ = try utility.makeRequest(ctx)
      _ = try utility.makeResponse(ctx)
      let result = try XCTUnwrap(ctx.result)
      out.append(plOutcome(result.ok, result.body, SdkRunner.errCode(result.err)))
      let res = client.direct(vm(("path", .string("b"))))
      out.append(plOutcome(gp(res, "ok") == .bool(true), gp(res, "data"), ""))
      XCTAssertTrue(isNil(gp(res, "err")), "direct: \(gp(res, "err"))")
    }
    return (out, calls)
  }

  private func readAnswers(_ cached: Bool) throws {
    let record: Value = .map(vm(("id", .string("mock01"))))
    // A project may start retry or the cache for every client.
    let feature = vm(
      ("retry", .map(vm(("active", .bool(false))))),
      ("cache", .map(vm(("active", .bool(cached)), ("ttl", .int(10000))))))
    // An answer, what is made of it, and the calls of its json without the
    // cache and with it.
    let answers: [(name: String, more: VMap, ok: Bool, body: Value, code: String, calls: Int, cached: Int)] = [
      ("one that names no body", VMap(), true, record, "", 4, 2),
      ("a null body", vm(("body", .null)), true, .null, "", 0, 0),
      ("a 204", vm(("status", .int(204))), true, .null, "", 0, 0),
      ("no length", vm(("headers", .map(vm(("Content-Length", .string("0")))))), true, .null, "", 0, 0),
      ("an HTTP failure", vm(("status", .int(500))), false, record, "request_status", 4, 4),
    ]
    for answer in answers {
      let once = [plOutcome(answer.ok, answer.body, answer.code), plOutcome(answer.ok, answer.body, "")]
      let (read, calls) = try readAnswer(answer.more, feature)
      XCTAssertEqual(read, once + once, answer.name)
      XCTAssertEqual(calls, cached ? answer.cached : answer.calls, answer.name)
    }
  }

  func testAnAnswerIsReadByItsJsonUnlessItSaysItHasNoBody() throws {
    try readAnswers(false)
  }

  func testAnAnswerReadsTheSameThroughTheCache() throws {
    if isNil(gp(gp(SdkConfig.makeConfig(), "feature"), "cache")) {
      throw XCTSkip("no cache in this SDK")
    }
    try readAnswers(true)
  }

  // An answer direct() does not read is let go once: one of no content, one of
  // bytes.
  func testDirectLetsGoAnAnswerItDoesNotReadOnce() throws {
    var shapes: [String: Int] = [:]
    for shape in ["no content", "a stream"] {
      var released = 0
      let fetcher: FetcherFunc = { _, _, _ in
        let res = VMap()
        res.entries["status"] = .int("no content" == shape ? 204 : 200)
        res.entries["statusText"] = .string("OK")
        res.entries["headers"] = .map(vm(("content-type", .string("application/octet-stream"))))
        let reader: () throws -> Data? = { nil }
        res.entries["stream"] = .nat(reader)
        let cancel: () -> Void = { released += 1 }
        res.entries["cancel"] = .nat(cancel)
        return .map(res)
      }
      let client = try ProjectNameSDK(SdkRunner.atPath(vm(
        ("auth", .map(vm(("active", .bool(false))))),
        ("base", .string("http://direct.test/api")),
        ("allow", .map(vm(("op", .list([.string("direct")]))))),
        // A cache would read the answer itself.
        ("feature", .map(vm(("cache", .map(vm(("active", .bool(false)))))))),
        ("utility", .map(vm(("fetcher", .nat(fetcher))))))))
      let res = client.direct(vm(("path", .string("/thing"))))
      XCTAssertEqual(res.entries["ok"], .bool(true), shape)
      shapes[shape] = released
    }
    XCTAssertEqual(shapes, ["no content": 1, "a stream": 1])
  }

  // --- prepareBody --------------------------------------------------------

  // The point is what the generated config holds for an update whose definition
  // declares no body.
  private func undeclaredBodySpec(_ data: VMap, _ call: VMap? = nil) throws -> Spec {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    func arg(_ kind: String, _ name: String, _ orig: String) -> Value {
      return .list([.map(vm(("name", .string(name)), ("orig", .string(orig)), ("kind", .string(kind))))])
    }
    let args = vm(
      ("params", arg("param", "id", "id")),
      ("header", arg("header", "trace", "X-Trace")),
      ("query", arg("query", "full", "full")),
      ("path", .list([.map(vm(("name", .string("id"))))])))
    ctx.op = Operation(vm(("name", .string("update")), ("input", .string("data"))))
    ctx.point = vm(
      ("method", .string("PUT")),
      ("parts", .list([.string("thing"), .string("{id}"), .string("seen")])),
      ("params", .list([.string("id")])),
      ("args", .map(args)),
      ("transform", .map(vm(("req", .string("`reqdata`")), ("res", .string("`body`"))))),
      ("body", .map(vm(("kind", .string("none"))))))
    ctx.reqdata = data
    ctx.ctrl.headers = call
    let spec = reqSpec()
    spec.method = "PUT"
    spec.headers = ownHeaders(call)
    ctx.spec = spec
    spec.params = utility.prepareParams(ctx)
    spec.body = try utility.prepareBody(ctx)
    _ = try utility.makeFetchDef(ctx)
    return spec
  }

  // The call's own headers, or else the client's.
  private func ownHeaders(_ call: VMap? = nil) -> VMap {
    let headers = VMap()
    for (key, val) in (call ?? vm(("content-type", .string("application/json")))).entries {
      headers.entries[key] = val
    }
    return headers
  }

  func testPrepareBodyUndeclaredSendsTheArgumentsWithoutOne() throws {
    let spec = try undeclaredBodySpec(
      vm(("id", .string("t1")), ("trace", .string("a1")), ("full", .bool(true))))
    XCTAssertTrue(spec.body.isNoval)
    XCTAssertTrue(SdkRunner.deepEqual(.map(spec.headers), .map(VMap())))
    XCTAssertTrue(SdkRunner.deepEqual(.map(spec.params), .map(vm(("id", .string("t1"))))))
  }

  func testPrepareBodyWithoutOneTheContentTypeACallPassesItselfStays() throws {
    let own = vm(("Content-Type", .string("text/plain")))
    let spec = try undeclaredBodySpec(vm(("id", .string("t1"))), own)
    XCTAssertTrue(spec.body.isNoval)
    XCTAssertTrue(SdkRunner.deepEqual(.map(spec.headers), .map(own)))
  }

  func testPrepareBodyUndeclaredIsSentForANameBeyondTheArguments() throws {
    let spec = try undeclaredBodySpec(
      vm(("id", .string("t1")), ("trace", .string("a1")), ("note", .string("n"))))
    XCTAssertTrue(SdkRunner.deepEqual(spec.body, .map(vm(("note", .string("n"))))))
    XCTAssertTrue(SdkRunner.deepEqual(
      .map(spec.headers), .map(vm(("content-type", .string("application/json"))))))
  }

  // The body of a point that declares one field, a file where it is named so, or
  // the error's code and message.
  private func plBody(_ kind: String, _ name: String, _ val: Value, _ style: Value = .noval) -> String {
    let (client, utility) = plClient(nil)
    utility.multipartBoundary = { _ in "B" }
    let ctx = plCtx(client, utility, nil)
    ctx.op = Operation(vm(("name", .string("create")), ("input", .string("data"))))
    let field = vm(("name", .string(name)), ("binary", .bool("file" == name)), ("style", style))
    ctx.point = vm(
      ("transform", .map(vm(("req", .string("`reqdata`"))))),
      ("body", .map(vm(("kind", .string(kind)), ("fields", .list([.map(field)]))))))
    ctx.reqdata = vm((name, val))
    ctx.spec = reqSpec()
    do {
      let body = try utility.prepareBody(ctx)
      return isNil(body) ? "none" : String(decoding: toBytes(body), as: UTF8.self)
    } catch let err as ProjectNameError {
      return err.code + " " + err.message
    } catch {
      return "\(error)"
    }
  }

  private func plStream() -> Value {
    let reader: () throws -> Data? = { nil }
    return .nat(reader)
  }

  // Each value beside the name its refusal gives.
  private func plFormless() -> [(Value, String)] {
    let call: () -> Int = { 1 }
    return [(.nat(URL(string: "file:///a.txt")!), "URL"), (.nat(Date()), "Date"), (.nat(call), "\(type(of: call))")]
  }

  func testAFileOfAMultipartIsTakenOrRefusedAsAWholeBodyIs() throws {
    if nil == plClient(nil).1.codec["multipart"] { throw XCTSkip("this SDK sends no multipart") }
    let taken: [(Value, [String])] = [
      (.string("hi"), ["hi"]), (.nat(Data("hi".utf8)), ["hi"]), (.nat([UInt8]("hi".utf8)), ["hi"]),
      (.nat(BinarySource.bytes("hi")), ["hi"]), (.int(7), ["7"]), (.nat(UInt8(7)), ["7"]), (.bool(true), ["true"]),
      (.map(vm(("a", .list([.int(1)])))), ["{\"a\":[1]}"]), (.list([.string("a"), .null, .int(2)]), ["a", "2"]),
    ]
    for (val, texts) in taken {
      let parts = texts.map {
        "--B\r\nContent-Disposition: form-data; name=\"file\"\r\nContent-Type: application/octet-stream\r\n\r\n\($0)\r\n"
      }
      XCTAssertEqual(plBody("multipart", "file", val), parts.joined() + "--B--\r\n")
    }
    let streams: [Value] = [plStream(), .nat(InputStream(data: Data())), .list([.string("a"), plStream()])]
    for val in streams {
      let said = plBody("multipart", "file", val)
      XCTAssertTrue(said.hasPrefix("binary_feature_inactive ") && said.hasSuffix("The multipart field \"file\" holds a " +
        "stream, which needs the binary feature: pass bytes or a source."), said)
    }
    for (val, kind) in plFormless() {
      for (given, place) in [(val, "file"), (Value.list([.string("a"), val]), "file.1")] {
        let said = plBody("multipart", "file", given)
        XCTAssertTrue(said.hasPrefix("request_body_encode ") && said.hasSuffix(
          "request body: the value of \"\(place)\" has no JSON form (\(kind))"), said)
      }
    }
  }

  func testAWholeRawBodyWithoutAFormIsRefused() throws {
    for (val, kind) in plFormless() {
      let said = plBody("raw", "$body", val)
      XCTAssertTrue(said.hasPrefix("request_body_encode ") && said.hasSuffix(
        "request body: the value has no JSON form (\(kind))"), said)
    }
    XCTAssertEqual(plBody("raw", "$body", .nat(Decimal(5))), "5")
    XCTAssertEqual(plBody("raw", "$body", .nat(Data("hi".utf8))), "hi")
  }

  func testAFormRefusesAStreamAndAFileWithoutAForm() throws {
    if nil == plClient(nil).1.codec["form"] { throw XCTSkip("this SDK sends no form") }
    XCTAssertEqual(plBody("form", "file", .nat(Decimal(5))), "file=5")
    XCTAssertTrue(plBody("form", "v", plStream()).hasPrefix("binary_source_refused "))
    XCTAssertTrue(plBody("form", "file", plFormless()[0].0).hasPrefix("request_body_encode "))
  }

  // --- makeFetchDef -------------------------------------------------------

  private func sentHeaders(_ method: String, _ body: Value = .noval, _ call: VMap? = nil) throws -> Value {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.ctrl.headers = call
    let spec = reqSpec()
    spec.method = method
    spec.body = body
    spec.headers = ownHeaders(call)
    ctx.spec = spec
    return try utility.makeFetchDef(ctx).entries["headers"] ?? .noval
  }

  func testMakeFetchDefWriteOrDeleteWithoutABodyStatesNoContentType() throws {
    for method in ["POST", "PUT", "PATCH", "DELETE"] {
      let sent = try sentHeaders(method)
      XCTAssertTrue(SdkRunner.deepEqual(sent, .map(VMap())), method)
    }
  }

  func testMakeFetchDefDeleteWithoutABodyKeepsTheContentTypeItsCallPasses() throws {
    let own = vm(("Content-Type", .string("text/plain")))
    let sent = try sentHeaders("DELETE", .noval, own)
    XCTAssertTrue(SdkRunner.deepEqual(sent, .map(own)))
  }

  func testMakeFetchDefDeleteWithABodyKeepsThatOfTheClientAsAGetOrAHeadDoesWithoutOne() throws {
    let removed = try sentHeaders("DELETE", .map(vm(("x", .string("1")))))
    let read = try sentHeaders("GET")
    let asked = try sentHeaders("HEAD")
    XCTAssertTrue(SdkRunner.deepEqual(removed, .map(ownHeaders())))
    XCTAssertTrue(SdkRunner.deepEqual(read, .map(ownHeaders())))
    XCTAssertTrue(SdkRunner.deepEqual(asked, .map(ownHeaders())))
  }

  // With no origin in the base, a path that starts with // names a host.
  func testMakeUrlFollowedLinkIsSentAsWrittenAndNamesNoHost() throws {
    let (client, utility) = plClient(nil)
    for (base, path, url) in [
      ("http://h", "/v1//a", "http://h/v1//a"),
      ("http://h", "//other.test/a", "http://h//other.test/a"),
      ("", "//other.test/a", "/other.test/a"),
    ] {
      let ctx = plCtx(client, utility, nil)
      let spec = Spec(vm(("base", .string(base)), ("path", .string(path))))
      spec.followed = true
      ctx.spec = spec
      ctx.result = Result(nil)
      XCTAssertEqual(try utility.makeUrl(ctx), url)
    }
  }

  func testMakeUrlTheParametersFollowTheQueryAPathHolds() {
    let (client, utility) = plClient(nil)
    func asked(_ path: String, _ query: VMap) -> String {
      let ctx = plCtx(client, utility, nil)
      let spec = Spec(vm(("base", .string("http://h")), ("path", .string(path)),
        ("params", .map(vm(("id", .string("u1"))))), ("query", .map(query))))
      spec.authquery = ["api_key"]
      ctx.spec = spec
      let result = Result(nil)
      ctx.result = result
      var url = ""
      let code = errCode { url = try utility.makeUrl(ctx) }
      XCTAssertNil(result.resmatch?.entries["api_key"])
      return "" == code ? url : code
    }
    XCTAssertEqual(asked("/x?page=2", VMap()), "http://h/x?page=2")
    XCTAssertEqual(asked("/x?page=2", vm(("size", .string("5")))), "http://h/x?page=2&size=5")
    XCTAssertEqual(asked("/x?page=2", vm(("api_key", .string("KEY01")))), "http://h/x?page=2&api_key=KEY01")
    XCTAssertEqual(asked("/x?page=2#top", vm(("size", .string("5")))), "http://h/x?page=2&size=5#top")
    XCTAssertEqual(asked("/x?", vm(("size", .string("5")))), "http://h/x?size=5")
    XCTAssertEqual(asked("/x/?next=https://a/b", VMap()), "http://h/x/?next=https://a/b")
    XCTAssertEqual(asked("/x/{id}?user={id}", VMap()), "http://h/x/u1?user=u1")
    XCTAssertEqual(asked("/x?user={name}", VMap()), "url_param_missing")
    let nulls = vm(("m", .map(vm(("a", .int(1)), ("b", .null)))), ("q", .list([.string("a"), .null, .string("b")])))
    XCTAssertEqual(asked("/x", nulls), "http://h/x?a=1&b=&q=a&q=&q=b")
  }

  func testMakeUrlAListOrAMapInAPathGoesOutInTheSimpleStyleAndAnEmptyOneFillsNothing() {
    let (client, utility) = plClient(nil)
    func asked(_ id: Value) -> String {
      let ctx = plCtx(client, utility, nil)
      ctx.spec = Spec(vm(("base", .string("http://h")), ("path", .string("/x/{id}")),
        ("params", .map(vm(("id", id))))))
      ctx.result = Result(nil)
      var url = ""
      let code = errCode { url = try utility.makeUrl(ctx) }
      return "" == code ? url : code
    }
    let map = vm(("r", .int(1)), ("g", .bool(true)), ("n", .null))
    XCTAssertEqual(asked(.list([.string("a"), .string("b c")])), "http://h/x/a,b%20c")
    XCTAssertEqual(asked(.map(map)), "http://h/x/g,true,r,1")
    XCTAssertEqual(asked(.string("a,b")), "http://h/x/a%2Cb")
    XCTAssertEqual(asked(.list([])), "url_param_missing")
  }

  // The one argument a point declares, named q.
  private func plPoint(_ kind: String, _ more: (String, Value)...) -> VMap {
    let own = vm(("name", .string("q")), ("orig", .string("q")))
    for (key, val) in more { own.entries[key] = val }
    return vm(("args", .map(vm((kind, .list([.map(own)]))))))
  }

  // The path and the query of a request that sends a value in both.
  private func plAsked(_ val: Value, _ point: VMap? = nil, _ id: Value? = nil) -> String {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.point = point
    ctx.spec = Spec(vm(("base", .string("http://h")), ("path", .string("/x/{id}")),
      ("params", .map(vm(("id", id ?? val)))), ("query", .map(vm(("q", val))))))
    ctx.result = Result(nil)
    var url = ""
    let code = errCode { url = try utility.makeUrl(ctx) }
    return "" == code ? url.replacingOccurrences(of: "http://h/x/", with: "") : code
  }

  private func plQuery(_ given: String, _ style: String, _ explode: Value) throws -> String {
    let point = plPoint("query", ("style", .string(style)), ("explode", explode))
    let sent = plAsked(try JSON.parse(given), point, Value.int(1))
    XCTAssertTrue(sent.hasPrefix("1"), sent)
    return String(sent.drop(while: { "?" != $0 }).dropFirst())
  }

  func testAListOrAMapInsideAnotherGoesOutAsItsJsonText() throws {
    let (client, utility) = plClient(nil)
    let one = "{\"t\":\"a\\\"b, c\",\"n\":null,\"d\":[1,2.5]}"
    let rows: [(String, [String], [String])] = [
      ("{\"a\":{\"b\":1}}", ["a", "{\"b\":1}"], ["a"]),
      ("[{\"a\":1},2]", ["{\"a\":1}", "2"], ["q", "q"]),
      ("[[1,2],[3]]", ["[1,2]", "[3]"], ["q", "q"]),
      ("{\"a\":[1,2]}", ["a", "[1,2]"], ["a"]),
      ("[[],{}]", ["[]", "{}"], ["q", "q"]),
      ("[" + one + "]", [one], ["q"]),
    ]
    for (given, texts, names) in rows {
      let val = try JSON.parse(given)
      let sent = texts.map { escurl(.string($0)) }
      // The names of a map stand beside its values.
      let pairs = zip(names, sent.suffix(names.count)).map { $0 + "=" + $1 }
      XCTAssertEqual(plAsked(val), sent.joined(separator: ",") + "?" + pairs.joined(separator: "&"))

      let ctx = plCtx(client, utility, nil)
      ctx.point = plPoint("cookie")
      ctx.reqmatch = vm(("q", val))
      ctx.ctrl.headers = vm(("X-A", val))
      let headers = utility.prepareHeaders(ctx)
      XCTAssertEqual(headers.entries["X-A"]?.asString, texts.joined(separator: ","))
      XCTAssertEqual(headers.entries["cookie"]?.asString, pairs.joined(separator: "; "))
    }
  }

  func testAListOrAMapInsideAnotherGoesOutSoUnderEachStyleOfAQuery() throws {
    let one = "%7B%22b%22%3A1%7D"
    let two = "%5B1%2C2%5D"
    let names = "{\"a\":{\"b\":1},\"c\":[1,2]}"
    let items = "[{\"b\":1},[1,2],3]"
    let rows: [(String, String, Value, String)] = [
      (names, "form", .null, "a=\(one)&c=\(two)"),
      (names, "form", .bool(false), "q=a,\(one),c,\(two)"),
      (items, "form", .bool(false), "q=\(one),\(two),3"),
      (items, "spaceDelimited", .bool(false), "q=\(one)%20\(two)%203"),
      (items, "pipeDelimited", .bool(false), "q=\(one)%7C\(two)%7C3"),
      (items, "tabDelimited", .bool(false), "q=\(one)%09\(two)%093"),
    ]
    for (given, style, explode, want) in rows {
      XCTAssertEqual(try plQuery(given, style, explode), want, style)
    }
  }

  func testUnderDeepObjectAListOfPlainValuesInAMapIsItsItems() throws {
    let rows: [(String, String)] = [
      ("[500,1000]", "500,1000"), ("[\"Brand\",\"a, b\"]", "Brand,a, b"), ("[1,null,true]", "1,true"),
      ("null", ""),
    ]
    for (given, want) in rows {
      let sent = try plQuery("{\"a\":\(given),\"z\":1}", "deepObject", .noval)
      XCTAssertEqual(sent, "q%5Ba%5D=" + escurl(.string(want)) + "&q%5Bz%5D=1")
    }
    for none in ["[]", "[null]"] {
      XCTAssertEqual(try plQuery("{\"a\":\(none),\"z\":1}", "deepObject", .noval), "q%5Bz%5D=1")
    }
  }

  // Each pair as a kind of body or a query writes its name and its value.
  private func plPairs(_ pairs: String, _ write: (String, String) -> String) -> [String] {
    return pairs.split(separator: "&").map { pair -> String in
      let sides = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      return write(sides[0], sides[1])
    }
  }

  func testUnderDeepObjectAListOrAMapGoesOutInBrackets() throws {
    let codec = plClient(nil).1.codec
    let kinds = ["form", "multipart"].filter { nil != codec[$0] }
    // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    let rows: [(String, String, String?)] = [
      (#""x y""#, "q=x y", nil), (#"{"b":1,"c d":"x y"}"#, "q[b]=1&q[c d]=x y", nil),
      (#"{"b":{"d":{"e":true},"c":2}}"#, "q[b][d][e]=true&q[b][c]=2", nil),
      (#"["x y",2,false]"#, "q[]=x y&q[]=2&q[]=false", nil),
      (#"[{"b":"p","c":2},{"b":"r"}]"#, "q[0][b]=p&q[0][c]=2&q[1][b]=r", nil),
      (#"[1,{"b":2},"c"]"#, "q[0]=1&q[1][b]=2&q[2]=c", nil),
      ("[[1,2],[3]]", "q[0][]=1&q[0][]=2&q[1][]=3", nil),
      (#"{"b":[1,"x y"]}"#, "q[b][]=1&q[b][]=x y", "q[b]=1,x y"),
      (#"{"b":{"c":[1,2]}}"#, "q[b][c][]=1&q[b][c][]=2", nil),
      (#"{"b":[{"c":1,"d":[2,3]},4]}"#, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", nil),
      (#"{"b":[[1],2]}"#, "q[b][0][]=1&q[b][1]=2", nil), ("[null,1]", "q[]=1", nil),
      (#"[null,{"b":1,"c":null}]"#, "q[1][b]=1", nil), (#"{"b":null,"c":{"d":null},"e":[null]}"#, "", "q[b]="),
      ("{}", "", nil), ("[]", "", nil), (#"{"b":{},"c":[],"d":[{}]}"#, "", nil),
      (#"{"b":"","c":[""]}"#, "q[b]=&q[c][]=", "q[b]=&q[c]="),
      (#"{"b":2.50,"c":[{"d":9007199254740993}]}"#, "q[b]=2.5&q[c][0][d]=9007199254740993", nil),
    ]
    for (given, body, asked) in rows {
      let query = plPairs(asked ?? body) { escurl(.string($0)) + "=" + escurl(.string($1)) }
      for explode in [Value.noval, .bool(false)] {
        XCTAssertEqual(try plQuery(given, "deepObject", explode), query.joined(separator: "&"), given)
      }
      for kind in kinds {
        let said = plBody(kind, "q", try JSON.parse(given), .string("deepObject"))
        let form = plPairs(body) { escurl(.string($0)) + "=" + escurl(.string($1)) }
          .joined(separator: "&").replacingOccurrences(of: "%20", with: "+")
        let parts = plPairs(body) { "--B\r\nContent-Disposition: form-data; name=\"\($0)\"\r\n\r\n\($1)\r\n" }
        XCTAssertEqual(said, "form" == kind ? form : parts.joined() + "--B--\r\n", given)
      }
    }

    let file = Value.nat(BinarySource.bytes("hi"))
    let call = Value.function({ _, val, _, _ in val })
    for kind in kinds {
      let held = Value.map(vm(("b", .list([.nat(Decimal(5)), call]))))
      let sent = plBody(kind, "q", held, .string("deepObject"))
      XCTAssertTrue(sent.contains("form" == kind ? "q%5Bb%5D%5B%5D=5" : "name=\"q[b][]\"\r\n\r\n5\r\n--B--"), sent)
      for (val, place) in [(Value.map(vm(("b", file))), "file.b"), (Value.list([.list([file])]), "file.0.0")] {
        let said = plBody(kind, "file", val, .string("deepObject"))
        XCTAssertTrue(said.hasPrefix("request_body_encode ") && said.hasSuffix(
          "request body: the value of \"\(place)\" has no JSON form (BinarySource)"), said)
      }
      let files = plBody(kind, "file", .list([file, file]), .string("deepObject"))
      XCTAssertEqual(files.components(separatedBy: "form" == kind ? "file%5B%5D=hi" : "name=\"file[]\"").count, 3, files)
    }
  }

  func testPrepareHeadersAHeaderGoesOutAsTextWhateverTheCallGives() {
    let (client, utility) = plClient(nil)
    func sent(_ call: VMap) -> VMap {
      let ctx = plCtx(client, utility, nil)
      let tags = vm(("name", .string("tags")), ("orig", .string("X-Tags")), ("kind", .string("header")))
      ctx.point = vm(("args", .map(vm(("header", .list([.map(tags)]))))))
      ctx.reqmatch = vm(("tags", .list([.string("a"), .int(1)])))
      ctx.ctrl.headers = call
      return utility.prepareHeaders(ctx)
    }
    let texts: [(Value, String)] = [
      (.int(5), "5"), (.double(2.5), "2.5"), (.bool(false), "false"), (.list([.string("a"), .int(1)]), "a,1"),
      (.map(vm(("a", .int(1)))), "a,1"),
    ]
    for (given, text) in texts {
      XCTAssertEqual(sent(vm(("X-A", given))).entries["X-A"]?.asString, text)
    }
    let out = sent(vm(("Cookie", .list([.string("a=1"), .string("b=2")]))))
    XCTAssertEqual(out.entries["Cookie"]?.asString, "a=1; b=2")
    XCTAssertEqual(out.entries["x-tags"]?.asString, "a,1")
  }

  func testDoneCleanedExplainKeepsTheBodySizeNeverASensitiveField() {
    let field = "CANARY-PW-j4k8m2n6p0"
    var sent = ""
    let (client, _) = plClient(nil)
    let utility = utilWith(client) { _, _, fd in
      sent = fd.entries["body"]?.asString ?? ""
      return .map(self.plResponse(200, .noval, nil))
    }
    let ctx = plCtx(client, utility, vm(("explain", .map(VMap()))))
    let spec = reqSpec()
    spec.method = "POST"
    spec.body = .map(vm(("password", .string(field)), ("title", .string("t"))))
    ctx.spec = spec
    _ = try! utility.makeRequest(ctx)
    let explain = ctx.ctrl.explain!
    explain.entries["spec"] = .nat(spec)
    ctx.result = Result(vm(("ok", .bool(true))))
    _ = try! utility.done(ctx)
    XCTAssertTrue(sent.contains(field), "expected the transport to be handed the field, got \(sent)")
    let text = jsonify(.map(explain), indent: 0)
    XCTAssertFalse(text.contains(field), "the explain record carries the field: \(text)")
    let fetchdef = explain.entries["fetchdef"]?.asMap
    XCTAssertEqual(fetchdef?.entries["bodySize"], .int(Int64(sent.count)))
    XCTAssertNil(fetchdef?.entries["body"], "expected no body in the fetch definition")
    XCTAssertEqual(fetchdef?.entries["method"], .string("POST"))
  }

  // --- Done / MakeError -------------------------------------------------------

  func testDoneReturnsResdataOnSuccess() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.result = Result(vm(("ok", .bool(true)), ("resdata", .map(vm(("id", .string("i1")))))))
    let result = try! utility.done(ctx)
    XCTAssertEqual(result.asMap?.entries["id"], .string("i1"))
  }

  func testDoneErrorsWhenNotOk() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.result = Result(vm(("ok", .bool(false))))
    XCTAssertThrowsError(try utility.done(ctx))
  }

  func testMakeErrorReturnsResdataWhenThrowFalse() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    ctx.ctrl.throwErr = false
    ctx.result = Result(vm(("ok", .bool(false)), ("resdata", .string("fallback"))))
    let result = try! utility.makeError(ctx, ctx.makeError("test_code", "test message"))
    XCTAssertEqual(result, .string("fallback"))
  }

  func testMakeErrorRecordsToCtrlExplain() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, vm(("explain", .map(VMap()))))
    ctx.ctrl.throwErr = false
    ctx.result = Result(vm(("ok", .bool(false))))
    _ = try! utility.makeError(ctx, ctx.makeError("x", "x"))
    XCTAssertNotNil(ctx.ctrl.explain?.entries["err"])
  }

  // --- FeatureAdd ----------------------------------------------------------

  func testFeatureAddAppendsByDefault() {
    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    let start = client.features.count
    let f = BaseFeature()
    utility.featureAdd(ctx, f)
    XCTAssertEqual(client.features.count, start + 1)
    XCTAssertTrue(client.features.last === f)
  }

  func testFeatureAddOrderingBeforeAfterReplace() {
    func named(_ name: String) -> BaseFeature {
      let f = BaseFeature(); f.name = name; return f
    }

    let (client, utility) = plClient(nil)
    let ctx = plCtx(client, utility, nil)
    client.features = []

    func names() -> String { client.features.map { $0.getName() }.joined(separator: ",") }

    utility.featureAdd(ctx, named("a"))
    utility.featureAdd(ctx, named("b"))
    XCTAssertEqual(names(), "a,b")

    let before = named("z1"); before.addOpts = vm(("__before__", .string("b")))
    utility.featureAdd(ctx, before)
    XCTAssertEqual(names(), "a,z1,b")

    let after = named("z2"); after.addOpts = vm(("__after__", .string("a")))
    utility.featureAdd(ctx, after)
    XCTAssertEqual(names(), "a,z2,z1,b")

    let repl = named("z3"); repl.addOpts = vm(("__replace__", .string("z1")))
    utility.featureAdd(ctx, repl)
    XCTAssertEqual(names(), "a,z2,z3,b")

    let miss = named("z4"); miss.addOpts = vm(("__before__", .string("missing")))
    utility.featureAdd(ctx, miss)
    XCTAssertEqual(names(), "a,z2,z3,b,z4")
  }

  // --- PrepareAuth ----------------------------------------------------------

  // Where this SDK's prepareAuth puts the credential. The API's own scheme
  // decides the container and the name, so the cases read them from a probe
  // run instead of assuming the authorization header. `pair` is the
  // `<scheme>=` lead-in of a cookie credential, which rides the header bag
  // under "cookie"; it is empty for a header or query credential.
  private typealias AuthCred = (query: Bool, name: String, value: Value, pair: String)

  // The credential the first scheme binds, with auth options of the test's own.
  private func authOpts(_ key: String, _ auth: VMap, _ pass: String? = nil) -> VMap {
    let opts = SdkRunner.credential(.string(key), pass.map { Value.string($0) } ?? .noval)
    opts.entries["auth"] = .map(auth)
    return opts
  }

  private func prefixed(_ prefix: String) -> VMap { vm(("prefix", .string(prefix))) }

  // A client that would sign is pinned to the scheme keyed names.
  private func pinned(_ sdkopts: VMap) -> VMap { SdkRunner.keyed(sdkopts) ?? sdkopts }

  // The scheme decides what goes out: a key or a token as it is, HTTP Basic
  // the user and password joined and base64-encoded (RFC 7617).
  private func sent(_ sdkopts: VMap, _ key: String, _ pass: String = "") -> String {
    let kind = SdkRunner.schemeOf(SdkRunner.atPath(pinned(sdkopts))).flatMap { gp($0, "kind").asString }
    return "basic" == kind ? Data((key + ":" + pass).utf8).base64EncodedString() : key
  }

  private func authBags() -> Spec {
    Spec(vm(("headers", .map(VMap())), ("query", .map(VMap())), ("step", .string("s"))))
  }

  private func authBag(_ spec: Spec, _ query: Bool) -> VMap { query ? spec.query : spec.headers }

  // A first set of several schemes places each where the API declares it, and
  // takes no auth.prefix.
  private func authSeveral() throws {
    if 1 < setSchemes(SdkRunner.sets().first?.asMap).count {
      throw XCTSkip("the first set of this SDK sends several schemes, each placed where the API declares it")
    }
  }

  // A client that signs leaves the credential to the hmac feature, so these
  // cases run on the scheme keyed pins, and skip where the API declares none.
  private func authKeyed() throws {
    try authSeveral()
    if nil == SdkRunner.keyed(nil) { throw XCTSkip(SdkRunner.UNKEYED) }
  }

  private func authRun(_ sdkopts: VMap, _ spec: Spec) {
    let (client, utility) = plClient(pinned(sdkopts))
    let ctx = plCtx(client, utility, nil)
    ctx.spec = spec
    _ = try? utility.prepareAuth(ctx)
  }

  // A cookie credential as prepareAuth writes it for the probe key: one
  // `<scheme>=K` pair and nothing else.
  private func cookiePair(_ value: Value) -> Bool {
    guard let text = value.asString, let eq = text.firstIndex(of: "=") else { return false }
    return eq != text.startIndex && !text.contains(";") && "K" == text[text.index(after: eq)...]
  }

  // Nil is a public API, a legitimate shape.
  private func authProbe(_ sdkopts: VMap) -> AuthCred? {
    let spec = authBags()
    authRun(sdkopts, spec)
    for query in [false, true] {
      for (name, value) in authBag(spec, query).entries {
        let pair = !query && "cookie" == name && cookiePair(value)
          ? String((value.asString ?? "").dropLast()) : ""
        return (query, name, value, pair)
      }
    }
    return nil
  }

  private func authCredential() -> AuthCred? {
    authProbe(authOpts("K", prefixed("Bearer")))
  }

  // Runs prepareAuth over fresh bags, seeding the credential's slot first
  // when there is a seed, and returns what is left there.
  private func authPlaced(_ sdkopts: VMap, _ seed: String?) -> Value? {
    guard let cred = authCredential() else { return nil }
    let spec = authBags()
    if let seed = seed { authBag(spec, cred.query).entries[cred.name] = .string(cred.pair + seed) }
    authRun(sdkopts, spec)
    return authBag(spec, cred.query).entries[cred.name]
  }

  // Where no credential is placed, what holds the scheme's name is the caller's and goes out.
  private func authLeft() -> Value? {
    authCredential().map { Value.string($0.pair + "stale") }
  }

  func testPrepareAuthGuardsMissingSpec() throws {
    try authSeveral()
    let (client, utility) = plClient(SdkRunner.credential(.string("K")))
    let ctx = plCtx(client, utility, nil)
    ctx.spec = nil
    XCTAssertEqual(errCode { _ = try utility.prepareAuth(ctx) }, "auth_no_spec")
  }

  // Without this every case below could pass on the public-API path. The
  // second probe sets every slot the scheme binds, so something lands unless
  // the API is public, and always where the scheme takes a credential it
  // does not sign with.
  func testPrepareAuthProbeFindsTheCredentialThisSdkPlaces() throws {
    try authKeyed()
    let any = authProbe(authOpts("K", prefixed("Bearer"), "S"))
    XCTAssertEqual(authCredential() == nil, any == nil, "the probe missed a credential this SDK places")
    if let chosen = SdkRunner.schemeOf(SdkRunner.atPath(pinned(authOpts("K", prefixed("Bearer"))))),
       "hmac" != gp(chosen, "kind").asString, false == gp(chosen, "needs").asList?.items.isEmpty {
      XCTAssertNotNil(authCredential(), "the probe found no credential, where this SDK's scheme takes one")
    }
  }

  func testPrepareAuthCredentialPlacedWhereThisApiPutsIt() throws {
    try authKeyed()
    let sdkopts = authOpts("K", prefixed("Bearer"))
    guard let cred = authCredential() else {
      return XCTAssertNil(authPlaced(sdkopts, nil))
    }
    if "" != cred.pair {
      return XCTAssertTrue(cookiePair(cred.value), "expected a cookie pair, got \(cred.value)")
    }
    // A header credential is prefix-joined; a query credential is the raw key.
    let key = sent(sdkopts, "K")
    XCTAssertEqual(cred.value, .string(cred.query ? key : "Bearer " + key))
  }

  func testPrepareAuthRawCredentialEmptyPrefixAsIs() throws {
    try authKeyed()
    let sdkopts = authOpts("K", prefixed(""))
    let placed = authPlaced(sdkopts, nil)
    guard let cred = authCredential() else { return XCTAssertNil(placed) }
    if "" != cred.pair { return XCTAssertEqual(placed, cred.value) }
    XCTAssertEqual(placed, .string(sent(sdkopts, "K")))
  }

  func testPrepareAuthEmptyCredentialPlacesNone() throws {
    try authKeyed()
    XCTAssertEqual(authPlaced(authOpts("", prefixed("Bearer")), "stale"), authLeft())
  }

  func testPrepareAuthMissingCredentialPlacesNone() throws {
    try authKeyed()
    let sdkopts = vm(("auth", .map(prefixed("Bearer"))))
    let (client, _) = plClient(pinned(sdkopts))
    // Options this SDK's own model sets carry a credential: not reproducible here.
    let held = SdkRunner.slotIds(SdkRunner.schemeOf(SdkRunner.atPath(pinned(sdkopts)))).contains {
      guard let entry = OPTION[$0] else { return false }
      return "" != (optionWalk(.map(client.options()), entry.path).asString ?? "")
    }
    if held { return }
    XCTAssertEqual(authPlaced(sdkopts, "stale"), authLeft())
  }

  func testPrepareAuthAuthOffPlacesNoCredential() throws {
    try authKeyed()
    XCTAssertEqual(authPlaced(authOpts("K", vm(("active", .bool(false)))), "stale"), authLeft())
  }

  // A header's name has no case, the header that holds the cookies included; a
  // cookie's and a query parameter's name has one. A query argument gives way.
  func testPrepareAuthReplacesTheCallersCredentialAndWhatACallPassesStays() throws {
    try authKeyed()
    let sdkopts = authOpts("K", prefixed(""))
    guard let cred = authCredential() else { return }
    let at = cred.query ? "query" : "" == cred.pair ? "header" : "cookie"
    let name = "" == cred.pair ? cred.name : String(cred.pair.dropLast())
    let other = name.uppercased() == name ? name.lowercased() : name.uppercased()
    let key = sent(sdkopts, "K")
    let seeded: VMap
    let wanted: VMap
    switch at {
    case "header":
      seeded = vm(("x-other", .string("1")), (other, .string("stale")))
      wanted = vm(("x-other", .string("1")), (name, .string(key)))
    case "cookie":
      seeded = vm(("Cookie", .string("other=1; \(other)=2; \(name)=stale")))
      wanted = vm(("cookie", .string("other=1; \(other)=2; \(name)=\(key)")))
    default:
      seeded = vm(("other", .string("1")), (other, .string("2")), (name, .string("stale")))
      wanted = vm(("other", .string("1")), (other, .string("2")), (name, .string(key)))
    }
    let arg = vm(("name", .string("own")), ("orig", .string(name)))
    let passed = cred.query ? wanted : seeded
    for (match, want) in [(VMap(), wanted), (vm(("own", .string("stale"))), passed)] {
      let (client, utility) = plClient(pinned(sdkopts))
      let ctx = plCtx(client, utility, nil)
      ctx.point = vm(("args", .map(vm((at, .list([.map(arg)]))))))
      ctx.reqmatch = match
      let spec = authBags()
      for (slot, value) in seeded.entries { authBag(spec, cred.query).entries[slot] = value }
      ctx.spec = spec
      _ = try utility.prepareAuth(ctx)
      XCTAssertEqual(Value.map(want), Value.map(authBag(spec, cred.query)))
    }
  }

  // HTTP Basic joins the user with a password, which may be empty (RFC 7617):
  // Lob documents its key as the user with a blank password.
  func testPrepareAuthBasicSendsTheUserWithABlankPassword() throws {
    try authSeveral()
    let probe = authOpts("K", prefixed("Basic"))
    guard "basic" == SdkRunner.schemeOf(SdkRunner.atPath(probe)).flatMap({ gp($0, "kind").asString }) else {
      throw XCTSkip("this SDK's first scheme is not HTTP Basic")
    }
    guard let cred = authCredential(), !cred.query, "" == cred.pair else {
      return XCTFail("the probe found no HTTP Basic credential in a header, where this SDK's first scheme is HTTP Basic")
    }
    let placed = { (key: String, pass: String?, seed: String?) -> Value? in
      self.authPlaced(self.authOpts(key, self.prefixed("Basic"), pass), seed)
    }
    XCTAssertEqual(placed("K", "S", nil), .string("Basic " + sent(probe, "K", "S")))
    XCTAssertEqual(placed("K", nil, nil), .string("Basic " + sent(probe, "K")))
    XCTAssertEqual(placed("K", "", nil), .string("Basic " + sent(probe, "K")))
    XCTAssertEqual(placed("", "S", "stale"), authLeft())
  }

  // --- a transform that is one path -----------------------------------------

  private static func plRecord() -> Value {
    return .map(vm(
      ("id", .string("item0")), ("b", .list([.int(1), .map(vm(("x", .null)))])), ("a", .double(2.5))))
  }

  private static func plChange(_ record: Value) {
    record.asMap?.entries["id"] = .string("changed")
    gp(record, "b").asList?.items[1].asMap?.entries["x"] = .string("changed")
  }

  // A client whose every operation takes the test's transform and answer. Its
  // hooks are the test's alone, so that no feature of the project takes a part.
  private final class Driven {
    final class Seen {
      var sent: [String] = []
      var ctx: Context? = nil
      var hook: (Context, String) -> Void = { _, _ in }
    }

    static let methods = ["load": "GET", "create": "POST", "update": "PUT", "patch": "PATCH", "remove": "DELETE"]
    let seen = Seen()
    let client: ProjectNameSDK

    init(_ res: Value, clean: Bool = true) throws {
      let seen = self.seen
      func off() -> Value { .map(vm(("active", .bool(false)))) }
      let fetch: SystemFetch = { _, fetchdef in
        seen.sent.append(fetchdef.entries["body"]?.asString ?? "")
        let json: NativeCall0 = { .map(vm(("items", PipelineTest.plRecord()))) }
        return .map(vm(
          ("status", .int(200)), ("statusText", .string("OK")), ("headers", .map(VMap())), ("json", .nat(json))))
      }
      client = try ProjectNameSDK(SdkRunner.atPath(vm(
        ("base", .string("http://h")), ("auth", off()), ("clean", .map(vm(("active", .bool(clean))))),
        ("feature", .map(vm(("retry", off()), ("cache", off())))), ("system", .map(vm(("fetch", .nat(fetch))))))))
      client.getRootCtx().utility!.featureHook = { ctx, name in
        if "PrePoint" == name {
          seen.ctx = ctx
          ctx.out["point"] = vm(
            ("method", .string(Driven.methods[ctx.op!.name] ?? "")), ("parts", .list([.string("a")])),
            ("params", .list([])), ("args", .map(VMap())),
            ("transform", .map(vm(("req", .string("`reqdata`")), ("res", res)))))
        }
        seen.hook(ctx, name)
      }
    }

    // The first entity that has the operation, once it has run it, or nil.
    func run(_ op: String, _ arg: VMap? = nil, _ ctrl: VMap? = nil) throws -> ProjectNameEntityBase? {
      for name in CodecEntities.entities.keys.sorted() {
        seen.ctx = nil
        guard let ent = CodecEntities.entities[name]?(client) else { continue }
        do {
          try Driven.call(ent, op, arg, ctrl)
        } catch _ where nil == seen.ctx {
          continue
        }
        return ent
      }
      print("skip: this SDK has no entity with a \(op)")
      return nil
    }

    static func call(_ ent: ProjectNameEntityBase, _ op: String, _ arg: VMap?, _ ctrl: VMap? = nil) throws {
      switch op {
      case "load": _ = try ent.load(arg, ctrl)
      case "create": _ = try ent.create(arg, ctrl)
      case "update": _ = try ent.update(arg, ctrl)
      case "patch": _ = try ent.patch(arg, ctrl)
      default: _ = try ent.remove(arg, ctrl)
      }
    }
  }

  func testOnePathAnEntityHoldsTheRecordItselfAndHandsOutCopies() throws {
    for op in Driven.methods.keys.sorted() {
      let run = try Driven(.string("`body.items`"))
      guard let ent = try run.run(op, VMap()), let result = run.seen.ctx?.result else { continue }
      Self.plChange(ent.data(nil))
      XCTAssertEqual(ent.data(nil), Self.plRecord(), "\(op): a change to what data() gave reached the entity")
      let items = gp(result.body, "items")
      XCTAssertTrue(items.isMap && items.asMap === result.resdata.asMap, "\(op): the transform copied the record")
      Self.plChange(items)
      XCTAssertEqual(gp(ent.data(nil), "id"), .string("changed"), "\(op): the record was copied")
    }
  }

  func testOnePathThatLeadsNowhereGivesNothingAndAMapIsShaped() throws {
    let shape = Value.map(vm(("id", .string("`body.items.id`")), ("none", .string("`body.nope`"))))
    let cases: [(res: Value, want: Value)] = [
      (.string("`body.nope`"), .noval), (.string("`body.items.b.1.x`"), .noval),
      (.string("`body.items.id`"), .string("item0")), (shape, .map(vm(("id", .string("item0"))))),
    ]
    for (res, want) in cases {
      let run = try Driven(res)
      guard nil != (try run.run("load")) else { return }
      XCTAssertEqual(run.seen.ctx?.result?.resdata, want, jsonify(res, indent: 0))
    }
  }

  func testOnePathABodyIsACopyWhichAHookMayWriteInto() throws {
    for op in ["create", "update", "patch"] {
      let run = try Driven(.string("`body.items`"))
      let data = Self.plRecord()
      guard nil != (try run.run(op, data.asMap)) else { continue }
      run.seen.hook = { ctx, name in
        if "PreRequest" == name { PipelineTest.plChange(ctx.spec!.body) }
      }
      _ = try run.run(op, data.asMap)
      XCTAssertEqual(run.seen.sent, [
        "{\"id\":\"item0\",\"b\":[1,{\"x\":null}],\"a\":2.5}",
        "{\"id\":\"changed\",\"b\":[1,{\"x\":\"changed\"}],\"a\":2.5}",
      ], op)
      XCTAssertEqual(data, Self.plRecord(), "\(op): a hook changed the data of the caller")
    }
  }

  func testOnePathAnExplainRecordHoldsDataOfItsOwnWithCleanOffToo() throws {
    for clean in [true, false] {
      let explain = VMap()
      let run = try Driven(.string("`body.items`"), clean: clean)
      guard let ent = try run.run("load", nil, vm(("explain", .map(explain)))) else { return }
      let held = explain.entries["result"] ?? .noval
      let live = held.asNative as? Result
      for record in [gp(live?.body ?? gp(held, "body"), "items"), live?.resdata ?? gp(held, "resdata")] {
        XCTAssertEqual(record, Self.plRecord(), "clean \(clean)")
        Self.plChange(record)
      }
      XCTAssertEqual(ent.data(nil), Self.plRecord(), "clean \(clean): a change to the record reached the entity")
    }
  }

  // The cache then needs no reading of its own for a miss.
  func testAnAnswerOfTheSdksOwnTransportHoldsWhatItReadOfItsText() throws {
    for text in ["{\"id\":\"item0\"}", ""] {
      let server = heldOpen(
        "Content-Type: application/json\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n",
        Array(text.utf8))
      let client = try plain(server.base)
      let utility = client.getUtility()
      let res = try utility.fetcher(plCtx(client, utility, nil), server.base,
        vm(("method", .string("GET")), ("headers", .map(VMap()))))
      let answer = try XCTUnwrap(res.asMap)
      XCTAssertTrue(Response.TextJson.unread(answer), "the text is to be read again")
      let json = try XCTUnwrap(gp(answer, "json").asNative as? NativeCall0)
      XCTAssertEqual(json(), try readJson(text))
      XCTAssertFalse(Response.TextJson.unread(answer), "a value that was taken may have changed")
    }
  }

  // --- a value that holds itself --------------------------------------------

  // Nothing frees it, as its references go round.
  private func plRing() -> Value {
    let one = vm(("list", .list([.int(1)])))
    one.entries["self"] = .map(one)
    return .map(one)
  }

  // Maps that all hold one another, along more ways than a walk could take.
  private func plLinked() -> Value {
    let maps = (0..<40).map { _ in VMap() }
    for map in maps {
      map.entries["all"] = .list(maps.map { Value.map($0) })
    }
    return .map(maps[0])
  }

  // A value a number of levels deep, and how deep one is.
  private func plNested(_ levels: Int) -> Value {
    var out = Value.string("end")
    for _ in 0..<levels {
      out = .map(vm(("in", out)))
    }
    return out
  }

  private func plLevels(_ val: Value) -> Int {
    var levels = 0
    var at = val
    while let map = at.asMap {
      levels += 1
      at = map.entries["in"] ?? .noval
    }
    return levels
  }

  // A copy the SDK made has a mark where the value meets itself.
  private func plEnds(_ val: Value) -> Bool {
    return "circular" == val.asMap?.entries["self"]?.asSentinel?.tag
  }

  private func plNoForm(_ at: String) -> String {
    return "request body: the value of \"" + at + "\" has no JSON form (a circular reference)"
  }

  private func plNoText(_ at: String) -> String {
    return "the value of \"" + at + "\" has no text (a circular reference)"
  }

  private func plRefused(_ code: String, _ text: String, _ what: String, _ call: () throws -> Void) {
    do {
      try call()
      XCTFail(what + ": not refused")
    } catch {
      XCTAssertEqual(SdkRunner.errCode(error), code, what + ": " + errMessage(error))
      XCTAssertTrue(errMessage(error).hasSuffix(text), what + ": " + errMessage(error))
    }
  }

  // For each operation this SDK has, the entity that has it, on a client whose
  // endpoints take an id in the path and an argument in each other place.
  private func plEachOperation(_ act: (Driven, ProjectNameEntityBase, String) throws -> Void) throws {
    func arg(_ name: String, _ orig: String) -> Value {
      return .list([Value.map(vm(("name", .string(name)), ("orig", .string(orig))))])
    }
    for op in Driven.methods.keys.sorted() {
      let run = try Driven(.string("`body.items`"))
      run.seen.hook = { ctx, name in
        guard "PrePoint" == name, let point = ctx.out["point"] as? VMap else { return }
        point.entries["parts"] = .list([.string("a"), .string("{id}")])
        point.entries["args"] = .map(vm(("params", arg("id", "id")), ("query", arg("page", "Page")),
          ("header", arg("trace", "X-Trace")), ("cookie", arg("seen", "Seen"))))
      }
      guard let ent = try run.run(op, vm(("id", .string("i1")))) else { continue }
      run.seen.sent.removeAll()
      try act(run, ent, op)
    }
  }

  func testAValueThatHoldsItselfAnEntityKeepsIt() throws {
    let client = try ProjectNameSDK.testSDK(nil, nil)
    let ent = try plAnEntity(client)
    let given = plRing()
    let map = try XCTUnwrap(given.asMap)
    XCTAssertTrue(plEnds(ProjectNameEntityBase(client, map, ent.getName()).matchv(nil)), "the accessor's argument")
    let holds: [(name: String, hold: (Value?) -> Value)] = [
      (name: "data", hold: { ent.data($0) }), (name: "match", hold: { ent.matchv($0) }),
    ]
    for (name, hold) in holds {
      let handed = hold(given)
      map.entries["late"] = .bool(true)
      handed.asMap?.entries["mine"] = .bool(true)
      let again = hold(nil)
      map.entries.removeValue(forKey: "late")
      XCTAssertTrue(plEnds(handed) && plEnds(again), name)
      XCTAssertEqual(again.asMap?.entries.count, 2, name + ": a later change reached the entity")
    }
    XCTAssertTrue(map.entries["self"]?.asMap === map && 2 == map.entries.count, "the given value was changed")
    XCTAssertTrue(String(describing: ent).contains("[circular]"), String(describing: ent))
  }

  func testAValueThatHoldsItselfACallThatWouldSendItIsRefusedByName() throws {
    let id = Value.string("i1")
    try plEachOperation { run, ent, op in
      let ring = plRing()
      func refused(_ at: String, _ given: VMap, _ data: VMap? = nil, _ match: VMap? = nil, _ headers: VMap? = nil) throws {
        let one = try XCTUnwrap(ent.make() as? ProjectNameEntityBase)
        if let data = data { one.data(.map(data)) }
        if let match = match { one.matchv(.map(match)) }
        let ctrl = vm(("headers", .map(headers ?? VMap())))
        let body = "more" == at && !["load", "remove"].contains(op)
        plRefused(body ? "request_body_encode" : "request_param_encode",
          body ? plNoForm("more.self") : plNoText(at + ".self"), op + ", " + at) {
          try Driven.call(one, op, given, ctrl)
        }
      }
      for name in ["more", "page", "trace", "seen"] {
        try refused(name, vm(("id", id), (name, ring)))
      }
      try refused("id", vm(("id", ring)))
      try refused("id", VMap(), vm(("id", ring)))
      try refused("id", VMap(), nil, vm(("id", ring)))
      try refused("x-a", vm(("id", id)), nil, nil, vm(("x-a", ring)))
      XCTAssertEqual(run.seen.sent, [], op + ": a refused call went out")
    }
  }

  func testAValueThatHoldsItselfACallThatDoesNotSendItSucceeds() throws {
    try plEachOperation { run, ent, op in
      ent.data(plRing())
      ent.matchv(plRing())
      try Driven.call(ent, op, vm(("id", .string("i1"))))
      XCTAssertEqual(run.seen.sent.count, 1, op)
    }
  }

  func testAValueThatHoldsItselfWhatIsWrittenOfItEnds() throws {
    try plEachOperation { run, ent, op in
      let explain = vm(("mine", plRing()), ("all", plLinked()))
      do {
        try Driven.call(ent, op, vm(("id", .string("i1")), ("more", plLinked())), vm(("explain", .map(explain))))
        XCTFail(op + ": sent")
      } catch let err as ProjectNameError {
        let ctx = try XCTUnwrap(run.seen.ctx)
        for text in [jsonify(.map(err.record()), indent: 0), String(reflecting: err),
          jsonify(.map(explain), indent: 0), String(describing: ctx)] {
          XCTAssertTrue(text.contains("circular"), op + ": " + String(text.prefix(300)))
        }
      }
    }
  }

  func testAValueThatHoldsItselfARawRequestThatWouldSendItIsRefusedByName() throws {
    let run = try Driven(.string("`body.items`"))
    let path = Value.string("x")
    let held = Value.map(vm(("h", plRing())))
    let cases: [(code: String, text: String, args: VMap)] = [
      ("request_body_encode", plNoForm("self"), vm(("path", path), ("method", .string("POST")), ("body", plRing()))),
      ("request_param_encode", plNoText("h.self"), vm(("path", path), ("query", held))),
      ("request_param_encode", plNoText("h.self"), vm(("path", .string("x/{h}")), ("params", held))),
      ("request_param_encode", plNoText("h.self"), vm(("path", path), ("headers", held))),
      ("request_param_encode", plNoText("h.self"), vm(("path", path), ("ctrl", .map(vm(("headers", held)))))),
    ]
    func answered(_ res: VMap) throws {
      if let err = res.entries["err"]?.asNative as? Error { throw err }
    }
    for (code, text, args) in cases {
      plRefused(code, text, "prepare") { _ = try run.client.prepare(args) }
      plRefused(code, text, "direct") { try answered(run.client.direct(args)) }
    }
    plRefused("request_body_encode", plNoForm("variables.v.self"), "graphql") {
      try answered(run.client.graphql("query($v: V) { a(v: $v) }", vm(("v", plRing()))))
    }
    XCTAssertEqual(run.seen.sent, [], "a refused request went out")
  }

  func testAValueThatHoldsItselfAnOptionIsRefusedByName() {
    func refused(_ at: String, _ path: String, _ held: Value) {
      let given = VMap()
      SdkRunner.place(given, path, held)
      plRefused("options_invalid", ": the " + at + " option is a circular reference", at) {
        _ = try ProjectNameSDK(given)
      }
    }
    for entry in OPTION_ENTRIES {
      refused(entry.path + ".self", entry.path, plRing())
    }
    let feature = optionPath("feature")
    refused(feature + ".mine.held.self", feature, .map(vm(("mine", .map(vm(("held", plRing())))))))
    let mine = vm(("name", .string("mine")), ("held", plRing()))
    refused(feature + ".0.held.self", feature, .list([Value.map(mine)]))
  }

  private func plSeeded(_ record: Value) throws -> ProjectNameSDK {
    let seed = vm(("thing", .map(vm(("a", record)))))
    return try ProjectNameSDK.testSDK(vm(("entity", .map(seed))), SdkRunner.atPath(nil))
  }

  func testAValueThatHoldsItselfASeedIsRefusedByName() {
    let at = featurePath("test", "entity") + ".thing.a.self"
    plRefused("options_invalid", ": the " + at + " option is a circular reference", "a seed") {
      _ = try plSeeded(plRing())
    }
  }

  func testAValueThatHoldsItself200LevelsWorkEverywhere() throws {
    let deep = vm(("id", .string("i1")), ("deep", plNested(200)))
    let client = try plSeeded(.map(deep))
    for name in CodecEntities.entities.keys.sorted() {
      let ent = ProjectNameEntityBase(client, deep, name)
      for held in [ent.matchv(nil), ent.matchv(.map(deep)), ent.data(.map(deep))] {
        XCTAssertEqual(plLevels(gp(held, "deep")), 200, name)
      }
    }
    let run = try Driven(.string("`body.items`"))
    guard nil != (try run.run("create", deep)) else { return }
    XCTAssertEqual(run.seen.sent[0].components(separatedBy: "{\"in\":").count, 201, "the body")
  }

  // --- event stream ---------------------------------------------------------

  private static let eventType = "text/event-stream"
  private static let eventText = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n"

  // What the SDK's own transport makes of this answer.
  private func answers(_ status: Int, _ type: String, _ text: String, _ json: Value = .noval) -> FetcherFunc {
    let reader: NativeCall0 = { json }
    let res = vm(
      ("status", .int(Int64(status))),
      ("statusText", .string(400 <= status ? "ERR" : "OK")),
      ("headers", .map(vm(("content-type", .string(type))))),
      ("json", .nat(reader)),
      ("body", .string(text)),
      ("unreadable", .bool(isNil(json) && !text.isEmpty)))
    return { _, _, _ in .map(res) }
  }

  // One operation through the pipeline's own steps, whose request is answered so.
  private func answered(_ opname: String, _ fetcher: @escaping FetcherFunc, _ sdkopts: VMap? = nil) throws
    -> Context
  {
    let (client, _) = plClient(sdkopts)
    let utility = utilWith(client, fetcher)
    let ctx = plCtx(client, utility, nil)
    ctx.op = Operation(vm(("name", .string(opname))))
    ctx.point = vm(
      ("response", .map(vm(("kind", .string("json")), ("media", .string("application/json"))))),
      ("transform", .map(vm(("res", .string("`body.item`"))))))
    ctx.spec = reqSpec()
    _ = try utility.makeRequest(ctx)
    _ = try utility.makeResponse(ctx)
    _ = try utility.makeResult(ctx)
    return ctx
  }

  private func isText(_ ctx: Context, _ text: String, _ said: String = "", line: UInt = #line) {
    XCTAssertEqual(true, ctx.result?.ok, said, line: line)
    XCTAssertEqual(text, ctx.result?.text, said, line: line)
    XCTAssertEqual(Value.map(vm(("$body", .string(text)))), ctx.result?.resdata, said, line: line)
  }

  func testEventStreamItsTextIsTheRecordWhichNoResponseTransformReads() throws {
    for opname in ["load", "create", "update", "patch", "remove"] {
      isText(try answered(opname, answers(200, Self.eventType, Self.eventText)), Self.eventText, opname)
    }
  }

  func testEventStreamItsTypeCountsInAnyCaseAndWithParameters() throws {
    for type in [Self.eventType + "; charset=utf-8", "TEXT/Event-Stream", Self.eventType + ";x=y"] {
      isText(try answered("create", answers(200, type, Self.eventText)), Self.eventText, type)
    }
  }

  func testEventStreamAnEmptyOneIsAnEmptyTextAndA204HasNone() throws {
    isText(try answered("load", answers(200, Self.eventType, "")), "")
    let none = try answered("load", answers(204, Self.eventType, ""))
    XCTAssertEqual(true, none.result?.ok)
    XCTAssertTrue(isNil(none.result?.resdata ?? .noval))
  }

  // A server may send plain JSON under this type, which has always given its record.
  func testEventStreamABodyThatIsOneJsonValueIsItsRecordNotAText() throws {
    let item: Value = .map(vm(("item", .map(vm(("id", .string("e1")))))))
    let ctx = try answered("load", answers(200, Self.eventType, "{\"item\": {\"id\": \"e1\"}}", item))
    XCTAssertEqual(Value.map(vm(("id", .string("e1")))), ctx.result?.resdata)
  }

  func testEventStreamAStreamATransportHandsOverIsReadOnceAndLetGoPastTheBound() throws {
    var reads = 0
    var released = false
    func streams(_ chunks: [String]) -> FetcherFunc {
      reads = 0
      let reader: () throws -> Data? = {
        reads += 1
        return reads <= chunks.count ? Data(chunks[reads - 1].utf8) : nil
      }
      let release: () -> Void = { released = true }
      let res = vm(
        ("status", .int(200)), ("statusText", .string("OK")),
        ("headers", .map(vm(("content-type", .string(Self.eventType))))),
        ("stream", .nat(reader)), ("cancel", .nat(release)))
      return { _, _, _ in .map(res) }
    }

    isText(try answered("load", streams(["data: one\n\n", "data: two\n\n"])), "data: one\n\ndata: two\n\n")
    let one = try answered("load", streams(["{\"item\": {\"id\":", " \"e1\"}}"]))
    XCTAssertEqual(Value.map(vm(("id", .string("e1")))), one.result?.resdata)
    XCTAssertFalse(released)

    let chunk = String(repeating: "x", count: 40)
    let bound = vm(("limit", .map(vm(("buffer", .int(64))))))
    let long = try answered("load", streams([chunk, chunk, chunk]), bound)
    XCTAssertEqual("response_too_large", SdkRunner.errCode(long.result?.err))
    XCTAssertEqual(2, reads)
    XCTAssertTrue(released)
  }

  func testEventStreamAListAnotherTypeAndAFailedStatusKeepTheirErrors() throws {
    for (opname, status, type, code) in [
      ("list", 200, Self.eventType, "response_content_type"),
      ("load", 200, "text/html", "response_content_type"),
      ("load", 200, "text/plain", "response_content_type"),
      ("load", 401, Self.eventType, "request_status"),
    ] {
      let ctx = try answered(opname, answers(status, type, Self.eventText))
      XCTAssertEqual(false, ctx.result?.ok, type)
      let err = try XCTUnwrap(ctx.result?.err as? ProjectNameError, type)
      XCTAssertEqual(code, err.code)
      XCTAssertTrue(err.message.contains("body: event: ping"), err.message)
    }
  }

  func testEventStreamIsHeldToLimitBuffer() throws {
    let bound = vm(("limit", .map(vm(("buffer", .int(64))))))
    let text = String(repeating: "x", count: 64)
    isText(try answered("load", answers(200, Self.eventType, text), bound), text)
    let long = try answered("load", answers(200, Self.eventType, text + "x"), bound)
    XCTAssertEqual("response_too_large", SdkRunner.errCode(long.result?.err))
  }

  // A server that sends one answer and, unless it closes at once, waits for
  // its client to go: its base URL, and whether the client went.
  private func heldOpen(_ head: String, _ sent: [UInt8], closes: Bool = false)
    -> (base: String, left: () -> Bool)
  {
    final class Seen: @unchecked Sendable {
      var left = false
      let ended = DispatchSemaphore(value: 0)
    }
    let (fd, base) = SdkRunner.listener()
    let seen = Seen()
    Thread.detachNewThread {
      let conn = accept(fd, nil, nil)
      close(fd)
      var limit = timeval(tv_sec: 5, tv_usec: 0)
      setsockopt(conn, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
      var asked = ""
      var buf = [UInt8](repeating: 0, count: 4096)
      while !asked.contains("\r\n\r\n") {
        let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
        if got <= 0 { break }
        asked += String(decoding: buf[0..<got], as: UTF8.self)
      }
      let answer = Array("HTTP/1.1 200 X\r\nX-Asked: \(asked.prefix { $0 != " " })\r\n\(head)\r\n".utf8) + sent
      _ = answer.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
      if !closes {
        let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
        seen.left = got == 0 || (got < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
      }
      close(conn)
      seen.ended.signal()
    }
    return (base, { seen.ended.wait(); return seen.left })
  }

  // A live client that asks once and keeps no answer.
  private func plain(_ base: String, _ limit: Int64 = 1 << 20) throws -> ProjectNameSDK {
    func off() -> Value { .map(vm(("active", .bool(false)))) }
    return try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string(base)), ("auth", off()),
      ("feature", .map(vm(("cache", off()), ("retry", off())))),
      ("limit", .map(vm(("buffer", .int(limit))))))))
  }

  // The media types a call answers as text, and what its point declares: a
  // text of its own only in an SDK that has such an operation's reader.
  private func texts() throws -> [(String, String)] {
    let events = [(Self.eventType, "json")]
    return try plain("http://h").getUtility().codec["raw"] == nil ? events : events + [("text/vtt", "raw")]
  }

  // What the SDK's own transport and body step make of one answer, text held
  // to 64 bytes.
  private func textRead(_ base: String, _ kind: String) throws -> Result {
    let client = try plain(base, 64)
    let utility = client.getUtility()
    let ctx = plCtx(client, utility, nil)
    ctx.op = Operation(vm(("name", .string("load"))))
    ctx.point = vm(("response", .map(vm(("kind", .string(kind))))))
    let answer = try utility.fetcher(
      ctx, base, vm(("method", .string("GET")), ("headers", .map(VMap()))))
    ctx.response = Response(try XCTUnwrap(answer.asMap))
    ctx.result = Result(vm(("status", .int(200))))
    return utility.resultBody(ctx)
  }

  // The server sends one byte past the bound, or a longer length alone.
  func testATextPastLimitBufferIsLetGoBeforeItsServerEndsIt() throws {
    let text = String(repeating: "x", count: 65)
    let packed = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAAC/6uooBAAAGe1X39BAAAA"))
    let answers: [(String, [UInt8])] = [
      ("", Array(text.utf8)),
      ("Transfer-Encoding: chunked\r\n", Array("41\r\n\(text)\r\n".utf8)),
      ("Content-Encoding: gzip\r\nContent-Length: \(packed.count + 1)\r\n", Array(packed)),
    ]
    #if canImport(FoundationNetworking)
    let stated: [(String, [UInt8])] = [("Content-Length: 65\r\n", [])]
    #else
    // Apple's loader hands over no headers before it has some of the body.
    let stated: [(String, [UInt8])] = []
    #endif
    for (type, kind) in try texts() {
      for (head, sent) in answers + stated {
        let server = heldOpen("Content-Type: \(type)\r\n\(head)", sent)
        let result = try textRead(server.base, kind)
        XCTAssertEqual("response_too_large", SdkRunner.errCode(result.err), "\(type) \(head)")
        XCTAssertTrue(server.left(), "\(type) \(head)")
      }
    }
  }

  func testATextThatFitsLimitBufferArrivesWholePlainOrEncoded() throws {
    let text = String(repeating: "y", count: 64)
    let packed = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAAC/6uspAwAAIulkkRAAAAA"))
    for (type, kind) in try texts() {
      for (encoding, sent) in [("identity", Array(text.utf8)), ("gzip", Array(packed))] {
        let server = heldOpen("Content-Type: \(type)\r\nContent-Encoding: \(encoding)\r\n"
          + "Content-Length: \(sent.count)\r\nConnection: close\r\n", sent)
        let result = try textRead(server.base, kind)
        XCTAssertNil(result.err, "\(type) \(encoding)")
        XCTAssertEqual(text, result.text, "\(type) \(encoding)")
        _ = server.left()
      }
    }
  }

  func testAnAnswerThatBreaksOffIsAnError() throws {
    let title = String(repeating: "one ", count: 100)
    let text = "{\"id\": \"mock01\", \"title\": \"\(title)\"}"
    let data = Array(text.utf8)
    let gzip = Array(try XCTUnwrap(Data(base64Encoded:
      "H4sIAAAAAAAC/6tWykxRslJQys1PzjYwVNJRUCrJLMlJBQnl56UqjOLBg5VqAaaOKqCtAQAA")))
    let deflate = Array(try XCTUnwrap(Data(base64Encoded:
      "eNqrVspMUbJSUMrNT842MFTSUVAqySzJSQUJ5eelKoziwYOVagGgIJJL")))
    let chunk = Array("\(String(data.count, radix: 16))\r\n\(text)\r\n".utf8)
    let length = "Content-Length: \(data.count)"
    let chunked = "Transfer-Encoding: chunked"
    func half(_ all: [UInt8]) -> [UInt8] { Array(all[..<(all.count / 2)]) }
    let endings: [(form: String, head: String, sent: [UInt8], whole: Bool)] = [
      ("at its length", length, data, true),
      ("at its last chunk", chunked, chunk + Array("0\r\n\r\n".utf8), true),
      ("with its gzip data", "Content-Encoding: gzip", gzip, true),
      ("with its deflate data", "Content-Encoding: deflate", deflate, true),
      ("short of its length", length, half(data), false),
      ("between two chunks", chunked, chunk, false),
      ("inside a chunk", chunked, half(chunk), false),
      ("inside its gzip data", "Content-Encoding: gzip", half(gzip), false),
      ("inside its deflate data", "Content-Encoding: deflate", half(deflate), false),
    ]
    for (type, kind) in try [("application/json", "json")] + texts() {
      for ending in endings {
        // A compressed body that states no length and breaks off: URLSession gives what came, without an error.
        if "application/json" != type && ending.form.hasPrefix("inside its") { continue }
        #if !canImport(FoundationNetworking)
        // Apple's loader takes an answer that ends here for a whole one.
        if "between two chunks" == ending.form { continue }
        #endif
        let at = "\(type) that ends \(ending.form)"
        let served = {
          self.heldOpen("Content-Type: \(type)\r\n\(ending.head)\r\nConnection: close\r\n", ending.sent, closes: true)
            .base
        }
        let base = served()
        let client = try plain(base)
        let utility = client.getUtility()
        let ctx = plCtx(client, utility, nil)
        ctx.point = vm(("response", .map(vm(("kind", .string(kind))))))
        let spec = reqSpec()
        spec.base = base
        ctx.spec = spec
        _ = try utility.makeRequest(ctx)
        do {
          _ = try utility.makeResponse(ctx)
        } catch {
          ctx.result?.err = error
        }
        let result = try XCTUnwrap(ctx.result, at)
        XCTAssertEqual(ending.whole, result.err == nil, "\(at): \(String(describing: result.err))")
        if ending.whole {
          let record = result.body.asMap?.entries
          let raw = "raw" == kind
          XCTAssertEqual(Value.string(raw ? text : title), record?[raw ? "$body" : "title"], at)
          continue
        }
        let res = try plain(served()).direct(vm(("path", .string("a"))))
        XCTAssertEqual(Value.bool(false), res.entries["ok"], at)
        XCTAssertNotNil(res.entries["err"], at)
      }
    }
  }

  func testARawRequestTakesAQueryAsTextAndRefusesAnArgumentWithoutNames() throws {
    let client = try plain("http://h")
    func asked(_ name: String, _ val: Value) -> String {
      do {
        let url = gp(try client.prepare(vm(("path", .string("x?z=0#end")), (name, val))), "url").asString ?? ""
        return String(url[(url.firstIndex(of: "?") ?? url.startIndex)...])
      } catch {
        return SdkRunner.errCode(error)
      }
    }
    for (text, query) in [("q=1", "?z=0&q=1#end"), ("?q=1", "?z=0&q=1#end"), ("", "?z=0#end")] {
      XCTAssertEqual(query, asked("query", .string(text)), text)
    }
    for name in ["headers", "query", "params"] {
      XCTAssertEqual("?z=0#end", asked(name, .null), name)
      XCTAssertEqual("request_args_invalid", asked(name, .list([.string("a")])), name)
      XCTAssertEqual("request_args_invalid", asked(name, .int(5)), name)
    }
    let res = client.direct(vm(("path", .string("x")), ("headers", .string("X-A: 1"))))
    XCTAssertEqual("request_args_invalid", SdkRunner.errCode(res.entries["err"]?.asNative as? Error))
  }

  // A double holds 2**53 and the number after it as one.
  func testANumberGoesOutAsJavaScriptWritesIt() throws {
    let client = try plain("http://h")
    let rows: [(Value, String)] = [
      (.double(12345678.9), "12345678.9"), (.double(0.0005), "0.0005"), (.double(0.00005), "0.00005"),
      (.double(0.000001), "0.000001"), (.double(0.0000005), "5e-7"), (.double(-0.0000000015), "-1.5e-9"),
      (.double(1767225600.123456), "1767225600.123456"), (.double(0.1 + 0.2), "0.30000000000000004"),
      (.double(2.0), "2"), (.double(-0.0), "0"), (.double(1e20), "100000000000000000000"),
      (.double(123456789012345683968.0), "123456789012345680000"), (.double(1e21), "1e+21"),
      (.double(1.5e300), "1.5e+300"), (.double(2.98023223876953125e-8), "2.9802322387695312e-8"),
      (.int(9007199254740993), "9007199254740993"),
      (.nat(UInt64.max), "18446744073709551615"), (.nat(Swift.Int8(-5)), "-5"), (.nat(Swift.Float(2.1)), "2.1"),
      (.nat(Decimal(string: "12345678901234567890.25")!), "12345678901234567890.25"), (.nat(NSNumber(value: 2.5)), "2.5"),
    ]
    for (given, text) in rows {
      let sent = escurl(.string(text))
      let fetchdef = try client.prepare(vm(
        ("path", .string("x/{id}")), ("params", .map(vm(("id", given)))),
        ("query", .map(vm(("q", .list([given, .int(1)]))))), ("headers", .map(vm(("X-A", given))))))
      let url = gp(fetchdef, "url").asString ?? ""
      XCTAssertTrue(url.hasSuffix("/x/\(sent)?q=\(sent)&q=1"), url)
      XCTAssertEqual(text, gp(gp(fetchdef, "headers"), "X-A").asString)
      let ctx = plCtx(client, client.getUtility(), nil)
      let sid = vm(("name", .string("sid")), ("orig", .string("sid")), ("kind", .string("cookie")))
      ctx.point = vm(("args", .map(vm(("cookie", .list([.map(sid)]))))))
      ctx.reqmatch = vm(("sid", given))
      XCTAssertEqual("sid=" + sent, client.getUtility().prepareHeaders(ctx).entries["cookie"]?.asString)
      XCTAssertEqual(text, itemText(given))
      XCTAssertEqual(Value.string("{\"n\":[" + text + "]}"), requestBody(nil, .map(vm(("n", .list([given]))))))
    }
  }

  func testANumberThatIsACredentialIsASecretInEachOfItsTexts() {
    let ctx = Context(["cleancfg": makeCleanConfig(.map(vm(("keys", .list([.string("apikey")])))))], nil)
    cleanAddSensitiveUtil(ctx, .map(vm(("apikey", .double(0.00005)))))
    for text in ["\(0.00005)", "0.00005"] {
      XCTAssertEqual(Value.string("q=[redacted]"), cleanUtil(ctx, .string("q=" + text)), text)
    }
  }

  // A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  func testADirectRequestGoesOutUnderItsOwnMethod() throws {
    let methods = ["HEAD", "OPTIONS", "PURGE"]
    func ask(_ base: String, _ method: String) throws -> VMap {
      func off() -> Value { .map(vm(("active", .bool(false)))) }
      let client = try ProjectNameSDK(SdkRunner.atPath(vm(
        ("base", .string(base)), ("auth", off()),
        ("allow", .map(vm(("method", .list([.string("HEAD"), .string("OPTIONS"), .string("PURGE")]))))),
        ("feature", .map(vm(("cache", off()), ("retry", off())))))))
      return client.direct(vm(("path", .string("a")), ("method", .string(method))))
    }
    let head = "Content-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n"
    for method in methods {
      let body = "HEAD" == method ? "" : "{\"id\":\"e1\"}"
      let res = try ask(heldOpen(head, Array(body.utf8), closes: true).base, method)
      XCTAssertEqual(Value.bool(true), res.entries["ok"], "\(method): \(res.entries["err"] ?? .null)")
      XCTAssertEqual(Value.string(method), res.entries["headers"]?.asMap?.entries["x-asked"])
      let id: Value? = "" == body ? nil : .string("e1")
      XCTAssertEqual(id, res.entries["data"]?.asMap?.entries["id"], method)
    }
    let refused = try ask("http://127.0.0.1", "TRACE").entries["err"]?.asNative as? ProjectNameError
    XCTAssertEqual("spec_method_allow", refused?.code)
    XCTAssertTrue(refused?.message.contains("\"HEAD,OPTIONS,PURGE\"") == true, "\(refused?.message ?? "no error")")
  }

  // As a supplied transport's body may.
  func testATextWhoseReadFailsIsAFailedReadOrACancelledCall() throws {
    struct Cut: Error {}
    for (cancel, code) in [(false, "response_body_read"), (true, "request_aborted")] {
      let client = try plain("http://h")
      var cancelled = false
      let signal: () -> Bool = { cancelled }
      let ctx = plCtx(client, client.getUtility(), vm(("signal", .nat(signal))))
      let reader: () throws -> Data? = {
        cancelled = cancel
        throw Cut()
      }
      let response = Response(vm(("status", .int(200)), ("headers", .map(VMap())), ("stream", .nat(reader))))
      XCTAssertThrowsError(try readText(ctx, response)) { raised in
        XCTAssertEqual(code, SdkRunner.errCode(raised))
        XCTAssertEqual(!cancel, (raised as? ProjectNameError)?.cause is Cut)
      }
    }
  }

  func testEventStreamACleanedCopyMasksASecretInItAndCallsItNoFile() throws {
    let secret = "PIPELINE-STREAM-a1b2c3d4e5f6"
    let ctx = try answered("load", answers(200, Self.eventType, "data: \(secret)\n\n"), vm(
      ("clean", .map(vm(("values", .list([.string(secret)])), ("mask", .string("[redacted]")))))))
    XCTAssertEqual(Value.map(vm(("$body", .string("data: [redacted]\n\n")))),
      ctx.utility!.clean(ctx, ctx.result!.body))
  }

  func testEventStreamDirectAnswersItsTextAsTheData() throws {
    func direct(_ fetcher: @escaping FetcherFunc) throws -> VMap {
      let client = try ProjectNameSDK(SdkRunner.atPath(vm(
        ("base", .string("http://h")),
        ("auth", .map(vm(("active", .bool(false))))),
        ("utility", .map(vm(("fetcher", .nat(fetcher))))))))
      return client.direct(vm(
        ("method", .string("POST")), ("path", .string("/thing")),
        ("body", .map(vm(("stream", .bool(true)))))))
    }

    for text in [Self.eventText, ""] {
      let res = try direct(answers(200, Self.eventType + "; charset=utf-8", text))
      XCTAssertEqual(Value.bool(true), res.entries["ok"])
      XCTAssertEqual(Value.string(text), res.entries["data"])
      XCTAssertEqual(Value.string(text), res.entries["text"])
      XCTAssertNil(res.entries["err"])
    }
    let record: Value = .map(vm(("id", .string("e1"))))
    let one = try direct(answers(200, Self.eventType, "{\"id\": \"e1\"}", record))
    XCTAssertEqual(record, one.entries["data"])
    for (status, type, code) in [
      (200, "text/html", "response_content_type"), (401, Self.eventType, "request_status"),
    ] {
      let res = try direct(answers(status, type, Self.eventText))
      XCTAssertEqual(Value.bool(false), res.entries["ok"], type)
      let err = res.entries["err"]?.asNative as? ProjectNameError
      XCTAssertEqual(code, err?.code)
      XCTAssertEqual(status, err?.status)
    }
  }

  func testAFailedGraphqlRequestGivesTheCodeOfTheKindItsServerNames() throws {
    let cases: [(VMap, String, Bool)] = [
      (vm(("type", .string("NOT_FOUND")), ("message", .string("No such thing"))), "request_notfound", true),
      (vm(("extensions", .map(vm(("code", .string("THROTTLED"))))), ("message", .string("Too fast"))),
        "request_ratelimit", false),
      (vm(("message", .string("No kind"))), "request_graphql", false),
    ]
    for (first, code, missing) in cases {
      let fetcher = answers(200, "application/json", "{}", .map(vm(("errors", .list([.map(first)])))))
      let client = try ProjectNameSDK(SdkRunner.atPath(vm(
        ("base", .string("http://h")),
        ("auth", .map(vm(("active", .bool(false))))),
        ("utility", .map(vm(("fetcher", .nat(fetcher))))))))
      let res = client.graphql("query { a }")
      XCTAssertEqual(Value.bool(false), res.entries["ok"], code)
      let err = res.entries["err"]?.asNative as? ProjectNameError
      XCTAssertEqual(code, err?.code)
      XCTAssertEqual(200, err?.status)
      XCTAssertEqual(missing, err?.notFound)
      XCTAssertEqual("ProjectNameSDK: graphql: " + (first.entries["message"]?.asString ?? ""), err?.message)
    }
  }
}
