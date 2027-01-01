// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the swift port of tm/ts/test/feature/secrets/Secrets.test.ts, in the
// shape of kotlin's SecretsTest.kt.
//
// The contract under test: the `apikey` OPTION keeps its exact old meaning
// and always wins, because SecretsFeature places it FIRST in the provider
// chain (a provider named `options`) - explicit-beats-lookup falls
// out of sekreto's first-hit rule rather than from special-case logic.
// With the feature inactive nothing changes at all. With it active and the
// option unset, the chain (a memory store, a custom provider, a vault)
// supplies the credential instead.
//
// This file lives in the test `feature/` container on purpose: `target add`
// trims it, along with the feature source and the vendored library, for a
// project whose model does not select `secrets` - and Main_swift withholds
// it at generate time for the same model, because it imports Sekreto.
//
// THE CLIENT IS LIVE AND THE TRANSPORT IS THE THING COUNTED. Every wire
// assertion here runs against a real client whose `system.fetch` is the
// recorder - never `testSDK`, whose test feature REPLACES the fetcher with
// its own in-memory mock and would leave a `system.fetch` counter at zero
// for a healthy SDK carrying no secrets feature at all. An assertion that
// cannot fail pins no rule, so each fail-closed case additionally carries a
// CONTROL leg: the same construction with a WORKING provider must reach the
// same recorder exactly once, carrying the credential. Only then does a
// zero from the broken provider mean REFUSED rather than UNWIRED. And the
// refusal is matched on the PROVIDER'S OWN message, so an unrelated failure
// (a missing route, a blocked op) cannot stand in for fail-closed.
//
// The feature is CONSTRUCTED DIRECTLY and adopted through the `extend`
// option ONLY when the generated Config did not already install it, so
// these tests hold in any generated tree - and never double the feature
// (two transport wraps, two refreshes) in one that did.
//
// NO ENVIRONMENT VARIABLES. Foundation has no supported way to set one for
// the current process, so the ts/go/js suites' `env` chains become `memory`
// chains and custom Provider objects here. The rule under test - the chain
// answers when the option does not - is identical either way.

import Foundation
import XCTest

@testable import ProjectNameSdk
import Sekreto
import struct VoxgigPlugin.Definition

// Where the credential travels, as the scheme places it, and under the
// DEFAULT client's auth.name, a header's lower-cased. Read from a default
// client because a test's auth switched off leaves no name to read.
let secretsCredIn: String = {
  let place = secretsScheme.flatMap { gp(gp($0, "auth"), "in").asString } ?? ""
  return "" == place ? "header" : place
}()

let secretsCredName: String = {
  let name = gp(gp(defaultOptions(), "auth"), "name").asString ?? ""
  return "" == name ? "authorization" : "header" == secretsCredIn ? name.lowercased() : name
}()

// The credential a request carries where the scheme places it. Two copies
// read as both, joined, so a request still holding the refused one fails.
func secretsPlaced(_ url: String, _ headers: VMap?) -> String? {
  var found: [String] = []
  if "query" == secretsCredIn {
    let query = url.firstIndex(of: "?").map { String(url[url.index(after: $0)...]) } ?? ""
    for pair in query.split(separator: "&", omittingEmptySubsequences: false) {
      let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      if secretsCredName == String(kv[0]).removingPercentEncoding {
        let raw = 1 < kv.count ? String(kv[1]) : ""
        found.append(raw.removingPercentEncoding ?? raw)
      }
    }
  } else if "cookie" == secretsCredIn {
    for piece in (gp(headers, "cookie").asString ?? "").split(separator: ";") {
      let kv = piece.trimmingCharacters(in: .whitespaces)
        .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      if secretsCredName == String(kv[0]) {
        found.append(1 < kv.count ? String(kv[1]) : "")
      }
    }
  } else {
    for (k, v) in headers?.entries ?? [:] where k.lowercased() == secretsCredName {
      found.append(v.asString ?? stringify(v))
    }
  }
  return found.isEmpty ? nil : found.joined(separator: ", ")
}

func secretsCredentialOf(_ fetchdef: VMap) -> String? {
  return secretsPlaced(gp(fetchdef, "url").asString ?? "", gp(fetchdef, "headers").asMap)
}

// The form prepareAuth writes, from the DEFAULT client's auth: under Basic the
// token is the key half of the encoded pair, and a prefix is space-joined.
// The query and the cookie take the key as it is.
let secretsCredForm: (prefix: String, basic: Bool) = {
  let auth = "header" == secretsCredIn ? gp(defaultOptions(), "auth") : Value.noval
  return (gp(auth, "prefix").asString ?? "", "basic" == secretsScheme.flatMap { gp($0, "kind").asString })
}()

// Where the API's scheme signs, each client is pinned to one placing a key.
private func keyed(_ opts: VMap = VMap()) -> VMap { SdkRunner.keyed(opts) ?? opts }

// The scheme a default client places its credential with. Its credential slot
// names the option, and the secret the chain is asked for.
private let secretsScheme: Value? = SdkRunner.schemeOf(keyed())
private let secretsKey: String = SdkRunner.slotIds(secretsScheme).first ?? "apikey"
// That secret as a memory or env provider names it.
private let secretsKeyEnv: String = secretsKey.split(separator: ".").joined(separator: "_").uppercased()

// The options giving the scheme its credential, and Basic its password.
private func cred(_ value: Value, _ pass: Value = .noval) -> VMap {
  SdkRunner.credential(value, pass, secretsScheme)
}

// Options with the feature off, whatever the project's model says.
private func inactive(_ opts: VMap = VMap()) -> VMap {
  opts.entries["feature"] = .map(vm(("secrets", .map(vm(("active", .bool(false)))))))
  return opts
}

// Every operation these tests call, named so that a project narrowing the
// default set still reaches the raw-path cases.
private var everyOp: Value {
  .map(vm(("op", .list(["create", "update", "patch", "load", "list", "remove", "command", "direct", "graphql"]
    .map { Value.string($0) }))))
}

private var authOff: Value { .map(vm(("active", .bool(false)))) }

private func defaultOptions() -> VMap {
  SdkRunner.atHome(try! ProjectNameSDK.testSDK(nil, SdkRunner.atPath(keyed())).options())
}

// -------------------------------------------------------------------
// The recording transport: system.fetch for a LIVE client, scripting one
// status per API call (the last repeating) and a token endpoint for the
// exchange tests.

final class SecretsWire {
  struct Call {
    let url: String
    let auth: String
    let hasAuth: Bool
    let body: String
    let redirect: String
    var values: String = ""
    var ctype: String = ""
    var authz: String = ""
    // The headers as sent: a retry rewrites the request's own map.
    var headers: VMap = VMap()
  }

  private let lock = NSLock()
  private var recorded: [Call] = []

  var apistatus: [Int] = [200]
  var tokens: [String] = ["ACCESS01", "ACCESS02", "ACCESS03"]
  var tokenpath = "auth/token"
  var respfield = "access_token"

  // A token endpoint that starts refusing after `tokenok` successful
  // refreshes (0 refuses the first).
  var tokenok = Int.max

  // The expires_in each token answer states, when set.
  var expires: Int?

  // Fields each token answer holds beside the token; and the one refresh
  // token taken, each answer giving the next.
  var beside = VMap()
  var takes: String?

  private var issued = 0
  private var apicalls = 0

  // A `SystemFetch`-typed closure: that is the shape utility/Fetcher.swift
  // casts `system.fetch` to, and a closure stored under any other type
  // would be silently refused as "not a valid function".
  lazy var fetch: SystemFetch = { [unowned self] url, fetchdef in
    self.serve(url, fetchdef)
  }

  private func serve(_ url: String, _ fetchdef: VMap) -> Value {
    lock.lock()
    defer { lock.unlock() }

    // The credential is SNAPSHOT here, not referenced: the retry path
    // rewrites the same headers map in place, so a stored reference would
    // make every earlier record show the newest token.
    let placed = secretsPlaced(url, gp(fetchdef, "headers").asMap)
    let auth = placed ?? ""
    let hasAuth = nil != placed
    var values: [String] = []
    if let headers = gp(fetchdef, "headers").asMap {
      for (_, v) in headers.entries {
        values.append(v.asString ?? stringify(v))
      }
    }
    let body = gp(fetchdef, "body").asString ?? ""
    let redirect = gp(fetchdef, "redirect").asString ?? ""
    let headers = gp(fetchdef, "headers")
    recorded.append(Call(url: url, auth: auth, hasAuth: hasAuth, body: body, redirect: redirect,
                         values: values.joined(separator: "\n"),
                         ctype: gp(headers, "content-type").asString ?? "",
                         authz: gp(headers, "authorization").asString ?? "",
                         headers: VMap(headers.asMap?.entries ?? [:])))

    if url.hasSuffix("/" + tokenpath) {
      if issued >= tokenok {
        issued += 1
        return SecretsWire.response(500, vm(("error", .string("nope"))))
      }
      let token = tokens[min(issued, tokens.count - 1)]
      issued += 1
      let answer = vm((respfield, .string(token)))
      if let seconds = expires {
        answer.entries["expires_in"] = .int(Int64(seconds))
      }
      for (k, v) in beside.entries {
        answer.entries[k] = v
      }
      if let taken = takes {
        guard taken == SecretsWire.field(body, "refresh_token") else {
          return SecretsWire.response(401, VMap())
        }
        takes = "ROTATED0\(issued)"
        answer.entries["refresh_token"] = .string("ROTATED0\(issued)")
      }
      return SecretsWire.response(200, answer)
    }

    let status = apistatus[min(apicalls, apistatus.count - 1)]
    apicalls += 1
    return SecretsWire.response(status, vm(("ok", .bool(status < 400))))
  }

  static func response(_ status: Int, _ payload: VMap) -> Value {
    let captured: Value = .map(payload)
    return .map(vm(
      ("status", .int(Int64(status))),
      ("statusText", .string(status < 400 ? "OK" : "ERR")),
      ("headers", .map(VMap())),
      ("json", .nat({ () -> Value in captured } as NativeCall0))))
  }

  private static func field(_ body: String, _ name: String) -> String? {
    return (try? JSON.parse(body)).flatMap { gp($0, name).asString }
  }

  func calls() -> [Call] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  // The recorded calls that did NOT go to the token endpoint.
  func api() -> [Call] {
    return calls().filter { !$0.url.hasSuffix("/" + tokenpath) }
  }

  func token() -> [Call] {
    return calls().filter { $0.url.hasSuffix("/" + tokenpath) }
  }

  // What each token request held under a name.
  func sent(_ name: String) -> [String?] {
    return token().map { SecretsWire.field($0.body, name) }
  }

  // What went out, for a message that names the leak rather than counting it.
  func wire() -> String {
    return calls().map { $0.url + " auth=" + $0.auth }.joined(separator: ", ")
  }
}

// A sekreto Provider built in code.
final class SecretsProbeProvider: Provider {
  private let onlookup: (String) throws -> String?
  private let label: String

  init(_ label: String = "custom:test", _ onlookup: @escaping (String) throws -> String?) {
    self.label = label
    self.onlookup = onlookup
  }

  func lookup(_ name: String) throws -> String? {
    return try onlookup(name)
  }

  func describe() -> String {
    return label
  }
}

// A provider's own failure - carries only its message, so that message is
// the one thing a refusal can be matched on.
struct SecretsProbeError: Error, CustomStringConvertible {
  let message: String
  init(_ message: String) { self.message = message }
  var description: String { message }
}

final class SecretsFeatureTest: XCTestCase {

  static let BASE = "http://secrets.test/api"

  // -------------------------------------------------------------------
  // Support.

  // The header value prepareAuth writes for a token.
  private func credential(_ token: String, _ secret: String = "") -> String {
    let value = secretsCredForm.basic
      ? Data((token + ":" + secret).utf8).base64EncodedString() : token
    return "" == secretsCredForm.prefix ? value : secretsCredForm.prefix + " " + value
  }

  private func credentialIs(_ header: String, _ token: String, _ secret: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(credential(token, secret), header,
      "expected the \(secretsCredIn) \(secretsCredName) to carry \(token)", file: file, line: line)
  }

  private func secretsOf(_ client: ProjectNameSDK) -> SecretsFeature? {
    return client.features.first { $0 is SecretsFeature } as? SecretsFeature
  }

  private func messageOf(_ err: Error?) -> String {
    guard let e = err else { return "" }
    if let pe = e as? ProjectNameError { return pe.message }
    return String(describing: e)
  }

  private func errOf(_ res: VMap) -> Error? {
    return res.entries["err"]?.asNative as? Error
  }

  // Build the client, and ADOPT the feature via `extend` ONLY when the
  // generated Config did not already install it: when this SDK was generated
  // with `secrets` model-active, the ordinary factory path builds the
  // instance, and adding a second via extend would DOUBLE the feature - two
  // transport wraps, two resolutions, and a token refresh the assertions
  // cannot account for.
  private func withSecrets(_ build: (Bool) -> ProjectNameSDK) -> ProjectNameSDK {
    let client = build(false)
    if nil != secretsOf(client) {
      return client
    }
    return build(true)
  }

  // A LIVE client carrying the secrets feature, wired to the recorder.
  //
  // `allow.op` is named explicitly: a project that narrows the default set
  // would otherwise turn the raw-path cases into a false RED (the control
  // leg refused before it reached the transport).
  private func secretsClient(_ w: SecretsWire, _ extra: [(String, Value)],
                             creds: VMap = VMap(), keyed pin: Bool = true) -> ProjectNameSDK {
    return withSecrets { extend in
      let opts = VMap()
      opts.entries["base"] = .string(SecretsFeatureTest.BASE)
      opts.entries["allow"] = everyOp
      opts.entries["system"] = .map(vm(("fetch", .nat(w.fetch))))
      for (k, v) in creds.entries {
        SdkRunner.place(opts, k, v)
      }
      for (k, v) in extra {
        opts.entries[k] = v
      }
      if extend {
        opts.entries["extend"] = .list([.nat(SecretsFeature())])
      }
      return try! SdkRunner.extendedClient(pin ? keyed(opts) : opts)
    }
  }

  // The feature options block: one provider (a live Provider object, or a
  // declarative spec / plain map), plus any extra feature options.
  private func chainOpts(_ provider: Value, _ extra: [(String, Value)] = []) -> Value {
    let fopts = VMap()
    fopts.entries["active"] = .bool(true)
    fopts.entries["providers"] = .list([provider])
    for (k, v) in extra {
      fopts.entries[k] = v
    }
    return .map(vm(("secrets", .map(fopts))))
  }

  private func working(_ value: String) -> Value {
    return .nat(SecretsProbeProvider("working:test") { name in
      secretsKey == name ? value : nil
    })
  }

  private var broken: Value {
    return .nat(SecretsProbeProvider("broken:test") { _ in
      throw SecretsProbeError("vault unreachable")
    })
  }

