// Primary utility test suite - drives every utility on the client utility
// object against the shared corpus in ../../SDKREL/.sdk/test/test.json
// ("primary" section) through the VENDORED omni runner (OmniResolver over
// Tests/vendor/omni), plus direct checks. Swift twin of
// tm/csharp/test/PrimaryUtilityTest.cs and tm/go/test/primary_utility_test.go.
//
// Subjects receive omni's native argument list in the SDK's value model: a
// ctx entry arrives as args[0], a MAP - OmniResolver.omniCtx builds the
// typed Context a generated utility takes, and OmniResolver.omniSyncCtx
// writes the observable ctx state back for `match: {ctx: ...}` assertions
// (which the resolver retargets onto `match.args.0`, its decision 3).

import XCTest

@testable import ProjectNameSdk

// Helper: test hook feature for the featureHook test. featureHook dispatches an
// unknown hook name to customHook, so "TestHook" routes here.
final class TestHookFeature: BaseFeature {
  var hookFn: (() -> Void)?

  override func customHook(_ name: String, _ ctx: Context) {
    if name == "TestHook" { hookFn?() }
  }
}

// Helper: test init feature for the featureInit test. featureInit only fires
// when options.feature.<name>.active is true.
final class TestInitFeature: BaseFeature {
  var initFn: (() -> Void)?

  override func initFeature(_ ctx: Context, _ options: VMap) {
    initFn?()
  }
}

final class PrimaryUtilityTest: XCTestCase {
  // PENDING sections are the ones deliberately left EMPTY in the shared
  // corpus (.sdk/test/primary/<name>.aontu). Everything else MUST contribute
  // cases: a renamed section or a fixture that failed to compile used to
  // report PASS while running zero assertions.
  private static let PENDING: Set<String> = [
    "fetcher", "makeFetchDef", "makeResult",
    "featureAdd", "featureHook", "featureInit",
  ]

  // One corpus runner for the whole suite (XCTest builds a fresh instance
  // per test method, so the runner is static).
  private static var RUN: OmniResolver.Run?
  private static let runLock = NSLock()

  private static func primaryRun() throws -> OmniResolver.Run {
    runLock.lock()
    defer { runLock.unlock() }
    if let run = RUN { return run }
    let run = try OmniResolver.makeRunner(
      SdkRunner.testJsonPath(), ProjectNameSDK.testSDK(nil, nil))("primary")
    RUN = run
    return run
  }

  // XCTestCase has no custom init; set these up per test.
  private var client: ProjectNameSDK!
  private var utility: Utility!

  override func setUpWithError() throws {
    try super.setUpWithError()
    client = try ProjectNameSDK.testSDK(nil, nil)
    utility = client.getUtility()
  }

  // What a case that gives no option expects: this SDK's own defaults, which
  // its project may set.
  private static func ownDefaults(_ out: VMap, _ spec: Value) -> VMap {
    let own = VMap()
    for (key, value) in out.entries {
      let given = gp(spec, key)
      if let node = value.asMap {
        own.entries[key] = .map(ownDefaults(node, given))
      } else {
        own.entries[key] = given
      }
    }
    return own
  }

  // The options a case gives, by id or by an earlier path, where this SDK sets
  // them, with what makeOptions returns; an error naming an option by an
  // earlier name names it by today's.
  private static func translated(_ name: String, _ group: Value) -> Value {
    for kase in group.asMap?.entries["set"]?.asList?.items.compactMap({ $0.asMap }) ?? [] {
      for keys in [["ctx"], ["in"], ["in", "config"]] {
        var holder: VMap? = kase
        for key in keys { holder = holder?.entries[key]?.asMap }
        if let holder = holder, let options = holder.entries["options"]?.asMap {
          holder.entries["options"] = .map(SdkRunner.translated(options))
        }
      }
      if "makeOptions" == name, let match = kase.entries["match"]?.asMap,
        let out = match.entries["out"]?.asMap
      {
        let expected = SdkRunner.translated(out)
        let vin = kase.entries["in"]?.asMap
        let given = [vin, vin?.entries["config"]?.asMap].contains {
          !($0?.entries["options"]?.asMap?.entries.isEmpty ?? true)
        }
        match.entries["out"] = .map(given ? expected : ownDefaults(expected, SdkSchema.optspec))
      }
      if let err = kase.entries["err"]?.asString {
        kase.entries["err"] = .string(SdkRunner.renamedText(err))
      }
    }
    return group
  }

  // Run one corpus section through the vendored engine, failing loudly when
  // it would run ZERO cases. A `scheme` given is the one the subject's own
  // client was pinned to.
  private func runsection(
    _ name: String, scheme: Value? = nil, _ subject: @escaping OmniResolver.Subject,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    do {
      let run = try PrimaryUtilityTest.primaryRun()

      let section = run.spec.get(name)
      guard section.isMap else {
        return XCTFail("test corpus section \"\(name)\" missing - check the " +
          "name against .sdk/test/primary/", file: file, line: line)
      }
      var basic = section.get("basic")
      guard let count = basic.setCount else {
        return XCTFail("test corpus section \"\(name)\" has no basic.set list " +
          "- zero cases would run", file: file, line: line)
      }
      if 0 == count && !PrimaryUtilityTest.PENDING.contains(name) {
        return XCTFail("test corpus section \"\(name)\" is EMPTY - zero cases " +
          "would run; add cases, or mark the fixture PENDING in " +
          ".sdk/test/primary/", file: file, line: line)
      }
      if 0 == count { return }
      basic = basic.mapping { PrimaryUtilityTest.translated(name, $0) }

      if "prepareAuth" == name {
        guard let cred = try authCredential(scheme) else {
          return XCTFail("prepareAuth placed no credential in headers or query",
            file: file, line: line)
        }
        basic = basic.retargetingAuth(query: cred.query, name: cred.name, pair: cred.pair)
      }

      try run.runset(basic, subject)
      print("ok primary.\(name): \(count)/\(count)")
    } catch {
      XCTFail("primary.\(name): \(OmniResolver.message(error))",
        file: file, line: line)
    }
  }

