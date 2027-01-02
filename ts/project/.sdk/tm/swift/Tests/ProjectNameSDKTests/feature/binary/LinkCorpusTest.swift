// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.

import Foundation
import XCTest

@testable import ProjectNameSdk

// A case runs on a slot of this SDK, with what the model is to say of its links.
private final class LinkWorld: CorpusSupport {
  private let ref: LinkSlot
  private let facts: [VMap]
  private let api: String
  private var handle: LinkHandle?

  // How many links the API gave, and the URL of the last.
  private var links = 0
  private var url = ""

  init(_ kase: VMap, _ ref: LinkSlot, _ facts: [VMap]) {
    self.ref = ref
    self.facts = facts
    self.api = (gpath(kase, "origin", "api").asString ?? "") + "/"
    super.init(kase)
  }

  // The point that a request calls: of the link, of a completion, or of the slot's own
  // operation.
  private func pointOf(_ which: Value) throws -> VMap {
    if isNil(which) || "link" == which.asString {
      return ref.point
    }
    let complete = "complete" == which.asString
    let op = complete ? gp(ref.complete, "op").asString : LinkSupport.directOps(ref).first
    let action = complete ? gp(ref.complete, "action").asString ?? "" : ref.slot
    guard let point = BinaryTest.entityPoints(ref.entity, op ?? "").first(where: { action == LinkSupport.actionOf($0) }) else {
      throw BinaryTest.Failed(description: "no such operation: \(op ?? "none")")
    }
    return point
  }

  // What the API answers with a record: the case's own, and in it each part of a
  // link where the model says that it stands, as the operation's answer holds it.
  override func reply(_ req: VMap, _ res: VMap, _ got: CorpusCase.Got) throws -> VMap {
    if nil == res.entries["link"] && nil == res.entries["record"] {
      return res
    }
    let point = try pointOf(gp(req, "op"))
    let record = CorpusCase.merged(BinaryTest.needs(point), vm(("id", .string("p1"))), gp(res, "record").asMap)
    let headers = VMap()
    if nil != res.entries["link"] {
      links += 1
      let given = (gpath(kase, "origin", "far").asString ?? "") + "/files/take?sig=" + CorpusCase.signature(links)
      let parts = CorpusCase.merged(vm(("url", .string(given))), gp(res, "link").asMap)
      // By the platform, and not by the SDK's own rule, which the cases judge.
      url = URL(string: gp(parts, "url").asString ?? "", relativeTo: URL(string: got.url))?.absoluteString ?? ""
      for (name, value) in parts.entries {
        put(record, headers, gp(facts[0], name), value)
      }
      for path in gpath(facts[0], "complete", "fields").asMap?.entries.values ?? [] {
        put(record, headers, path, gp(parts, "part"))
      }
    }
    let listed = "list" == ref.op && point === ref.point
    return CorpusCase.merged(vm(("status", gp(res, "status"))),
      CorpusCase.recorded(point, listed ? .list([.map(record)]) : .map(record), headers))
  }

  private func put(_ record: VMap, _ headers: VMap, _ path: Value, _ value: Value) {
    guard let path = path.asString, !isNil(value) else { return }
    if path.hasPrefix("header:") {
      headers.entries[String(path.dropFirst(7))] = value
    } else {
      SdkRunner.place(record, path, value, true)
    }
  }

  override func check(_ want: VMap, _ got: CorpusCase.Got) throws -> Bool {
    let api = "api" == gp(want, "to").asString
    var method = want.entries["method"]
    if api && nil == want.entries["url"] && "file" != gp(want, "op").asString {
      let point = try pointOf(gp(want, "op"))
      let parts = CorpusCase.listOf(gp(point, "parts")).map { $0.asString ?? "" }
      let path = got.url.split(separator: "?", omittingEmptySubsequences: false)[0].dropFirst(self.api.count)
        .split(separator: "/", omittingEmptySubsequences: false).map { String($0) }
      if !got.url.hasPrefix(self.api) || path.count != parts.count ||
        zip(parts, path).contains(where: { !$0.hasPrefix("{") && $0 != $1 })
      {
        note("wire", ["it goes to " + got.url + ", not to " + parts.joined(separator: "/")])
      }
      method = method ?? gp(point, "method")
    } else {
      note("wire", CorpusCase.differs(.string(got.url), want.entries["url"] ?? .string(url), "its url"))
    }
    note("wire", CorpusCase.differs(.string(got.method), method, "its method"))
    let bare = gp(want, "bare").asBool ?? !api
    let body = want.entries["body"] ?? .string(bare ? "" : "#ANY")
    if "#ANY" != body.asString && got.body != CorpusCase.bytesOf(kase, body) {
      note("wire", ["its body of \(got.body.count) byte(s) is not " + CorpusCase.text(body)])
    }
    return bare
  }