  private func memorySpec(_ key: String, _ value: String) -> Value {
    return .map(vm(("kind", .string("memory")), ("values", .map(vm((key, .string(value)))))))
  }

  // -------------------------------------------------------------------
  // Driving real entity operations - which is what runs the whole pipeline
  // and reaches the transport. The calls are read off the generated CONFIG
  // rather than named, because this file is a TEMPLATE and no project's
  // entity names are known here. An op may fail BEFORE the transport, which
  // is why several may need driving.

  // Drives ops until `stop` reports the observable state a test waits for,
  // and returns the last error an op raised (the operation's own outcome is
  // otherwise irrelevant: no seeded data, a scripted response). `stop` is
  // handed that last error too, so a fail-closed case can stop on EITHER
  // outcome - the refusal it wants, or a request going out, which is the
  // failure it exists to catch; stopping only on the refusal would report
  // "nothing to assert on" for the leak.
  private func driveEntityOpUntil(_ client: ProjectNameSDK, _ what: String,
                                  _ stop: (Error?) -> Bool) throws -> Error? {
    let calls = try SdkRunner.calls(client)
    if calls.isEmpty {
      throw XCTSkip(SdkRunner.UNCALLED)
    }
    var last: Error? = nil

    for call in calls {
      do {
        let out = try call()
        if let m = out.asMap, let e = m.entries["err"]?.asNative as? Error {
          last = e
        }
      } catch {
        last = error
      }
      if stop(last) {
        return last
      }
    }

    XCTFail("no entity operation \(what) - nothing to assert on")
    return last
  }

  @discardableResult
  private func driveEntityOp(_ client: ProjectNameSDK, _ w: SecretsWire) throws -> Error? {
    let before = w.api().count
    return try driveEntityOpUntil(client, "reached the transport") { _ in before < w.api().count }
  }

  // Read from the config, never from a probe: an SDK whose config declares no
  // auth places no credential, and these tests assert on the one it places.
  // The auth-off test asserts it places none.
  override func setUpWithError() throws {
    try super.setUpWithError()
    guard nil != SdkRunner.atHome(gp(SdkConfig.sharedConfig(), "options").asMap).entries["auth"]
      || name.contains("testAuthOff") else {
      throw XCTSkip("this SDK's config declares no auth, so it places no credential")
    }
    guard nil != SdkRunner.keyed(nil) || name.contains("testAuthOff") else {
      throw XCTSkip(SdkRunner.UNKEYED)
    }
  }

  // ===================================================================
  // The feature-inactive baseline: bit-identical behaviour.

  func testInactiveApikeyOptionBehavesExactlyAsBefore() throws {
    let client = try ProjectNameSDK.testSDK(nil,
      SdkRunner.atPath(keyed(inactive(cred(.string("OPTKEY01"))))))
    let fetchdef = try client.prepare(vm(("path", .string("/"))))
    credentialIs(secretsCredentialOf(fetchdef) ?? "", "OPTKEY01")

    XCTAssertNil(secretsOf(client),
      "the feature is switched off: it must not be installed")
  }

