// ProjectName SDK exists test.

import XCTest

@testable import ProjectNameSdk

final class ExistsTest: XCTestCase {
  func testMode() throws {
    let testsdk = try ProjectNameSDK.testSDK(nil, nil)
    XCTAssertEqual(testsdk.mode, "test")
  }
}
