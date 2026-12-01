// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity; the accessors and handles
// come from the generated CodecEntities.swift.

import Foundation
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import ProjectNameSdk

final class BinaryTest: XCTestCase {

  struct Arrived {
    let method: String
    let url: String
    let headers: [String: String]
    let body: Data
  }

  struct Slot {
    let entity: String
    let make: (ProjectNameSDK) -> ProjectNameEntityBase
    let name: String
    let op: String
    let point: VMap
  }

  struct Case {
    let name: String
    let run: (Server) throws -> Void
  }

  struct Failed: Error, CustomStringConvertible {
    let description: String
  }

  static let etag = "\"v1\""
  static let size = 70000

  // The plugins this SDK was generated with.
  static let plugins: [String: BinaryPlugin] = {
    var found: [String: BinaryPlugin] = [:]
    for plugin in SdkConfig.featurePlugins("binary") {
      if let one = plugin as? BinaryPlugin {
        found[one.name] = one
      }
    }
    return found
  }()

  static func has(_ plugin: String) -> Bool {
    return plugins[plugin] != nil
  }

  static func check(_ ok: Bool, _ message: @autoclosure () -> String) throws {
    if !ok {
      throw Failed(description: message())
    }
  }

  // A digest field value, by the SDK's own hasher where it has one: without
  // the digest plugin no digest is verified, so any value serves.
  static func sha(_ algorithm: String, _ body: Data) -> String {
    guard let make = plugins["digest"]?.hasher else {
      return algorithm + "=:AAAA:"
    }
    let hasher = make(algorithm)
    hasher.update(body)
    return algorithm + "=:" + hasher.digest() + ":"
  }