  func testInactiveNoApikeyMeansNoCredentialHeader() throws {
    let client = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(keyed(inactive())))
    let fetchdef = try client.prepare(vm(("path", .string("/"))))
    let found = secretsCredentialOf(fetchdef)
    XCTAssertNil(found, "unexpected \(secretsCredIn) \(secretsCredName): \(found ?? "")")
  }

  // ===================================================================
  // Active: the provider chain, driven through real entity operations.

  func testApikeyOptionStillWinsOverTheChain() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working("CHAINKEY01"))),
    ], creds: cred(.string("OPTKEY01")))

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "OPTKEY01")

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    guard let sf = secretsOf(client) else {
      return XCTFail("the extend seam did not install the feature")
    }
    XCTAssertEqual("OPTKEY01", try sf.sekreto()!.getfrom("options", secretsKey))
  }

  func testAnOmittedApikeyDefersToTheChainAtTheTransportSeam() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working("CHAINKEY02"))),
    ])

    // Before any op, nothing has been resolved.
    XCTAssertEqual("", secretsOf(client)!.credential(),
      "the chain was consulted before any operation")

    try driveEntityOp(client, w)

    // Resolution happens AT THE TRANSPORT - the one seam every wire path
    // crosses - so the credential is ON THE WIRE, not merely resolved.
    credentialIs(w.api()[0].auth, "CHAINKEY02")
    XCTAssertEqual("CHAINKEY02", secretsOf(client)!.credential())

    // And the shared options map stays FROZEN: prepareAuth clones it on
    // every request, so a feature writing to it would race every concurrent
    // operation.
    XCTAssertEqual("", optionWalk(.map(client.options()), SdkRunner.pathOf(secretsKey)).asString ?? "",
      "the options map must stay unwritten after construction")
  }

  func testAnExplicitlyEmptyApikeyAlsoDefersToTheChain() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working("CHAINKEY03"))),
    ], creds: cred(.string("")))

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "CHAINKEY03")
  }

  func testAResolvedKeyIsPlacedAsPrepareAuthPlacesItTheSecretKept() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working("CHAINKEY05"))),
    ], creds: cred(.noval, .string("PASS01")))

    try driveEntityOp(client, w)
    XCTAssertFalse(w.api().isEmpty, "no request reached the wire")
    if !w.api().isEmpty {
      credentialIs(w.api()[0].auth, "CHAINKEY05", "PASS01")
    }
  }

  func testCustomProviderObjectsAreAcceptedVerbatim() throws {
    let asklock = NSLock()
    var asked: [String] = []
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.nat(SecretsProbeProvider { name in
        asklock.lock()
        asked.append(name)
        asklock.unlock()
        return secretsKey == name ? "CUSTOM01" : nil
      }))),
    ])

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "CUSTOM01")
    XCTAssertEqual(SdkRunner.slotIds(secretsScheme), asked,
      "the custom provider was asked for each record of the set, by its id")
  }

  func testTypedProviderSpecsAreAcceptedVerbatim() throws {
    // The typed arm of the providers list: a ProviderSpec built in code
    // joins the chain without going through `specof`.
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.nat(ProviderSpec(
        kind: "memory",
        values: Ordered<String>([(secretsKeyEnv, "SPECKEY01")]))))),
    ])

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "SPECKEY01")
  }

  func testDeclarativeMemorySpecsAreAcceptedAsMaps() throws {
    // A chain given as plain maps (the shape a config file produces) is
    // turned into ProviderSpecs by sekreto's own `specof`.
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(memorySpec(secretsKeyEnv, "MAPKEY01"))),
    ])

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "MAPKEY01")
  }

  func testAMissEverywhereLeavesTheHeaderOff() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.nat(SecretsProbeProvider("empty:test") { _ in nil }))),
    ])

    try driveEntityOp(client, w)

    // A MISS falls through to an unauthenticated request - and leaves the
    // header ABSENT rather than empty, which is what prepareAuth does.
    XCTAssertFalse(w.api()[0].hasAuth,
      "a chain MISS must leave the header off, got \"\(w.api()[0].auth)\"")
  }

  func testSwitchingAuthOffSuppressesTheCredentialChainOrNoChain() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("auth", authOff),
      ("feature", chainOpts(working("CHAINKEY04"))),
    ], creds: cred(.string("OPTKEY01")))

    try driveEntityOp(client, w)

    // Nothing on the wire, even though the chain would have resolved AND an
    // explicit credential was given.
    XCTAssertFalse(w.api()[0].hasAuth,
      "auth switched off must suppress the credential, got \"\(w.api()[0].auth)\"")

    // The switch survives option validation.
    XCTAssertEqual(Value.bool(false), optionWalk(.map(client.options()), SdkRunner.pathOf("auth.active")),
      "auth.active must stay false")
  }

  func testSecretNameIsConfigurable() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(memorySpec("API_TOKEN", "TOKKEY01"),
        [("name", .string("api.token"))])),
    ])

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "TOKKEY01")
  }

  func testSekretoIsLiveForArbitrarySecretsAndRedaction() throws {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(memorySpec("DB_PASSWORD", "dbpass01"))),
    ])

    let secrets = secretsOf(client)!.sekreto()!
    XCTAssertEqual("dbpass01", try secrets.get("db.password"))
    XCTAssertEqual("the password is [redacted], keep it safe",
      secrets.redact("the password is dbpass01, keep it safe"))
  }

  // THE PROVIDER VOCABULARY IS NON-EMPTY.
  //
  // The model's choice of plugin groups IS the SDK's provider vocabulary:
  // Config emits the selected definitions and the feature hands them to
  // Sekreto, which refuses at CONSTRUCTION any kind it was not given. A
  // feature that dropped them on the floor would carry every selected plugin
  // FILE and refuse every one of their kinds at runtime, while every test
  // using only built-in kinds stayed green.
  //
  // Conditional on this project selecting a group at all.
  func testASelectedPluginKindIsInTheSdkVocabulary() throws {
    let plugins = SdkConfig.featurePlugins("secrets")
    if plugins.isEmpty {
      return
    }

    // The memory store holds every record the set asks for, so the chain
    // answers from it and the vault is never asked.
    let ids: [String] = [secretsKey] + Array(SdkRunner.slotIds(secretsScheme).dropFirst())
    let held = VMap()
    for (i, id) in ids.enumerated() {
      held.entries[id.split(separator: ".").joined(separator: "_").uppercased()] = .string("VOCAB0\(i + 1)")
    }
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.map(vm(("kind", .string("memory")), ("values", .map(held)))))),
    ])

    let catalog = secretsOf(client)!.sekreto()!.catalog
    for d in plugins {
      guard let def = d as? Definition else {
        return XCTFail("a selected plugin definition is not a Definition: \(d)")
      }
      XCTAssertTrue(catalog.has(def.name),
        "the model selected plugin kind '\(def.name)' but the feature's Sekreto "
          + "does not know it - the definitions never reached the chain")
    }

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "VOCAB01", 1 < ids.count ? "VOCAB02" : "")
  }

  // ===================================================================
  // FAIL CLOSED. sekreto's miss-vs-error invariant: a MISS falls through, an
  // ERROR does not. A broken vault must never degrade into an
  // unauthenticated request.

  func testAProviderErrorFailsTheEntityOpAndNothingReachesTheWire() throws {
    // THE RULE, asserted first so a regression reports the leak itself.
    let w = SecretsWire()
    let client = secretsClient(w, [("feature", chainOpts(broken))])

    // Stop on EITHER outcome - the refusal, or a request going out. Stopping
    // on the first op driven would report an op the API does not define
    // (which fails BEFORE the transport) as the provider's refusal.
    let err = try driveEntityOpUntil(client, "refused the operation or sent one") { last in
      0 < w.api().count || messageOf(last).contains("vault unreachable")
    }

    XCTAssertEqual(0, w.api().count,
      "a request must not go out unauthenticated because a provider broke,"
        + " but one reached the transport: " + w.wire())
    XCTAssertNotNil(err, "the operation must fail rather than proceed")
    XCTAssertTrue(messageOf(err).contains("vault unreachable"),
      "the failure must carry the PROVIDER'S own message, got: " + messageOf(err))

    // CONTROL, which makes that zero mean REFUSED rather than UNWIRED: the
    // same construction with a WORKING provider must reach the same
    // transport, once, carrying the credential.
    let control = SecretsWire()
    let ok = secretsClient(control, [("feature", chainOpts(working("RAWKEY01")))])
    try driveEntityOp(ok, control)

    XCTAssertEqual(1, control.api().count,
      "the control operation did not reach system.fetch exactly once, so "
        + "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "RAWKEY01")
  }

  // THE RAW PATHS, which run NO feature hooks at all. If resolution lived in
  // the PreSpec hook these would send an unauthenticated request and never
  // notice; they are covered because the TRANSPORT is where resolution
  // happens.

  func testDirectCarriesTheChainCredentialAndFailsClosed() {
    let w = SecretsWire()
    let client = secretsClient(w, [("feature", chainOpts(working("DIRECTKEY01")))])

    let res = client.direct(vm(("path", .string("/direct-probe"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "direct refused: " + messageOf(errOf(res)))
    XCTAssertEqual(1, w.api().count, "expected one direct call on the wire: " + w.wire())
    credentialIs(w.api()[0].auth, "DIRECTKEY01")

    // And fail-closed holds for raw access too: a broken chain refuses the
    // direct call before anything reaches the wire, IN BAND.
    let brokenw = SecretsWire()
    let bclient = secretsClient(brokenw, [("feature", chainOpts(broken))])

    let bres = bclient.direct(vm(("path", .string("/direct-probe"))))
    XCTAssertEqual(0, brokenw.api().count,
      "a broken chain must not yield a raw request: " + brokenw.wire())
    XCTAssertEqual(.bool(false), bres.entries["ok"], "a broken chain must refuse the raw path")
    XCTAssertTrue(messageOf(errOf(bres)).contains("vault unreachable"),
      "direct must report the PROVIDER'S own refusal, got: " + messageOf(errOf(bres)))
  }

  func testGraphqlCarriesTheChainCredentialAndFailsClosed() {
    let w = SecretsWire()
    let client = secretsClient(w, [("feature", chainOpts(working("GQLKEY01")))])

    let res = client.graphql("{ thing }", nil, nil)
    XCTAssertEqual(.bool(true), res.entries["ok"], "graphql refused: " + messageOf(errOf(res)))
    XCTAssertEqual(1, w.api().count, "expected one graphql call on the wire: " + w.wire())
    credentialIs(w.api()[0].auth, "GQLKEY01")

    let brokenw = SecretsWire()
    let bclient = secretsClient(brokenw, [("feature", chainOpts(broken))])

    let bres = bclient.graphql("{ thing }", nil, nil)
    XCTAssertEqual(0, brokenw.api().count,
      "a broken chain must not yield a graphql request: " + brokenw.wire())
    XCTAssertEqual(.bool(false), bres.entries["ok"], "a broken chain must refuse graphql")
    XCTAssertTrue(messageOf(errOf(bres)).contains("vault unreachable"),
      "graphql must report the PROVIDER'S own refusal, got: " + messageOf(errOf(bres)))
  }

  // ===================================================================
  // FAIL CLOSED ON A CONSTRUCTION FAILURE. The chain a project configures
  // can be wrong before a single lookup happens, and initFeature cannot
  // fail the client construction the way ts's throwing init does - so it
  // HOLDS the error (`initerr`) and the transport gate refuses to send.
  //
  // The entry pinned here is one the constructor refuses but init used to
  // never SHOW it: a bare kind name where a spec belongs. A loop over the
  // providers list with arms for a Provider, a ProviderSpec and a map, and
  // no `else`, silently DROPPED the entry - the chain got SHORTER rather
  // than broken, and every request went out unauthenticated while the gate
  // had nothing to refuse. That is fail-open by omission, and it survives
  // every other case in this file because each of them configures the
  // chain correctly.
  //
  // Three cases for the three wire paths - the entity pipeline, direct()
  // and graphql() - each with its own CONTROL leg through the SAME live
  // transport, so a zero means REFUSED and not UNWIRED. The refusal is
  // matched on sekreto's OWN message, so an unrelated failure cannot stand
  // in for it.

  // A kind NAME where a provider or spec belongs - the natural slip for a
  // reader of the ts docs.
  private let MALFORMED: Value = .string("hashicorp")
  private let NOTAPROVIDER = "not a provider or a provider spec"

  func testAMalformedProviderEntryFailsTheEntityOpAndNothingReachesTheWire() throws {
    // CONTROL FIRST, so the zero below is known to be observable at all.
    let control = SecretsWire()
    let ok = secretsClient(control, [("feature", chainOpts(working("INITKEY01")))])
    try driveEntityOp(ok, control)
    XCTAssertEqual(1, control.api().count,
      "the control operation did not reach system.fetch exactly once, so "
        + "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "INITKEY01")

    // THE RULE.
    let w = SecretsWire()
    let client = secretsClient(w, [("feature", chainOpts(MALFORMED))])

    // The feature must still be INSTALLED: a construction failure that
    // silently uninstalled it would be the same fail-open by another route,
    // with nothing downstream gating anything.
    XCTAssertNotNil(secretsOf(client),
      "the secrets feature must stay installed on a construction failure")

    let err = try driveEntityOpUntil(client, "refused the operation or sent one") { last in
      0 < w.api().count || messageOf(last).contains(NOTAPROVIDER)
    }

    XCTAssertEqual(0, w.api().count,
      "a malformed providers entry was DROPPED and the shortened chain sent "
        + "an UNAUTHENTICATED request: " + w.wire())
    XCTAssertNotNil(err, "the entity op must fail when the chain cannot be built")
    XCTAssertTrue(messageOf(err).contains(NOTAPROVIDER),
      "the refusal must carry sekreto's own message (\(NOTAPROVIDER)), got: " + messageOf(err))
  }

  func testAMalformedProviderEntryFailsDirectRatherThanSending() {
    // CONTROL FIRST.
    let control = SecretsWire()
    let res = secretsClient(control, [("feature", chainOpts(working("INITKEY01")))])
      .direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "the control request failed: " + messageOf(errOf(res)))
    XCTAssertEqual(1, control.api().count,
      "the control request did not reach system.fetch exactly once, so "
        + "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "INITKEY01")

    // THE RULE. direct() runs no feature hook at all, so the ONLY thing
    // that can refuse it is the transport gate.
    let w = SecretsWire()
    let out = secretsClient(w, [("feature", chainOpts(MALFORMED))])
      .direct(vm(("path", .string("/thing"))))

    XCTAssertEqual(0, w.api().count,
      "a malformed providers entry was DROPPED and the shortened chain sent "
        + "an UNAUTHENTICATED direct request: " + w.wire())
    XCTAssertEqual(.bool(false), out.entries["ok"],
      "a chain that could not be built must refuse the raw path fail-closed")
    XCTAssertTrue(messageOf(errOf(out)).contains(NOTAPROVIDER),
      "the refusal must carry sekreto's own message (\(NOTAPROVIDER)), got: " + messageOf(errOf(out)))
  }

  func testAMalformedProviderEntryFailsGraphqlRatherThanSending() {
    // CONTROL FIRST.
    let control = SecretsWire()
    let res = secretsClient(control, [("feature", chainOpts(working("INITKEY01")))])
      .graphql("{ thing }", nil, nil)
    XCTAssertEqual(.bool(true), res.entries["ok"], "the control request failed: " + messageOf(errOf(res)))
    XCTAssertEqual(1, control.api().count,
      "the control request did not reach system.fetch exactly once, so "
        + "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "INITKEY01")

    // THE RULE.
    let w = SecretsWire()
    let out = secretsClient(w, [("feature", chainOpts(MALFORMED))])
      .graphql("{ thing }", nil, nil)

    XCTAssertEqual(0, w.api().count,
      "a malformed providers entry was DROPPED and the shortened chain sent "
        + "an UNAUTHENTICATED graphql request: " + w.wire())
    XCTAssertEqual(.bool(false), out.entries["ok"],
      "a chain that could not be built must refuse graphql fail-closed")
    XCTAssertTrue(messageOf(errOf(out)).contains(NOTAPROVIDER),
      "the refusal must carry sekreto's own message (\(NOTAPROVIDER)), got: " + messageOf(errOf(out)))
  }

  // A chain Sekreto's OWN constructor refuses (an unknown kind). This is
  // the case that pins WRAP FIRST, BUILD SECOND: with the wrap installed
  // after the constructor, a throw there would return before the wrap and
  // the held error would be dead code - a misconfigured chain sending
  // ordinary unauthenticated requests, exactly what java shipped.
  func testAChainTheConstructorRefusesFailsClosed() {
    // CONTROL FIRST.
    let control = SecretsWire()
    let res = secretsClient(control, [("feature", chainOpts(working("INITKEY02")))])
      .direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "the control request failed: " + messageOf(errOf(res)))
    XCTAssertEqual(1, control.api().count,
      "the control request did not reach system.fetch exactly once: " + control.wire())

    // THE RULE.
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.map(vm(("kind", .string("nosuchkind")))))),
    ])
    XCTAssertNotNil(secretsOf(client), "the feature must stay installed on a construction failure")
    XCTAssertNil(secretsOf(client)!.sekreto(), "a refused chain must not yield a Sekreto")

    let out = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(0, w.api().count,
      "a chain the constructor refused sent an UNAUTHENTICATED request: " + w.wire())
    XCTAssertEqual(.bool(false), out.entries["ok"], "a refused chain must refuse the raw path")
    XCTAssertTrue(messageOf(errOf(out)).contains("unknown provider kind: nosuchkind"),
      "the refusal must carry sekreto's own message, got: " + messageOf(errOf(out)))
  }

  func testAProviderRecoversAfterATransientFailure() throws {
    let countlock = NSLock()
    var calls = 0
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.nat(SecretsProbeProvider("flaky:test") { name in
        countlock.lock()
        calls += 1
        let n = calls
        countlock.unlock()
        if 1 == n {
          throw SecretsProbeError("vault unreachable")
        }
        return secretsKey == name ? "RECOVERED01" : nil
      }))),
    ])

    // A failed resolution is never cached, so the second op asks the chain
    // again and succeeds. Holding the failure would mean a transient vault
    // outage poisoned the client permanently.
    _ = try driveEntityOpUntil(client, "consulted the chain") { _ in 0 < calls }
    XCTAssertEqual(0, w.api().count, "the first op must not reach the wire")

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "RECOVERED01")
  }

  func testUncachedMissRetractsTheCredential() throws {
    let havelock = NSLock()
    var have = true
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.nat(SecretsProbeProvider("revocable:test") { name in
        havelock.lock()
        defer { havelock.unlock() }
        return have && secretsKey == name ? "REVOCABLE01" : nil
      }), [("cache", .bool(false))])),
    ])

    try driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "REVOCABLE01")

    havelock.lock()
    have = false
    havelock.unlock()

    try driveEntityOp(client, w)
    let last = w.api().last!
    XCTAssertFalse(last.hasAuth && "" != last.auth,
      "after the chain reports a miss the retracted credential must not go "
        + "out; the wire saw \"" + last.auth + "\"")
  }

  // Concurrent operations share ONE resolution: the first caller asks the
  // chain, the rest wait on it, and every request goes out carrying the
  // credential. A per-request lookup would hit a vault N times for N
  // simultaneous first requests.
  func testConcurrentFirstRequestsShareOneResolution() {
    let countlock = NSLock()
    var lookups = 0
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(.nat(SecretsProbeProvider("slow:test") { name in
        guard secretsKey == name else {
          return nil
        }
        countlock.lock()
        lookups += 1
        countlock.unlock()
        Thread.sleep(forTimeInterval: 0.05)
        return "SHARED01"
      }))),
    ])

    let n = 8
    DispatchQueue.concurrentPerform(iterations: n) { _ in
      _ = client.direct(vm(("path", .string("/shared"))))
    }

    XCTAssertEqual(n, w.api().count, "every concurrent request must reach the wire: " + w.wire())
    for call in w.api() {
      credentialIs(call.auth, "SHARED01")
    }
    XCTAssertEqual(1, lookups,
      "\(n) concurrent first requests must share ONE resolution, the chain was asked \(lookups) times")
  }

  // ===================================================================
  // THE EXCHANGE. What the chain resolves is a REFRESH token; the feature
  // refreshes an ACCESS token from the token endpoint and that is what goes on
  // the wire.

  private func exchangeOn(_ extra: [(String, Value)] = []) -> (String, Value) {
    let x = VMap()
    x.entries["active"] = .bool(true)
    x.entries["path"] = .string("auth/token")
    for (k, v) in extra {
      x.entries[k] = v
    }
    return ("exchange", .map(x))
  }

  func testExchangeRefreshesAnAccessTokenWithTheRefreshToken() {
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ])

    let res = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "direct refused: " + messageOf(errOf(res)))

    // One refresh, at the token endpoint under the base, carrying the
    // refresh token in the configured request field.
    XCTAssertEqual(1, w.token().count, "expected one token refresh: " + w.wire())
    XCTAssertEqual(SecretsFeatureTest.BASE + "/auth/token", w.token()[0].url)
    XCTAssertTrue(w.token()[0].body.contains("\"refresh_token\":\"REFRESH01\""),
      "the refresh must carry the refresh token, got body: " + w.token()[0].body)
    XCTAssertEqual("manual", w.token()[0].redirect, "the refresh must follow no redirect")

    // And the API request carries the ACCESS token, never the refresh one.
    XCTAssertEqual(1, w.api().count, "expected one API call: " + w.wire())
    credentialIs(w.api()[0].auth, "ACCESS01")
    XCTAssertEqual("ACCESS01", secretsOf(client)!.credential())
  }

  func testASpentTokenIsRefreshedOnceAndTheRetryCarriesTheNewToken() {
    let w = SecretsWire()
    w.apistatus = [401, 200]
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ])

    let res = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "direct refused: " + messageOf(errOf(res)))

    // Two refreshes (the first, then the refresh), two API calls: the refused
    // one with the first token, the retry with the second.
    XCTAssertEqual(2, w.token().count, "expected the spent token to be refreshed once: " + w.wire())
    XCTAssertEqual(2, w.api().count, "expected the refused request to be retried once: " + w.wire())
    credentialIs(w.api()[0].auth, "ACCESS01")
    credentialIs(w.api()[1].auth, "ACCESS02")
  }

  // A body that is read once goes out again only from a fresh copy; the calls
  // after it carry the renewed token either way.
  func testARefusedStreamGoesOutAgainFromAFreshCopyOrNotAtAll() throws {
    let stream: () -> (() throws -> Data?) = {
      var left: Data? = Data("FILE".utf8)
      return {
        defer { left = nil }
        return left
      }
    }

    // A PUT with the keys given, refused once.
    func sent(_ given: [String: Value]) throws
      -> (client: ProjectNameSDK, wire: SecretsWire, came: String, err: ProjectNameError?)
    {
      let w = SecretsWire()
      w.apistatus = [401, 200]
      var bodies: [String] = []
      let fetch: SystemFetch = { url, fetchdef in
        if !url.hasSuffix("/" + w.tokenpath) {
          var text = nil == fetchdef.entries["body"] ? "none" : ""
          if let read = gp(fetchdef, "body").asNative as? () throws -> Data? {
            while let piece = try? read() {
              text += String(decoding: piece, as: UTF8.self)
            }
          }
          bodies.append(text)
        }
        return w.fetch(url, fetchdef)
      }
      let client = secretsClient(w, [
        ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
        ("system", .map(vm(("fetch", .nat(fetch))))),
      ])
      let utility = client.getUtility()
      let ctx = utility.makeContext(["opname": "direct"], client.getRootCtx())
      let fetchdef = try client.prepare(vm(("path", .string("/thing"))))
      fetchdef.entries["body"] = nil
      fetchdef.entries["method"] = .string("PUT")
      for (k, v) in given {
        fetchdef.entries[k] = v
      }
      var status = ""
      var failed: ProjectNameError?
      do {
        let res = try utility.fetcher(ctx, gp(fetchdef, "url").asString ?? "", fetchdef)
        status = stringify(gp(res, "status"))
      } catch let err as ProjectNameError {
        (status, failed) = (err.code, err)
      }
      return (client, w, "\(status) \(bodies.joined(separator: ",")) \(w.token().count)", failed)
    }

    let whole = try sent(["body": .nat(stream()), "reopen": .nat(stream)])
    XCTAssertEqual("200 FILE,FILE 2", whole.came)
    credentialIs(whole.wire.api()[1].auth, "ACCESS02")

    let once = try sent(["body": .nat(stream())])
    XCTAssertEqual("binary_source_spent FILE 2", once.came)
    XCTAssertTrue(messageOf(once.err).contains("(status 401)"), messageOf(once.err))
    _ = once.client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(2, once.wire.token().count)
    credentialIs(once.wire.api()[1].auth, "ACCESS02")

    XCTAssertEqual("200 none,none 2", try sent([:]).came)
  }

  // A bare request to another origin carries nothing the feature resolves or
  // refreshes, and a refusal from there refreshes nothing.
  func testARefusalFromAnotherOriginRefreshesNoTokenAndCarriesNone() throws {
    let w = SecretsWire()
    w.apistatus = [403, 200, 403]
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"),
        [exchangeOn([("statuses", .list([.int(401), .int(403)]))])])),
    ])

    let res = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "direct refused: " + messageOf(errOf(res)))
    XCTAssertEqual(2, w.token().count, "the API's own refusal refreshes a token: " + w.wire())
    if 2 == w.api().count {
      credentialIs(w.api()[1].auth, "ACCESS02")
    }

    let ctx = client.getUtility().makeContext(["opname": "load"], client.getRootCtx())
    let bare = try bareRequest(ctx, "http://elsewhere.test/denied",
      vm(("headers", .map(vm(("Range", .string("bytes=0-9")))))))

    XCTAssertEqual(403, gp(bare, "status").asInt)
    XCTAssertEqual(2, w.token().count, "another origin's refusal refreshed a token: " + w.wire())
    XCTAssertEqual(3, w.api().count, "another origin's refusal was sent again: " + w.wire())
    if 3 == w.api().count {
      let sent = w.api()[2]
      XCTAssertFalse(sent.hasAuth, "a credential went to another origin: " + w.wire())
      XCTAssertEqual("bytes=0-9", sent.values, "another origin was sent more than was stated")
      for secret in ["REFRESH01", "ACCESS01", "ACCESS02"] {
        XCTAssertFalse(sent.url.contains(secret), secret + " went to another origin")
      }
    }
  }

  func testATokenRefreshedOnARefusalIsPlacedAsPrepareAuthPlacesIt() {
    let w = SecretsWire()
    w.apistatus = [401, 200]
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ], creds: cred(.noval, .string("PASS01")))

    _ = client.direct(vm(("path", .string("/thing"))))

    XCTAssertEqual(2, w.api().count, "expected the refused request to be retried once: " + w.wire())
    if 2 == w.api().count {
      credentialIs(w.api()[0].auth, "ACCESS01", "PASS01")
      credentialIs(w.api()[1].auth, "ACCESS02", "PASS01")
    }
  }

  // A new refresh token an answer gives is the one sent next, until the store
  // changes its own.
  func testANewRefreshTokenAnAnswerGivesIsTheOneSentNextUntilTheStoreChangesItsOwn() {
    var seen = (held: 0, uncached: 0, changed: 0, kept: 0)
    for cache in [true, false] {
      var stored = "REFRESH01"
      let w = SecretsWire()
      w.apistatus = [401, 200, 401, 200, 401, 200]
      w.takes = stored
      let client = secretsClient(w, [
        ("feature", chainOpts(.nat(SecretsProbeProvider("store:test") { name in
          secretsKey == name ? stored : nil
        }), [("cache", .bool(cache)), exchangeOn()])),
      ])

      for path in ["/one", "/two"] {
        let res = client.direct(vm(("path", .string(path))))
        XCTAssertEqual(.bool(true), res.entries["ok"], "\(path), cache \(cache): " + messageOf(errOf(res)))
      }
      let sent = w.sent("refresh_token")
      XCTAssertEqual(["REFRESH01", "ROTATED01", "ROTATED02"], sent, "cache \(cache)")
      let next = zip(sent.dropFirst(), ["ROTATED01", "ROTATED02"]).filter { $0 == $1 }.count
      if cache {
        seen.held = next
      } else {
        seen.uncached = next
      }

      let said = client.getUtility().clean(client.getRootCtx(), .string("sent ROTATED01, then ROTATED02"))
      XCTAssertFalse(stringify(said).contains("ROTATED0"),
        "the clean registry lacks a new refresh token: " + stringify(said))

      if !cache {
        stored = "REFRESH02"
        w.takes = stored
        let res = client.direct(vm(("path", .string("/three"))))
        XCTAssertEqual(.bool(true), res.entries["ok"], "a changed store: " + messageOf(errOf(res)))
        XCTAssertEqual(stored, w.sent("refresh_token").last, "a changed store: sent \(w.sent("refresh_token"))")
        seen.changed = stored == w.sent("refresh_token").last ? 1 : 0
      }
    }

    // What each kind of request sends next, by what the answer holds.
    let kinds: [(request: String, beside: VMap, next: String)] = [
      ("refresh", vm(("refresh", .string("NEXT01"))), "NEXT01"),
      ("refreshToken", vm(("refreshToken", .string("NEXT01")), ("refresh_token", .string("OTHER01"))), "NEXT01"),
      ("refreshToken", vm(("refresh_token", .string("NEXT01"))), "NEXT01"),
      ("refresh_token", vm(("refresh_token", .string(""))), "REFRESH01"),
      ("api_key", vm(("api_key", .string("OTHER01")), ("refresh_token", .string("OTHER01"))), "REFRESH01"),
    ]
    for kind in kinds {
      let w = SecretsWire()
      w.apistatus = [401, 200]
      w.beside = kind.beside
      _ = secretsClient(w, [
        ("feature", chainOpts(working("REFRESH01"), [exchangeOn([("request", .string(kind.request))])])),
      ]).direct(vm(("path", .string("/thing"))))
      let sent = w.sent(kind.request)
      XCTAssertEqual(["REFRESH01", kind.next], sent, "\(kind.request) answered \(stringify(.map(kind.beside)))")
      seen.kept += "REFRESH01" == kind.next && ["REFRESH01", kind.next] == sent ? 1 : 0
    }

    print("secrets: rotated refresh tokens: sent next \(seen.held) of 2, with cache off \(seen.uncached) of 2, "
      + "a changed store's \(seen.changed) of 1, another kind's kept \(seen.kept) of 2")
  }

  // Whichever scheme the client chose, the re-placed token is what
  // prepareAuth places with it as the credential.
  func testATokenRefreshedOnARefusalIsRePlacedAsPrepareAuthPlacesItForTheSameOptions() throws {
    let schemes = gp(SdkConfig.sharedConfig(), "schemes").asList?.items ?? []
    let placement = { (scheme: Value?) -> String in
      let at = scheme.flatMap { gp(gp($0, "auth"), "in").asString } ?? ""
      return at.isEmpty ? "header" : at
    }
    var auths: [VMap] = [VMap()]
    for scheme in schemes where "" != (gp(scheme, "name").asString ?? "") && scheme != secretsScheme &&
      SdkRunner.PLACING.contains(gp(scheme, "kind").asString ?? "") && placement(scheme) == placement(schemes.first) {
      auths.append(vm(("scheme", gp(scheme, "name"))))
    }
    for auth in auths {
      let chosen = SdkRunner.schemeNamed(auth.entries["scheme"]) ?? secretsScheme
      let w = SecretsWire()
      w.apistatus = [401, 200]
      // A set of one scheme asks the chain for its refresh token by the
      // feature's name, whichever scheme it is.
      _ = secretsClient(w, [
        ("auth", .map(auth)),
        ("feature", chainOpts(memorySpec("REFRESH_TOKEN", "REFRESH01"),
          [("name", .string("refresh_token")), exchangeOn()])),
      ], creds: SdkRunner.credential(.noval, .string("PASS01"), chosen)).direct(vm(("path", .string("/thing"))))

      let opts = SdkRunner.credential(.string("ACCESS02"), .string("PASS01"), chosen)
      SdkRunner.place(opts, "auth", .map(auth))
      let fetchdef = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(keyed(opts)))
        .prepare(vm(("path", .string("/"))))
      let want = secretsCredentialOf(fetchdef) ?? ""

      XCTAssertEqual(2, w.api().count, "expected the refused request to be retried once: " + w.wire())
      if 2 == w.api().count {
        XCTAssertEqual(want, w.api()[1].auth,
          "auth \(stringify(.map(auth))): the re-placed token differs from prepareAuth's")
      }
    }
    print("secrets: re-placed \(auths.count) refreshed token(s) in the \(secretsCredIn) as prepareAuth places one")
  }

  // The refresh grant renews a token past its expires_in before it is sent,
  // as the client grant does, and keeps one still in its life.
  func testATokenPastItsExpiresInIsRenewedBeforeItIsSent() {
    var w = SecretsWire()
    w.expires = 3600
    var client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ])
    _ = client.direct(vm(("path", .string("/one"))))
    _ = client.direct(vm(("path", .string("/two"))))
    XCTAssertEqual(1, w.token().count, "a token still in its life was refreshed: " + w.wire())

    w = SecretsWire()
    w.expires = 1
    client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ])
    _ = client.direct(vm(("path", .string("/one"))))
    let before = w.token().count
    Thread.sleep(forTimeInterval: 1.1)
    _ = client.direct(vm(("path", .string("/two"))))
    let renewed = w.token().count - before
    XCTAssertTrue(0 < renewed, "an expired token went out instead of a new one: " + w.wire())
    for call in w.token() {
      XCTAssertTrue(call.body.contains("\"refresh_token\":\"REFRESH01\""),
        "the renewal must carry the refresh token, got body: " + call.body)
    }
    XCTAssertEqual(2, w.api().count, "the renewal waited for a refusal: " + w.wire())
    if 2 == w.api().count {
      credentialIs(w.api()[1].auth, "ACCESS0\(w.token().count)")
    }
    print("secrets: refresh grant renewed \(renewed) token(s) on expiry")
  }

  // exchange.url is the token endpoint and path is not read, and a client
  // cannot be built with a url that is not absolute http(s).
  func testTheExchangeUrlIsTheTokenEndpointAndOneNotAbsoluteHttpIsRefused() {
    let url = "https://auth.example.com/auth/token"
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"),
        [exchangeOn([("url", .string(url)), ("path", .string("not/here"))])])),
    ])
    _ = client.direct(vm(("path", .string("/thing"))))

    XCTAssertEqual([url], w.token().map { $0.url }, "the refresh did not go to exchange.url: " + w.wire())
    XCTAssertEqual(1, w.api().count, "expected one API call: " + w.wire())
    if 1 == w.api().count {
      XCTAssertTrue(w.api()[0].url.hasPrefix(SecretsFeatureTest.BASE + "/"),
        "the API left the base: " + w.api()[0].url)
      credentialIs(w.api()[0].auth, "ACCESS01")
    }

    var refused = 0
    for bad in ["auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
      "auth.example.com/token", "http://?x"] {
      var message = ""
      do {
        _ = try SdkRunner.extendedClient(keyed(vm(("base", .string(SecretsFeatureTest.BASE)),
          ("feature", chainOpts(working("REFRESH01"), [exchangeOn([("url", .string(bad))])])))))
      } catch {
        message = messageOf(error)
      }
      XCTAssertTrue(message.contains("feature.secrets") && message.contains("url:" + bad),
        "exchange.url \(bad) was not refused at construction: " + message)
      refused += 1
    }
    print("secrets: exchange.url refreshed \(w.token().count) token(s) at its endpoint, " +
      "and construction refused \(refused) url(s)")
  }

  func testAnExplicitApikeyIsTheStartingAccessTokenWhenExchanging() {
    // With the exchange on, `apikey` is an access token the caller already
    // holds: it is SPENT first, and the API decides whether it is stale.
    let w = SecretsWire()
    w.apistatus = [401, 200]
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ], creds: cred(.string("STARTACCESS01")))

    let res = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "direct refused: " + messageOf(errOf(res)))

    XCTAssertEqual(2, w.api().count, "expected the stale starting token to be retried: " + w.wire())
    credentialIs(w.api()[0].auth, "STARTACCESS01")
    XCTAssertEqual(1, w.token().count, "nothing should be refreshed until the starting token is refused")
    credentialIs(w.api()[1].auth, "ACCESS01")
  }

  func testAFailedRefreshAnswersWithTheApisOwnRefusal() {
    let w = SecretsWire()
    w.apistatus = [401]
    w.tokenok = 1
    let client = secretsClient(w, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ])

    let res = client.direct(vm(("path", .string("/thing"))))
    // The refresh failed (500 from the token endpoint), so the API's 401 is
    // the answer - not the exchange error, which is a symptom.
    XCTAssertEqual(.bool(false), res.entries["ok"])
    XCTAssertEqual(.int(401), res.entries["status"], "expected the API's own refusal, got: \(stringify(.map(res)))")
    XCTAssertEqual(2, w.token().count, "expected the first refresh and one failed refresh: " + w.wire())
  }

  func testNoRefreshTokenAnywhereFailsClosedWhenExchanging() {
    // CONTROL: the same construction with a refresh token reaches the wire.
    let control = SecretsWire()
    let ok = secretsClient(control, [
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ]).direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), ok.entries["ok"], "the control request failed: " + messageOf(errOf(ok)))
    XCTAssertEqual(1, control.api().count, "the control request did not reach the wire: " + control.wire())

    // THE RULE: no refresh token from the chain, no `refresh` option, no
    // starting `apikey` - there is nothing to refresh with, so the request is
    // refused with the feature's own message rather than sent bare.
    let w = SecretsWire()
    let out = secretsClient(w, [
      ("feature", chainOpts(.nat(SecretsProbeProvider("empty:test") { _ in nil }), [exchangeOn()])),
    ]).direct(vm(("path", .string("/thing"))))

    XCTAssertEqual(0, w.api().count, "a request went out with nothing to authenticate it: " + w.wire())
    XCTAssertEqual(.bool(false), out.entries["ok"])
    XCTAssertTrue(messageOf(errOf(out)).contains("no refresh token"),
      "expected the feature's own refusal, got: " + messageOf(errOf(out)))
  }

  func testExchangeDoesNotRetryADeliberatelyUnauthenticatedRefusal() {
    // Auth switched off sends NO credential; a 401 on such a request is not an
    // expired token and refreshing it would transmit exactly what the caller
    // suppressed.
    let w = SecretsWire()
    w.apistatus = [401]
    let client = secretsClient(w, [
      ("auth", authOff),
      ("feature", chainOpts(working("REFRESH01"), [exchangeOn()])),
    ])

    let res = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(false), res.entries["ok"])
    XCTAssertEqual(1, w.api().count, "a suppressed-auth 401 must not be retried: " + w.wire())
    XCTAssertFalse(w.api()[0].hasAuth, "auth off must keep the header off, got: " + w.api()[0].auth)
    XCTAssertEqual(0, w.token().count,
      "a suppressed-auth request must refresh no token: " + w.wire())
  }

  func testExchangeInTestModeRefreshesNothing() {
    // The test feature replaces the transport; a refresh would be the one
    // HTTP call it could not stop. A deterministic fake token instead.
    let fopts = VMap()
    fopts.entries["active"] = .bool(true)
    fopts.entries["providers"] = .list([working("REFRESH01")])
    fopts.entries["exchange"] = exchangeOn().1
    let opts = VMap()
    opts.entries["base"] = .string(SecretsFeatureTest.BASE)
    opts.entries["allow"] = everyOp
    opts.entries["feature"] = .map(vm(("secrets", .map(fopts))))

    let client = withSecrets { extend in
      let use = clone(.map(opts)).asMap ?? VMap()
      if extend {
        use.entries["extend"] = .list([.nat(SecretsFeature())])
      }
      return try! SdkRunner.extendedClient(keyed(use)) { try ProjectNameSDK.testSDK(nil, $0) }
    }
    XCTAssertEqual("test", client.mode)

    _ = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual("test-access_token", secretsOf(client)!.credential(),
      "test mode must answer with the deterministic fake token")
  }

  func testTheExchangeBodyIsJsonEncoded() throws {
    // A refresh token carrying a quote, a backslash and a newline must
    // arrive as that literal value: the body is ENCODED, never concatenated.
    let nasty = "re\"fresh\\to\nken"
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("feature", chainOpts(working(nasty), [exchangeOn()])),
    ])

    let res = client.direct(vm(("path", .string("/thing"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], "direct refused: " + messageOf(errOf(res)))
    XCTAssertEqual(1, w.token().count, "expected one refresh: " + w.wire())

    let body = try JSON.parse(w.token()[0].body)
    XCTAssertEqual(nasty, gp(body, "refresh_token").asString,
      "the refresh token did not survive the body encoding: " + w.token()[0].body)
  }

  // Real listeners: the origin answers the exchange as `answer` says and
  // records whatever else it gets; the other records everything.
  private final class RedirectOrigins {
    let lock = NSLock()
    var elsewhere: [String] = []
    var followed: [String] = []
    var exchanged = 0
    var answer: (Int, String) = (307, "")
    var origin = ""
    var away = ""
    var base: String { origin + "/api" }
  }

  private func withOrigins(_ run: (RedirectOrigins) -> Void) {
    func listener() -> (Int32, String) {
      // A peer that closes first fails a write, not the process.
      _ = signal(SIGPIPE, SIG_IGN)
      #if os(Linux)
      let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
      #else
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      #endif
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
          #if os(Linux)
          return bind(fd, sa, len)
          #else
          // A bare bind here names an instance method XCTestCase inherits.
          return Darwin.bind(fd, sa, len)
          #endif
        }
      }
      listen(fd, 8)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
      }
      return (fd, "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))")
    }

    let o = RedirectOrigins()
    let (originfd, originbase) = listener()
    let (otherfd, otherbase) = listener()
    o.origin = originbase
    o.away = otherbase + "/api/auth/token"

    for (fd, isorigin) in [(originfd, true), (otherfd, false)] {
      Thread.detachNewThread {
        while true {
          let conn = accept(fd, nil, nil)
          if conn < 0 { return }
          var text = ""
          var buf = [UInt8](repeating: 0, count: 4096)
          while !text.contains("\r\n\r\n") {
            let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
            if got <= 0 { break }
            text += String(decoding: buf[0..<got], as: UTF8.self)
          }
          let parts = text.components(separatedBy: "\r\n\r\n")
          let lines = parts[0].components(separatedBy: "\r\n")
          let first = lines[0].split(separator: " ")
          let method = 0 < first.count ? String(first[0]) : ""
          let target = 1 < first.count ? String(first[1]) : ""
          var length = 0
          for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if String(line[..<colon]).lowercased() == "content-length" {
              length = Int(line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)) ?? 0
            }
          }
          var sent = parts.dropFirst().joined(separator: "\r\n\r\n")
          while sent.utf8.count < length {
            let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
            if got <= 0 { break }
            sent += String(decoding: buf[0..<got], as: UTF8.self)
          }

          var status = "200 X"
          var location = ""
          var reply = ""
          o.lock.lock()
          if target == "/stop" {
          } else if !isorigin {
            o.elsewhere.append(method + " " + target + " " + sent)
            reply = "{\"access_token\":\"ELSEWHERE01\"}"
          } else if target == "/api/auth/token" {
            o.exchanged += 1
            status = "\(o.answer.0) X"
            location = "Location: " + o.answer.1 + "\r\n"
          } else {
            o.followed.append((method + " " + target + " " + sent).trimmingCharacters(in: .whitespaces))
            reply = "{\"access_token\":\"MOVED01\"}"
          }
          o.lock.unlock()

          let out = Array(("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n" + location +
            "Content-Length: \(reply.utf8.count)\r\nConnection: close\r\n\r\n\(reply)").utf8)
          _ = out.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
          close(conn)
          if target == "/stop" { return }
        }
      }
    }
    defer {
      for base in [originbase, otherbase] {
        _ = try? defaultHttpFetch(base + "/stop", vm(("method", .string("GET")), ("headers", .map(VMap()))))
      }
      close(originfd)
      close(otherfd)
    }

    run(o)
  }

  private func redirectClient(_ o: RedirectOrigins, _ redirect: String? = nil) -> ProjectNameSDK {
    return withSecrets { extend in
      // Pinned, since a scheme holding refresh is exchanged where its definition says.
      let xopts = vm(("active", .bool(true)), ("url", .string(o.base + "/auth/token")))
      if let redirect = redirect {
        xopts.entries["redirect"] = .string(redirect)
      }
      let fopts = VMap()
      fopts.entries["active"] = .bool(true)
      fopts.entries["name"] = .string("refresh_token")
      fopts.entries["exchange"] = .map(xopts)
      let opts = VMap()
      opts.entries["base"] = .string(o.base)
      opts.entries["allow"] = everyOp
      opts.entries["refresh"] = .string("REFRESH01")
      opts.entries["feature"] = .map(vm(("secrets", .map(fopts))))
      if extend {
        opts.entries["extend"] = .list([.nat(SecretsFeature())])
      }
      return try! SdkRunner.extendedClient(keyed(opts))
    }
  }

  // Real listeners and the SDK's own raw fetch: a stub follows nothing.
  func testARedirectAnsweringTheExchangeIsAFailureAndNothingFollowsIt() {
    withOrigins { o in
      let base = o.base
      let answers: [(Int, String)] = [(307, o.away), (308, o.away), (302, o.away), (307, "/api/moved/token")]

      var allowed: [String] = []
      var refused = 0

      for next in answers {
        o.lock.lock()
        o.answer = next
        o.lock.unlock()

        let res = redirectClient(o).direct(vm(("path", .string("/thing"))))
        let message = messageOf(errOf(res))

        if message.contains("token exchange failed: \(next.0) from " + base + "/auth/token") {
          refused += 1
        } else {
          allowed.append("\(next.0) to \(next.1): " + message)
        }
      }

      o.lock.lock()
      let reached = o.elsewhere
      let after = o.followed
      o.lock.unlock()

      print("secrets: exchange refused \(refused) redirect(s), \(reached.count + after.count) followed")

      XCTAssertEqual([], reached, "the exchange reached another origin")
      XCTAssertEqual([], after, "a request followed a refused exchange")
      XCTAssertEqual([], allowed, "a redirect was not a failed exchange")
      XCTAssertEqual(answers.count, refused)
    }
  }

  func testWithTheOptionARedirectOnTheExchangesOwnOriginIsFollowedAndNoOther() {
    withOrigins { o in
      let sent = " {\"refresh_token\":\"REFRESH01\"}"
      // Each case: the status, the Location, and the path the exchange is
      // asked again at, or nil where the redirect is refused.
      let cases: [(Int, String, String?)] = [
        (307, "/api/moved/token", "/api/moved/token"),
        (308, o.origin + "/api/moved/token", "/api/moved/token"),
        // A Location of a query alone keeps the path that answered.
        (307, "?step=2", "/api/auth/token?step=2"),
        (307, o.away, nil),
        (302, "/api/moved/token", nil),
        (307, "/api/auth/token", nil),
      ]

      var wrong: [String] = []
      var followed = 0
      var refused = 0
      var looped = 0

      for (status, location, path) in cases {
        o.lock.lock()
        o.answer = (status, location)
        o.followed = []
        o.exchanged = 0
        o.lock.unlock()

        let res = redirectClient(o, "same-origin").direct(vm(("path", .string("/thing"))))
        let message = messageOf(errOf(res))

        o.lock.lock()
        let seen = o.followed
        let exchanged = o.exchanged
        o.lock.unlock()

        let report = "\(status) to \(location): " + message + " [" + seen.joined(separator: " | ") + "]"

        if let path = path {
          let asked = "POST " + path + sent
          if true == res.entries["ok"]?.asBool && 2 == seen.count && asked == seen[0] {
            followed += 1
          } else {
            wrong.append(report)
          }
        } else if seen.isEmpty &&
          message.contains("token exchange failed: \(status) from " + o.base + "/auth/token") {
          refused += 1
        } else {
          wrong.append(report)
        }

        if "/api/auth/token" == location {
          looped = exchanged
        }
      }

      o.lock.lock()
      let reached = o.elsewhere
      o.lock.unlock()

      print("secrets: exchange opt-in followed \(followed) redirect(s) on its own origin, " +
        "refused \(refused), \(reached.count) elsewhere")

      XCTAssertEqual([], reached, "the exchange reached another origin")
      XCTAssertEqual([], wrong)
      XCTAssertEqual(3, followed)
      XCTAssertEqual(3, refused)
      // A redirect to itself stops at the hop limit.
      XCTAssertEqual(6, looped)
    }
  }

  // The answers the exchange and its retry came by, each let go once unless
  // it was read for its token. The direct() answer is let go too: direct()
  // hands on no reader.
  func testAnAnswerTheExchangeOrItsRetryDoesNotHandOnIsLetGoOnce() {
    let retried = SecretsWire()
    retried.apistatus = [401, 200]
    let refused = SecretsWire()
    refused.apistatus = [401]
    refused.tokenok = 1
    let moved = SecretsWire()
    let movedfetch: SystemFetch = { url, fetchdef in
      url.hasSuffix("/auth/token")
        ? .map(vm(("status", .int(307)), ("statusText", .string("Temporary Redirect")),
          ("headers", .map(vm(("location", .string("/api/moved/token")))))))
        : moved.fetch(url.replacingOccurrences(of: "/moved/token", with: "/auth/token"), fetchdef)
    }
    let got = [
      "retried": heldBy(retried.fetch, exchangeOn()),
      "refused": heldBy(refused.fetch, exchangeOn()),
      "moved": heldBy(movedfetch, exchangeOn([("redirect", .string("same-origin"))])),
    ]
    XCTAssertEqual(got, [
      "retried": ["200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0", "200 /thing: 1"],
      "refused": ["200 /auth/token: 0", "401 /thing: 1", "500 /auth/token: 1"],
      "moved": ["307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 1"],
    ])
  }

  // A count of the times one answer is let go.
  private final class LetGo {
    var count = 0
  }

  // Each answer a direct call came by, with the times it was let go. It is
  // named by its path alone, since a query may carry the credential.
  private func heldBy(_ fetch: @escaping SystemFetch, _ exchange: (String, Value)) -> [String] {
    var seen: [(String, LetGo)] = []
    let counting: SystemFetch = { url, fetchdef in
      let res = fetch(url, fetchdef)
      if let m = res.asMap {
        let held = LetGo()
        let cancel: () -> Void = { held.count += 1 }
        m.entries["cancel"] = .nat(cancel)
        let path = String(url.dropFirst(SecretsFeatureTest.BASE.count).prefix(while: { $0 != "?" }))
        seen.append(("\(toInt(gp(m, "status"))) " + path, held))
      }
      return res
    }
    _ = exchangeClient(counting, exchange).direct(vm(("path", .string("/thing"))))
    return seen.map { "\($0.0): \($0.1.count)" }
  }

  // A client whose chain resolves REFRESH01 and whose `exchange` refreshes the
  // token, through `fetch`.
  private func exchangeClient(_ fetch: @escaping SystemFetch, _ exchange: (String, Value)) -> ProjectNameSDK {
    return withSecrets { extend in
      let opts = VMap()
      opts.entries["base"] = .string(SecretsFeatureTest.BASE)
      opts.entries["allow"] = .map(vm(("op", .list([.string("direct")]))))
      // The project may give every client a prefix, which the paths a test names leave out.
      opts.entries["path"] = .map(vm(("prefix", .string(""))))
      opts.entries["system"] = .map(vm(("fetch", .nat(fetch))))
      opts.entries["feature"] = chainOpts(working("REFRESH01"), [exchange])
      if extend {
        opts.entries["extend"] = .list([.nat(SecretsFeature())])
      }
      return try! SdkRunner.extendedClient(keyed(opts))
    }
  }

  // An exchange answer without json() is let go once its token is taken or
  // found missing; one read by its json is not.
  func testAnExchangeAnswerItsJsonDoesNotReadIsLetGoOnceItsTokenTakenOrNot() {
    var got: [String: [Int]] = [:]
    var data: SecretsWire?
    for shape in ["a reader", "data", "read by its json"] {
      let wire = SecretsWire()
      var held: [LetGo] = []
      let fetch: SystemFetch = { url, fetchdef in
        let res = wire.fetch(url, fetchdef)
        guard url.hasSuffix("/auth/token"), let m = res.asMap else { return res }
        let answer = LetGo()
        held.append(answer)
        let cancel: () -> Void = { answer.count += 1 }
        m.entries["cancel"] = .nat(cancel)
        if "a reader" == shape {
          let reader: () throws -> Data? = { nil }
          m.entries["stream"] = .nat(reader)
        }
        if "data" == shape, let jf = m.entries["json"]?.asNative as? NativeCall0 {
          m.entries["body"] = jf()
        }
        if "read by its json" != shape {
          m.entries.removeValue(forKey: "json")
        }
        return res
      }
      _ = exchangeClient(fetch, exchangeOn()).direct(vm(("path", .string("/thing"))))
      got[shape] = held.map { $0.count }
      if "data" == shape {
        data = wire
      }
    }
    credentialIs(data?.api().first?.auth ?? "", "ACCESS01")
    XCTAssertEqual(got, ["a reader": [1], "data": [1], "read by its json": [0]])
  }

  // ===================================================================
  // Off by the config where it declares no auth, else by `auth: null`:
  // either way the feature places no credential, refreshes no token and retries
  // nothing.

  // The client-credentials grant: a form body, the client's own Basic
  // credentials, and the token renewed on a refusal or once its life is spent.
  func testTheClientCredentialsGrant() {
    let clientid = "CLIENT01"
    // Each half is form-encoded before the pair is joined: the colon, the
    // slash and the space must not reach the Basic value as they are.
    let clientsecret = "S3CR:ET/01 x"
    let clientpair = "CLIENT01:S3CR%3AET%2F01+x"
    let grantform = "grant_type=client_credentials"
    let probe = vm(("path", .string("/thing")))
    var refreshed = 0

    // A store of its own, so the options the caller set do not carry the pair.
    let store: Value = .nat(SecretsProbeProvider("client:test") { name in
      "client.id" == name ? clientid : "client.secret" == name ? clientsecret : nil
    })

    // `client` holds the client's own options: its id, secret and scope.
    func grant(_ w: SecretsWire?, _ client: [(String, Value)] = [], _ provider: Value? = nil,
               _ base: String? = nil) -> ProjectNameSDK {
      let feature = chainOpts(provider ?? store, [exchangeOn([("grant", .string("client_credentials"))])])
      var top: [(String, Value)] = [("feature", feature)]
      if !client.isEmpty {
        let copts = VMap()
        for (k, v) in client { copts.entries[k] = v }
        top.append(("client", .map(copts)))
      }
      guard let w = w else {
        let opts = VMap()
        opts.entries["base"] = .string(base ?? SecretsFeatureTest.BASE)
        for (k, v) in top { opts.entries[k] = v }
        return withSecrets { extend in
          if extend {
            opts.entries["extend"] = .list([.nat(SecretsFeature())])
          }
          return try! SdkRunner.extendedClient(keyed(opts))
        }
      }
      return secretsClient(w, top)
    }

    // Every refresh was the grant: this form body, and the client's own
    // Basic credentials.
    func granted(_ w: SecretsWire, _ body: String, _ pair: String, _ what: String) {
      for t in w.token() {
        XCTAssertEqual("application/x-www-form-urlencoded", t.ctype, what + ": form-encoded")
        XCTAssertEqual("Basic " + Data(pair.utf8).base64EncodedString(), t.authz,
          what + ": the client's Basic credentials")
        XCTAssertEqual(body, t.body, what + ": the form body")
        XCTAssertEqual("manual", t.redirect, what + ": no redirect followed")
      }
      refreshed += w.token().count
    }

    var w = SecretsWire()
    var res = grant(w, [("scope", .string("payments:read accounts"))]).direct(probe)
    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    XCTAssertEqual(1, w.token().count)
    granted(w, grantform + "&scope=payments%3Aread+accounts", clientpair, "with a scope")
    credentialIs(w.api()[0].auth, "ACCESS01")

    w = SecretsWire()
    w.expires = 3600
    var client = grant(w)
    _ = client.direct(probe)
    _ = client.direct(vm(("path", .string("/next"))))
    XCTAssertEqual(1, w.token().count, "a token still in its life is not refreshed")
    granted(w, grantform, clientpair, "without a scope")
    credentialIs(w.api()[1].auth, "ACCESS01")

    let explicit: [(String, Value)] = [("id", .string("EXPLICITID01")), ("secret", .string("EXPLICITSECRET01"))]
    let explicitPair = VMap()
    for (k, v) in explicit { explicitPair.entries[k] = v }
    // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
    let exchange = setSchemes(SdkRunner.setOf(SdkRunner.atPath(vm(("client", .map(explicitPair)),
      ("base", .string(SecretsFeatureTest.BASE)))))?.asMap).compactMap { gp($0, "exchange").asMap }.first
    w = SecretsWire()
    if let exchange = exchange {
      w.tokenpath = tokenPathOf(exchange)
    }
    client = grant(w, explicit)
    res = client.direct(probe)
    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    XCTAssertEqual(1, w.token().count, "explicit options: one refresh")
    if let url = exchange.flatMap({ gp($0, "url").asString }), let first = w.token().first {
      XCTAssertEqual(url, first.url, "explicit options: the declared url")
    }
    // Form-encoded as a browser encodes a form field: a space becomes a plus.
    let form = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._ ")
    let scope = exchange.flatMap { gp($0, "scope").asString }.map {
      "&scope=" + ($0.addingPercentEncoding(withAllowedCharacters: form) ?? $0).replacingOccurrences(of: " ", with: "+")
    } ?? ""
    granted(w, grantform + scope, "EXPLICITID01:EXPLICITSECRET01", "explicit options")
    XCTAssertEqual("EXPLICITID01", try secretsOf(client)?.sekreto()?.getfrom("options", "client.id"))

    w = SecretsWire()
    w.apistatus = [401, 200]
    res = grant(w).direct(probe)
    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    XCTAssertEqual(2, w.token().count, "a refusal refreshes the token")
    XCTAssertEqual(2, w.api().count, "the request is retried")
    credentialIs(w.api()[1].auth, "ACCESS02")
    granted(w, grantform, clientpair, "on a refusal")
    let refusal = w.token().count - 1

    w = SecretsWire()
    w.expires = 1
    client = grant(w)
    _ = client.direct(probe)
    Thread.sleep(forTimeInterval: 1.1)
    _ = client.direct(probe)
    XCTAssertEqual(2, w.token().count, "an expired token is renewed before it is sent")
    XCTAssertEqual(2, w.api().count, "the renewal waits for no refusal")
    credentialIs(w.api()[1].auth, "ACCESS02")
    granted(w, grantform, clientpair, "on expiry")
    let expiry = w.token().count - 1

    w = SecretsWire()
    res = grant(w, [], .nat(SecretsProbeProvider("empty:test") { _ in nil })).direct(probe)
    XCTAssertEqual(.bool(false), res.entries["ok"])
    XCTAssertTrue(messageOf(errOf(res)).contains("no client credentials: the provider chain has no " +
      "'client.id', and " + SdkRunner.pathOf("client.id") + " is unset"), messageOf(errOf(res)))
    XCTAssertEqual(0, w.calls().count)

    // No system.fetch: a supplied one is the caller's, and is not guarded.
    // Nothing listens on port 9, so a refresh the guard let through fails
    // there.
    let prior = ProcessInfo.processInfo.environment["VOXGIG_GETONLY_GUARD"]
    setenv("VOXGIG_GETONLY_GUARD", "TRUE", 1)
    res = grant(nil, [], nil, "http://127.0.0.1:9/api").direct(probe)
    if let prior = prior { setenv("VOXGIG_GETONLY_GUARD", prior, 1) } else { unsetenv("VOXGIG_GETONLY_GUARD") }
    XCTAssertEqual(.bool(false), res.entries["ok"])
    XCTAssertTrue(messageOf(errOf(res)).contains("[GET-ONLY GUARD] blocked POST /api/auth/token"),
      messageOf(errOf(res)))
    let getonly = 1

    // Refreshed, refused, and the second refresh fails: the refusal is the
    // answer. Then the first refresh fails.
    w = SecretsWire()
    w.apistatus = [401]
    w.tokenok = 1
    client = grant(w)
    let failed = client.direct(probe)
    XCTAssertEqual(2, w.token().count)
    XCTAssertEqual(.bool(false), failed.entries["ok"])
    let wb = SecretsWire()
    wb.tokenok = 0
    let broken = grant(wb).direct(probe)
    XCTAssertTrue(messageOf(errOf(broken)).contains("token exchange failed: 500"), messageOf(errOf(broken)))

    let basic = Data(clientpair.utf8).base64EncodedString()
    let rootctx = client.getRootCtx()
    let cleaned = rootctx.utility!.clean(rootctx,
      .string("id " + clientid + ", secret " + clientsecret + ", basic " + basic))
    let surfaces = [
      stringify(.map(client.options())),
      stringify(.map(failed)),
      messageOf(errOf(failed)),
      messageOf(errOf(broken)),
      stringify(cleaned),
    ]
    let leaks = surfaces.filter { text in [clientid, clientsecret, basic].contains { text.contains($0) } }
    XCTAssertEqual([], leaks, "a client credential was carried out")

    print("secrets: client credentials grant refreshed \(refreshed) token(s), renewed \(refusal) on a refusal " +
      "and \(expiry) on expiry, refused \(getonly) under GET-only, \(leaks.count) leak(s)")
  }

  // An unnamed exchange names its secret as with auth on, by the scheme's
  // credential option, or not at all where the API declares no scheme.
  func testAuthOffPlacesNoCredentialAndRefreshesNoToken() {
    let declared = nil != SdkRunner.atHome(gp(SdkConfig.sharedConfig(), "options").asMap).entries["auth"]
    let secrets = ["OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"]
    let carries = { (call: SecretsWire.Call) -> Bool in
      call.hasAuth || secrets.contains { call.url.contains($0) || call.values.contains($0) }
    }
    var sent: [SecretsWire.Call] = []
    var refreshed = 0
    var unnamed = 0

    let scenarios: [(String, [(String, Value)], Int)] = [
      ("a key the chain resolves", [("feature", chainOpts(working("OFFKEY01")))], 200),
      ("an explicit credential", [("feature", .map(vm(("secrets", .map(vm(("active", .bool(true))))))))], 200),
      ("a refusal", [("feature", chainOpts(working("OFFREFRESH01"), [exchangeOn()]))], 401),
      ("an unnamed refresh exchange", [
        ("refresh", .string("OFFREFRESH01")),
        ("feature", .map(vm(("secrets", .map(vm(("active", .bool(true)), exchangeOn())))))),
      ], 401),
      ("an unnamed client credentials exchange", [
        ("client", .map(vm(("id", .string("OFFKEY01")), ("secret", .string("OFFKEY02"))))),
        ("feature", .map(vm(("secrets", .map(vm(("active", .bool(true)),
          exchangeOn([("grant", .string("client_credentials"))]))))))),
      ], 401),
    ]

    let off: [(String, Value)] = declared ? [("auth", authOff)] : []

    for (what, opts, status) in scenarios {
      let w = SecretsWire()
      w.apistatus = [status]
      let explicit = what.hasPrefix("an explicit") ? cred(.string("OFFKEY02")) : VMap()
      let client = secretsClient(w, opts + off, creds: explicit)

      _ = client.direct(vm(("path", .string("/thing"))))

      XCTAssertEqual(1, w.api().count, what + ": a request was retried with auth off: " + w.wire())
      XCTAssertEqual(0, w.token().count, what + ": a token was refreshed with auth off: " + w.wire())
      XCTAssertFalse(w.api().first.map(carries) ?? true,
        what + ": a credential was sent with auth off: " + w.wire())
      XCTAssertEqual("", secretsOf(client)?.credential(),
        what + ": the feature resolved a credential with auth off")

      sent += w.api()
      refreshed += w.token().count
      if what.hasPrefix("an unnamed") {
        unnamed += 1
      }
    }

    print("secrets: auth off by \(declared ? "option" : "config"): \(sent.count) request(s), " +
      "\(sent.filter(carries).count) credential(s), \(refreshed) token(s)")
    print("secrets: auth off with an unnamed exchange: \(unnamed) client(s) built")
  }

  // With the feature active the auth step leaves no mark, since the
  // credential is placed later, at the transport: a refusal reads as the
  // server sent it.
  func testARefusalReadsBareWithTheFeatureActive() throws {
    func refused(_ w: SecretsWire, _ feature: Value) throws -> Bool {
      let err = try driveEntityOp(secretsClient(w, [("feature", feature)]), w)
      let msg = messageOf(err)
      XCTAssertNotNil(err, "a 401 did not fail the operation")
      let bare = nil != msg.range(of: "request: 401: [^:]*$", options: .regularExpression)
      XCTAssertTrue(bare, "expected a bare message, got: " + msg)
      return nil != err && bare
    }
    var seen = [0, 0, 0]

    var w = SecretsWire()
    w.apistatus = [401]
    if try refused(w, chainOpts(working("BAREKEY01"))) {
      credentialIs(w.api()[0].auth, "BAREKEY01")
      seen[0] += 1
    }

    w = SecretsWire()
    w.apistatus = [401, 401]
    if try refused(w, chainOpts(working("BAREREFRESH01"), [exchangeOn()])) {
      XCTAssertEqual(2, w.token().count, "expected the first refresh and one on the refusal")
      XCTAssertEqual(2, w.api().count, "expected the request to be retried once")
      if 2 <= w.api().count {
        credentialIs(w.api()[1].auth, "ACCESS02")
      }
      seen[1] += 1
    }

    w = SecretsWire()
    w.apistatus = [401]
    if try refused(w, chainOpts(.nat(SecretsProbeProvider("empty:test") { _ in nil }))) {
      XCTAssertFalse(w.api()[0].hasAuth, "nothing resolved, yet a credential went out")
      seen[2] += 1
    }

    print("secrets: 401 bare with a resolved credential: \(seen[0]), after a refresh: " +
      "\(seen[1]), with none: \(seen[2])")
  }

  // -------------------------------------------------------------------
  // Beside a credential the caller set.

  // A header name in lower case, and with its first letter upper case.
  private func spellings(_ name: String) -> [String] {
    let lower = name.lowercased()
    return [lower, lower.prefix(1).uppercased() + lower.dropFirst()]
  }

  // The values a request carries under a header name, however it is spelled.
  private func valuesOf(_ call: SecretsWire.Call?, _ name: String) -> [String] {
    var found: [String] = []
    for (key, value) in call?.headers.entries ?? [:] where key.lowercased() == name.lowercased() {
      found.append(value.asString ?? stringify(value))
    }
    return found
  }

  private var states: [String] { ["option", "empty", "key", "token"] }

  private func whereOf(_ scheme: VMap) -> String {
    let at = gpath(scheme, "auth", "in").asString ?? ""
    return at.isEmpty ? "header" : at
  }

  // The name a scheme sends under, which the config omits where it is the default.
  private func sentAs(_ scheme: VMap) -> String {
    let name = gpath(scheme, "auth", "name").asString ?? ""
    return name.isEmpty ? "Authorization" : name
  }

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  private func ways(_ scheme: VMap, _ value: String) -> [(String, Value)] {
    let name = sentAs(scheme)
    if "query" == whereOf(scheme) {
      return [("params", .map(vm((name, .string(value)))))]
    }
    let cookie = "cookie" == whereOf(scheme)
    let text = cookie ? "theme=dark; " + name + "=" + value : value
    return spellings(cookie ? "cookie" : name).map { (header: String) -> (String, Value) in
      ("headers", .map(vm((header, .string(text)))))
    }
  }

  // A value that went out as a credential is one the cleaned copies mask.
  private func registered(_ client: ProjectNameSDK, _ value: String) -> Bool {
    let cleaned = client.getUtility().clean(client.getRootCtx(), .string("sent " + value))
    return !(cleaned.asString ?? value).contains(value)
  }

  // The placement of the credential this SDK sends first.
  private var owned: VMap {
    vm(("auth", .map(vm(("in", .string(secretsCredIn)), ("name", .string(secretsCredName))))))
  }

  // A client: the key as its option with the feature off, or the feature on
  // with a chain that resolves nothing, the key, or a refresh token that gets
  // one.
  private func clientIn(_ w: SecretsWire, _ state: String, _ extra: [(String, Value)] = []) -> ProjectNameSDK {
    let creds = "option" == state ? cred(.string("HELDKEY01"), .string("PASS01")) : VMap()
    return secretsClient(w, extra + [("feature", chained(state))], creds: creds)
  }

  private func chained(_ state: String) -> Value {
    switch state {
    case "option":
      return .map(vm(("secrets", .map(vm(("active", .bool(false)))))))
    case "key":
      return chainOpts(working("HELDKEY01"))
    case "token":
      let refresh = SecretsProbeProvider("refresh:test") { name in
        "refresh_token" == name ? "REFRESH01" : nil
      }
      return chainOpts(.nat(refresh), [("name", .string("refresh_token")), exchangeOn()])
    default:
      return chainOpts(.nat(SecretsProbeProvider("empty:test") { _ in nil }))
    }
  }

  private func refusing() -> SecretsWire {
    let w = SecretsWire()
    w.apistatus = [401]
    return w
  }

  // An operation that declares the scheme's name as an argument, which its match
  // gives or not, through the steps it takes to its response.
  private func operate(_ client: ProjectNameSDK, _ scheme: VMap, _ match: VMap = VMap()) {
    let utility = client.getUtility()
    let arg = vm(("name", .string(sentAs(scheme))), ("orig", .string(sentAs(scheme))),
      ("kind", .string(whereOf(scheme))))
    let args = vm(("params", .list([])), (whereOf(scheme), .list([.map(arg)])))
    let point = vm(("parts", .list([.string("thing")])), ("args", .map(args)), ("params", .list([])),
      ("alias", .map(VMap())), ("transform", .map(VMap())))
    let ctx = utility.makeContext(["opname": "load", "point": point, "reqmatch": match], client.getRootCtx())
    do {
      _ = try utility.makeSpec(ctx)
      _ = try utility.makeRequest(ctx)
    } catch {
      XCTFail("the operation failed: " + messageOf(error))
    }
  }

  func testWhatACallPassesItselfGoesOutAsPassedAndItsRefusalRefreshesNothing() {
    var own = 0
    var kept = 0
    for state in states {
      for way in ways(owned, "OWN01") {
        let w = refusing()
        let client = clientIn(w, state)
        var calls: [(String, Value)] = [("ctrl", .map(vm(way))), way]
        if "query" == secretsCredIn {
          calls = [("query", .map(vm((secretsCredName, .string("OWN01"))))),
            ("path", .string("/thing?" + secretsCredName + "=OWN01"))]
        }
        for call in calls {
          _ = client.direct(vm(("path", .string("/thing")), call))
        }
        // A query argument is not the call's own.
        let argued = "query" != secretsCredIn
        if argued {
          operate(client, owned, vm((secretsCredName, .string("OWN01"))))
        }

        let which = state + ": " + stringify(way.1) + ": " + w.wire()
        XCTAssertEqual(0, w.token().count, which + ": a token was refreshed")
        XCTAssertEqual(argued ? 3 : 2, w.api().count, which + ": a refusal was retried")
        own += w.api().count
        for call in w.api() {
          let value = carried(call, owned)
          XCTAssertEqual("OWN01", value, which)
          if "OWN01" == value { kept += 1 }
        }
      }
    }
    print("secrets: the call's own \(secretsCredIn) kept on \(kept) of \(own) request(s)")
  }

  func testWhatTheClientSetsGivesWayToACredentialTheClientHoldsAndToNothingElse() {
    var sent = 0
    var replaced = 0
    var cases: [(given: [(String, Value)], match: VMap)] = []
    for way in ways(owned, "OWN01") {
      cases.append((given: [way], match: VMap()))
    }
    // A query argument does as the client's own parameter.
    if "query" == secretsCredIn {
      cases.append((given: [], match: vm((secretsCredName, .string("OWN01")))))
    }
    for on in [true, false] {
      for state in states {
        for (given, match) in cases {
          let w = refusing()
          let client = clientIn(w, state, on ? given : given + [("auth", authOff)])
          operate(client, owned, match)

          let refreshed = on && "token" == state
          let held = on && "empty" != state
          let shown = given.map { stringify($0.1) }.joined()
          let which = (on ? "" : "auth off, ") + state + ": " + shown + ": " + w.wire()
          XCTAssertEqual(refreshed ? 2 : 0, w.token().count, which)
          XCTAssertEqual(refreshed ? 2 : 1, w.api().count, which)
          for (i, call) in w.api().enumerated() {
            let value = carried(call, owned) ?? ""
            if held {
              credentialIs(value, refreshed ? "ACCESS0\(1 + i)" : "HELDKEY01", "option" == state ? "PASS01" : "")
              replaced += 1
            } else {
              XCTAssertEqual("OWN01", value, which)
              sent += 1
            }
          }
          XCTAssertTrue(match.entries.isEmpty || held != registered(client, "OWN01"), which + ": registered")
        }
      }
    }
    print("secrets: the client's \(secretsCredIn) sent on \(sent) request(s), replaced on \(replaced)")
  }

  // ===================================================================
  // Sets of schemes.

  private final class SetsSeen {
    var records = 0
    var several = 0
    var basic = 0
    var signing = 0
    var first = 0
    var refresh = 0
    var credname = 0
    var given = 0
    var scope = 0
    var again = 0
    var beside = 0
    var gave = 0
    var alone = 0
  }

  // The kinds of scheme that send a key as given, and those that refresh a token.
  private var rawKinds: [String] { ["apikey", "bearer"] }
  private var refreshing: [String] { ["client", "refresh"] }

  // A set of several schemes that each send a key as given.
  private func keysOf(_ set: VMap) -> Bool {
    let schemes = schemesOf(set)
    return 1 < schemes.count && schemes.allSatisfy { rawKinds.contains(kindOf($0)) }
  }

  // How many environment names a set's records take.
  private func envNames(_ set: VMap) -> Int {
    Set(SdkRunner.setIds(.map(set)).map { (try? envkey($0)) ?? $0 }).count
  }

  // A field of a form-encoded body.
  private func formField(_ body: String, _ field: String) -> String? {
    for pair in body.split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let name = String(kv[0]).replacingOccurrences(of: "+", with: " ")
      if field == (name.removingPercentEncoding ?? name) {
        let raw = (1 < kv.count ? String(kv[1]) : "").replacingOccurrences(of: "+", with: " ")
        return raw.removingPercentEncoding ?? raw
      }
    }
    return nil
  }

  // The sets of schemes this SDK chooses between.
  private var sets: [VMap] {
    SdkRunner.sets().compactMap { $0.asMap }
  }

  private func schemesOf(_ set: VMap?) -> [VMap] {
    setSchemes(set)
  }

  private func kindOf(_ node: VMap?) -> String {
    gp(node, "kind").asString ?? ""
  }

  private func nameOf(_ node: VMap?) -> String {
    gp(node, "name").asString ?? ""
  }

  private func slotOf(_ scheme: VMap, _ slot: String) -> String? {
    gpath(scheme, "slot", slot).asString
  }

  // The one scheme of a set, where it holds one of that kind.
  private func aloneOf(_ set: VMap, _ kind: String) -> VMap? {
    let schemes = schemesOf(set)
    return 1 == schemes.count && kind == kindOf(schemes[0]) ? schemes[0] : nil
  }

  // The scheme of a set that refreshes its token with an exchange it declares.
  private func exchangeOf(_ set: VMap, _ kind: String) -> VMap? {
    guard let scheme = aloneOf(set, kind), nil != scheme.entries["exchange"]?.asMap else {
      return nil
    }
    return scheme
  }

  // What a request carries under one scheme of a set, where that scheme places it.
  private func carried(_ call: SecretsWire.Call?, _ scheme: VMap) -> String? {
    guard let call = call else {
      return nil
    }
    let at = whereOf(scheme)
    let name = sentAs(scheme)
    var found: [String] = []
    if "query" == at {
      let query = call.url.firstIndex(of: "?").map { String(call.url[call.url.index(after: $0)...]) } ?? ""
      for pair in query.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if name == String(kv[0]).removingPercentEncoding {
          let raw = 1 < kv.count ? String(kv[1]) : ""
          found.append(raw.removingPercentEncoding ?? raw)
        }
      }
    } else if "cookie" == at {
      for piece in valuesOf(call, "cookie").joined(separator: ", ").split(separator: ";") {
        let kv = piece.trimmingCharacters(in: .whitespaces)
          .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if name == String(kv[0]) {
          found.append(1 < kv.count ? String(kv[1]) : "")
        }
      }
    } else {
      found = valuesOf(call, name)
    }
    return found.isEmpty ? nil : found.joined(separator: ", ")
  }

  private func formed(_ scheme: VMap, _ value: String) -> String {
    let prefix: String = "header" == whereOf(scheme) ? (gpath(scheme, "auth", "prefix").asString ?? "") : ""
    return "" == prefix ? value : prefix + " " + value
  }

  // A chain answering from memory for each record, by its id.
  private func holdingChain(_ held: [(String, String)], _ extra: [(String, Value)] = []) -> Value {
    let values = VMap()
    for (id, value) in held {
      values.entries[(try? envkey(id)) ?? id] = .string(value)
    }
    return chainOpts(.map(vm(("kind", .string("memory")), ("values", .map(values)))), extra)
  }

  // Options holding each value at the option of its record.
  private func holdingIds(_ entries: [(String?, String)]) -> VMap {
    let opts = VMap()
    for (id, value) in entries {
      if let id = id {
        SdkRunner.place(opts, optionPath(id), .string(value))
      }
    }
    return opts
  }

  // The path of the token endpoint a scheme's exchange declares, as the wire matches it.
  private func tokenPathOf(_ exchange: VMap) -> String {
    guard let url = exchange.entries["url"]?.asString, let path = URL(string: url)?.path else {
      return "auth/token"
    }
    return String(path.drop(while: { "/" == $0 }))
  }

  private func setSkip(_ why: String, _ step: String = #function) {
    print("SKIP " + String(step.prefix(while: { "(" != $0 })) + ": " + why)
  }

  // The secrets lane reads XCTest's tally in the form it takes where no test
  // skipped, so the set cases run as steps of one test, each printing why it
  // skips, and the counts print once every case has run.
  func testTheSetsOfThisSdk() {
    let seen = SetsSeen()
    eachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId(seen)
    featureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords()
    aBasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds(seen)
    theSignerAsksTheChainForItsKeyByEachRecordsId(seen)
    whatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother(seen)
    aClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange(seen)
    aRefreshSchemeAsksTheChainForItsRefreshTokenByThatRecordsId(seen)
    eachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames(seen)
    eachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares(seen)
    aSetTheChainResolvesInPartIsAskedAgainOnTheNextRequest(seen)
    print("secrets: sets asked the chain for \(seen.records) record(s) of \(seen.several) set(s) of several "
      + "schemes, \(seen.basic) Basic set(s) and \(seen.signing) signing set(s), and spent the caller's "
      + "token first in \(seen.first) client set(s)")
    print("secrets: refresh sets asked the chain for the refresh token by its own id in \(seen.refresh) "
      + "set(s), and by the credential's name where that held none in \(seen.credname)")
    print("secrets: \(seen.given) value(s) given in code reached their own scheme, \(seen.scope) token "
      + "request(s) carried their scheme's scope, and \(seen.again) set(s) resolved in part were asked again")
    print("secrets: the caller's credential went out beside \(seen.beside) set(s) resolved in part, gave way to "
      + "\(seen.gave) other set(s), and went out for \(seen.alone) that resolved none")
  }

  private func eachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId(_ seen: SetsSeen) {
    // Records that meet as environment names are one variable there.
    let keys = { (set: VMap) -> Bool in
      self.keysOf(set) && self.envNames(set) == SdkRunner.setIds(.map(set)).count
    }
    guard let set = sets.first(where: keys) else {
      return setSkip("no set of this SDK sends several schemes that each place a key")
    }
    let ids = SdkRunner.setIds(.map(set))
    let held: [(String, String)] = ids.enumerated().map { ($0.element, "CHAINED0\($0.offset)") }
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
      ("feature", holdingChain(held)),
    ], keyed: false)
    let res = client.direct(vm(("path", .string("/probe"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    var placed = 0
    for scheme in schemesOf(set) {
      let at = ids.firstIndex(of: SdkRunner.slotIds(.map(scheme)).first ?? "") ?? -1
      let want = formed(scheme, "CHAINED0\(at)")
      let got = carried(w.api().first, scheme)
      XCTAssertEqual(want, got, nameOf(scheme))
      if want == got {
        placed += 1
      }
    }
    if schemesOf(set).count == placed {
      seen.records += ids.count
      seen.several += 1
    }
  }

  private func featureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords() {
    guard let set = sets.first(where: { 1 < schemesOf($0).count }) else {
      return setSkip("every set of this SDK holds one scheme")
    }
    do {
      _ = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(vm(
        ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
        ("feature", holdingChain([], [("name", .string("zzname"))])))))
      XCTFail("a client of the set '\(nameOf(set))' took the secrets feature's name option")
    } catch {
      XCTAssertEqual("secrets_name", SdkRunner.errCode(error), messageOf(error))
      XCTAssertTrue(messageOf(error).contains("'\(nameOf(set))'"), messageOf(error))
    }
  }

  private func aBasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds(_ seen: SetsSeen) {
    guard let set = sets.first(where: { nil != aloneOf($0, "basic") }) else {
      return setSkip("no set of this SDK sends HTTP Basic alone")
    }
    let scheme = schemesOf(set)[0]
    let slots = SdkRunner.slotIds(.map(scheme))
    guard 2 <= slots.count else {
      return XCTFail("the Basic scheme '\(nameOf(scheme))' binds no password")
    }
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
      ("feature", holdingChain([(slots[0], "CHAINUSER01"), (slots[1], "CHAINPASS01")])),
    ], keyed: false)
    let res = client.direct(vm(("path", .string("/probe"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    let want = formed(scheme, Data("CHAINUSER01:CHAINPASS01".utf8).base64EncodedString())
    let got = carried(w.api().first, scheme)
    XCTAssertEqual(want, got)
    if want == got {
      seen.records += 2
      seen.basic += 1
    }
  }

  private func theSignerAsksTheChainForItsKeyByEachRecordsId(_ seen: SetsSeen) {
    let features = gp(SdkConfig.sharedConfig(), "feature").asMap
    guard let set = sets.first(where: { nil != aloneOf($0, "hmac") }), nil != features?.entries["hmac"] else {
      return setSkip("no set of this SDK signs alone with the hmac feature generated")
    }
    let scheme = schemesOf(set)[0]
    let slots = SdkRunner.slotIds(.map(scheme))
    guard 2 <= slots.count else {
      return XCTFail("the signing scheme '\(nameOf(scheme))' binds no secret")
    }
    let header = (gpath(scheme, "hmac", "header").asString ?? "authorization").lowercased()
    let setname = nameOf(set)
    var signed: [VMap] = []

    func signedBy(_ opts: VMap) -> String? {
      let w = SecretsWire()
      let client = self.withSecrets { (extend: Bool) -> ProjectNameSDK in
        let feature = VMap(opts.entries["feature"]?.asMap?.entries ?? [:])
        feature.entries["hmac"] = .map(vm(("active", .bool(true))))
        if nil != features?.entries["test"] {
          feature.entries["test"] = .map(vm(("active", .bool(false))))
        }
        let all = VMap(opts.entries)
        all.entries["test"] = .map(vm(("active", .bool(true))))
        all.entries["base"] = .string("http://sign.test")
        all.entries["path"] = .map(vm(("prefix", .string("")), ("suffix", .string(""))))
        all.entries["auth"] = .map(vm(("scheme", .string(setname))))
        all.entries["system"] = .map(vm(("fetch", .nat(w.fetch)), ("now", .double(1664932648)),
          ("nonce", .string("n0"))))
        all.entries["feature"] = .map(feature)
        if extend {
          all.entries["extend"] = .list([.nat(SecretsFeature())])
        }
        return try! SdkRunner.extendedClient(all)
      }
      _ = client.direct(vm(("method", .string("GET")), ("path", .string("/thing"))))
      signed += w.api().map { $0.headers }
      guard let call = w.api().first else {
        return nil
      }
      return call.headers.entries.first(where: { $0.key.lowercased() == header })?.value.asString
    }

    let given = signedBy(holdingIds([(slots[0], "SIGNID01"), (slots[1], "SIGNSECRET01")]))
    let chained = signedBy(vm(("feature", holdingChain([(slots[0], "SIGNID01"), (slots[1], "SIGNSECRET01")]))))
    // With the exchange on, the set has no scheme to place a refreshed token:
    // it refreshes none, and its request goes out signed as before.
    let exchanging = holdingIds([(slots[0], "SIGNID01"), (slots[1], "SIGNSECRET01")])
    exchanging.entries["refresh"] = .string("REFRESH01")
    exchanging.entries["feature"] = .map(vm(("secrets", .map(vm(("active", .bool(true)),
      ("exchange", .map(vm(("active", .bool(true))))))))))
    let exchanged = signedBy(exchanging)
    XCTAssertFalse((given ?? "").isEmpty, "the signer signed nothing with its key given")
    XCTAssertEqual(given, chained)
    XCTAssertEqual(given, exchanged, "with the exchange on, the signing set did not sign as without it")
    var beside: [String] = []
    for headers in signed {
      for (name, value) in headers.entries where header != name.lowercased() {
        let text = value.asString ?? stringify(value)
        let holds = ["SIGNID01", "SIGNSECRET01", "ACCESS"].contains { text.contains($0) }
        if holds || "authorization" == name.lowercased() { beside.append(name) }
      }
    }
    XCTAssertEqual(3, signed.count, "expected one request of each client")
    XCTAssertEqual([], beside, "a header beside the signature carried a credential")
    print("secrets: signed \(signed.count) request(s) in \(header), \(beside.count) credential header(s) beside it")
    if !(given ?? "").isEmpty && given == chained && given == exchanged {
      seen.records += 2
      seen.signing += 1
    }
  }

  // Where a scheme sends, and under what name, whatever a header's case.
  private func sentAt(_ scheme: VMap) -> String {
    let name = sentAs(scheme)
    return whereOf(scheme) + " " + ("header" == whereOf(scheme) ? name.lowercased() : name)
  }

  // The one request of a client of a set, with what the caller set and a chain
  // that holds these options.
  private func calledWith(_ set: VMap, _ scheme: VMap, _ way: (String, Value), _ ids: [String]) -> SecretsWire.Call? {
    let w = SecretsWire()
    operate(secretsClient(w, [
      ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
      way,
      ("feature", holdingChain(ids.map { ($0, "CHAINED01") })),
    ], keyed: false), scheme)
    XCTAssertEqual(1, w.api().count, nameOf(set) + ": " + w.wire())
    return w.api().first
  }

  // As the auth step has it for the options' own credentials: what the caller
  // sets stands in for the scheme it names, and under the first set's name
  // gives way to another set the chain resolves.
  private func whatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother(_ seen: SetsSeen) {
    let firsts = schemesOf(sets.first).filter { "hmac" != kindOf($0) }
    let names = firsts.map { sentAt($0) }
    let raw = sets.filter { (set: VMap) -> Bool in
      schemesOf(set).allSatisfy { rawKinds.contains(kindOf($0)) }
        && envNames(set) == SdkRunner.setIds(.map(set)).count
    }
    let several = raw.filter { 1 < schemesOf($0).count }
    let others = raw.filter { (set: VMap) -> Bool in
      nameOf(set) != nameOf(sets.first) && !names.isEmpty
        && !schemesOf(set).contains { names.contains(sentAt($0)) }
    }
    guard !several.isEmpty || !others.isEmpty else {
      return setSkip("no set of this SDK leaves a name for the caller to set")
    }
    for set in several {
      let schemes = schemesOf(set)
      for scheme in schemes {
        let rest = schemes.filter { nameOf($0) != nameOf(scheme) }
        for way in ways(scheme, "CALLER01") {
          let call = calledWith(set, scheme, way, rest.flatMap { SdkRunner.slotIds(.map($0)) })
          XCTAssertEqual("CALLER01", carried(call, scheme), nameOf(set))
          for other in rest {
            XCTAssertEqual(formed(other, "CHAINED01"), carried(call, other), nameOf(set) + ": " + nameOf(other))
          }
          seen.beside += 1
        }
      }
    }
    for set in others {
      for scheme in firsts {
        for way in ways(scheme, "CALLER01") {
          let gave = calledWith(set, scheme, way, SdkRunner.setIds(.map(set)))
          XCTAssertNil(carried(gave, scheme), nameOf(set) + ": beside the set")
          seen.gave += 1
          let alone = calledWith(set, scheme, way, [])
          XCTAssertEqual("CALLER01", carried(alone, scheme), nameOf(set))
          seen.alone += 1
        }
      }
    }
  }

  private func aClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange(_ seen: SetsSeen) {
    guard let set = sets.first(where: { nil != exchangeOf($0, "client") }) else {
      return setSkip("no set of this SDK sends a client credentials scheme with a declared exchange")
    }
    let scheme = schemesOf(set)[0]
    let exchange = scheme.entries["exchange"]?.asMap ?? VMap()
    let w = SecretsWire()
    w.apistatus = [401, 200]
    w.tokenpath = tokenPathOf(exchange)
    let secrets = vm(("active", .bool(true)), ("providers", .list([])),
      ("exchange", .map(vm(("active", .bool(true))))))
    let res = secretsClient(w, [
      ("base", .string("http://grant.test/api")),
      ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
      ("feature", .map(vm(("secrets", .map(secrets))))),
    ], creds: holdingIds([(slotOf(scheme, "token"), "CALLER01"), (slotOf(scheme, "id"), "CLIENT01"),
      (slotOf(scheme, "secret"), "SECRET01")]), keyed: false).direct(vm(("path", .string("/thing"))))

    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    let api = w.api()
    XCTAssertEqual(2, api.count, "expected the refused request and its retry: " + w.wire())
    let refreshed = w.token()
    XCTAssertEqual(1, refreshed.count, "expected one refresh, on the refusal: " + w.wire())
    guard 2 == api.count, let refresh = refreshed.first, 1 == refreshed.count else {
      return
    }
    XCTAssertEqual(formed(scheme, "CALLER01"), carried(api[0], scheme))
    XCTAssertEqual(formed(scheme, "ACCESS01"), carried(api[1], scheme))
    if let url = exchange.entries["url"]?.asString {
      XCTAssertEqual(url, refresh.url)
    }
    XCTAssertTrue(refresh.body.hasPrefix("grant_type=client_credentials"), refresh.body)
    let basic = "Basic " + Data("CLIENT01:SECRET01".utf8).base64EncodedString()
    XCTAssertEqual(basic, refresh.authz)
    if formed(scheme, "ACCESS01") == carried(api[1], scheme) && basic == refresh.authz {
      seen.first += 1
    }
  }

  private func aRefreshSchemeAsksTheChainForItsRefreshTokenByThatRecordsId(_ seen: SetsSeen) {
    let holds = { (set: VMap) -> Bool in
      nil != self.exchangeOf(set, "refresh").flatMap { self.slotOf($0, "refresh") }
    }
    guard let set = sets.first(where: holds), let scheme = schemesOf(set).first,
      let refreshid = slotOf(scheme, "refresh"), let tokenid = slotOf(scheme, "token") else {
      return setSkip("no set of this SDK sends a refresh scheme with a declared exchange")
    }
    let exchange = scheme.entries["exchange"]?.asMap ?? VMap()
    let field = exchange.entries["request"]?.asString ?? "refresh_token"
    let setname = nameOf(set)

    // What the refresh on the refusal sent as the refresh token.
    func refreshed(_ w: SecretsWire, _ held: [(String, String)]) -> String? {
      w.apistatus = [401, 200]
      w.tokenpath = self.tokenPathOf(exchange)
      let res = self.secretsClient(w, [
        ("base", .string("http://grant.test/api")),
        ("auth", .map(vm(("scheme", .string(setname))))),
        ("feature", self.holdingChain(held, [("exchange", .map(vm(("active", .bool(true)))))])),
      ], creds: self.holdingIds([(tokenid, "CALLER01")]), keyed: false).direct(vm(("path", .string("/thing"))))
      XCTAssertEqual(.bool(true), res.entries["ok"], self.messageOf(self.errOf(res)))
      XCTAssertEqual(1, w.token().count, "expected one refresh, on the refusal: " + w.wire())
      guard let refresh = w.token().first else {
        return nil
      }
      return gp((try? JSON.parse(refresh.body)) ?? .noval, field).asString
    }

    let w = SecretsWire()
    let chained = refreshed(w, [(refreshid, "CHAINREFRESH01"), (tokenid, "WRONGREFRESH01")])
    XCTAssertEqual("CHAINREFRESH01", chained)
    let api = w.api()
    XCTAssertEqual(2, api.count, "expected the refused request and its retry: " + w.wire())
    if 2 == api.count {
      XCTAssertEqual(formed(scheme, "CALLER01"), carried(api[0], scheme))
      XCTAssertEqual(formed(scheme, "ACCESS01"), carried(api[1], scheme))
      if "CHAINREFRESH01" == chained && formed(scheme, "ACCESS01") == carried(api[1], scheme) {
        seen.refresh += 1
      }
    }

    // Where the chain holds it under the credential's name alone, as 5.1.0
    // asked for it, the exchange still finds it.
    let named = refreshed(SecretsWire(), [(tokenid, "OLDREFRESH01")])
    XCTAssertEqual("OLDREFRESH01", named)
    if "OLDREFRESH01" == named {
      seen.credname += 1
    }
  }

  // The values reach the wire through what the chain resolved, which the
  // transport places; prepare shows the options as given.
  private func eachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames(_ seen: SetsSeen) {
    guard let set = sets.first(where: { keysOf($0) && envNames($0) < SdkRunner.setIds(.map($0)).count }) else {
      return setSkip("no set of this SDK sends two keys whose records meet as environment names")
    }
    let ids = SdkRunner.setIds(.map(set))
    var given: [(String?, String)] = []
    for (i, id) in ids.enumerated() {
      given.append((id, "GIVEN0\(i)"))
    }
    let secrets = vm(("active", .bool(true)), ("providers", .list([])))
    let w = SecretsWire()
    let client = secretsClient(w, [
      ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
      ("feature", .map(vm(("secrets", .map(secrets))))),
    ], creds: holdingIds(given), keyed: false)
    let res = client.direct(vm(("path", .string("/probe"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], messageOf(errOf(res)))
    var placed = 0
    for scheme in schemesOf(set) {
      let at = ids.firstIndex(of: SdkRunner.slotIds(.map(scheme)).first ?? "") ?? -1
      let want = formed(scheme, "GIVEN0\(at)")
      let got = carried(w.api().first, scheme)
      XCTAssertEqual(want, got, nameOf(scheme))
      if want == got {
        placed += 1
      }
    }
    if schemesOf(set).count == placed {
      seen.given += ids.count
    }
  }

  private func eachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares(_ seen: SetsSeen) {
    let scoped = sets.filter { !(gpath(aloneOf($0, "client"), "exchange", "scope").asString ?? "").isEmpty }
    guard !scoped.isEmpty else {
      return setSkip("no set of this SDK sends a client scheme whose exchange declares a scope")
    }
    for set in scoped {
      let scheme = schemesOf(set)[0]
      let exchange = scheme.entries["exchange"]?.asMap ?? VMap()
      let w = SecretsWire()
      w.tokenpath = tokenPathOf(exchange)
      let secrets = vm(("active", .bool(true)), ("providers", .list([])),
        ("exchange", .map(vm(("active", .bool(true))))))
      let res = secretsClient(w, [
        ("base", .string("http://grant.test/api")),
        ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
        ("feature", .map(vm(("secrets", .map(secrets))))),
      ], creds: holdingIds([(slotOf(scheme, "id"), "CLIENT01"), (slotOf(scheme, "secret"), "SECRET01")]),
        keyed: false).direct(vm(("path", .string("/thing"))))

      XCTAssertEqual(.bool(true), res.entries["ok"], nameOf(set) + ": " + messageOf(errOf(res)))
      let refreshed = w.token()
      XCTAssertEqual(1, refreshed.count, nameOf(set) + ": expected one refresh: " + w.wire())
      guard let refresh = refreshed.first, 1 == refreshed.count else {
        continue
      }
      let want = gp(exchange, "scope").asString
      let got = formField(refresh.body, "scope")
      XCTAssertEqual(want, got, nameOf(set) + ": " + refresh.body)
      if want == got {
        seen.scope += 1
      }
    }
  }

  private func aSetTheChainResolvesInPartIsAskedAgainOnTheNextRequest(_ seen: SetsSeen) {
    let parted = sets.filter { set in
      let schemes = schemesOf(set)
      return 2 == schemes.count
        && schemes.contains { refreshing.contains(kindOf($0)) && nil != $0.entries["exchange"]?.asMap }
        && schemes.contains { rawKinds.contains(kindOf($0)) }
    }
    guard !parted.isEmpty else {
      return setSkip("no set of this SDK sends a key beside a scheme that refreshes its token")
    }
    for set in parted {
      let schemes = schemesOf(set)
      guard let refresher = schemes.first(where: { refreshing.contains(kindOf($0)) }),
        let key = schemes.first(where: { rawKinds.contains(kindOf($0)) }),
        let keyid = SdkRunner.slotIds(.map(key)).first else {
        continue
      }
      var given: [(String?, String)] = [(slotOf(refresher, "refresh"), "REFRESH01")]
      if "client" == kindOf(refresher) {
        given = [(slotOf(refresher, "id"), "CLIENT01"), (slotOf(refresher, "secret"), "SECRET01")]
      }
      // This suite's chains are memory stores, not the process environment,
      // so the chain's later answer comes from a provider of the test's own.
      var late: String? = nil
      let chain = SecretsProbeProvider("late:test") { name in keyid == name ? late : nil }
      let w = SecretsWire()
      w.tokenpath = tokenPathOf(refresher.entries["exchange"]?.asMap ?? VMap())
      let client = secretsClient(w, [
        ("base", .string("http://grant.test/api")),
        ("auth", .map(vm(("scheme", .string(nameOf(set)))))),
        ("feature", chainOpts(.nat(chain), [("exchange", .map(vm(("active", .bool(true)))))])),
      ], creds: holdingIds(given), keyed: false)

      let first = client.direct(vm(("path", .string("/one"))))
      late = "LATEKEY01"
      let second = client.direct(vm(("path", .string("/two"))))

      XCTAssertEqual(.bool(true), first.entries["ok"], nameOf(set) + ": " + messageOf(errOf(first)))
      XCTAssertEqual(.bool(true), second.entries["ok"], nameOf(set) + ": " + messageOf(errOf(second)))
      let api = w.api()
      XCTAssertEqual(2, api.count, nameOf(set) + ": expected two requests: " + w.wire())
      guard 2 == api.count else {
        continue
      }
      XCTAssertNil(carried(api[0], key), nameOf(set) + ": " + w.wire())
      XCTAssertEqual(formed(key, "LATEKEY01"), carried(api[1], key), nameOf(set) + ": the second request")
      XCTAssertEqual(formed(refresher, "ACCESS01"), carried(api[1], refresher), nameOf(set))
      let unkeyed = nil == carried(api[0], key)
      let sentkey = formed(key, "LATEKEY01") == carried(api[1], key)
      let renewed = formed(refresher, "ACCESS01") == carried(api[1], refresher)
      if unkeyed && sentkey && renewed {
        seen.again += 1
      }
    }
  }
}