  // In test mode a mock holds a record of the slot's entity, and a file in the slot.
  override func mocked(_ options: VMap) throws -> VMap {
    let out = CorpusCase.merged(options)
    let file = out.entries.removeValue(forKey: "file") ?? .noval
    let record = out.entries.removeValue(forKey: "record")
    SdkRunner.place(out, "entity." + ref.entity + ".p1",
      .map(CorpusCase.merged(BinaryTest.needs(ref.point), record?.asMap)))
    let binary = VMap()
    if !isNil(file) {
      let slot = mapv(("type", gp(file, "type")), ("data", .nat(CorpusCase.bytesOf(kase, gp(file, "body")))))
      binary.entries[ref.entity] = mapv(("p1", mapv((ref.slot.isEmpty ? "$body" : ref.slot, slot))))
    }
    out.entries["binary"] = .map(binary)
    return out
  }

  // The entity is one that names its record: that of a token, where there is one.
  override func begin() throws {
    handle = nil
    ent = ref.at.make(client)
    if let last = last {
      _ = ent.matchv(gp(last, "match"))
    } else if "record" != ref.kind {
      _ = ent.data(Value.map(BinaryTest.heldBy(ref.at)))
      _ = ent.matchv(Value.map(BinaryTest.heldBy(ref.at)))
    }
  }

  // The handle that a step calls: a link of the caller's own, by default the last, or the
  // slot by its link alone, but where the case is about one that an operation writes as well.
  private func reach(_ step: VMap) throws -> LinkHandle {
    if let own = step.entries["own"] {
      let opts = CorpusCase.merged(vm(("url", .string(url))), own.asMap)
      url = opts.entries.removeValue(forKey: "url")?.asString ?? ""
      return LinkHandle(try BinarySource.link(client, url, opts))
    }
    let of = CorpusCase.mapOf(.map(kase), "slot")
    return try LinkSupport.handle(client, ent, ref, facts.compactMap { gp($0, "dir").asString }, gp(of, "session").asString,
      gp(of, "direct"))
  }

  override func call(_ step: VMap, _ ctrl: VMap) throws -> Any? {
    let opts = gp(step, "opts").asMap
    let what = gp(step, "do").asString ?? ""
    // The last token, or else the last link's URL.
    let token = CorpusCase.changed(.map(CorpusCase.merged(vm(("url", .string(url))), last)), step.entries["token"] ?? .map(VMap()))
    if "abort" == what {
      try BinarySource.abort(client, token.asMap, ctrl)
      return nil
    }
    if "call" == what {
      let args = BinaryTest.needs(ref.point)
      if !LinkSupport.actionOf(ref.point).isEmpty {
        args.entries["$action"] = .string(LinkSupport.actionOf(ref.point))
      }
      let got = try BinaryFeature.SessionRun.operate(ent, ref.op, args, ctrl)
      ent = (got.asList?.items.first ?? got).asNative as? ProjectNameEntityBase ?? ent
      return nil
    }
    let made = try reach(step)
    handle = made
    if "bytes" == what {
      return try made.bytes(opts, ctrl)
    }
    if "link" == what {
      let link = try made.link(ref.way, opts, ctrl)
      url = gp(link, "url").asString ?? url
      return link
    }
    let source = gp(step, "source")
    var given: Any = source.asString ?? CorpusCase.bytesOf(kase, isNil(source) ? .map(VMap()) : source)
    if let type = gp(source.asMap, "type").asString {
      given = BinarySource.bytes(given as? Data ?? Data(), type: type)
    }
    _ = try made.put(given, nil == step.entries["token"] ? opts : CorpusCase.merged(opts, vm(("resume", token))), ctrl)
    return nil
  }

