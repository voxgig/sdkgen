// ProjectName SDK: the shared config after test-mode operations.
//
// Every client reads one config, so an operation that writes into it changes
// what each client after it reads. This file calls each operation at each
// endpoint, with every path and query parameter given, then compares.

import XCTest

@testable import ProjectNameSdk

final class SharedConfigTest: XCTestCase {
  func testTestModeOperationsLeaveTheSharedConfigAsBuilt() throws {
    let entities = getprop(.map(SdkConfig.makeConfig()), .string("entity"))
    if keysof(entities).isEmpty {
      throw XCTSkip("this SDK has no entity")
    }

    let sdk = try ProjectNameSDK.testSDK(nil, nil)
    var calls = 0
    for name in keysof(entities) {
      guard let make = CodecEntities.entities[name] else { continue }
      let ops = getprop(getprop(entities, .string(name)), .string("op"))
      for opname in keysof(ops) {
        for point in getprop(getprop(ops, .string(opname)), .string("points")).asList?.items ?? [] {
          let args = VMap()
          for kind in ["params", "query"] {
            for arg in getpath(point, jtp("args", kind)).asList?.items ?? [] {
              if let argname = getprop(arg, .string("name")).asString {
                args.entries[argname] = .string("p1")
              }
            }
          }
          let ent = make(sdk)
          switch opname {
          case "load": _ = try? ent.load(args, nil)
          case "list": _ = try? ent.list(args, nil)
          case "create": _ = try? ent.create(args, nil)
          case "update": _ = try? ent.update(args, nil)
          case "patch": _ = try? ent.patch(args, nil)
          case "remove": _ = try? ent.remove(args, nil)
          default: continue
          }
          calls += 1
        }
      }
    }

    XCTAssertTrue(0 < calls, "no operation was called")
    XCTAssertTrue(Value.map(SdkConfig.sharedConfig()) == Value.map(SdkConfig.makeConfig()),
      "a test-mode operation changed the config every client shares")
  }
}
