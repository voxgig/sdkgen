// In-memory mock transport for testing without a live server. Serves the
// per-entity fixture data supplied via the test feature options (`entity`) and
// answers CRUD requests the way a REST server would. An optional `net` block
// layers deterministic network-behaviour simulation over the mock.

import Foundation

// The key a list's response transform
// ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
private func testItemEnvelopeKey(_ restf: Value?) -> String? {
  guard case .list(let spec)? = restf, spec.items.count == 3,
        case .string(let each) = spec.items[0], each == "`$EACH`",
        case .string(let body) = spec.items[1], body == "body",
        case .map(let child) = spec.items[2],
        case .string(let merge)? = child.entries["`$MERGE`"],
        merge.count > 3, merge.hasPrefix("`."), merge.hasSuffix("`") else { return nil }
  let key = String(merge.dropFirst(2).dropLast(1))
  guard !key.contains(where: { $0 == "." || $0 == "`" || $0 == "$" }) else { return nil }
  return key
}

// THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
// `transform.res: `body.item`` describes an API that answers {"item": {...}},
// and the response transform unwraps that key on the way back. Returning the
// bare payload means the transform unwraps a property that is not there and
// the caller gets nothing. Mirrors the go/ts/lua/php mocks.
private func testEnvelope(_ ctx: Context, _ data: Value) -> Value {
  if case .noval = data { return data }
  if case .null = data { return data }
  guard let point = ctx.point else { return data }
  guard case .map(let tm)? = point.entries["transform"] else { return data }
  if let key = testItemEnvelopeKey(tm.entries["res"]), case .list(let items) = data {
    return .list(VList(items.items.map { item -> Value in
      let wrapped = VMap()
      wrapped.entries[key] = item
      return .map(wrapped)
    }))
  }
  guard case .string(let spec)? = tm.entries["res"] else { return data }
  // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
  // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
  guard spec.hasPrefix("`body."), spec.hasSuffix("`"), spec.count >= 8 else { return data }
  let inner = String(spec.dropFirst(6).dropLast(1))
  guard !inner.isEmpty else { return data }
  var out = data
  for seg in inner.split(separator: ".", omittingEmptySubsequences: false).reversed() {
    let wrapped = VMap()
    wrapped.entries[String(seg)] = out
    out = .map(wrapped)
  }
  return out
}

private func testHeld(_ src: VMap, _ key: String) -> Bool {
  let v = gp(src, key)
  return !isNil(v) && v != .string("__UNDEFINED__")
}

// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
private func testDeclaredIdField(_ config: VMap?, _ entityName: String) -> String? {
  guard let config = config,
        let field = getpath(.map(config), jtp("entity", entityName, "id", "field")).asString,
        field != "", field != "id" else { return nil }
  return field
}

// The keys besides `id` a record is found by: declared field, then route
// parameter.
private func testOwnIdFields(_ config: VMap?, _ entityName: String) -> [String] {
  let declared = testDeclaredIdField(config, entityName)
  let route = testRouteIdField(config, entityName)
  return (declared.map { [$0] } ?? []) + ("id" == route || route == declared ? [] : [route])
}

private func testActionOf(_ point: VMap?) -> String? {
  return gpath(point, "select", "$action").asString
}

private func testTerminal(_ point: Value) -> Bool {
  return (gp(point, "parts").asList?.items.last?.asString ?? "").hasPrefix("{")
}

// The entity's own endpoint, not a cross-reference from another resource that
// also returns it, by the rule makePoint falls back to: one that no action
// names, then a terminal `{id}`, which marks a record route, then the
// shallower path.
private func testOwnPoint(_ points: Value) -> Value? {
  func depth(_ point: Value) -> Int {
    return gp(point, "parts").asList?.items.count ?? 0
  }

  let all = points.asList?.items ?? []
  let plain = all.filter { nil == testActionOf($0.asMap) }
  let routes = plain.isEmpty ? all : plain
  guard var best = routes.first else { return nil }
  for point in routes {
    if testTerminal(point) != testTerminal(best) ? testTerminal(point) : depth(point) < depth(best) {
      best = point
    }
  }
  return best
}

private func testReqdNames(_ point: Value, _ kind: String) -> [String] {
  let asked = gpath(point, "args", kind).asList?.items ?? []
  return asked.filter { gp($0, "reqd").asBool == true }.compactMap { gp($0, "name").asString }
}

// The parameter the entity's own route ends in, else the one query parameter
// it requires. A route that ends in a literal gives its last parameter, where
// no operation has a better answer.
private func testRouteIdField(_ config: VMap?, _ entityName: String) -> String {
  var fallback: String? = nil
  for opname in ["load", "remove", "update", "patch"] {
    guard let best = testOwnPoint(gpath(config, "entity", entityName, "op", opname, "points")) else { continue }
    let names = testPathParams(best.asMap)
    if testTerminal(best), let last = names.last { return last }
    let reqd = testReqdNames(best, "query")
    if 1 == reqd.count { return reqd[0] }
    fallback = fallback ?? names.last
  }
  return fallback ?? "id"
}

// The record the mock keeps: the request data without `$body`, which only the
// wire carries, and `$action`.
private func testRecord(_ reqdata: VMap) -> VMap {
  let out = VMap()
  for (k, v) in reqdata.entries where k != "$body" && k != "$action" {
    out.entries[k] = v
  }
  return out
}

// Merges what a call gives into a stored record. A list takes the stored one's
// place, where struct's merge joins the two item by item.
private func testTakeOver(_ held: Value, _ given: Value) -> Value {
  testClearLists(held, given)
  return merge(.list(VList([held, given])))
}

private func testClearLists(_ held: Value, _ given: Value) {
  guard let had = held.asMap, let sent = given.asMap else { return }
  for (key, val) in sent.entries {
    let old = gp(had, key)
    if val.isList && old.isList {
      had.entries[key] = .list(VList())
    } else {
      testClearLists(old, val)
    }
  }
}

// The stored records a call means. The route it took may ask for more than the
// one testBuildArgs reads, or take it from the entity. Most seeds name no
// parent, so that rules out only a record that holds another value.
private func testMatching(_ ctx: Context, _ op: Operation, _ entmap: VMap, _ args: VMap?) -> Value {
  let found = select(.map(entmap), testBuildArgs(ctx, op, args))
  guard let point = ctx.point, nil == testActionOf(point) else { return found }

  let idfrom = gpath(ctx.config, "entity", op.entity, "id", "from")
  var ents = found.asList?.items ?? []
  for kind in ["params", "query"] {
    for arg in gpath(point, "args", kind).asList?.items ?? [] {
      let name = gp(arg, "name").asString ?? ""
      if gp(arg, "reqd").asBool != true || name.isEmpty || "id" == name { continue }
      let want = "query" == kind ? gp(args, name) : paramValue(ctx, point, name)
      if isNil(want) { continue }
      let from = gp(idfrom, name).asString
      ents = ents.filter { ent in
        let nested: Value = nil == from ? .noval : getpath(ent, .string(from!))
        let held = [gp(ent, name), nested].filter { !isNil($0) && !isnode($0) }.map { wireText($0) }
        return held.isEmpty || held.contains(wireText(want))
      }
    }
  }
  return .list(ents)
}

