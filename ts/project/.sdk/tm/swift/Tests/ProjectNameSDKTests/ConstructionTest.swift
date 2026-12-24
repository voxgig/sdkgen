// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused. And the
// options construction refuses: one the model moved or retired, one in a form
// it no longer takes, and one of the wrong type.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class ConstructionTest: XCTestCase {
  // A base of its own, so the client takes the first scheme, not a server's.
  let base = "https://keyless.example.test"

  // Auth switched off, as a caller sets it.
  private var off: Value { .map(vm(("active", .bool(false)))) }

  // Whether the config itself sets a credential the first scheme reads.
  private func setsCredential(_ options: VMap) -> Bool {
    SdkRunner.credential(.string("")).entries.keys.contains {
      !(optionWalk(.map(options), $0).asString ?? "").isEmpty
    }
  }

  // Options holding a value at each of these paths.
  private func holding(_ paths: [String], _ value: Value) -> VMap {
    let opts = VMap()
    for path in paths {
      SdkRunner.place(opts, path, value)
    }
    return opts
  }

  // Options holding one value, at a dotted path.
  private func placed(_ path: String, _ value: Value) -> VMap {
    holding([path], value)
  }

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
    if setsCredential(options) {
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
      for name in credential + ["set " + SdkRunner.pathOf("auth.active") + " to false"]
      where !err.message.contains(name) {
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
    if setsCredential(options) {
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

    func answer(_ extra: VMap) throws -> String {
      let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))
      for (key, value) in extra.entries {
        opts.entries[key] = value
      }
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
      XCTAssertEqual(try answer(VMap()), needs.isEmpty ? bare : bare + unset(needs))
      print("keyless: 401 names " + (needs.isEmpty ? "no option" : named))
      if 1 < needs.count {
        let others = Array(needs.dropFirst())
        XCTAssertEqual(try answer(holding(others, .string("k1"))), bare + unset([needs[0]]))
        print("keyless: 401 with " + others.joined(separator: " and ") + " set names " + needs[0])
      }
    }
    if !needs.isEmpty {
      XCTAssertEqual(
        try answer(vm(("auth", off))),
        bare + ": auth is switched off for this client")
      print("keyless: 401 with auth off says so")
    }
    let withKey = try answer(needs.isEmpty ? SdkRunner.credential(.string("k1")) : holding(needs, .string("k1")))
    XCTAssertEqual(withKey, bare)
    print("keyless: 401 with a credential reads " + withKey)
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
    for quiet in [false, true] {
      let extra = vm(("headers", .map(vm((own, .string("OWN01"))))))
      if quiet {
        extra.entries["auth"] = off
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

  // Where the model moves or retires an option, a caller setting it at its
  // earlier path is refused, naming where to set it now: every option that
  // path moved to. One the model requires is refused unset.
  func testRefusesAMovedOrRetiredOption() throws {
    let name = sdkName()
    var paths: [String] = []
    for was in OPTION_ENTRIES.filter({ $0.active }).flatMap({ $0.was }) where !paths.contains(was) {
      paths.append(was)
    }
    let retired = OPTION_ENTRIES.filter { nil != $0.retired }
    for was in paths {
      refused(placed(was, .string("x")), "option_moved",
              name + ": the " + was + " option has moved: set " + movedTo(was) + " instead")
    }
    for entry in retired {
      refused(placed(entry.path, .string("x")), "option_retired",
              name + ": the " + entry.path + " option is retired: " + (entry.retired ?? ""))
    }
    var required = 0
    if let first = OPTION_ENTRIES.first(where: { $0.required }) {
      let err = try XCTUnwrap(refusal(SdkRunner.atPath(vm(("auth", off)))) as? ProjectNameError,
                              "a required option unset was not refused")
      XCTAssertEqual("option_required", err.code, err.message)
      XCTAssertTrue(err.message.contains("the " + first.path + " option is required"), err.message)
      let test = SdkRunner.atPath(vm(("auth", off), ("test", .map(vm(("active", .bool(true)))))))
      XCTAssertNil(refusal(test), "a required option unset refuses no test client")
      required = OPTION_ENTRIES.filter { $0.required }.count
    }
    print("construction: refused \(paths.count) moved and \(retired.count) retired option(s)"
      + (0 < required ? ", and \(required) required" : ""))
  }

  // An option set in a form it no longer takes is refused, naming the form now:
  // null for a map, a string for a list, an integer or a map, a number for a map.
  func testRefusesAnOptionInAnEarlierForm() {
    let name = sdkName()
    var seen: [String] = []
    for entry in OPTION_ENTRIES {
      guard let earlier = entry.earlier, !seen.contains(earlier.at + " " + earlier.from) else { continue }
      seen.append(earlier.at + " " + earlier.from)
      refused(placed(earlier.at, former(earlier.from)), earlier.code,
              name + ": the " + earlier.at + " option " + earlier.text)
    }
    let auth = SdkRunner.pathOf("auth")
    refused(placed(auth, .null), "option_retyped",
            name + ": the " + auth + " option is a map now: pass { active: false } in place of null")
    print("construction: refused \(seen.count) option(s) in an earlier form")
  }

  // Given several keys it refuses, a client names the deepest, and of keys as
  // deep, the first in its option table.
  func testRefusesTheDeepestKeyItIsGiven() throws {
    let all = refusals()
    guard let first = all.first else {
      throw XCTSkip("this SDK refuses no option")
    }
    func apart(_ other: Refusal) -> Bool {
      other.at != first.at && !other.at.hasPrefix(first.at + ".") && !first.at.hasPrefix(other.at + ".")
    }
    let deeper = all.first { apart($0) && depth($0.at) > depth(first.at) }
    let level = all.first { apart($0) && depth($0.at) == depth(first.at) }
    let name = sdkName()
    let pairs: [(Refusal?, Refusal?)] = [(deeper, deeper), (first, level)]
    for (expected, other) in pairs {
      guard let expected = expected, let other = other else { continue }
      // The later key first, so the order a caller writes them in decides nothing.
      let opts = VMap()
      SdkRunner.place(opts, other.at, other.value)
      SdkRunner.place(opts, first.at, first.value)
      refused(opts, expected.code, name + ": the " + expected.at + " option " + expected.text)
    }
  }

  private struct Refusal {
    let at: String
    let value: Value
    let code: String
    let text: String
  }

  // Each key the option table refuses alone, in the order a client looks for them.
  private func refusals() -> [Refusal] {
    OPTION_ENTRIES.flatMap { entry -> [Refusal] in
      var out: [Refusal] = []
      if let earlier = entry.earlier {
        out.append(Refusal(at: earlier.at, value: former(earlier.from), code: earlier.code, text: earlier.text))
      }
      for was in entry.was where entry.active {
        out.append(Refusal(at: was, value: .string("x"), code: "option_moved",
                           text: "has moved: set " + movedTo(was) + " instead"))
      }
      if let retired = entry.retired {
        out.append(Refusal(at: entry.path, value: .string("x"), code: "option_retired",
                           text: "is retired: " + retired))
      }
      if let unused = entry.unused {
        for at in [entry.path] + entry.was where unmoved(at) {
          out.append(Refusal(at: at, value: .string("x"), code: "option_unused", text: "is not used: " + unused))
        }
      }
      return out
    }
  }

  private func unmoved(_ at: String) -> Bool {
    !OPTION_ENTRIES.contains { $0.active && $0.was.contains(at) }
  }

  // A credential option no scheme of the SDK reads is refused, naming why: at
  // its own path, and at a former path no active option lists, with the reason
  // of the first option by id that lists it.
  func testRefusesAnOptionNoSchemeReads() throws {
    var cases: [(at: String, why: String)] = []
    for entry in OPTION_ENTRIES {
      guard let unused = entry.unused else { continue }
      for at in [entry.path] + entry.was where unmoved(at) && !cases.contains(where: { $0.at == at }) {
        cases.append((at, unused))
      }
    }
    if cases.isEmpty { throw XCTSkip("a scheme of this SDK reads each credential option") }
    let name = sdkName()
    for (at, why) in cases {
      refused(placed(at, .string("x")), "option_unused", name + ": the " + at + " option is not used: " + why)
    }
    print("construction: refused \(cases.count) option(s) no scheme reads")
  }

  // Where an option set at a former path is set now: each option that names it.
  private func movedTo(_ was: String) -> String {
    OPTION_ENTRIES.filter { $0.active && $0.was.contains(was) }.map { $0.path }.sorted()
      .joined(separator: " or ")
  }

  private func depth(_ path: String) -> Int {
    path.split(separator: ".", omittingEmptySubsequences: false).count
  }

  // A value of the kind an earlier form took.
  private func former(_ from: String) -> Value {
    switch from {
    case "null": return .null
    case "string": return .string("x")
    case "number": return .int(20)
    case "map": return .map(vm(("former", .string("x"))))
    case "list": return .list(VList([.string("x")]))
    case "boolean": return .bool(true)
    default: return .noval
    }
  }

  // The test option alone puts the client in test mode, its feature on.
  func testTheTestOptionSwitchesTheTestFeatureOn() throws {
    guard nil != gp(SdkConfig.makeConfig(), "feature").asMap?.entries["test"] else {
      throw XCTSkip("this SDK does not generate the test feature")
    }
    let client = try ProjectNameSDK(placed(SdkRunner.pathOf("test.active"), .bool(true)))
    let root = client.getRootCtx()
    XCTAssertEqual(Value.bool(true), option(root, DERIVED.testmode))
    XCTAssertEqual(Value.bool(true), featureOption(root, "test", "active"))
    XCTAssertEqual(Value.bool(true), optionWalk(.map(client.options()), featurePath("test", "active")))
  }

  // A list replaces the default whole, where a merge by index would keep the
  // default's tail: the client's own, the project config's and a feature's.
  func testAListReplacesItsDefault() throws {
    guard let entry = OPTION["allow.method"], nil != entry.dflt.asList else {
      throw XCTSkip("this SDK has no allow.method list")
    }
    let path = entry.path
    let quiet = { (opts: VMap) -> VMap in
      let out = VMap(opts.entries)
      out.entries["base"] = .string(self.base)
      out.entries["auth"] = self.off
      return SdkRunner.atPath(out)
    }
    let made = { (opts: VMap, at: String) throws -> Value in
      optionWalk(.map(try ProjectNameSDK(quiet(opts)).options()), at)
    }
    let delete = Value.list(VList([.string("DELETE")]))
    XCTAssertEqual(delete, try made(placed(path, delete), path))
    XCTAssertEqual(entry.dflt, try made(VMap(), path))

    let client = try ProjectNameSDK(quiet(VMap()))
    let utility = client.getUtility()
    let config = VMap(SdkConfig.sharedConfig().entries)
    let cfgopts = clone(config.entries["options"] ?? .map(VMap())).asMap ?? VMap()
    let three = Value.list(VList([.string("GET"), .string("POST"), .string("PUT")]))
    SdkRunner.place(cfgopts, path, three)
    config.entries["options"] = .map(cfgopts)
    let configured = { (opts: VMap) throws -> Value in
      let ctx = utility.makeContext(["client": client, "utility": utility, "options": quiet(opts),
        "config": config], client.getRootCtx())
      return optionWalk(.map(try utility.makeOptions(ctx)), path)
    }
    XCTAssertEqual(delete, try configured(placed(path, delete)))
    XCTAssertEqual(three, try configured(VMap()))

    if nil != gp(config, "feature").asMap?.entries["retry"] {
      let statuses = featurePath("retry", "statuses")
      let opts = placed(featurePath("retry", "active"), .bool(true))
      let one = Value.list(VList([.int(503)]))
      SdkRunner.place(opts, statuses, one)
      XCTAssertEqual(one, try made(opts, statuses))
    }
  }

  // Each map an option with a default sits in: an empty one is filled, and a
  // value of another kind is refused, never replaced by the defaults. So is one
  // in place of the feature map that test mode switches the mock on in.
  func testRefusesAValueGivenWhereAnOptionTakesAMap() throws {
    let typed = OPTION_ENTRIES.filter { $0.active && !$0.dflt.isNoval }
    var maps: [String] = []
    for entry in typed {
      let keys = entry.path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      for n in 1..<keys.count {
        let prefix = keys[0..<n].joined(separator: ".")
        if !maps.contains(prefix) {
          maps.append(prefix)
        }
      }
    }
    maps.sort()
    XCTAssertFalse(maps.isEmpty, "this SDK's table has no option with a default inside a map")

    for path in maps {
      let given = placed(SdkRunner.pathOf("base"), .string(base))
      SdkRunner.place(given, path, .map(VMap()))
      SdkRunner.place(given, SdkRunner.pathOf("auth.active"), .bool(false))
      let made = try ProjectNameSDK(given).options()
      for entry in typed where entry.path.hasPrefix(path + ".") {
        XCTAssertEqual(entry.dflt, optionWalk(.map(made), entry.path), entry.path)
      }
    }

    var cases: [(String, VMap)] = []
    for path in maps {
      for value in [Value.int(123), Value.string("x")] {
        cases.append((path, placed(path, value)))
      }
    }
    for path in [SdkRunner.pathOf("feature"), SdkRunner.pathOf("feature.test")] {
      let given = placed(path, .int(5))
      SdkRunner.place(given, SdkRunner.pathOf("test.active"), .bool(true))
      cases.append((path, given))
    }
    for (path, given) in cases {
      guard let err = refusal(given) as? ProjectNameError else {
        XCTFail(path + ": a client was made")
        continue
      }
      XCTAssertEqual("options_invalid", err.code, path + ": " + err.message)
    }
    print("construction: refused \(cases.count) value(s) given where a map is expected")
  }

  // The credential a caller sets at the options a scheme binds goes out as the
  // scheme places it, for each scheme that places one where the primary does;
  // with auth switched off, none goes out.
  func testTheCredentialGoesWhereTheSchemeBindsIt() throws {
    let schemes = (gp(SdkConfig.makeConfig(), "schemes").asList?.items ?? []).compactMap { $0.asMap }
    guard let first = schemes.first else {
      throw XCTSkip("this SDK declares no scheme")
    }
    let placement = { (scheme: VMap) -> String in gpath(scheme, "auth", "in").asString ?? "header" }
    let primary = placement(first)
    var urls: [String] = []
    var sent: [[String: String]] = []
    let fetcher: FetcherFunc = { _, fullurl, fetchdef in
      var headers: [String: String] = [:]
      for (name, value) in gp(fetchdef, "headers").asMap?.entries ?? [:] {
        headers[name.lowercased()] = value.asString ?? "\(value)"
      }
      urls.append(fullurl)
      sent.append(headers)
      return answered()
    }
    var kinds: [String] = []
    for (i, scheme) in schemes.enumerated() {
      let kind = gp(scheme, "kind").asString ?? ""
      if "hmac" == kind || primary != placement(scheme) {
        continue
      }
      let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))
      for (at, id) in SdkRunner.slotIds(.map(scheme)).enumerated() {
        SdkRunner.place(opts, SdkRunner.pathOf(id), .string(0 == at ? "k1" : "p1"))
      }
      if 0 < i {
        SdkRunner.place(opts, SdkRunner.pathOf("auth.scheme"), gp(scheme, "name"))
      }
      let auth = gp(scheme, "auth").asMap ?? VMap()
      let name = gp(auth, "name").asString ?? ""
      let header = (name.isEmpty ? "authorization" : name).lowercased()
      let prefix = gp(auth, "prefix").asString ?? ""
      let value = "basic" == kind ? Data("k1:p1".utf8).base64EncodedString() : "k1"
      for on in [true, false] {
        let given = VMap(opts.entries)
        if !on {
          SdkRunner.place(given, SdkRunner.pathOf("auth.active"), .bool(false))
        }
        let res = try ProjectNameSDK(SdkRunner.atPath(given))
          .direct(vm(("path", .string("/bound")), ("method", .string("GET"))))
        XCTAssertEqual(Value.bool(true), res.entries["ok"], "the request failed: \(res.entries["err"] ?? .null)")
        let headers = sent.last ?? [:]
        let url = urls.last ?? ""
        let seen = "\(url) \(headers)"
        let got: String?
        switch primary {
        case "query":
          got = URLComponents(string: url)?.queryItems?.first(where: { name == $0.name })?.value
        case "cookie":
          got = (headers["cookie"] ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.hasPrefix(name + "=") })
            .map { String($0.dropFirst(name.count + 1)) }
        default:
          got = headers[header]
        }
        if on {
          XCTAssertEqual("header" == primary && !prefix.isEmpty ? prefix + " " + value : value, got, seen)
        } else {
          XCTAssertNil(got, "auth is off, yet the credential went out: " + seen)
        }
      }
      kinds.append(kind)
    }
    if kinds.isEmpty {
      throw XCTSkip("no scheme of this SDK places a credential where its primary does")
    }
    print("construction: a credential bound by " + kinds.joined(separator: ", ")
      + " goes where its scheme places it, and none with auth off")
  }

  // An option of the wrong type is the SDK's own error, its message the struct
  // port's: as it is, or cleaned of the credential it quotes.
  func testRefusesAnInvalidOption() {
    let plain = "INVALID-p4q5r6"
    let secret = "INVALID-k1j2h3"
    for (given, keyed) in [(plain, false), (secret, true)] {
      let opts = vm(("base", .string(base)), ("headers", .string(given)))
      let credential = keyed ? SdkRunner.credential(.string(secret)) : VMap()
      for (key, value) in credential.entries {
        SdkRunner.place(opts, key, value)
      }
      XCTAssertThrowsError(try ProjectNameSDK(SdkRunner.atPath(opts))) { error in
        guard let err = error as? ProjectNameError else {
          return XCTFail("not the SDK's own error: \(error)")
        }
        XCTAssertEqual("options_invalid", err.code, err.message)
        XCTAssertTrue(err.message.contains(SdkRunner.pathOf("headers")), err.message)
        XCTAssertEqual(credential.entries.isEmpty, err.message.contains(given), err.message)
      }
    }
  }

  // The client reads its options once, from a map of its own that it keeps
  // private and options() copies, so a caller can write only into the root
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
      ("base", .string(base)), ("auth", off),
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
    let held = SdkRunner.atHome(client.options())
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
      ("base", .string(base)), ("auth", off),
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
    let slots = SdkRunner.slotIds(scheme.map { .map($0) })
    guard nil != auth, "hmac" != gp(scheme, "kind").asString, place.isEmpty || "header" == place,
      true == slots.first.flatMap({ OPTION[$0] })?.active else {
      print("construction: no scheme sends a credential header, so a call's own goes unpinned")
      return
    }
    let keyed = SdkRunner.atPath(vm(
      ("base", .string(base)),
      ("auth", .map(vm(("name", .string("x-probe-key"))))),
      ("feature", .map(vm(("secrets", .map(vm(("active", .bool(false)))))))),
      ("utility", .map(vm(("fetcher", .nat(fetcher)))))))
    let credential = scheme.flatMap { gp($0, "credential").asList } ?? gp(config, "credential").asList
    for path in slots.map({ SdkRunner.pathOf($0) }) + (credential?.items ?? []).compactMap({ $0.asString }) {
      SdkRunner.place(keyed, path, .string("client-key-q7"))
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

  // Construction refuses these options with that code and exactly that message.
  private func refused(_ given: VMap, _ code: String, _ said: String,
                       file: StaticString = #filePath, line: UInt = #line) {
    guard let err = refusal(given) as? ProjectNameError else {
      return XCTFail("expected " + code + ": " + said, file: file, line: line)
    }
    XCTAssertEqual(code, err.code, err.message, file: file, line: line)
    XCTAssertEqual(said, err.message, file: file, line: line)
  }

  // The SDK's name, as its errors begin.
  private func sdkName() -> String {
    let name = gpath(SdkConfig.makeConfig(), "main", "name").asString ?? ""
    return name.isEmpty ? "SDK" : name
  }
}

private func answered() -> Value {
  .map(vm(("status", .int(200)), ("statusText", .string("OK")),
    ("headers", .map(vm(("content-type", .string("application/json"))))),
    ("json", .nat({ () -> Value in .map(VMap()) } as NativeCall0))))
}
