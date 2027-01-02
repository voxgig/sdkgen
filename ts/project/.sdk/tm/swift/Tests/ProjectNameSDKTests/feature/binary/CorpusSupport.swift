// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.
// What one kind of case says for itself is left to its own class.

import Foundation
import XCTest

@testable import ProjectNameSdk

class CorpusSupport: CorpusWire {

  // What a step's call answers on a thread of its own, or the error that it threw.
  private final class Outcome: @unchecked Sendable {
    var got: Any? = nil
    var err: Error? = nil
  }

  var client: ProjectNameSDK!
  var ent: ProjectNameEntityBase!
  var last: VMap?

  // A client of this case holds no credential.
  var open = false

  // The entity that a new client's calls are made on, and what a mock holds in test mode.
  func begin() throws {}

  func mocked(_ options: VMap) throws -> VMap {
    return options
  }

  // Makes a step's call. The token that this leaves, and how its outcome differs.
  func call(_ step: VMap, _ ctrl: VMap) throws -> Any? {
    return nil
  }

  func token() throws -> VMap? {
    return nil
  }

  func outcome(_ out: VMap, _ got: Any?, _ token: VMap?) throws -> [String] {
    return []
  }

  private func openClient(_ how: VMap) throws {
    let stated = { (name: String) -> Value in isNil(gp(how, name)) ? gp(self.kase, name) : gp(how, name) }
    let features = VMap()
    for one in CorpusCase.listOf(stated("feature")).compactMap({ $0.asMap }) {
      let name = gp(one, "name").asString ?? ""
      features.entries[name] = .map("test" == name ? try mocked(one) : one)
    }
    if CorpusSupport.featured("log") {
      let logger: (String, String, VMap) -> Void = { [weak self] level, msg, attrs in
        self?.say(level + " " + msg + " " + CorpusCase.text(attrs))
      }
      features.entries["log"] = mapv(("name", .string("log")), ("active", .bool(true)), ("logger", .nat(logger)))
    }
    // What the project starts for every client would add to the requests of a case.
    for name in BinaryTest.sortedKeys(CorpusSupport.features) where nil == features.entries[name] {
      if SdkRunner.turnedOn(VMap(), name) {
        features.entries[name] = mapv(("name", .string(name)), ("active", .bool(false)))
      }
    }
    let fetch: SystemFetch = { [weak self] url, def in self?.answer(url, def) ?? .noval }
    let options = vm(("base", gpath(kase, "origin", "api")),
      ("path", mapv(("prefix", .string("")), ("suffix", .string("")))), ("system", mapv(("fetch", .nat(fetch)))),
      ("headers", mapv(("x-canary", .string(CorpusWire.canary)), ("cookie", .string("sid=" + CorpusWire.cookie)))))
    let config = SdkRunner.atHome(CorpusCase.mapOf(.map(SdkConfig.sharedConfig()), "options"))
    if !open && nil != config.entries["auth"] {
      for (name, value) in SdkRunner.credential(.string(CorpusWire.key), .string(CorpusWire.secret)).entries {
        options.entries[name] = value
      }
      SdkRunner.place(options, "auth.active", .bool(true))
    }
    for (name, value) in stated("options").asMap?.entries ?? [:] {
      options.entries[name] = value
    }
    options.entries["feature"] = .list(Array(features.entries.values))
    client = try ProjectNameSDK(SdkRunner.filled(SdkRunner.translated(options)))
    try begin()
  }

  // A call that has not ended within 20 seconds goes on beside the cases after it.
  private func made(_ step: VMap, _ ctrl: VMap) throws -> Outcome {
    let out = Outcome()
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread { [self] in
      do {
        out.got = try call(step, ctrl)
      } catch {
        out.err = error
      }
      done.signal()
    }
    if .success != done.wait(timeout: .now() + 20) {
      throw BinaryTest.Failed(description: "the call goes on")
    }
    return out
  }

  // What a feature records. A mirror shows what it keeps to itself as well: the client's
  // credential, the files of the mock, and the URL of a session.
  private static func recordOf(_ feature: BaseFeature) -> VMap {
    guard !["secrets", "test"].contains(feature.getName()) else {
      return VMap()
    }
    let out = CorpusCase.plain(feature).asMap ?? VMap()
    _ = out.entries.removeValue(forKey: "open")
    return out
  }