// An id is compared as text: the call or the record may hold it as a number.
private func testIdForms(_ given: Value) -> [Value] {
  let val = knownNumber(given)
  let text = wireText(given)
  if !text.isEmpty && text.utf8.allSatisfy({ 48 <= $0 && $0 <= 57 }) {
    return [mapv(("`$LIKE`", .string("^" + text + "$")))]
  }
  return val.isNumber ? [val, .string(text)] : [val]
}

private func testBuildArgs(_ ctx: Context, _ op: Operation, _ args: VMap?) -> Value {
  let opname = op.name

  let cfg: Value = ctx.config == nil ? .noval : .map(ctx.config!)
  let points = getpath(cfg, jtp("entity", ctx.entity!.getName(), "op", opname, "points"))
  let point = testOwnPoint(points) ?? .noval

  // Path AND query: a path-only read misses a query-addressed record
  // (e.g. GET /result?trace_id=), which has no path param at all.
  let compared = ["id"] + testReqdNames(point, "params") + testReqdNames(point, "query")

  let qand = VList()
  let q = VMap()
  q.entries["`$AND`"] = .list(qand)

  let entityName = ctx.entity!.getName()
  let idfrom = getpath(cfg, jtp("entity", entityName, "id", "from"))

  var names: [String] = args == nil ? [] : keysof(.map(args!))

  // With no id in the call, the entity's held id (or composite parts) stands in.
  if args == nil || isNil(gp(args!, "id")) {
    let declared = getpath(cfg, jtp("entity", entityName, "id", "parts")).asList?.items
    let parts: [Value] = declared ?? (opname == "list" ? [] : [.string("id")])
    for part in parts {
      let pname = part.asString ?? stringify(part)
      if !names.contains(pname) && (testHeld(ctx.match, pname) || testHeld(ctx.data, pname)) {
        names.append(pname)
      }
    }
  }

  for key in names {
    if compared.contains(key) {
      let v = paramValue(ctx, ctx.point, key)
      let ka = gp(op.alias, key)

      let qor = VList()
      for form in testIdForms(v) {
        let qm1 = VMap()
        qm1.entries[key] = form
        qor.items.append(.map(qm1))
        if let kas = ka.asString {
          let qm2 = VMap()
          qm2.entries[kas] = form
          qor.items.append(.map(qm2))
        }

        // An alternative, never a replacement: a seed keeping the parameter
        // flat is still found.
        if let kf = getprop(idfrom, .string(key)).asString, kf != key {
          var nest: Value = form
          for seg in kf.split(separator: ".").reversed() {
            let m = VMap()
            m.entries[String(seg)] = nest
            nest = .map(m)
          }
          qor.items.append(nest)
        }
      }

      let qorm = VMap()
      qorm.entries["`$OR`"] = .list(qor)
      qand.items.append(.map(qorm))
    }
  }

  if let explain = ctx.ctrl.explain {
    let tm = VMap()
    tm.entries["query"] = .map(q)
    explain.entries["test"] = .map(tm)
  }

  return .map(q)
}

// A load point that answers bytes under no action: the entity's unnamed read.
private func testUnnamedRead(_ load: Value) -> Bool {
  return testActionOf(load.asMap) == nil && gpath(load, "response", "kind").asString == "raw" &&
    gpath(load, "response", "binary").asBool == true
}

// What a point moves: bytes out of a slot, bytes into one, or a multipart
// body whose binary fields each fill a slot. A raw binary write is a slot's
// when named by its action, or unnamed beside the entity's unnamed read; any
// other is the operation's own body, and a record call like any other.
private func testSlotKind(_ point: VMap?, _ opname: String, _ loads: [Value]) -> String? {
  let writes = opname == "create" || opname == "update" || opname == "patch"
  if opname == "load" && gpath(point, "response", "kind").asString == "raw" &&
    gpath(point, "response", "binary").asBool == true
  {
    return "read"
  }
  if writes && gpath(point, "body", "kind").asString == "raw" && gpath(point, "body", "binary").asBool == true {
    let named = testActionOf(point) != nil
    if named || loads.contains(where: { testUnnamedRead($0) }) {
      return "write"
    }
  }
  if writes && gpath(point, "body", "kind").asString == "multipart" &&
    (gpath(point, "body", "fields").asList?.items ?? []).contains(where: { gp($0, "binary").asBool == true })
  {
    return "parts"
  }
  return nil
}

private func testPathParams(_ point: VMap?) -> [String] {
  return (gp(point, "parts").asList?.items ?? []).compactMap { part -> String? in
    guard let text = part.asString, text.hasPrefix("{"), text.hasSuffix("}"), 2 < text.count,
      !text.dropFirst().dropLast().contains(where: { $0 == "{" || $0 == "}" || $0 == "/" })
    else {
      return nil
    }
    return String(text.dropFirst().dropLast())
  }
}

private func testSeedBytes(_ value: Value) -> Data {
  if let text = value.asString {
    return Data(text.utf8)
  }
  if let list = value.asList {
    return Data(list.items.map { UInt8(truncatingIfNeeded: $0.asInt ?? 0) })
  }
  return bytesOf(value) ?? Data()
}

private func testMintId() -> String {
  return String(
    format: "%04x%04x%04x%04x",
    Int.random(in: 0..<0x10000), Int.random(in: 0..<0x10000),
    Int.random(in: 0..<0x10000), Int.random(in: 0..<0x10000))
}

// The whole request body as bytes, copied: the caller keeps its own buffer.
private func testBodyBytes(_ body: Value) throws -> Data {
  if let reader = body.asNative as? () throws -> Data? {
    var all = Data()
    while let chunk = try reader() {
      all.append(chunk)
    }
    return all
  }
  if let text = body.asString {
    return Data(text.utf8)
  }
  return bytesOf(body) ?? Data()
}

private func testHeader(_ headers: Value, _ name: String) -> String {
  for (key, value) in headers.asMap?.entries ?? [:] where key.lowercased() == name {
    return value.asString ?? ""
  }
  return ""
}

