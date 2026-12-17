// A templated base URL takes each {name} from the `server` option. A missing
// or empty value refuses construction; test mode fills in test-<name>.

import XCTest

@testable import ProjectNameSdk

final class ServerVariableTest: XCTestCase {
  // A variable no API declares, so the API's own server defaults cannot fill it.
  let base = "https://api.example.test/bot{zzvar}"

  func testAMissingOrEmptyValueIsAnError() {
    for server in [VMap(), vm(("zzvar", .string("")))] {
      let opts = vm(("base", .string(base)), ("server", .map(server)), ("auth", .null))
      XCTAssertThrowsError(try ProjectNameSDK(SdkRunner.atPath(opts))) { error in
        let err = error as? ProjectNameError
        XCTAssertEqual(err?.code, "server_var_required")
        XCTAssertTrue(err?.message.contains("the server variable 'zzvar' is required") ?? false)
        XCTAssertTrue(err?.message.contains(self.base) ?? false)
      }
    }
  }

  func testAServerValueFillsTheBase() throws {
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string(base)), ("server", .map(vm(("zzvar", .string("T1"))))), ("auth", .null))))
    XCTAssertEqual(SdkRunner.atHome(client.optionsMap()).entries["base"],
      Value.string("https://api.example.test/botT1"))
  }

  func testTestModeFillsTheBase() throws {
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string(base)), ("test", .map(vm(("active", .bool(true))))))))
    XCTAssertEqual(SdkRunner.atHome(client.optionsMap()).entries["base"],
      Value.string("https://api.example.test/bottest-zzvar"))

    let mock = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(vm(("base", .string(base)))))
    XCTAssertEqual(SdkRunner.atHome(mock.optionsMap()).entries["base"],
      Value.string("https://api.example.test/bottest-zzvar"))
  }
}
