// A client the caller lets go is freed, with its root context, its utility and
// its features, after a call that failed too; a context kept past its client
// sends nothing; and an attempt the timeout feature abandons keeps its client
// only until it ends.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class ClientLifetimeTest: XCTestCase {
  static func hasFeature(_ name: String) -> Bool {
    gp(SdkConfig.makeConfig(), "feature").asMap?.entries[name] != nil
  }

  // Counts the requests sent, and holds each until released.
  final class Wire: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let gate: DispatchSemaphore?

    init(held: Bool) {
      gate = held ? DispatchSemaphore(value: 0) : nil
    }

    var sent: Int {
      lock.lock()
      defer { lock.unlock() }
      return count
    }

    func release() {
      gate?.signal()
    }

    var fetch: SystemFetch {
      return { _, _ in
        self.lock.lock()
        self.count += 1
        self.lock.unlock()
        _ = self.gate?.wait(timeout: .now() + 10)
        return .map(vm(
          ("status", .int(200)), ("statusText", .string("OK")),
          ("headers", .map(vm(("content-type", .string("application/json"))))),
          ("body", .string("{}")),
          ("json", .nat({ () -> Value in .map(VMap()) } as NativeCall0))))
      }
    }
  }

  func liveOptions(_ wire: Wire, _ features: Value) -> VMap {
    return SdkRunner.atPath(vm(
      ("auth", .map(vm(("active", .bool(false))))), ("base", .string("http://127.0.0.1:1")),
      ("system", .map(vm(("fetch", .nat(wire.fetch))))), ("feature", features)))
  }

  func testFreedWithEveryFeature() throws {
    struct Held { weak var client: ProjectNameSDK?; weak var root: Context?; weak var utility: Utility? }
    var held = Held()
    var features: [() -> Bool] = []
    do {
      let on = VMap()
      for name in gp(SdkConfig.makeConfig(), "feature").asMap.map({ Array($0.entries.keys) }) ?? [] {
        on.entries[name] = .map(vm(("active", .bool(true))))
      }
      let client = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(vm(("feature", .map(on)))))
      _ = client.direct(vm(("path", .string("/thing"))))
      let failed = client.getUtility().makeContext(["opname": "load"], client.getRootCtx())
      XCTAssertThrowsError(try client.getUtility().makeError(failed, failed.makeError("thing_failed", "failed")))
      held.client = client
      held.root = client.getRootCtx()
      held.utility = client.getRootCtx().utility
      for feature in client.features {
        weak var kept = feature
        features.append { nil == kept }
      }
      XCTAssertFalse(features.isEmpty, "the client has no feature")
    }
    XCTAssertNil(held.client, "a client the caller let go outlived its scope")
    XCTAssertNil(held.root, "a freed client's root context outlived it")
    XCTAssertNil(held.utility, "a freed client's utility outlived it")
    XCTAssertTrue(features.allSatisfy { $0() }, "a freed client's feature outlived it")
  }

  func testContextPastClientSendsNothing() throws {
    let wire = Wire(held: false)
    let retry = ClientLifetimeTest.hasFeature("retry")
    let features: Value = retry ? .map(vm(("retry", .map(vm(
      ("active", .bool(true)), ("count", .int(1)), ("delay", .map(vm(("min", .int(0)), ("max", .int(0)))))))))) : .map(VMap())
    let fetchdef = vm(("method", .string("GET")), ("headers", .map(VMap())))

    weak var gone: ProjectNameSDK?
    var root: Context? = nil
    var utility: Utility? = nil
    do {
      let client = try ProjectNameSDK(liveOptions(wire, features))
      gone = client
      root = client.getRootCtx()
      utility = client.getUtility()
      _ = try utility!.fetcher(utility!.makeContext(["opname": "direct"], root), "http://127.0.0.1:1/thing", fetchdef)
      XCTAssertEqual(wire.sent, 1, "one request while the client lived")
    }
    XCTAssertNil(gone, "the client outlived its last handle")

    var err: Error? = nil
    do {
      _ = try utility!.fetcher(utility!.makeContext(["opname": "direct"], root), "http://127.0.0.1:1/thing", fetchdef)
    } catch {
      err = error
    }
    let failed = err as? ProjectNameError
    XCTAssertEqual(failed?.code, "client_freed", "expected client_freed, got \(String(describing: err))")
    XCTAssertTrue(failed?.message.contains("ProjectNameSDK") ?? false, "the error does not name the client")
    XCTAssertEqual(wire.sent, 1, "a context kept past its client sent a request")

    // The steps before the transport read the context's own options.
    let ctx = utility!.makeContext(["opname": "direct"], root)
    ctx.spec = Spec(VMap())
    _ = utility!.prepareHeaders(ctx)
    XCTAssertNoThrow(try utility!.prepareAuth(ctx))
    print("client: a context kept past its client sent nothing" + (retry ? ", through retry" : ""))
  }

  func testAbandonedAttemptKeepsItsClientUntilItEnds() throws {
    try XCTSkipUnless(ClientLifetimeTest.hasFeature("timeout"), "feature not present in this SDK: timeout")
    let wire = Wire(held: true)
    weak var gone: ProjectNameSDK?
    do {
      let client = try ProjectNameSDK(liveOptions(wire, .map(vm(("timeout", .map(vm(("active", .bool(true)), ("ms", .int(100)))))))))
      gone = client
      let res = client.direct(vm(("path", .string("/thing"))))
      XCTAssertEqual(gp(res, "ok"), .bool(false), "the held request did not time out")
    }
    XCTAssertEqual(wire.sent, 1, "the attempt did not reach the transport")
    XCTAssertNotNil(gone, "a client was freed while its abandoned attempt still ran")

    wire.release()
    let deadline = Date().addingTimeInterval(5)
    while nil != gone && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    XCTAssertNil(gone, "a client outlived its abandoned attempt")
  }
}
