// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity; the
// accessors and binary handles come from the generated CodecEntities.swift.

import Foundation
import XCTest

@testable import ProjectNameSdk

final class CodecTest: XCTestCase {

  struct Arrived {
    let headers: [String: String]
    let body: Data
  }

  // A pair or a part as it must arrive, its content as latin1 text.
  struct Expect: Equatable {
    let name: String
    let value: String
    var filename: String? = nil
    var type: String? = nil
    var file = false
  }

  struct Case {
    let name: String
    let run: (Listener) throws -> Void
  }

  struct CheckFailed: Error, CustomStringConvertible {
    let description: String
  }

  // A loopback origin that keeps each request and answers as the case says.
  final class Listener {
    let base: String
    private let fd: Int32
    private let lock = NSLock()
    private var arrivals: [Arrived] = []
    private var type = "application/json"
    private var body = Data()

    init() {
      // A peer that closes first fails a write, not the process.
      _ = signal(SIGPIPE, SIG_IGN)
      #if os(Linux)
      let sock = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
      #else
      let sock = socket(AF_INET, SOCK_STREAM, 0)
      #endif
      fd = sock
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
          #if os(Linux)
          return bind(sock, sa, len)
          #else
          return Darwin.bind(sock, sa, len)
          #endif
        }
      }
      listen(sock, 8)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) }
      }
      base = "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"
      Thread.detachNewThread { self.serve() }
    }

    func answer(_ type: String, _ body: Data) {
      lock.lock()
      self.type = type
      self.body = body
      lock.unlock()
    }

    func reset() {
      lock.lock()
      arrivals = []
      type = "application/json"
      body = Data()
      lock.unlock()
    }

    func last() -> Arrived? {
      lock.lock()
      defer { lock.unlock() }
      return arrivals.last
    }

    func stop() {
      _ = try? defaultHttpFetch(base + "/codec-stop",
        vm(("method", .string("GET")), ("headers", .map(VMap()))))
      close(fd)
    }

    private func serve() {
      while true {
        let conn = accept(fd, nil, nil)
        if conn < 0 { return }
        let stopped = handle(conn)
        close(conn)
        if stopped { return }
      }
    }

    // One request: its head, then as many body bytes as it declares.
    private func handle(_ conn: Int32) -> Bool {
      var got: [UInt8] = []
      var buf = [UInt8](repeating: 0, count: 65536)
      var headEnd: Int? = nil
      while headEnd == nil {
        let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
        if n <= 0 { return false }
        got.append(contentsOf: buf[0..<n])
        headEnd = CodecTest.find(got, Array("\r\n\r\n".utf8), 0)
      }
      let at = headEnd!
      let lines = CodecTest.lines(Array(got[0..<at]))
      var headers: [String: String] = [:]
      for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        headers[String(line[..<colon]).lowercased()] =
          String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      }
      let sent = CodecTest.requestBody(conn, headers, Array(got[(at + 4)...]))
      let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""

      lock.lock()
      if target != "/codec-stop" {
        arrivals.append(Arrived(headers: headers, body: sent))
      }
      let reply = Data(("HTTP/1.1 200 X\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)" +
        "\r\nConnection: close\r\n\r\n").utf8) + body
      lock.unlock()

      _ = reply.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
      return target == "/codec-stop"
    }
  }

  // A request body as it arrives: within its declared length, or chunked, as
  // a streamed upload of no declared size is sent. A client that waits for
  // leave to send its body is given it.
  static func requestBody(_ conn: Int32, _ headers: [String: String], _ rest: [UInt8]) -> Data {
    if (headers["expect"] ?? "").lowercased() == "100-continue" {
      let go = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
      _ = go.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
    }
    var got = rest
    var buf = [UInt8](repeating: 0, count: 65536)
    func more() -> Bool {
      let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
      if n <= 0 {
        return false
      }
      got.append(contentsOf: buf[0..<n])
      return true
    }
    if !(headers["transfer-encoding"] ?? "").lowercased().contains("chunked") {
      let length = Int(headers["content-length"] ?? "") ?? 0
      while got.count < length && more() {}
      return Data(got.prefix(length))
    }
    var out = Data()
    var at = 0
    while true {
      var end = find(got, [13, 10], at)
      while end == nil && more() {
        end = find(got, [13, 10], at)
      }
      guard let line = end else {
        return out
      }
      let text = String(decoding: got[at..<line], as: UTF8.self)
      let size = Int(text.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "",
        radix: 16) ?? 0
      at = line + 2
      if size <= 0 {
        return out
      }
      while got.count < at + size && more() {}
      out.append(contentsOf: got[at..<Swift.min(got.count, at + size)])
      at += size + 2
    }
  }

  static func find(_ hay: [UInt8], _ needle: [UInt8], _ from: Int) -> Int? {
    if needle.isEmpty || hay.count < needle.count { return nil }
    var i = from
    while i + needle.count <= hay.count {
      if Array(hay[i..<(i + needle.count)]) == needle { return i }
      i += 1
    }
    return nil
  }

  // Byte lines split at CRLF, each as latin1 text.
  static func lines(_ bytes: [UInt8]) -> [String] {
    var out: [String] = []
    var start = 0
    while let at = find(bytes, [13, 10], start) {
      out.append(latin1(Data(bytes[start..<at])))
      start = at + 2
    }
    out.append(latin1(Data(bytes[start..<bytes.count])))
    return out
  }

  static func latin1(_ data: Data) -> String {
    var text = ""
    for byte in data {
      text.unicodeScalars.append(Unicode.Scalar(byte))
    }
    return text
  }

  static func check(_ ok: Bool, _ message: @autoclosure () -> String) throws {
    if !ok { throw CheckFailed(description: message()) }
  }

  static func content(_ name: String) -> Data {
    return Data(("file:" + name).utf8) + Data([0x00, 0xFF, 0x0D, 0x0A, 0x2D, 0x2D])
  }

  // Headers that state a transfer's length, range or condition. A value of a
  // test's own there would spoil it, so a point that requires one goes without.
  static let transferHeaders: Set<String> =
    ["accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range"]

  // What a call on a point needs: a value for each path parameter and each
  // field its selector requires (the match); with its action, the data.
  static func needs(_ point: VMap) -> VMap {
    let out = VMap()
    for part in gp(point, "parts").asList?.items ?? [] {
      if let text = part.asString, text.hasPrefix("{"), text.hasSuffix("}"), 2 < text.count {
        out.entries[String(text.dropFirst().dropLast())] = .string("p1")
      }
    }
    for arg in gpath(point, "args", "params").asList?.items ?? [] {
      if let name = gp(arg, "name").asString {
        out.entries[name] = .string("p1")
      }
    }
    for field in gpath(point, "select", "exist").asList?.items ?? [] {
      if let name = field.asString {
        out.entries[name] = .string("p1")
      }
    }
    for arg in gpath(point, "args", "header").asList?.items ?? [] {
      let name = gp(arg, "name").asString ?? ""
      if transferHeaders.contains((gp(arg, "orig").asString ?? name).lowercased()) {
        out.entries.removeValue(forKey: name)
      }
    }
    return out
  }

  static func needsData(_ point: VMap) -> VMap {
    return merge(needs(point), select(point))
  }

  static func action(_ point: VMap) -> String? {
    return gpath(point, "select", "$action").asString
  }

  static func select(_ point: VMap) -> VMap {
    return action(point).map { vm(("$action", .string($0))) } ?? VMap()
  }

  // The transfer header a call must give to reach an endpoint. The suite has no value for
  // one, so it leaves the endpoint out and says so. A call reaches its operation's only
  // endpoint, and the only one without an action, whatever it lacks.
  static func transferHeader(_ ops: VMap, _ opname: String, _ point: VMap) -> String? {
    let points = (gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? []).compactMap { $0.asMap }
    let rivals = points.filter { action(point) != nil || action($0) == nil }
    if rivals.count < 2 {
      return nil
    }
    let needed = (gpath(point, "select", "exist").asList?.items ?? []).compactMap { $0.asString }
    for arg in gpath(point, "args", "header").asList?.items ?? [] {
      let name = gp(arg, "name").asString ?? ""
      let wire = gp(arg, "orig").asString ?? name
      if needed.contains(name) && transferHeaders.contains(wire.lowercased()) {
        return wire
      }
    }
    return nil
  }

  static func rawBinary(_ side: Value) -> Bool {
    return gp(side, "kind").asString == "raw" && gp(side, "binary").asBool == true
  }

  // An entity's read slots, as the generator makes them: a raw binary load,
  // by its action or ''.
  static func slotReads(_ ops: VMap) -> [String: VMap] {
    var reads: [String: VMap] = [:]
    for pointv in gp(ops.entries["load"] ?? .noval, "points").asList?.items ?? [] {
      guard let point = pointv.asMap, rawBinary(gp(point, "response")) else { continue }
      let name = action(point) ?? ""
      if reads[name] == nil {
        reads[name] = point
      }
    }
    return reads
  }

  // A raw binary write is a slot's by its action, and an unnamed one only
  // beside an unnamed read. Any other is an operation's own body, or an upload
  // session's append.
  static func isSlotWrite(_ ops: VMap, _ point: VMap) -> Bool {
    if !rawBinary(gp(point, "body")) {
      return false
    }
    return action(point) != nil || slotReads(ops)[""] != nil
  }

  // A slot's handle sends by the first of update, patch, and create to write it.
  static func handleSends(_ ops: VMap, _ opname: String, _ point: VMap) -> Bool {
    let writer = ["update", "patch", "create"].first { one in
      (gp(ops.entries[one] ?? .noval, "points").asList?.items ?? []).contains {
        rawBinary(gp($0, "body")) && $0.asMap.flatMap(action) == action(point)
      }
    }
    return writer == opname && isSlotWrite(ops, point)
  }

  static func merge(_ maps: VMap...) -> VMap {
    let out = VMap()
    for map in maps {
      for (key, value) in map.entries {
        out.entries[key] = value
      }
    }
    return out
  }

  static func sorted(_ keys: [String]) -> [String] {
    return keys.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
  }

  static func op(_ ent: ProjectNameEntityBase, _ opname: String, _ args: VMap) throws -> Value {
    switch opname {
    case "load": return try ent.load(args, nil)
    case "create": return try ent.create(args, nil)
    case "update": return try ent.update(args, nil)
    case "patch": return try ent.patch(args, nil)
    default: throw CheckFailed(description: "no operation " + opname)
    }
  }

  static func client(_ net: Listener) throws -> ProjectNameSDK {
    return try ProjectNameSDK(SdkRunner.atPath(vm(("base", .string(net.base)), ("auth", .map(vm(("active", .bool(false))))))))
  }

  // The data a form or multipart point is sent, and the parts it must arrive as.
  static func plan(_ body: VMap) -> (data: VMap, expect: [Expect]) {
    let data = VMap()
    var expect: [Expect] = []
    let form = gp(body, "kind").asString == "form"
    for fieldv in gp(body, "fields").asList?.items ?? [] {
      guard let field = fieldv.asMap, let name = gp(field, "name").asString else { continue }
      if gp(field, "binary").asBool == true {
        let type: String? = form ? nil : (gp(field, "media").asString ?? "application/octet-stream")
        data.entries[name] = .nat(BinarySource.bytes(content(name),
          name: "/local/dir/" + name + ".bin", type: type))
        let parts = name.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" })
        expect.append(form ? Expect(name: name, value: latin1(content(name))) :
          Expect(name: name, value: latin1(content(name)), filename: String(parts.last ?? "") + ".bin", type: type,
            file: true))
      } else if gp(field, "style").asString == "deepObject" {
        let list = gp(field, "list").asBool == true
        let inner = Value.list([.map(vm(("e", .list([.string("f")]))))])
        let held: Value = list ? .list([.string("a"), .string("b c")])
          : .map(vm(("a", .string("b c")), ("d", inner)))
        data.entries[name] = held
        expect.append(Expect(name: name + (list ? "[]" : "[a]"), value: list ? "a" : "b c"))
        expect.append(Expect(name: name + (list ? "[]" : "[d][0][e][]"), value: list ? "b c" : "f"))
      } else if gp(field, "list").asBool == true {
        data.entries[name] = .list([.string("a"), .string("b c")])
        expect.append(Expect(name: name, value: "a"))
        expect.append(Expect(name: name, value: "b c"))
      } else if let join = gp(field, "join").asString {
        data.entries[name] = .list([.string("a"), .string("b")])
        expect.append(Expect(name: name, value: "a" + join + "b"))
      } else {
        let text = "v\"" + name + "\r\n"
        data.entries[name] = .string(text)
        expect.append(Expect(name: name, value: latin1(Data(text.utf8))))
      }
    }
    return (data: data, expect: expect)
  }

  static func multipart(_ arrived: Arrived) throws -> [Expect] {
    let type = arrived.headers["content-type"] ?? ""
    guard let at = type.range(of: "boundary=") else {
      throw CheckFailed(description: "no boundary in " + type)
    }
    let boundary = String(type[at.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
    let delim = Array(("--" + boundary).utf8)
    let body = Array(arrived.body)
    let close = delim + Array("--\r\n".utf8)
    try check(close.count <= body.count && Array(body[(body.count - close.count)...]) == close,
      "the body does not close")

    var marks: [Int] = []
    var from = 0
    while let mark = find(body, delim, from) {
      marks.append(mark)
      from = mark + delim.count
    }

    var parts: [Expect] = []
    for i in 0..<max(0, marks.count - 1) {
      let chunk = Array(body[(marks[i] + delim.count)..<marks[i + 1]])
      guard let at = find(chunk, Array("\r\n\r\n".utf8), 0), 2 <= at, at + 6 <= chunk.count else {
        throw CheckFailed(description: "a part without a head")
      }
      let head = lines(Array(chunk[2..<at]))
      let content = latin1(Data(chunk[(at + 4)..<(chunk.count - 2)]))
      let disposition = "Content-Disposition: form-data; name=\""
      guard let line = head.first(where: { $0.hasPrefix(disposition) }) else {
        throw CheckFailed(description: "a part without a disposition: " + head.joined(separator: " | "))
      }
      let rest = String(line.dropFirst(disposition.count))
      let name = rest.split(separator: "\"", maxSplits: 1, omittingEmptySubsequences: false)
        .first.map(String.init) ?? ""
      var filename: String? = nil
      if let fat = rest.range(of: "; filename=\"") {
        filename = String(rest[fat.upperBound...]).split(separator: "\"", maxSplits: 1,
          omittingEmptySubsequences: false).first.map(String.init)
      }
      let ctype = head.first(where: { $0.hasPrefix("Content-Type: ") })
        .map { String($0.dropFirst("Content-Type: ".count)) }
      parts.append(filename == nil ? Expect(name: name, value: content) :
        Expect(name: name, value: content, filename: filename, type: ctype, file: true))
    }
    return parts
  }

  static func form(_ arrived: Arrived) -> [Expect] {
    if arrived.body.isEmpty { return [] }
    return Array(arrived.body).split(separator: 0x26, omittingEmptySubsequences: false).map {
      pair -> Expect in
      let halves = pair.split(separator: 0x3d, maxSplits: 1, omittingEmptySubsequences: false)
      return Expect(name: unescape(Array(halves[0])),
        value: 1 < halves.count ? unescape(Array(halves[1])) : "")
    }
  }

  // The bytes of a form-escaped text, as latin1.
  static func unescape(_ text: [UInt8]) -> String {
    var bytes: [UInt8] = []
    var i = 0
    while i < text.count {
      if text[i] == 0x2b {
        bytes.append(0x20)
      } else if text[i] == 0x25, i + 2 < text.count,
        let byte = UInt8(latin1(Data(text[(i + 1)...(i + 2)])), radix: 16)
      {
        bytes.append(byte)
        i += 2
      } else {
        bytes.append(text[i])
      }
      i += 1
    }
    return latin1(Data(bytes))
  }

  static let writes = ["create", "update", "patch"]

  static func labelOf(_ ename: String, _ opname: String, _ point: VMap) -> String {
    return ename + "." + opname + (action(point).map { ":" + $0 } ?? "")
  }

  static func isCoded(_ side: Value) -> Bool {
    return ["form", "multipart", "raw"].contains(gp(side, "kind").asString ?? "")
  }

  // Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
  // sends the body of a write and reads the answer of a load.
  static func coded() -> [(label: String, driven: Bool)] {
    var out: [(label: String, driven: Bool)] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for ename in sorted(entities.entries.keys) {
      let ops = gp(entities.entries[ename] ?? .noval, "op").asMap ?? VMap()
      for opname in sorted(ops.entries.keys) {
        for pointv in gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? [] {
          guard let point = pointv.asMap else { continue }
          let sends = isCoded(gp(point, "body"))
          let answers = isCoded(gp(point, "response"))
          if sends || answers {
            let driven = (sends && writes.contains(opname)) || (answers && opname == "load")
            out.append((label: labelOf(ename, opname, point), driven: driven))
          }
        }
      }
    }
    return out
  }

  // The cases, and the label of each endpoint left out with a line that names it.
  static func cases() -> (cases: [Case], left: [(label: String, line: String)]) {
    var out: [Case] = []
    var left: [(label: String, line: String)] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()

    for ename in sorted(entities.entries.keys) {
      guard let make = CodecEntities.entities[ename] else { continue }
      let ops = gp(entities.entries[ename] ?? .noval, "op").asMap ?? VMap()

      for opname in sorted(ops.entries.keys) {
        for pointv in gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? [] {
          guard let point = pointv.asMap else { continue }
          let act = action(point)
          let label = labelOf(ename, opname, point)
          let rb = gp(point, "body").asMap ?? VMap()
          let rs = gp(point, "response").asMap ?? VMap()
          let rbkind = gp(rb, "kind").asString ?? ""
          let sends = writes.contains(opname)

          if let header = transferHeader(ops, opname, point) {
            if isCoded(gp(point, "body")) || isCoded(gp(point, "response")) {
              left.append((label: label, line: "codec: \(label) left out, its endpoint requires \(header)"))
            }
            continue
          }

          if (rbkind == "form" || rbkind == "multipart") && sends {
            out.append(Case(name: label + " sends a " + rbkind + " body") { net in
              let planned = plan(rb)
              net.answer("application/json", Data("{\"id\":\"p1\"}".utf8))
              _ = try op(make(client(net)), opname, merge(needsData(point), planned.data))
              guard let arrived = net.last() else { throw CheckFailed(description: "nothing arrived") }
              if rbkind == "form" {
                try check(arrived.headers["content-type"] == gp(rb, "media").asString,
                  "content-type " + (arrived.headers["content-type"] ?? "none"))
              }
              let got: [Expect]
              if rbkind == "form" {
                got = form(arrived)
              } else {
                got = try multipart(arrived)
              }
              let names = Set(planned.expect.map { $0.name })
              let kept = got.filter { names.contains($0.name) }
              try check(kept == planned.expect, "arrived \(kept), expected \(planned.expect)")
            })
          }

          // An upload session's append is its driver's, not a slot. A raw
          // binary body that is no slot is the operation's own, sent as `$body`.
          if rbkind == "raw" && sends && !session(make) {
            let binary = gp(rb, "binary").asBool == true
            let slot = binary && handleSends(ops, opname, point)
            let kind = binary ? "binary" : "text"
            let through = binary && !slot ? " through its operation" : ""
            out.append(Case(name: label + " sends a raw " + kind + " body" + through) { net in
              net.answer("application/json", Data("{\"id\":\"p1\"}".utf8))
              let ent = try make(client(net))
              _ = ent.data(Value.map(needs(point)))
              _ = ent.matchv(Value.map(needs(point)))
              if slot {
                guard let handle = CodecEntities.handle(ent, act) else {
                  throw CheckFailed(description: "no binary handle")
                }
                let got = try handle.put(BinarySource.bytes(content(label), type: gp(rb, "media").asString), nil, nil)
                try check(got === ent, "put did not resolve to the entity")
                try check(net.last()?.body == content(label), "the bytes did not arrive")
              } else if binary {
                let source = BinarySource.bytes(content(label), type: gp(rb, "media").asString)
                let got = try op(ent, opname, merge(needsData(point), vm(("$body", .nat(source)))))
                try check((got.asNative as? ProjectNameEntityBase) === ent, opname + " did not resolve to the entity")
                try check(net.last()?.body == content(label), "the bytes did not arrive")
              } else {
                let text = "text \"" + label + "\"\n"
                _ = try op(ent, opname, merge(needsData(point), vm(("$body", .string(text)))))
                try check(net.last().map { String(decoding: $0.body, as: UTF8.self) } == text,
                  "the text did not arrive")
              }
              try check(net.last()?.headers["content-type"] == gp(rb, "media").asString,
                "content-type " + (net.last()?.headers["content-type"] ?? "none"))
            })
          }

          if rbkind == "raw" && sends {
            out.append(Case(name: label + " refuses a bare stream past limit.buffer, read no further") { net in
              let small = try ProjectNameSDK(SdkRunner.atPath(vm(
                ("base", .string(net.base)), ("auth", .map(vm(("active", .bool(false))))), ("limit", .map(vm(("buffer", .int(1024))))))))
              var pulled = 0
              let reader: () throws -> Data? = {
                if 64 <= pulled {
                  return nil
                }
                pulled += 1
                return Data(count: 512)
              }
              let ent = make(small)
              _ = ent.data(Value.map(needs(point)))
              _ = ent.matchv(Value.map(needs(point)))
              var refused: ProjectNameError? = nil
              do {
                _ = try op(ent, opname, merge(needsData(point), vm(("$body", .nat(reader)))))
              } catch let err as ProjectNameError {
                refused = err
              }
              try check(refused?.code == "binary_too_large", refused?.code ?? "none")
              try check(refused?.message.contains("BinarySource.stream(") == true, refused?.message ?? "")
              try check(pulled <= 4, "the stream was read on to chunk \(pulled)")
              try check(net.last() == nil, "the body was sent")

              net.answer("application/json", Data("{\"id\":\"p1\"}".utf8))
              var sent = false
              let whole: () throws -> Data? = {
                if sent {
                  return nil
                }
                sent = true
                return Data(count: 1024)
              }
              _ = try op(ent, opname, merge(needsData(point), vm(("$body", .nat(whole)))))
              try check(net.last()?.body.count == 1024, "the whole stream was not sent")
            })
          }

          if gp(rs, "kind").asString == "raw" && opname == "load" {
            let binary = gp(rs, "binary").asBool == true
            let media = gp(rs, "media").asString ?? "application/octet-stream"
            out.append(Case(name: label + " reads a raw " + (binary ? "binary" : "text") + " body") { net in
              let ent = try make(client(net))
              _ = ent.data(Value.map(needs(point)))
              _ = ent.matchv(Value.map(needs(point)))
              if binary {
                net.answer(media, content(label))
                guard let handle = CodecEntities.handle(ent, act) else {
                  throw CheckFailed(description: "no binary handle")
                }
                let read = try handle.bytes(nil, nil)
                try check(read == content(label), "the bytes read differ")
                var code = ""
                do {
                  _ = try ent.load(needsData(point), nil)
                } catch let err as ProjectNameError {
                  code = err.code
                }
                try check(code == "binary_sink_required", "the plain load was not refused: " + code)
              } else {
                net.answer(media, Data(("café " + label).utf8))
                let explain = VMap()
                let got = try ent.load(needsData(point), vm(("explain", .map(explain))))
                try check((got.asNative as? ProjectNameEntityBase) === ent, "load did not resolve to the entity")
                try check(gp(ent.data(nil), "$body").asString == "café " + label, "the text read differs")
                try check(gp(explain.entries["result"] ?? .noval, "text").asString == "café " + label,
                  "the result's text differs")
              }
            })
          }
        }
      }
    }
    return (cases: out + storeCases(), left: left)
  }

  static func failure(_ run: () throws -> Void) -> ProjectNameError? {
    do {
      try run()
    } catch let err as ProjectNameError {
      return err
    } catch {
      return nil
    }
    return nil
  }

  // The status an answer carried, from the explain record of its call.
  static func status(_ explain: VMap) -> Int64? {
    let result = explain.entries["result"] ?? .noval
    if let held = result.asNative as? Result {
      return Int64(held.status)
    }
    return gp(result, "status").asInt
  }

  // The slots of an entity that answer bytes, by name, and the write points
  // of any binary field, so the test feature's byte store is driven offline.
  static func storeCases() -> [Case] {
    var out: [Case] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for ename in sorted(entities.entries.keys) {
      guard let make = CodecEntities.entities[ename] else { continue }
      let ops = gp(entities.entries[ename] ?? .noval, "op").asMap ?? VMap()
      func points(_ opname: String) -> [VMap] {
        return (gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? []).compactMap { $0.asMap }
          .filter { transferHeader(ops, opname, $0) == nil }
      }
      if let plainCreate = points("create").first(where: {
          action($0) == nil && isNil(gp($0, "body")) && gpath($0, "response", "kind").asString != "raw"
        }),
        let plainLoad = points("load").first(where: {
          action($0) == nil && gpath($0, "response", "kind").asString != "raw" && gp($0, "active").asBool != false
        })
      {
        out.append(Case(name: ename + ": a record created where nothing was seeded is kept") { _ in
          let client = try ProjectNameSDK.testSDK(nil, nil)
          let made = make(client)
          let carried = needs(plainLoad)
          carried.entries["id"] = nil
          _ = try made.create(merge(carried, needs(plainCreate), vm(("title", .string("kept")))), nil)
          let id = gp(made.data(nil), "id")
          let again = make(client)
          _ = try again.load(merge(needs(plainLoad), vm(("id", id))), nil)
          try check(gp(again.data(nil), "id") == id, "the created record was not kept")
        })
      }

      let reads = slotReads(ops).filter { transferHeader(ops, "load", $0.value) == nil }

      // A non-throwing data() keeps the record and holds the refusal for the
      // next operation to raise.
      if !reads.isEmpty {
        out.append(Case(name: ename + ": data() refuses a binary source, and keeps the record it had") { net in
          let ent = try make(client(net))
          _ = ent.data(.map(vm(("title", .string("kept")))))
          _ = ent.data(.map(vm(("title", .string("lost")),
            ("meta", .map(vm(("file", .nat(BinarySource.bytes("x")))))))))
          try check(gp(ent.data(nil), "title").asString == "kept", "the record changed")
          let refused = ent.dataRefusal
          try check(refused?.code == "binary_source_refused", refused?.code ?? "none")
          try check(refused?.message.contains("meta.file") == true, refused?.message ?? "")
        })
      }

      func seeded(_ point: VMap, _ binary: VMap?, _ headers: VMap? = nil, _ write: VMap? = nil)
        -> ProjectNameEntityBase
      {
        let testopts = vm(("entity", .map(vm((ename, .map(vm(("p1", .map(needs(point))))))))))
        if let binary = binary {
          testopts.entries["binary"] = .map(binary)
        }
        let sdkopts = headers.map {
          vm(("headers", .map($0)), ("feature", .map(vm(("binary", .map(vm(("active", .bool(false)))))))))
        }
        let ent = make(try! ProjectNameSDK.testSDK(testopts, SdkRunner.atPath(sdkopts)))
        _ = ent.data(.map(needs(point)))
        _ = ent.matchv(.map(merge(needs(point), write.map(needs) ?? VMap())))
        return ent
      }

      for (slot, point) in reads.sorted(by: { $0.key < $1.key }) {
        let media = gpath(point, "response", "media").asString ?? "application/octet-stream"
        let key = slot.isEmpty ? "$body" : slot
        func seed(_ data: String) -> VMap {
          return vm((ename, .map(vm(("p1", .map(vm((key, .map(vm(("data", .string(data)),
            ("type", .string(media))))))))))))
        }

        out.append(Case(name: ename + ": slot \"" + slot + "\" never written answers 404, and a seeded one its bytes") { _ in
          guard let empty = CodecEntities.handle(seeded(point, nil), slot.isEmpty ? nil : slot) else {
            throw CheckFailed(description: "no binary handle")
          }
          try check(failure { _ = try empty.bytes(nil, nil) }?.status == 404, "a missing slot answered")
          guard let full = CodecEntities.handle(seeded(point, seed("seed\u{0}" + slot)), slot.isEmpty ? nil : slot) else {
            throw CheckFailed(description: "no binary handle")
          }
          try check(try full.bytes(nil, nil) == Data(("seed\u{0}" + slot).utf8), "the seed differs")
        })

        let writePoint = ["update", "patch", "create"].flatMap { o in points(o).map { (op: o, point: $0) } }
          .first { (action($0.point) ?? "") == slot && isSlotWrite(ops, $0.point) }

        out.append(Case(name: ename + ": slot \"" + slot + "\" answers the store's table of conditions and ranges") { _ in
          let etag = "\"" + testEtag(Data("0123456789".utf8)) + "\""
          func read(_ headers: [(String, String)], _ given: ProjectNameEntityBase? = nil) throws -> String {
            let ent = given ?? seeded(point, seed("0123456789"), VMap(headers.map { ($0.0, Value.string($0.1)) }))
            guard let handle = CodecEntities.handle(ent, slot.isEmpty ? nil : slot) else {
              throw CheckFailed(description: "no binary handle")
            }
            let explain = VMap()
            do {
              let got = try handle.bytes(nil, vm(("explain", .map(explain))))
              let answered = status(explain)
              return answered == 200 || answered == 206 ? latin1(got) : String(answered ?? -1)
            } catch let err as ProjectNameError {
              return String(err.status)
            }
          }
          // The core read takes a 200 alone: a range a caller's header asks
          // for is answered 206 and refused by its status. The partial
          // bodies are the binary suite's store cases.
          let rows: [([(String, String)], String)] = [
            ([], "0123456789"),
            ([("range", "bytes=2-4")], "206"),
            ([("range", "bytes=7-")], "206"),
            ([("range", "bytes=-3")], "206"),
            ([("range", "bytes=8-20")], "206"),
            ([("range", "bytes=-20")], "206"),
            ([("range", "bytes=10-")], "416"),
            ([("range", "bytes=-0")], "416"),
            ([("range", "bytes=4-2")], "0123456789"),
            ([("range", "bytes=0-1,4-5")], "0123456789"),
            ([("if-none-match", etag)], "304"),
            ([("if-none-match", "\"other\", W/" + etag)], "304"),
            ([("if-none-match", "\"other\"")], "0123456789"),
            ([("if-match", "\"other\"")], "412"),
            ([("if-match", etag)], "0123456789"),
            ([("if-match", "W/" + etag)], "412"),
            ([("range", "bytes=0-0"), ("if-range", "\"other\"")], "0123456789"),
            ([("range", "bytes=0-0"), ("if-range", etag)], "206"),
          ]
          for (headers, expected) in rows {
            let got = try read(headers)
            try check(got == expected, "\(headers): \(got), expected \(expected)")
          }

          // A route with no parameter keeps the explain record it finds, whose
          // map the caller may be reading.
          let held = vm((ename, .map(vm(("p1", .map(needs(point)))))))
          let store = try ProjectNameSDK.testSDK(
            vm(("entity", .map(held)), ("binary", .map(seed("0123456789")))), nil)
          let earlier = vm(("query", .string("q")))
          let explained = vm(("test", .map(earlier)))
          let ctx = store.getUtility().makeContext(
            ["opname": "load", "ctrl": vm(("explain", .map(explained)))], store.getRootCtx())
          ctx.op = Operation(vm(("entity", .string(ename)), ("name", .string("load")), ("input", .string("match"))))
          let routed = VMap(point.entries)
          routed.entries["parts"] = .list(VList([.string("one")]))
          ctx.point = routed
          let answered = try store.getUtility().fetcher(ctx, "http://mock.test/",
            vm(("method", .string("GET")), ("headers", .map(VMap()))))
          try check(gp(answered, "status").asInt == 200, "the route with no parameter did not answer")
          try check(Array(earlier.entries.keys) == ["query"], "the earlier explain record changed")
          try check(CodecTest.sorted(Array(gp(explained, "test").asMap?.entries.keys ?? [])) == ["query", "slot"],
            "the explain record holds " + jsonify(.map(explained), indent: 0))

          guard let write = writePoint?.point else {
            return
          }
          func put(_ headers: [(String, String)]) -> Int? {
            let ent = seeded(point, seed("0123456789"), VMap(headers.map { ($0.0, Value.string($0.1)) }), write)
            return failure {
              _ = try CodecEntities.handle(ent, slot.isEmpty ? nil : slot)?
                .put(BinarySource.bytes(Data([0, 255, 1]), type: "image/png"), nil, nil)
            }?.status
          }
          try check(put([("if-match", "\"other\"")]) == 412, "if-match other")
          try check(put([("if-none-match", "*")]) == 412, "if-none-match *")
          try check(put([("repr-digest", "sha-256=:AAAA:")]) == 400, "a wrong digest")
          try check(put([("if-match", etag)]) == nil, "if-match the etag")
          let plain = seeded(point, seed("0123456789"), nil, write)
          _ = try CodecEntities.handle(plain, slot.isEmpty ? nil : slot)?
            .put(BinarySource.bytes(Data([0, 255, 1]), type: "image/png"), nil, nil)
          try check(try read([], plain) == latin1(Data([0, 255, 1])), "the write was not read back")
        })
      }

      for opname in ["create", "update", "patch"] {
        for point in points(opname) {
          let slot = action(point) ?? ""
          if isSlotWrite(ops, point), let readPoint = reads[slot] {
            out.append(Case(name: ename + "." + opname + ": slot \"" + slot + "\" round-trips offline, outside the record") { _ in
              let client = try ProjectNameSDK.testSDK(
                vm(("entity", .map(vm((ename, .map(vm(("p1", .map(needs(readPoint)))))))))), nil)
              let ent = make(client)
              _ = ent.data(.map(needs(readPoint)))
              _ = ent.matchv(.map(merge(needs(readPoint), needs(point))))
              let bytes = content("offline " + slot)
              guard let handle = CodecEntities.handle(ent, slot.isEmpty ? nil : slot) else {
                throw CheckFailed(description: "no binary handle")
              }
              try check(try handle.put(BinarySource.bytes(bytes), nil, nil) === ent, "put did not resolve to the entity")
              try check(try handle.bytes(nil, nil) == bytes, "the bytes read back differ")
              try check(!jsonify(ent.data(nil), indent: 0).contains("offline"), "the bytes reached the record")
              let store = client.features.compactMap { $0 as? TestFeature }.first?.slots()
              // An unnamed slot's key is the empty string, which a path cannot hold.
              let described = gpath(store, ename, "p1").asMap?.entries[slot]?.asMap
              try check(described.map { CodecTest.sorted(Array($0.entries.keys)) } == ["etag", "size", "type"],
                "the store describes " + jsonify(.map(described ?? VMap()), indent: 0))
              try check(gp(described, "size").asInt == Int64(bytes.count), "size")
            })
          }
          // A raw binary body that is no slot is the operation's own: in test
          // mode it answers as declared, a record or text, and no bytes are kept.
          if rawBinary(gp(point, "body")) && !isSlotWrite(ops, point) && !session(make) {
            out.append(Case(name: ename + "." + opname + ": a plain raw binary body answers a record offline") { _ in
              let client = try ProjectNameSDK.testSDK(
                vm(("entity", .map(vm((ename, .map(vm(("p1", .map(needs(point)))))))))), nil)
              let ent = make(client)
              if opname != "create" {
                _ = ent.data(.map(needs(point)))
                _ = ent.matchv(.map(needs(point)))
              }
              let source = BinarySource.bytes(content("plain " + opname), type: gpath(point, "body", "media").asString)
              let got = try op(ent, opname, merge(needsData(point), vm(("$body", .nat(source)))))
              try check((got.asNative as? ProjectNameEntityBase) === ent, opname + " did not resolve to the entity")
              let record = ent.data(nil)
              try check(gpath(point, "response", "kind").asString == "raw" || !isNil(gp(record, "id")),
                "the record has no id: " + jsonify(record, indent: 0))
              try check(!jsonify(record, indent: 0).contains("plain "), "the bytes reached the record")
              let store = client.features.compactMap { $0 as? TestFeature }.first?.slots()
              try check(gp(store, ename).asMap?.entries.isEmpty ?? true,
                "the bytes were kept: " + jsonify(.map(store ?? VMap()), indent: 0))
            })
          }
          if gpath(point, "body", "kind").asString == "multipart" && opname == "create" {
            for field in (gpath(point, "body", "fields").asList?.items ?? []) where gp(field, "binary").asBool == true {
              guard let name = gp(field, "name").asString, let readPoint = reads[name] else { continue }
              out.append(Case(name: ename + ".create: multipart field \"" + name + "\" fills its slot offline") { _ in
                let client = try ProjectNameSDK.testSDK(vm(("entity", .map(vm((ename, .map(VMap())))))), nil)
                let bytes = content("part " + name)
                let ent = make(client)
                let args = merge(needsData(point),
                  vm((name, .nat(BinarySource.bytes(bytes, type: gp(field, "media").asString)))))
                _ = try ent.create(args, nil)
                try check(!jsonify(ent.data(nil), indent: 0).contains("part "), "the bytes reached the record")
                let made = ent.data(nil)
                let match = VMap()
                for (key, _) in needs(readPoint).entries {
                  match.entries[key] = isNil(gp(made, key)) ? gp(made, "id") : gp(made, key)
                }
                _ = ent.matchv(.map(match))
                guard let handle = CodecEntities.handle(ent, name) else {
                  throw CheckFailed(description: "no binary handle")
                }
                try check(try handle.bytes(nil, nil) == bytes, "the part read back differs")
              })
            }
          }
        }
      }
    }
    return out
  }

  // The store's strong etag of content: the first half of its SHA-256, in hex.
  static func testEtag(_ data: Data) -> String {
    let state = TestFeature.Sha256()
    state.update(data)
    return (Data(base64Encoded: state.finish()) ?? Data()).prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  func testEveryBodyPointRoundTripsThroughAListener() {
    let net = Listener()
    defer { net.stop() }

    let (cases, left) = CodecTest.cases()
    var ran = 0
    var failures: [String] = []
    for kase in cases {
      ran += 1
      net.reset()
      do {
        try kase.run(net)
        print("ok " + kase.name)
      } catch {
        failures.append(kase.name + ": " + errMessage(error))
      }
    }

    for one in left {
      print(one.line)
    }
    let coded = CodecTest.coded()
    if !coded.isEmpty && !coded.contains(where: { $0.driven }) {
      print("codec: skipped, the suite sends what a write sends and reads what a load reads, " +
        "so it drives none of " + coded.map { $0.label }.joined(separator: ", "))
    }
    print("codec: ran \(ran) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }

    XCTAssertFalse(coded.isEmpty, "no form, multipart or raw point was found")
    let missed = coded.filter { one in
      one.driven && !left.contains { $0.label == one.label } && !cases.contains { $0.name.hasPrefix(one.label + " ") }
    }
    XCTAssertEqual(missed.map { $0.label }, [], "no case drives these")
    XCTAssertEqual(failures, [])
  }
  // A loopback origin that hands each request, read whole, to its handler,
  // which answers or holds the connection as a case needs.
  final class Wire {
    struct Seen {
      let method: String
      let target: String
      let headers: [String: String]
      let body: Data
    }

    let base: String
    private let fd: Int32
    private let lock = NSLock()
    private var seen: [Seen] = []
    private var stopped = false
    private let respond: (Seen, Int32) -> Void

    init(_ host: String, _ respond: @escaping (Seen, Int32) -> Void) {
      self.respond = respond
      // A peer that closes first fails a write, not the process.
      _ = signal(SIGPIPE, SIG_IGN)
      #if os(Linux)
      let sock = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
      #else
      let sock = socket(AF_INET, SOCK_STREAM, 0)
      #endif
      fd = sock
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
          #if os(Linux)
          return bind(sock, sa, len)
          #else
          return Darwin.bind(sock, sa, len)
          #endif
        }
      }
      listen(sock, 16)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) }
      }
      base = "http://\(host):\(UInt16(bigEndian: addr.sin_port))"
      Thread.detachNewThread { self.serve() }
    }

    func arrivals() -> [Seen] {
      lock.lock()
      defer { lock.unlock() }
      return seen
    }

    func clear() {
      lock.lock()
      seen = []
      lock.unlock()
    }

    func stop() {
      lock.lock()
      stopped = true
      lock.unlock()
      _ = try? defaultHttpFetch(base + "/wire-stop", vm(("method", .string("GET")), ("headers", .map(VMap()))))
      close(fd)
    }

    private func serve() {
      while true {
        let conn = accept(fd, nil, nil)
        if conn < 0 {
          return
        }
        lock.lock()
        let done = stopped
        lock.unlock()
        if done {
          // The stop request is answered: Apple's loader asks again when a
          // connection closes unanswered, and nothing accepts that one.
          var got: [UInt8] = []
          var buf = [UInt8](repeating: 0, count: 4096)
          while CodecTest.find(got, Array("\r\n\r\n".utf8), 0) == nil {
            let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
            if n <= 0 {
              break
            }
            got.append(contentsOf: buf[0..<n])
          }
          Wire.reply(conn, 204, [], Data())
          close(conn)
          return
        }
        Thread.detachNewThread {
          self.handle(conn)
          close(conn)
        }
      }
    }

    private func handle(_ conn: Int32) {
      var got: [UInt8] = []
      var buf = [UInt8](repeating: 0, count: 65536)
      var headEnd: Int? = nil
      while headEnd == nil {
        let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
        if n <= 0 {
          return
        }
        got.append(contentsOf: buf[0..<n])
        headEnd = CodecTest.find(got, Array("\r\n\r\n".utf8), 0)
      }
      let at = headEnd!
      let lines = CodecTest.lines(Array(got[0..<at]))
      var headers: [String: String] = [:]
      for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        headers[String(line[..<colon]).lowercased()] =
          String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      }
      let method = lines.first?.split(separator: " ").first.map(String.init) ?? ""
      let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
      let request = Seen(method: method, target: target, headers: headers,
        body: CodecTest.requestBody(conn, headers, Array(got[(at + 4)...])))
      lock.lock()
      seen.append(request)
      lock.unlock()
      respond(request, conn)
    }

    static func reply(_ conn: Int32, _ status: Int, _ headers: [(String, String)], _ body: Data) {
      var head = "HTTP/1.1 \(status) X\r\n"
      for (name, value) in headers {
        head += name + ": " + value + "\r\n"
      }
      head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      let all = Data(head.utf8) + body
      _ = all.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
    }
  }

  // The generated marker of an upload session entity.
  static let probe = try! ProjectNameSDK(SdkRunner.atPath(vm(("base", .string("http://127.0.0.1:1")), ("auth", .map(vm(("active", .bool(false))))))))

  static func session(_ make: (ProjectNameSDK) -> ProjectNameEntityBase) -> Bool {
    return make(probe).binarySession != nil
  }

  static let originSecret = "ORIGIN-SECRET-w2e3r4t5"
  static let capability = "CAPSIG-q1w2e3r4t5"

  // Each binary slot, by the way it moves.
  static func binarySlots() -> [(make: (ProjectNameSDK) -> ProjectNameEntityBase, slot: String, point: VMap, way: String)] {
    var out: [(make: (ProjectNameSDK) -> ProjectNameEntityBase, slot: String, point: VMap, way: String)] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for ename in sorted(entities.entries.keys) {
      guard let make = CodecEntities.entities[ename], !session(make) else { continue }
      let ops = gp(entities.entries[ename] ?? .noval, "op").asMap ?? VMap()
      for opname in ["load", "update", "patch", "create"] {
        for pointv in gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? [] {
          guard let point = pointv.asMap, transferHeader(ops, opname, point) == nil else { continue }
          let read = opname == "load" && gpath(point, "response", "kind").asString == "raw" &&
            gpath(point, "response", "binary").asBool == true
          let write = opname != "load" && handleSends(ops, opname, point)
          if read || write {
            out.append((make: make, slot: action(point) ?? "", point: point, way: read ? "read" : "write"))
          }
        }
      }
    }
    return out
  }

  // A slot's transfer and other origins, through the client's own handle:
  // the API redirects, a second origin records what reaches it. A download
  // follows bare of every credential, an upload is refused, and the
  // Location's query never reaches a diagnostic.
  func testOriginsAreTheTransfersToDecide() throws {
    let slots = CodecTest.binarySlots()
    if slots.isEmpty {
      print("binary: origins skipped, this SDK declares no binary slot")
      print("binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)")
      throw XCTSkip("this SDK declares no binary slot")
    }
    var lack: [String] = []
    if !slots.contains(where: { $0.way == "read" }) {
      lack.append("no read slot to follow")
    }
    if !slots.contains(where: { $0.way == "write" }) {
      lack.append("no write slot to refuse")
    }
    if !lack.isEmpty {
      print("binary: origins has " + lack.joined(separator: " and "))
    }
    var refused = 0
    var followed = 0
    var leaked = 0
    var failures: [String] = []

    let other = Wire("localhost") { seen, conn in
      Wire.reply(conn, 200, [("Content-Type", seen.headers["x-want"] ?? "application/octet-stream")],
        Data((seen.method == "GET" ? "FAR-BYTES" : "{}").utf8))
    }
    let farBase = other.base
    let api = Wire("127.0.0.1") { seen, conn in
      Wire.reply(conn, seen.method == "GET" ? 302 : 307,
        [("Location", farBase + "/far?sig=" + CodecTest.capability + "&x=1")], Data())
    }
    defer {
      api.stop()
      other.stop()
    }

    // Where this SDK carries it, retry is on: it repeats no refusal.
    let retrying = gp(SdkConfig.sharedConfig(), "feature").asMap?.entries["retry"] != nil
    var last: ProjectNameSDK? = nil
    var call: Context? = nil
    func entity(_ make: (ProjectNameSDK) -> ProjectNameEntityBase, _ point: VMap, _ want: String,
      _ hosts: [String]? = nil) -> ProjectNameEntityBase
    {
      let options = SdkRunner.credential(.string(CodecTest.originSecret), .string(CodecTest.originSecret))
      options.entries["base"] = .string(api.base)
      options.entries["clean"] = .map(vm(("values", .list([.string(CodecTest.originSecret)]))))
      options.entries["headers"] = .map(vm(("authorization", .string("Bearer " + CodecTest.originSecret)),
        ("x-want", .string(want))))
      let feature = VMap()
      if retrying {
        feature.entries["retry"] = .map(vm(("active", .bool(true)), ("delay", .map(vm(("min", .int(1)))))))
      }
      if let hosts = hosts {
        feature.entries["binary"] = .map(vm(("hosts", .list(hosts.map { Value.string($0) }))))
      }
      options.entries["feature"] = .map(feature)
      let client = try! ProjectNameSDK(SdkRunner.atPath(SdkRunner.signed(options)))
      last = client
      let utility = client.getRootCtx().utility!
      let sent = utility.fetcher!
      utility.fetcher = { ctx, url, fetchdef in
        call = ctx
        return try sent(ctx, url, fetchdef)
      }
      let ent = make(client)
      _ = ent.data(.map(CodecTest.needs(point)))
      _ = ent.matchv(.map(CodecTest.needs(point)))
      return ent
    }

    // The credential where a listener may see it: where this API's own auth
    // puts it (a header, a Basic pair, a cookie, the query), or in the header
    // these cases set, which is all an API declaring no auth carries.
    func carries(_ seen: Wire.Seen) -> Bool {
      let auth = seen.headers["authorization"] ?? ""
      let pair: Data? = auth.lowercased().hasPrefix("basic ")
        ? Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)) : nil
      return seen.headers.values.contains { $0.contains(CodecTest.originSecret) } ||
        seen.target.contains(CodecTest.originSecret) ||
        CodecTest.latin1(pair ?? Data()).contains(CodecTest.originSecret)
    }

    func bare() throws {
      try CodecTest.check(api.arrivals().contains { carries($0) },
        "the API itself was not sent the credential")
      leaked += other.arrivals().filter { carries($0) }.count
      try CodecTest.check(leaked == 0, "a credential reached another origin")
    }

    for (make, slot, point, way) in slots {
      let label = slot + " " + way
      do {
        api.clear()
        other.clear()
        let media = gpath(point, way == "read" ? "response" : "body", "media").asString ?? "application/octet-stream"
        let explain = VMap()
        if way == "read" {
          guard let handle = CodecEntities.handle(entity(make, point, media), slot.isEmpty ? nil : slot) else {
            throw CheckFailed(description: "no binary handle")
          }
          let got = try handle.bytes(nil, vm(("explain", .map(explain))))
          try CodecTest.check(CodecTest.latin1(got) == "FAR-BYTES", "the far bytes differ")
          try CodecTest.check(api.arrivals().count == 1 && other.arrivals().count == 1, "arrivals")
          try bare()
          let quoted = last!.getUtility().clean(call!,
            .string("redirected to " + farBase + "/far?sig=" + CodecTest.capability + "&x=1"))
          try CodecTest.check(!(quoted.asString ?? "").contains(CodecTest.capability), "the call did not mask the link")
          followed += 1

          api.clear()
          other.clear()
          guard let narrow = CodecEntities.handle(entity(make, point, media, ["cdn.example.com"]), slot.isEmpty ? nil : slot) else {
            throw CheckFailed(description: "no binary handle")
          }
          let err = CodecTest.failure { _ = try narrow.bytes(nil, nil) }
          try CodecTest.check(err?.code == "binary_redirect_refused", err?.code ?? "none")
          try CodecTest.check(!(err?.message.contains(CodecTest.capability) ?? true), "the Location reached the error")
          try CodecTest.check(other.arrivals().isEmpty, "the other origin was reached")
          refused += 1
        } else {
          guard let handle = CodecEntities.handle(entity(make, point, "application/json"), slot.isEmpty ? nil : slot) else {
            throw CheckFailed(description: "no binary handle")
          }
          let err = CodecTest.failure {
            _ = try handle.put(BinarySource.bytes("UP", type: media), nil, vm(("explain", .map(explain))))
          }
          try CodecTest.check(err?.code == "binary_redirect_refused", err?.code ?? "none")
          try CodecTest.check(err?.message.contains("an upload never follows") == true, err?.message ?? "")
          try CodecTest.check(api.arrivals().count == 1, "the API was reached again")
          try CodecTest.check(other.arrivals().isEmpty, "the upload reached the other origin")
          try CodecTest.check(explain.entries["fetchdef"] != nil && explain.entries["err"] != nil, "the explain record is empty")
          try CodecTest.check(!jsonify(.map(explain), indent: 0).contains(CodecTest.capability) &&
            !(err?.message.contains(CodecTest.capability) ?? false), "the Location reached a diagnostic")
          refused += 1

          api.clear()
          other.clear()
          guard let listed = CodecEntities.handle(entity(make, point, "application/json", ["localhost"]), slot.isEmpty ? nil : slot) else {
            throw CheckFailed(description: "no binary handle")
          }
          _ = try listed.put(BinarySource.bytes("UP", type: media), nil, nil)
          try CodecTest.check(other.arrivals().first.map { CodecTest.latin1($0.body) } == "UP", "the listed host got no body")
          try bare()
          followed += 1
        }
        print("ok " + label)
      } catch {
        failures.append(label + ": " + errMessage(error))
      }
    }

    print("binary: origins refused \(refused) redirect(s), followed \(followed), leaked \(leaked) credential(s)")
    for failure in failures {
      print("FAILED " + failure)
    }
    XCTAssertEqual(failures, [])
  }

  // A file transfer's connect and idle limits, through the client's own handle.
  func testTransfersAreHeldToConnectAndIdle() {
    guard let read = CodecTest.binarySlots().first(where: { $0.way == "read" }) else {
      return
    }
    let media = gpath(read.point, "response", "media").asString ?? "application/octet-stream"
    final class Mode: @unchecked Sendable {
      var name = ""
    }
    let mode = Mode()
    let wire = Wire("127.0.0.1") { _, conn in
      let head = "HTTP/1.1 200 OK\r\nContent-Type: \(media)\r\nContent-Length: 8\r\n\r\n"
      switch mode.name {
      case "silent":
        Thread.sleep(forTimeInterval: 3)
      case "stall-body":
        // Half of a body long enough that Apple's loader hands the answer
        // over: it holds one back until it has the bytes it reads a type from.
        let stalled = "HTTP/1.1 200 OK\r\nContent-Type: \(media)\r\nContent-Length: 4096\r\n\r\n" +
          String(repeating: "a", count: 2048)
        let data = Data(stalled.utf8)
        _ = data.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
        Thread.sleep(forTimeInterval: 3)
      default:
        let data = Data(head.utf8)
        _ = data.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
        for _ in 0..<8 {
          Thread.sleep(forTimeInterval: 0.08)
          _ = Data("x".utf8).withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
        }
      }
    }
    defer { wire.stop() }

    func handle(_ limits: VMap) -> CodecEntities.AnyHandle? {
      let ent = read.make(try! ProjectNameSDK(SdkRunner.atPath(vm(("base", .string(wire.base)), ("auth", .map(vm(("active", .bool(false))))),
        ("feature", .map(vm(("binary", .map(limits)))))))))
      _ = ent.data(.map(CodecTest.needs(read.point)))
      _ = ent.matchv(.map(CodecTest.needs(read.point)))
      return CodecEntities.handle(ent, read.slot.isEmpty ? nil : read.slot)
    }

    mode.name = "silent"
    let connect = CodecTest.failure { _ = try handle(vm(("connect", .int(60))))?.bytes(nil, nil) }
    XCTAssertEqual(connect?.code, "timeout")
    XCTAssertEqual(gp(connect?.timeout, "kind").asString, "connect")
    mode.name = "stall-body"
    let idle = CodecTest.failure { _ = try handle(vm(("idle", .int(60))))?.bytes(nil, nil) }
    XCTAssertEqual(idle?.code, "timeout")
    XCTAssertEqual(gp(idle?.timeout, "kind").asString, "idle")
    // The limit is several times the gap, for a loaded machine, and shorter
    // than the whole body takes.
    mode.name = "trickle"
    XCTAssertEqual((try? handle(vm(("idle", .int(600))))?.bytes(nil, nil)).flatMap { $0 }.map { CodecTest.latin1($0) },
      "xxxxxxxx")
  }

  // The core read, the binary feature off, on a scripted system.fetch: a file
  // answer is held to the rules the feature holds, by the feature's own
  // functions (H1, H31).
  static func fileAnswer(_ status: Int, _ headers: [(String, String)], _ reader: (() throws -> Data?)? = nil)
    -> Value
  {
    let named = VMap()
    for (name, value) in headers {
      named.entries[name.lowercased()] = .string(value)
    }
    let res = vm(("status", .int(Int64(status))), ("statusText", .string(200 == status ? "OK" : "Status \(status)")),
      ("headers", .map(named)))
    if let reader = reader {
      res.entries["stream"] = .nat(reader)
    }
    return .map(res)
  }

  static func once(_ data: Data) -> () throws -> Data? {
    var pending: Data? = data
    return {
      let chunk = pending
      pending = nil
      return chunk
    }
  }

  func testTheCoreReadHoldsTheFileRules() {
    guard let read = CodecTest.binarySlots().first(where: { $0.way == "read" }) else {
      print("codec: core read ran 0 case(s), 0 failed")
      return
    }
    let media = gpath(read.point, "response", "media").asString ?? "application/octet-stream"
    let body = Data((0..<100).map { UInt8(truncatingIfNeeded: $0 * 7) })

    final class Sent {
      var defs: [VMap] = []
    }

    func handle(_ sent: Sent, _ answer: @escaping () -> Value) -> CodecEntities.AnyHandle? {
      let fetch: SystemFetch = { _, def in
        sent.defs.append(def)
        return answer()
      }
      let ent = read.make(try! ProjectNameSDK(SdkRunner.atPath(vm(("base", .string("http://api.test")), ("auth", .map(vm(("active", .bool(false))))),
        ("system", .map(vm(("fetch", .nat(fetch)))))))))
      _ = ent.data(.map(CodecTest.needs(read.point)))
      _ = ent.matchv(.map(CodecTest.needs(read.point)))
      return CodecEntities.handle(ent, read.slot.isEmpty ? nil : read.slot)
    }

    func refusal(_ answer: @escaping () -> Value) -> ProjectNameError? {
      return CodecTest.failure { _ = try handle(Sent(), answer)?.bytes(nil, nil) }
    }

    var cases: [(String, () throws -> Void)] = []
    cases.append(("identity listed twice is identity, and identity is asked for", {
      let sent = Sent()
      let got = try handle(sent, {
        CodecTest.fileAnswer(200, [("content-type", media), ("content-encoding", "identity, IDENTITY")],
          CodecTest.once(body))
      })?.bytes(nil, nil)
      try CodecTest.check(got == body, "the bytes differ")
      var asked: String? = nil
      for (key, value) in gpath(sent.defs.first, "headers").asMap?.entries ?? [:] where key.lowercased() == "accept-encoding" {
        asked = value.asString
      }
      try CodecTest.check(asked == "identity", "accept-encoding " + (asked ?? "none"))
    }))
    cases.append(("a coded answer is refused", {
      let err = refusal { CodecTest.fileAnswer(200, [("content-type", media), ("content-encoding", "gzip")], CodecTest.once(body)) }
      try CodecTest.check(err?.code == "binary_type_unexpected", err?.message ?? "none")
      try CodecTest.check(err?.message.contains("content-encoding gzip") == true, err?.message ?? "none")
    }))
    cases.append(("an undeclared type is refused", {
      let err = refusal { CodecTest.fileAnswer(200, [("content-type", "text/html")], CodecTest.once(body)) }
      try CodecTest.check(err?.code == "binary_type_unexpected", err?.message ?? "none")
    }))
    cases.append(("a body short of its declared length is truncated", {
      let err = refusal { CodecTest.fileAnswer(200, [("content-type", media), ("content-length", "200")], CodecTest.once(body)) }
      try CodecTest.check(err?.code == "binary_truncated", err?.message ?? "none")
      try CodecTest.check(err?.message.contains("100 of the 200 bytes") == true, err?.message ?? "none")
    }))
    cases.append(("a body whose read fails is truncated, the failure unseen", {
      let err = refusal {
        var given = false
        let reader: () throws -> Data? = {
          if given {
            throw CheckFailed(description: "PLATFORM-TEXT socket gone")
          }
          given = true
          return Data(count: 40)
        }
        return CodecTest.fileAnswer(200, [("content-type", media), ("content-length", "100")], reader)
      }
      try CodecTest.check(err?.code == "binary_truncated", err?.message ?? "none")
      try CodecTest.check(err?.message.contains("PLATFORM-TEXT") == false, err?.message ?? "none")
    }))
    cases.append(("an answer that is not a 200 is its status error", {
      for status in [206, 304, 204] {
        let err = refusal {
          CodecTest.fileAnswer(status, [("content-type", media), ("content-range", "bytes 0-99/100")],
            304 == status || 204 == status ? nil : CodecTest.once(body))
        }
        try CodecTest.check(err?.code == "request_status" && err?.status == status, "\(status): " + (err?.message ?? "none"))
      }
    }))

    var failures: [String] = []
    for (name, run) in cases {
      do {
        try run()
        print("ok core read: " + name)
      } catch {
        failures.append("core read: " + name + ": " + errMessage(error))
      }
    }
    print("codec: core read ran \(cases.count) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }
    XCTAssertEqual(failures, [])
  }
}
