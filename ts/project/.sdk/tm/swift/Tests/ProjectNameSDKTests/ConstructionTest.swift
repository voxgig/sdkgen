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
}
