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
      let length = Int(headers["content-length"] ?? "") ?? 0
      while got.count < at + 4 + length {
        let n = buf.withUnsafeMutableBytes { recv(conn, $0.baseAddress, $0.count, 0) }
        if n <= 0 {
          break
        }
        got.append(contentsOf: buf[0..<n])
      }
      let method = first.first ?? ""
      let target = 1 < first.count ? first[1] : ""
      let url = target.components(separatedBy: "?").first ?? target
      lock.lock()
      arrivals.append(Arrived(method: method, url: url, headers: headers,
        body: Data(got[(at + 4)..<min(got.count, at + 4 + length)])))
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

  static func tmpdir() -> String {
    let dir = NSTemporaryDirectory() + "binary-test-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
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
      let info = h.info()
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
      let span = h.info()?.entries["range"]?.asMap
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
      let digest = h.info()?.entries["digest"] ?? .noval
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

  static func offline(_ slot: Slot, _ digest: String? = nil) -> ProjectNameSDK {
    let media = gpath(slot.point, "response", "media").asString ??
      gpath(slot.point, "body", "media").asString ?? "application/octet-stream"
    let seed = vm(("data", .list(seeded(slot).map { Value.int(Int64($0)) })), ("type", .string(media)))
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
        let info = h.info()
        try check(info?.entries["size"]?.asInt == Int64(store), "size")
        let etag = info?.entries["etag"]?.asString ?? ""
        try check(etag.count == 34 && etag.hasPrefix("\"") && etag.hasSuffix("\""), etag)
        try check(gp(info?.entries["digest"] ?? .noval, "verified").asBool == has("digest"), "verified")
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
        let span = h.info()?.entries["range"]?.asMap
        try check(span?.entries["start"]?.asInt == 10 && span?.entries["end"]?.asInt == 14 &&
          span?.entries["total"]?.asInt == Int64(store), "the info range")
        try check(try h.bytes(vm(("range", .map(vm(("last", .int(4)))))), nil) ==
          seeded(slot).subdata(in: (store - 4)..<store), "last")
      }

      add(slot, "ifMatch reads the version named, and refuses another") {
        let (_, h) = try handleOf(offline(slot), slot)
        _ = try h.bytes(nil, nil)
        let etag = h.info()?.entries["etag"] ?? .noval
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
        let before = h.info()?.entries["etag"] ?? .noval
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
}
