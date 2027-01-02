// What the suites of a file that goes by a link share.

import Foundation

@testable import ProjectNameSdk

// How a slot's link is come by is its kind: an action hands one out at each call, a load
// answers the record that states one, and what a create or an update answered is the only
// record that will. `complete` is the operation that ends a write, as the model states it.
struct LinkSlot: CustomStringConvertible {
  let at: BinaryTest.Slot
  let way: String
  let kind: String
  let complete: VMap?
  let rank: Int

  var entity: String { at.entity }
  var slot: String { at.name }
  var op: String { at.op }
  var point: VMap { at.point }

  var description: String { entity + "." + op + (slot.isEmpty ? "" : ":" + slot) }
}

// A slot's handle, or a link of the caller's own, which is no entity's.
struct LinkHandle {
  let bytes: (VMap?, VMap?) throws -> Data
  let put: (Any, VMap?, VMap?) throws -> Void
  let stream: (VMap?, VMap?) throws -> BinaryReadStream
  let save: (String, VMap?, VMap?) throws -> Void
  let info: () throws -> VMap?
  let token: () throws -> VMap?
  let of: CodecEntities.AnyHandle?

  init(_ handle: CodecEntities.AnyHandle) {
    bytes = handle.bytes
    put = { _ = try handle.put($0, $1, $2) }
    stream = handle.stream
    save = { _ = try handle.save($0, $1, $2) }
    info = handle.info
    token = handle.token
    of = handle
  }

  init(_ far: BinaryFar) {
    bytes = { try far.bytes($0, $1) }
    put = { try far.put($0, $1, $2) }
    stream = { try far.stream($0, $1) }
    save = { try far.save($0, $1, $2) }
    info = { far.info() }
    token = { far.token() }
    of = nil
  }

  func link(_ way: String, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> VMap {
    guard let of = of else {
      throw BinaryTest.Failed(description: "a link hands out no link")
    }
    return try of.link(way, opts, ctrl)
  }
}

enum LinkSupport {
  private static let ops = ["load", "list", "create", "update", "patch", "remove"]
  private static let writes = ["create", "update", "patch"]

  static let sessionPlugin = ["graph": "session-graph", "google": "session-google", "ietf": "session-rufh",
    "tus": "session-tus"]

  static func actionOf(_ point: VMap) -> String {
    return gpath(point, "select", "$action").asString ?? ""
  }

  // The slots, as the generator makes them: each link a point states, by its slot
  // and direction, an action's first, then a plain load's, then a plain create's.
  // One that opens an upload session of `sessions` comes after any to the file.
  static func linkSlots(_ sessions: [String]) -> [LinkSlot] {
    var out: [LinkSlot] = []
    for entity in BinaryTest.sortedKeys(CorpusCase.mapOf(.map(SdkConfig.sharedConfig()), "entity")) {
      guard let make = CodecEntities.entities[entity] else { continue }
      var found: [LinkSlot] = []
      for op in ops {
        for point in BinaryTest.entityPoints(entity, op) {
          let plain = actionOf(point).isEmpty
          let kind = !plain ? "action" : "load" == op ? "load" : "record"
          let rank = !plain ? 0 : "load" == op ? 1 : "create" == op ? 2 : 3
          for link in CorpusCase.listOf(gp(point, "links")).compactMap({ $0.asMap }) {
            let session = gp(link, "session").asString
            let way = gp(link, "dir").asString ?? ""
            if let session = session, "write" != way || !sessions.contains(session) { continue }
            let at = BinaryTest.Slot(entity: entity, make: make, name: gp(link, "slot").asString ?? "", op: op, point: point)
            found.append(LinkSlot(at: at, way: way, kind: kind, complete: gp(link, "complete").asMap,
              rank: rank + (nil == session ? 0 : 4)))
          }
        }
      }
      // A sort of this library keeps no order of its own among equals.
      for one in found.enumerated().sorted(by: { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }).map({ $0.element })
        where !out.contains(where: { $0.entity == entity && $0.slot == one.slot && $0.way == one.way })
      {
        out.append(one)
      }
    }
    return out
  }

  // Whether a link can take a file of the slot in place of the slot's own operation.
  static func linked(_ at: BinaryTest.Slot) -> Bool {
    return ops.flatMap { BinaryTest.entityPoints(at.entity, $0) }.flatMap { CorpusCase.listOf(gp($0, "links")) }
      .contains { "write" == gp($0, "dir").asString && at.name == gp($0, "slot").asString ?? "" }
  }

  // The operations that move the slot's bytes themselves.
  static func directOps(_ ref: LinkSlot) -> [String] {
    let part = "read" == ref.way ? "response" : "body"
    return ("read" == ref.way ? ["load"] : writes).filter { op in
      BinaryTest.entityPoints(ref.entity, op).contains {
        "raw" == gpath($0, part, "kind").asString && true == gpath($0, part, "binary").asBool && ref.slot == actionOf($0)
      }
    }
  }

  // Runs with the slot's links stated as `facts`, in place of the model's.
  static func stating<T>(_ ref: LinkSlot, _ facts: [VMap], _ run: () throws -> T) rethrows -> T {
    let entity = CorpusCase.mapOf(gp(SdkConfig.sharedConfig(), "entity"), ref.entity)
    let links = ref.point.entries["links"]
    let paths = entity.entries["links"]
    defer {
      ref.point.entries["links"] = links
      entity.entries["links"] = paths
    }
    ref.point.entries["links"] = .list(facts.map { .map($0) })
    entity.entries["links"] = .list(CorpusCase.listOf(paths ?? .noval) + facts.map { gp($0, "url") })
    return try run()
  }

  // What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
  // `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
  // hands its link out, and `#ENDOP` for that of the one that completes a write.
  static func wordsOf(_ ref: LinkSlot, _ origin: VMap) -> [String: String] {
    var words: [String: String] = [:]
    for (name, url) in origin.entries {
      words[name.uppercased()] = url.asString
      words[name.uppercased() + "HOST"] = URL(string: url.asString ?? "")?.host
    }
    let key = { (op: String, action: String?) -> String in
      ref.entity + "." + op + (true != action?.isEmpty && nil != action ? ":" + action! : "")
    }
    words["SLOTOP"] = key("read" == ref.way ? "load" : writes.contains(ref.op) ? ref.op : "update", ref.slot)
    words["LINKOP"] = key(ref.op, actionOf(ref.point))
    words["ENDOP"] = key(gp(ref.complete, "op").asString ?? "", gp(ref.complete, "action").asString)
    return words
  }

  // The slot's handle, by its link alone but where an operation moves as many bytes as
  // `direct` itself, or any number where that is none.
  static func handle(_ sdk: ProjectNameSDK, _ ent: ProjectNameEntityBase, _ ref: LinkSlot, _ ways: [String], _ session: String?,
    _ direct: Value) throws -> LinkHandle
  {
    let link = (op: ref.op, action: actionOf(ref.point), session: session.map { [$0] })
    let op = isNil(direct) ? nil : directOps(ref).first
    let ctx = sdk.getUtility().makeContext(["entity": ent], sdk.getRootCtx())
    guard let made = CodecEntities.linked(ent, ctx, ref.slot, Dictionary(ways.map { ($0, link) }, uniquingKeysWith: { $1 }),
      read: "read" == ref.way ? op : nil, write: "read" == ref.way ? nil : op, max: direct.asInt)
    else {
      throw BinaryTest.Failed(description: "this SDK has no handle")
    }
    return LinkHandle(made)
  }
}