  private func runStep(_ step: VMap) throws {
    next(CorpusCase.listOf(gp(step, "wire")))
    if nil == client || nil != step.entries["client"] {
      try openClient(CorpusCase.mapOf(.map(step), "client"))
    }
    let explain = VMap()
    let ctrl = CorpusCase.merged(vm(("explain", .map(explain))), gp(step, "ctrl").asMap)
    let began = Date()
    let made = try made(step, ctrl)
    let took = Int64(1000 * Date().timeIntervalSince(began))

    let out = CorpusCase.mapOf(.map(step), "out")
    let want = CorpusCase.mapOf(.map(out), "err")
    let token = try token()
    last = token ?? last
    if 0 < left {
      note("wire", ["\(left) more were to follow"])
    }
    if took < CorpusCase.count(gp(out, "took")) {
      note("out", ["it took no more than \(took) ms"])
    }
    if nil != out.entries["err"] && nil == made.err {
      note("out", ["the call was to fail"])
    }
    if let err = made.err, nil == out.entries["err"] {
      note("out", ["the call failed: " + CorpusCase.quoted(err)])
    }
    let told = made.err as? ProjectNameError
    note("out", CorpusCase.differs(told.map { .string($0.code) } ?? .noval, want.entries["code"], "the error.code"))
    note("out", CorpusCase.differs(told.map { .int(Int64($0.status)) } ?? .noval, want.entries["status"], "the error.status"))
    let message = made.err.map { errMessage($0) } ?? ""
    note("out", CorpusCase.misses(message, gp(want, "has"), gp(want, "lacks"), "the message " + message))
    for (name, kept) in CorpusCase.mapOf(.map(out), "kept").entries {
      note("out", CorpusCase.differs(CorpusCase.plain(client.features.first { name == $0.getName() }), kept, name))
    }
    note("out", try outcome(out, made.got, token))

    // A token's own URL is all that shows a link.
    let lacks = Value.list((CorpusWire.own + [CorpusWire.stem]).map { .string($0) } + CorpusCase.listOf(gp(kase, "secret")))
    let shown = [("error", made.err.map { CorpusCase.quoted($0) } ?? ""), ("explain", CorpusCase.text(explain)),
      ("log", lines), ("token", CorpusCase.text(CorpusCase.merged(token, vm(("url", .string(""))))))] +
      client.features.map { ("feature " + $0.getName(), CorpusCase.text(CorpusSupport.recordOf($0))) }
    for (name, text) in shown {
      note("secret", CorpusCase.misses(text, .noval, lacks, "its " + name))
    }
  }

  // Runs the steps of a case. What is wrong with it: a control must have a finding of
  // its own, and no other case has any.
  func runSteps() -> [String] {
    do {
      for step in CorpusCase.listOf(gp(kase, "steps")).compactMap({ $0.asMap }) {
        try runStep(step)
      }
    } catch {
      return ["threw: " + CorpusCase.quoted(error)]
    }
    let all = found
    guard let control = gp(kase, "control").asString else {
      return all
    }
    let other = all.filter { !$0.hasPrefix(control + ": ") }
    return other.count < all.count ? other : ["the check that it is a control of found nothing"]
  }

  static let features = CorpusCase.mapOf(.map(SdkConfig.sharedConfig()), "feature")

  static func featured(_ name: String) -> Bool {
    return nil != features.entries[name]
  }

  // The first plugin, feature or option of a case that this SDK does not have.
  static func lacksOf(_ kase: VMap, _ plugins: [String]) -> String? {
    let named = CorpusCase.listOf(gp(kase, "plugin")).compactMap { $0.asString }
    if let plugin = (plugins + named).first(where: { !BinaryTest.has($0) }) {
      return plugin
    }
    for client in [kase] + CorpusCase.listOf(gp(kase, "steps")).map({ CorpusCase.mapOf($0, "client") }) {
      let asked = CorpusCase.listOf(gp(client, "feature")).compactMap { gp($0, "name").asString }
      let options = CorpusCase.mapOf(.map(client), "options").entries.keys
      if let lacking = asked.first(where: { !featured($0) }) ?? options.first(where: { nil != OPTION[$0]?.retired }) {
        return lacking
      }
    }
    return nil
  }

  // Runs each case of a section that this SDK can drive, and says how many that were.
  static func runSection(_ name: String, _ missing: (VMap) throws -> String?, _ runCase: (VMap) throws -> [String]) throws {
    let section = "feature.binary." + name
    guard let found = gpath(try SdkRunner.testSpec() ?? .noval, "feature", "binary", name).asMap else {
      print(section + ": no such section in this project's corpus")
      throw XCTSkip(section + ": no such section in this project's corpus")
    }
    let cases = CorpusCase.listOf(gp(found, "set")).compactMap { $0.asMap }
    XCTAssertFalse(cases.isEmpty, "corpus section " + section + " holds ZERO cases")

    var failed: [String] = []
    var ran = 0
    for kase in cases {
      let called = gp(kase, "name").asString ?? ""
      if let lacking = try missing(kase) {
        print("skip \"" + called + "\": needs " + lacking + ", which this SDK does not have")
        continue
      }
      ran += 1
      failed.append(contentsOf: try runCase(kase).map { called + ": " + $0 })
    }
    print(section + ": ran \(ran) of \(cases.count) case(s)")
    for one in failed {
      print("FAILED " + one)
    }
    XCTAssertTrue(failed.isEmpty, section + ": \(failed.count) finding(s)")
    if 0 == ran && !cases.isEmpty {
      throw XCTSkip(section + ": inert (this SDK can drive none of its cases)")
    }
  }
}
