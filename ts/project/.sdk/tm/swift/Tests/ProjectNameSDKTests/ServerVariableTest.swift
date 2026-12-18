// A templated base URL takes each {name} from the server.variable option. A
// missing or empty value refuses construction; test mode fills in test-<name>.

import XCTest

@testable import ProjectNameSdk

final class ServerVariableTest: XCTestCase {
  // A variable no API declares, so the API's own server defaults cannot fill it.
  let base = "https://api.example.test/bot{zzvar}"

  private func build(_ extra: VMap) throws -> ProjectNameSDK {
    let opts = vm(("base", .string(base)), ("auth", .map(vm(("active", .bool(false))))))
    for (key, val) in extra.entries { opts.entries[key] = val }
    return try ProjectNameSDK(SdkRunner.atPath(opts))
  }

  private func variable(_ value: VMap) -> VMap {
    vm(("server", .map(vm(("variable", .map(value))))))
  }

  func testAMissingOrEmptyValueIsAnError() {
    let passed = SdkRunner.pathOf("server.variable").split(separator: ".").reversed()
      .reduce("{ zzvar: '...' }") { inner, key in "{ \(key): \(inner) }" }
    for given in [VMap(), vm(("zzvar", .string("")))] {
      XCTAssertThrowsError(try build(variable(given))) { error in
        let err = error as? ProjectNameError
        XCTAssertEqual(err?.code, "server_var_required")
        let message = err?.message ?? ""
        XCTAssertTrue(message.contains("the server variable 'zzvar' is required"), message)
        XCTAssertTrue(message.contains(self.base), message)
        XCTAssertTrue(message.contains("pass \(passed) in the SDK options"), message)
      }
    }
  }

  // The refusal quotes the base URL, which can carry a credential.
  func testACredentialInTheBaseIsCleanedFromTheRefusal() {
    let secret = "ZZSECRET9"
    let extra = vm(("base", .string("https://zzuser:\(secret)@api.example.test/bot{zzvar}")),
      ("clean", .map(vm(("values", .list([.string(secret)]))))))
    XCTAssertThrowsError(try build(extra)) { error in
      let err = error as? ProjectNameError
      XCTAssertEqual(err?.code, "server_var_required")
      let message = err?.message ?? ""
      XCTAssertTrue(message.contains("the server variable 'zzvar' is required"), message)
      XCTAssertFalse(message.contains(secret), message)
    }
  }

  func testAServerValueFillsTheBase() throws {
    let client = try build(variable(vm(("zzvar", .string("T1")))))
    XCTAssertEqual(SdkRunner.atHome(client.optionsMap()).entries["base"],
      Value.string("https://api.example.test/botT1"))
  }

  func testTestModeFillsTheBase() throws {
    let client = try build(vm(("test", .map(vm(("active", .bool(true)))))))
    XCTAssertEqual(SdkRunner.atHome(client.optionsMap()).entries["base"],
      Value.string("https://api.example.test/bottest-zzvar"))

    let mock = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(vm(("base", .string(base)))))
    XCTAssertEqual(SdkRunner.atHome(mock.optionsMap()).entries["base"],
      Value.string("https://api.example.test/bottest-zzvar"))
  }
}
