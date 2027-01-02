// Requests in flight at once on one client. Each registers and cleans
// secrets through the one registry the client holds, and updates what each
// active feature keeps for the client. A context keeps its own copy of the
// operation cache, so requests share no cache to race on.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class ConcurrencyTest: XCTestCase {
  private static let rounds = 200
  private static let width = 8
  private static let ops = 32
  private static let masked = "a [redacted] b [redacted] c"

  // What the racing threads report, under one lock.
  private final class Outcome {
    private let lock = NSLock()
    private var notes: [String] = []
    private var left: Int

    init(registering: Int) {
      left = registering
    }

    func note(_ what: String) {
      lock.lock()
      defer { lock.unlock() }
      notes.append(what)
    }

    var first: String? {
      lock.lock()
      defer { lock.unlock() }
      return notes.first
    }

    func registered() {
      lock.lock()
      defer { lock.unlock() }
      left -= 1
    }

    var registering: Bool { 0 < remaining }

    var remaining: Int {
      lock.lock()
      defer { lock.unlock() }
      return left
    }
  }

  // A live client whose transport answers at once.
  private static func liveClient() throws -> ProjectNameSDK {
    let fetcher: FetcherFunc = { _, _, _ in
      let res = VMap()
      res.entries["status"] = .int(200)
      res.entries["statusText"] = .string("OK")
      res.entries["headers"] = .map(VMap())
      res.entries["json"] = .nat({ () -> Value in .map(vm(("ok", .bool(true)))) } as NativeCall0)
      return .map(res)
    }
    return try ProjectNameSDK(SdkRunner.atPath(vm(
      ("auth", .map(vm(("active", .bool(false))))),
      ("base", .string("http://concurrency.test/api")),
      ("allow", .map(vm(("op", .list(VList([.string("direct")])))))),
      ("feature", .map(bare())),
      ("utility", .map(vm(("fetcher", .nat(fetcher))))))))
  }

  // Runs body on width threads, released once every one is waiting; a
  // thread's error is noted.
  private static func atOnce(
    _ outcome: Outcome, _ width: Int = ConcurrencyTest.width, _ body: @escaping (Int) throws -> Void
  ) {
    let ready = DispatchSemaphore(value: 0)
    let start = DispatchSemaphore(value: 0)
    let done = DispatchGroup()
    for n in 0..<width {
      done.enter()
      let thread = Thread {
        ready.signal()
        start.wait()
        do {
          try body(n)
        } catch {
          outcome.note("threw: \(error)")
        }
        done.leave()
      }
      thread.start()
    }
    for _ in 0..<width {
      ready.wait()
    }
    for _ in 0..<width {
      start.signal()
    }
    done.wait()
  }

  private static func addedSecret(_ round: Int, _ n: Int, _ k: Int) -> String {
    return "ADDED-SECRET-\(round)-\(n)-\(k)"
  }

  // Registers thread n's secrets, then counts the thread out.
  private static func registerSecrets(
    _ utility: Utility, _ root: Context, _ round: Int, _ n: Int, _ outcome: Outcome
  ) {
    defer { outcome.registered() }
    for k in 0..<ops {
      utility.cleanAdd(root, .string(addedSecret(round, n, k)))
    }
  }

  // The first secret registered in the round that a clean leaves raw.
  private static func unmaskedSecret(_ utility: Utility, _ root: Context, _ round: Int) -> String? {
    for n in 0..<(width / 2) {
      for k in 0..<ops {
        let added = addedSecret(round, n, k)
        if utility.clean(root, .string(added)).asString != "[redacted]" {
          return added
        }
      }
    }
    return nil
  }

  func testConcurrentFirstRequestsSucceed() throws {
    for round in 0..<ConcurrencyTest.rounds {
      // A fresh client each round, so every request in it is a first request.
      let client = try ConcurrencyTest.liveClient()
      let outcome = Outcome(registering: 0)
      ConcurrencyTest.atOnce(outcome) { n in
        let res = client.direct(vm(("path", .string("p\(n)"))))
        if gp(res, "ok") != .bool(true) {
          outcome.note("request \(n) failed: \(stringify(.map(res)))")
        }
      }
      if let first = outcome.first {
        XCTFail("round \(round): \(first)")
        return
      }
    }
  }

  // Secrets registered on some threads while others clean: every clean masks
  // what was registered before it, the longer secret whole, and no
  // registration is lost.
  func testConcurrentRegistrationKeepsEverySecretMasked() throws {
    let half = ConcurrencyTest.width / 2
    let masked = ConcurrencyTest.masked
    for round in 0..<(ConcurrencyTest.rounds / 4) {
      let client = try ConcurrencyTest.liveClient()
      let utility = client.getUtility()
      let root = client.getRootCtx()
      let inner = "INNER-SECRET-\(round)"
      utility.cleanAdd(root, .string(inner))
      utility.cleanAdd(root, .string("OUTER-\(inner)-TAIL"))
      let text = "a \(inner) b OUTER-\(inner)-TAIL c"
      XCTAssertEqual(utility.clean(root, .string(text)).asString, masked, "round \(round)")

      let outcome = Outcome(registering: half)
      ConcurrencyTest.atOnce(outcome) { n in
        if n < half {
          ConcurrencyTest.registerSecrets(utility, root, round, n, outcome)
          return
        }
        while outcome.registering {
          let got = utility.clean(root, .string(text)).asString ?? ""
          if got != masked {
            outcome.note("cleaned to: \(got)")
            return
          }
        }
      }
      if let first = outcome.first {
        XCTFail("round \(round) \(first)")
        return
      }
      if let raw = ConcurrencyTest.unmaskedSecret(utility, root, round) {
        XCTFail("round \(round): \(raw) was registered but not masked")
        return
      }
    }
  }

  // Requests on one client while secrets register on it: each request copies
  // the client's options, the registry among them.
  func testConcurrentRequestsSurviveRegistration() throws {
    let half = ConcurrencyTest.width / 2
    for round in 0..<(ConcurrencyTest.rounds / 4) {
      let client = try ConcurrencyTest.liveClient()
      let utility = client.getUtility()
      let root = client.getRootCtx()
      let outcome = Outcome(registering: half)
      ConcurrencyTest.atOnce(outcome) { n in
        if n < half {
          ConcurrencyTest.registerSecrets(utility, root, round, n, outcome)
          return
        }
        while outcome.registering {
          let res = client.direct(vm(("path", .string("p\(n)"))))
          if gp(res, "ok") != .bool(true) {
            outcome.note("a request failed: \(stringify(.map(res)))")
            return
          }
        }
      }
      if let first = outcome.first {
        XCTFail("round \(round) \(first)")
        return
      }
      if let raw = ConcurrencyTest.unmaskedSecret(utility, root, round) {
        XCTFail("round \(round): \(raw) was registered but not masked")
        return
      }
    }
  }

  // A feature's requests and what it keeps for the client: options set
  // beside active, the transport's answer ("fail" with a 503, "slow" after
  // the deadline), the property that counts each request once, and the one
  // holding the records, or the last record's number, that number each once.
  private struct FeatureRun {
    var options: [(String, Value)] = []
    var answer = ""
    var count = ""
    var seq = ""
  }

  private static let featureRuns: [String: FeatureRun] = [
    "audit": FeatureRun(count: "records", seq: "records"),
    "clienttrack": FeatureRun(count: "requests"),
    "cost": FeatureRun(count: "total.calls", seq: "last.seq"),
    "idempotency": FeatureRun(options: [("methods", .list(VList([.string("GET"), .string("POST")])))], count: "issued"),
    "log": FeatureRun(options: [("level", .string("warn"))]),
    "metrics": FeatureRun(count: "total.count"),
    "netsim": FeatureRun(count: "calls"),
    "proxy": FeatureRun(options: [("url", .string("http://proxy.concurrency.test:3128"))], count: "routed"),
    "ratelimit": FeatureRun(options: [("rate", .int(1000000))]),
    "rbac": FeatureRun(
      options: [("rules", .map(vm(("*", .string("read"))))), ("permissions", .list(VList([.string("read")])))],
      count: "allowed"),
    "retry": FeatureRun(
      options: [("count", .int(1)), ("delay", .map(vm(("min", .int(0)), ("max", .int(0)))))],
      answer: "fail", count: "attempts"),
    "streaming": FeatureRun(count: "opened"),
    "telemetry": FeatureRun(count: "spans"),
    "timeout": FeatureRun(options: [("ms", .int(1))], answer: "slow", count: "count"),
  ]

  // Answers each request with a list of one record, or as answer says.
  private static func featureFetch(_ answer: String) -> SystemFetch {
    return { _, _ in
      if answer == "slow" {
        Thread.sleep(forTimeInterval: 0.05)
      }
      let failed = answer == "fail"
      return .map(vm(
        ("status", .int(failed ? 503 : 200)),
        ("statusText", .string(failed ? "Service Unavailable" : "OK")),
        ("headers", .map(vm(("content-type", .string("application/json"))))),
        ("json", .nat({ () -> Value in .list(VList([.map(vm(("id", .string("c1"))))])) } as NativeCall0))))
    }
  }

  // A project may start these for every client: a cache would answer some of
  // these requests, and a rate limit would hold them.
  private static func bare() -> VMap {
    vm(
      ("cache", .map(vm(("active", .bool(false))))),
      ("ratelimit", .map(vm(("active", .bool(false))))))
  }

  // A live client with the named feature active, or with none where name is "".
  private static func featureClient(_ name: String, _ run: FeatureRun) throws -> ProjectNameSDK {
    let options = vm(
      ("auth", .map(vm(("active", .bool(false))))),
      ("base", .string("http://concurrency.test/api")),
      ("system", .map(vm(("fetch", .nat(featureFetch(run.answer)))))))
    let features = bare()
    if name != "" {
      let feature = vm(("active", .bool(true)))
      for (key, value) in run.options {
        feature.entries[key] = value
      }
      features.entries[name] = .map(feature)
    }
    options.entries["feature"] = .map(features)
    return try ProjectNameSDK(SdkRunner.atPath(options))
  }

  // The first of the SDK's entities, by name, whose list succeeds on client.
  private static func lister(_ client: ProjectNameSDK) -> ((ProjectNameSDK) -> ProjectNameEntityBase)? {
    for name in CodecEntities.entities.keys.sorted() {
      let make = CodecEntities.entities[name]!
      if nil != (try? make(client).list(nil, nil)) {
        return make
      }
    }
    return nil
  }

  // The property of the client's named feature that path names, read through
  // stored properties and optionals.
  private static func property(_ client: ProjectNameSDK, _ name: String, _ path: String) -> Any? {
    var at: Any? = client.features.first { $0.getName() == name }
    for key in path.split(separator: ".") {
      guard let here = at else {
        return nil
      }
      var mirror = Mirror(reflecting: here)
      if mirror.displayStyle == .optional {
        guard let wrapped = mirror.children.first?.value else {
          return nil
        }
        mirror = Mirror(reflecting: wrapped)
      }
      at = mirror.children.first { $0.label == String(key) }?.value
    }
    return at
  }

  // Requests at once on one client with each of the SDK's features active:
  // what a feature keeps for the client is shared by every request, and
  // counts each request once.
  func testConcurrentFeaturesCountEachRequestOnce() throws {
    guard try nil != ConcurrencyTest.lister(ConcurrencyTest.featureClient("", FeatureRun())) else {
      throw XCTSkip("no entity of this SDK lists")
    }

    let names = (gp(SdkConfig.sharedConfig(), "feature").asMap.map { Array($0.entries.keys) } ?? [])
      // The test feature answers in place of the transport.
      .filter { $0 != "test" }
      .sorted()

    let rounds = ConcurrencyTest.rounds / 10
    let total = rounds * ConcurrencyTest.width
    var ran = 0
    for name in names {
      let run = ConcurrencyTest.featureRuns[name] ?? FeatureRun()
      let client = try ConcurrencyTest.featureClient(name, run)
      // A feature can refuse a request by its shape, as validate refuses a
      // list missing a required parameter: list an entity it accepts. The limit
      // of a slow run is left out, as a busy machine passes it.
      let probed = "slow" == run.answer ? FeatureRun() : FeatureRun(options: run.options)
      guard let make = try ConcurrencyTest.lister(
        ConcurrencyTest.featureClient(name, probed)) else {
        print("features: no entity lists with \(name) active")
        continue
      }
      let outcome = Outcome(registering: 0)
      for _ in 0..<rounds {
        ConcurrencyTest.atOnce(outcome) { _ in
          do {
            _ = try make(client).list(nil, nil)
            if run.answer != "" {
              outcome.note("a request succeeded against a \(run.answer) transport")
            }
          } catch {
            if run.answer == "" {
              outcome.note("a request failed: \(error)")
            }
          }
        }
      }
      if let first = outcome.first {
        XCTFail("\(name): \(first)")
        continue
      }

      if run.count != "" {
        let counted = ConcurrencyTest.property(client, name, run.count)
        let got = (counted as? Int) ?? (counted as? [VMap])?.count ?? -1
        if got != total {
          XCTFail("\(name): \(run.count) is \(got) after \(total) requests")
          continue
        }
      }

      if run.seq != "" {
        let numbered = ConcurrencyTest.property(client, name, run.seq)
        if let records = numbered as? [VMap] {
          let seqs = records.compactMap { $0.entries["seq"]?.asInt }
          if Set(seqs).count != records.count {
            XCTFail("\(name): \(records.count) records carry \(Set(seqs).count) distinct sequence numbers")
            continue
          }
        } else if (numbered as? Int) != total {
          XCTFail("\(name): \(run.seq) is \(String(describing: numbered)) after \(total) requests")
          continue
        }
      }
      ran += 1
    }
    print("features: ran \(ran) of \(names.count)")
  }

  // Requests at once on one test-mode client: the mock serves each from the
  // records it holds, which a list marks as it reads them.
  func testConcurrentTestModeRequestsSucceed() throws {
    let seeded = { (name: String) throws -> ProjectNameSDK in
      try ProjectNameSDK.testSDK(vm(("entity", .map(vm((name, .map(vm(("c1", .map(VMap()))))))))),
        SdkRunner.atPath(vm(("feature", .map(ConcurrencyTest.bare())))))
    }
    var found: (make: (ProjectNameSDK) -> ProjectNameEntityBase, name: String)? = nil
    for name in CodecEntities.entities.keys.sorted() {
      let make = CodecEntities.entities[name]!
      if 1 == (try? make(seeded(name)).list(nil, nil))?.asList?.items.count {
        found = (make, name)
        break
      }
    }
    guard let entity = found else {
      throw XCTSkip("no entity of this SDK lists in test mode")
    }

    let client = try seeded(entity.name)
    let outcome = Outcome(registering: 0)
    ConcurrencyTest.atOnce(outcome) { _ in
      for i in 0..<ConcurrencyTest.rounds {
        let listed = try entity.make(client).list(nil, nil)
        if 1 != listed.asList?.items.count {
          outcome.note("list \(i) answered \(stringify(listed))")
          return
        }
      }
    }
    if let first = outcome.first {
      XCTFail(first)
    }
  }

  private static let abandonedRounds = 10

  // Opened once, and waited for by any number of threads.
  private final class Latch: @unchecked Sendable {
    private let gate = NSCondition()
    private var opened = false

    func open() {
      gate.lock()
      opened = true
      gate.broadcast()
      gate.unlock()
    }

    func wait() {
      gate.lock()
      while !opened {
        gate.wait()
      }
      gate.unlock()
    }
  }

  // Sits between timeout and cost, and holds an attempt until the test lets it
  // go: before it is sent where early, else, by the transport, once it is. The
  // attempt then writes on its call, as a wrapper does.
  private final class HeldFeature: BaseFeature {
    private static let mark = "x-held"

    let early: Bool
    let sent = Latch()
    let released = Latch()
    private let ended = Latch()
    // What the call does first, and what the attempt does last.
    var start: (Context) -> Void = { _ in }
    var late: (Context) -> Void = { _ in }
    private(set) var call: Context?

    init(early: Bool) {
      self.early = early
      super.init()
      name = "held"
    }

    override func initFeature(_ ctx: Context, _ options: VMap) {
      let inner = ctx.utility!.fetcher!
      ctx.utility!.fetcher = { [early, late, released, ended] own, url, fetchdef in
        if early {
          released.wait()
        }
        defer {
          own.out[HeldFeature.mark] = "1"
          own.ctrl.explain?.entries[HeldFeature.mark] = .string("1")
          fetchdef.entries["headers"]?.asMap?.entries[HeldFeature.mark] = .string("1")
          late(own)
          ended.open()
        }
        return try inner(own, url, fetchdef)
      }
    }

    override func prePoint(_ ctx: Context) { start(ctx) }

    // The caller comes here with its own call once it has an answer or has
    // given up, and goes on once the attempt is sent, unless that is held.
    override func preResponse(_ ctx: Context) {
      call = ctx
      if !early {
        sent.wait()
      }
    }

    // How much of what the attempt wrote the caller's call holds.
    func marks() -> Int {
      let mark = HeldFeature.mark
      return (true == call?.out.keys.contains(mark) ? 1 : 0)
        + (nil == call?.ctrl.explain?.entries[mark] ? 0 : 1)
        + (nil == call?.spec?.headers.entries[mark] ? 0 : 1)
    }

    // Lets an attempt the deadline gave up on finish.
    func land() {
      released.open()
      // Read as the attempt writes, for a race detector to judge.
      _ = marks()
      ended.wait()
      XCTAssertEqual((call?.ctrl.err as? ProjectNameError)?.code, "timeout")
    }
  }

  // An entity that lists, on an SDK that takes a feature of the test's own and
  // these options.
  private static func heldLister(_ options: String...) throws -> (ProjectNameSDK) -> ProjectNameEntityBase {
    for id in ["extend"] + options {
      guard let entry = OPTION[id], nil == entry.retired else {
        throw XCTSkip("this SDK takes no \(id) option")
      }
    }
    guard let make = try lister(featureClient("", FeatureRun())) else {
      throw XCTSkip("no entity of this SDK lists")
    }
    return make
  }

  // Lists once on a new client whose attempt held holds, and returns the client.
  // A project may start retry, which would send another.
  private static func heldList(
    _ held: HeldFeature, _ make: (ProjectNameSDK) -> ProjectNameEntityBase, _ ms: Int, _ cost: VMap? = nil
  ) throws -> ProjectNameSDK {
    let fetch: SystemFetch = { [sent = held.sent, released = held.released] url, fetchdef in
      sent.open()
      released.wait()
      return featureFetch("")(url, fetchdef)
    }
    let features: [VMap] = (cost.map { [$0] } ?? []) + [
      vm(("name", .string("held")), ("active", .bool(true))),
      vm(("name", .string("timeout")), ("active", .bool(true)), ("ms", .int(Int64(ms)))),
      vm(("name", .string("retry")), ("active", .bool(false))),
    ]
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("auth", .map(vm(("active", .bool(false))))),
      ("base", .string("http://concurrency.test/api")),
      ("system", .map(vm(("fetch", .nat(fetch))))),
      ("feature", .list(VList(features.map { .map($0) }))),
      ("extend", .list(VList([.nat(held)]))))))
    _ = try make(client).list(nil, vm(("explain", .map(VMap())), ("throw", .bool(false))))
    return client
  }

  // More requests than the global queue has threads.
  private static let crowd = 64

  // A live client whose requests go out to base, or to fetch where one is given.
  private static func crowdClient(_ base: String, _ timeout: VMap, _ fetch: SystemFetch? = nil) throws
    -> ProjectNameSDK
  {
    let features = bare()
    features.entries["retry"] = .map(vm(("active", .bool(false))))
    features.entries["timeout"] = .map(timeout)
    return try ProjectNameSDK(SdkRunner.atPath(vm(
      ("auth", .map(vm(("active", .bool(false))))),
      ("base", .string(base)),
      ("allow", .map(vm(("op", .list(VList([.string("direct")])))))),
      ("feature", .map(features)),
      ("system", .map(fetch.map { vm(("fetch", .nat($0))) } ?? VMap())))))
  }

  // Requests answered once all of them are sent: none reaches its limit while
  // its attempt waits for a thread.
  func testConcurrentAttemptsAreSentAtOnce() throws {
    guard let entry = OPTION["feature.timeout.ms"], nil == entry.retired else {
      throw XCTSkip("this SDK takes no feature.timeout.ms option")
    }
    let crowd = ConcurrencyTest.crowd
    let (sent, every) = (Outcome(registering: crowd), Latch())
    let client = try ConcurrencyTest.crowdClient("http://concurrency.test/api",
      vm(("active", .bool(true)), ("ms", .int(5000)))) { url, fetchdef in
      sent.registered()
      if !sent.registering {
        every.open()
      }
      every.wait()
      return ConcurrencyTest.featureFetch("")(url, fetchdef)
    }
    let answered = Outcome(registering: crowd)
    ConcurrencyTest.atOnce(answered, crowd) { n in
      let res = client.direct(vm(("path", .string("p\(n)"))))
      if gp(res, "ok") == .bool(true) {
        answered.registered()
      }
    }
    every.open()
    print("attempts: \(crowd - answered.remaining) of \(crowd) sent at once")
    XCTAssertEqual(answered.remaining, 0, "attempts that waited for a thread")
  }

  // Requests from the global queue by the SDK's own transport: each is
  // answered, though its callers can hold every thread of that queue.
  func testConcurrentRequestsFromTheGlobalQueueAreAnswered() throws {
    let crowd = ConcurrencyTest.crowd
    let server = OriginListener { _ in (200, nil) }
    defer { server.stop() }
    let client = try ConcurrencyTest.crowdClient(
      "http://127.0.0.1:\(server.port)", vm(("active", .bool(false))))
    let (answered, done) = (Outcome(registering: crowd), DispatchGroup())
    for n in 0..<crowd {
      DispatchQueue.global().async(group: done) {
        let res = client.direct(vm(("path", .string("p\(n)"))))
        if gp(res, "ok") == .bool(true) {
          answered.registered()
        }
      }
    }
    _ = done.wait(timeout: .now() + 20)
    print("callbacks: \(crowd - answered.remaining) of \(crowd) calls from the global queue answered")
    XCTAssertEqual(answered.remaining, 0, "calls without an answer")
  }

  // An attempt the deadline gave up on runs on, on a thread of its own, and
  // nothing it writes then reaches the caller. What an attempt taken in time
  // wrote does.
  func testConcurrentAbandonedAttemptLeavesItsCallAlone() throws {
    let make = try ConcurrencyTest.heldLister("feature.timeout.ms")
    let rounds = ConcurrencyTest.abandonedRounds
    var seen = 0
    for round in 0..<rounds {
      let held = HeldFeature(early: 1 == round % 2)
      _ = try ConcurrencyTest.heldList(held, make, 5)
      held.land()
      seen += held.marks()
    }
    print("timeout: \(rounds) abandoned attempt(s), \(seen) write(s) seen by the caller")
    XCTAssertEqual(seen, 0, "write(s) of an abandoned attempt on its caller's call")

    let held = HeldFeature(early: false)
    held.released.open()
    _ = try ConcurrencyTest.heldList(held, make, 60000)
    XCTAssertEqual(held.marks(), 3, "of the 3 writes of an attempt taken in time")
  }

  // Has a call's entity hand out a link to a file as its url, as a model says it.
  private static func linked(_ ctx: Context) {
    let name = ctx.entity!.getName()
    let config = VMap(ctx.config!.entries)
    let entities = VMap(gp(config, "entity").asMap!.entries)
    let entity = VMap(gp(entities, name).asMap!.entries)
    entity.entries["links"] = .list(VList([.string("url")]))
    entities.entries[name] = .map(entity)
    config.entries["entity"] = .map(entities)
    ctx.config = config
  }

  // An attempt the deadline gave up on masks the links its call held when it
  // started, whatever the caller does with its entity since. What the attempt
  // is told for itself stays with it.
  func testConcurrentAbandonedAttemptKeepsItsSecretsToItself() throws {
    let make = try ConcurrencyTest.heldLister("feature.timeout.ms")
    for round in 0..<ConcurrencyTest.abandonedRounds {
      let link = "https://files.example.test/e1?sig=" + ConcurrencyTest.addedSecret(round, 0, 0)
      let known = ConcurrencyTest.addedSecret(round, 1, 0)
      let told = ConcurrencyTest.addedSecret(round, 2, 0)
      var entity: Entity?
      var shown: Value = .noval
      let held = HeldFeature(early: 1 == round % 2)
      held.start = { ctx in
        ConcurrencyTest.linked(ctx)
        entity = ctx.entity
        entity?.data(.map(vm(("url", .string(link)))))
        ctx.utility!.cleanAddCall(ctx, .string(known))
      }
      held.late = { ctx in
        ctx.utility!.cleanAddCall(ctx, .string(told))
        shown = ctx.utility!.clean(ctx, .string("\(known) \(told) \(link)"))
      }
      _ = try ConcurrencyTest.heldList(held, make, 5)
      let call = held.call!
      entity?.data(.map(vm(("id", .string("e2")))))
      held.land()
      XCTAssertEqual(shown.asString, "[redacted] [redacted] [redacted]", "the attempt shows")
      XCTAssertFalse(call.utility!.cleanSecret(call, "x-note", .string(told)),
        "the caller masks what the attempt was told")
    }
  }

  // The attempts the client's cost feature charged, at a price of 1 each:
  // those filed under an operation, and those under _.direct.
  private static func chargedAttempts(_ client: ProjectNameSDK) -> (own: Int, direct: Int) {
    var charged = (own: 0, direct: 0)
    guard let ops = property(client, "cost", "ops") else {
      return charged
    }
    for op in Mirror(reflecting: ops).children {
      let entry = Mirror(reflecting: op.value).children.map { $0.value }
      let amount = Mirror(reflecting: entry[1]).children.first { $0.label == "amount" }?.value as? Double
      if entry[0] as? String == "_.direct" {
        charged.direct += Int(amount ?? -1)
      } else {
        charged.own += Int(amount ?? -1)
      }
    }
    return charged
  }

  // cost files an attempt the deadline gave up on once, under the operation
  // that sent it, whether it was sent before the deadline or after.
  func testConcurrentAbandonedAttemptIsChargedToItsOperation() throws {
    let make = try ConcurrencyTest.heldLister("feature.timeout.ms", "feature.cost.unit")
    let rounds = ConcurrencyTest.abandonedRounds
    var charged = (own: 0, direct: 0)
    for round in 0..<rounds {
      let held = HeldFeature(early: 1 == round % 2)
      let client = try ConcurrencyTest.heldList(
        held, make, 5, vm(("name", .string("cost")), ("active", .bool(true)), ("unit", .int(1))))
      let early = ConcurrencyTest.chargedAttempts(client).own
      held.land()
      XCTAssertEqual(early, held.early ? 0 : 1, "attempt(s) charged as the caller gave up on one")
      XCTAssertEqual(ConcurrencyTest.property(client, "cost", "total.calls") as? Int, 1,
        "call(s) for one request")
      let filed = ConcurrencyTest.chargedAttempts(client)
      charged = (charged.own + filed.own, charged.direct + filed.direct)
    }
    print("cost: \(rounds) timed out request(s) charged \(charged.own) attempt(s) "
      + "to their operation, \(charged.direct) to _.direct")
    XCTAssertEqual(charged.own, rounds, "attempt(s) charged to their operation")
    XCTAssertEqual(charged.direct, 0, "attempt(s) filed under _.direct")
  }

  // A token endpoint and an API behind one fetch. A refresh takes pause and
  // answers the next token, or a 503 after 0.3 s while failing. The API refuses
  // stale, the nth such request after n times gap.
  private final class TokenApi {
    static let url = "http://concurrency.test/auth/token"
    static let stale = "CONCURRENCY-STALE"
    // Under HTTP Basic: in whole groups with its colon, whatever secret comes after.
    private static let encoded = Data((stale + ":").utf8).base64EncodedString()

    var failing = false
    var pause = 0.01
    var gap = 0.0
    var expires = 0
    // Refusals are answered once this many requests have met one.
    var together = 0

    private let gate = NSCondition()
    private var counts = (refreshes: 0, refused: 0)

    var refreshes: Int {
      gate.lock()
      defer { gate.unlock() }
      return counts.refreshes
    }

    var refused: Int {
      gate.lock()
      defer { gate.unlock() }
      return counts.refused
    }

    func fetch(_ url: String, _ fetchdef: VMap) -> Value {
      if TokenApi.url == url {
        return refresh()
      }
      let sent = (gp(fetchdef, "headers").asMap?.entries.values.compactMap { $0.asString } ?? []) + [url]
      if sent.contains(where: { $0.contains(TokenApi.stale) || $0.contains(TokenApi.encoded) }) {
        return refuse()
      }
      return TokenApi.reply(200, vm(("ok", .bool(true))))
    }

    private func refresh() -> Value {
      gate.lock()
      counts.refreshes += 1
      let body = vm(("access_token", .string("CONCURRENCY-ACCESS-\(counts.refreshes)")))
      gate.unlock()
      if failing {
        Thread.sleep(forTimeInterval: 0.3)
        return TokenApi.reply(503, VMap())
      }
      Thread.sleep(forTimeInterval: pause)
      if 0 < expires {
        body.entries["expires_in"] = .int(Int64(expires))
      }
      return TokenApi.reply(200, body)
    }

    private func refuse() -> Value {
      let deadline = Date().addingTimeInterval(5)
      gate.lock()
      let before = counts.refused
      counts.refused += 1
      gate.broadcast()
      while counts.refused < together, gate.wait(until: deadline) {}
      gate.unlock()
      Thread.sleep(forTimeInterval: Double(before) * gap)
      return TokenApi.reply(401, VMap())
    }

    private static func reply(_ status: Int, _ body: VMap) -> Value {
      return .map(vm(
        ("status", .int(Int64(status))),
        ("statusText", .string("X")),
        ("headers", .map(VMap())),
        ("json", .nat({ () -> Value in .map(body) } as NativeCall0))))
    }
  }

  // Skips a test of the refresh, having said why after label, where this SDK
  // cannot run it.
  private static func needsRefresh(_ label: String) throws {
    let config = SdkConfig.sharedConfig()
    let lacking: String? =
      nil == gp(config, "feature").asMap?.entries["secrets"] ? "this SDK lacks the secrets feature"
      : nil == SdkRunner.atHome(gp(config, "options").asMap).entries["auth"] ? "this SDK's config declares no auth"
      : nil == SdkRunner.keyed(nil) ? SdkRunner.UNKEYED : nil
    if let lacking = lacking {
      print("\(label): skipped, \(lacking)")
      throw XCTSkip(lacking)
    }
  }

  // A live client whose secrets feature refreshes its token from api, holding
  // token to start with where one is given.
  private static func refreshClient(_ api: TokenApi, _ token: String? = nil) throws -> ProjectNameSDK {
    let features = bare()
    features.entries["secrets"] = .map(vm(
      ("active", .bool(true)),
      ("cache", .bool(true)),
      ("exchange", .map(vm(
        ("active", .bool(true)),
        ("grant", .string("refresh_token")),
        ("url", .string(TokenApi.url)),
        ("request", .string("refresh_token")),
        ("response", .string("access_token")),
        ("statuses", .list([.int(401)])),
        ("retries", .int(1)))))))
    let fetch: SystemFetch = { url, fetchdef in api.fetch(url, fetchdef) }
    let options = SdkRunner.credential(
      token.map { .string($0) } ?? .noval, .noval, SdkRunner.schemeOf(SdkRunner.keyed(nil)))
    options.entries["base"] = .string("http://concurrency.test/api")
    options.entries["allow"] = .map(vm(("op", .list([.string("direct")]))))
    options.entries["refresh"] = .string("CONCURRENCY-REFRESH")
    options.entries["feature"] = .map(features)
    options.entries["system"] = .map(vm(("fetch", .nat(fetch))))
    return try ProjectNameSDK(SdkRunner.atPath(SdkRunner.keyed(options)))
  }

  // What width requests answered, on threads released together, the nth begun
  // after n times gap.
  private static func requestsAtOnce(_ client: ProjectNameSDK, _ gap: Double = 0) -> [VMap] {
    let lock = NSLock()
    var results: [VMap] = []
    atOnce(Outcome(registering: 0)) { n in
      Thread.sleep(forTimeInterval: Double(n) * gap)
      let res = client.direct(vm(("path", .string("p\(n)"))))
      lock.lock()
      defer { lock.unlock() }
      results.append(res)
    }
    return results
  }

  private static func succeeded(_ results: [VMap]) -> Int {
    return results.filter { .bool(true) == gp($0, "ok") }.count
  }

  // First requests at once on a new client while its token endpoint fails: they
  // share one refresh and its error, and the request after them refreshes again.
  func testConcurrentFirstRequestsShareOneFailedRefresh() throws {
    try ConcurrencyTest.needsRefresh("refresh")

    let api = TokenApi()
    api.failing = true
    let client = try ConcurrencyTest.refreshClient(api)
    let results = ConcurrencyTest.requestsAtOnce(client)
    let first = api.refreshes
    let shared = results.filter {
      String(describing: $0.entries["err"]?.asNative).contains("token exchange failed: 503")
    }.count
    api.failing = false
    let next = client.direct(vm(("path", .string("next"))))

    let width = ConcurrencyTest.width
    print("refresh: \(shared) of \(width) first requests shared \(first) failed refresh(s)")
    XCTAssertEqual(first, 1, "refresh(es) by the first requests")
    XCTAssertEqual(shared, width, "first requests that failed with the refresh's error")
    XCTAssertEqual(ConcurrencyTest.succeeded([next]), 1, "of the next request: \(stringify(.map(next)))")
    XCTAssertEqual(api.refreshes, 2, "refresh(es) in all")
  }

  // Requests at once whose token the API refuses, each refusal answered later
  // than the one before: they share one refresh.
  func testConcurrentRefusedRequestsShareOneRefresh() throws {
    try ConcurrencyTest.needsRefresh("refusal")

    let api = TokenApi()
    api.gap = 0.005
    api.together = ConcurrencyTest.width
    let results = ConcurrencyTest.requestsAtOnce(try ConcurrencyTest.refreshClient(api, TokenApi.stale))
    let served = ConcurrencyTest.succeeded(results)

    print("refusal: \(served) of \(api.refused) refused requests shared \(api.refreshes) refresh(s)")
    XCTAssertEqual(api.refused, ConcurrencyTest.width, "requests refused")
    XCTAssertEqual(served, ConcurrencyTest.width, "requests that succeeded")
    XCTAssertEqual(api.refreshes, 1, "refresh(es)")
  }

  // Requests begun one after another while a token is refreshed, each carrying
  // the token held as it began: refused for that one, it takes the token
  // refreshed since.
  func testConcurrentRefusalsAreJudgedByTheTokenCarried() throws {
    try ConcurrencyTest.needsRefresh("placement")

    let api = TokenApi()
    api.pause = 0.02
    api.gap = 0.005
    let results = ConcurrencyTest.requestsAtOnce(
      try ConcurrencyTest.refreshClient(api, TokenApi.stale), 0.005)
    let served = ConcurrencyTest.succeeded(results)

    print("placement: \(served) of \(ConcurrencyTest.width) requests made while a token was refreshed "
      + "shared \(api.refreshes) refresh(s)")
    XCTAssertEqual(served, ConcurrencyTest.width, "requests that succeeded")
    XCTAssertEqual(api.refreshes, 1, "refresh(es)")
  }

  // Requests begun one after another once the token is past its life: they share
  // one renewal.
  func testConcurrentRequestsPastATokensLifeShareOneRenewal() throws {
    try ConcurrencyTest.needsRefresh("renewal")

    let api = TokenApi()
    api.pause = 0.02
    api.expires = 1
    let client = try ConcurrencyTest.refreshClient(api)
    let first = client.direct(vm(("path", .string("first"))))
    api.expires = 0
    Thread.sleep(forTimeInterval: 1.1)
    let served = ConcurrencyTest.succeeded(ConcurrencyTest.requestsAtOnce(client, 0.005))
    let renewed = api.refreshes - 1

    print("renewal: \(served) of \(ConcurrencyTest.width) requests past their token's life "
      + "shared \(renewed) refresh(s)")
    XCTAssertEqual(ConcurrencyTest.succeeded([first]), 1, "of the first request: \(stringify(.map(first)))")
    XCTAssertEqual(served, ConcurrencyTest.width, "requests that succeeded")
    XCTAssertEqual(renewed, 1, "renewal(s)")
  }
}
