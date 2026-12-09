// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused. Construction
// traps on that refusal, which XCTest cannot observe, so the refusal case
// calls the check construction makes.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class ConstructionTest: XCTestCase {
  // A base of its own, so the client takes the first scheme, not a server's.
  let base = "https://keyless.example.test"

  func testKeyless() throws {
    let config = SdkConfig.makeConfig()
    let options = gp(config, "options").asMap ?? VMap()
    let scheme = gp(config, "schemes").asList?.items.first?.asMap
    let list = scheme.flatMap { gp($0, "credential").asList } ?? gp(config, "credential").asList
    let credential = (list?.items ?? []).map { $0.asString ?? "\($0)" }
    let auth = scheme.flatMap { gp($0, "auth").asMap } ?? gp(options, "auth").asMap ?? VMap()
    if let scheme = scheme, "hmac" == gp(scheme, "kind").asString {
      throw XCTSkip("keyless: skipped, the first scheme signs, which the hmac feature does")
    }
    for name in ["apikey", "secret"] where !(gp(options, name).asString ?? "").isEmpty {
      throw XCTSkip("keyless: skipped, this SDK's config sets a credential")
    }

    var urls: [String] = []
    var sent: [[String: String]] = []
    let fetcher: FetcherFunc = { _, fullurl, fetchdef in
      var headers: [String: String] = [:]
      if let given = gp(fetchdef, "headers").asMap {
        for (name, value) in given.entries {
          headers[name.lowercased()] = value.asString ?? "\(value)"
        }
      }
      urls.append(fullurl)
      sent.append(headers)
      let res = VMap()
      res.entries["status"] = .int(200)
      res.entries["statusText"] = .string("OK")
      res.entries["headers"] = .map(VMap())
      res.entries["json"] = .nat({ () -> Value in .map(VMap()) } as NativeCall0)
      return .map(res)
    }
    let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))

    if !credential.isEmpty {
      var refusal: ProjectNameError? = nil
      do {
        try requireCredential(opts, config, gpath(config, "main", "name").asString ?? "SDK", false, nil, list)
      } catch {
        refusal = error as? ProjectNameError
      }
      let err = try XCTUnwrap(refusal, "a client without its credential was not refused")
      guard "auth_required" == err.code else { return XCTFail("\(err.code): \(err.message)") }
      for name in credential + ["options.entries[\"auth\"] = .null"] where !err.message.contains(name) {
        return XCTFail("the error should name \(name): \(err.message)")
      }
      guard sent.isEmpty else { return XCTFail("a refused client sent a request") }
      print("keyless: refused without " + credential.joined(separator: ", "))
      return
    }

    let res = ProjectNameSDK(opts).direct(vm(("path", .string("/keyless")), ("method", .string("GET"))))
    guard .bool(true) == res.entries["ok"] else {
      return XCTFail("the request failed: \(res.entries["err"] ?? .null)")
    }
    guard 1 == sent.count else { return XCTFail("one request, not \(sent.count)") }

    let headers = sent[0]
    let seen = "\(urls[0]) \(headers)"
    let name = gp(auth, "name").asString ?? ""
    let place = gp(auth, "in").asString ?? ""
    var absent = ["authorization", "cookie"]
    if ("" == place || "header" == place) && "" != name {
      absent.append(name.lowercased())
    }
    for header in absent where nil != headers[header] {
      return XCTFail("\(header) was sent: \(seen)")
    }
    let prefixed = try NSRegularExpression(pattern: "^(basic|bearer)\\b", options: [.caseInsensitive])
    for value in headers.values
    where nil != prefixed.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) {
      return XCTFail("a credential header was sent: \(seen)")
    }
    if "query" == place && "" != name {
      let items = URLComponents(string: urls[0])?.queryItems ?? []
      guard !items.contains(where: { name == $0.name }) else {
        return XCTFail("the credential parameter was sent: \(seen)")
      }
    }
    print("keyless: sent 1 request, no credential")
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  func testKeyless401() throws {
    let config = SdkConfig.makeConfig()
    let options = gp(config, "options").asMap ?? VMap()
    let scheme = gp(config, "schemes").asList?.items.first?.asMap
    func listed(_ key: String) -> [String] {
      let list = scheme.flatMap { gp($0, key).asList } ?? gp(config, key).asList
      return (list?.items ?? []).map { $0.asString ?? "\($0)" }
    }
    let credential = listed("credential")
    let needs = listed("needs")
    if let scheme = scheme, "hmac" == gp(scheme, "kind").asString {
      throw XCTSkip("keyless: skipped, the first scheme signs, which the hmac feature does")
    }
    for name in ["apikey", "secret"] where !(gp(options, name).asString ?? "").isEmpty {
      throw XCTSkip("keyless: skipped, this SDK's config sets a credential")
    }

    // What the transport was given last, by lower-cased name.
    var given: [String: String] = [:]
    let fetcher: FetcherFunc = { _, _, fetchdef in
      given = [:]
      for (name, value) in gp(fetchdef, "headers").asMap?.entries ?? [:] {
        given[name.lowercased()] = value.asString ?? "\(value)"
      }
      let res = VMap()
      res.entries["status"] = .int(401)
      res.entries["statusText"] = .string("Unauthorized")
      res.entries["headers"] = .map(vm(("content-type", .string("application/json"))))
      res.entries["json"] = .nat({ () -> Value in .map(VMap()) } as NativeCall0)
      return .map(res)
    }
    let point = vm(
      ("parts", .list(VList())), ("args", .map(vm(("params", .list(VList()))))),
      ("params", .list(VList())), ("alias", .map(VMap())), ("transform", .map(VMap())))

    func answer(_ extra: [(String, Value)]) throws -> String {
      let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))
      for (key, value) in extra { opts.entries[key] = value }
      let client = ProjectNameSDK(opts)
      let utility = client.getUtility()
      let ctx = utility.makeContext(["opname": "list", "point": point], client.getRootCtx())
      _ = try utility.makeSpec(ctx)
      _ = try utility.makeRequest(ctx)
      _ = try utility.makeResponse(ctx)
      let err = try XCTUnwrap(ctx.result?.err as? ProjectNameError, "a 401 gave no error")
      XCTAssertEqual("request_status", err.code, err.message)
      XCTAssertEqual(401, ctx.result?.status)
      return err.message
    }

    let bare = "request: 401: Unauthorized"
    let named = needs.joined(separator: " and ")
    let unset = { (names: [String]) -> String in
      ": the " + names.joined(separator: " and ") + (1 < names.count ? " options are" : " option is") + " not set"
    }
    if credential.isEmpty {
      XCTAssertEqual(try answer([]), needs.isEmpty ? bare : bare + unset(needs))
      print("keyless: 401 names " + (needs.isEmpty ? "no option" : named))
      if 1 < needs.count {
        let others = Array(needs.dropFirst())
        XCTAssertEqual(try answer(others.map { ($0, Value.string("k1")) }), bare + unset([needs[0]]))
        print("keyless: 401 with " + others.joined(separator: " and ") + " set names " + needs[0])
      }
    }
    if !needs.isEmpty {
      XCTAssertEqual(
        try answer([("auth", .null)]),
        bare + ": auth is switched off for this client")
      print("keyless: 401 with auth off says so")
    }
    let keyed = try answer((needs.isEmpty ? ["apikey"] : needs).map { ($0, Value.string("k1")) })
    XCTAssertEqual(keyed, bare)
    print("keyless: 401 with a credential reads " + keyed)
    if !credential.isEmpty {
      return
    }

    // The caller's own header under the scheme's name, its first letter upper
    // case: where it went out, the refusal names no option.
    let auth = scheme.flatMap { gp($0, "auth").asMap } ?? gp(options, "auth").asMap ?? VMap()
    // The config omits the name where it is the default.
    let lower = (gp(auth, "name").asString ?? (needs.isEmpty ? "" : "authorization")).lowercased()
    let place = gp(auth, "in").asString ?? ""
    if !(place.isEmpty || "header" == place) || lower.isEmpty {
      print("keyless: 401 with the caller's own header: none, the scheme places no header")
      return
    }
    let own = lower.prefix(1).uppercased() + lower.dropFirst()
    var sent = 0
    var read = 0
    var removed = 0
    for off in [false, true] {
      var extra: [(String, Value)] = [("headers", .map(vm((own, .string("OWN01")))))]
      if off {
        extra.append(("auth", .null))
      }
      let said = try answer(extra)
      if "OWN01" == given[lower] {
        sent += 1
        XCTAssertEqual(said, bare, own + " went out, yet the refusal reads: " + said)
        if bare == said { read += 1 }
      } else {
        removed += 1
        XCTAssertTrue(needs.isEmpty || said.hasPrefix(bare + ": "), said)
      }
    }
    print("keyless: 401 with the caller's own header: sent \(sent), bare \(read)"
      + (0 < removed ? ", removed \(removed)" : ""))
  }
}
