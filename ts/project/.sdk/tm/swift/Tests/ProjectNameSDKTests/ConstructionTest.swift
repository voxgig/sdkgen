// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class ConstructionTest: XCTestCase {
  // A base of its own, so the client takes the first scheme, not a server's.
  let base = "https://keyless.example.test"

  func testKeyless() throws {
    let config = SdkConfig.makeConfig()
    let options = SdkRunner.atHome(gp(config, "options").asMap)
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
        _ = try ProjectNameSDK(SdkRunner.atPath(opts))
      } catch {
        refusal = error as? ProjectNameError
      }
      let err = try XCTUnwrap(refusal, "a client without its credential was not refused")
      guard "auth_required" == err.code else { return XCTFail("\(err.code): \(err.message)") }
      for name in credential + [authOff()] where !err.message.contains(name) {
        return XCTFail("the error should name \(name): \(err.message)")
      }
      guard sent.isEmpty else { return XCTFail("a refused client sent a request") }
      print("keyless: refused without " + credential.joined(separator: ", "))
      return
    }

    let client = try ProjectNameSDK(SdkRunner.atPath(opts))
    let res = client.direct(vm(("path", .string("/keyless")), ("method", .string("GET"))))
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
    let options = SdkRunner.atHome(gp(config, "options").asMap)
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
      for (key, value) in extra { try setpath(.map(opts), .string(key), value) }
      let client = try ProjectNameSDK(SdkRunner.atPath(opts))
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
        XCTAssertEqual(try answer(others.map { (SdkRunner.homeOf($0), Value.string("k1")) }),
                       bare + unset([needs[0]]))
        print("keyless: 401 with " + others.joined(separator: " and ") + " set names " + needs[0])
      }
    }
    if !needs.isEmpty {
      XCTAssertEqual(
        try answer([("auth", .null)]),
        bare + ": auth is switched off for this client")
      print("keyless: 401 with auth off says so")
    }
    let keyed = try answer((needs.isEmpty ? ["apikey"] : needs)
      .map { (SdkRunner.homeOf($0), Value.string("k1")) })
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

  // Each option the model moved, retired or requires: set where it was, set at
  // all, or left unset, construction is refused, naming where it is set now.
  func testRefusesAnOptionWhereItWas() throws {
    let off = { SdkRunner.atPath(vm(("auth", .null))) }
    var moved = 0
    var retired = 0
    var required = 0
    for entry in OPTION_ENTRIES {
      for was in entry.was {
        let given = off()
        try setpath(.map(given), .string(was), .string("x"))
        guard let err = refusal(given) as? ProjectNameError else {
          XCTFail("the \(was) option was taken where it was")
          continue
        }
        XCTAssertEqual("option_moved", err.code, err.message)
        // A path beneath another moved option is refused at the outer one.
        let outer = OPTION_ENTRIES.flatMap { other in other.was.map { (at: $0, now: other.path) } }
          .first { err.message.contains("the \($0.at) option has moved: set \($0.now) instead") }
        XCTAssertTrue(nil != outer && (was == outer!.at || was.hasPrefix(outer!.at + ".")),
                      was + ": " + err.message)
        moved += 1
      }
      if let reason = entry.retired {
        let given = off()
        try setpath(.map(given), .string(entry.path), .string("x"))
        refused(given, "option_retired",
                "the " + entry.path + " option is retired" + (reason.isEmpty ? "" : ": " + reason))
        retired += 1
      }
    }
    if let first = OPTION_ENTRIES.first(where: { $0.required }) {
      refused(off(), "option_required", "the " + first.path + " option is required")
      let test = SdkRunner.atPath(vm(("auth", .null), ("test", .map(vm(("active", .bool(true)))))))
      XCTAssertNil(refusal(test), "a required option unset refuses no test client")
      required = OPTION_ENTRIES.filter { $0.required }.count
    }
    print("options: refused \(moved) moved, \(retired) retired, \(required) required")
  }

  // An option of the wrong type is the SDK's own error, its message the struct
  // port's: as it is, or cleaned of the credential it quotes.
  func testRefusesAnInvalidOption() {
    let plain = "INVALID-p4q5r6"
    let secret = "INVALID-k1j2h3"
    let cases: [(String, String?)] = [(plain, nil), (secret, secret)]
    for (given, apikey) in cases {
      let opts = vm(("base", .string(base)), ("headers", .string(given)))
      if let key = apikey {
        opts.entries["apikey"] = .string(key)
      }
      XCTAssertThrowsError(try ProjectNameSDK(SdkRunner.atPath(opts))) { error in
        guard let err = error as? ProjectNameError else {
          return XCTFail("not the SDK's own error: \(error)")
        }
        XCTAssertEqual("options_invalid", err.code, err.message)
        XCTAssertTrue(err.message.contains(SdkRunner.pathOf("headers")), err.message)
        XCTAssertEqual(nil == apikey, err.message.contains(given), err.message)
      }
    }
  }

  // The client reads its options once, from a map of its own that it keeps
  // private and optionsMap() copies, so a caller can write only into the root
  // context's: a write there at any depth, a replaced entry, or a new map
  // assigned changes no request.
  func testAWriteIntoTheOptionsChangesNoRequest() throws {
    let base = self.base
    var sent: [String] = []
    let fetcher: FetcherFunc = { _, fullurl, fetchdef in
      let probes = (gp(fetchdef, "headers").asMap?.entries.keys.map { $0.lowercased() } ?? [])
        .filter { $0.hasPrefix("x-probe-") }.sorted()
      sent.append(([fullurl.hasPrefix(base) ? "base" : fullurl] + probes).joined(separator: " "))
      return answered()
    }
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string(base)), ("auth", .null),
      ("headers", .map(vm(("x-probe-a", .string("1"))))),
      ("utility", .map(vm(("fetcher", .nat(fetcher))))))))
    func call() {
      let res = client.direct(vm(("path", .string("/probe")), ("method", .string("GET"))))
      XCTAssertEqual(res.entries["ok"], Value.bool(true), "the probe request failed: \(res.entries["err"] ?? .null)")
    }

    let root = client.getRootCtx()
    let headers = SdkRunner.pathOf("headers")
    call()
    try setpath(.map(root.options ?? VMap()), .string(headers + ".x-probe-b"), .string("2"))
    call()
    try setpath(.map(root.options ?? VMap()), .string(headers), .map(vm(("x-probe-c", .string("3")))))
    try setpath(.map(root.options ?? VMap()), .string(SdkRunner.pathOf("base")),
                .string("https://written.example.test"))
    call()
    root.options = SdkRunner.atPath(vm(
      ("base", .string("https://written.example.test")), ("headers", .map(vm(("x-probe-d", .string("4")))))))
    call()

    XCTAssertEqual(Array(repeating: "base x-probe-a", count: 4), sent, "a write reached a request")
    let held = SdkRunner.atHome(client.optionsMap())
    let kept = (gp(held, "headers").asMap?.entries.keys.map { $0 } ?? []).filter { $0.hasPrefix("x-probe-") }
    XCTAssertEqual(["x-probe-a"], kept, "the options hold the caller's headers")
    XCTAssertEqual(Value.string(base), gp(held, "base"), "the options hold the caller's base")
    print("construction: 3 writes into the options, no request changed")
  }

  // A call's control headers replace the client's of the same name, whatever
  // its case, for that call alone; a null removes one, a value under a
  // credential name is masked from then on, and one under the scheme's header
  // name is sent in place of the client's credential.
  func testHeadersInACallsControlReachThatCallAlone() throws {
    var sent: [String] = []
    let fetcher: FetcherFunc = { _, _, fetchdef in
      var probes: [String] = []
      for (name, value) in gp(fetchdef, "headers").asMap?.entries ?? [:]
      where name.lowercased().hasPrefix("x-probe-") {
        probes.append(name.lowercased() + "=" + (value.asString ?? "\(value)"))
      }
      sent.append(probes.sorted().joined(separator: " "))
      return answered()
    }
    var client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string(base)), ("auth", .null),
      ("headers", .map(vm(("x-probe-a", .string("1")), ("x-probe-b", .string("2"))))),
      ("utility", .map(vm(("fetcher", .nat(fetcher))))))))
    func call(_ headers: VMap?) {
      let args = vm(("path", .string("/probe")), ("method", .string("GET")))
      if let headers = headers {
        args.entries["ctrl"] = .map(vm(("headers", .map(headers))))
      }
      let res = client.direct(args)
      XCTAssertEqual(res.entries["ok"], Value.bool(true), "the probe request failed: \(res.entries["err"] ?? .null)")
    }

    let token = "call-token-k3v8"
    call(vm(("X-Probe-A", .string("9")), ("x-probe-b", .null), ("x-probe-c", .string("3"))))
    call(nil)
    call(vm(("Authorization", .string("Bearer " + token))))
    XCTAssertEqual(["x-probe-a=9 x-probe-c=3", "x-probe-a=1 x-probe-b=2", "x-probe-a=1 x-probe-b=2"], sent,
                   "one request a call, each with its own headers")
    let seen = client.getUtility().clean(client.getRootCtx(), .string("sent Bearer " + token)).asString ?? ""
    XCTAssertFalse(seen.contains(token), "a call's credential header is masked: " + seen)

    // Where the scheme places its credential in a header, a call's own goes in its place.
    let config = SdkConfig.makeConfig()
    let scheme = gp(config, "schemes").asList?.items.first?.asMap
    let auth = scheme.flatMap { gp($0, "auth").asMap }
      ?? gp(SdkRunner.atHome(gp(config, "options").asMap), "auth").asMap
    let place = gp(auth, "in").asString ?? ""
    guard nil != auth, "hmac" != gp(scheme, "kind").asString, place.isEmpty || "header" == place,
      true == OPTION["apikey"]?.active else {
      print("construction: no scheme sends a credential header, so a call's own goes unpinned")
      return
    }
    let keyed = SdkRunner.atPath(vm(
      ("base", .string(base)), ("apikey", .string("client-key-q7")),
      ("auth", .map(vm(("name", .string("x-probe-key"))))),
      ("feature", .map(vm(("secrets", .map(vm(("active", .bool(false)))))))),
      ("utility", .map(vm(("fetcher", .nat(fetcher)))))))
    let credential = scheme.flatMap { gp($0, "credential").asList } ?? gp(config, "credential").asList
    for path in (credential?.items ?? []).compactMap({ $0.asString }) {
      try setpath(.map(keyed), .string(path), .string("client-key-q7"))
    }
    sent.removeAll()
    client = try ProjectNameSDK(keyed)
    call(vm(("X-Probe-Key", .string("call-key-w2"))))
    XCTAssertEqual(["x-probe-key=call-key-w2"], sent, "a call's credential header goes in place of the client's")
    print("construction: a call's headers reach that call alone, its credential header in place of the client's")
  }

  // What construction throws for these options, if anything.
  private func refusal(_ given: VMap) -> Error? {
    do {
      _ = try ProjectNameSDK(given)
    } catch {
      return error
    }
    return nil
  }

  private func refused(_ given: VMap, _ code: String, _ said: String) {
    guard let err = refusal(given) as? ProjectNameError else {
      return XCTFail("expected a " + code + " error")
    }
    XCTAssertEqual(code, err.code, err.message)
    XCTAssertTrue(err.message.contains(said), said + ": " + err.message)
  }

  // How make-options spells switching auth off, as a caller passes it.
  private func authOff() -> String {
    let keys = SdkRunner.pathOf("auth").split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    let inner = keys.dropFirst().reversed().reduce(".null") { inner, key in
      ".map([(\"" + key + "\", " + inner + ")])"
    }
    return "options.entries[\"" + keys[0] + "\"] = " + inner
  }
}

private func answered() -> Value {
  .map(vm(("status", .int(200)), ("statusText", .string("OK")),
    ("headers", .map(vm(("content-type", .string("application/json"))))),
    ("json", .nat({ () -> Value in .map(VMap()) } as NativeCall0))))
}