private func testEtagList(_ header: String) -> [String] {
  return header.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

private func testStrong(_ tag: String) -> String {
  return tag.hasPrefix("W/") ? String(tag.dropFirst(2)) : tag
}

// A range of `bytes=a-b`, `bytes=a-` or `bytes=-n`; (-1, -1) when it cannot
// be satisfied. Anything else is ignored, as a server may: the whole answers.
private func testRangeOf(_ header: String, _ size: Int) -> (start: Int, end: Int)? {
  let spec = header.trimmingCharacters(in: .whitespaces).lowercased()
  guard spec.hasPrefix("bytes") else {
    return nil
  }
  let rest = spec.dropFirst("bytes".count).trimmingCharacters(in: .whitespaces)
  guard rest.hasPrefix("=") else {
    return nil
  }
  let parts = rest.dropFirst().split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    .map { $0.trimmingCharacters(in: .whitespaces) }
  guard parts.count == 2, parts.allSatisfy({ part in part.allSatisfy { char in char.isASCII && char.isNumber } }),
    !(parts[0].isEmpty && parts[1].isEmpty)
  else {
    return nil
  }
  if parts[0].isEmpty {
    let last = Int(parts[1]) ?? 0
    return 0 == last || 0 == size ? (start: -1, end: -1) : (start: Swift.max(0, size - last), end: size - 1)
  }
  let start = Int(parts[0]) ?? 0
  let end = parts[1].isEmpty ? size - 1 : (Int(parts[1]) ?? 0)
  if size <= start {
    return (start: -1, end: -1)
  }
  return end < start ? nil : (start: start, end: Swift.min(end, size - 1))
}

// An answer of bytes, read as it arrives, as the platform transport gives one.
private func testBytesAnswer(_ status: Int, _ statusText: String, _ headers: VMap, _ data: Data?) -> Value {
  let res = VMap()
  res.entries["status"] = .int(Int64(status))
  res.entries["statusText"] = .string(statusText)
  res.entries["headers"] = .map(headers)
  res.entries["json"] = .nat({ () -> Value in .noval } as NativeCall0)
  if let data = data {
    var at = 0
    let reader: () throws -> Data? = {
      if data.count <= at {
        return nil
      }
      let end = Swift.min(at + 65536, data.count)
      let chunk = data.subdata(in: at..<end)
      at = end
      return chunk
    }
    res.entries["stream"] = .nat(reader)
  }
  return .map(res)
}

private func testSha(_ algorithm: String, _ data: Data) -> Data {
  if algorithm == "sha-512" {
    let state = TestFeature.Sha512()
    state.update(data)
    return Data(base64Encoded: state.finish()) ?? Data()
  }
  let state = TestFeature.Sha256()
  state.update(data)
  return Data(base64Encoded: state.finish()) ?? Data()
}

private func testTextAnswer(_ status: Int, _ statusText: String, _ text: String) -> Value {
  return testBytesAnswer(status, statusText, vm(("content-type", .string("text/plain"))), Data(text.utf8))
}

// An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
// match what arrived.
private func testDigestHolds(_ header: String, _ data: Data) -> Bool {
  for algorithm in ["sha-256", "sha-512"] {
    for item in header.split(separator: ",") {
      let field = item.trimmingCharacters(in: .whitespaces)
      guard field.lowercased().hasPrefix(algorithm) else { continue }
      let value = field.dropFirst(algorithm.count).trimmingCharacters(in: .whitespaces)
      guard value.hasPrefix("=") else { continue }
      let given = value.dropFirst().trimmingCharacters(in: .whitespaces)
      guard given.hasPrefix(":"), given.hasSuffix(":"), 2 <= given.count else { continue }
      return String(given.dropFirst().dropLast()) == testSha(algorithm, data).base64EncodedString()
    }
  }
  return true
}

// The parts of a multipart body: name, the declared content type, the bytes.
private func testMultipartParts(_ bytes: Data, _ type: String) -> [(name: String, type: String?, data: Data)]? {
  guard let at = type.range(of: "boundary=", options: .caseInsensitive) else {
    return nil
  }
  var boundary = String(type[at.upperBound...])
  if let semi = boundary.firstIndex(of: ";") {
    boundary = String(boundary[..<semi])
  }
  boundary = boundary.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
  let delim = Array(("--" + boundary).utf8)
  let crlfDelim = Array("\r\n".utf8) + delim
  let body = [UInt8](bytes)
  func find(_ needle: [UInt8], _ from: Int) -> Int? {
    if needle.isEmpty || body.count < needle.count { return nil }
    var i = from
    while i + needle.count <= body.count {
      if body[i] == needle[0] && Array(body[i..<(i + needle.count)]) == needle {
        return i
      }
      i += 1
    }
    return nil
  }
  var parts: [(name: String, type: String?, data: Data)] = []
  guard var at = find(delim, 0) else {
    return nil
  }
  while true {
    let start = at + delim.count
    if start + 2 <= body.count && body[start] == 0x2d && body[start + 1] == 0x2d {
      return parts
    }
    guard let next = find(crlfDelim, start), let split = find(Array("\r\n\r\n".utf8), start + 2),
      split < next
    else {
      return nil
    }
    let head = String(decoding: body[(start + 2)..<split], as: UTF8.self)
    var name: String? = nil
    var ctype: String? = nil
    for line in head.components(separatedBy: "\r\n") {
      let lower = line.lowercased()
      if lower.hasPrefix("content-disposition:"), let found = line.range(of: "name=\"") {
        let rest = line[found.upperBound...]
        name = rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
      } else if lower.hasPrefix("content-type:") {
        ctype = String(line.dropFirst("content-type:".count)).trimmingCharacters(in: .whitespaces)
      }
    }
    if let name = name {
      parts.append((name: name, type: ctype, data: Data(body[(split + 4)..<next])))
    }
    at = next + 2
  }
}

public final class TestFeature: BaseFeature, BinaryMock {
  // Where the links that the mock hands out point, and how long one lasts.
  private static let linkOrigin = "https://files.test.invalid"
  private static let linkLasts: Int64 = 3_600_000

  private static let octets = "application/octet-stream"

  private weak var client: ProjectNameSDK?
  private var options: VMap?
  // Requests at once share the records and the call count, under mockLock.
  private let mockLock = NSLock()
  private var netcalls = 0

  // A slot's bytes, kept beside the records and never inside one.
  private final class StoredSlot {
    let data: Data
    let type: String
    var etag: String? = nil
    var digest: String? = nil
    // Seeded with no type: answered as the type the read declares.
    var untyped = false

    init(_ data: Data, _ type: String, _ digest: String? = nil) {
      self.data = data
      self.type = type
      self.digest = digest
    }
  }

  // A file at a URL that a caller gave is none of an entity's.
  private struct SlotKey: Hashable {
    let entity: String
    let id: String
    let slot: String

    init(_ entity: String, _ id: Value, _ slot: String?) {
      self.entity = entity
      self.id = wireText(id)
      self.slot = slot ?? ""
    }
  }

  private let lock = NSLock()
  private var stored: [SlotKey: StoredSlot] = [:]

  // An upload session's bytes as they come in, until the slot has the file.
  private final class HeldUpload {
    var data = Data()
    var size: Int64 = 0
    var complete = false
  }

  // By URL. Nil where the session was ended.
  private var uploads: [String: HeldUpload?] = [:]
  var parts: [String: [VMap?]?] = [:]
  private let secret = testMintId()
  private var seeded = VMap()

  public override init() {
    super.init()
    version = "0.0.1"
    name = "test"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options

    // The records are a copy, since every request clones the client's options.
    let entity = clone(gp(options, "entity")).asMap ?? VMap()
    seeded = entity

    client?.mode = "test"

    lock.lock()
    stored = [:]
    lock.unlock()
    uploads = [:]
    parts = [:]
    seedSlots(gp(options, "binary"))

    // Ensure entity ids are correct.
    _ = walk(.map(entity), { key, val, _, path in
      if path.count == 2, val.isMap, key.asString != nil {
        let rec = val.asMap!
        rec.entries["id"] = .string(strkey(key))
        let declared = testDeclaredIdField(ctx.config, path[0])
        // A seed that says what its route's parameter holds keeps it.
        for idField in testOwnIdFields(ctx.config, path[0]) where idField == declared || isNil(gp(rec, idField)) {
          rec.entries[idField] = .string(strkey(key))
        }
      }
      return val
    }, nil)

    // Requests at once read and write the records one at a time. A body is
    // read only for a record that is there, and outside the lock, as its
    // source can make a request of its own; the answer then looks the record
    // up again.
    let testFetcher: FetcherFunc = { ctx2, fullurl, fetchdef in
      let held = { (body: Data?) -> Value? in
        self.mockLock.lock()
        defer { self.mockLock.unlock() }
        return self.serve(ctx2, fullurl, fetchdef, body)
      }
      return try held(nil) ?? held(testBodyBytes(gp(fetchdef, "body")))!
    }

    // Optional network behaviour simulation over the mock transport.
    let net = gp(options, "net").asMap
    ctx.utility!.fetcher = net == nil ? testFetcher : makeNetsim(net!, testFetcher)
  }

  // Answers nil where it needs the request's body and was not given it.
  private func serve(_ ctx: Context, _ url: String, _ fetchdef: VMap, _ body: Data?) -> Value? {
    if url.hasPrefix(TestFeature.linkOrigin) || true == transferOf(ctx, fetchdef)?.entries["leg"]?.asBool {
      return linkAnswer(ctx, url, fetchdef, body)
    }

    let op = ctx.op!
    let entmap = records(op.entity)
    if let told = far(ctx)?.answer(self, ctx, fetchdef, body) {
      return told.answer
    }

    let loads = gpath(ctx.config, "entity", op.entity, "op", "load", "points").asList?.items ?? []
    let slotkind = testSlotKind(ctx.point, op.name, loads)
    if slotkind == "read" || slotkind == "write" {
      return slotAnswer(ctx, op, entmap, fetchdef, slotkind!, body)
    }
    let unread = slotkind == "parts" && body == nil

    if op.name == "load" {
      let found = testMatching(ctx, op, entmap, ctx.reqmatch)
      let ent = getelem(found, .int(0))
      if isNil(ent) {
        return failed(ctx, 404, "Not found")
      }
      _ = try? delprop(ent, .string("$KEY"))
      return answer(ctx, clone(ent))
    } else if op.name == "list" {
      let found = testMatching(ctx, op, entmap, ctx.reqmatch)
      if isNil(found) {
        return failed(ctx, 404, "Not found")
      }
      if let fl = found.asList {
        for item in fl.items { _ = try? delprop(item, .string("$KEY")) }
      }
      return answer(ctx, clone(found))
    } else if op.name == "update" || op.name == "patch" {
      let found = testMatching(ctx, op, entmap, testRecord(ctx.reqdata))
      let ent = getelem(found, .int(0))
      if isNil(ent) {
        // update miss: 404, never another record
        return failed(ctx, 404, "Not found")
      }
      if unread {
        return nil
      }
      if ent.isMap {
        _ = testTakeOver(ent, .map(testRecord(ctx.reqdata)))
      }
      _ = try? delprop(ent, .string("$KEY"))
      if slotkind == "parts" {
        return partsAnswer(ctx, op.entity, gp(ent, "id"), fetchdef, body!) { self.answer(ctx, clone(ent)) }
      }
      return answer(ctx, clone(ent))
    } else if op.name == "remove" {
      let found = testMatching(ctx, op, entmap, ctx.reqmatch)
      let ent = getelem(found, .int(0))
      // An action has an endpoint of its own, which leaves the record.
      if let entm2 = ent.asMap, nil == testActionOf(ctx.point) {
        let id = gp(entm2, "id")
        _ = try? delprop(.map(entmap), id)
      }
      return respond(ctx, 200, .noval, nil)
    } else if op.name == "create" {
      if unread {
        return nil
      }
      _ = testBuildArgs(ctx, op, ctx.reqdata)
      var id = knownNumber(paramValue(ctx, ctx.point, "id"))
      if isNil(id) {
        id = .string(testMintId())
      }
      let made = clone(.map(testRecord(ctx.reqdata)))
      let stored: Value = nil == testActionOf(ctx.point) ? .noval : gp(entmap, wireText(id))
      let ent = stored.isMap ? testTakeOver(stored, made) : made
      if let entm = ent.asMap {
        entm.entries["id"] = id
        for idField in testOwnIdFields(ctx.config, op.entity) where isNil(gp(entm, idField)) {
          entm.entries[idField] = id
        }
        far(ctx)?.opened(self, ctx, entm)
        entmap.entries[wireText(id)] = .map(entm)
        _ = try? delprop(.map(entm), .string("$KEY"))
        if slotkind == "parts" {
          return partsAnswer(ctx, op.entity, id, fetchdef, body!) { self.answer(ctx, clone(.map(entm))) }
        }
        return answer(ctx, clone(.map(entm)))
      }
      return respond(ctx, 200, ent, nil)
    }

    return failed(ctx, 404, "Unknown operation")
  }

  func respond(_ ctx: Context, _ status: Int, _ data: Value, _ extra: VMap?) -> Value {
    let captured = testEnvelope(ctx, data)
    let res = vm(
      ("status", .int(Int64(status))), ("statusText", .string("OK")),
      ("json", .nat({ () -> Value in captured } as NativeCall0)), ("body", standIn))
    for (k, v) in extra?.entries ?? [:] { res.entries[k] = v }
    return .map(res)
  }

  private func failed(_ ctx: Context, _ status: Int, _ statusText: String) -> Value {
    return respond(ctx, status, .noval, vm(("statusText", .string(statusText))))
  }

  // What an operation answers, with the links that its point hands out.
  private func answer(_ ctx: Context, _ data: Value) -> Value {
    let links = gp(ctx.point, "links").asList?.items ?? []
    return respond(ctx, 200, data, links.isEmpty ? nil : vm(("headers", .map(linked(ctx, data)))))
  }

  private static func describeSlot(_ slot: StoredSlot) -> VMap {
    return vm(("size", .int(Int64(slot.data.count))), ("type", .string(slot.type)),
      ("etag", slot.etag.map { Value.string($0) } ?? .noval))
  }

  @discardableResult
  private static func tagged(_ slot: StoredSlot) -> StoredSlot {
    if slot.etag == nil {
      let sum = testSha("sha-256", slot.data)
      slot.digest = slot.digest ?? "sha-256=:" + sum.base64EncodedString() + ":"
      slot.etag = "\"" + sum.prefix(16).map { String(format: "%02x", $0) }.joined() + "\""
    }
    return slot
  }

  // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
  // A file at a URL that a caller gave is in none.
  public func slots() -> VMap {
    lock.lock()
    defer { lock.unlock() }
    let out = VMap()
    for (key, slot) in stored where !key.entity.isEmpty {
      let ids = out.entries[key.entity]?.asMap ?? VMap()
      let byslot = ids.entries[key.id]?.asMap ?? VMap()
      byslot.entries[key.slot] = .map(TestFeature.describeSlot(TestFeature.tagged(slot)))
      ids.entries[key.id] = .map(byslot)
      out.entries[key.entity] = .map(ids)
    }
    return out
  }

  // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
  // where content is a string (its UTF-8), bytes, or a list of byte values.
  // The entity's unnamed slot is seeded as `$body`. A seeded digest is
  // answered as given, so a test can serve one that does not match.
  public func seedSlots(_ seeds: Value) {
    guard let entities = seeds.asMap else {
      return
    }
    lock.lock()
    defer { lock.unlock() }
    for (entity, idsv) in entities.entries {
      for (id, slotsv) in idsv.asMap?.entries ?? [:] {
        for (slot, seed) in slotsv.asMap?.entries ?? [:] {
          let plain = seed.asMap
          let type = plain.flatMap { gp($0, "type").asString }
          let seeded = StoredSlot(
            testSeedBytes(plain.map { gp($0, "data") } ?? seed),
            type ?? TestFeature.octets,
            plain.flatMap { gp($0, "digest").asString })
          seeded.untyped = type == nil
          stored[SlotKey(entity, .string(id), slot == rawBodyKey ? "" : slot)] = seeded
        }
      }
    }
  }

  // The record a slot point names by its path parameters. A point with none
  // names the entity's one record: the first by key, where more are held.
  private func slotRecord(_ ctx: Context, _ op: Operation, _ entmap: VMap) -> Value {
    let names = testPathParams(ctx.point)
    let ent: Value
    if names.isEmpty {
      guard let first = keysof(.map(entmap)).first else {
        return .noval
      }
      ent = entmap.entries[first] ?? .noval
    } else {
      let args = VMap()
      for name in names {
        args.entries[name] = paramValue(ctx, ctx.point, name)
      }
      ent = getelem(testMatching(ctx, op, entmap, args), .int(0))
    }
    if !isNil(ent) {
      _ = try? delprop(ent, .string("$KEY"))
    }
    return ent
  }

  private func slotAnswer(_ ctx: Context, _ op: Operation, _ entmap: VMap, _ fetchdef: VMap,
    _ way: String, _ body: Data?) -> Value?
  {
    let ent = slotRecord(ctx, op, entmap)
    if isNil(ent) {
      return failed(ctx, 404, "Not found")
    }

    let key = SlotKey(op.entity, gp(ent, "id"), testActionOf(ctx.point))
    let headers = gp(fetchdef, "headers")
    let found = held(key)

    if way == "write" {
      guard let data = body else {
        return nil
      }
      if precondition(found, headers, false) != nil {
        return failed(ctx, 412, "Precondition Failed")
      }
      if !testDigestHolds(testHeader(headers, "repr-digest"), data) {
        return failed(ctx, 400, "Digest Mismatch")
      }
      let type = testHeader(headers, "content-type").trimmingCharacters(in: .whitespaces)
      let slotted = keep(key, StoredSlot(data, type.isEmpty ? TestFeature.octets : type))
      explainSlot(ctx, slotted)
      return respond(ctx, 200, clone(ent), vm(("headers", .map(vm(("etag", .string(slotted.etag ?? "")))))))
    }

    guard let slotted = found else {
      return failed(ctx, 404, "Not found")
    }
    return readAnswer(ctx, slotted, headers, gpath(ctx.point, "response", "media"))
  }

  private func held(_ key: SlotKey) -> StoredSlot? {
    lock.lock()
    defer { lock.unlock() }
    return stored[key].map { TestFeature.tagged($0) }
  }

  @discardableResult
  private func keep(_ key: SlotKey, _ slot: StoredSlot) -> StoredSlot {
    lock.lock()
    defer { lock.unlock() }
    stored[key] = TestFeature.tagged(slot)
    return slot
  }

  // A stored slot, whole or a range of it, as the request's conditions ask.
  private func readAnswer(_ ctx: Context, _ slotted: StoredSlot, _ headers: Value, _ media: Value) -> Value {
    explainSlot(ctx, slotted)

    let size = slotted.data.count
    let unmet = precondition(slotted, headers, true)
    if unmet == 412 {
      return testBytesAnswer(412, "Precondition Failed", VMap(), nil)
    }
    if unmet == 304 {
      return testBytesAnswer(304, "Not Modified", vm(("etag", .string(slotted.etag ?? ""))), nil)
    }

    // What has no type is served as the one the model declares.
    let type = slotted.untyped ? media.asString ?? slotted.type : slotted.type
    let tags = vm(
      ("etag", .string(slotted.etag ?? "")), ("accept-ranges", .string("bytes")),
      ("repr-digest", .string(slotted.digest ?? "")), ("content-type", .string(type)))
    let ifRange = testHeader(headers, "if-range").trimmingCharacters(in: .whitespaces)
    let range = ifRange.isEmpty || ifRange == slotted.etag ? testRangeOf(testHeader(headers, "range"), size) : nil
    if let span = range, span.start < 0 {
      return testBytesAnswer(416, "Range Not Satisfiable", vm(("content-range", .string("bytes */\(size)"))), nil)
    }
    if let span = range {
      tags.entries["content-length"] = .string(String(span.end - span.start + 1))
      tags.entries["content-range"] = .string("bytes \(span.start)-\(span.end)/\(size)")
      return testBytesAnswer(206, "Partial Content", tags, slotted.data.subdata(in: span.start..<(span.end + 1)))
    }
    tags.entries["content-length"] = .string(String(size))
    return testBytesAnswer(200, "OK", tags, slotted.data)
  }

  // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
  private func precondition(_ slot: StoredSlot?, _ headers: Value, _ read: Bool) -> Int? {
    let ifMatch = testHeader(headers, "if-match").trimmingCharacters(in: .whitespaces)
    if !ifMatch.isEmpty {
      guard let slot = slot, ifMatch == "*" || testEtagList(ifMatch).contains(slot.etag ?? "") else {
        return 412
      }
    }
    let ifNone = testHeader(headers, "if-none-match").trimmingCharacters(in: .whitespaces)
    if !ifNone.isEmpty, let slot = slot,
      ifNone == "*" || testEtagList(ifNone).contains(where: { testStrong($0) == testStrong(slot.etag ?? "") })
    {
      return read ? 304 : 412
    }
    return nil
  }

  // A multipart write fills a slot per binary field, named for the field.
  private func partsAnswer(_ ctx: Context, _ entity: String, _ id: Value, _ fetchdef: VMap,
    _ body: Data, _ answer: () -> Value) -> Value
  {
    let binary = (gpath(ctx.point, "body", "fields").asList?.items ?? [])
      .filter { gp($0, "binary").asBool == true }
      .compactMap { gp($0, "name").asString }
    guard let parts = testMultipartParts(body, testHeader(gp(fetchdef, "headers"), "content-type")) else {
      return failed(ctx, 400, "Bad Request")
    }
    for part in parts where binary.contains(part.name) {
      keep(SlotKey(entity, id, part.name),
        StoredSlot(part.data, (part.type ?? "").isEmpty ? TestFeature.octets : part.type!))
    }
    return answer()
  }

  // A record created for an entity nothing seeded is kept for the next call.
  func records(_ entity: String) -> VMap {
    if let found = seeded.entries[entity]?.asMap {
      return found
    }
    let made = VMap()
    seeded.entries[entity] = .map(made)
    return made
  }

  func store(_ entity: String, _ id: Value, _ slot: String, _ data: Data) {
    let made = StoredSlot(data, TestFeature.octets)
    made.untyped = true
    keep(SlotKey(entity, id, slot), made)
  }

  // The far end of uploads in parts, where this SDK has their plugin.
  private func far(_ ctx: Context) -> PartsFar? { ctx.client?.binaryTransfers?.partsFar }

  private static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  // Puts a link into the record, or its headers, for each slot the point names,
  // and with one to write by what its form and its completion take. An action's
  // is always new. Any other record keeps the one it states, and has none for
  // a slot that holds nothing to read.
  func linked(_ ctx: Context, _ answer: Value) -> VMap {
    let headers = VMap()
    for record in answer.asList?.items ?? [answer] {
      let put = { (path: String, value: Value) in
        if path.hasPrefix("header:") {
          headers.entries[path.dropFirst(7).lowercased()] = .string(wireText(value))
        } else {
          _ = try? setpath(record, .string(path), value)
        }
      }
      let lacks = { (path: String) -> Bool in isNil(getpath(record, .string(path))) }

      for fact in gp(ctx.point, "links").asList?.items ?? [] {
        let said = { (name: String) -> String? in gp(fact, name).asString }
        let (url, dir, session) = (said("url")!, said("dir")!, said("session"))
        let key = SlotKey(ctx.op!.entity, gp(record, "id"), said("slot"))
        if let session = session, "write" != dir || nil == ctx.client?.binaryTransfers?.spoken(.string(session)) {
          continue
        }
        if nil == testActionOf(ctx.point) && (!lacks(url) || ("read" == dir && nil == held(key))) {
          continue
        }
        let at = TestFeature.now() + TestFeature.linkLasts
        put(url, .string(minted(key, session ?? dir, at, session == nil ? "" : testMintId())))
        if let expires = said("expires") {
          put(expires, TestFeature.endStated(expires, TestFeature.typeOf(ctx, expires), at))
        }
        if let fields = said("fields") {
          put(fields, mapv(("key", .string(testMintId()))))
        }
        for taken in gpath(fact, "complete", "fields").asMap?.entries.values ?? [] {
          if let path = taken.asString, lacks(path) {
            put(path, .string(testMintId()))
          }
        }
      }
    }
    return headers
  }

  private static func typeOf(_ ctx: Context, _ name: String) -> String {
    let fields = gpath(ctx.config, "entity", ctx.op!.entity, "fields").asList?.items ?? []
    return gp(fields.first { gp($0, "name").asString == name } ?? .noval, "type").asString ?? ""
  }

  // When a link ends, as an answer states it there: how many seconds are left
  // where the name says so, else a time, as a number where the field holds one.
  private static func endStated(_ path: String, _ type: String, _ at: Int64) -> Value {
    if ["in", "seconds", "ttl"].contains(where: { path.lowercased().hasSuffix($0) }) {
      return .int((at - now() + 999) / 1000)
    }
    return type.contains("NUMBER") || type.contains("INTEGER") ? .int(at / 1000) : .string(timeText(at))
  }

  // The link to a slot, for a direction or a kind of upload session, until a
  // time: signed, as storage signs one. Each session has a name of its own.
  private func minted(_ key: SlotKey, _ use: String, _ at: Int64, _ upload: String) -> String {
    let path = "/" + [key.entity, key.id, key.slot].map { escurl(.string($0)) }.joined(separator: "/")
    let sum = testSha("sha-256", Data([secret, use, path, String(at), upload].joined(separator: " ").utf8))
    let named = upload.isEmpty ? "" : "upload=" + upload + "&"
    return TestFeature.linkOrigin + path + "?" + named + "expires=" + String(at) + "&signature="
      + sum.prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  // The slot that a link of the mock's names, when it ends, and its session.
  private static func minting(_ url: String) -> (key: SlotKey, ends: Int64, upload: String) {
    let parts = url.split(separator: "?", omittingEmptySubsequences: false).map(String.init)
    var asked: [String: String] = [:]
    for pair in (parts.count > 1 ? parts[1] : "").split(separator: "&") {
      let named = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      asked[named[0]] = named.count > 1 ? named[1] : ""
    }
    let at = parts[0].split(separator: "/", omittingEmptySubsequences: false).dropFirst(3)
      .map { $0.removingPercentEncoding ?? String($0) }
    let key = 3 == at.count ? SlotKey(at[0], .string(at[1]), at[2]) : SlotKey("", .string(""), "")
    return (key, Int64(asked["expires"] ?? "") ?? 0, asked["upload"] ?? "")
  }

  // What storage beside the API answers at a link: a minted one for the slot
  // it was signed for, one that an answer held for the slot of its call, and
  // one that the caller gave for what was put there.
  private func linkAnswer(_ ctx: Context, _ url: String, _ fetchdef: VMap, _ body: Data?) -> Value? {
    let transfer = transferOf(ctx, fetchdef)
    let fact = gp(transfer, "link")
    if let session = gp(fact, "session").asString {
      return sessionAnswer(ctx, url, fetchdef, session, gp(transfer, "size").asInt, body)
    }
    let writes = "GET" != gp(fetchdef, "method").asString ?? "GET"
    var key = SlotKey("", .string(url), "")
    if let entity = ctx.entity as? ProjectNameEntityBase {
      let data = ctx.result?.resdata ?? .noval
      key = SlotKey(ctx.op!.entity, gp(isNil(data) ? entity.data : data, "id"), gp(fact, "slot").asString)
    }
    if url.hasPrefix(TestFeature.linkOrigin) {
      let minting = TestFeature.minting(url)
      key = minting.key
      if url != minted(key, writes ? "write" : "read", minting.ends, "") {
        return testTextAnswer(403, "Forbidden", "The signature does not match.")
      }
      if minting.ends <= TestFeature.now() {
        return testTextAnswer(403, "Forbidden", "The link has expired.")
      }
    }
    if writes {
      return body.map { linkTakes(ctx, key, gpath(fact, "send", "file").asString, fetchdef, $0) }
    }
    guard let slotted = held(key) else {
      return testTextAnswer(404, "Not found", "The link names no file.")
    }
    return readAnswer(ctx, slotted, gp(fetchdef, "headers"), gp(fact, "media"))
  }

  // What the far end of an upload session answers, at a URL that the mock handed
  // out for one: the plugin of its dialect reads the request and words the answer.
  // The slot gets its file once the whole size is here.
  private func sessionAnswer(_ ctx: Context, _ url: String, _ fetchdef: VMap, _ dialect: String, _ size: Int64?,
    _ body: Data?) -> Value?
  {
    let (key, ends, named) = TestFeature.minting(url)
    var sent: [String: String] = [:]
    for (name, value) in gp(fetchdef, "headers").asMap?.entries ?? [:] { sent[name.lowercased()] = wireText(value) }
    guard let upload = uploads[url] ?? HeldUpload(), !named.isEmpty, TestFeature.now() < ends,
      url == minted(key, dialect, ends, named), let far = ctx.client?.binaryTransfers?.spoken(.string(dialect)),
      let asked = far.asked(gp(fetchdef, "method").asString ?? "GET", sent)
    else {
      return testTextAnswer(404, "Not found", "The URL names no upload session.")
    }

    let append = "append" == asked.phase
    if append && !upload.complete && body == nil {
      return nil
    }
    uploads[url] = .some("abandon" == asked.phase ? nil : upload)
    if append && !upload.complete {
      if asked.offset != upload.size {
        return testTextAnswer(409, "Conflict", "The session holds " + String(upload.size) + " bytes.")
      }
      upload.data.append(body!)
      upload.size += Int64(body!.count)
    }
    if !upload.complete && size == upload.size && (append || !far.signals) {
      upload.complete = true
      store(key.entity, .string(key.id), key.slot, upload.data)
      upload.data = Data()
    }

    let answer = far.answer(FarHeld(
      phase: asked.phase, offset: upload.size, size: size, complete: upload.complete, expires: timeText(ends),
      record: clone(gp(records(key.entity), key.id))))
    let headers = isNil(answer.json) ? VMap() : vm(("content-type", .string("application/json")))
    for (name, value) in answer.headers?.entries ?? [:] { headers.entries[name] = value }
    let told = testBytesAnswer(
      answer.status, "", headers, isNil(answer.json) ? nil : Data(jsonify(answer.json, indent: 0).utf8))
    told.asMap!.entries["json"] = .nat({ () -> Value in answer.json } as NativeCall0)
    return told
  }

  func sent(_ fetchdef: VMap, _ body: Data, _ field: String?) -> FarFile? {
    let media = testHeader(gp(fetchdef, "headers"), "content-type").trimmingCharacters(in: .whitespaces)
    var data = body
    var type: String? = media
    if media.lowercased().hasPrefix("multipart/form-data") {
      let named = (field ?? "").isEmpty ? "file" : field!
      guard let part = testMultipartParts(body, media)?.first(where: { named == $0.name }) else {
        return nil
      }
      (data, type) = (part.data, part.type)
    }
    return FarFile(
      data: data, type: (type ?? "").isEmpty ? TestFeature.octets : type!,
      etag: TestFeature.tagged(StoredSlot(data, "")).etag!)
  }

  // Keeps the file that a write at a link carries, or the part of one.
  private func linkTakes(_ ctx: Context, _ key: SlotKey, _ field: String?, _ fetchdef: VMap, _ body: Data) -> Value {
    guard let file = sent(fetchdef, body, field) else {
      return testTextAnswer(400, "Bad Request", "The form holds no file.")
    }
    let headers = vm(("etag", .string(file.etag)))
    if let taken = far(ctx)?.takes(self, ctx, file) {
      for (name, value) in taken.entries { headers.entries[name] = value }
    } else {
      keep(key, StoredSlot(file.data, file.type))
    }
    return testBytesAnswer(200, "OK", headers, nil)
  }

  private func explainSlot(_ ctx: Context, _ slot: StoredSlot) {
    guard let explain = ctx.ctrl.explain else {
      return
    }
    let test = VMap()
    if let held = explain.entries["test"]?.asMap {
      test.entries = held.entries
    }
    test.entries["slot"] = .map(TestFeature.describeSlot(slot))
    explain.entries["test"] = .map(test)
  }

  private func makeNetsim(_ net: VMap, _ inner: @escaping FetcherFunc) -> FetcherFunc {
    netcalls = 0
    let faults = bodyFaults(gp(net, "body").asMap, foptSleep(net))

    func pickLatency() -> Int {
      let l = gp(net, "latency")
      if isNil(l) { return 0 }
      if let lm = l.asMap {
        let mn = foptInt(lm, "min", 0)
        let mx = foptInt(lm, "max", mn)
        if mx <= mn { return mn }
        return mn + ((mx - mn) >> 1)
      }
      let fixedMs = foptInt(net, "latency", 0)
      return fixedMs < 0 ? 0 : fixedMs
    }

    func sleepMs(_ ctx: Context, _ fetchdef: VMap, _ ms: Int) throws {
      if fwait(net, fetchdef, ms) {
        throw ctx.makeError("request_aborted", "request aborted")
      }
    }

    return { [weak self] ctx, url, fetchdef in
      guard let self = self else { return try inner(ctx, url, fetchdef) }
      self.mockLock.lock()
      self.netcalls += 1
      let call = self.netcalls
      self.mockLock.unlock()

      if foptBool(net, "offline", false) {
        try sleepMs(ctx, fetchdef, pickLatency())
        throw ctx.makeError("netsim_offline", "Simulated network offline (URL was: \"\(url)\")")
      }
      if call <= foptInt(net, "errorTimes", 0) {
        try sleepMs(ctx, fetchdef, pickLatency())
        throw ctx.makeError("netsim_conn", "Simulated connection error (call \(call))")
      }
      if call <= foptInt(net, "failTimes", 0) {
        try sleepMs(ctx, fetchdef, pickLatency())
        let status = foptInt(net, "failStatus", 503)
        let r = VMap()
        r.entries["status"] = .int(Int64(status))
        r.entries["statusText"] = .string("Simulated Failure")
        r.entries["body"] = standIn
        r.entries["json"] = .nat({ () -> Value in .noval } as NativeCall0)
        r.entries["headers"] = .map(VMap())
        return .map(r)
      }
      try sleepMs(ctx, fetchdef, pickLatency())
      let answered = try inner(ctx, url, fetchdef)
      return faults(ctx, answered, fetchdef)
    }
  }
}

// The mock's own SHA-256 and SHA-512 (FIPS 180-4), for the validators of the
// byte store: Foundation has no SHA-2 on every platform the package builds
// for, and the binary feature's digest plugin may be trimmed away.
extension TestFeature {
  final class Sha256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private var h: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    func update(_ chunk: Data) {
      pending.append(contentsOf: chunk)
      length = length &+ UInt64(chunk.count)
      var at = 0
      while 64 <= pending.count - at {
        block(at)
        at += 64
      }
      if 0 < at {
        pending.removeFirst(at)
      }
    }

    func finish() -> String {
      let bits: UInt64 = length &* 8
      pending.append(0x80)
      while pending.count % 64 != 56 {
        pending.append(0)
      }
      for shift in stride(from: 56, through: 0, by: -8) {
        pending.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
      }
      var at = 0
      while at < pending.count {
        block(at)
        at += 64
      }
      pending = []
      var out: [UInt8] = []
      for word in h {
        for shift in stride(from: 24, through: 0, by: -8) {
          out.append(UInt8(truncatingIfNeeded: word >> UInt32(shift)))
        }
      }
      return Data(out).base64EncodedString()
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
      return (x >> n) | (x << (32 - n))
    }

    private func block(_ at: Int) {
      var w = [UInt32](repeating: 0, count: 64)
      for i in 0..<16 {
        var word: UInt32 = 0
        for j in 0..<4 {
          word = (word << 8) | UInt32(pending[at + 4 * i + j])
        }
        w[i] = word
      }
      for i in 16..<64 {
        let a: UInt32 = w[i - 15]
        let b: UInt32 = w[i - 2]
        let s0: UInt32 = Sha256.rotr(a, 7) ^ Sha256.rotr(a, 18) ^ (a >> 3)
        let s1: UInt32 = Sha256.rotr(b, 17) ^ Sha256.rotr(b, 19) ^ (b >> 10)
        let sum: UInt32 = w[i - 16] &+ s0
        w[i] = sum &+ w[i - 7] &+ s1
      }
      var v: [UInt32] = h
      for i in 0..<64 {
        let e: UInt32 = v[4]
        let a: UInt32 = v[0]
        let big1: UInt32 = Sha256.rotr(e, 6) ^ Sha256.rotr(e, 11) ^ Sha256.rotr(e, 25)
        let choose: UInt32 = (e & v[5]) ^ (~e & v[6])
        let part: UInt32 = v[7] &+ big1 &+ choose
        let t1: UInt32 = part &+ Sha256.k[i] &+ w[i]
        let big0: UInt32 = Sha256.rotr(a, 2) ^ Sha256.rotr(a, 13) ^ Sha256.rotr(a, 22)
        let major: UInt32 = (a & v[1]) ^ (a & v[2]) ^ (v[1] & v[2])
        let t2: UInt32 = big0 &+ major
        v = [t1 &+ t2, a, v[1], v[2], v[3] &+ t1, e, v[5], v[6]]
      }
      for i in 0..<8 {
        h[i] = h[i] &+ v[i]
      }
    }
  }

  final class Sha512 {
    private static let k: [UInt64] = [
        0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
        0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
        0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
        0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
        0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
        0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
        0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
        0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
        0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
        0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
        0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
        0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
        0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
        0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
        0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
        0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
        0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
        0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
        0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
        0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
    ]

    private var h: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
    ]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    func update(_ chunk: Data) {
      pending.append(contentsOf: chunk)
      length = length &+ UInt64(chunk.count)
      var at = 0
      while 128 <= pending.count - at {
        block(at)
        at += 128
      }
      if 0 < at {
        pending.removeFirst(at)
      }
    }

    func finish() -> String {
      let bits: UInt64 = length &* 8
      pending.append(0x80)
      while pending.count % 128 != 112 {
        pending.append(0)
      }
      for _ in 0..<8 {
        pending.append(0)
      }
      for shift in stride(from: 56, through: 0, by: -8) {
        pending.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
      }
      var at = 0
      while at < pending.count {
        block(at)
        at += 128
      }
      pending = []
      var out: [UInt8] = []
      for word in h {
        for shift in stride(from: 56, through: 0, by: -8) {
          out.append(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
        }
      }
      return Data(out).base64EncodedString()
    }

    private static func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
      return (x >> n) | (x << (64 - n))
    }

    private func block(_ at: Int) {
      var w = [UInt64](repeating: 0, count: 80)
      for i in 0..<16 {
        var word: UInt64 = 0
        for j in 0..<8 {
          word = (word << 8) | UInt64(pending[at + 8 * i + j])
        }
        w[i] = word
      }
      for i in 16..<80 {
        let a: UInt64 = w[i - 15]
        let b: UInt64 = w[i - 2]
        let s0: UInt64 = Sha512.rotr(a, 1) ^ Sha512.rotr(a, 8) ^ (a >> 7)
        let s1: UInt64 = Sha512.rotr(b, 19) ^ Sha512.rotr(b, 61) ^ (b >> 6)
        let sum: UInt64 = w[i - 16] &+ s0
        w[i] = sum &+ w[i - 7] &+ s1
      }
      var v: [UInt64] = h
      for i in 0..<80 {
        let e: UInt64 = v[4]
        let a: UInt64 = v[0]
        let big1: UInt64 = Sha512.rotr(e, 14) ^ Sha512.rotr(e, 18) ^ Sha512.rotr(e, 41)
        let choose: UInt64 = (e & v[5]) ^ (~e & v[6])
        let part: UInt64 = v[7] &+ big1 &+ choose
        let t1: UInt64 = part &+ Sha512.k[i] &+ w[i]
        let big0: UInt64 = Sha512.rotr(a, 28) ^ Sha512.rotr(a, 34) ^ Sha512.rotr(a, 39)
        let major: UInt64 = (a & v[1]) ^ (a & v[2]) ^ (v[1] & v[2])
        let t2: UInt64 = big0 &+ major
        v = [t1 &+ t2, a, v[1], v[2], v[3] &+ t1, e, v[5], v[6]]
      }
      for i in 0..<8 {
        h[i] = h[i] &+ v[i]
      }
    }
  }
}