  static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffffffff
    for byte in data {
      crc ^= UInt32(byte)
      for _ in 0..<8 {
        let low: UInt32 = crc & 1
        crc = (crc >> 1) ^ (low == 1 ? 0xedb88320 : 0)
      }
    }
    return ~crc
  }

  // A gzip member of stored deflate blocks: a body a client would decode.
  static func gzip(_ data: Data) -> Data {
    var out = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
    var at = 0
    repeat {
      let size = min(65535, data.count - at)
      let last: UInt8 = at + size >= data.count ? 1 : 0
      out.append(last)
      out.append(UInt8(size & 0xff))
      out.append(UInt8(size >> 8))
      out.append(UInt8(~size & 0xff))
      out.append(UInt8((~size >> 8) & 0xff))
      out.append(data.subdata(in: at..<(at + size)))
      at += size
    } while at < data.count
    let crc = crc32(data)
    for shift in stride(from: 0, through: 24, by: 8) {
      out.append(UInt8(truncatingIfNeeded: crc >> UInt32(shift)))
    }
    let count = UInt32(truncatingIfNeeded: data.count)
    for shift in stride(from: 0, through: 24, by: 8) {
      out.append(UInt8(truncatingIfNeeded: count >> UInt32(shift)))
    }
    return out
  }

  static func latin1(_ data: Data) -> String {
    var text = ""
    for byte in data {
      text.unicodeScalars.append(Unicode.Scalar(byte))
    }
    return text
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
    if needle.isEmpty || hay.count < needle.count {
      return nil
    }
    var i = from
    while i + needle.count <= hay.count {
      if Array(hay[i..<(i + needle.count)]) == needle {
        return i
      }
      i += 1
    }
    return nil
  }

  // A loopback origin serving a generated file per path, with the fault a case asks for.
  final class Server {
    let base: String
    private let fd: Int32
    private let lock = NSLock()
    private var arrivals: [Arrived] = []
    private var files: [String: Data] = [:]
    private var stopped = false
    var media: [String: String] = [:]
    var fault: String? = nil
    var fileName = "take.bin"

    init() {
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
      base = "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"
      Thread.detachNewThread { self.serve() }
    }

    func reset() {
      lock.lock()
      arrivals = []
      fault = nil
      fileName = "take.bin"
      lock.unlock()
    }

    func seen() -> [Arrived] {
      lock.lock()
      defer { lock.unlock() }
      return arrivals
    }

    func file(_ url: String) -> Data {
      lock.lock()
      defer { lock.unlock() }
      if let found = files[url] {
        return found
      }
      var bytes = [UInt8](repeating: 0, count: BinaryTest.size)
      for i in 0..<BinaryTest.size {
        bytes[i] = UInt8(truncatingIfNeeded: i * 7 + url.utf8.count)
      }
      let made = Data(bytes)
      files[url] = made
      return made
    }

    func stop() {
      lock.lock()
      stopped = true
      lock.unlock()
      _ = try? defaultHttpFetch(base + "/binary-stop",
        vm(("method", .string("GET")), ("headers", .map(VMap()))))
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
          while BinaryTest.find(got, Array("\r\n\r\n".utf8), 0) == nil {
            let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
            if n <= 0 {
              break
            }
            got.append(contentsOf: buf[0..<n])
          }
          answer(conn, 204, [], Data())
          close(conn)
          return
        }
        Thread.detachNewThread {
          self.handle(conn)
          close(conn)
        }
      }
    }

    private func sendAll(_ conn: Int32, _ data: Data) {
      var at = 0
      while at < data.count {
        let wrote = data.subdata(in: at..<data.count).withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
        if wrote <= 0 {
          return
        }
        at += wrote
      }
    }

    private func answer(_ conn: Int32, _ status: Int, _ headers: [(String, String)], _ body: Data,
      _ sized: Bool = true)
    {
      var head = "HTTP/1.1 \(status) X\r\n"
      for (name, value) in headers {
        head += name + ": " + value + "\r\n"
      }
      if sized {
        head += "content-length: \(body.count)\r\n"
      }
      head += "connection: close\r\n\r\n"
      sendAll(conn, Data(head.utf8) + body)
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
        headEnd = BinaryTest.find(got, Array("\r\n\r\n".utf8), 0)
      }
      let at = headEnd!
      let text = BinaryTest.latin1(Data(got[0..<at]))
      let lines = text.components(separatedBy: "\r\n")
      let first = lines.first?.components(separatedBy: " ") ?? []
      var headers: [String: String] = [:]
      for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        headers[String(line[..<colon]).lowercased()] =
          String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      }
      let sent = BinaryTest.requestBody(conn, headers, Array(got[(at + 4)...]))
      let method = first.first ?? ""
      let target = 1 < first.count ? first[1] : ""
      let url = target.components(separatedBy: "?").first ?? target
      lock.lock()
      arrivals.append(Arrived(method: method, url: url, headers: headers, body: sent))
      let fault = self.fault
      let name = self.fileName
      let media = self.media[url] ?? "application/octet-stream"
      lock.unlock()

      if method != "GET" {
        let refused = (headers["if-match"].map { $0 != BinaryTest.etag } ?? false) ||
          headers["if-none-match"] == "*"
        answer(conn, refused ? 412 : 200, [("content-type", "application/json"), ("etag", "\"v2\"")],
          Data((refused ? "{\"error\":\"precondition\"}" : "{\"id\":\"p1\"}").utf8))
        return
      }

      let body = file(url)
      let printable = name.unicodeScalars.allSatisfy { 0x20 <= $0.value && $0.value <= 0x7e }
      let escaped = name.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
      let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
      var out: [(String, String)] = [
        ("content-type", fault == "wrongtype" ? "text/html" : media),
        ("etag", BinaryTest.etag),
        ("accept-ranges", "bytes"),
        ("content-disposition", printable ? "attachment; filename=\"" + escaped + "\"" :
          "attachment; filename*=UTF-8''" + encoded),
      ]
      if fault != "nodigest" && fault != "sha512" {
        out.append(("repr-digest", BinaryTest.sha("sha-256", fault == "corrupt" ? Data("x".utf8) : body)))
      }
      if fault == "sha512" {
        out.append(("content-digest", BinaryTest.sha("sha-512", body)))
      }

      if let range = headers["range"], range.hasPrefix("bytes="), fault != "norange" {
        let spec = range.dropFirst("bytes=".count).components(separatedBy: "-")
        var start = 0
        var end = BinaryTest.size - 1
        if 2 == spec.count {
          if spec[0].isEmpty {
            start = BinaryTest.size - (Int(spec[1]) ?? 0)
          } else {
            start = Int(spec[0]) ?? 0
            end = min(Int(spec[1]) ?? end, BinaryTest.size - 1)
          }
        }
        if fault == "badrange" {
          start += 1
          end += 1
        }
        out.append(("content-range", "bytes \(start)-\(end)/\(BinaryTest.size)"))
        answer(conn, 206, out, body.subdata(in: start..<min(end + 1, body.count)))
        return
      }

      if fault == "gzip" {
        out.append(("content-encoding", "gzip"))
        answer(conn, 200, out, BinaryTest.gzip(body))
        return
      }

      if fault == "chunked" {
        answer(conn, 200, out, body, false)
        return
      }

      if fault == "stall" {
        out.append(("content-length", String(BinaryTest.size)))
        answer(conn, 200, out, body.subdata(in: 0..<1000), false)
        Thread.sleep(forTimeInterval: 20)
        return
      }

      answer(conn, 200, out, body)
    }
  }

  static func params(_ point: VMap) -> VMap {
    let out = VMap()
    for part in gp(point, "parts").asList?.items ?? [] {
      if let text = part.asString, text.hasPrefix("{"), text.hasSuffix("}"), 2 < text.count {
        out.entries[String(text.dropFirst().dropLast())] = .string("p1")
      }
    }
    return out
  }

  static func url(_ point: VMap) -> String {
    let parts: [String] = (gp(point, "parts").asList?.items ?? []).map { part in
      let text = part.asString ?? ""
      return text.hasPrefix("{") ? "p1" : text
    }
    return "/" + parts.joined(separator: "/")
  }

  static func sortedKeys(_ map: VMap) -> [String] {
    return map.entries.keys.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
  }

  // The slots: an action's (or the entity's own) raw binary load, and its raw
  // binary upload by update, patch or create.
  static func slots() -> (read: [Slot], write: [Slot], multipart: [Slot]) {
    var read: [Slot] = []
    var write: [Slot] = []
    var multipart: [Slot] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for ename in sortedKeys(entities) {
      guard let make = CodecEntities.entities[ename] else { continue }
      let ops = gp(entities.entries[ename] ?? .noval, "op").asMap ?? VMap()
      for opname in sortedKeys(ops) {
        for pointv in gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? [] {
          guard let point = pointv.asMap else { continue }
          let name = gpath(point, "select", "$action").asString ?? ""
          let slot = Slot(entity: ename, make: make, name: name, op: opname, point: point)
          let writes = ["update", "patch", "create"].contains(opname)
          if opname == "load", gpath(point, "response", "kind").asString == "raw",
            gpath(point, "response", "binary").asBool == true
          {
            read.append(slot)
          }
          if writes, gpath(point, "body", "kind").asString == "raw",
            gpath(point, "body", "binary").asBool == true,
            !write.contains(where: { $0.entity == ename && $0.name == name })
          {
            write.append(slot)
          }
          if writes, gpath(point, "body", "kind").asString == "multipart",
            (gpath(point, "body", "fields").asList?.items ?? []).contains(where: { gp($0, "binary").asBool == true })
          {
            multipart.append(slot)
          }
        }
      }
    }
    return (read: read, write: write, multipart: multipart)
  }

  static let noSlot = "binary: skipped, this SDK declares no binary slot"
  // Lazily initialised: the first test that skips prints the line.
  static let saidNoSlot: Void = print(BinaryTest.noSlot)

  // An SDK need not declare a binary slot; the binary lanes require the
  // counted lines, so a skip there still fails them.
  static func skipWithoutSlot() throws {
    let found = slots()
    if found.read.isEmpty && found.write.isEmpty && found.multipart.isEmpty {
      _ = saidNoSlot
      throw XCTSkip(noSlot)
    }
  }

  static func client(_ net: Server, _ opts: VMap? = nil, _ sdkopts: VMap? = nil) -> ProjectNameSDK {
    let binary = vm(("active", .bool(true)))
    for (key, value) in opts?.entries ?? [:] {
      binary.entries[key] = value
    }
    let options = vm(("base", .string(net.base)), ("auth", .null),
      ("feature", .map(vm(("binary", .map(binary))))))
    for (key, value) in sdkopts?.entries ?? [:] {
      options.entries[key] = value
    }
    return ProjectNameSDK(options)
  }

  static func handleOf(_ sdk: ProjectNameSDK, _ slot: Slot) throws
    -> (ent: ProjectNameEntityBase, h: CodecEntities.AnyHandle)
  {
    let ent = slot.make(sdk)
    _ = ent.data(Value.map(params(slot.point)))
    _ = ent.matchv(Value.map(params(slot.point)))
    guard let h = CodecEntities.handle(ent, slot.name.isEmpty ? nil : slot.name) else {
      throw Failed(description: "no binary handle for " + slot.entity)
    }
    return (ent: ent, h: h)
  }

  static func refused(_ what: () throws -> Void) -> ProjectNameError? {
    do {
      try what()
    } catch let err as ProjectNameError {
      return err
    } catch {
      return nil
    }
    return nil
  }

  // Every temporary directory a case makes, removed when its test ends,
  // passed or failed.
  static let madeLock = NSLock()
  static var made: [String] = []

  static func tmpdir() -> String {
    let dir = NSTemporaryDirectory() + "binary-test-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    madeLock.lock()
    made.append(dir)
    madeLock.unlock()
    return dir
  }

  override func tearDown() {
    BinaryTest.madeLock.lock()
    let all = BinaryTest.made
    BinaryTest.made = []
    BinaryTest.madeLock.unlock()
    for dir in all {
      try? FileManager.default.removeItem(atPath: dir)
    }
    super.tearDown()
  }

  static func entries(_ dir: String) -> [String] {
    return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
  }

  static func read(_ path: String) -> Data? {
    return FileManager.default.contents(atPath: path)
  }

  // A transport that answers with the listener's headers and one byte fewer
  // than they declare, as a reader: the response stream of the transport contract.
  static func shortOptions() -> VMap {
    let fetch: SystemFetch = { url, fetchdef in
      guard let target = URL(string: url) else {
        return .noval
      }
      var req = URLRequest(url: target)
      req.httpMethod = gp(fetchdef, "method").asString ?? "GET"
      for (key, value) in gp(fetchdef, "headers").asMap?.entries ?? [:] {
        if let text = value.asString {
          req.setValue(text, forHTTPHeaderField: key)
        }
      }
      final class Box: @unchecked Sendable {
        var data: Data?
        var resp: URLResponse?
      }
      let box = Box()
      let sem = DispatchSemaphore(value: 0)
      URLSession.shared.dataTask(with: req) { d, r, _ in
        box.data = d
        box.resp = r
        sem.signal()
      }.resume()
      sem.wait()
      let http = box.resp as? HTTPURLResponse
      let headers = VMap()
      for (k, v) in http?.allHeaderFields ?? [:] {
        if let name = k as? String {
          headers.entries[name.lowercased()] = .string("\(v)")
        }
      }
      let all = box.data ?? Data()
      var pending: Data? = all.isEmpty ? nil : all.subdata(in: 0..<(all.count - 1))
      let reader: () throws -> Data? = {
        let chunk = pending
        pending = nil
        return chunk
      }
      return .map(vm(
        ("status", .int(Int64(http?.statusCode ?? 0))),
        ("statusText", .string("")),
        ("headers", .map(headers)),
        ("stream", .nat(reader))))
    }
    return vm(("system", .map(vm(("fetch", .nat(fetch))))))
  }

  static func code(_ err: ProjectNameError?) -> String {
    return err?.code ?? "none"
  }

  static func range(_ start: Int64, _ length: Int64) -> VMap {
    return vm(("range", .map(vm(("start", .int(start)), ("length", .int(length))))))
  }

  static func readCases(_ slot: Slot) -> [Case] {
    let label = slot.entity + "." + slot.op + (slot.name.isEmpty ? "" : ":" + slot.name)
    let path = url(slot.point)
    var out: [Case] = []
    func add(_ name: String, _ run: @escaping (Server) throws -> Void) {
      out.append(Case(name: label + ": " + name, run: run))
    }

    add("bytes() reads the whole file, verified") { net in
      let (_, h) = try handleOf(client(net), slot)
      let got = try h.bytes(nil, nil)
      try check(got == net.file(path), "the bytes differ")
      let info = try h.info()
      try check(info?.entries["size"]?.asInt == Int64(size), "size")
      try check(info?.entries["etag"]?.asString == etag, "etag")
      try check(info?.entries["name"]?.asString == "take.bin", "name")
      try check(gp(info?.entries["digest"] ?? .noval, "verified").asBool == has("digest"), "verified")
      try check(net.seen().first?.headers["accept-encoding"] == "identity", "accept-encoding")
    }

    add("bytes() reads a range { start, length }") { net in
      let (_, h) = try handleOf(client(net), slot)
      let got = try h.bytes(range(10, 5), nil)
      try check(got == net.file(path).subdata(in: 10..<15), "the range differs")
      try check(net.seen().first?.headers["range"] == "bytes=10-14", "range header")
      let span = try h.info()?.entries["range"]?.asMap
      try check(span?.entries["start"]?.asInt == 10 && span?.entries["end"]?.asInt == 14 &&
        span?.entries["total"]?.asInt == Int64(size), "info range")
    }

    add("bytes() reads a range { last }") { net in
      let (_, h) = try handleOf(client(net), slot)
      let got = try h.bytes(vm(("range", .map(vm(("last", .int(4)))))), nil)
      try check(got == net.file(path).subdata(in: (size - 4)..<size), "the last bytes differ")
    }

    add("a range the server ignores is refused, unless taken whole") { net in
      net.fault = "norange"
      let (_, h) = try handleOf(client(net), slot)
      try check(code(refused { _ = try h.bytes(range(0, 4), nil) }) == "binary_range_ignored", "ignored")
      let whole = range(0, 4)
      whole.entries["acceptWhole"] = .bool(true)
      try check(try h.bytes(whole, nil).count == size, "whole")
    }

    add("a 206 for another range is refused") { net in
      net.fault = "badrange"
      let (_, h) = try handleOf(client(net), slot)
      try check(code(refused { _ = try h.bytes(range(0, 4), nil) }) == "binary_truncated", "badrange")
    }

    add("an invalid range is refused before any request") { net in
      let (_, h) = try handleOf(client(net), slot)
      try check(code(refused { _ = try h.bytes(range(-1, 4), nil) }) == "binary_range_invalid", "invalid")
      try check(net.seen().isEmpty, "something arrived")
    }

    add("an undeclared media type is refused") { net in
      net.fault = "wrongtype"
      let (_, h) = try handleOf(client(net), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_type_unexpected", "wrongtype")
    }

    add("a compressed answer is refused") { net in
      net.fault = "gzip"
      let (_, h) = try handleOf(client(net), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_type_unexpected", "gzip")
    }

    add("fewer bytes than declared is a failed transfer") { net in
      let (_, h) = try handleOf(client(net, nil, shortOptions()), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_truncated", "short")
    }

    add("past maxBuffer is refused in memory") { net in
      let (_, h) = try handleOf(client(net, nil, vm(("maxBuffer", .int(100)))), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_too_large", "maxBuffer")
    }

    add("past maxBuffer with no declared length is refused as it arrives") { net in
      net.fault = "chunked"
      let (_, h) = try handleOf(client(net, nil, vm(("maxBuffer", .int(100)))), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_too_large", "undeclared")
    }

    add("a digest that does not match fails closed") { net in
      net.fault = "corrupt"
      let (_, h) = try handleOf(client(net), slot)
      if has("digest") {
        try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_digest_mismatch", "corrupt")
      } else {
        _ = try h.bytes(nil, nil)
        try check(gp(h.info()?.entries["digest"] ?? .noval, "verified").asBool == false, "unverified")
      }
    }

    add("a SHA-512 Content-Digest is verified") { net in
      net.fault = "sha512"
      let (_, h) = try handleOf(client(net), slot)
      _ = try h.bytes(nil, nil)
      let digest = try h.info()?.entries["digest"] ?? .noval
      try check(gp(digest, "algorithm").asString == "sha-512" &&
        gp(digest, "verified").asBool == has("digest"), "sha-512")
    }

    add("requireDigest refuses a file with no digest") { net in
      net.fault = "nodigest"
      let (_, h) = try handleOf(client(net, vm(("requireDigest", .bool(true)))), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_digest_required", "required")
    }

    add("read: false refuses before any request") { net in
      let (_, h) = try handleOf(client(net, vm(("read", .bool(false)))), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_denied", "bytes")
      if has("fs") {
        let dir = tmpdir()
        FileManager.default.createFile(atPath: dir + "/kept.bin", contents: Data("mine".utf8))
        try check(code(refused { _ = try h.save(dir + "/kept.bin", nil, nil) }) == "binary_denied", "save")
      }
      try check(net.seen().isEmpty, "something arrived")
    }

    add("progress reports the count, and once at the end") { net in
      final class Seen {
        var all: [VMap] = []
      }
      let seen = Seen()
      let progress: (VMap) -> Void = { p in seen.all.append(p) }
      let (_, h) = try handleOf(client(net), slot)
      _ = try h.bytes(nil, vm(("progress", .nat(progress))))
      guard let last = seen.all.last else {
        throw Failed(description: "no progress")
      }
      try check(last.entries["slot"]?.asString == slot.name && last.entries["direction"]?.asString == "read" &&
        last.entries["count"]?.asInt == Int64(size) && last.entries["total"]?.asInt == Int64(size) &&
        last.entries["attempt"]?.asInt == 1 && last.entries["restarted"]?.asBool == false,
        "last progress " + jsonify(.map(last), indent: 0))
    }

    if has("stream") {
      add("stream() yields the file a chunk at a time") { net in
        let (_, h) = try handleOf(client(net), slot)
        let reader = try h.stream(nil, nil)
        let all = try reader.readAll()
        try check(all == net.file(path), "the stream differs")
        try check(reader.info?.entries["size"]?.asInt == Int64(size), "info.size")
      }

      add("stream() fails on its last read when bytes are missing") { net in
        let (_, h) = try handleOf(client(net, nil, shortOptions()), slot)
        let reader = try h.stream(nil, nil)
        try check(code(refused { _ = try reader.readAll() }) == "binary_truncated", "short stream")
      }

      add("pipe() writes into a callback and an OutputStream") { net in
        final class Into {
          var data = Data()
        }
        let into = Into()
        let each: (Data) -> Void = { chunk in into.data.append(chunk) }
        let (ent, h) = try handleOf(client(net), slot)
        try check(try h.pipe(each, nil, nil) === ent, "pipe entity")
        try check(into.data == net.file(path), "callback differs")
        let stream = OutputStream(toMemory: ())
        stream.open()
        _ = try h.pipe(stream, nil, nil)
        let written = stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data
        stream.close()
        try check(written == net.file(path), "stream differs")
      }
    } else {
      add("stream() and pipe() name the stream plugin") { net in
        let (_, h) = try handleOf(client(net), slot)
        let each: (Data) -> Void = { _ in }
        for err in [refused { _ = try h.stream(nil, nil) }, refused { _ = try h.pipe(each, nil, nil) }] {
          try check(code(err) == "binary_feature_inactive", code(err))
          try check(err?.message.contains("stream plugin") == true, err?.message ?? "")
        }
      }
    }

    if has("fs") {
      add("save() writes the file whole, owner-only, and never over one") { net in
        let dir = tmpdir()
        let file = dir + "/out.bin"
        let (ent, h) = try handleOf(client(net), slot)
        try check(try h.save(file, nil, nil) === ent, "save entity")
        try check(read(file) == net.file(path), "saved differs")
        let attrs = try FileManager.default.attributesOfItem(atPath: file)
        try check(((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o600, "mode")
        try Data("mine".utf8).write(to: URL(fileURLWithPath: file))
        net.reset()
        try check(code(refused { _ = try h.save(file, nil, nil) }) == "binary_exists", "exists")
        try check(read(file) == Data("mine".utf8), "the file was replaced")
        try check(net.seen().isEmpty, "an existing file is refused before any request")
        _ = try h.save(file, vm(("overwrite", .bool(true))), nil)
        try check(read(file) == net.file(path), "overwrite differs")
        try check(!entries(dir).contains { $0.hasSuffix(".part") }, "a partial file was left")
      }

      for (kind, longName) in [("ASCII", String(repeating: "n", count: 255)),
                               ("multi-byte", String(repeating: "\u{20AC}", count: 85))] {
        let caseName = "save() to a 255-byte " + kind + " name completes and leaves no partial file"
        add(caseName) { net in
          let dir = tmpdir()
          let file = dir + "/" + longName
          guard FileManager.default.createFile(atPath: file, contents: Data()) else {
            print("skip " + label + ": " + caseName + ": the file system holds no such name")
            return
          }
          try FileManager.default.removeItem(atPath: file)
          let (_, h) = try handleOf(client(net), slot)
          _ = try h.save(file, nil, nil)
          try check(read(file) == net.file(path), "saved differs")
          try check(!entries(dir).contains { $0.hasSuffix(".part") }, "a partial file was left")
        }
      }

      add("save() never writes through a link") { net in
        let dir = tmpdir()
        let aim = dir + "/aim.txt"
        let link = dir + "/link.bin"
        FileManager.default.createFile(atPath: aim, contents: Data("kept".utf8))
        guard (try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: aim)) != nil else {
          return
        }
        let (_, h) = try handleOf(client(net), slot)
        try check(code(refused { _ = try h.save(link, vm(("overwrite", .bool(true))), nil) }) ==
          "binary_path_refused", "link")
        try check(read(aim) == Data("kept".utf8), "the link's target changed")
        try check(net.seen().isEmpty, "a link is refused before any request")
      }

      add("a failed save leaves no partial file") { net in
        let dir = tmpdir()
        let (_, h) = try handleOf(client(net, nil, shortOptions()), slot)
        try check(code(refused { _ = try h.save(dir + "/x.bin", nil, nil) }) == "binary_truncated", "short")
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
      }

      add("an undeclared length past maxBytes fails, and leaves no partial file") { net in
        net.fault = "chunked"
        let dir = tmpdir()
        let (_, h) = try handleOf(client(net, vm(("maxBytes", .int(100)))), slot)
        try check(code(refused { _ = try h.save(dir + "/x.bin", nil, nil) }) == "binary_too_large", "maxBytes")
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
      }

      add("a cancelled save leaves no partial file") { net in
        net.fault = "stall"
        let dir = tmpdir()
        final class Flag {
          var on = false
        }
        let flag = Flag()
        let signal: () -> Bool = { flag.on }
        let progress: (VMap) -> Void = { _ in flag.on = true }
        let (_, h) = try handleOf(client(net), slot)
        let err = refused {
          _ = try h.save(dir + "/x.bin", nil, vm(("signal", .nat(signal)), ("progress", .nat(progress))))
        }
        try check(code(err) == "request_aborted", code(err))
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
      }

      for (given, expected) in [
        ("../../etc/passwd", "passwd"), ("/abs/x.wav", "x.wav"), ("C:\\dir\\y.wav", "y.wav"),
        ("CON.wav", "_CON.wav"), ("a\u{1}b\r\n.wav", "ab.wav"), ("..", ""),
      ] {
        add("saveInto() makes the name " + jsonify(.string(given), indent: 0) + " safe") { net in
          net.fileName = given
          let dir = tmpdir()
          let (_, h) = try handleOf(client(net), slot)
          if expected.isEmpty {
            try check(code(refused { _ = try h.saveInto(dir, nil, nil) }) == "binary_path_refused", "unsafe")
            _ = try h.saveInto(dir, vm(("name", .string("mine.bin"))), nil)
            try check(entries(dir) == ["mine.bin"], entries(dir).joined(separator: ","))
          } else {
            _ = try h.saveInto(dir, nil, nil)
            try check(entries(dir) == [expected], entries(dir).joined(separator: ","))
            try check(read(dir + "/" + expected) == net.file(path), "saved differs")
          }
        }
      }
    } else {
      add("save() and saveInto() name the fs plugin") { net in
        let (_, h) = try handleOf(client(net), slot)
        for err in [refused { _ = try h.save("x", nil, nil) }, refused { _ = try h.saveInto(".", nil, nil) }] {
          try check(code(err) == "binary_feature_inactive", code(err))
          try check(err?.message.contains("fs plugin") == true, err?.message ?? "")
        }
      }
    }

    return out
  }

  static func writeCases(_ slot: Slot) -> [Case] {
    let label = slot.entity + "." + slot.op + (slot.name.isEmpty ? "" : ":" + slot.name)
    var out: [Case] = []
    func add(_ name: String, _ run: @escaping (Server) throws -> Void) {
      out.append(Case(name: label + ": " + name, run: run))
    }
    let content = Data([0x52, 0x49, 0x46, 0x46, 0x00, 0xff]) + Data(label.utf8) + Data("\r\n--".utf8)

    add("put() sends bytes and resolves to the entity") { net in
      let (ent, h) = try handleOf(client(net), slot)
      try check(try h.put(BinarySource.bytes(content), nil, nil) === ent, "put entity")
      try check(net.seen().first?.body == content, "the bytes differ")
      try check(h.info()?.entries["etag"]?.asString == "\"v2\"", "etag")
    }

    add("a string is content, never a path") { net in
      let (_, h) = try handleOf(client(net), slot)
      _ = try h.put("/etc/passwd", nil, nil)
      try check(net.seen().first?.body == Data("/etc/passwd".utf8), "the string was not sent as itself")
    }

    add("put() is conditional") { net in
      let (_, h) = try handleOf(client(net), slot)
      let other = refused { _ = try h.put(BinarySource.bytes(content), vm(("ifMatch", .string("\"other\""))), nil) }
      try check(other?.status == 412, "if-match other")
      _ = try h.put(BinarySource.bytes(content), vm(("ifMatch", .string(etag))), nil)
      let sent = net.seen()
      try check(1 < sent.count && sent[1].headers["if-match"] == etag, "if-match sent")
      let none = refused { _ = try h.put(BinarySource.bytes(content), vm(("ifNoneMatch", .string("*"))), nil) }
      try check(none?.status == 412, "if-none-match")
    }

    add("write: false refuses before any request, by handle and by operation") { net in
      let (ent, h) = try handleOf(client(net, vm(("write", .bool(false)))), slot)
      try check(code(refused { _ = try h.put(BinarySource.bytes(content), nil, nil) }) == "binary_denied", "handle")
      let args = VMap(params(slot.point).entries)
      args.entries["$body"] = .nat(BinarySource.bytes(content))
      if !slot.name.isEmpty {
        args.entries["$action"] = .string(slot.name)
      }
      let err = refused {
        switch slot.op {
        case "create": _ = try ent.create(args, nil)
        case "patch": _ = try ent.patch(args, nil)
        default: _ = try ent.update(args, nil)
        }
      }
      try check(code(err) == "binary_denied", "operation")
      try check(net.seen().isEmpty, "something arrived")
    }

    if has("digest") {
      add("put() sends a digest of the content") { net in
        let (_, h) = try handleOf(client(net), slot)
        _ = try h.put(BinarySource.bytes(content), vm(("digest", .string("sha-256"))), nil)
        try check(net.seen().first?.headers["repr-digest"] == sha("sha-256", content), "repr-digest")
      }
    }

    if has("fs") {
      add("put() streams a file named in code") { net in
        let file = tmpdir() + "/up.bin"
        FileManager.default.createFile(atPath: file, contents: content)
        let sdk = client(net)
        let (_, h) = try handleOf(sdk, slot)
        final class Seen {
          var all: [VMap] = []
        }
        let seen = Seen()
        let progress: (VMap) -> Void = { p in seen.all.append(p) }
        _ = try h.put(try BinarySource.path(sdk, file), nil, vm(("progress", .nat(progress))))
        try check(net.seen().first?.body == content, "the file differs")
        try check(net.seen().first?.headers["content-length"] == String(content.count), "content-length")
        try check(seen.all.last?.entries["count"]?.asInt == Int64(content.count), "last progress")
      }

      add("a failed upload of a file carries neither its bytes nor its path") { net in
        let file = tmpdir() + "/secret-name.bin"
        FileManager.default.createFile(atPath: file, contents: content)
        let sdk = client(net)
        let (_, h) = try handleOf(sdk, slot)
        let err = refused { _ = try h.put(try BinarySource.path(sdk, file), vm(("ifMatch", .string("\"other\""))), nil) }
        guard let failed = err else {
          throw Failed(description: "expected a refusal")
        }
        let text = failed.message + jsonify(failed.resultVal, indent: 0) + jsonify(failed.specVal, indent: 0)
        try check(!text.contains(label), text)
        try check(!text.contains("secret-name"), text)
      }
    } else {
      add("BinarySource.path() names the fs plugin") { net in
        let err = refused { _ = try BinarySource.path(client(net), "x") }
        try check(code(err) == "binary_feature_inactive", code(err))
        try check(err?.message.contains("fs plugin") == true, err?.message ?? "")
      }
    }

    if has("fs") {
      add("a file upload is marked a transfer, with a reopen for another attempt") { net in
        let file = tmpdir() + "/again.bin"
        FileManager.default.createFile(atPath: file, contents: content)
        let seen = Recording()
        let sdk = client(net, nil, vm(("system", .map(vm(("fetch", .nat(seen.fetch)))))))
        let (_, h) = try handleOf(sdk, slot)
        _ = try h.put(try BinarySource.path(sdk, file), nil, nil)
        try check(gpath(seen.defs.first, "transfer", "direction").asString == "write", "direction")
        guard let reopen = gp(seen.defs.first, "reopen").asNative as? () -> (() throws -> Data?) else {
          throw Failed(description: "no reopen")
        }
        let again = reopen()
        var all = Data()
        while let chunk = try again() {
          all.append(chunk)
        }
        try check(all == content, "reopen() differs")
      }
    }

    if has("stream") {
      add("a streamed upload is marked a transfer, with no reopen") { net in
        let seen = Recording()
        let sdk = client(net, nil, vm(("system", .map(vm(("fetch", .nat(seen.fetch)))))))
        let (_, h) = try handleOf(sdk, slot)
        _ = try h.put(try BinarySource.stream(sdk, [content]), nil, nil)
        try check(gpath(seen.defs.first, "transfer", "direction").asString == "write", "direction")
        try check(gpath(seen.defs.first, "transfer", "slot").asString == slot.name, "slot")
        try check(isNil(gp(seen.defs.first, "reopen")), "a stream has a reopen")
      }

      add("a stream source past maxBuffer still moves, unbuffered") { net in
        let sdk = client(net, nil, vm(("maxBuffer", .int(1024))))
        let (_, h) = try handleOf(sdk, slot)
        _ = try h.put(try BinarySource.stream(sdk, (0..<64).map { Data(repeating: UInt8($0), count: 512) }), nil, nil)
        try check(net.seen().first?.body.count == 64 * 512, "the length differs")
        try check(net.seen().first?.body.last == 63, "the last byte differs")
      }

      add("a source that fails mid-send under its transfer limits reports its own error") { net in
        let sdk = client(net, vm(("idle", .int(5000)), ("connect", .int(5000))))
        let (_, h) = try handleOf(sdk, slot)
        var sent = false
        let breaking: () throws -> Data? = {
          if sent {
            throw ProjectNameError("broken", "the source broke mid-send", nil)
          }
          sent = true
          return Data(count: 65536)
        }
        let err = refused { _ = try h.put(try BinarySource.stream(sdk, breaking), nil, nil) }
        try check(err?.message.contains("the source broke mid-send") == true, err?.message ?? "none")
      }

      add("put() streams a source once, and refuses it spent") { net in
        let sdk = client(net)
        let (_, h) = try handleOf(sdk, slot)
        let src = try BinarySource.stream(sdk, [content.subdata(in: 0..<3), content.subdata(in: 3..<content.count)])
        _ = try h.put(src, nil, nil)
        try check(net.seen().first?.body == content, "the stream differs")
        try check(code(refused { _ = try h.put(src, nil, nil) }) == "binary_source_spent", "spent")
      }
    } else {
      add("BinarySource.stream() names the stream plugin") { net in
        let err = refused { _ = try BinarySource.stream(client(net), [Data]()) }
        try check(code(err) == "binary_feature_inactive", code(err))
        try check(err?.message.contains("stream plugin") == true, err?.message ?? "")
      }
    }

    return out
  }

  static func multipartCases(_ slot: Slot) -> [Case] {
    let action = gpath(slot.point, "select", "$action").asString
    let label = slot.entity + "." + slot.op + (action.map { ":" + $0 } ?? "")
    if !has("fs") && !has("stream") {
      return []
    }
    let field = (gpath(slot.point, "body", "fields").asList?.items ?? [])
      .first(where: { gp($0, "binary").asBool == true })
    let fieldName = gp(field ?? .noval, "name").asString ?? "file"
    let content = Data("part".utf8) + Data([0x00, 0xff]) + Data(label.utf8)

    return [Case(name: label + ": a multipart body streams its file part") { net in
      let sdk = client(net)
      let src: BinarySourceBase
      if has("fs") {
        let file = tmpdir() + "/part.bin"
        FileManager.default.createFile(atPath: file, contents: content)
        src = try BinarySource.path(sdk, file, type: "application/octet-stream")
      } else {
        src = try BinarySource.stream(sdk, [content], name: "part.bin")
      }
      let ent = slot.make(sdk)
      let args = VMap(params(slot.point).entries)
      args.entries[fieldName] = .nat(src)
      if let action = action {
        args.entries["$action"] = .string(action)
      }
      switch slot.op {
      case "create": _ = try ent.create(args, nil)
      case "patch": _ = try ent.patch(args, nil)
      default: _ = try ent.update(args, nil)
      }
      let body = latin1(net.seen().first?.body ?? Data())
      try check(body.contains("filename=\"part.bin\""), body)
      try check(body.contains(latin1(content)), body)
    }]
  }

  func testEverySlotMovesThroughTheFeature() throws {
    try BinaryTest.skipWithoutSlot()
    let found = BinaryTest.slots()
    var cases: [Case] = []
    for slot in found.read {
      cases.append(contentsOf: BinaryTest.readCases(slot))
    }
    for slot in found.write {
      cases.append(contentsOf: BinaryTest.writeCases(slot))
    }
    for slot in found.multipart {
      cases.append(contentsOf: BinaryTest.multipartCases(slot))
    }

    let net = Server()
    defer { net.stop() }
    for slot in found.read + found.write {
      let path = BinaryTest.url(slot.point)
      if net.media[path] == nil, let media = gpath(slot.point, "response", "media").asString {
        net.media[path] = media
      }
    }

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

    print("binary: ran \(ran) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }

    XCTAssertTrue(0 < cases.count, "no binary slot was found")
    XCTAssertEqual(failures, [])
  }
  // The same handle in test mode, against the test feature's byte store: no
  // listener, every slot seeded or written through the feature itself.
  static let store = 1000

  static func seeded(_ slot: Slot) -> Data {
    return Data((0..<store).map { UInt8(truncatingIfNeeded: $0 * 13 + slot.name.count) })
  }

  static func offline(_ slot: Slot, _ digest: String? = nil, _ typed: Bool = true) -> ProjectNameSDK {
    let media = gpath(slot.point, "response", "media").asString ??
      gpath(slot.point, "body", "media").asString ?? "application/octet-stream"
    let seed = vm(("data", .list(seeded(slot).map { Value.int(Int64($0)) })))
    if typed {
      seed.entries["type"] = .string(media)
    }
    if let digest = digest {
      seed.entries["digest"] = .string(digest)
    }
    return ProjectNameSDK.testSDK(
      vm(("entity", .map(vm((slot.entity, .map(vm(("p1", .map(params(slot.point))))))))),
        ("binary", .map(vm((slot.entity, .map(vm(("p1", .map(vm((slot.name.isEmpty ? "$body" : slot.name,
          .map(seed)))))))))))),
      vm(("feature", .map(vm(("binary", .map(vm(("active", .bool(true))))))))))
  }

  static func storeCases() -> [Case] {
    let found = slots()
    var out: [Case] = []
    func add(_ slot: Slot, _ name: String, _ run: @escaping () throws -> Void) {
      out.append(Case(name: slot.entity + ":" + (slot.name.isEmpty ? "(unnamed)" : slot.name) + ": " + name) { _ in
        try run()
      })
    }

    for slot in found.read {
      add(slot, "bytes() reads the seeded slot, verified where it can be") {
        let (_, h) = try handleOf(offline(slot), slot)
        try check(try h.bytes(nil, nil) == seeded(slot), "the seed differs")
        let info = try h.info()
        try check(info?.entries["size"]?.asInt == Int64(store), "size")
        let etag = info?.entries["etag"]?.asString ?? ""
        try check(etag.count == 34 && etag.hasPrefix("\"") && etag.hasSuffix("\""), etag)
        try check(gp(info?.entries["digest"] ?? .noval, "verified").asBool == has("digest"), "verified")
      }

      add(slot, "a seed of no type is answered as the type the read declares") {
        let (_, h) = try handleOf(offline(slot, nil, false), slot)
        try check(try h.bytes(nil, nil) == seeded(slot), "the seed differs")
        let type = try h.info()?.entries["type"]?.asString
        try check(type == essence(gpath(slot.point, "response", "media").asString ?? ""), type ?? "none")
      }

      add(slot, "info() answers while the entity lives") {
        let (ent, h) = try handleOf(offline(slot), slot)
        _ = try h.bytes(nil, nil)
        try check(h.info()?.entries["size"]?.asInt == Int64(store), "the info was lost")
        withExtendedLifetime(ent) {}
      }

      add(slot, "bytes() reads a range of each form") {
        let (_, h) = try handleOf(offline(slot), slot)
        try check(try h.bytes(range(10, 5), nil) == seeded(slot).subdata(in: 10..<15), "start/length")
        let span = try h.info()?.entries["range"]?.asMap
        try check(span?.entries["start"]?.asInt == 10 && span?.entries["end"]?.asInt == 14 &&
          span?.entries["total"]?.asInt == Int64(store), "the info range")
        try check(try h.bytes(vm(("range", .map(vm(("last", .int(4)))))), nil) ==
          seeded(slot).subdata(in: (store - 4)..<store), "last")
      }

      add(slot, "ifMatch reads the version named, and refuses another") {
        let (_, h) = try handleOf(offline(slot), slot)
        _ = try h.bytes(nil, nil)
        let etag = try h.info()?.entries["etag"] ?? .noval
        try check(try h.bytes(vm(("ifMatch", etag)), nil) == seeded(slot), "ifMatch")
        try check(refused { _ = try h.bytes(vm(("ifMatch", .string("\"other\""))), nil) }?.status == 412, "412")
      }

      add(slot, "a seeded digest that does not match fails closed") {
        let (_, h) = try handleOf(offline(slot, sha("sha-256", Data("not the content".utf8))), slot)
        if has("digest") {
          try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_digest_mismatch", "mismatch")
        } else {
          _ = try h.bytes(nil, nil)
          try check(gp(h.info()?.entries["digest"] ?? .noval, "verified").asBool == false, "verified")
        }
      }

      if has("stream") {
        add(slot, "stream() and pipe() read the slot") {
          let (_, h) = try handleOf(offline(slot), slot)
          try check(try h.stream(nil, nil).readAll() == seeded(slot), "stream")
          final class Into {
            var data = Data()
          }
          let into = Into()
          let each: (Data) -> Void = { chunk in into.data.append(chunk) }
          _ = try h.pipe(each, nil, nil)
          try check(into.data == seeded(slot), "pipe")
        }
      }

      if has("fs") {
        add(slot, "save() writes the slot to a file") {
          let (ent, h) = try handleOf(offline(slot), slot)
          let file = tmpdir() + "/saved.bin"
          try check(try h.save(file, nil, nil) === ent, "save entity")
          try check(read(file) == seeded(slot), "saved")
        }
      }
    }

    for slot in found.write {
      guard let reading = found.read.first(where: { $0.entity == slot.entity && $0.name == slot.name }) else {
        continue
      }
      let content = Data("stored".utf8) + Data([0x00, 0xff]) + Data(slot.name.utf8)

      add(slot, "put() stores what bytes() then reads, under its conditions") {
        let sdk = offline(reading)
        let (_, h) = try handleOf(sdk, slot)
        _ = try h.bytes(nil, nil)
        let before = try h.info()?.entries["etag"] ?? .noval
        try check(refused { _ = try h.put(BinarySource.bytes(content), vm(("ifMatch", .string("\"other\""))), nil) }?.status == 412,
          "if-match other")
        try check(refused { _ = try h.put(BinarySource.bytes(content), vm(("ifNoneMatch", .string("*"))), nil) }?.status == 412,
          "if-none-match")
        _ = try h.put(BinarySource.bytes(content), vm(("ifMatch", before)), nil)
        try check(h.info()?.entries["etag"] != before, "the stored version did not change")
        try check(try h.bytes(nil, nil) == content, "read back")
      }

      if has("digest") {
        add(slot, "put() with a digest is checked by the store") {
          let sdk = offline(reading)
          let (_, h) = try handleOf(sdk, slot)
          _ = try h.put(BinarySource.bytes(content), vm(("digest", .string("sha-256"))), nil)
          try check(try h.bytes(nil, nil) == content, "read back")
        }
      }

      if has("stream") {
        add(slot, "put() of a stream source stores it whole") {
          let sdk = offline(reading)
          let (_, h) = try handleOf(sdk, slot)
          _ = try h.put(try BinarySource.stream(sdk, [content.subdata(in: 0..<3), content.subdata(in: 3..<content.count)]),
            nil, nil)
          try check(try h.bytes(nil, nil) == content, "read back")
        }
      }
    }
    return out
  }

  func testTheStoreAnswersEverySlotOffline() throws {
    try BinaryTest.skipWithoutSlot()
    let cases = BinaryTest.storeCases()
    var failures: [String] = []
    for kase in cases {
      do {
        try kase.run(BinaryTest.idle)
        print("ok " + kase.name)
      } catch {
        failures.append(kase.name + ": " + errMessage(error))
      }
    }
    print("binary: store ran \(cases.count) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }
    XCTAssertTrue(0 < cases.count, "no binary slot was found")
    XCTAssertEqual(failures, [])
  }

  // No case of the store's reaches a listener; this one stands in for it.
  static let idle = Server()

  // A transport that keeps each fetch definition it is handed and answers 200.
  final class Recording {
    var defs: [VMap] = []

    lazy var fetch: SystemFetch = { [unowned self] _, def in
      self.defs.append(def)
      if let reader = gp(def, "body").asNative as? () throws -> Data? {
        while (try? reader()) ?? nil != nil {}
      }
      let res = VMap()
      res.entries["status"] = .int(200)
      res.entries["statusText"] = .string("OK")
      res.entries["headers"] = .map(vm(("content-type", .string("application/json"))))
      res.entries["json"] = .nat({ () -> Value in .map(VMap()) } as NativeCall0)
      res.entries["body"] = .string("{}")
      return .map(res)
    }
  }

  // What two reviews found a server, a path or a caller could do to a file
  // transfer, each as a case: the hardening block on a scripted system.fetch
  // and the file plugins, the transport block on listeners of its own.

  static let file = Data(("FILE-" + String(repeating: "x", count: 995)).utf8)
  static let big = 1048576
  static let cut = 200000
  static let whole = Data((0..<big).map { UInt8(truncatingIfNeeded: $0 * 13 + 5) })

  typealias Reply = (String, VMap, Int) -> Value

  // A system.fetch that answers each request from a script, reads the whole
  // body it is sent, and keeps each call. A body that fails to read is the
  // transport's failure, as it would be on the wire.
  final class Scripted {
    private let lock = NSLock()
    private var seenUrls: [String] = []
    private var seenDefs: [VMap] = []
    private var seenSizes: [Int] = []
    private let script: Reply

    init(_ script: @escaping Reply) {
      self.script = script
    }

    var urls: [String] {
      lock.lock()
      defer { lock.unlock() }
      return seenUrls
    }

    var defs: [VMap] {
      lock.lock()
      defer { lock.unlock() }
      return seenDefs
    }

    var sizes: [Int] {
      lock.lock()
      defer { lock.unlock() }
      return seenSizes
    }

    var calls: Int { urls.count }

    var fetch: SystemFetch {
      return { [self] url, def in take(url, def) }
    }

    private func take(_ url: String, _ def: VMap) -> Value {
      var size = 0
      var failure: Error? = nil
      let body = gp(def, "body")
      if let reader = body.asNative as? () throws -> Data? {
        do {
          while let chunk = try reader() {
            size += chunk.count
          }
        } catch {
          failure = error
        }
      } else if let data = bytesOf(body) {
        size = data.count
      } else if let text = body.asString {
        size = text.utf8.count
      }
      lock.lock()
      seenUrls.append(url)
      seenDefs.append(def)
      seenSizes.append(size)
      let count = seenUrls.count
      lock.unlock()
      if let failure = failure {
        return .map(vm(("err", .nat(failure))))
      }
      return script(url, def, count)
    }
  }

  // A body that counts what its reader pulls, and whether it was let go.
  final class Counted {
    final class State {
      let lock = NSLock()
      var pulls = 0
      var closed = false
    }

    let state: State
    let reader: () throws -> Data?
    let cancel: () -> Void

    init(_ chunks: Int, _ size: Int) {
      let made = State()
      state = made
      reader = {
        made.lock.lock()
        defer { made.lock.unlock() }
        if made.closed {
          throw Failed(description: "closed")
        }
        made.pulls += 1
        if chunks < made.pulls {
          return nil
        }
        return Data(repeating: UInt8(truncatingIfNeeded: made.pulls), count: size)
      }
      cancel = {
        made.lock.lock()
        made.closed = true
        made.lock.unlock()
      }
    }

    var pulls: Int {
      state.lock.lock()
      defer { state.lock.unlock() }
      return state.pulls
    }

    var closed: Bool {
      state.lock.lock()
      defer { state.lock.unlock() }
      return state.closed
    }
  }

  // A count shared with a closure that runs on another thread.
  final class Tally {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func add(_ n: Int = 1) -> Int {
      lock.lock()
      defer { lock.unlock() }
      count += n
      return count
    }

    var value: Int {
      lock.lock()
      defer { lock.unlock() }
      return count
    }
  }

  // An answer of the transport contract: a body as a reader, its release.
  static func reply(_ status: Int, _ headers: [(String, String)], _ body: Data? = nil,
    _ reader: (() throws -> Data?)? = nil, _ cancel: (() -> Void)? = nil) -> Value
  {
    let res = VMap()
    res.entries["status"] = .int(Int64(status))
    res.entries["statusText"] = .string(200 == status ? "OK" : "Status \(status)")
    let named = VMap()
    for (name, value) in headers {
      named.entries[name.lowercased()] = .string(value)
    }
    res.entries["headers"] = .map(named)
    if let reader = reader {
      res.entries["stream"] = .nat(reader)
    } else if let body = body, 204 != status && 304 != status {
      var pending: Data? = body
      let once: () throws -> Data? = {
        let chunk = pending
        pending = nil
        return chunk
      }
      res.entries["stream"] = .nat(once)
    }
    if let cancel = cancel {
      res.entries["cancel"] = .nat(cancel)
    }
    return .map(res)
  }

  static func jsonReply(_ status: Int, _ text: String, _ headers: [(String, String)] = []) -> Value {
    let res = VMap()
    res.entries["status"] = .int(Int64(status))
    res.entries["statusText"] = .string(200 == status ? "OK" : "Status \(status)")
    let named = vm(("content-type", .string("application/json")))
    for (name, value) in headers {
      named.entries[name.lowercased()] = .string(value)
    }
    res.entries["headers"] = .map(named)
    let parsed = (try? JSON.parse(text)) ?? .noval
    res.entries["json"] = .nat({ () -> Value in parsed } as NativeCall0)
    res.entries["body"] = .string(text)
    return .map(res)
  }

  static func media(_ slot: Slot) -> String {
    return gpath(slot.point, "response", "media").asString ?? "application/octet-stream"
  }

  static func typed(_ slot: Slot, _ extra: (String, String)...) -> [(String, String)] {
    return [("content-type", media(slot))] + extra
  }

  static func at(_ base: String, _ opts: VMap? = nil, _ sdkopts: VMap? = nil) -> ProjectNameSDK {
    let binary = vm(("active", .bool(true)))
    for (key, value) in opts?.entries ?? [:] {
      binary.entries[key] = value
    }
    let features = VMap()
    for (key, value) in gp(sdkopts, "feature").asMap?.entries ?? [:] {
      features.entries[key] = value
    }
    features.entries["binary"] = .map(binary)
    let options = VMap()
    for (key, value) in sdkopts?.entries ?? [:] {
      options.entries[key] = value
    }
    options.entries["base"] = .string(base)
    options.entries["feature"] = .map(features)
    return ProjectNameSDK(options)
  }

  static func via(_ s: Scripted, _ opts: VMap? = nil, _ sdkopts: VMap? = nil) -> ProjectNameSDK {
    let options = VMap()
    for (key, value) in sdkopts?.entries ?? [:] {
      options.entries[key] = value
    }
    options.entries["system"] = .map(vm(("fetch", .nat(s.fetch))))
    return at("http://api.test", opts, options)
  }

  static func supplied(_ fetch: @escaping SystemFetch) -> ProjectNameSDK {
    return at("http://api.test", nil, vm(("system", .map(vm(("fetch", .nat(fetch)))))))
  }

  // Everything an error shows: its message and its record.
  static func seenIn(_ err: ProjectNameError?) -> String {
    guard let err = err else {
      return "none"
    }
    return err.message + jsonify(.map(err.record()), indent: 0)
  }

  // A FIFO, where the platform makes one it sees as one.
  static func fifo(_ path: String) -> Bool {
    guard 0 == mkfifo(path, 0o600) else {
      return false
    }
    var info = stat()
    return 0 == lstat(path, &info) && (Int(info.st_mode) & 0o170000) == 0o010000
  }

  // Whether this file system holds a name in this directory.
  static func fsHolds(_ dir: String, _ name: String) -> Bool {
    let path = dir + "/" + name
    guard FileManager.default.createFile(atPath: path, contents: Data()) else {
      return false
    }
    try? FileManager.default.removeItem(atPath: path)
    return true
  }

  // A name as RFC 5987 writes it: every byte outside the unreserved set escaped.
  static func encoded(_ name: String) -> String {
    var out = ""
    for byte in name.utf8 {
      let kept = (0x41 <= byte && byte <= 0x5a) || (0x61 <= byte && byte <= 0x7a) ||
        (0x30 <= byte && byte <= 0x39) || byte == 0x2d || byte == 0x2e || byte == 0x5f || byte == 0x7e
      if kept {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else {
        let hex = String(byte, radix: 16, uppercase: true)
        out += "%" + (hex.count == 1 ? "0" + hex : hex)
      }
    }
    return out
  }

  static func operate(_ slot: Slot, _ sdk: ProjectNameSDK, _ data: VMap) throws {
    let ent = slot.make(sdk)
    switch slot.op {
    case "create": _ = try ent.create(data, nil)
    case "patch": _ = try ent.patch(data, nil)
    default: _ = try ent.update(data, nil)
    }
  }

  // The operation's arguments: its path parameters, its action, and the file.
  static func carrying(_ slot: Slot, _ field: String, _ source: BinarySourceBase) -> VMap {
    let data = VMap(params(slot.point).entries)
    if let action = gpath(slot.point, "select", "$action").asString {
      data.entries["$action"] = .string(action)
    }
    data.entries[field] = .nat(source)
    return data
  }

  // A feature this SDK was generated with.
  static func featured(_ name: String) -> Bool {
    return SdkConfig.makeFeature(name).getName() == name
  }

  static func saveIntoTable(_ read: Slot, _ table: [(String, String?)]) throws {
    for (header, name) in table {
      let dir = tmpdir()
      let s = Scripted { _, _, _ in reply(200, typed(read, ("content-disposition", header)), file) }
      let h = try handleOf(via(s), read).h
      if let name = name {
        _ = try h.saveInto(dir, nil, nil)
        try check(entries(dir) == [name], header + ": " + entries(dir).joined(separator: ","))
      } else {
        try check(code(refused { _ = try h.saveInto(dir, nil, nil) }) == "binary_path_refused", header)
        try check(entries(dir).isEmpty, header + ": " + entries(dir).joined(separator: ","))
      }
    }
  }

  static func hardening() -> [Case] {
    let found = slots()
    let write = found.write.first(where: { w in found.read.contains { $0.entity == w.entity && $0.name == w.name } })
      ?? found.write.first
    var out: [Case] = []
    func add(_ name: String, _ run: @escaping (Server) throws -> Void) {
      out.append(Case(name: name, run: run))
    }

    if let read = found.read.first {
      add("H1: a 204, a 300 and a redirect past the hop limit are their status errors") { _ in
        for (status, body) in [(204, nil as Data?), (300, Data("CHOICES".utf8))] {
          let s = Scripted { _, _, _ in reply(status, typed(read), body) }
          let err = refused { _ = try handleOf(via(s), read).h.bytes(nil, nil) }
          try check(code(err) == "request_status", "\(status): " + code(err))
          try check(err?.status == status, "\(status): status \(err?.status ?? 0)")
        }
        let loop = Scripted { url, _, _ in reply(302, typed(read, ("location", url)), Data("NOT-THE-FILE".utf8)) }
        let err = refused { _ = try handleOf(via(loop), read).h.bytes(nil, nil) }
        try check(code(err) == "request_status" && err?.status == 302, code(err))
        try check(loop.calls == 6, "calls \(loop.calls)")
      }

      add("H2: a Content-Range other than the range asked, or unparsable, is refused") { _ in
        let ten = vm(("start", .int(0)), ("length", .int(10)))
        let table: [(VMap, String)] = [
          (vm(("last", .int(10))), "bytes 0-9/*"),
          (ten, "bytes 0-9/5"),
          (vm(("start", .int(5)), ("length", .int(3))), "bytes 7-5/*"),
          (ten, "bytes 0-9/99999999999999999999"),
          (ten, "bytes +0-9/10"),
          (ten, "bytes 0x0-9/10"),
          (ten, "Bytes 0-9/10"),
        ]
        for (asked, header) in table {
          let s = Scripted { _, _, _ in
            reply(206, typed(read, ("content-range", header), ("content-length", "10")), file.prefix(10))
          }
          let err = refused { _ = try handleOf(via(s), read).h.bytes(vm(("range", .map(asked))), nil) }
          try check(code(err) == "binary_truncated", header + ": " + code(err))
        }
        let s = Scripted { _, _, _ in
          reply(206, typed(read, ("content-range", "bytes 0-9/1000"), ("content-length", "10")), file.prefix(10))
        }
        try check(try handleOf(via(s), read).h.bytes(range(0, 10), nil) == file.prefix(10), "the range answered")
      }

      add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large") { _ in
        let hex = Scripted { _, _, _ in reply(200, typed(read, ("content-length", "0x10")), file) }
        try check(try handleOf(via(hex), read).h.bytes(nil, nil).count == file.count, "0x10")
        let huge = Scripted { _, _, _ in reply(200, typed(read, ("content-length", "99999999999999999999")), file) }
        let err = refused { _ = try handleOf(via(huge), read).h.bytes(nil, nil) }
        try check(code(err) == "binary_too_large", code(err))
      }

      add("H4: a body that ends before its declared length is binary_truncated, its cause unseen") { _ in
        let s = Scripted { _, _, _ in
          var given = 0
          let reader: () throws -> Data? = {
            if 5 <= given {
              throw Failed(description: "terminated at /local/x")
            }
            given += 1
            return Data([0])
          }
          return reply(200, typed(read, ("content-length", "10")), nil, reader)
        }
        let err = refused { _ = try handleOf(via(s), read).h.bytes(nil, nil) }
        try check(code(err) == "binary_truncated", seenIn(err))
        try check(!seenIn(err).contains("/local/x"), seenIn(err))
      }

      add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid") { _ in
        if has("stream") {
          for bad in [Value.int(-1), .double(1.5)] {
            let s = Scripted { _, _, _ in reply(200, typed(read), file) }
            let reader = try handleOf(via(s, vm(("maxBytes", bad))), read).h.stream(nil, nil)
            try check(try reader.readAll().count == file.count, "maxBytes " + jsonify(bad, indent: 0))
          }
        }
        let s = Scripted { _, _, _ in reply(200, typed(read), file) }
        let past = vm(("range", .map(vm(("start", .int(9007199254740991)), ("length", .int(2))))))
        try check(code(refused { _ = try handleOf(via(s), read).h.bytes(past, nil) }) == "binary_range_invalid",
          "a range past 2^53")
        try check(s.calls == 0, "a request was sent")
      }

      add("H6: a digest that does not parse fails closed; of two, the last counts") { _ in
        let bad = Scripted { _, _, _ in reply(200, typed(read, ("repr-digest", "sha-256=:not base64!:")), file) }
        let err = refused { _ = try handleOf(via(bad), read).h.bytes(nil, nil) }
        try check(code(err) == "binary_digest_mismatch", seenIn(err))
        let twice = Scripted { _, _, _ in
          reply(200, typed(read, ("repr-digest", sha("sha-256", Data("x".utf8)) + ", " + sha("sha-256", file))), file)
        }
        let h = try handleOf(via(twice), read).h
        try check(try h.bytes(nil, nil) == file, "the bytes differ")
        let info = try h.info()
        try check(gp(info?.entries["digest"] ?? .noval, "verified").asBool == has("digest"), "verified")
      }

      add("H7: an error answer to a file point is read to 64 KiB, the rest let go") { _ in
        let body = Counted(1024, 1024)
        let s = Scripted { _, _, _ in
          reply(500, [("content-type", "application/json")], nil, body.reader, body.cancel)
        }
        let err = refused { _ = try handleOf(via(s), read).h.bytes(nil, nil) }
        try check(err?.status == 500, seenIn(err))
        try check(body.pulls <= 64 + 3, "pulled \(body.pulls) chunks")
        try check(body.closed, "the rest was not let go")
      }

      add("H13: the explain record never holds the transfer record") { _ in
        let canary = Data(("H13-CANARY-" + String(repeating: "z", count: 40)).utf8)
        let s = Scripted { _, _, _ in reply(200, typed(read), canary) }
        let explain = VMap()
        _ = try handleOf(via(s), read).h.bytes(nil, vm(("explain", .map(explain))))
        guard let fetchdef = explain.entries["fetchdef"]?.asMap else {
          throw Failed(description: "no explain record")
        }
        try check(fetchdef.entries["transfer"] == nil && fetchdef.entries["reopen"] == nil,
          "the explain record holds the transfer record")
        try check(!jsonify(.map(explain), indent: 0).contains("H13-CANARY"), "the bytes reached explain")
      }

      add("H16: a refused or abandoned download releases its body") { _ in
        let wrong = Counted(10, 100)
        let s = Scripted { _, _, _ in reply(200, [("content-type", "text/html")], nil, wrong.reader, wrong.cancel) }
        let err = refused { _ = try handleOf(via(s), read).h.bytes(nil, nil) }
        try check(code(err) == "binary_type_unexpected", code(err))
        try check(wrong.closed, "the refused body was not let go")
        if has("stream") {
          let left = Counted(10, 100)
          let u = Scripted { _, _, _ in reply(200, typed(read), nil, left.reader, left.cancel) }
          let reader = try handleOf(via(u), read).h.stream(nil, nil)
          _ = try reader.read()
          reader.cancel()
          try check(left.closed, "an abandoned stream() did not let its body go")
        }
      }

      // Measured against an entity that made no transfer: where the platform
      // keeps that one too, the case says so and checks nothing.
      add("H17: the feature keeps no entity alive") { _ in
        let s = Scripted { _, _, _ in reply(200, typed(read), file) }
        weak var plain: ProjectNameEntityBase? = nil
        weak var moved: ProjectNameEntityBase? = nil
        do {
          let sdk = via(s)
          let untouched = read.make(sdk)
          plain = untouched
          let pair = try handleOf(sdk, read)
          _ = try pair.h.bytes(nil, nil)
          try check(try pair.h.info() != nil, "no info")
          moved = pair.ent
        }
        if plain != nil {
          print("binary: hardening: an entity outlives its scope here, H17 not measured")
          return
        }
        try check(moved == nil, "the feature kept an entity alive")
      }

      if has("stream") {
        add("H42: a stream() that was never read is let go by cancel()") { _ in
          for times in [1, 2] {
            let body = Counted(64, 1024)
            let s = Scripted { _, _, _ in reply(200, typed(read), nil, body.reader, body.cancel) }
            let reader = try handleOf(via(s), read).h.stream(nil, nil)
            for _ in 0..<times {
              reader.cancel()
            }
            try check(body.closed, "\(times): the response of an unread stream was kept")
          }
        }

        add("H19: a slow reader holds the download back") { _ in
          let body = Counted(64, 1024)
          let s = Scripted { _, _, _ in reply(200, typed(read), nil, body.reader, body.cancel) }
          let reader = try handleOf(via(s), read).h.stream(nil, nil)
          var taken = 0
          while taken < 3, let chunk = try reader.read(), !chunk.isEmpty {
            taken += 1
          }
          try check(body.pulls <= taken + 3, "pulled \(body.pulls) for \(taken)")
          reader.cancel()
        }
      }

      add("H20: a supplied fetch is asked not to follow, and its own redirect is refused") { _ in
        let hop = Scripted { _, _, _ in reply(302, typed(read, ("location", "http://elsewhere.test/f")), Data()) }
        let err = refused { _ = try handleOf(via(hop), read).h.bytes(nil, nil) }
        try check(code(err) == "binary_redirect_refused", seenIn(err))
        try check(gp(hop.defs.first, "redirect").asString == "manual", "the fetch was not asked for manual")
        let followed = Scripted { _, _, _ in
          let res = reply(200, typed(read), file)
          if let map = res.asMap {
            map.entries["redirected"] = .bool(true)
            map.entries["url"] = .string("http://elsewhere.test/f")
          }
          return res
        }
        let taken = refused { _ = try handleOf(via(followed), read).h.bytes(nil, nil) }
        try check(code(taken) == "binary_redirect_refused", seenIn(taken))
      }

      // A swift progress callback cannot throw: its type is (VMap) -> Void.
      // What is left of the rule is the order: the record before the last report.
      add("H22: the last progress report of a read sees its record") { _ in
        final class Seen {
          var last: Value = .noval
        }
        let seen = Seen()
        let s = Scripted { _, _, _ in reply(200, typed(read, ("etag", "\"k1\"")), file) }
        let h = try handleOf(via(s), read).h
        let progress: (VMap) -> Void = { _ in
          seen.last = (try? h.info())?.entries["etag"] ?? .noval
        }
        try check(try h.bytes(nil, vm(("progress", .nat(progress)))) == file, "the bytes differ")
        try check(s.calls == 1, "calls \(s.calls)")
        try check(seen.last == .string("\"k1\""), "the final report came before the record")
      }

      add("H29: a coded answer is never digest-verified; identity listed twice is identity") { _ in
        let coded = gzip(file)
        let digests: [(String, String)] = [("content-digest", sha("sha-256", coded)), ("repr-digest", sha("sha-256", coded))]
        let s = Scripted { _, _, _ in reply(200, typed(read) + [("content-encoding", "gzip")] + digests, file) }
        let h = try handleOf(via(s, vm(("identity", .bool(false)))), read).h
        try check(try h.bytes(nil, nil) == file, "the bytes differ")
        let digest = try h.info()?.entries["digest"]?.asMap
        try check(gp(digest, "algorithm").asString == "sha-256" && gp(digest, "verified").asBool == false &&
          gp(digest, "reason").asString == "coded", jsonify(digest.map { Value.map($0) } ?? .noval, indent: 0))
        let required = Scripted { _, _, _ in reply(200, typed(read) + [("content-encoding", "gzip")] + digests, file) }
        let err = refused {
          _ = try handleOf(via(required, vm(("identity", .bool(false)), ("requireDigest", .bool(true)))), read).h
            .bytes(nil, nil)
        }
        try check(code(err) == "binary_digest_required", seenIn(err))
        for listed in ["identity, identity", " IDENTITY ,identity"] {
          let u = Scripted { _, _, _ in
            reply(200, typed(read, ("content-encoding", listed), ("repr-digest", sha("sha-256", file))), file)
          }
          let one = try handleOf(via(u), read).h
          try check(try one.bytes(nil, nil) == file, listed)
          let info = try one.info()
          try check(gp(info?.entries["digest"] ?? .noval, "verified").asBool == has("digest"), listed)
        }
      }

      // A swift dictionary keeps any key as a key; the rule's other half, a
      // slot checked before info(), holds.
      add("A11: a slot name is never a key of a plain table, nor is a digest name") { _ in
        let s = Scripted { _, _, _ in
          reply(200, typed(read, ("repr-digest", "__proto__=:AAAA:, constructor=x, " + sha("sha-256", file))), file)
        }
        let h = try handleOf(via(s), read).h
        _ = try h.bytes(nil, nil)
        let info = try h.info()
        try check(gp(info?.entries["digest"] ?? .noval, "verified").asBool == has("digest"), "verified")
        if let named = found.read.first(where: { !$0.name.isEmpty }) {
          let ent = named.make(via(s))
          for name in ["toString", "__proto__", "constructor", "hashCode"] {
            guard let handle = CodecEntities.handle(ent, name) else {
              throw Failed(description: "no handle for " + name)
            }
            try check(code(refused { _ = try handle.info() }) == "binary_slot_unknown", name)
          }
        }
      }

      add("A11: an unread body is let go, whatever refused it") { _ in
        for status in [304, 200] {
          let body = Counted(10, 10)
          let s = Scripted { _, _, _ in
            reply(status, [("content-type", 304 == status ? media(read) : "text/html")], nil, body.reader, body.cancel)
          }
          _ = refused { _ = try handleOf(via(s), read).h.bytes(nil, nil) }
          try check(body.closed, "the body of a \(status) was not let go")
        }
      }

      if has("stream") && has("digest") {
        add("A6: a stream() that fails while it is read is the SDK's error, with its prefix") { _ in
          let s = Scripted { _, _, _ in reply(200, typed(read, ("repr-digest", sha("sha-256", Data("other".utf8)))), file) }
          let reader = try handleOf(via(s), read).h.stream(nil, nil)
          let err = refused { _ = try reader.readAll() }
          try check(code(err) == "binary_digest_mismatch", seenIn(err))
          let parts = (err?.message ?? "").components(separatedBy: ": ")
          try check(3 <= parts.count && parts[0].hasSuffix("SDK") && parts[2].hasPrefix("The file does not match"),
            err?.message ?? "none")
          try check((err?.message ?? "").components(separatedBy: "SDK: ").count == 2, "the prefix twice")
        }
      }

      if has("stream") && featured("metrics") && featured("audit") {
        add("A6: a stream() is recorded as handed over, with no byte count") { _ in
          final class Sunk {
            var metrics: [VMap] = []
            var audit: [VMap] = []
          }
          let sunk = Sunk()
          let msink: (VMap) throws -> Void = { record in sunk.metrics.append(record) }
          let asink: (VMap) throws -> Void = { record in sunk.audit.append(record) }
          let s = Scripted { _, _, _ in reply(200, typed(read, ("content-length", String(file.count))), file) }
          let sdk = via(s, nil, vm(("feature", .map(vm(
            ("metrics", .map(vm(("active", .bool(true)), ("sink", .nat(msink))))),
            ("audit", .map(vm(("active", .bool(true)), ("sink", .nat(asink))))))))))
          let h = try handleOf(sdk, read).h
          try check(try h.stream(nil, nil).readAll().count == file.count, "the stream differs")
          try check(isNil(gpath(sunk.metrics.last, "total", "bytes")), "a streamed read was counted")
          try check(gp(sunk.audit.last, "streamed").asBool == true && isNil(gp(sunk.audit.last, "bytes")),
            "the audit entry of a stream")
          try check(try h.bytes(nil, nil) == file, "the bytes differ")
          try check(gpath(sunk.metrics.last, "total", "bytes", "read").asInt == Int64(file.count) &&
            gpath(sunk.metrics.last, "total", "bytes", "written").asInt == 0, "the bytes read")
          try check(gp(sunk.audit.last, "bytes").asInt == Int64(file.count) && isNil(gp(sunk.audit.last, "streamed")),
            "the audit entry of a read")
        }
      }
    }

    if let read = found.read.first, has("fs") {
      add("H1: a 304 to a conditional save leaves the file and creates nothing") { _ in
        let dir = tmpdir()
        let path = dir + "/keep.wav"
        FileManager.default.createFile(atPath: path, contents: Data("PRECIOUS-LOCAL-COPY".utf8))
        let s = Scripted { _, _, _ in reply(304, typed(read, ("etag", "\"v1\""))) }
        let err = refused {
          _ = try handleOf(via(s), read).h.save(path, vm(("overwrite", .bool(true)), ("ifNoneMatch", .string("\"v1\""))), nil)
        }
        try check(code(err) == "request_status" && err?.status == 304, seenIn(err))
        try check(BinaryTest.read(path) == Data("PRECIOUS-LOCAL-COPY".utf8), "the file was replaced")
        try check(entries(dir) == ["keep.wav"], entries(dir).joined(separator: ","))
      }

      add("H8 H9: a missing directory and a long name are refused before any request, naming no path") { _ in
        let dir = tmpdir()
        let table = [(dir + "/no-such-sub/x.wav", "no-such-sub"),
                     (dir + "/" + String(repeating: "n", count: 300) + ".wav", "nnnnnnnnnn")]
        for (path, mark) in table {
          let s = Scripted { _, _, _ in reply(200, typed(read), file) }
          let explain = VMap()
          let err = refused { _ = try handleOf(via(s), read).h.save(path, nil, vm(("explain", .map(explain)))) }
          try check(code(err) == "binary_path_refused", mark + ": " + seenIn(err))
          try check(s.calls == 0, mark + ": a request was sent")
          let seen = seenIn(err) + jsonify(.map(explain), indent: 0)
          try check(!seen.contains(dir) && !seen.contains(mark), seen)
        }
      }

      add("H9: a special file is never a destination, nor a source") { _ in
        let dir = tmpdir()
        let pipe = dir + "/pipe"
        if fifo(pipe) {
          let s = Scripted { _, _, _ in reply(200, typed(read), file) }
          let err = refused { _ = try handleOf(via(s), read).h.save(pipe, vm(("overwrite", .bool(true))), nil) }
          try check(code(err) == "binary_path_refused", seenIn(err))
          try check(s.calls == 0, "a request was sent")
        } else {
          print("binary: hardening: no FIFO on this platform, the FIFO half skipped")
        }
        if FileManager.default.fileExists(atPath: "/dev/zero") {
          let err = refused { _ = try BinarySource.path(via(Scripted { _, _, _ in .noval }), "/dev/zero") }
          try check(code(err) == "binary_source_refused", seenIn(err))
        }
      }

      add("H10: a server name of 250 bytes saves whole; of 300, cut at a character") { _ in
        let longName = String(repeating: "a", count: 246) + ".wav"
        let wide = String(repeating: "\u{e9}", count: 150) + ".wav"
        for name in [longName, wide] {
          let dir = tmpdir()
          if !fsHolds(dir, String(repeating: "b", count: 255)) ||
            (!name.utf8.allSatisfy({ $0 < 0x80 }) && !fsHolds(dir, "\u{e9}"))
          {
            print("binary: hardening: no 255-byte or UTF-8 names here, a part of H10 skipped")
            continue
          }
          let s = Scripted { _, _, _ in
            reply(200, typed(read, ("content-disposition", "attachment; filename*=UTF-8''" + encoded(name))), file)
          }
          _ = try handleOf(via(s), read).h.saveInto(dir, nil, nil)
          let saved = entries(dir)
          try check(saved.count == 1, saved.joined(separator: ","))
          let got = saved[0]
          try check(got.utf8.count <= 255, got)
          try check(got == name || name.hasPrefix(got), got)
          try check(BinaryTest.read(dir + "/" + got) == file, "the saved bytes differ")
        }
      }

      add("H11: dotfiles, controls and bidi controls never reach a saved name") { _ in
        try saveIntoTable(read, [
          ("attachment; filename=\".bashrc\"", "bashrc"),
          ("attachment; filename*=UTF-8''" + encoded("invoice\u{202E}txt.exe"), "invoicetxt.exe"),
          ("attachment; filename*=UTF-8''" + encoded("a\u{85}b\u{2028}c.wav"), "abc.wav"),
          ("attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"),
          ("attachment; filename*=UTF-8''%E3%80%80", nil),
        ])
      }

      add("A11: format characters never reach a saved name; the header is read parameter by parameter") { _ in
        try saveIntoTable(read, [
          ("attachment; filename*=UTF-8''" + encoded("invoice\u{61C}txt.exe"), "invoicetxt.exe"),
          ("attachment; filename*=UTF-8''" + encoded("pay\u{200B}pal.exe"), "paypal.exe"),
          ("attachment; filename*=UTF-8''" + encoded("\u{FEFF}report.pdf"), "report.pdf"),
          ("attachment; filename*=UTF-8''" + encoded("\u{200B}"), nil),
          ("attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"),
          ("attachment; xfilename=\"chosen.exe\"", nil),
          ("attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"),
        ])
      }

      add("H12: a body that breaks leaves no partial") { _ in
        let broken = tmpdir()
        let s = Scripted { _, _, _ in
          var given = 0
          let reader: () throws -> Data? = {
            if 100 <= given {
              throw Failed(description: "cut")
            }
            given += 1
            return Data([1])
          }
          return reply(200, typed(read, ("content-length", String(file.count))), nil, reader)
        }
        let err = refused { _ = try handleOf(via(s), read).h.save(broken + "/p.wav", nil, nil) }
        try check(code(err) == "binary_truncated", seenIn(err))
        try check(entries(broken).isEmpty, entries(broken).joined(separator: ","))
      }

      add("H14: a cancel from another thread interrupts a stalled save, and leaves nothing") { net in
        net.fault = "stall"
        let dir = tmpdir()
        final class Flag {
          let lock = NSLock()
          var on = false
          var armed = false
        }
        let flag = Flag()
        let signal: () -> Bool = {
          flag.lock.lock()
          defer { flag.lock.unlock() }
          return flag.on
        }
        let progress: (VMap) -> Void = { _ in
          flag.lock.lock()
          let first = !flag.armed
          flag.armed = true
          flag.lock.unlock()
          if first {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) {
              flag.lock.lock()
              flag.on = true
              flag.lock.unlock()
            }
          }
        }
        let began = Date()
        let (_, h) = try handleOf(client(net), read)
        let err = refused {
          _ = try h.save(dir + "/s.wav", nil, vm(("signal", .nat(signal)), ("progress", .nat(progress))))
        }
        try check(code(err) == "request_aborted", seenIn(err))
        try check(Date().timeIntervalSince(began) < 10, "the stalled read went on")
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
      }

      add("H22: the last progress report of a save sees its record") { _ in
        final class Seen {
          var last: Value = .noval
        }
        let seen = Seen()
        let dir = tmpdir()
        let s = Scripted { _, _, _ in reply(200, typed(read, ("etag", "\"k1\"")), file) }
        let h = try handleOf(via(s), read).h
        let progress: (VMap) -> Void = { _ in
          seen.last = (try? h.info())?.entries["status"] ?? .noval
        }
        _ = try h.save(dir + "/g.bin", nil, vm(("progress", .nat(progress))))
        try check(BinaryTest.read(dir + "/g.bin") == file, "the saved bytes differ")
        try check(s.calls == 1, "calls \(s.calls)")
        try check(seen.last == .int(200), "the final report came before the record")
        try check(entries(dir) == ["g.bin"], entries(dir).joined(separator: ","))
      }

      add("H27: a name the server gives never replaces a file, whatever overwrite says") { _ in
        let dir = tmpdir()
        FileManager.default.createFile(atPath: dir + "/keep-me.cfg", contents: Data("LOCAL".utf8))
        let s = Scripted { _, _, _ in
          reply(200, typed(read, ("content-disposition", "attachment; filename=\"keep-me.cfg\"")), file)
        }
        let err = refused {
          _ = try handleOf(via(s), read).h.saveInto(dir, vm(("overwrite", .bool(true)), ("name", .string("mine.bin"))), nil)
        }
        try check(code(err) == "binary_exists", seenIn(err))
        let message = err?.message ?? ""
        try check(message.contains("keep-me.cfg") && message.contains("server") && !message.contains(dir), message)
        try check(BinaryTest.read(dir + "/keep-me.cfg") == Data("LOCAL".utf8), "the file was replaced")
        try check(entries(dir) == ["keep-me.cfg"], entries(dir).joined(separator: ","))
        FileManager.default.createFile(atPath: dir + "/mine.bin", contents: Data("OLD".utf8))
        let u = Scripted { _, _, _ in reply(200, typed(read), file) }
        _ = try handleOf(via(u), read).h.saveInto(dir, vm(("overwrite", .bool(true)), ("name", .string("mine.bin"))), nil)
        try check(BinaryTest.read(dir + "/mine.bin") == file, "the caller's own name was not overwritten")
      }
    }

    if let write = write {
      let ok: Reply = { _, _, _ in jsonReply(200, "{}") }

      if has("fs") {
        add("H8: a path source removed after it was made fails naming no path") { _ in
          let dir = tmpdir()
          let src = dir + "/secret-source-name.wav"
          FileManager.default.createFile(atPath: src, contents: file)
          let sdk = via(Scripted(ok))
          let source = try BinarySource.path(sdk, src)
          try FileManager.default.removeItem(atPath: src)
          let err = refused { _ = try handleOf(sdk, write).h.put(source, nil, nil) }
          try check(code(err) == "binary_source_refused", seenIn(err))
          try check(!seenIn(err).contains(dir) && !seenIn(err).contains("secret-source-name"), seenIn(err))
        }

        add("H37: a path source replaced by a FIFO or another file is refused, without blocking") { _ in
          let dir = tmpdir()
          let src = dir + "/src.bin"
          let sdk = via(Scripted(ok))
          FileManager.default.createFile(atPath: src, contents: file)
          let same = try BinarySource.path(sdk, src)
          FileManager.default.createFile(atPath: src + ".new", contents: Data(repeating: 1, count: file.count))
          try check(0 == rename(src + ".new", src), "the file could not be replaced")
          let err = refused { _ = try handleOf(sdk, write).h.put(same, nil, nil) }
          try check(code(err) == "binary_source_refused", seenIn(err))
          let named = try BinarySource.path(sdk, src)
          try FileManager.default.removeItem(atPath: src)
          if fifo(src) {
            let began = Date()
            let blocked = refused { _ = try handleOf(sdk, write).h.put(named, nil, nil) }
            try check(code(blocked) == "binary_source_refused", seenIn(blocked))
            try check(Date().timeIntervalSince(began) < 5, "the open blocked")
          } else {
            print("binary: hardening: no FIFO on this platform, the FIFO half skipped")
          }
        }
      }

      if has("stream") {
        add("a stream source declaring more bytes than it yields, or fewer, is refused") { _ in
          for size: Int64 in [10, 3] {
            let sdk = via(Scripted(ok))
            let source = try BinarySource.stream(sdk, InputStream(data: Data(count: 5)), size: size)
            let err = refused { _ = try handleOf(sdk, write).h.put(source, nil, nil) }
            try check(code(err) == "binary_source_refused", "size \(size): " + seenIn(err))
          }
        }

        add("H15: an upload answered early releases its stream source") { _ in
          let caller = InputStream(data: Data(count: 1048576))
          caller.open()
          let unread: SystemFetch = { _, _ in jsonReply(413, "{}") }
          let quick = supplied(unread)
          let source = try BinarySource.stream(quick, caller)
          let err = refused { _ = try handleOf(quick, write).h.put(source, nil, nil) }
          try check(err?.status == 413, seenIn(err))
          try check(caller.streamStatus == .closed, "the caller's stream was not closed")
        }

        add("H19: a slow transport holds the upload back") { _ in
          let produced = Tally()
          final class Seen {
            var at = -1
          }
          let seen = Seen()
          let slow: SystemFetch = { _, def in
            if let body = gp(def, "body").asNative as? () throws -> Data? {
              _ = try? body()
              _ = try? body()
            }
            seen.at = produced.value
            return jsonReply(413, "{}")
          }
          let sdk = supplied(slow)
          let endless: () throws -> Data? = {
            produced.add()
            return Data(count: 1024)
          }
          _ = refused { _ = try handleOf(sdk, write).h.put(try BinarySource.stream(sdk, endless), nil, nil) }
          try check(0 <= seen.at && seen.at <= 2 + 3, "produced \(seen.at) for 2 read")
        }
      }

      add("H22 B10: info() after a put() from memory has the bytes sent") { _ in
        let sdk = via(Scripted(ok))
        let h = try handleOf(sdk, write).h
        _ = try h.put(Data(count: 300), nil, nil)
        let held = try h.info()
        try check(gp(held, "size").asInt == 300, jsonify(.map(held ?? VMap()), indent: 0))
        if has("stream") {
          _ = try h.put(try BinarySource.stream(sdk, InputStream(data: Data(count: 400)), size: 400), nil, nil)
          let streamed = try h.info()
          try check(gp(streamed, "size").asInt == 400, jsonify(.map(streamed ?? VMap()), indent: 0))
        }
      }
    }

    if let multi = found.multipart.first {
      add("H21: a multipart create answered 302 is refused; a 303 is followed") { _ in
        let field = gp((gpath(multi.point, "body", "fields").asList?.items ?? [])
          .first(where: { gp($0, "binary").asBool == true }) ?? .noval, "name").asString ?? "file"
        for status in [302, 301] {
          let s = Scripted { _, def, _ in
            gp(def, "method").asString == "GET" ? jsonReply(200, "{\"id\":\"p1\"}") :
              reply(status, [("location", "/elsewhere")])
          }
          let sdk = via(s)
          let err = refused { try operate(multi, sdk, carrying(multi, field, BinarySource.bytes(file))) }
          try check(code(err) == "binary_redirect_refused", "\(status): " + seenIn(err))
        }
        let see = Scripted { _, def, _ in
          gp(def, "method").asString == "GET" ? jsonReply(200, "{\"id\":\"p1\"}") : reply(303, [("location", "/done")])
        }
        let sdk = via(see)
        try operate(multi, sdk, carrying(multi, field, BinarySource.bytes(file)))
        let methods = see.defs.map { gp($0, "method").asString ?? "" }
        try check(2 == methods.count && methods[1] == "GET", methods.joined(separator: ","))
      }
    }
    return out
  }

  // --- the transport block ---------------------------------------------------

  // A loopback listener that hands each request's head to its handler, which
  // writes what the case needs; the connection closes when it returns.
  final class Plain {
    let base: String
    private let fd: Int32
    private let lock = NSLock()
    private var stopped = false
    private let respond: (String, Int32) -> Void

    init(_ respond: @escaping (String, Int32) -> Void) {
      self.respond = respond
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
      base = "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"
      Thread.detachNewThread { self.serve() }
    }

    func stop() {
      lock.lock()
      stopped = true
      lock.unlock()
      _ = try? defaultHttpFetch(base + "/plain-stop",
        vm(("method", .string("GET")), ("headers", .map(VMap()))))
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
        Thread.detachNewThread {
          let head = Plain.head(conn)
          if done {
            // Answered, as Apple's loader asks again when a connection
            // closes unanswered.
            _ = BinaryTest.sendAll(conn, Data("HTTP/1.1 204 X\r\nconnection: close\r\n\r\n".utf8))
          } else if let head = head {
            self.respond(head, conn)
          }
          close(conn)
        }
        if done {
          return
        }
      }
    }

    static func head(_ conn: Int32) -> String? {
      var got: [UInt8] = []
      var one = [UInt8](repeating: 0, count: 1)
      while BinaryTest.find(got, Array("\r\n\r\n".utf8), Swift.max(0, got.count - 4)) == nil {
        let n = one.withUnsafeMutableBytes { recv(conn, $0.baseAddress, 1, 0) }
        if n <= 0 {
          return nil
        }
        got.append(one[0])
      }
      return BinaryTest.latin1(Data(got))
    }
  }

  @discardableResult
  static func sendAll(_ conn: Int32, _ data: Data) -> Bool {
    var at = 0
    while at < data.count {
      let wrote = data.subdata(in: at..<data.count).withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
      if wrote <= 0 {
        return false
      }
      at += wrote
    }
    return true
  }

  // Declares the whole file, sends part of it, and closes.
  static func early(_ media: String) -> Plain {
    return Plain { _, conn in
      let head = "HTTP/1.1 200 OK\r\ncontent-type: \(media)\r\ncontent-length: \(BinaryTest.big)\r\n" +
        "etag: \"e1\"\r\naccept-ranges: bytes\r\nrepr-digest: " + BinaryTest.sha("sha-256", BinaryTest.whole) +
        "\r\nconnection: close\r\n\r\n"
      sendAll(conn, Data(head.utf8) + BinaryTest.whole.prefix(BinaryTest.cut))
    }
  }

  // Sends a whole file at once.
  static func flood(_ media: String) -> Plain {
    return Plain { _, conn in
      let head = "HTTP/1.1 200 OK\r\ncontent-type: \(media)\r\ncontent-length: \(BinaryTest.cut)\r\n" +
        "connection: close\r\n\r\n"
      sendAll(conn, Data(head.utf8) + Data(count: BinaryTest.cut))
    }
  }

  // Swift has no exception that can escape a caller: a failure on
  // URLSession's own queue reaches the read waiting on it, or the process
  // ends and the suite with it. A completed case is the proof.
  static func transport() -> [Case] {
    let found = slots()
    let write = found.write.first
    var out: [Case] = []
    func add(_ name: String, _ run: @escaping (Server) throws -> Void) {
      out.append(Case(name: name, run: run))
    }

    if let read = found.read.first {
      if has("stream") {
        add("H23: a body closed early under a slow reader fails the call, not the process") { _ in
          let listener = early(media(read))
          defer { listener.stop() }
          final class Took {
            var count = 0
          }
          let took = Took()
          let sink: (Data) -> Void = { chunk in
            took.count += chunk.count
            Thread.sleep(forTimeInterval: 0.015)
          }
          let err = refused { _ = try handleOf(at(listener.base), read).h.pipe(sink, nil, nil) }
          try check(code(err) == "binary_truncated", seenIn(err))
          try check(took.count < big, "took \(took.count)")
        }
      }

      if has("fs") {
        add("H23: a body closed early fails a save and leaves nothing behind") { _ in
          let listener = early(media(read))
          defer { listener.stop() }
          let dir = tmpdir()
          let err = refused { _ = try handleOf(at(listener.base), read).h.save(dir + "/early.bin", nil, nil) }
          try check(code(err) == "binary_truncated", seenIn(err))
          try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
        }
      }

      add("H28: a suffix range is answered whole, or refused") { _ in
        let shortOf = Scripted { _, _, _ in
          reply(206, typed(read, ("content-range", "bytes 998-999/1000"), ("content-length", "2")), file.prefix(2))
        }
        let last = vm(("range", .map(vm(("last", .int(100))))))
        let err = refused { _ = try handleOf(via(shortOf), read).h.bytes(last, nil) }
        try check(code(err) == "binary_truncated", seenIn(err))
        let all = Scripted { _, _, _ in
          reply(206, typed(read, ("content-range", "bytes 0-69/70"), ("content-length", "70")), file.prefix(70))
        }
        try check(try handleOf(via(all), read).h.bytes(last, nil) == file.prefix(70), "the whole of a shorter file")
      }

      if has("stream") {
        add("H30: the idle limit times the network, not a reader that waits") { _ in
          let listener = flood(media(read))
          defer { listener.stop() }
          let opts = vm(("idle", .int(200)))
          let reader = try handleOf(at(listener.base, opts), read).h.stream(nil, nil)
          var got = 0
          while let chunk = try reader.read() {
            got += chunk.count
            Thread.sleep(forTimeInterval: 0.3)
          }
          try check(got == cut, "read \(got)")
          final class Piped {
            var count = 0
          }
          let piped = Piped()
          let sink: (Data) -> Void = { chunk in
            piped.count += chunk.count
            Thread.sleep(forTimeInterval: 0.3)
          }
          _ = try handleOf(at(listener.base, opts), read).h.pipe(sink, nil, nil)
          try check(piped.count == cut, "piped \(piped.count)")
          let unread = try handleOf(at(listener.base, opts), read).h.stream(nil, nil)
          Thread.sleep(forTimeInterval: 0.5)
          try check(try unread.readAll().count == cut, "an unread stream")
        }

        #if canImport(FoundationNetworking)
        print("binary: transport: URLSession here cannot hold a download back, its H19 case left out")
        #else
        add("H19: the platform transport holds a download back for a slow reader") { _ in
          let total = 64 * 1048576
          let sent = Tally()
          let listener = Plain { _, conn in
            let head = "HTTP/1.1 200 OK\r\ncontent-type: \(media(read))\r\ncontent-length: \(total)\r\n" +
              "connection: close\r\n\r\n"
            guard sendAll(conn, Data(head.utf8)) else {
              return
            }
            let chunk = Data(count: 65536)
            while sent.value < total && sendAll(conn, chunk) {
              sent.add(chunk.count)
            }
          }
          defer { listener.stop() }
          let reader = try handleOf(at(listener.base), read).h.stream(nil, nil)
          _ = try reader.read()
          Thread.sleep(forTimeInterval: 1)
          let moved = sent.value
          reader.cancel()
          try check(moved < total / 2, "the server sent \(moved) bytes to a reader that took one chunk")
        }
        #endif
      }

      add("A11: a redirect's body is released, followed or refused") { _ in
        final class Released {
          let lock = NSLock()
          var names: [String] = []
        }
        let released = Released()
        func body(_ name: String) -> () -> Void {
          return {
            released.lock.lock()
            released.names.append(name)
            released.lock.unlock()
          }
        }
        let hop = Scripted { url, _, _ in
          url.hasSuffix("/g") ? reply(200, typed(read), file) :
            reply(302, [("location", "/g")], Data("x".utf8), nil, body("hop"))
        }
        try check(try handleOf(via(hop), read).h.bytes(nil, nil) == file, "the bytes differ")
        let away = Scripted { _, _, _ in
          reply(302, [("location", "http://elsewhere.test/f")], Data("x".utf8), nil, body("away"))
        }
        let err = refused { _ = try handleOf(via(away), read).h.bytes(nil, nil) }
        try check(code(err) == "binary_redirect_refused", seenIn(err))
        released.lock.lock()
        let names = released.names
        released.lock.unlock()
        try check(names.first == "hop" && names.contains("away"), names.joined(separator: ","))
      }
    }

    if let multi = found.multipart.first {
      add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails") { _ in
        let field = gp((gpath(multi.point, "body", "fields").asList?.items ?? [])
          .first(where: { gp($0, "binary").asBool == true }) ?? .noval, "name").asString ?? "file"
        try redirected(multi, field)
      }
    }

    if let write = write {
      add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails") { _ in
        try redirected(write, rawBodyKey)
      }

      if has("stream") {
        add("H19: the platform transport sends an upload as it is read") { _ in
          let produced = Tally()
          let cap = 32 * 1024
          let listener = Plain { head, conn in
            if head.lowercased().contains("expect: 100-continue") {
              sendAll(conn, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
            }
            var buf = [UInt8](repeating: 0, count: 65536)
            var got = 0
            while got < 65536 {
              let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
              if n <= 0 {
                break
              }
              got += n
            }
            sendAll(conn, Data(("HTTP/1.1 413 X\r\ncontent-type: application/json\r\ncontent-length: 2\r\n" +
              "connection: close\r\n\r\n{}").utf8))
          }
          defer { listener.stop() }
          let sdk = at(listener.base)
          let endless: () throws -> Data? = {
            if cap < produced.add() {
              throw Failed(description: "the upload was read past any buffer")
            }
            return Data(count: 1024)
          }
          let err = refused { _ = try handleOf(sdk, write).h.put(try BinarySource.stream(sdk, endless), nil, nil) }
          try check(err != nil, "the upload of an endless source succeeded")
          try check(!seenIn(err).contains("past any buffer") && produced.value <= cap,
            "produced \(produced.value) KiB: " + seenIn(err))
        }
      }
    }
    return out
  }

  // A request that carries a file follows a 307 or 308 by the upload rule,
  // or fails; the redirect is never its answer.
  static func redirected(_ slot: Slot, _ field: String) throws {
    for status in [307, 308] {
      let near = Scripted { url, _, _ in
        url.hasSuffix("/moved") ? jsonReply(200, "{\"id\":\"p1\"}") : reply(status, [("location", "/moved")])
      }
      let sdk = via(near)
      let source: BinarySourceBase
      if has("fs") {
        let dir = tmpdir()
        FileManager.default.createFile(atPath: dir + "/up.bin", contents: file)
        source = try BinarySource.path(sdk, dir + "/up.bin")
      } else {
        source = BinarySource.bytes(file)
      }
      try operate(slot, sdk, carrying(slot, field, source))
      let urls = near.urls
      let sizes = near.sizes
      try check(2 == urls.count, "\(status): calls \(urls.count)")
      try check(urls[1].hasSuffix("/moved"), urls[1])
      try check(sizes[0] == sizes[1] && file.count <= sizes[1], "\(status): sizes \(sizes)")

      for location in ["https://elsewhere.test/moved", nil] as [String?] {
        let far = Scripted { _, _, _ in reply(status, location.map { [("location", $0)] } ?? []) }
        let other = via(far)
        let err = refused { try operate(slot, other, carrying(slot, field, BinarySource.bytes(file))) }
        try check(code(err) == "binary_redirect_refused", "\(status) \(location ?? "none"): " + seenIn(err))
        try check(far.calls == 1, "\(status) \(location ?? "none"): calls \(far.calls)")
      }
    }
  }

  // Each block prints its counted line; in an SDK with no binary slot
  // neither runs, and neither line is printed.
  static func counted(_ label: String, _ cases: [Case]) -> [String] {
    let net = Server()
    defer { net.stop() }
    for slot in slots().read + slots().write {
      let path = url(slot.point)
      if net.media[path] == nil, let media = gpath(slot.point, "response", "media").asString {
        net.media[path] = media
      }
    }
    var failures: [String] = []
    for kase in cases {
      net.reset()
      do {
        try kase.run(net)
        print("ok " + kase.name)
      } catch {
        failures.append(kase.name + ": " + errMessage(error))
      }
    }
    print("binary: " + label + " ran \(cases.count) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }
    return failures
  }

  func testTheHardeningRulesHold() throws {
    try BinaryTest.skipWithoutSlot()
    let cases = BinaryTest.hardening()
    let failures = BinaryTest.counted("hardening", cases)
    XCTAssertTrue(0 < cases.count, "no binary slot to harden")
    XCTAssertEqual(failures, [])
  }

  func testTheTransportHoldsATransfer() throws {
    try BinaryTest.skipWithoutSlot()
    let cases = BinaryTest.transport()
    let failures = BinaryTest.counted("transport", cases)
    XCTAssertTrue(0 < cases.count, "no binary slot to send over the wire")
    XCTAssertEqual(failures, [])
  }
}