  override func token() throws -> VMap? {
    return try handle?.token()
  }

  override func outcome(_ out: VMap, _ got: Any?, _ token: VMap?) throws -> [String] {
    let link = (got as? VMap).map { Value.map($0) } ?? .noval
    let info = try handle?.info()
    let shown = [("link", link), ("token", token.map { .map($0) } ?? .noval), ("info", info.map { .map($0) } ?? .noval),
      ("record", ent.data)]
    let wrong = shown.flatMap { CorpusCase.differs($0.1, out.entries[$0.0], $0.0) }
    let read = got as? Data ?? Data()
    if let bytes = out.entries["bytes"], read != CorpusCase.bytesOf(kase, bytes) {
      return wrong + ["the \(read.count) byte(s) read are not " + CorpusCase.text(bytes)]
    }
    return wrong
  }
}

final class LinkCorpusTest: XCTestCase {
  private static let slots = LinkSupport.linkSlots(Array(LinkSupport.sessionPlugin.keys))

  // The slot that a case runs on: the first of its kind, by default of one whose link can
  // be asked for again, which no operation moves the bytes of. `apart` says whether its
  // own operation has another key than the one that hands out its link.
  private static func slotOf(_ want: VMap) -> LinkSlot? {
    return slots.first { ref in
      let words = LinkSupport.wordsOf(ref, VMap())
      let kind = gp(want, "kind").asString
      let method = gp(want, "method").asString
      let apart = gp(want, "apart").asBool
      return ref.way == gp(want, "way").asString && (nil == kind ? "record" != ref.kind : kind == ref.kind) &&
        (nil == method || method == gp(ref.point, "method").asString) &&
        isNil(gp(want, "direct")) == LinkSupport.directOps(ref).isEmpty &&
        (true != gp(want, "complete").asBool || nil != ref.complete) &&
        // A link's form takes the encoder that only an SDK with such a body has.
        (true != gp(want, "form").asBool || nil != BinaryTest.probe.getUtility().codec["multipart"]) &&
        (nil == apart || apart == (words["SLOTOP"] != words["LINKOP"]))
    }
  }

  private static func missing(_ kase: VMap) -> String? {
    let want = CorpusCase.mapOf(.map(kase), "slot")
    let session = gp(want, "session").asString.flatMap { LinkSupport.sessionPlugin[$0] }
    return CorpusSupport.lacksOf(kase, ["indirect"] + [session].compactMap { $0 }) ??
      (nil == slotOf(want) ? "a slot like " + CorpusCase.text(want) : nil)
  }

  private static func runCase(_ raw: VMap) throws -> [String] {
    let want = CorpusCase.mapOf(.map(raw), "slot")
    guard let ref = slotOf(want) else { return [] }
    let origin = CorpusCase.merged(CorpusCase.origins, gp(raw, "origin").asMap)
    let words = LinkSupport.wordsOf(ref, origin)
    let now = 1000 * (1 + Int64(Date().timeIntervalSince1970))
    let kase = try CorpusCase.filledIn(.map(raw), now) { words[$0] }.asMap ?? VMap()
    kase.entries["origin"] = .map(origin)
    let stated = gp(kase, "fact")
    let facts = (stated.asList?.items ?? [stated]).map { fact -> VMap in
      let made = vm(("url", .string("link.href")), ("slot", .string(ref.slot)), ("dir", .string(ref.way)))
      if let session = want.entries["session"] {
        made.entries["session"] = session
      }
      if let complete = ref.complete, true == gp(want, "complete").asBool {
        made.entries["complete"] = .map(complete)
      }
      return CorpusCase.merged(made, fact.asMap)
    }
    return LinkSupport.stating(ref, facts) { LinkWorld(kase, ref, facts).runSteps() }
  }

  func testLink() throws {
    try CorpusSupport.runSection("link", LinkCorpusTest.missing, LinkCorpusTest.runCase)
  }

  func testSession() throws {
    try CorpusSupport.runSection("session", LinkCorpusTest.missing, LinkCorpusTest.runCase)
  }
}