  // Run one named set of a section. A set a project's corpus has not pulled
  // yet is skipped.
  private func runset(
    _ name: String, _ kind: String, _ subject: @escaping OmniResolver.Subject
  ) throws {
    let run = try PrimaryUtilityTest.primaryRun()
    let held = run.spec.get([name, kind])
    guard held.isMap else {
      throw XCTSkip("\(name).\(kind): this project's test.json has no such set")
    }
    guard let count = held.setCount, 0 < count else {
      return XCTFail("test corpus section \"\(name).\(kind)\" is EMPTY")
    }
    do {
      try run.runset(held, subject)
      print("ok primary.\(name).\(kind): \(count)/\(count)")
    } catch {
      XCTFail("primary.\(name).\(kind): \(OmniResolver.message(error))")
    }
  }

  // Where this SDK's prepareAuth puts the credential under `scheme` (the first
  // by default), probed once over empty headers and query. `pair` is the
  // `<scheme>=` lead-in of a cookie credential, which rides the header bag
  // under "cookie".
  private func authCredential(_ scheme: Value?) throws -> (query: Bool, name: String, pair: String)? {
    let auth = vm(("prefix", .string("")))
    if let scheme = scheme { auth.entries["scheme"] = scheme }
    let probeopts = SdkRunner.credential(.string("PROBE"), .noval, SdkRunner.schemeNamed(scheme))
    probeopts.entries["auth"] = .map(auth)
    let probe = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(probeopts))
    let utility = probe.getUtility()
    let ctx = utility.makeContext(["opname": "load", "client": probe, "utility": utility],
      probe.getRootCtx())
    let spec = Spec(vm(("headers", .map(VMap())), ("query", .map(VMap())), ("step", .string("s"))))
    ctx.spec = spec
    guard nil != (try? utility.prepareAuth(ctx)) else { return nil }
    for query in [false, true] {
      for (name, value) in (query ? spec.query : spec.headers).entries {
        let text = value.asString ?? ""
        let pair = !query && "cookie" == name && text.hasSuffix("=PROBE")
          ? String(text.dropLast("PROBE".count)) : ""
        return (query, name, pair)
      }
    }
    return nil
  }

  // The DEF.setup options a section names, where this SDK sets them.
  private func setupOptions(_ name: String, _ key: String) throws -> VMap {
    SdkRunner.translated(try PrimaryUtilityTest.primaryRun().spec
      .get([name, "DEF", "setup", key]).value.asMap)
  }

  // MARK: - Local helpers

  // Unwrap a loose Value scalar/node to the native Swift form Context expects
  // (opname must be a String, config/options must be a VMap, etc.). This is the
  // Swift twin of the C# donor passing a native Dictionary to MakeContext.
  private func nativeValue(_ v: Value) -> Any? {
    switch v {
    case .string(let s): return s
    case .int(let n): return n
    case .double(let d): return d
    case .bool(let b): return b
    case .noval, .null: return nil
    case .map(let m): return m
    case .list(let l): return l
    default: return v
    }
  }

  private func nativeCtxMap(_ m: VMap) -> [String: Any?] {
    var out: [String: Any?] = [:]
    for (k, v) in m.entries { out[k] = nativeValue(v) }
    return out
  }

  // Helper: create basic test context.
  private func makeTestCtx(_ client: ProjectNameSDK, _ utility: Utility,
    _ overrides: [String: Any?]?) -> Context
  {
    var ctxmap: [String: Any?] = [
      "opname": "load",
      "client": client,
      "utility": utility,
    ]
    if let overrides = overrides {
      for (k, v) in overrides { ctxmap[k] = v }
    }
    return utility.makeContext(ctxmap, client.getRootCtx())
  }

  // Options of its own, read as given: a context with no table.
  private func ownOptionsCtx(_ client: ProjectNameSDK, _ utility: Utility, _ feature: VMap) -> Context {
    utility.makeContext(["opname": "load", "client": client, "utility": utility,
      "options": SdkRunner.atPath(vm(("feature", .map(feature))))], nil)
  }

  // Helper: create full test context with point and match.
  private func makeTestFullCtx(_ client: ProjectNameSDK, _ utility: Utility) -> Context {
    let ctx = makeTestCtx(client, utility, nil)

    let paramDef = vm(("name", .string("id")), ("reqd", .bool(true)))
    let point = vm(
      ("parts", .list([.string("items"), .string("{id}")])),
      ("args", .map(vm(("params", .list([.map(paramDef)]))))),
      ("params", .list([.string("id")])),
      ("alias", .map(VMap())),
      ("select", .map(VMap())),
      ("active", .bool(true)),
      ("transform", .map(VMap()))
    )
    ctx.point = point
    ctx.match = vm(("id", .string("item01")))
    ctx.reqmatch = vm(("id", .string("item01")))
    return ctx
  }

  // MARK: - Direct checks

  func testExists() {
    XCTAssertNotNil(utility.clean)
    XCTAssertNotNil(utility.cleanAddCall)
    XCTAssertNotNil(utility.done)
    XCTAssertNotNil(utility.makeError)
    XCTAssertNotNil(utility.featureAdd)
    XCTAssertNotNil(utility.featureHook)
    XCTAssertNotNil(utility.featureInit)
    XCTAssertNotNil(utility.fetcher)
    XCTAssertNotNil(utility.makeFetchDef)
    XCTAssertNotNil(utility.makeContext)
    XCTAssertNotNil(utility.makeOptions)
    XCTAssertNotNil(utility.makeRequest)
    XCTAssertNotNil(utility.makeResponse)
    XCTAssertNotNil(utility.makeResult)
    XCTAssertNotNil(utility.makePoint)
    XCTAssertNotNil(utility.makeSpec)
    XCTAssertNotNil(utility.makeUrl)
    XCTAssertNotNil(utility.param)
    XCTAssertNotNil(utility.prepareAuth)
    XCTAssertNotNil(utility.prepareBody)
    XCTAssertNotNil(utility.prepareHeaders)
    XCTAssertNotNil(utility.prepareMethod)
    XCTAssertNotNil(utility.prepareParams)
    XCTAssertNotNil(utility.preparePath)
    XCTAssertNotNil(utility.prepareQuery)
    XCTAssertNotNil(utility.resultBasic)
    XCTAssertNotNil(utility.resultBody)
    XCTAssertNotNil(utility.resultHeaders)
    XCTAssertNotNil(utility.transformRequest)
    XCTAssertNotNil(utility.transformResponse)
  }

  func testCleanBasic() {
    let ctx = makeTestCtx(client, utility, nil)
    let val = mapv(("key", .string("secret123")), ("name", .string("test")))
    let cleaned = utility.clean(ctx, val)
    XCTAssertFalse(isNil(cleaned))
  }

  // The clean settings a case is written for, whatever this project sets.
  private static let cleaning = vm(
    ("active", .bool(true)),
    ("hint", .int(0)),
    ("keys", .list(VList([
      "key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
      "credential", "signature",
    ].map { .string($0) }))),
    ("mask", .string("[redacted]")),
    ("min", .int(4))
  )

  // A call that holds what a case says it does: its client's clean settings,
  // the places of its entity's links, the entity's data, and the answer.
  private func holding(_ held: VMap) throws -> (ctx: Context, entity: Entity) {
    let clean = VMap(PrimaryUtilityTest.cleaning.entries)
    for (name, value) in held.entries["clean"]?.asMap?.entries ?? [:] { clean.entries[name] = value }
    let entity = ProjectNameEntityBase(client, nil, "file")
    entity.data = held.entries["data"] ?? .noval
    let ctx = SdkRunner.makeCtxFromMap(held, client, utility)
    ctx.cleancfg = try ProjectNameSDK.testSDK(
      nil, SdkRunner.translated(vm(("clean", .map(clean))))).getRootCtx().cleancfg
    ctx.config = vm(("entity", .map(vm(("file", .map(vm(("links", held.entries["links"] ?? .noval))))))))
    ctx.entity = entity
    return (ctx, entity)
  }

  private func runclean(_ kind: String) throws {
    try runset("clean", kind) { args in
      let held = args[0].asMap ?? VMap()
      let (ctx, entity) = try self.holding(held)
      return withExtendedLifetime(entity) {
        self.utility.clean(ctx, held.entries["value"] ?? .noval)
      }
    }
  }

  func testCleanText() throws { try runclean("text") }

  func testCleanLink() throws { try runclean("link") }

  func testDoneBasic() {
    runsection("done") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      return try self.utility.done(ctx)
    }
  }

  func testMakeErrorBasic() {
    runsection("makeError") { args in
      let ctxarg = args.first ?? .map(VMap())
      let ctx = OmniResolver.omniCtx(ctxarg, self.client, self.utility)

      var err: Error? = nil
      if 1 < args.count, let errMap = args[1].asMap {
        err = SdkRunner.errFromMap(errMap)
      }

      return try self.utility.makeError(ctx, err)
    }
  }

  func testMakeErrorNoThrow() throws {
    let ctx = makeTestFullCtx(client, utility)
    ctx.ctrl.throwErr = false
    ctx.result = Result(vm(
      ("ok", .bool(false)),
      ("resdata", .map(vm(("id", .string("safe01")))))
    ))

    let result = try utility.makeError(ctx, ctx.makeError("test_code", "test message"))
    let om = result.asMap
    XCTAssertTrue(om != nil && om!.entries["id"] == .string("safe01"),
      "expected id=safe01, got \(stringify(result))")
  }

  func testFeatureAddBasic() {
    let ctx = makeTestCtx(client, utility, nil)
    let startLen = client.features.count

    let feature = BaseFeature()
    utility.featureAdd(ctx, feature)

    XCTAssertEqual(client.features.count, startLen + 1)
  }

  func testFeatureHookBasic() throws {
    let hookClient = try ProjectNameSDK.testSDK(nil, nil)
    let hookUtility = hookClient.getUtility()
    let ctx = makeTestCtx(hookClient, hookUtility, nil)

    var called = false
    let hookFeature = TestHookFeature()
    hookFeature.hookFn = { called = true }
    hookClient.features = [hookFeature]

    hookUtility.featureHook(ctx, "TestHook")
    XCTAssertTrue(called, "expected TestHook to be called")
  }

  func testFeatureInitBasic() throws {
    let initClient = try ProjectNameSDK.testSDK(nil, nil)
    let initUtility = initClient.getUtility()
    let ctx = ownOptionsCtx(initClient, initUtility, vm(
      ("initfeat", .map(vm(("active", .bool(true)))))
    ))

    var initCalled = false
    let feature = TestInitFeature()
    feature.name = "initfeat"
    feature.active = true
    feature.initFn = { initCalled = true }

    initUtility.featureInit(ctx, feature)
    XCTAssertTrue(initCalled, "expected init to be called")
  }

  // THE `extend` SEAM IS REAL. options.extend is the runtime
  // feature-injection seam the README documents, and the constructor reads
  // it - but only after makeOptions' validate, which used to REJECT the key
  // because the option spec never named it. The seam was dead: a caller could
  // not hand in a feature the model did not activate, and every suite that
  // adopts a feature through `extend` passed VACUOUSLY on a client that
  // never held it. Pinned here, in the ungated suite, so the seam is proven
  // whatever features a project selects. Delete `extend` from
  // `main.kit.optspec` and this goes red.
  func testExtendOptionInstallsAndInitialisesTheFeature() throws {
    if let reason = OPTION["extend"]?.retired {
      throw XCTSkip("extend: skipped, this SDK retires the option" + (reason.isEmpty ? "" : ": " + reason))
    }
    var initCalled = false
    let feature = TestInitFeature()
    feature.name = "extra"
    feature.initFn = { initCalled = true }

    let opts = VMap()
    opts.entries["feature"] = .map(vm(("extra", .map(vm(("active", .bool(true)))))))
    opts.entries["extend"] = .list([.nat(feature)])

    let client = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(opts))

    XCTAssertTrue(client.features.contains { $0 === feature },
      "options.extend did not install the feature; installed: "
        + client.features.map { $0.getName() }.joined(separator: ","))
    XCTAssertTrue(initCalled,
      "the extended feature was installed but never initialised")
    XCTAssertFalse(isNil(gp(SdkRunner.atHome(client.options()), "extend")),
      "options.extend was validated away by makeOptions")
  }

  func testFeatureInitInactive() throws {
    let initClient = try ProjectNameSDK.testSDK(nil, nil)
    let initUtility = initClient.getUtility()
    let ctx = ownOptionsCtx(initClient, initUtility, vm(
      ("nofeat", .map(vm(("active", .bool(false)))))
    ))

    var initCalled = false
    let feature = TestInitFeature()
    feature.name = "nofeat"
    feature.active = false
    feature.initFn = { initCalled = true }

    initUtility.featureInit(ctx, feature)
    XCTAssertFalse(initCalled, "expected init NOT to be called for inactive feature")
  }

  func testFetcherLive() throws {
    var calls: [VMap] = []
    let fetch: SystemFetch = { url, fetchdef in
      let c = VMap()
      c.entries["url"] = .string(url)
      c.entries["init"] = .map(fetchdef)
      calls.append(c)
      let r = VMap()
      r.entries["status"] = .int(200)
      r.entries["statusText"] = .string("OK")
      return .map(r)
    }

    // Concrete base: a live construction must satisfy any server variables a
    // templated base URL declares; a literal base sidesteps the requirement.
    let opts = VMap()
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    opts.entries["base"] = .string("http://localhost:8080")
    opts.entries["system"] = .map(vm(("fetch", .nat(fetch))))
    let liveClient = try ProjectNameSDK(SdkRunner.atPath(opts))
    let liveUtility = liveClient.getUtility()
    let ctx = liveUtility.makeContext(
      ["opname": "load", "client": liveClient, "utility": liveUtility], nil)

    let fetchdef = VMap()
    fetchdef.entries["method"] = .string("GET")
    fetchdef.entries["headers"] = .map(VMap())
    _ = try liveUtility.fetcher(ctx, "http://example.com/test", fetchdef)

    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls.first?.entries["url"], .string("http://example.com/test"))
  }

  func testFetcherBlockedTestMode() throws {
    // Create a live SDK then set mode to test (not using testSDK, which
    // installs the test feature).
    let fetch: SystemFetch = { _, _ in .map(VMap()) }
    // Concrete base: a live construction must satisfy any server variables a
    // templated base URL declares; a literal base sidesteps the requirement.
    let opts = VMap()
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    opts.entries["base"] = .string("http://localhost:8080")
    opts.entries["system"] = .map(vm(("fetch", .nat(fetch))))
    let blockedClient = try ProjectNameSDK(SdkRunner.atPath(opts))
    blockedClient.mode = "test"

    let blockedUtility = blockedClient.getUtility()
    let ctx = blockedUtility.makeContext(
      ["opname": "load", "client": blockedClient, "utility": blockedUtility], nil)

    let fetchdef = VMap()
    fetchdef.entries["method"] = .string("GET")
    fetchdef.entries["headers"] = .map(VMap())

    XCTAssertThrowsError(
      try blockedUtility.fetcher(ctx, "http://example.com/test", fetchdef)
    ) { error in
      XCTAssertTrue(errMessage(error).contains("blocked"),
        "expected 'blocked' in error message, got \(errMessage(error))")
    }
  }

  // A Django route answers its slashless form with a relative Location. The
  // transport follows each hop, and answers a "manual" fetch with the 3xx.
  func testFetcherRedirect() throws {
    // A peer that closes first fails a write, not the process.
    _ = signal(SIGPIPE, SIG_IGN)
    #if os(Linux)
    let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
        #if os(Linux)
        return bind(fd, sa, len)
        #else
        // A bare bind here names an instance method XCTestCase inherits.
        return Darwin.bind(fd, sa, len)
        #endif
      }
    }
    listen(fd, 8)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    let base = "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"
    defer { close(fd) }

    let lock = NSLock()
    var seen: [String] = []
    let moved = ["/redirect/r1": "301 X\r\nLocation: /redirect/r1/", "/redirect/r1/": "308 X\r\nLocation: done"]
    Thread.detachNewThread {
      for _ in 0..<4 {
        let conn = accept(fd, nil, nil)
        if conn < 0 { return }
        var head = ""
        var buf = [UInt8](repeating: 0, count: 4096)
        while !head.contains("\r\n\r\n") {
          let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
          if got <= 0 { break }
          head += String(decoding: buf[0..<got], as: UTF8.self)
        }
        let parts = head.split(separator: " ")
        let path = 1 < parts.count ? String(parts[1]) : ""
        lock.lock(); seen.append(path); lock.unlock()
        let body = path == "/redirect/r1/done" ? "{\"id\":\"r1\"}" : ""
        let status = moved[path] ?? (body.isEmpty ? "404 X" : "200 X")
        let reply = Array(("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n" +
          "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)").utf8)
        _ = reply.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
        close(conn)
      }
    }

    let opts = VMap()
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    opts.entries["base"] = .string(base)
    // A project may start cache for every client, which would answer the second.
    opts.entries["feature"] = .map(vm(("cache", .map(vm(("active", .bool(false)))))))
    let liveClient = try ProjectNameSDK(SdkRunner.atPath(opts))
    let liveUtility = liveClient.getUtility()
    let ctx = liveUtility.makeContext(
      ["opname": "load", "client": liveClient, "utility": liveUtility], nil)
    func def(_ redirect: String?) -> VMap {
      let fetchdef = VMap()
      fetchdef.entries["method"] = .string("GET")
      fetchdef.entries["headers"] = .map(VMap())
      if let redirect = redirect { fetchdef.entries["redirect"] = .string(redirect) }
      return fetchdef
    }

    let res = try liveUtility.fetcher(ctx, base + "/redirect/r1", def(nil))
    XCTAssertEqual(gp(res, "status").asInt, 200)
    XCTAssertEqual(gp(res, "body").asString, "{\"id\":\"r1\"}")
    lock.lock(); let sent = seen; lock.unlock()
    XCTAssertEqual(sent, ["/redirect/r1", "/redirect/r1/", "/redirect/r1/done"])

    let manual = try liveUtility.fetcher(ctx, base + "/redirect/r1", def("manual"))
    XCTAssertEqual(gp(manual, "status").asInt, 301)
  }

  private typealias Arrival = (at: String, headers: [String: String], body: String)

  private static let redirectSecret = "REDIRECT-SECRET-q7w3e9r1"
  private static let redirectCredentials = [
    "authorization", "cookie", "x-api-key", "private-token", "x-acme-auth",
  ]

  // x-acme-auth is not a sensitive name: a credential by the value it holds.
  private func redirectHeaders() -> VMap {
    let secret = PrimaryUtilityTest.redirectSecret
    return vm(
      ("authorization", .string("Bearer " + secret)),
      ("cookie", .string("sid=" + secret)),
      ("x-api-key", .string(secret)),
      ("private-token", .string("pt-12345")),
      ("x-acme-auth", .string("v1 " + secret)),
      ("x-tenant", .string("acme")))
  }

  // The API's origin redirects; the other origin, another port, keeps what
  // reaches it. Each serves until it is told to stop. The secret is
  // registered as a caller's is: as the apikey. Answers the response, the
  // error and what arrived.
  private func redirectFetch(
    _ options: VMap, _ path: String, _ body: String?
  ) throws -> (res: Value, failed: Error?, arrived: [Arrival]) {
    let (apifd, apibase) = SdkRunner.listener()
    let (otherfd, otherbase) = SdkRunner.listener()
    let routes = [
      "/out": "302 X\r\nLocation: \(otherbase)/landed",
      "/out307": "307 X\r\nLocation: \(otherbase)/landed",
      "/in": "302 X\r\nLocation: /landed",
    ]

    let lock = NSLock()
    var arrived: [Arrival] = []
    for (fd, origin) in [(apifd, "api"), (otherfd, "other")] {
      Thread.detachNewThread {
        while true {
          let conn = accept(fd, nil, nil)
          if conn < 0 { return }
          var text = ""
          var buf = [UInt8](repeating: 0, count: 4096)
          while !text.contains("\r\n\r\n") {
            let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
            if got <= 0 { break }
            text += String(decoding: buf[0..<got], as: UTF8.self)
          }
          let parts = text.components(separatedBy: "\r\n\r\n")
          let lines = parts[0].components(separatedBy: "\r\n")
          let first = lines[0].split(separator: " ")
          let target = 1 < first.count ? String(first[1]) : ""
          var headers: [String: String] = [:]
          for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).lowercased()
            headers[name] = String(line[line.index(after: colon)...])
              .trimmingCharacters(in: .whitespaces)
          }
          var sent = parts.dropFirst().joined(separator: "\r\n\r\n")
          let length = Int(headers["content-length"] ?? "") ?? 0
          while sent.utf8.count < length {
            let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
            if got <= 0 { break }
            sent += String(decoding: buf[0..<got], as: UTF8.self)
          }
          if target != "/stop" {
            lock.lock()
            arrived.append((at: origin + " " + target, headers: headers, body: sent))
            lock.unlock()
          }
          let moved = origin == "api" ? routes[target] : nil
          let status = moved ?? "200 X"
          let answer = moved == nil ? "{\"id\":\"r1\"}" : ""
          let reply = Array(("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n" +
            "Content-Length: \(answer.utf8.count)\r\nConnection: close\r\n\r\n\(answer)").utf8)
          _ = reply.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
          close(conn)
          if target == "/stop" { return }
        }
      }
    }
    defer {
      for base in [apibase, otherbase] {
        _ = try? defaultHttpFetch(base + "/stop", vm(("method", .string("GET")), ("headers", .map(VMap()))))
      }
      close(apifd)
      close(otherfd)
    }

    // The secret as a caller's is registered: as the credential, and as a
    // value to clean where this SDK binds none.
    let secret = Value.string(PrimaryUtilityTest.redirectSecret)
    let opts = SdkRunner.credential(secret, secret)
    SdkRunner.place(opts, "clean", .map(vm(("values", .list([secret])))))
    for (key, val) in options.entries { SdkRunner.place(opts, key, val) }
    opts.entries["base"] = .string(apibase)
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    let liveClient = try ProjectNameSDK(SdkRunner.atPath(opts))
    let liveUtility = liveClient.getUtility()
    let ctx = liveUtility.makeContext(["opname": "load"], liveClient.getRootCtx())
    let fetchdef = vm(("method", .string("GET")), ("headers", .map(redirectHeaders())))
    if let body = body { fetchdef.entries["body"] = .string(body) }

    var res: Value = .noval
    var failed: Error? = nil
    do {
      res = try liveUtility.fetcher(ctx, apibase + path, fetchdef)
    } catch {
      failed = error
    }
    lock.lock(); let sent = arrived; lock.unlock()
    return (res: res, failed: failed, arrived: sent)
  }

  private func assertRedirectToAnotherOrigin(_ options: VMap) throws {
    let (res, failed, arrived) = try redirectFetch(options, "/out", nil)
    XCTAssertNil(failed)
    XCTAssertEqual(gp(res, "status").asInt, 200)
    XCTAssertEqual(arrived.map { $0.at }, ["api /out", "other /landed"])
    guard 2 == arrived.count else { return }
    for name in PrimaryUtilityTest.redirectCredentials {
      XCTAssertNotNil(arrived[0].headers[name], "the API itself was not sent \(name)")
      XCTAssertNil(arrived[1].headers[name], "another origin was sent \(name)")
    }
    XCTAssertEqual(arrived[1].headers["x-tenant"], "acme")
    let leaked = arrived[1].headers.values.filter { $0.contains(PrimaryUtilityTest.redirectSecret) }
    XCTAssertEqual(leaked, [], "another origin was sent the secret")
  }

  func testFetcherRedirectToAnotherOriginCarriesNoCredential() throws {
    try assertRedirectToAnotherOrigin(VMap())
  }

  func testFetcherRedirectToAnotherOriginWithCleanOff() throws {
    try assertRedirectToAnotherOrigin(vm(("clean", .map(vm(("active", .bool(false)))))))
  }

  func testFetcherRedirectOnTheSameOriginKeepsHeaders() throws {
    let (res, failed, arrived) = try redirectFetch(VMap(), "/in", nil)
    XCTAssertNil(failed)
    XCTAssertEqual(gp(res, "status").asInt, 200)
    XCTAssertEqual(arrived.map { $0.at }, ["api /in", "api /landed"])
    guard 2 == arrived.count else { return }
    for name in PrimaryUtilityTest.redirectCredentials + ["x-tenant"] {
      XCTAssertNotNil(arrived[1].headers[name], "the same origin lost \(name)")
    }
  }

  // Only a GET or HEAD follows. A platform that sends the body a GET is
  // given answers with the 307; one that refuses to send it reaches no origin.
  func testFetcherRedirectKeepsABodyOnItsOrigin() throws {
    let body = "BODY-" + PrimaryUtilityTest.redirectSecret
    let (res, failed, arrived) = try redirectFetch(VMap(), "/out307", body)
    XCTAssertEqual(arrived.filter { $0.at.hasPrefix("other ") }.map { $0.at }, [])
    if failed == nil {
      XCTAssertEqual(gp(res, "status").asInt, 307)
      XCTAssertEqual(arrived.map { $0.body }, [body])
    }
  }

  // Nothing listens on port 9: a request the guard let through fails there.
  func testFetcherGetOnlyGuard() throws {
    let opts = VMap()
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    opts.entries["base"] = .string("http://127.0.0.1:9")
    let liveClient = try ProjectNameSDK(SdkRunner.atPath(opts))
    let liveUtility = liveClient.getUtility()
    let ctx = liveUtility.makeContext(
      ["opname": "create", "client": liveClient, "utility": liveUtility], nil)
    let url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"
    func def(_ method: String) -> VMap {
      let fetchdef = VMap()
      fetchdef.entries["method"] = .string(method)
      fetchdef.entries["headers"] = .map(VMap())
      return fetchdef
    }

    let prior = ProcessInfo.processInfo.environment["VOXGIG_GETONLY_GUARD"]
    setenv("VOXGIG_GETONLY_GUARD", "TRUE", 1)
    defer {
      if let prior = prior { setenv("VOXGIG_GETONLY_GUARD", prior, 1) }
      else { unsetenv("VOXGIG_GETONLY_GUARD") }
    }

    XCTAssertThrowsError(try liveUtility.fetcher(ctx, url, def("POST"))) { error in
      let refused = error as? ProjectNameError
      XCTAssertEqual(refused?.code, "fetch_getonly_block")
      XCTAssertTrue(errMessage(error).contains("[GET-ONLY GUARD] blocked POST /planet/p1"), errMessage(error))
      XCTAssertFalse(errMessage(error).contains("GUARDKEY01"))
    }
    XCTAssertThrowsError(try liveUtility.fetcher(ctx, url, def("GET"))) { error in
      XCTAssertNotEqual((error as? ProjectNameError)?.code, "fetch_getonly_block")
    }
  }

  func testMakeContextBasic() {
    runsection("makeContext") { args in
      guard let inMap = args.first?.asMap else { return .noval }
      let ctx = self.utility.makeContext(self.nativeCtxMap(inMap), nil)
      let result = VMap()
      result.entries["id"] = .string(ctx.id)
      if let op = ctx.op {
        let opm = VMap()
        opm.entries["name"] = .string(op.name)
        opm.entries["input"] = .string(op.input)
        result.entries["op"] = .map(opm)
      }
      return .map(result)
    }
  }

  func testMakeFetchDefBasic() throws {
    let ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(vm(
      ("base", .string("http://localhost:8080")),
      ("prefix", .string("/api")),
      ("path", .string("items/{id}")),
      ("suffix", .string("")),
      ("params", .map(vm(("id", .string("item01"))))),
      ("query", .map(VMap())),
      ("headers", .map(vm(("content-type", .string("application/json"))))),
      ("method", .string("GET")),
      ("step", .string("start"))
    ))
    ctx.result = Result(VMap())

    let fetchdef = try utility.makeFetchDef(ctx)
    XCTAssertEqual(fetchdef.entries["method"], .string("GET"))
    let url = fetchdef.entries["url"]?.asString ?? ""
    XCTAssertTrue(url.contains("/api/items/item01"), "expected /api/items/item01 in \(url)")
    XCTAssertEqual(
      fetchdef.entries["headers"]?.asMap?.entries["content-type"],
      .string("application/json"))
    let hasBody = fetchdef.entries["body"].map { !isNil($0) } ?? false
    XCTAssertFalse(hasBody, "expected no body")
  }

  func testMakeFetchDefWithBody() throws {
    let ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(vm(
      ("base", .string("http://localhost:8080")),
      ("prefix", .string("")),
      ("path", .string("items")),
      ("suffix", .string("")),
      ("params", .map(VMap())),
      ("query", .map(VMap())),
      ("headers", .map(VMap())),
      ("method", .string("POST")),
      ("step", .string("start")),
      ("body", .map(vm(("name", .string("test")))))
    ))
    ctx.result = Result(VMap())

    let fetchdef = try utility.makeFetchDef(ctx)
    XCTAssertEqual(fetchdef.entries["method"], .string("POST"))
    guard let bodyStr = fetchdef.entries["body"]?.asString else {
      XCTFail("expected string body")
      return
    }
    XCTAssertTrue(bodyStr.contains("\"name\""), "expected \"name\" in \(bodyStr)")
  }

  func testMakeFetchDefNumberDigits() throws {
    let ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(vm(
      ("base", .string("http://localhost:8080")),
      ("prefix", .string("")),
      ("path", .string("items")),
      ("suffix", .string("")),
      ("params", .map(VMap())),
      ("query", .map(VMap())),
      ("headers", .map(VMap())),
      ("method", .string("POST")),
      ("step", .string("start")),
      ("body", .map(vm(("n", .list([
        .double(1234567.89), .double(0.1234567890123456), .int(9007199254740993),
      ])))))
    ))
    ctx.result = Result(VMap())

    let fetchdef = try utility.makeFetchDef(ctx)
    XCTAssertEqual(
      fetchdef.entries["body"]?.asString,
      "{\"n\":[1234567.89,0.1234567890123456,9007199254740993]}")
  }

  func testMakeOptionsBasic() {
    runsection("makeOptions") { args in
      let inMap = args.first?.asMap ?? VMap()
      // Test mode, so a case may leave out an option this SDK requires.
      let options = VMap(inMap.entries["options"]?.asMap?.entries ?? [:])
      SdkRunner.place(options, SdkRunner.pathOf("test.active"), .bool(true))
      var nctx: [String: Any?] = ["options": options]
      if let c = inMap.entries["config"]?.asMap { nctx["config"] = c }
      let ctx = self.utility.makeContext(nctx, nil)
      ctx.client = self.client
      ctx.utility = self.utility
      return .map(try self.utility.makeOptions(ctx))
    }
  }

  func testMakeRequestBasic() {
    runsection("makeRequest") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      ctx.options = self.client.options()

      _ = try self.utility.makeRequest(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return .noval
    }
  }

  func testMakeResponseBasic() {
    runsection("makeResponse") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)

      _ = try self.utility.makeResponse(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return .noval
    }
  }

  func testMakeResultBasic() throws {
    let ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(vm(
      ("base", .string("http://localhost:8080")),
      ("prefix", .string("/api")),
      ("path", .string("items/{id}")),
      ("suffix", .string("")),
      ("params", .map(vm(("id", .string("item01"))))),
      ("query", .map(VMap())),
      ("headers", .map(VMap())),
      ("method", .string("GET")),
      ("step", .string("start"))
    ))
    ctx.result = Result(vm(
      ("ok", .bool(true)),
      ("status", .int(200)),
      ("statusText", .string("OK")),
      ("headers", .map(VMap())),
      ("resdata", .map(vm(("id", .string("item01")), ("name", .string("Test")))))
    ))

    let result = try utility.makeResult(ctx)
    XCTAssertEqual(result.status, 200)
  }

  func testMakeResultNoSpec() {
    let ctx = makeTestFullCtx(client, utility)
    ctx.spec = nil
    ctx.result = Result(vm(
      ("ok", .bool(true)),
      ("status", .int(200)),
      ("statusText", .string("OK")),
      ("headers", .map(VMap()))
    ))

    XCTAssertThrowsError(try utility.makeResult(ctx))
  }

  func testMakeResultNoResult() {
    let ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(vm(("step", .string("start"))))
    ctx.result = nil

    XCTAssertThrowsError(try utility.makeResult(ctx))
  }

  func testMakeSpecBasic() throws {
    let setupOpts = try setupOptions("makeSpec", "a")
    let specClient = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(setupOpts))
    let specUtility = specClient.getUtility()

    runsection("makeSpec") { args in
      let ctx = OmniResolver.omniCtx(args[0], specClient, specUtility)
      ctx.options = specClient.options()

      _ = try specUtility.makeSpec(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return .noval
    }
  }

  func testMakePointBasic() throws {
    let ctx = makeTestCtx(client, utility, nil)
    let point = vm(
      ("parts", .list([.string("items"), .string("{id}")])),
      ("args", .map(vm(("params", .list([]))))),
      ("params", .list([])),
      ("alias", .map(VMap())),
      ("select", .map(VMap())),
      ("active", .bool(true)),
      ("transform", .map(VMap()))
    )
    ctx.op!.points = [point]

    _ = try utility.makePoint(ctx)
    XCTAssertNotNil(ctx.point)
  }

  // makePoint throws a refusal; the corpus reads its code.
  func testMakePointCorpus() {
    runsection("makePoint") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      // The case names its entity by a map, which the context cannot resolve an op from.
      let entname = getpath(args[0], jtp("entity", "name")).asString ?? ""
      let opname = getpath(args[0], jtp("opname")).asString ?? ""
      let points = ctx.config.map { getpath(.map($0), jtp("entity", entname, "op", opname, "points")) }
      ctx.op = Operation(vm(
        ("entity", .string(entname)),
        ("name", .string(opname)),
        ("input", .string(["create", "update", "patch"].contains(opname) ? "data" : "match")),
        ("points", points ?? .list(VList()))
      ))
      do {
        guard let point = try self.utility.makePoint(ctx) else { return .noval }
        return .map(point)
      } catch let err as ProjectNameError {
        return .map(vm(("code", .string(err.code))))
      }
    }
  }

  func testMakeUrlBasic() {
    runsection("makeUrl") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      if ctx.result == nil { ctx.result = Result(nil) }
      return .string(try self.utility.makeUrl(ctx))
    }
  }

  func testOperatorBasic() {
    runsection("operator") { args in
      let inMap = args.first?.asMap ?? VMap()
      let op = Operation(inMap)
      let out = VMap()
      out.entries["entity"] = .string(op.entity)
      out.entries["name"] = .string(op.name)
      out.entries["input"] = .string(op.input)
      let pts = VList()
      for p in op.points { pts.items.append(.map(p)) }
      out.entries["points"] = .list(pts)
      return .map(out)
    }
  }

  func testParamBasic() {
    runsection("param") { args in
      guard 2 <= args.count else { return .noval }

      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      // The corpus names the parameter; param takes its record.
      let paramdef = args[1].asString.map { ParamDef(name: $0) } ?? ParamDef(args[1].asMap ?? VMap())
      let result = self.utility.param(ctx, paramdef)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return result
    }
  }

  // Read from the config, never from a probe: a probe that finds no
  // credential is the regression this section exists to catch.
  func testPrepareAuthBasic() throws {
    guard nil != SdkRunner.atHome(gp(SdkConfig.sharedConfig(), "options").asMap).entries["auth"] else {
      throw XCTSkip("this SDK's config declares no auth, so it places no credential")
    }

    // The case sends its key as given: a scheme that encodes or signs it cannot.
    let setup = try setupOptions("prepareAuth", "a")
    guard let setupOpts = SdkRunner.keyed(setup, SdkRunner.RAW) else {
      throw XCTSkip(nil == SdkRunner.keyed(setup) ? SdkRunner.UNKEYED : SdkRunner.UNRAW)
    }
    let authClient = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(setupOpts))
    let authUtility = authClient.getUtility()

    // The probe asks prepareAuth under the scheme this client chose.
    let scheme = optionWalk(.map(authClient.options()), SdkRunner.pathOf("auth.scheme"))
    runsection("prepareAuth", scheme: scheme.isNoval ? nil : scheme) { args in
      let ctx = OmniResolver.omniCtx(args[0], authClient, authUtility)
      // The client's own option table, scheme and all.
      ctx.optable = authClient.getRootCtx().optable

      _ = try authUtility.prepareAuth(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return .noval
    }
  }

  func testPrepareBodyBasic() {
    runsection("prepareBody") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      return try self.utility.prepareBody(ctx)
    }
  }

  func testPrepareHeadersBasic() {
    runsection("prepareHeaders") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      return .map(self.utility.prepareHeaders(ctx))
    }
  }

  func testPrepareMethodBasic() {
    runsection("prepareMethod") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      // An op the API does not define resolves NO method: "" is Swift's
      // spelling of that, and the corpus expects a null (the entry for
      // opname "bad" carries no `out`).
      let method = self.utility.prepareMethod(ctx)
      return method.isEmpty ? .noval : .string(method)
    }
  }

  func testPrepareParamsBasic() {
    runsection("prepareParams") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      return .map(self.utility.prepareParams(ctx))
    }
  }

  func testPreparePathBasic() {
    runsection("preparePath") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      return .string(self.utility.preparePath(ctx))
    }
  }

  func testPreparePathSingle() {
    let ctx = makeTestFullCtx(client, utility)
    ctx.point = vm(
      ("parts", .list([.string("items")])),
      ("args", .map(vm(("params", .list([])))))
    )

    let path = utility.preparePath(ctx)
    XCTAssertEqual(path, "items")
  }

  func testPrepareQueryBasic() {
    runsection("prepareQuery") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)
      return .map(self.utility.prepareQuery(ctx))
    }
  }

  func testResultBasicBasic() {
    runsection("resultBasic") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)

      let result = self.utility.resultBasic(ctx)

      let res = VMap()
      res.entries["status"] = .int(Int64(result.status))
      res.entries["statusText"] = .string(result.statusText)
      if let err = result.err {
        let em = VMap()
        em.entries["message"] = .string(errMessage(err))
        res.entries["err"] = .map(em)
      }

      return .map(res)
    }
  }

  func testResultBodyBasic() {
    runsection("resultBody") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)

      _ = self.utility.resultBody(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return .noval
    }
  }

  func testResultHeadersBasic() {
    runsection("resultHeaders") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)

      _ = self.utility.resultHeaders(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return .noval
    }
  }

  func testTransformRequestBasic() {
    runsection("transformRequest") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)

      let result = self.utility.transformRequest(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return result
    }
  }

  func testTransformResponseBasic() {
    runsection("transformResponse") { args in
      let ctx = OmniResolver.omniCtx(args[0], self.client, self.utility)

      let result = self.utility.transformResponse(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)
      return result
    }
  }
}
