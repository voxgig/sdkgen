// Network-behaviour simulation over the offline mock transport. Drives the
// transport through Direct(), which needs no entity, so these run for every
// generated SDK. Swift twin of the go netsim_test.go.

import XCTest

@testable import ProjectNameSdk

final class NetsimTest: XCTestCase {
  private func directPing(_ net: VMap) throws -> VMap {
    let testopts = VMap()
    testopts.entries["net"] = .map(net)
    // A project may start retry for every client, whose next attempt would succeed.
    let client = try ProjectNameSDK.testSDK(testopts,
      SdkRunner.atPath(vm(("feature", .map(vm(("retry", .map(vm(("active", .bool(false)))))))))))
    let args = VMap()
    args.entries["path"] = .string("/ping")
    return client.direct(args)
  }

  func testOfflineSimulationFailsRequest() throws {
    let net = VMap()
    net.entries["offline"] = .bool(true)
    let res = try directPing(net)
    XCTAssertEqual(gp(.map(res), "ok"), .bool(false), "offline network must fail the call")
  }

  private func failing() -> VMap {
    vm(("fail", .map(vm(("times", .int(1)), ("status", .int(503))))))
  }

  func testASimulatedFailureSurfacesItsStatus() throws {
    let res = try directPing(failing())
    XCTAssertEqual(gp(.map(res), "ok"), .bool(false), "expected failed call")
    XCTAssertEqual(toInt(gp(.map(res), "status")), 503)
  }

  func testLatencySimulationDelaysRequest() throws {
    let delay = 60
    let net = VMap()
    net.entries["latency"] = .map(vm(("min", .int(Int64(delay))), ("max", .int(Int64(delay)))))
    let start = Date()
    _ = try directPing(net)
    let elapsedMs = Date().timeIntervalSince(start) * 1000
    XCTAssertGreaterThanOrEqual(elapsedMs, Double(delay - 25),
      "expected >= \(delay - 25)ms latency, got \(elapsedMs)ms")
  }

  func testPlainTestSdkWorksWithoutNet() throws {
    let client = try ProjectNameSDK.testSDK(nil, nil)
    XCTAssertEqual(client.mode, "test")
  }

  func testMockOffersNoText() throws {
    let args = VMap()
    args.entries["path"] = .string("/ping")
    let plain = try ProjectNameSDK.testSDK(nil, nil).direct(args)
    XCTAssertNil(plain.entries["text"], "a test-mode result has no text")

    let failed = try directPing(failing())
    XCTAssertNil(failed.entries["text"], "a test-mode result has no text")
  }
}
