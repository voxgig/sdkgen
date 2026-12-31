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

  // The active feature that resolves the credential, in these options.
  private func resolver(_ options: VMap) -> String? {
    ["secrets", "station"].first { .bool(true) == optionWalk(.map(options), featurePath($0, "active")) }
  }

  // A config that starts such a feature leaves the keyless tests nothing to prove.
  private func skipResolved() throws {
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(("base", .string(base)), ("auth", off))))
    if let name = resolver(client.options()) {
      throw XCTSkip("keyless: skipped, the \(name) feature resolves the credential")
    }
  }

  func testAnActiveStationResolvesTheCredential() {
    func station(_ active: Bool) -> VMap {
      SdkRunner.atPath(vm(("feature", .map(vm(("station", .map(vm(("active", .bool(active))))))))))
    }
    XCTAssertEqual("station", resolver(station(true)))
    XCTAssertNil(resolver(station(false)))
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

  // The sets of schemes a client chooses between, and the first.
  private var sets: [VMap] { SdkRunner.sets().compactMap { $0.asMap } }
  private var firstSet: VMap? { sets.first }

  private func strings(_ list: Value) -> [String] {
    (list.asList?.items ?? []).map { $0.asString ?? "\($0)" }
  }

  private func schemesOf(_ set: VMap?) -> [VMap] { setSchemes(set) }

  private func nameOf(_ node: VMap?) -> String { gp(node, "name").asString ?? "" }

  private func kindOf(_ node: VMap?) -> String { gp(node, "kind").asString ?? "" }

  private func firstScheme(_ config: VMap) -> VMap? {
    gp(config, "schemes").asList?.items.first?.asMap
  }

  // What the first set is refused without, the options that set it, and
  // whether it signs, by path.
  private func firstRequired(_ config: VMap) -> [String] {
    if let first = firstSet {
      return strings(gp(first, "credential")).map { optionPath($0) }
    }
    let list = firstScheme(config).flatMap { gp($0, "credential").asList } ?? gp(config, "credential").asList
    return (list?.items ?? []).map { $0.asString ?? "\($0)" }
  }

  private func firstNeeds(_ config: VMap) -> [String] {
    if let first = firstSet {
      return strings(gp(first, "option")).map { optionPath($0) }
    }
    let list = firstScheme(config).flatMap { gp($0, "needs").asList } ?? gp(config, "needs").asList
    return (list?.items ?? []).map { $0.asString ?? "\($0)" }
  }

  private func firstSigns(_ config: VMap) -> Bool {
    let schemes: [VMap] = nil != firstSet ? schemesOf(firstSet) : (firstScheme(config).map { [$0] } ?? [])
    return schemes.contains { "hmac" == kindOf($0) }
  }

  // The schemes of a set that place a credential, where a signer signs.
  private func placers(_ set: VMap?) -> [VMap] { schemesOf(set).filter { "hmac" != kindOf($0) } }

  private func whereOf(_ scheme: VMap) -> String {
    let at = gpath(scheme, "auth", "in").asString ?? ""
    return at.isEmpty ? "header" : at
  }

  // The name a scheme sends under, which the config omits where it is the default.
  private func sentAs(_ scheme: VMap) -> String {
    let name = gpath(scheme, "auth", "name").asString ?? ""
    return name.isEmpty ? "Authorization" : name
  }

  private func schemeAt(_ at: String, _ name: String) -> VMap {
    vm(("auth", .map(vm(("in", .string(at)), ("name", .string(name))))))
  }

  // Whether both schemes send under one name in one place.
  private func alike(_ one: VMap, _ two: VMap) -> Bool {
    let same = "header" == whereOf(one)
      ? sentAs(one).lowercased() == sentAs(two).lowercased() : sentAs(one) == sentAs(two)
    return same && whereOf(one) == whereOf(two)
  }

  // Where among the schemes of a set those are whose credential goes out: of
  // those alike, the last.
  private func sending(_ schemes: [VMap]) -> [Int] {
    schemes.indices.filter { (i: Int) -> Bool in
      !schemes.dropFirst(i + 1).contains { (other: VMap) -> Bool in alike(schemes[i], other) }
    }
  }

  // The schemes of a set that no other scheme of it is alike to.
  private func unshared(_ schemes: [VMap]) -> [VMap] {
    schemes.filter { (one: VMap) -> Bool in
      !schemes.contains { (other: VMap) -> Bool in one !== other && alike(one, other) }
    }
  }

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  private func ways(_ scheme: VMap, _ value: String) -> [VMap] {
    let name = sentAs(scheme)
    if "query" == whereOf(scheme) {
      return [vm(("params", .map(vm((name, .string(value))))))]
    }
    let cookie = "cookie" == whereOf(scheme)
    let text = cookie ? "theme=dark; " + name + "=" + value : value
    return spellings(cookie ? "cookie" : name).map { (header: String) -> VMap in
      vm(("headers", .map(vm((header, .string(text))))))
    }
  }

  // A value that went out as a credential is one the cleaned copies mask.
  private func registered(_ client: ProjectNameSDK, _ value: String) -> Bool {
    let cleaned = client.getUtility().clean(client.getRootCtx(), .string("sent " + value))
    return !(cleaned.asString ?? value).contains(value)
  }

  // A key for the first set, which may need no option.
  private func firstKeys(_ value: String) -> VMap {
    let needs = firstNeeds(SdkConfig.makeConfig())
    return needs.isEmpty ? SdkRunner.credential(.string(value)) : holding(needs, .string(value))
  }

  // A header name in lower case, and with its first letter upper case.
  private func spellings(_ name: String) -> [String] {
    let lower = name.lowercased()
    return [lower, lower.prefix(1).uppercased() + lower.dropFirst()]
  }

  private typealias Wired = (url: String, headers: [String: String])

  // What one request carried: its URL, and each header by lower-case name, a
  // name spelled twice joined.
  private func wired(_ fullurl: String, _ fetchdef: VMap) -> Wired {
    var headers: [String: String] = [:]
    for (name, value) in gp(fetchdef, "headers").asMap?.entries ?? [:] {
      let text = value.asString ?? "\(value)"
      headers[name.lowercased()] = headers[name.lowercased()].map { $0 + ", " + text } ?? text
    }
    return (url: fullurl, headers: headers)
  }

  func testKeyless() throws {
    let config = SdkConfig.makeConfig()
    let options = SdkRunner.atHome(gp(config, "options").asMap)
    let credential = firstRequired(config)
    let placing: [VMap] = (nil == firstSet
      ? [vm(("auth", .map(gp(options, "auth").asMap ?? VMap())))]
      : schemesOf(firstSet)).filter { "hmac" != kindOf($0) }
    if firstSigns(config) {
      throw XCTSkip("keyless: skipped, the first scheme signs, which the hmac feature does")
    }
    try skipResolved()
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
    for scheme in placing {
      let auth = gp(scheme, "auth").asMap ?? VMap()
      let name = gp(auth, "name").asString ?? ""
      let place = gp(auth, "in").asString ?? ""
      var absent = ["authorization", "cookie"]
      if ("" == place || "header" == place) && "" != name {
        absent.append(name.lowercased())
      }
      for header in absent where nil != headers[header] {
        return XCTFail("\(header) was sent: \(seen)")
      }
      if "query" == place && "" != name {
        let items = URLComponents(string: urls[0])?.queryItems ?? []
        guard !items.contains(where: { name == $0.name }) else {
          return XCTFail("the credential parameter was sent: \(seen)")
        }
      }
    }
    let prefixed = try NSRegularExpression(pattern: "^(basic|bearer)\\b", options: [.caseInsensitive])
    for value in headers.values
    where nil != prefixed.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) {
      return XCTFail("a credential header was sent: \(seen)")
    }
    print("keyless: sent 1 request, no credential")
  }

  // What an unauthorized answer says where the first set lacks these options, and
  // the feature that would place a credential for one of its schemes.
  private func unset(_ names: [String]) -> String {
    let last = names.count - 1
    let listed: String = 0 < last
      ? names.dropLast().joined(separator: ", ") + " and " + names[last] : names[0]
    let said: String = ": the " + listed + (0 < last ? " options are" : " option is") + " not set"
    for scheme in schemesOf(firstSet) {
      let lacks = SdkRunner.slotIds(.map(scheme)).contains { (id: String) -> Bool in
        names.contains(optionPath(id))
      }
      if lacks, let feature = gp(scheme, "feature").asString {
        return said + (0 < last ? ", and" : " and") + " the " + feature + " feature is not active"
      }
    }
    return said
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  func testKeyless401() throws {
    let config = SdkConfig.makeConfig()
    let options = SdkRunner.atHome(gp(config, "options").asMap)
    let credential = firstRequired(config)
    let needs = firstNeeds(config)
    if firstSigns(config) {
      throw XCTSkip("keyless: skipped, the first scheme signs, which the hmac feature does")
    }
    try skipResolved()
    if setsCredential(options) {
      throw XCTSkip("keyless: skipped, this SDK's config sets a credential")
    }

    func answer(_ extra: VMap) throws -> String { try answer401(extra).said }

    let bare = "request: 401: Unauthorized"
    let named = needs.joined(separator: " and ")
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
    let keys = needs.isEmpty ? SdkRunner.credential(.string("k1")) : holding(needs, .string("k1"))
    let withKey = try answer(keys)
    XCTAssertEqual(withKey, bare)
    print("keyless: 401 with a credential reads " + withKey)
    if !credential.isEmpty {
      return
    }

    // What the caller sets under the scheme's name goes out where the client
    // places no credential and gives way to the one it places, once either way,
    // and the refusal names no option. A set of several schemes has no one name.
    let scheme = schemesOf(firstSet).first ?? vm(("auth", gp(options, "auth")))
    let unnamed = (gpath(scheme, "auth", "name").asString ?? "").isEmpty
    if 1 < schemesOf(firstSet).count || (unnamed && needs.isEmpty) {
      print("keyless: 401 with the caller's own credential: none, the first set has no one name")
      return
    }
    var sent = 0
    var replaced = 0
    var read = 0
    for way in ways(scheme, "OWN01") {
      for (set, holds) in [(VMap(), false), (vm(("auth", off)), false), (keys, true)] {
        let got = try answer401(over(set, way), scheme)
        let value = carried(got.wire, scheme) ?? ""
        let seen = stringify(.map(way)) + ": \(got.wire)"
        if holds {
          XCTAssertFalse(value.isEmpty || value.contains("OWN01") || value.contains(", "), seen)
          replaced += 1
        } else {
          XCTAssertEqual("OWN01", value, seen)
          sent += 1
        }
        XCTAssertEqual(bare, got.said, seen)
        if bare == got.said { read += 1 }
      }
    }
    print("keyless: 401 with the caller's own \(whereOf(scheme)): sent \(sent), replaced \(replaced), bare \(read)")
  }

  // Where the model moves or retires an option, a caller setting it at its
  // earlier path is refused, naming where to set it now: every option that
  // path moved to.
  func testRefusesAMovedOrRetiredOption() {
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
    print("construction: refused \(paths.count) moved and \(retired.count) retired option(s)")
  }

  private func activePath(_ name: String) -> String {
    SdkRunner.pathOf("feature." + name + ".active")
  }

  // Options for a live client that turns each of these features on.
  private func turningOn(_ names: [String], testmode: Bool = false) -> VMap {
    let opts = SdkRunner.asGiven(vm(("base", .string(base)), ("auth", off)))
    for name in names {
      SdkRunner.place(opts, activePath(name), .bool(true))
    }
    if testmode {
      SdkRunner.place(opts, SdkRunner.pathOf("test.active"), .bool(true))
    }
    return opts
  }

  // The config as a model that turns the feature on leaves it.
  private func switchedOn(_ name: String) -> VMap {
    let config = SdkConfig.makeConfig()
    let inside = SdkRunner.pathOf("feature") + "." + name + "."
    let path = activePath(name)
    var at = "options." + path
    if path.hasPrefix(inside) {
      at = "feature." + name + ".options." + String(path.dropFirst(inside.count))
    }
    SdkRunner.place(config, at, .bool(true))
    return config
  }

  // The options a client makes of these, each at its path, under a config.
  private func madeUnder(_ options: VMap, _ config: VMap) throws -> VMap {
    let client = try ProjectNameSDK.testSDK(nil, nil)
    let utility = client.getUtility()
    let ctx = utility.makeContext(["client": client, "utility": utility, "options": options,
      "config": config], client.getRootCtx())
    return try utility.makeOptions(ctx)
  }

  // A client outside test mode has to set a required option, and one of a
  // feature's only where it turns the feature on, however it does.
  func testARequiredOption() throws {
    let required = OPTION_ENTRIES.filter { $0.required }
    if required.isEmpty { throw XCTSkip("this SDK requires no option") }

    // A test client is refused for none, and shows which start with no value.
    var names: [String] = []
    for entry in required {
      if let name = entry.feature, "test" != name, !names.contains(name) { names.append(name) }
    }
    let held = try madeUnder(turningOn(names, testmode: true), SdkConfig.makeConfig())
    let unset = required.filter { entry in
      let value = optionWalk(.map(held), entry.path)
      return isNil(value) || value == .string("")
    }
    let starts = try madeUnder(turningOn([], testmode: true), SdkConfig.makeConfig())
    let own = names.filter { optionWalk(.map(starts), activePath($0)) == .bool(true) }

    var refused = 0
    var created = 0
    func judge(_ options: VMap, _ config: VMap, _ on: [String]) {
      let want = unset.first { nil == $0.feature || on.contains($0.feature ?? "") }
      var err: ProjectNameError? = nil
      do {
        _ = try madeUnder(options, config)
      } catch {
        err = error as? ProjectNameError
        XCTAssertNotNil(err, "not the SDK's own error: \(error)")
      }
      guard let entry = want else {
        XCTAssertNil(err, "a client that needs no required option: " + (err?.message ?? ""))
        created += 1
        return
      }
      XCTAssertEqual("option_required", err?.code, err?.message ?? "a client was created")
      XCTAssertTrue((err?.message ?? "").hasSuffix(": the " + entry.path + " option is required"),
                    err?.message ?? "a client was created")
      refused += 1
    }

    judge(turningOn([]), SdkConfig.makeConfig(), own)
    for name in names {
      let others = own.filter { $0 != name }
      let off = turningOn([])
      SdkRunner.place(off, activePath(name), .bool(false))
      judge(turningOn([name]), SdkConfig.makeConfig(), others + [name])
      judge(turningOn([]), switchedOn(name), others + [name])
      judge(off, SdkConfig.makeConfig(), others)
      judge(off, switchedOn(name), others)
      if activePath(name) == SdkRunner.pathOf("feature") + "." + name + ".active" {
        let listed = turningOn([])
        let one = Value.map(vm(("name", .string(name)), ("active", .bool(true))))
        SdkRunner.place(listed, SdkRunner.pathOf("feature"), .list(VList([one])), true)
        judge(listed, SdkConfig.makeConfig(), others + [name])
      }
    }
    print("required: refused \(refused) client(s), created \(created) with its feature off")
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

  // A feature that starts has the settings the model gives it, whether its
  // switch alone is given or the model starts it, and wherever this SDK sets
  // the switch.
  func testAFeatureThatStartsHasTheModelsSettings() throws {
    let features = gp(SdkConfig.makeConfig(), "feature").asMap ?? VMap()
    let switches: [[String]] = [[]] + features.entries.keys.map { [$0] }
    var held = 0
    for on in switches {
      let options = SdkRunner.filled(turningOn(on))
      let made = try madeUnder(options, SdkConfig.makeConfig())
      for (name, own) in features.entries
      where Value.bool(true) == optionWalk(.map(made), activePath(name)) {
        for (key, value) in (gp(own, "options").asMap ?? VMap()).entries where "active" != key {
          let path = SdkRunner.pathOf("feature") + "." + name + "." + key
          if !isNil(optionWalk(.map(options), path)) { continue }
          XCTAssertEqual(value, optionWalk(.map(made), path), path)
          held += 1
        }
      }
    }
    print("features: a client held \(held) setting(s) of the model")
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
      let made = try ProjectNameSDK(SdkRunner.filled(given)).options()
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

  // Each scheme a set sends alone, placing a credential.
  private func aloneSchemes() -> [VMap] {
    sets.map { schemesOf($0) }.filter { 1 == $0.count }.map { $0[0] }
      .filter { ["apikey", "bearer", "basic"].contains(kindOf($0)) }
  }

  // The credential a caller sets at the options a scheme binds goes out as the
  // scheme places it, for each scheme a set sends alone that places one, where
  // that scheme declares it; with auth switched off, none goes out.
  func testTheCredentialGoesWhereTheSchemeBindsIt() throws {
    let schemes = aloneSchemes()
    if schemes.isEmpty {
      throw XCTSkip("this SDK declares no scheme placing a credential that a set sends alone")
    }
    let placement = { (scheme: VMap) -> String in gpath(scheme, "auth", "in").asString ?? "header" }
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
    for scheme in schemes {
      let kind = kindOf(scheme)
      let primary = placement(scheme)
      let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))
      for (at, id) in SdkRunner.slotIds(.map(scheme)).enumerated() {
        SdkRunner.place(opts, SdkRunner.pathOf(id), .string(0 == at ? "k1" : "p1"))
      }
      if "" != nameOf(scheme) {
        SdkRunner.place(opts, SdkRunner.pathOf("auth.scheme"), .string(nameOf(scheme)))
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
    // A project may start cache for every client, which would answer the repeats.
    let client = try ProjectNameSDK(SdkRunner.atPath(vm(
      ("base", .string(base)), ("auth", off),
      ("headers", .map(vm(("x-probe-a", .string("1"))))),
      ("feature", .map(vm(("cache", off)))),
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
    // A first set of several schemes takes no auth.name.
    guard nil != auth, "hmac" != gp(scheme, "kind").asString, schemesOf(firstSet).count <= 1,
      place.isEmpty || "header" == place,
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

  // The options a client of this SDK's own config makes, at their paths. A
  // base of its own leaves the set to the caller and the values.
  private func chose(_ options: VMap) throws -> VMap {
    let client = try ProjectNameSDK.testSDK(nil, nil)
    let utility = client.getUtility()
    let given = vm(("base", .string(base)))
    for (key, value) in options.entries {
      given.entries[key] = value
    }
    let ctx = utility.makeContext(["client": client, "utility": utility, "options": SdkRunner.atPath(given),
      "config": SdkConfig.makeConfig()], client.getRootCtx())
    return try utility.makeOptions(ctx)
  }

  private func chosenSet(_ options: VMap) throws -> Value {
    optionWalk(.map(try chose(options)), SdkRunner.pathOf("auth.scheme"))
  }

  // Choosing a set for these options is refused with that code, in those words.
  private func refusedBy(_ options: VMap, _ code: String, _ words: String...,
                         file: StaticString = #filePath, line: UInt = #line) {
    do {
      _ = try chose(options)
      XCTFail("expected " + code, file: file, line: line)
    } catch let err as ProjectNameError {
      XCTAssertEqual(code, err.code, err.message, file: file, line: line)
      for word in words {
        XCTAssertTrue(err.message.contains(word), word + ": " + err.message, file: file, line: line)
      }
    } catch {
      XCTFail("not the SDK's own error: \(error)", file: file, line: line)
    }
  }

  // These options with others set over them.
  private func over(_ options: VMap, _ others: VMap) -> VMap {
    let out = VMap(options.entries)
    for (key, value) in others.entries {
      out.entries[key] = value
    }
    return out
  }

  private func with(_ options: VMap, _ key: String, _ value: Value) -> VMap {
    over(options, vm((key, value)))
  }

  private func schemeNamed(_ name: String, _ more: (String, Value)...) -> Value {
    let auth = vm(("scheme", .string(name)))
    for (key, value) in more {
      auth.entries[key] = value
    }
    return .map(auth)
  }

  private func hasFeature(_ name: String) -> Bool {
    nil != gp(SdkConfig.makeConfig(), "feature").asMap?.entries[name]
  }

  private func setSigns(_ set: VMap) -> Bool {
    schemesOf(set).contains { "hmac" == kindOf($0) }
  }

  // A value for each option a set's schemes read, and the signer on where the
  // set signs and this SDK carries it.
  private func keysOf(_ set: VMap) -> VMap {
    let keys = holding(SdkRunner.setIds(.map(set)).map { optionPath($0) }, .string("v1"))
    if setSigns(set) && hasFeature("hmac") {
      SdkRunner.place(keys, SdkRunner.pathOf("feature.hmac.active"), .bool(true))
    }
    return keys
  }

  // The options with the secrets and station features off, where this SDK carries
  // them: a model that switches one on exempts every client from the refusal.
  private func quietly(_ options: VMap) -> VMap {
    for name in ["secrets", "station"] where hasFeature(name) {
      SdkRunner.place(options, SdkRunner.pathOf("feature.\(name).active"), .bool(false))
    }
    return options
  }

  // Whether a client of a set can be built outside test mode.
  private func buildable(_ set: VMap) -> Bool {
    !setSigns(set) || hasFeature("hmac") || strings(gp(set, "credential")).isEmpty
  }

  private struct Refused {
    let client: ProjectNameSDK
    let wire: Wired
    let said: String
  }

  // A request the server refuses as unauthorized, for a client of these options:
  // what it sent, and the message. Its operation declares the scheme's name as an
  // argument, which the match gives or not.
  private func answer401(_ options: VMap, _ scheme: VMap? = nil, _ match: VMap = VMap()) throws -> Refused {
    return try refusedCall(options, scheme, ["reqmatch": match])
  }

  private func refusedCall(_ options: VMap, _ scheme: VMap?, _ call: [String: Any?]) throws -> Refused {
    var wire: Wired = (url: "", headers: [:])
    let fetcher: FetcherFunc = { _, fullurl, fetchdef in
      wire = self.wired(fullurl, fetchdef)
      return .map(vm(("status", .int(401)), ("statusText", .string("Unauthorized")),
        ("headers", .map(vm(("content-type", .string("application/json"))))),
        ("json", .nat({ () -> Value in .map(VMap()) } as NativeCall0))))
    }
    let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))
    let client = try ProjectNameSDK(SdkRunner.atPath(over(opts, options)))
    let utility = client.getUtility()
    let args = vm(("params", .list(VList())))
    if let scheme = scheme {
      let arg = vm(("name", .string(sentAs(scheme))), ("orig", .string(sentAs(scheme))),
        ("kind", .string(whereOf(scheme))))
      args.entries[whereOf(scheme)] = .list([.map(arg)])
    }
    let point = vm(("parts", .list(VList())), ("args", .map(args)), ("params", .list(VList())),
      ("alias", .map(VMap())), ("transform", .map(VMap())))
    let given: [String: Any?] = ["opname": "list", "point": point]
    let ctx = utility.makeContext(given.merging(call) { $1 }, client.getRootCtx())
    _ = try utility.makeSpec(ctx)
    _ = try utility.makeRequest(ctx)
    _ = try utility.makeResponse(ctx)
    let err = try XCTUnwrap(ctx.result?.err as? ProjectNameError, "a 401 gave no error")
    XCTAssertEqual("request_status", err.code, err.message)
    XCTAssertEqual(401, ctx.result?.status, err.message)
    return Refused(client: client, wire: wire, said: err.message)
  }

  // A set is named by its schemes' declared names joined by +, in any order; a
  // set of one scheme by that name, or by a kind no other scheme has. A name no
  // set sends alone, an unknown name and a shared kind are refused, listing the sets.
  func testAuthSchemeNamesASet() throws {
    let sets = self.sets
    let named = sets.filter { "" != nameOf($0) && buildable($0) }
    if named.isEmpty {
      throw XCTSkip("this SDK declares no named set")
    }
    var schemes: [VMap] = []
    for scheme in sets.flatMap({ schemesOf($0) }) where !schemes.contains(where: { nameOf($0) == nameOf(scheme) }) {
      schemes.append(scheme)
    }
    let kinds: [String] = schemes.map { kindOf($0) }
    var bykind = 0
    for set in named {
      let names: [String] = schemesOf(set).map { nameOf($0) }
      for name in [nameOf(set), names.reversed().joined(separator: "+")] {
        XCTAssertEqual(Value.string(nameOf(set)), try chosenSet(with(keysOf(set), "auth", schemeNamed(name))), name)
      }
      let kind = kindOf(schemesOf(set)[0])
      let alike = kinds.filter { kind == $0 }.count
      if 1 == names.count && 1 == alike && !schemes.contains(where: { kind == nameOf($0) }) {
        XCTAssertEqual(Value.string(nameOf(set)), try chosenSet(with(keysOf(set), "auth", schemeNamed(kind))), kind)
        bykind += 1
      }
    }
    refusedBy(vm(("auth", schemeNamed("zznoset"))), "scheme_unknown",
              "'zznoset'", sets.map { nameOf($0) }.joined(separator: ", "))
    let alone: [String] = sets.map { schemesOf($0) }.filter { 1 == $0.count }.map { nameOf($0[0]) }
    let inner = schemes.first { !alone.contains(nameOf($0)) }
    if let inner = inner {
      let holder = sets.first { (set: VMap) -> Bool in
        schemesOf(set).contains { (one: VMap) -> Bool in nameOf(inner) == nameOf(one) }
      }
      refusedBy(vm(("auth", schemeNamed(nameOf(inner)))), "scheme_unknown",
                "'" + nameOf(inner) + "'", nameOf(holder))
    }
    let shared = kinds.first { (kind: String) -> Bool in
      1 < kinds.filter({ kind == $0 }).count && !schemes.contains(where: { kind == nameOf($0) })
    }
    if let shared = shared {
      refusedBy(vm(("auth", schemeNamed(shared))), "scheme_ambiguous", "'" + shared + "'")
    }
    let refused = 1 + (nil == inner ? 0 : 1) + (nil == shared ? 0 : 1)
    print("sets: named \(named.count) set(s), \(bykind) by kind, refused \(refused) name(s)")
  }

  // With none named, the server in use names the set; else the first set whose
  // every option has a value; else the first, sent with what it has.
  func testWithNoSetNamedTheFirstWhoseEveryOptionHasAValue() throws {
    let sets = self.sets
    let usable = sets.filter { buildable($0) }
    if sets.count < 2 || usable.count < 2 {
      throw XCTSkip("this SDK declares one set")
    }
    var met = 0
    for set in usable {
      let given = SdkRunner.setIds(.map(set))
      let expected = sets.first { (one: VMap) -> Bool in
        SdkRunner.setIds(.map(one)).allSatisfy { given.contains($0) }
      }
      XCTAssertEqual(Value.string(nameOf(expected)), try chosenSet(keysOf(set)), nameOf(set))
      if expected === set {
        met += 1
      }
    }
    let test = vm(("test", .map(vm(("active", .bool(true))))))
    XCTAssertEqual(Value.string(nameOf(sets.first)), try chosenSet(test))
    var byserver = 0
    let servers = (gp(SdkConfig.makeConfig(), "servers").asList?.items ?? []).compactMap { $0.asMap }
    for server in servers {
      guard let named = gp(server, "set").asString,
        let set = sets.first(where: { named == nameOf($0) }), buildable(set) else { continue }
      let chosen = try chosenSet(with(keysOf(set), "server", .map(vm(("name", gp(server, "name"))))))
      XCTAssertEqual(Value.string(nameOf(set)), chosen)
      byserver += 1
    }
    print("sets: chose \(met) of \(usable.count) set(s) by their values, \(byserver) by the server")
  }

  // Where the project requires its credential, a client no set of which it can
  // send is refused, naming every set that needs one, sets by or and options by
  // and; a set the caller names is refused without its own options, by path.
  func testRefusesAClientThatCanSendNoSetNamingEach() throws {
    let sets = self.sets
    let required = sets.filter { !strings(gp($0, "credential")).isEmpty }
    let first = strings(gp(sets.first, "credential"))
    if required.isEmpty || first.isEmpty {
      throw XCTSkip("this SDK's project requires no credential of its first set")
    }
    let paths = { (set: VMap) -> [String] in self.strings(gp(set, "credential")).map { optionPath($0) } }
    let words: String
    if 1 < required.count {
      let each: [String] = required.map { (set: VMap) -> String in
        paths(set).map { "`" + $0 + "`" }.joined(separator: " and ")
      }
      words = "set " + each.joined(separator: ", or ")
    } else {
      words = "set the " + first.map { optionPath($0) }.joined(separator: " and ") + " option"
    }
    refusedBy(quietly(VMap()), "auth_required", words, "set " + SdkRunner.pathOf("auth.active") + " to false")
    var named = 0
    for set in required where "" != nameOf(set) && buildable(set) {
      refusedBy(with(quietly(VMap()), "auth", schemeNamed(nameOf(set))), "auth_required",
                "set the " + paths(set).joined(separator: " and ") + " option")
      _ = try chose(with(quietly(keysOf(set)), "auth", schemeNamed(nameOf(set))))
      named += 1
    }
    print("sets: refused naming \(required.count) set(s), and \(named) named set(s) without their own options")
  }

  // auth.name and auth.prefix place the credential of a set of one scheme; a
  // set of several places each where the API declares it, and refuses either.
  func testASetOfSeveralSchemesTakesNoAuthNameOrAuthPrefix() throws {
    let several = sets.filter { 1 < schemesOf($0).count && buildable($0) }
    if several.isEmpty {
      throw XCTSkip("every set of this SDK holds one scheme")
    }
    for set in several {
      for key in ["name", "prefix"] {
        refusedBy(with(keysOf(set), "auth", schemeNamed(nameOf(set), (key, .string("zz")))), "set_placement",
                  "'" + nameOf(set) + "'", SdkRunner.pathOf("auth." + key))
      }
    }
    print("sets: refused auth.name and auth.prefix for \(several.count) set(s) of several schemes")
  }

  // The client of these options, and what one direct call it makes sends.
  private func directly(_ options: VMap, _ args: VMap = VMap()) throws -> (client: ProjectNameSDK, wire: Wired) {
    var seen: [Wired] = []
    let fetcher: FetcherFunc = { _, fullurl, fetchdef in
      seen.append(self.wired(fullurl, fetchdef))
      return answered()
    }
    let opts = vm(("base", .string(base)), ("utility", .map(vm(("fetcher", .nat(fetcher))))))
    let client = try ProjectNameSDK(SdkRunner.atPath(over(options, opts)))
    let res = client.direct(over(vm(("path", .string("/probe")), ("method", .string("GET"))), args))
    XCTAssertEqual(Value.bool(true), res.entries["ok"], "the request failed: \(res.entries["err"] ?? .null)")
    XCTAssertEqual(1, seen.count, "expected one request")
    return (client: client, wire: seen.first ?? (url: "", headers: [:]))
  }

  // What one request carries under a scheme, where that scheme places it.
  private func carried(_ wire: Wired, _ scheme: VMap) -> String? {
    let name = sentAs(scheme)
    let found: [String]
    switch whereOf(scheme) {
    case "query":
      found = (URLComponents(string: wire.url)?.queryItems ?? []).filter { name == $0.name }.map { $0.value ?? "" }
    case "cookie":
      found = (wire.headers["cookie"] ?? "").split(separator: ";")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.hasPrefix(name + "=") }
        .map { String($0.dropFirst(name.count + 1)) }
    default:
      return wire.headers[name.lowercased()]
    }
    return found.isEmpty ? nil : found.joined(separator: ", ")
  }

  private func formed(_ scheme: VMap, _ value: String) -> String {
    let prefix = "header" == (gpath(scheme, "auth", "in").asString ?? "header")
      ? (gpath(scheme, "auth", "prefix").asString ?? "") : ""
    return prefix.isEmpty ? value : prefix + " " + value
  }

  // With no feature placing it, each scheme of a set of several sends its own
  // options where the API declares it, whether the set is named or chosen by
  // its values. Of schemes that share a place the last one's credential is there.
  func testASetOfSeveralSchemesPlacesEachCredentialWhereItsSchemeDeclaresIt() throws {
    let several = sets.filter { (set: VMap) -> Bool in
      1 < schemesOf(set).count && schemesOf(set).allSatisfy { ["apikey", "bearer", "basic"].contains(kindOf($0)) }
    }
    if several.isEmpty {
      throw XCTSkip("this SDK declares no set of several schemes that each place a credential")
    }
    var count = 0
    for set in several {
      let schemes = schemesOf(set)
      let own: [[String]] = schemes.indices.map { ["ZZSET\($0)A", "ZZSET\($0)B"] }
      let keys = VMap()
      for (i, scheme) in schemes.enumerated() {
        let given = SdkRunner.credential(.string(own[i][0]),
          "basic" == kindOf(scheme) ? Value.string(own[i][1]) : .noval, Value.map(scheme))
        for (key, value) in given.entries {
          keys.entries[key] = value
        }
      }
      var ways = [with(keys, "auth", schemeNamed(nameOf(set)))]
      let chosen = try chosenSet(keys)
      if Value.string(nameOf(set)) == chosen {
        ways.append(keys)
      }
      for options in ways {
        let wire = try directly(quietly(options)).wire
        for i in sending(schemes) {
          let scheme = schemes[i]
          let value = "basic" == kindOf(scheme)
            ? Data((own[i][0] + ":" + own[i][1]).utf8).base64EncodedString() : own[i][0]
          XCTAssertEqual(formed(scheme, value), carried(wire, scheme),
            nameOf(set) + ": " + nameOf(scheme) + ": \(wire)")
          count += 1
        }
      }
    }
    print("sets: placed \(count) credential(s) of \(several.count) set(s) of several schemes,"
      + " each where its scheme declares it")
  }

  // auth.name moves the credential of a set of one scheme. What the caller sets
  // under either name goes out where the client places none, and is a value to
  // clean; both names give way to a credential the client places.
  func testWhatACallerSetsUnderARenamedCredential() throws {
    let config = SdkConfig.makeConfig()
    guard let declared = placers(firstSet).first, 1 == schemesOf(firstSet).count,
      !setsCredential(SdkRunner.atHome(gp(config, "options").asMap)) else {
      throw XCTSkip("the first set of this SDK places no one credential a client could rename")
    }
    try skipResolved()
    let renamed = "X-App-Id"
    var without = [vm(("auth", .map(vm(("name", .string(renamed)), ("active", .bool(false))))))]
    if firstRequired(config).isEmpty {
      without.append(vm(("auth", .map(vm(("name", .string(renamed)))))))
    }
    let moved = schemeAt(whereOf(declared), renamed)
    var sent = 0
    var replaced = 0
    for scheme in [declared, moved] {
      for way in ways(scheme, "RENAMED01") {
        let own = stringify(.map(way))
        for options in without {
          let got = try answer401(over(options, way), scheme)
          XCTAssertEqual("RENAMED01", carried(got.wire, scheme), own + " did not go out once: \(got.wire)")
          XCTAssertTrue(registered(got.client, "RENAMED01"), own + " went out unregistered")
          sent += 1
        }
        let options = over(firstKeys("KEYED01"), way)
        SdkRunner.place(options, "auth.name", .string(renamed))
        let wire = try answer401(options, scheme).wire
        XCTAssertFalse("\(wire)".contains("RENAMED01"), own + " went out beside the credential: \(wire)")
        XCTAssertEqual(false, carried(wire, moved)?.contains(", "), own + ": \(wire)")
        replaced += 1
      }
    }
    print("renamed: the caller's \(whereOf(declared)) went out \(sent) time(s) and gave way \(replaced) time(s)")
  }

  // A client's header replaces the default of the same name, so one goes out.
  func testAClientsHeaderReplacesADefaultWhateverItsCase() throws {
    let options = SdkRunner.atHome(gp(SdkConfig.sharedConfig(), "options").asMap)
    guard let defaults = gp(options, "headers").asMap else {
      throw XCTSkip("this SDK sends no header by default")
    }
    for name in defaults.entries.keys {
      for own in spellings(name) {
        let wire = try directly(vm(("auth", off), ("headers", .map(vm((own, .string("CLIENT01"))))))).wire
        XCTAssertEqual("CLIENT01", carried(wire, schemeAt("header", name)), own + ": \(wire)")
      }
    }
  }

  // What a call passes under a name, itself or as its operation's argument, goes
  // out in place of the client's and of the credential, and the call is not
  // changed. A query argument gives way to the credential, and is then no secret.
  func testWhatACallPassesReplacesTheClientsWhateverAHeadersCase() throws {
    let switchedOff = vm(("auth", off))
    var cases: [(scheme: VMap, options: VMap)] = [(scheme: schemeAt("header", "x-probe-a"), options: switchedOff)]
    if let declared = placers(firstSet).first {
      cases.append((scheme: declared, options: switchedOff))
      if 1 == schemesOf(firstSet).count {
        cases.append((scheme: declared, options: firstKeys("KEYED01")))
      }
    }
    var sent = 0
    for (scheme, options) in cases {
      let name = sentAs(scheme)
      var calls = Array(ways(scheme, "CALL01").reversed())
      if "query" == whereOf(scheme) {
        calls = [vm(("query", .map(vm((name, .string("CALL01")))))),
          vm(("path", .string("/probe?" + name + "=CALL01")))]
      }
      let clients = ways(scheme, "CLIENT01")
      for (i, call) in calls.enumerated() {
        let given = over(options, clients[i % clients.count])
        let passed = stringify(.map(call))
        let (client, wire) = try directly(given, call)
        XCTAssertEqual("CALL01", carried(wire, scheme), passed + ": \(wire)")
        XCTAssertEqual(passed, stringify(.map(call)), "the call was changed")
        XCTAssertTrue("x-probe-a" == name || registered(client, "CALL01"), passed + " went out unregistered")
        let argued = try answer401(given, scheme, vm((name, .string("CALL01"))))
        let yields = "query" == whereOf(scheme) && options !== switchedOff
        XCTAssertEqual(yields ? "KEYED01" : "CALL01", carried(argued.wire, scheme), "an argument: \(argued.wire)")
        XCTAssertTrue(!yields || !registered(argued.client, "CALL01"), "what gave way was registered")
        // Through a binary handle, what the entity's match holds is the call's own.
        let transfer = vm(("slot", .string("")), ("direction", .string("write")))
        let filed = try refusedCall(given, scheme, ["match": vm((name, .string("HELD01"))),
          "ctrl": vm(("transfer", .map(transfer)))])
        XCTAssertEqual(yields ? "KEYED01" : "HELD01", carried(filed.wire, scheme), "a handle: \(filed.wire)")
        sent += yields ? 1 : 2
      }
    }
    print("call: what a call passed went out \(sent) time(s)")
  }

  // In a set of several, what the caller sets stands in for the one scheme it names
  // and goes out beside the credentials of the others. Under the first set's
  // name it gives way to another set, and goes out where that one sends nothing.
  func testWhatACallerSetsBesideASet() throws {
    let firsts = placers(firstSet)
    let placing = sets.filter { (set: VMap) -> Bool in
      strings(gp(set, "credential")).isEmpty
        && schemesOf(set).allSatisfy { SdkRunner.PLACING.contains(kindOf($0)) }
    }
    let several = placing.filter { 1 < schemesOf($0).count && !unshared(schemesOf($0)).isEmpty }
    let others = placing.filter { (set: VMap) -> Bool in
      nameOf(set) != nameOf(firstSet) && !firsts.isEmpty
        && !schemesOf(set).contains { (scheme: VMap) -> Bool in firsts.contains { alike($0, scheme) } }
    }
    if several.isEmpty && others.isEmpty {
      throw XCTSkip("no set of this SDK leaves a name for the caller to set")
    }
    try skipResolved()

    var beside = 0
    for set in several {
      let schemes = schemesOf(set)
      for scheme in unshared(schemes) {
        let rest = schemes.filter { nameOf($0) != nameOf(scheme) }
        let keys = VMap()
        for other in rest {
          for (path, value) in SdkRunner.credential(.string("SETKEY01"), .noval, .map(other)).entries {
            SdkRunner.place(keys, path, value)
          }
        }
        for way in ways(scheme, "CALLER01") {
          let got = try answer401(over(keys, with(way, "auth", schemeNamed(nameOf(set)))), scheme)
          let seen = nameOf(set) + ": " + nameOf(scheme) + ": \(got.wire)"
          XCTAssertEqual("CALLER01", carried(got.wire, scheme), seen)
          for other in rest {
            XCTAssertEqual(false, carried(got.wire, other)?.contains(", "), seen)
          }
          XCTAssertEqual("request: 401: Unauthorized", got.said, seen)
          beside += 1
        }
      }
    }
    var dropped = 0
    var kept = 0
    for set in others {
      for scheme in firsts {
        for way in ways(scheme, "CALLER01") {
          let named = with(way, "auth", schemeNamed(nameOf(set)))
          let gave = try answer401(over(keysOf(set), named), scheme).wire
          XCTAssertNil(carried(gave, scheme), nameOf(set) + ": beside the set: \(gave)")
          dropped += 1
          let alone = try answer401(named, scheme).wire
          XCTAssertEqual("CALLER01", carried(alone, scheme), nameOf(set) + ": \(alone)")
          kept += 1
        }
      }
    }
    print("sets: the caller's credential went out beside \(beside) credential(s), gave way to \(dropped) other "
      + "set(s), and went out for \(kept) that sent none")
  }

  // A set whose scheme needs a feature that is off, the signer or the secrets
  // feature that refreshes a token the caller does not hold, constructs where the
  // project does not require its credential, and an unauthorized answer names it.
  // What the caller sets under the scheme's name goes out in its place.
  func testA401NamesTheFeatureASetNeedsThatIsOff() throws {
    let needing = sets.filter { (set: VMap) -> Bool in
      "" != nameOf(set) && schemesOf(set).contains { nil != gp($0, "feature").asString }
    }
    if needing.isEmpty {
      throw XCTSkip("no set of this SDK needs a feature")
    }
    var named = 0
    var refused = 0
    var stood = 0
    for set in needing {
      let signs = setSigns(set)
      let options = signs ? holding(SdkRunner.setIds(.map(set)).map { optionPath($0) }, .string("v1")) : VMap()
      for scheme in schemesOf(set) {
        guard let feature = gp(scheme, "feature").asString, hasFeature(feature) else { continue }
        SdkRunner.place(options, SdkRunner.pathOf("feature." + feature + ".active"), .bool(false))
      }
      options.entries["auth"] = schemeNamed(nameOf(set))
      if !strings(gp(set, "credential")).isEmpty {
        refusedBy(options, signs ? "hmac_inactive" : "auth_required")
        refused += 1
        continue
      }
      let schemes = schemesOf(set)
      let said = try answer401(options).said
      for scheme in schemes {
        guard let feature = gp(scheme, "feature").asString else { continue }
        XCTAssertTrue(said.contains("the " + feature + " feature is not active"), said)
      }
      named += 1
      let signer = gpath(schemes[0], "hmac", "header").asString.map { schemeAt("header", $0) }
      guard 1 == schemes.count, let sender = signs ? signer : schemes[0] else { continue }
      for way in ways(sender, "CALLER01") {
        let got = try answer401(over(options, way), sender)
        let seen = nameOf(set) + ": \(got.wire)"
        XCTAssertEqual("request: 401: Unauthorized", got.said, seen)
        XCTAssertEqual("CALLER01", carried(got.wire, sender), seen)
        stood += 1
      }
    }
    print("features: \(named) set(s) constructed with a feature off and a 401 named it, \(refused) refused, "
      + "the caller's credential sent for one on \(stood) request(s)")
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
