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

  // A call whose failure ends with what the case tells of it.
  static func telling(_ story: @autoclosure () -> String, _ run: () throws -> Void) throws {
    do {
      try run()
    } catch {
      throw Failed(description: errMessage(error) + "; " + story())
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

  // A body in one chunk, and the last chunk.
  static func chunk(_ body: Data) -> Data {
    var out = Data()
    if !body.isEmpty {
      out.append(Data((String(body.count, radix: 16) + "\r\n").utf8))
      out.append(body)
      out.append(Data("\r\n".utf8))
    }
    out.append(Data("0\r\n\r\n".utf8))
    return out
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

  // The wait between a cut answer's bytes and its close: Apple's loader can
  // fail an answer whose close comes with its bytes, and hand none of them on.
  static let beforeClose: TimeInterval = 0.25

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
    private var resume: Resume? = nil
    private var served: [String] = []

    // Upload sessions, both dialects, each by its create's path: what each
    // holds, and what a case counts.
    struct Kept {
      var size: Int
      var bytes: Data
      var dialect: String
      var location: String
    }
    private var uploads: [String: Kept] = [:]
    private var sessionPaths: [String: String] = [:]
    private var elsewhere = ""
    private var patched: [(headers: [String: String], length: Int)] = []
    private var offsetReads = 0

    func sessions(_ paths: [String: String], _ other: String) {
      lock.lock()
      sessionPaths = paths
      elsewhere = other
      lock.unlock()
    }

    func sessionReset(_ given: String? = nil) {
      lock.lock()
      fault = given
      patched = []
      offsetReads = 0
      lock.unlock()
    }

    func plant(_ given: String?) {
      lock.lock()
      fault = given
      lock.unlock()
    }

    func upload(_ id: String) -> Kept? {
      lock.lock()
      defer { lock.unlock() }
      return uploads[id]
    }

    var patches: [(headers: [String: String], length: Int)] {
      lock.lock()
      defer { lock.unlock() }
      return patched
    }

    var reads: Int {
      lock.lock()
      defer { lock.unlock() }
      return offsetReads
    }

    // What the resume block's file does per request: each answer in turn
    // sends `cuts` bytes of its body and closes; `retagAfter` requests in,
    // the file is version 2. `unsized` sends a 200 with no length,
    // `shortRange` ends a 206's range and body that many bytes early,
    // `starShort` answers one 206 of total `*` that many bytes short, and
    // `nodigest` offers no digest of the file.
    struct Resume {
      var cuts: [Int] = []
      var version = 1
      var weak = false
      var norange = false
      var lie = false
      var retagAfter: Int? = nil
      var unsized = false
      var shortRange = 0
      var starShort: Int? = nil
      var nodigest = false
    }

    func plan(_ given: Resume) {
      lock.lock()
      resume = given
      lock.unlock()
    }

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
      resume = nil
      served = []
      lock.unlock()
    }

    func seen() -> [Arrived] {
      lock.lock()
      defer { lock.unlock() }
      return arrivals
    }

    // What each answer of the resume plan sent: its status, and its body's
    // bytes against those the answer declares.
    var answers: [String] {
      lock.lock()
      defer { lock.unlock() }
      return served
    }

    private func tally(_ status: Int, _ sent: Int, _ of: Int, _ whole: Bool) {
      lock.lock()
      served.append("\(status): \(sent) of \(of) bytes" + (whole ? "" : ", the peer gone first"))
      lock.unlock()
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

    @discardableResult
    private func sendAll(_ conn: Int32, _ data: Data) -> Bool {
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

    @discardableResult
    private func answer(_ conn: Int32, _ status: Int, _ headers: [(String, String)], _ body: Data,
      _ sized: Bool = true) -> Bool
    {
      var head = "HTTP/1.1 \(status) X\r\n"
      for (name, value) in headers {
        head += name + ": " + value + "\r\n"
      }
      if sized {
        head += "content-length: \(body.count)\r\n"
      }
      head += "connection: close\r\n\r\n"
      return sendAll(conn, Data(head.utf8) + body)
    }

    // One version of the file, honouring a range unless If-Range names
    // another version; a lie answers the range from the current version.
    private func serveResume(_ conn: Int32, _ headers: [String: String], _ plan: Resume, _ cut: Int?,
      _ media: String)
    {
      let body = BinaryTest.version(plan.version)
      let tag = (plan.weak ? "W/" : "") + "\"r\(plan.version)\""
      var out: [(String, String)] = [("content-type", media), ("etag", tag), ("accept-ranges", "bytes")]
      if !plan.nodigest {
        out.append(("repr-digest", BinaryTest.sha("sha-256", body)))
      }
      var status = 200
      var part = body
      var star = false
      if let asked = headers["range"], asked.hasPrefix("bytes=") {
        let spec = asked.dropFirst("bytes=".count).components(separatedBy: "-")
        let start = 2 == spec.count ? Int(spec[0]) : nil
        let end = 2 == spec.count ? (spec[1].isEmpty ? BinaryTest.size - 1 : Int(spec[1])) : nil
        let ifRange = headers["if-range"]
        let honour = !plan.norange && (ifRange == nil || ifRange == tag)
        if let start = start, var end = end, start <= end, end < BinaryTest.size, honour || plan.lie {
          end -= plan.shortRange
          part = body.subdata(in: start..<(end + 1))
          status = 206
          star = plan.starShort != nil
          out.append(("content-range", "bytes \(start)-\(end)/" + (star ? "*" : String(BinaryTest.size))))
          if let short = plan.starShort {
            part = part.prefix(part.count - short)
          }
        }
      }
      // A body of no declared length goes chunked, so that a cut is not an
      // end, and a cut falls inside its chunk: Apple's loader takes a close
      // between chunks for the end of the body, which no client of it can see.
      if star || (plan.unsized && 200 == status) {
        out.append(("transfer-encoding", "chunked"))
        let sent = cut.map { part.prefix($0) } ?? part
        let framed = cut == nil ? BinaryTest.chunk(part) : Data((String(part.count, radix: 16) + "\r\n").utf8) + sent
        tally(status, sent.count, part.count, answer(conn, status, out, framed, false))
        if cut != nil {
          Thread.sleep(forTimeInterval: BinaryTest.beforeClose)
        }
        return
      }
      guard let cut = cut else {
        tally(status, part.count, part.count, answer(conn, status, out, part))
        return
      }
      out.append(("content-length", String(part.count)))
      tally(status, min(cut, part.count), part.count, answer(conn, status, out, part.prefix(cut), false))
      Thread.sleep(forTimeInterval: BinaryTest.beforeClose)
    }

    // The session's record: 201 with its Location from a POST, its offset
    // from a GET, an append from a PATCH that carries the dialect's headers
    // and the offset held, else 409. A drop keeps the first part of an
    // append's body and closes with no answer.
    private func serveSession(_ conn: Int32, _ method: String, _ url: String, _ headers: [String: String],
      _ rest: [UInt8], _ dialect: String, _ fault: String?)
    {
      let body = BinaryTest.requestBody(conn, headers, rest)
      let own: [(String, String)] = dialect == "tus" ? [("tus-resumable", "1.0.0")] : []
      let json: [(String, String)] = [("content-type", "application/json")]
      lock.lock()
      if method == "POST" {
        let spec = (try? JSON.parse(String(decoding: body, as: UTF8.self))) ?? .noval
        let size = Int(numericOption(gp(spec, "size"), 0))
        let id = "s\(uploads.count)"
        let location = fault == "elsewhere"
          ? elsewhere + url + "/" + id + "?signature=" + BinaryTest.sessionSigned : url + "/" + id
        uploads[id] = Kept(size: size, bytes: Data(), dialect: dialect, location: location)
        lock.unlock()
        answer(conn, 201, json + [("location", location)] + own,
          Data("{\"id\":\"\(id)\",\"size\":\(size),\"offset\":0}".utf8))
        return
      }
      let id = url.components(separatedBy: "/").last ?? ""
      guard var held = uploads[id], fault != "expire", !(fault == "lapse" && method == "PATCH") else {
        lock.unlock()
        answer(conn, 404, json, Data("{\"error\":\"gone\"}".utf8))
        return
      }
      if method == "GET" {
        offsetReads += 1
        lock.unlock()
        var out = json + own
        if held.dialect == "ietf" {
          out.append(("upload-offset", String(held.bytes.count)))
        }
        if fault == "limit" {
          out.append(("upload-limit", "max-append-size=1024"))
        }
        answer(conn, 200, out,
          Data("{\"id\":\"\(id)\",\"size\":\(held.size),\"offset\":\(held.bytes.count)}".utf8))
        return
      }
      if method == "DELETE" {
        uploads[id] = nil
        lock.unlock()
        answer(conn, 204, own, Data())
        return
      }
      if fault == "drop" {
        held.bytes.append(body.prefix(600))
        uploads[id] = held
        lock.unlock()
        return
      }
      patched.append((headers: headers, length: body.count))
      let type = headers["content-type"] ?? ""
      let offset = Int(headers["upload-offset"] ?? "") ?? -1
      if held.dialect == "tus" && (headers["tus-resumable"] != "1.0.0" || type != "application/offset+octet-stream") {
        lock.unlock()
        answer(conn, 412, own, Data())
        return
      }
      if held.dialect == "ietf" &&
        (headers["upload-draft-interop-version"] != "11" || type != "application/partial-upload")
      {
        lock.unlock()
        answer(conn, 400, [], Data())
        return
      }
      if fault == "advance" {
        held.bytes.append(body.prefix(100))
      }
      var said: [(String, String)] = own
      said.append(("upload-offset", String(held.bytes.count)))
      if offset != held.bytes.count {
        uploads[id] = held
        lock.unlock()
        if held.dialect == "ietf" {
          said.append(("upload-complete", "?0"))
        }
        answer(conn, 409, said, Data())
        return
      }
      held.bytes.append(body)
      uploads[id] = held
      lock.unlock()
      let complete = held.bytes.count == held.size
      if held.dialect == "ietf" && complete != (headers["upload-complete"] == "?1") {
        answer(conn, 400, [], Data())
        return
      }
      said = own
      said.append(("upload-offset", String(held.bytes.count)))
      if held.dialect == "ietf" {
        said.append(("upload-complete", complete ? "?1" : "?0"))
      }
      answer(conn, 204, said, Data())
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
      // Node's server and nginx refuse a request that states both.
      if headers["content-length"] != nil && headers["transfer-encoding"] != nil {
        answer(conn, 400, [], Data())
        return
      }
      let method = first.first ?? ""
      let target = 1 < first.count ? first[1] : ""
      let url = target.components(separatedBy: "?").first ?? target

      // An upload session's request takes the case's fault as it arrives.
      lock.lock()
      let dialect = sessionPaths.first(where: { url == $0.key || url.hasPrefix($0.key + "/") })?.value
      let planned = self.fault
      if dialect != nil && method == "PATCH" && (planned == "drop" || planned == "advance") {
        self.fault = nil
      }
      lock.unlock()
      if let dialect = dialect {
        serveSession(conn, method, url, headers, Array(got[(at + 4)...]), dialect, planned)
        return
      }

      let sent = BinaryTest.requestBody(conn, headers, Array(got[(at + 4)...]))
      // Everything a case planned for this request is read as it arrives,
      // under the lock, before a byte of the answer is sent.
      lock.lock()
      arrivals.append(Arrived(method: method, url: url, headers: headers, body: sent))
      let fault = self.fault
      let name = self.fileName
      let media = self.media[url] ?? "application/octet-stream"
      var resumed: (plan: Resume, cut: Int?)? = nil
      if method == "GET", var plan = resume {
        if let after = plan.retagAfter, after < arrivals.count {
          plan.version = 2
        }
        let cut = plan.cuts.isEmpty ? nil : plan.cuts.removeFirst()
        resumed = (plan: plan, cut: cut)
        if headers["range"] != nil {
          plan.starShort = nil
        }
        resume = plan
      }
      lock.unlock()

      if let resumed = resumed {
        serveResume(conn, headers, resumed.plan, resumed.cut, media)
        return
      }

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

  // What a call on a point needs: a value for each path parameter and each
  // field its selector requires. With its action, it is the call's data.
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

  // The slots, as the generator makes them: a raw binary load is a read slot,
  // by its action or ''; a raw binary write by update, patch or create is one
  // by its action, and an unnamed one only beside an unnamed read. Any other
  // raw binary write is an operation's own body, or an upload session's append.
  static func slots() -> (read: [Slot], write: [Slot], multipart: [Slot]) {
    var read: [Slot] = []
    var write: [Slot] = []
    var multipart: [Slot] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for ename in sortedKeys(entities) {
      guard let make = CodecEntities.entities[ename], make(probe).binarySession == nil else { continue }
      let ops = gp(entities.entries[ename] ?? .noval, "op").asMap ?? VMap()
      func points(_ opname: String) -> [VMap] {
        return (gp(ops.entries[opname] ?? .noval, "points").asList?.items ?? []).compactMap { $0.asMap }
      }
      var unnamedRead = false
      for point in points("load") where gpath(point, "response", "kind").asString == "raw" &&
        gpath(point, "response", "binary").asBool == true
      {
        let name = gpath(point, "select", "$action").asString ?? ""
        if name.isEmpty {
          unnamedRead = true
        }
        read.append(Slot(entity: ename, make: make, name: name, op: "load", point: point))
      }
      for opname in ["update", "patch", "create"] {
        for point in points(opname) where gpath(point, "body", "kind").asString == "raw" &&
          gpath(point, "body", "binary").asBool == true
        {
          let name = gpath(point, "select", "$action").asString ?? ""
          if (!name.isEmpty || unnamedRead) && !write.contains(where: { $0.entity == ename && $0.name == name }) {
            write.append(Slot(entity: ename, make: make, name: name, op: opname, point: point))
          }
        }
      }
      for opname in sortedKeys(ops) where ["update", "patch", "create"].contains(opname) {
        for point in points(opname) where gpath(point, "body", "kind").asString == "multipart" &&
          (gpath(point, "body", "fields").asList?.items ?? []).contains(where: { gp($0, "binary").asBool == true })
        {
          let name = gpath(point, "select", "$action").asString ?? ""
          multipart.append(Slot(entity: ename, make: make, name: name, op: opname, point: point))
        }
      }
    }
    return (read: read.filter(reached), write: write.filter(reached), multipart: multipart.filter(reached))
  }

  // A client that sends nothing: it makes the entities whose marker says
  // which are upload sessions.
  static let probe = try! ProjectNameSDK(SdkRunner.atPath(vm(("base", .string("http://127.0.0.1:1")), ("auth", .map(vm(("active", .bool(false))))))))

  static let noSlot = "binary: skipped, this SDK declares no binary slot"
  // Lazily initialised: the first test that skips prints the line.
  static let saidNoSlot: Void = print(BinaryTest.noSlot)

  // An SDK with no binary slot and no upload session has nothing to drive:
  // each block skips, one line says why, and its counted line reads zero.
  static func skipWithoutSlot(_ block: String) throws {
    let found = slots()
    if found.read.isEmpty && found.write.isEmpty && found.multipart.isEmpty && sessionRefs().isEmpty {
      _ = saidNoSlot
      print("binary: " + block + "ran 0 case(s), 0 failed")
      throw XCTSkip(noSlot)
    }
  }

  // A block that needs what this SDK lacks is left out, and says so, with its
  // counted line at zero.
  static func lacking(_ block: String, _ why: String?) throws {
    guard let why = why else {
      return
    }
    print("binary: " + block + "skipped, " + why)
    print("binary: " + block + "ran 0 case(s), 0 failed")
    throw XCTSkip(why)
  }

  static func noRead() -> String? {
    return slots().read.isEmpty ? "this SDK declares no binary slot to read" : nil
  }

  static func noSlotAtAll() -> String? {
    let found = slots()
    let none = found.read.isEmpty && found.write.isEmpty && found.multipart.isEmpty
    return none ? "this SDK declares no binary slot, only upload sessions" : nil
  }

  // The listener finds a file by its route, to which a project may add a prefix.
  static func client(_ net: Server, _ opts: VMap? = nil, _ sdkopts: VMap? = nil) -> ProjectNameSDK {
    let binary = vm(("active", .bool(true)))
    for (key, value) in opts?.entries ?? [:] {
      binary.entries[key] = value
    }
    let options = vm(("base", .string(net.base)), ("auth", .map(vm(("active", .bool(false))))),
      ("path", .map(vm(("prefix", .string("")), ("suffix", .string(""))))),
      ("feature", .map(vm(("binary", .map(binary))))))
    for (key, value) in sdkopts?.entries ?? [:] {
      options.entries[key] = value
    }
    return try! ProjectNameSDK(SdkRunner.atPath(options))
  }

  // The slot's entity addressed at its path parameters, or holding `match` alone, and its handle.
  static func handleOf(_ sdk: ProjectNameSDK, _ slot: Slot, _ match: VMap? = nil) throws
    -> (ent: ProjectNameEntityBase, h: CodecEntities.AnyHandle)
  {
    let ent = slot.make(sdk)
    if match == nil {
      _ = ent.data(Value.map(heldBy(slot)))
    }
    _ = ent.matchv(Value.map(match ?? heldBy(slot)))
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

    add("past limit.buffer is refused in memory") { net in
      let (_, h) = try handleOf(client(net, nil, vm(("limit", .map(vm(("buffer", .int(100))))))), slot)
      try check(code(refused { _ = try h.bytes(nil, nil) }) == "binary_too_large", "limit.buffer")
    }

    add("past limit.buffer with no declared length is refused as it arrives") { net in
      net.fault = "chunked"
      let (_, h) = try handleOf(client(net, nil, vm(("limit", .map(vm(("buffer", .int(100))))))), slot)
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

    add("digest.required refuses a file with no digest") { net in
      net.fault = "nodigest"
      let (_, h) = try handleOf(client(net, vm(("digest", .map(vm(("required", .bool(true))))))), slot)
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

      add("an undeclared length past size.max fails, and leaves no partial file") { net in
        net.fault = "chunked"
        let dir = tmpdir()
        let (_, h) = try handleOf(client(net, vm(("size", .map(vm(("max", .int(100))))))), slot)
        try check(code(refused { _ = try h.save(dir + "/x.bin", nil, nil) }) == "binary_too_large", "size.max")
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
      let args = VMap(needs(slot.point).entries)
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

      add("a file that holds no bytes arrives with a length of zero") { net in
        let file = tmpdir() + "/empty.bin"
        FileManager.default.createFile(atPath: file, contents: Data())
        let sdk = client(net)
        _ = try handleOf(sdk, slot).h.put(try BinarySource.path(sdk, file), nil, nil)
        try check(net.seen().first?.body.count == 0, "bytes went")
        try check(net.seen().first?.headers["content-length"] == "0", "content-length")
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

      add("a stream source past limit.buffer still moves, unbuffered") { net in
        let sdk = client(net, nil, vm(("limit", .map(vm(("buffer", .int(1024)))))))
        let (_, h) = try handleOf(sdk, slot)
        _ = try h.put(try BinarySource.stream(sdk, (0..<64).map { Data(repeating: UInt8($0), count: 512) }), nil, nil)
        try check(net.seen().first?.body.count == 64 * 512, "the length differs")
        try check(net.seen().first?.body.last == 63, "the last byte differs")
      }

      add("a stream that holds no bytes arrives with a length of zero") { net in
        let sdk = client(net)
        _ = try handleOf(sdk, slot).h.put(try BinarySource.stream(sdk, [Data](), size: 0), nil, nil)
        try check(net.seen().first?.body.count == 0, "bytes went")
        try check(net.seen().first?.headers["content-length"] == "0", "content-length")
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
        // The listener records the broken request when its connection closes,
        // which may follow the error: the next case must not see it.
        let deadline = Date().addingTimeInterval(5)
        while net.seen().isEmpty && Date() < deadline {
          Thread.sleep(forTimeInterval: 0.01)
        }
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
    let field = (gpath(slot.point, "body", "fields").asList?.items ?? [])
      .first(where: { gp($0, "binary").asBool == true })
    let fieldName = gp(field ?? .noval, "name").asString ?? "file"
    let content = Data("part".utf8) + Data([0x00, 0xff]) + Data(label.utf8)

    return [Case(name: label + ": a multipart body carries its file part") { net in
      let sdk = client(net)
      let src: BinarySourceBase
      if has("fs") {
        let file = tmpdir() + "/part.bin"
        FileManager.default.createFile(atPath: file, contents: content)
        src = try BinarySource.path(sdk, file, type: "application/octet-stream")
      } else if has("stream") {
        src = try BinarySource.stream(sdk, [content], name: "part.bin")
      } else {
        src = BinarySource.bytes(content, name: "part.bin")
      }
      let ent = slot.make(sdk)
      let args = VMap(needs(slot.point).entries)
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
    try BinaryTest.skipWithoutSlot("")
    try BinaryTest.lacking("", BinaryTest.noSlotAtAll())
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
    return try! ProjectNameSDK.testSDK(
      vm(("entity", .map(vm((slot.entity, .map(vm(("p1", .map(needs(slot.point))))))))),
        ("binary", .map(vm((slot.entity, .map(vm(("p1", .map(vm((slot.name.isEmpty ? "$body" : slot.name,
          .map(seed)))))))))))),
      SdkRunner.atPath(vm(("feature", .map(vm(("binary", .map(vm(("active", .bool(true)))))))))))
  }

  final class Answered<T>: @unchecked Sendable { var made: Swift.Result<T, Error>? }

  // What a call answers on a thread of its own, within 20 seconds. A source's
  // request goes there as a pipe's writer makes it.
  static func apart<T>(_ call: @escaping () throws -> T) throws -> T {
    let box = Answered<T>()
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      box.made = Swift.Result(catching: call)
      done.signal()
    }
    guard done.wait(timeout: .now() + 20) == .success, let made = box.made else {
      throw Failed(description: "the call did not return")
    }
    return try made.get()
  }

  // A reader over chunks that are each made as they are asked for.
  static func made(_ chunks: [() throws -> Data]) -> () throws -> Data? {
    var at = 0
    return {
      if chunks.count <= at { return nil }
      at += 1
      return try chunks[at - 1]()
    }
  }

  static func storePartCase(_ slot: Slot) -> () throws -> Void {
    let field = (gpath(slot.point, "body", "fields").asList?.items ?? [])
      .first(where: { gp($0, "binary").asBool == true })
    let fieldName = gp(field ?? .noval, "name").asString ?? "file"
    return {
      let sdk = try ProjectNameSDK.testSDK(
        vm(("entity", .map(vm((slot.entity, .map(vm(("p1", .map(needs(slot.point)))))))))),
        SdkRunner.atPath(vm(("feature", .map(vm(("binary", .map(vm(("active", .bool(true)))))))))))
      func write(_ chunks: [() throws -> Data]) throws -> ProjectNameEntityBase {
        let args = VMap(needs(slot.point).entries)
        args.entries[fieldName] = .nat(try BinarySource.stream(sdk, made(chunks), name: "part.bin"))
        args.entries["$action"] = gpath(slot.point, "select", "$action")
        let ent = slot.make(sdk)
        switch slot.op {
        case "create": _ = try ent.create(args, nil)
        case "patch": _ = try ent.patch(args, nil)
        default: _ = try ent.update(args, nil)
        }
        return ent
      }
      let ent = try apart {
        try write([{ Data("whole ".utf8) }, {
          _ = try apart { try write([{ Data("other".utf8) }]) }
          return Data("part".utf8)
        }])
      }
      let id = gp(ent.data(nil), "id")
      let store = sdk.features.compactMap { $0 as? TestFeature }.first?.slots()
      let described = gpath(store, slot.entity, id.asString ?? stringify(id), fieldName)
      try check(gp(described, "size").asInt == 10, jsonify(.map(store ?? VMap()), indent: 0))
    }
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
      // An entity whose match serves the slot's read too.
      let both = heldBy(reading)
      for (key, value) in heldBy(slot).entries {
        both.entries[key] = value
      }

      add(slot, "put() stores what bytes() then reads, under its conditions") {
        let sdk = offline(reading)
        let (_, h) = try handleOf(sdk, slot, both)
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
          let (_, h) = try handleOf(sdk, slot, both)
          _ = try h.put(BinarySource.bytes(content), vm(("digest", .string("sha-256"))), nil)
          try check(try h.bytes(nil, nil) == content, "read back")
        }
      }

      if has("stream") {
        add(slot, "put() of a stream source stores it whole") {
          let sdk = offline(reading)
          let (_, h) = try handleOf(sdk, slot, both)
          _ = try h.put(try BinarySource.stream(sdk, [content.subdata(in: 0..<3), content.subdata(in: 3..<content.count)]),
            nil, nil)
          try check(try h.bytes(nil, nil) == content, "read back")
        }

        add(slot, "put() of a source that reads from the same client stores it whole") {
          let sdk = offline(reading)
          let (_, h) = try handleOf(sdk, slot, both)
          let (_, other) = try handleOf(sdk, slot, both)
          let copied = made([{ try apart { try other.bytes(nil, nil) } }, { content }])
          _ = try apart { try h.put(try BinarySource.stream(sdk, copied), nil, nil) }
          try check(try h.bytes(nil, nil) == seeded(reading) + content, "read back")
        }
      }
    }

    for slot in has("stream") ? found.multipart : [] {
      add(slot, "a file part whose source writes with the same client is stored whole", storePartCase(slot))
    }
    return out
  }

  func testTheStoreAnswersEverySlotOffline() throws {
    try BinaryTest.skipWithoutSlot("store ")
    try BinaryTest.lacking("store ", BinaryTest.noRead())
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

  // --- the resume block --------------------------------------------------------

  // One version of the resume block's file: byte i is (i * 7 + v * 31) & 255.
  static func version(_ v: Int) -> Data {
    return Data((0..<size).map { UInt8(truncatingIfNeeded: $0 * 7 + v * 31) })
  }

  static func partials(_ dir: String) -> [String] {
    return entries(dir).filter { $0.hasSuffix(".part") }
  }

  static func exists(_ path: String) -> Bool {
    return FileManager.default.fileExists(atPath: path)
  }

  // What a progress callback was called with, from whichever thread.
  final class Reports {
    private let lock = NSLock()
    private var seen: [VMap] = []

    var report: (VMap) -> Void {
      return { [self] p in
        lock.lock()
        seen.append(p)
        lock.unlock()
      }
    }

    var last: VMap? {
      lock.lock()
      defer { lock.unlock() }
      return seen.last
    }
  }

  static func resumeOpts(_ pairs: (String, Value)...) -> VMap {
    return VMap(pairs)
  }

  // The store's answer for the slot, with the simulated network a case asks for.
  static func resumeOffline(_ read: Slot, _ seed: Data, _ net: VMap) -> ProjectNameSDK {
    let slotted = vm(("data", .nat(seed)), ("type", .string(media(read))))
    let held = vm((read.name.isEmpty ? "$body" : read.name, .map(slotted)))
    let binary = vm((read.entity, .map(vm(("p1", .map(held))))))
    let entity = vm((read.entity, .map(vm(("p1", .map(needs(read.point)))))))
    let test = vm(("entity", .map(entity)), ("binary", .map(binary)), ("net", .map(net)))
    let active = vm(("binary", .map(vm(("active", .bool(true))))))
    return try! ProjectNameSDK.testSDK(test, SdkRunner.atPath(vm(("feature", .map(active)))))
  }

  // A download into a file that survives a broken body, against the listener's
  // versioned file; and the same loop against the store's simulated faults.
  static func resumeCases() -> [Case] {
    guard let read = slots().read.first, has("fs") else {
      return []
    }
    var out: [Case] = []
    func add(_ name: String, _ run: @escaping (Server) throws -> Void) {
      out.append(Case(name: name, run: run))
    }
    let v1 = version(1)
    func ranges(_ net: Server) -> [String] {
      return net.seen().map { $0.headers["range"] ?? "" }
    }

    // What a failure tells of a save: each range asked, each answer served,
    // what the save counted where it reports, and what it kept.
    func told(_ net: Server, _ dir: String, _ reports: Reports? = nil) -> String {
      let counted = reports.map { "counted " + jsonify(.map($0.last ?? VMap()), indent: 0) + ", " } ?? ""
      let asked: String = ranges(net).map { $0.isEmpty ? "the whole" : $0 }.joined(separator: ", ")
      let served: String = net.answers.joined(separator: ", ")
      let kept: String = BinaryTest.read(dir + "/r.bin").map { "kept \($0.count) bytes" } ?? "kept no file"
      return "asked [\(asked)], served [\(served)], \(counted)\(kept)"
    }

    if !has("resume") {
      add("without the resume plugin a cut save fails once, and a token is refused") { net in
        net.plan(Server.Resume(cuts: [1000]))
        let h = try handleOf(client(net), read).h
        let dir = tmpdir()
        _ = refused { _ = try h.save(dir + "/r.bin", resumeOpts(("keepPartial", .bool(true))), nil) }
        try check(net.seen().count == 1, "requests \(net.seen().count)")
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
        let err = refused {
          _ = try h.save(dir + "/r.bin", resumeOpts(("resume", .map(vm(("binary$", .string("resume")))))), nil)
        }
        try check(code(err) == "binary_feature_inactive", seenIn(err))
        try check(err?.message.contains("resume plugin") == true, seenIn(err))
      }
      return out
    }

    add("a cut body is asked again from where it stopped, If-Range on its validator") { net in
      net.plan(Server.Resume(cuts: [1000]))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      let reports = Reports()
      _ = try h.save(dir + "/r.bin", nil, vm(("progress", .nat(reports.report))))
      try check(BinaryTest.read(dir + "/r.bin") == v1, "the file is not version 1")
      try check(ranges(net) == ["", "bytes=1000-69999"], ranges(net).joined(separator: ","))
      try check(net.seen().last?.headers["if-range"] == "\"r1\"", "if-range")
      let last = reports.last
      try check(last?.entries["count"]?.asInt == Int64(size) && last?.entries["attempt"]?.asInt == 2 &&
        last?.entries["restarted"] == .bool(false), jsonify(.map(last ?? VMap()), indent: 0))
      try check(partials(dir).isEmpty, partials(dir).joined(separator: ","))
    }

    add("a cut body of no declared length takes its length from the resume") { net in
      net.plan(Server.Resume(cuts: [1000], unsized: true))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      let reports = Reports()
      try telling(told(net, dir, reports)) {
        _ = try h.save(dir + "/r.bin", nil, vm(("progress", .nat(reports.report))))
      }
      try check(BinaryTest.read(dir + "/r.bin") == v1, "the file is not version 1; " + told(net, dir, reports))
      try check(ranges(net) == ["", "bytes=1000-"], ranges(net).joined(separator: ",") + "; " + told(net, dir, reports))
      try check(reports.last?.entries["total"]?.asInt == Int64(size),
        jsonify(.map(reports.last ?? VMap()), indent: 0) + "; " + told(net, dir, reports))
    }

    add("a resume of no declared length that stops short of the file is refused") { net in
      net.plan(Server.Resume(cuts: [1000], unsized: true, shortRange: 100, nodigest: true))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      let err = refused { _ = try h.save(dir + "/r.bin", nil, nil) }
      try check(code(err) == "binary_truncated", seenIn(err) + "; " + told(net, dir))
      try check(entries(dir).isEmpty, entries(dir).joined(separator: ",") + "; " + told(net, dir))
    }

    add("a resume of unknown total is held to its own range, and asked again") { net in
      net.plan(Server.Resume(cuts: [1000], unsized: true, starShort: 2000, nodigest: true))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      try telling(told(net, dir)) {
        _ = try h.save(dir + "/r.bin", nil, nil)
      }
      try check(BinaryTest.read(dir + "/r.bin") == v1, "the file is not version 1; " + told(net, dir))
      try check(Array(ranges(net).dropFirst()) == ["bytes=1000-", "bytes=\(size - 2000)-\(size - 1)"],
        ranges(net).joined(separator: ",") + "; " + told(net, dir))
    }

    // The reference cuts at 500; Apple's loader holds an answer back until
    // about 512 bytes of it arrive, so the first cut here is past that.
    add("three cuts at different offsets still make one whole file") { net in
      net.plan(Server.Resume(cuts: [600, 20000, 9000]))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      try telling(told(net, dir)) {
        _ = try h.save(dir + "/r.bin", nil, nil)
      }
      try check(BinaryTest.read(dir + "/r.bin") == v1, "the file is not version 1; " + told(net, dir))
      try check(ranges(net) == ["", "bytes=600-69999", "bytes=20600-69999", "bytes=29600-69999"],
        ranges(net).joined(separator: ",") + "; " + told(net, dir))
    }

    add("a server that ignores the range restarts the file from zero, and says so") { net in
      net.plan(Server.Resume(cuts: [4000], norange: true))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      let reports = Reports()
      _ = try h.save(dir + "/r.bin", nil, vm(("progress", .nat(reports.report))))
      try check(BinaryTest.read(dir + "/r.bin") == v1, "the file is not version 1")
      try check(reports.last?.entries["restarted"] == .bool(true), "restarted")
    }

    add("a file that changes between attempts is never joined: it restarts whole") { net in
      net.plan(Server.Resume(cuts: [30000], retagAfter: 1))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      _ = try h.save(dir + "/r.bin", nil, nil)
      try check(BinaryTest.read(dir + "/r.bin") == version(2), "the file is not version 2")
      try check(net.seen().count == 2 && net.seen()[1].headers["if-range"] == "\"r1\"", "if-range")
    }

    add("with restart: false a changed file fails binary_changed, and leaves nothing") { net in
      net.plan(Server.Resume(cuts: [30000], retagAfter: 1))
      let h = try handleOf(client(net, resumeOpts(("restart", .bool(false)))), read).h
      let dir = tmpdir()
      let err = refused { _ = try h.save(dir + "/r.bin", nil, nil) }
      try check(code(err) == "binary_changed", seenIn(err))
      try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
    }

    add("a server that answers a resume with another version is refused") { net in
      net.plan(Server.Resume(cuts: [30000], lie: true, retagAfter: 1))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      let err = refused { _ = try h.save(dir + "/r.bin", nil, nil) }
      try check(code(err) == "binary_truncated", seenIn(err))
      try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
    }

    add("a weak validator means no resume: one request, and the failure is final") { net in
      net.plan(Server.Resume(cuts: [1000], weak: true))
      let h = try handleOf(client(net), read).h
      let dir = tmpdir()
      _ = refused { _ = try h.save(dir + "/r.bin", resumeOpts(("keepPartial", .bool(true))), nil) }
      try check(net.seen().count == 1, "requests \(net.seen().count)")
      try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
      try check(try h.token() == nil, "a token was kept")
    }

    // Cut past 512 bytes, as above.
    add("the attempts option bounds the loop") { net in
      net.plan(Server.Resume(cuts: [600, 600, 600, 600]))
      let h = try handleOf(client(net, resumeOpts(("attempts", .int(3)))), read).h
      let dir = tmpdir()
      _ = refused { _ = try h.save(dir + "/r.bin", nil, nil) }
      try check(net.seen().count == 3, "requests \(net.seen().count)")
      try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
    }

    if has("digest") {
      add("the digest is verified over the whole resumed file") { net in
        net.plan(Server.Resume(cuts: [33333]))
        let h = try handleOf(client(net), read).h
        let dir = tmpdir()
        try telling(told(net, dir)) {
          _ = try h.save(dir + "/r.bin", nil, nil)
        }
        let digest = try h.info()?.entries["digest"]?.asMap
        try check(digest?.entries["algorithm"]?.asString == "sha-256" && digest?.entries["verified"] == .bool(true) &&
          digest?.entries.count == 2, jsonify(.map(digest ?? VMap()), indent: 0) + "; " + told(net, dir))
      }
    }

    add("a kept partial resumes in another client from its token") { net in
      net.plan(Server.Resume(cuts: [5000]))
      let dir = tmpdir()
      let file = dir + "/r.bin"
      let first = try handleOf(client(net, resumeOpts(("attempts", .int(1)))), read).h
      _ = refused { _ = try first.save(file, resumeOpts(("keepPartial", .bool(true))), nil) }
      guard let token = try first.token() else {
        throw Failed(description: "no token")
      }
      try check(token.entries["offset"]?.asInt == 5000 && token.entries["size"]?.asInt == Int64(size) &&
        token.entries["etag"]?.asString == "\"r1\"", jsonify(.map(token), indent: 0))
      try check(!jsonify(.map(token), indent: 0).contains(dir), "the token names a path")
      try check(partials(dir).count == 1, partials(dir).joined(separator: ","))

      let other = try handleOf(client(net), read).h
      let wrong: [(String, Value)] = [("slot", .string("other")), ("offset", .int(4000)),
        ("etag", .string("W/\"r1\"")), ("part", .string("../x.part"))]
      for (key, value) in wrong {
        let bad = VMap(token.entries)
        bad.entries[key] = value
        let err = refused { _ = try other.save(file, resumeOpts(("resume", .map(bad))), nil) }
        try check(code(err) == "binary_resume_invalid", key + ": " + seenIn(err))
      }
      try check(net.seen().count == 1, "requests \(net.seen().count)")
      _ = try other.save(file, resumeOpts(("resume", .map(token))), nil)
      try check(BinaryTest.read(file) == v1, "the file is not version 1")
      try check(net.seen().count == 2 && net.seen()[1].headers["range"] == "bytes=5000-69999" &&
        net.seen()[1].headers["if-range"] == "\"r1\"", ranges(net).joined(separator: ","))
      try check(partials(dir).isEmpty, partials(dir).joined(separator: ","))
    }

    if has("stream") {
      add("stream() is not resumed: a cut stream fails once") { net in
        net.plan(Server.Resume(cuts: [1000]))
        let h = try handleOf(client(net), read).h
        let reader = try h.stream(nil, nil)
        _ = refused { _ = try reader.readAll() }
        try check(net.seen().count == 1, "requests \(net.seen().count)")
      }
    }

    // The same loop against the store and its simulated faults: no socket.
    let seed = version(3)
    add("offline: a cut in the store's answer is resumed to the whole file") { _ in
      let sdk = resumeOffline(read, seed, vm(("body", .map(vm(("cut", .map(vm(("after", .int(12345)),
        ("times", .int(2))))))))))
      let h = try handleOf(sdk, read).h
      let file = tmpdir() + "/r.bin"
      _ = try h.save(file, nil, nil)
      try check(BinaryTest.read(file) == seed, "the file is not the seed")
      if has("digest") {
        try check(try h.info()?.entries["digest"]?.asMap?.entries["verified"] == .bool(true), "unverified")
      }
    }

    if has("digest") {
      add("offline: a corrupt byte fails the digest, and nothing is kept") { _ in
        let sdk = resumeOffline(read, seed, vm(("body", .map(vm(("corrupt", .map(vm(("at", .int(777))))))))))
        let h = try handleOf(sdk, read).h
        let dir = tmpdir()
        let err = refused { _ = try h.save(dir + "/r.bin", resumeOpts(("keepPartial", .bool(true))), nil) }
        try check(code(err) == "binary_digest_mismatch", seenIn(err))
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
      }
    }

    // A latency of 0 reaches an injected sleep too; only the stall is kept.
    add("offline: a stall shorter than the idle limit is waited through") { _ in
      final class Slept {
        let lock = NSLock()
        var all: [Int] = []
      }
      let slept = Slept()
      let sleep: (Int) -> Void = { ms in
        if 0 < ms {
          slept.lock.lock()
          slept.all.append(ms)
          slept.lock.unlock()
        }
      }
      let sdk = resumeOffline(read, seed, vm(("sleep", .nat(sleep)),
        ("body", .map(vm(("stall", .map(vm(("after", .int(100)), ("ms", .int(5))))))))))
      let h = try handleOf(sdk, read).h
      let file = tmpdir() + "/r.bin"
      _ = try h.save(file, nil, nil)
      try check(BinaryTest.read(file) == seed, "the file is not the seed")
      try check(slept.all == [5], "slept \(slept.all)")
    }
    // Every answer the loop leaves behind is let go once: a cut one before
    // the rest is asked for, a refused continuation as it fails, an aborted
    // one where the signal stopped it.
    add("every answer the loop leaves is let go once, a broken one before the rest is asked for") { _ in
      let head = 5000
      var problems: [String] = []
      func expect(_ ok: Bool, _ what: String) {
        if !ok {
          problems.append(what)
        }
      }
      func cut(_ released: Tally) -> Value {
        return reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))), nil,
          broken(full.prefix(head)), { released.add() })
      }
      func restOf(_ first: Int, _ body: (() throws -> Data?)?, _ released: Tally,
        _ over: [(String, String?)] = []) -> Value
      {
        guard let res = rest(read, first, over).asMap else {
          return .noval
        }
        if let body = body {
          res.entries["stream"] = .nat(body)
        }
        res.entries["cancel"] = .nat({ released.add() } as () -> Void)
        return .map(res)
      }

      let a = Tally()
      let b = Tally()
      let c = Tally()
      var seenAtAsk: [Int] = []
      let twice = Scripted { _, _, n in
        if 1 == n {
          return cut(a)
        }
        if 2 == n {
          seenAtAsk.append(a.value)
          return restOf(head, broken(full.subdata(in: head..<(2 * head))), b)
        }
        seenAtAsk.append(b.value)
        return restOf(2 * head, nil, c)
      }
      let file = tmpdir() + "/r.bin"
      _ = try handleOf(via(twice), read).h.save(file, nil, nil)
      try check(BinaryTest.read(file) == full, "the file is not the whole")
      expect(seenAtAsk == [1, 1], "cut: released before each ask \(seenAtAsk)")
      expect(a.value == 1 && b.value == 1 && c.value == 1, "cut: released \(a.value), \(b.value), \(c.value)")

      let d = Tally()
      let e = Tally()
      let refusedRest = Scripted { _, _, n in
        return 1 == n ? cut(d) : restOf(head + 1, nil, e)
      }
      let err = refused { _ = try handleOf(via(refusedRest), read).h.save(tmpdir() + "/r.bin", nil, nil) }
      try check(code(err) == "binary_truncated", seenIn(err))
      expect(d.value == 1 && e.value == 1, "refused: released \(d.value), \(e.value)")

      final class Flag {
        var on = false
      }
      let flag = Flag()
      let f = Tally()
      let aborted = Scripted { _, _, _ in
        var given = false
        let body: () throws -> Data? = {
          if given {
            return full.subdata(in: head..<rsize)
          }
          given = true
          return full.prefix(head)
        }
        return reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))), nil, body,
          { f.add() })
      }
      let signal: () -> Bool = { flag.on }
      let progress: (VMap) -> Void = { _ in flag.on = true }
      let stop = refused {
        _ = try handleOf(via(aborted), read).h.save(tmpdir() + "/r.bin", nil,
          vm(("signal", .nat(signal)), ("progress", .nat(progress))))
      }
      try check(code(stop) == "request_aborted", seenIn(stop))
      expect(f.value == 1, "aborted: released \(f.value)")

      let g = Tally()
      let h2 = Tally()
      var stallSeen: [Int] = []
      let stalled = Scripted { _, _, n in
        if 1 == n {
          var given = false
          let body: () throws -> Data? = {
            if given {
              Thread.sleep(forTimeInterval: 0.8)
              return full.subdata(in: head..<rsize)
            }
            given = true
            return full.prefix(head)
          }
          return reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))), nil, body,
            { g.add() })
        }
        stallSeen.append(g.value)
        return restOf(head, nil, h2)
      }
      let saved = tmpdir() + "/r.bin"
      _ = try handleOf(via(stalled, vm(("idle", .int(200)))), read).h.save(saved, nil, nil)
      try check(BinaryTest.read(saved) == full, "the stalled file is not the whole")
      expect(stallSeen == [1] && g.value == 1 && h2.value == 1,
        "stall: at ask \(stallSeen), released \(g.value), \(h2.value)")
      let s1 = Tally()
      let s2 = Tally()
      var shortSeen: [Int] = []
      let short = Scripted { _, _, n in
        if 1 == n {
          return reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))), full.prefix(head),
            nil, { s1.add() })
        }
        shortSeen.append(s1.value)
        return restOf(head, nil, s2)
      }
      let ended = tmpdir() + "/r.bin"
      _ = try handleOf(via(short), read).h.save(ended, nil, nil)
      try check(BinaryTest.read(ended) == full, "the short file is not the whole")
      expect(shortSeen == [1] && s1.value == 1 && s2.value == 1,
        "short: at ask \(shortSeen), released \(s1.value), \(s2.value)")
      try check(problems.isEmpty, problems.joined(separator: "; "))
    }
    return out
  }

  func testASaveResumesWhereItBroke() throws {
    try BinaryTest.skipWithoutSlot("resume ")
    try BinaryTest.lacking("resume ", BinaryTest.noRead())
    let cases = BinaryTest.resumeCases()
    let failures = BinaryTest.counted("binary: resume ran", cases)
    XCTAssertTrue(0 < cases.count || BinaryTest.slots().read.isEmpty || !BinaryTest.has("fs"),
      "no resume case was built")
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
      var closes = 0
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
        made.closes += 1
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

    var closes: Int {
      state.lock.lock()
      defer { state.lock.unlock() }
      return state.closes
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
    let options = vm(("auth", .map(vm(("active", .bool(false))))))
    for (key, value) in sdkopts?.entries ?? [:] {
      options.entries[key] = value
    }
    options.entries["base"] = .string(base)
    options.entries["feature"] = .map(features)
    return try! ProjectNameSDK(SdkRunner.atPath(options))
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
  // Hands a call a stream that gives nothing and never ends, and a signal set after 30 ms.
  static func endsAtOnce(_ run: (@escaping () throws -> Data?, VMap) throws -> Void) throws {
    let never = DispatchSemaphore(value: 0)
    let began = Date()
    let signal: () -> Bool = { 0.03 < Date().timeIntervalSince(began) }
    let err = refused {
      try run({ _ = never.wait(timeout: .now() + 30); return nil }, vm(("signal", .nat(signal))))
    }
    never.signal()
    try check(code(err) == "request_aborted", seenIn(err))
    try check(Date().timeIntervalSince(began) < 5, "the call waited for its stream")
  }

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

  // A name's bytes as sent and as a file URL's path holds them, which Apple's
  // Foundation decomposes.
  static func lengths(_ name: String) -> String {
    let held = URL(fileURLWithPath: "/" + name, isDirectory: false).lastPathComponent
    return "\(name.utf8.count) bytes as sent, \(held.utf8.count) as a file URL holds it"
  }

  // A name as RFC 5987 writes it: every byte outside the unreserved set escaped.
  static func encoded(_ name: String) -> String {
    var out = ""
    for byte in name.utf8 {
      let kept = (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || (0x30...0x39).contains(byte)
        || byte == 0x2d || byte == 0x2e || byte == 0x5f || byte == 0x7e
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
    let data = VMap(needs(slot.point).entries)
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

    // A session append reads its own share of a bytes source from an offset,
    // never a copy of the rest of it.
    add("a bytes source read from an offset hands back bounded chunks that sum to the rest") { _ in
      let ctx = try ProjectNameSDK(SdkRunner.atPath(vm(("base", .string("http://api.test")), ("auth", .map(vm(("active", .bool(false)))))))).getRootCtx()
      let size = 300_000
      let content = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
      for offset in [0, 1, 65_535, 65_536, 200_001, size - 1, size] {
        let next = try BinarySource.bytes(content).openAt(ctx, Int64(offset))
        var got = Data()
        var largest = 0
        while let chunk = try next() {
          largest = max(largest, chunk.count)
          got.append(chunk)
        }
        try check(largest <= 65536, "offset \(offset): a chunk of \(largest) bytes")
        try check(got == content.subdata(in: offset..<size), "offset \(offset): not the rest of the source")
      }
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
            let reader = try handleOf(via(s, vm(("size", .map(vm(("max", bad)))))), read).h.stream(nil, nil)
            try check(try reader.readAll().count == file.count, "size.max " + jsonify(bad, indent: 0))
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
        try check(plain == nil, "an entity that made no transfer outlived its scope")
        try check(moved == nil, "a transfer kept its entity alive")
      }

      // The transfer has no way to wake its sender, so the answer comes only
      // once the call has given up on it.
      add("H47: an answer that comes once the transfer timer has lapsed is let go") { _ in
        let body = Counted(10, 100)
        let returned = DispatchSemaphore(value: 0)
        let s = Scripted { _, _, _ in
          _ = returned.wait(timeout: .now() + 5)
          return reply(200, typed(read), nil, body.reader, body.cancel)
        }
        // A project may start retry for every client: one body serves one attempt.
        let once = vm(("feature", .map(vm(("retry", .map(vm(("active", .bool(false)))))))))
        let err = refused { _ = try handleOf(via(s, vm(("connect", .int(20))), once), read).h.bytes(nil, nil) }
        returned.signal()
        try check(code(err) == "timeout", seenIn(err))
        for _ in 0..<200 where 0 == body.closes {
          Thread.sleep(forTimeInterval: 0.005)
        }
        try check(1 == body.closes, "the answer was let go \(body.closes) time(s)")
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
          _ = try handleOf(via(required, vm(("identity", .bool(false)), ("digest", .map(vm(("required", .bool(true))))))), read).h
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
        for (said, name) in [("246 a and .wav", longName), ("150 \u{e9} and .wav", wide)] {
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
          let story = "the name of " + said + " (" + lengths(name) + "), cut to " +
            lengths(BinaryFeature.safeName(name) ?? "")
          try telling(story) {
            _ = try handleOf(via(s), read).h.saveInto(dir, nil, nil)
          }
          let saved = entries(dir)
          try check(saved.count == 1, story + ": saved " + saved.joined(separator: ","))
          let got = saved[0]
          try check(got.utf8.count <= 255, story + ": saved as " + got + " (" + lengths(got) + ")")
          try check(got == name || name.hasPrefix(got), story + ": saved as " + got + " (" + lengths(got) + ")")
          try check(BinaryTest.read(dir + "/" + got) == file, story + ": the saved bytes differ")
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

        add("an empty file that has grown when it is sent again is refused") { _ in
          let src = tmpdir() + "/late.bin"
          FileManager.default.createFile(atPath: src, contents: Data())
          var asked = 0
          let sdk = supplied { _, _ in
            asked += 1
            if let late = FileHandle(forWritingAtPath: src) {
              late.write(Data("late".utf8))
              late.closeFile()
            }
            return reply(307, [("location", "/moved")])
          }
          let source = try BinarySource.path(sdk, src)
          let err = refused { _ = try handleOf(sdk, write).h.put(source, nil, nil) }
          try check(code(err) == "binary_source_refused", seenIn(err))
          try check(asked == 1, "requests \(asked)")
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

        add("a stream that declares no bytes and gives some sends nothing") { _ in
          let s = Scripted(ok)
          let sdk = via(s)
          let source = try BinarySource.stream(sdk, [Data(count: 3)], size: 0)
          let err = refused { _ = try handleOf(sdk, write).h.put(source, nil, nil) }
          try check(code(err) == "binary_source_refused", seenIn(err))
          try check(s.calls == 0, "requests \(s.calls)")
        }

        add("a call given up on as its stream stalls ends at once") { _ in
          let sdk = via(Scripted(ok))
          try endsAtOnce { stalled, signal in
            _ = try handleOf(sdk, write).h.put(try BinarySource.stream(sdk, stalled, size: 0), nil, signal)
          }
        }

        add("a stream longer than it declares gives no request the whole of that length") { _ in
          var got = 0
          let sdk = supplied { _, def in
            do {
              while let piece = try (gp(def, "body").asNative as? () throws -> Data?)?() {
                got += piece.count
              }
            } catch {
              return .map(vm(("err", .nat(error))))
            }
            return jsonReply(200, "{}")
          }
          let source = try BinarySource.stream(sdk, [Data(count: 3), Data(count: 2)], size: 3)
          let err = refused { _ = try handleOf(sdk, write).h.put(source, nil, nil) }
          try check(code(err) == "binary_source_refused", seenIn(err))
          try check(got < 3, "\(got) of the 3 bytes went")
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

        add("a read that lands after its call has ended is not reported") { _ in
          let asked = DispatchSemaphore(value: 0)
          let land = DispatchSemaphore(value: 0)
          let landed = DispatchSemaphore(value: 0)
          let early: SystemFetch = { _, def in
            let body = gp(def, "body").asNative as? () throws -> Data?
            Thread.detachNewThread {
              _ = try? body?()
              _ = try? body?()
              landed.signal()
            }
            _ = asked.wait(timeout: .now() + 30)
            return jsonReply(413, "{}")
          }
          let sdk = supplied(early)
          let reads = Tally()
          let held: () throws -> Data? = {
            reads.add()
            if reads.value == 2 {
              asked.signal()
              _ = land.wait(timeout: .now() + 30)
            }
            return Data(count: 1024)
          }
          let reports = Tally()
          let progress: (VMap) -> Void = { _ in reports.add() }
          let err = refused {
            _ = try handleOf(sdk, write).h.put(try BinarySource.stream(sdk, held), nil,
              vm(("progress", .nat(progress))))
          }
          try check(err?.status == 413, seenIn(err))
          let during = reports.value
          // Reports come at most ten a second.
          Thread.sleep(forTimeInterval: 0.15)
          land.signal()
          _ = landed.wait(timeout: .now() + 30)
          try check(during == 1 && reports.value == 1,
            "\(during) report(s) by the end of the call, \(reports.value) in all")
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
        // The answer is the record, so the second put still has what its point needs.
        let record = jsonify(.map(needs(write.point)), indent: 0)
        let sdk = via(Scripted { _, _, _ in jsonReply(200, record) })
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
    out.append(contentsOf: resumeHardening())
    return out
  }

  // The resume loop's and the token's hardening cases, on a scripted fetch.
  static let rsize = 20000
  static let full = Data((0..<rsize).map { UInt8(truncatingIfNeeded: $0 * 11 + 17) })

  // A body that gives its bytes and then fails, as a cut connection does.
  static func broken(_ head: Data) -> () throws -> Data? {
    var given = false
    return {
      if given {
        throw Failed(description: "cut")
      }
      given = true
      return head
    }
  }

  // The whole file declared, cut after `at` bytes.
  static func cutAt(_ read: Slot, _ at: Int, _ extra: [(String, String)] = []) -> Value {
    return reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))) + extra, nil,
      broken(full.prefix(at)))
  }

  // A 206 for the rest of the file from `first`, each header overridable, or
  // left out when given as nil.
  static func rest(_ read: Slot, _ first: Int, _ over: [(String, String?)] = [], _ body: Data? = nil) -> Value {
    var headers: [(String, String)] = typed(read, ("etag", "\"k1\""),
      ("content-range", "bytes \(first)-\(rsize - 1)/\(rsize)"), ("content-length", String(rsize - first)))
    for (name, value) in over {
      headers = headers.filter { $0.0 != name }
      if let value = value {
        headers.append((name, value))
      }
    }
    return reply(206, headers, body ?? full.subdata(in: first..<rsize))
  }

  struct KeptPartial {
    let dir: String
    let file: String
    let err: ProjectNameError?
    let token: VMap
    let part: String

    var bytes: Data? { BinaryTest.read(part) }
  }

  // A save broken at `at` bytes that kept its partial.
  static func keptPartial(_ read: Slot, _ at: Int = 5000) throws -> KeptPartial {
    let dir = tmpdir()
    let file = dir + "/k.bin"
    let h = try handleOf(via(Scripted { _, _, _ in cutAt(read, at) }, vm(("attempts", .int(1)))), read).h
    let err = refused { _ = try h.save(file, vm(("keepPartial", .bool(true))), nil) }
    guard let token = try h.token() else {
      throw Failed(description: "no token was kept: " + seenIn(err))
    }
    return KeptPartial(dir: dir, file: file, err: err, token: token,
      part: dir + "/" + (token.entries["part"]?.asString ?? ""))
  }

  static func resumed(_ token: VMap) -> VMap {
    return vm(("resume", .map(token)))
  }

  // The whole file, with a strong validator, a quarter at a time.
  static func quarters(_ read: Slot) -> Value {
    let size = rsize / 4
    var at = 0
    let reader: () throws -> Data? = {
      if rsize <= at {
        return nil
      }
      at += size
      return full.subdata(in: (at - size)..<at)
    }
    return reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))), nil, reader)
  }

  // A disk that fills: the first write passes, the second writes half of what
  // it is given, and every one after finds no space.
  static func filling() -> (Int32, UnsafeRawPointer?, Int, off_t) -> Int {
    let calls = Tally()
    return { fd, buf, count, at in
      switch calls.add() {
      case 1:
        return pwrite(fd, buf, count, at)
      case 2:
        return pwrite(fd, buf, count / 2, at)
      default:
        errno = ENOSPC
        return -1
      }
    }
  }

  // A truncation that always fails, each call counted.
  static func stuck(_ asked: Tally) -> (Int32, off_t) -> Int32 {
    return { _, _ in
      asked.add()
      errno = EIO
      return -1
    }
  }

  // The fs plugin's file calls replaced while `run` runs, the platform's put
  // back however it ends.
  static func faulted<T>(write: ((Int32, UnsafeRawPointer?, Int, off_t) -> Int)? = nil,
    truncate: ((Int32, off_t) -> Int32)? = nil, sync: ((Int32) -> Int32)? = nil,
    close: ((Int32) -> Int32)? = nil, _ run: () throws -> T) rethrows -> T
  {
    let platform = (write: BinaryPlugin.fileWrite, truncate: BinaryPlugin.fileTruncate,
      sync: BinaryPlugin.fileSync, close: BinaryPlugin.fileClose)
    defer {
      BinaryPlugin.fileWrite = platform.write
      BinaryPlugin.fileTruncate = platform.truncate
      BinaryPlugin.fileSync = platform.sync
      BinaryPlugin.fileClose = platform.close
    }
    BinaryPlugin.fileWrite = write ?? platform.write
    BinaryPlugin.fileTruncate = truncate ?? platform.truncate
    BinaryPlugin.fileSync = sync ?? platform.sync
    BinaryPlugin.fileClose = close ?? platform.close
    return try run()
  }

  static func resumeHardening() -> [Case] {
    guard let read = slots().read.first, has("fs"), has("resume") else {
      return []
    }
    var out: [Case] = []
    func add(_ name: String, _ run: @escaping (Server) throws -> Void) {
      out.append(Case(name: name, run: run))
    }

    add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was") { _ in
      let k = try keptPartial(read)
      try check(code(k.err) == "binary_truncated", seenIn(k.err))
      let before = k.bytes
      let others: [(String, Int, [(String, String?)])] = [
        ("no etag", 5000, [("etag", nil)]),
        ("a weak etag", 5000, [("etag", "W/\"k1\"")]),
        ("another etag", 5000, [("etag", "\"k2\"")]),
        ("another first byte", 4000, []),
        ("another total", 5000, [("content-range", "bytes 5000-19999/30000")]),
        ("no total", 5000, [("content-range", "bytes 5000-19999/*")]),
      ]
      for (name, first, over) in others {
        let s = Scripted { _, _, _ in rest(read, first, over) }
        let err = refused { _ = try handleOf(via(s), read).h.save(k.file, resumed(k.token), nil) }
        try check(code(err) == "binary_resume_invalid", name + ": " + seenIn(err))
        try check(k.bytes == before, name + ": the partial changed")
        try check(!exists(k.file), name + ": the destination was written")
      }
      let whole = Scripted { _, _, _ in
        reply(200, typed(read, ("etag", "\"k2\""), ("content-length", String(rsize))), full)
      }
      let changed = refused {
        _ = try handleOf(via(whole, vm(("restart", .bool(false)))), read).h.save(k.file, resumed(k.token), nil)
      }
      try check(code(changed) == "binary_changed", seenIn(changed))
      try check(k.bytes == before, "the partial changed")
      let elsewhere = VMap(k.token.entries)
      let match = VMap((k.token.entries["match"]?.asMap ?? VMap()).entries)
      match.entries["other"] = .string("p2")
      elsewhere.entries["match"] = .map(match)
      let none = Scripted { _, _, _ in rest(read, 5000) }
      let other = refused { _ = try handleOf(via(none), read).h.save(k.file, resumed(elsewhere), nil) }
      try check(code(other) == "binary_resume_invalid", seenIn(other))
      try check(none.calls == 0, "calls \(none.calls)")
      let partDigest = Scripted { _, _, _ in
        rest(read, 5000, [("content-digest", sha("sha-256", full.subdata(in: 5000..<rsize)))])
      }
      let h = try handleOf(via(partDigest), read).h
      _ = try h.save(k.file, resumed(k.token), nil)
      try check(BinaryTest.read(k.file) == full, "the file is not whole")
      try check(try h.info()?.entries["digest"]?.asMap?.entries["verified"] != .bool(true),
        "a digest of the part verified the file")
      try check(partials(k.dir).isEmpty, partials(k.dir).joined(separator: ","))
    }

    add("H24: a continuation that sends more than it declared, or starts elsewhere, is final") { _ in
      let k = try keptPartial(read)
      let more = Scripted { _, _, _ in rest(read, 5000, [], full.subdata(in: 5000..<rsize) + Data(count: 100)) }
      let err = refused { _ = try handleOf(via(more), read).h.save(k.file, resumed(k.token), nil) }
      try check(code(err) == "binary_truncated", seenIn(err))
      try check(more.calls == 1, "calls \(more.calls)")
      try check(!exists(k.file), "the destination was written")
      let dir = tmpdir()
      let s = Scripted { _, _, n in 1 == n ? cutAt(read, 5000) : rest(read, 6000) }
      let elsewhere = refused { _ = try handleOf(via(s), read).h.save(dir + "/g.bin", nil, nil) }
      try check(code(elsewhere) == "binary_truncated", seenIn(elsewhere))
      try check(s.calls == 2, "calls \(s.calls)")
      try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
    }

    add("H40: a continuation is checked as the first answer is: its media type and its coding") { _ in
      for (name, over) in [("another media type", ("content-type", "text/html")),
        ("a coded answer", ("content-encoding", "gzip"))] as [(String, (String, String))]
      {
        let dir = tmpdir()
        let file = dir + "/g.bin"
        let s = Scripted { _, _, n in 1 == n ? cutAt(read, 5000) : rest(read, 5000, [(over.0, over.1)]) }
        let err = refused {
          _ = try handleOf(via(s), read).h.save(file, vm(("keepPartial", .bool(true))), nil)
        }
        try check(code(err) == "binary_type_unexpected", name + ": " + seenIn(err))
        try check(s.calls == 2, name + ": calls \(s.calls)")
        try check(!exists(file), name + ": the destination was written")
        let kept = err?.resume?.entries["part"]?.asString ?? ""
        try check(BinaryTest.read(dir + "/" + kept) == full.prefix(5000), name + ": the continuation was written")

        let bare = tmpdir()
        let t = Scripted { _, _, n in 1 == n ? cutAt(read, 5000) : rest(read, 5000, [(over.0, over.1)]) }
        let plain = refused { _ = try handleOf(via(t), read).h.save(bare + "/g.bin", nil, nil) }
        try check(code(plain) == "binary_type_unexpected", name + ": " + seenIn(plain))
        try check(entries(bare).isEmpty, name + ": " + entries(bare).joined(separator: ","))

        let k = try keptPartial(read)
        let before = k.bytes
        let u = Scripted { _, _, _ in rest(read, 5000, [(over.0, over.1)]) }
        let token = refused { _ = try handleOf(via(u), read).h.save(k.file, resumed(k.token), nil) }
        try check(code(token) == "binary_type_unexpected", name + ": " + seenIn(token))
        try check(k.bytes == before, name + ": the partial changed")
        try check(!exists(k.file), name + ": the destination was written")
      }
    }

    if has("digest") {
      add("H41: a digest on a resumed download is verified, or it does not count") { _ in
        let part: (String) -> String = { alg in sha(alg, full.subdata(in: 5000..<rsize)) }
        let wrong = sha("sha-256", Data("another file".utf8))
        func resumedWith(_ over: [(String, String?)], _ opts: VMap? = nil) throws
          -> (k: KeptPartial, h: CodecEntities.AnyHandle, err: ProjectNameError?, before: Data?)
        {
          let k = try keptPartial(read)
          let before = k.bytes
          let h = try handleOf(via(Scripted { _, _, _ in rest(read, 5000, over) }, opts), read).h
          let err = refused { _ = try h.save(k.file, resumed(k.token), nil) }
          return (k: k, h: h, err: err, before: before)
        }
        let required = vm(("digest", .map(vm(("required", .bool(true))))))

        var r = try resumedWith([("content-digest", wrong)])
        try check(code(r.err) == "binary_digest_mismatch", "a wrong digest of the part passed: " + seenIn(r.err))
        try check(!exists(r.k.file), "the destination was written")

        r = try resumedWith([("content-digest", part("sha-256"))], required)
        try check(code(r.err) == "binary_digest_required", "a digest of the part stood for the file: " + seenIn(r.err))
        try check(!exists(r.k.file), "the destination was written")
        try check(r.k.bytes == r.before, "the partial changed")

        r = try resumedWith([("content-digest", part("sha-256"))])
        try check(r.err == nil, seenIn(r.err))
        try check(try r.h.info()?.entries["digest"]?.asMap?.entries["verified"] != .bool(true),
          "a digest of the part verified the file")

        for alg in ["sha-256", "sha-512"] {
          r = try resumedWith([("repr-digest", sha(alg, full))], required)
          try check(r.err == nil, alg + ": " + seenIn(r.err))
          try check(BinaryTest.read(r.k.file) == full, alg + ": the file is not whole")
          let digest = try r.h.info()?.entries["digest"]?.asMap
          try check(digest?.entries["algorithm"]?.asString == alg && digest?.entries["verified"] == .bool(true) &&
            digest?.entries.count == 2, alg + ": " + jsonify(.map(digest ?? VMap()), indent: 0))
        }

        r = try resumedWith([("repr-digest", wrong)])
        try check(code(r.err) == "binary_digest_mismatch", seenIn(r.err))
        try check(!exists(r.k.file), "the destination was written")

        let dir = tmpdir()
        let s = Scripted { _, _, n in 1 == n ? cutAt(read, 5000) : rest(read, 5000, [("content-digest", wrong)]) }
        let err = refused { _ = try handleOf(via(s), read).h.save(dir + "/g.bin", nil, nil) }
        try check(code(err) == "binary_digest_mismatch", "a continuation's wrong digest passed: " + seenIn(err))
        try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
        let t = Scripted { _, _, n in
          1 == n ? cutAt(read, 5000, [("repr-digest", sha("sha-256", full))]) :
            rest(read, 5000, [("content-digest", part("sha-256"))])
        }
        let h = try handleOf(via(t), read).h
        _ = try h.save(dir + "/g.bin", nil, nil)
        try check(BinaryTest.read(dir + "/g.bin") == full, "the file is not whole")
        try check(try h.info()?.entries["digest"]?.asMap?.entries["verified"] == .bool(true), "unverified")
      }
    }

    add("H25: a kept partial that is a link, has another name, or other content is refused") { _ in
      let k = try keptPartial(read)
      try check(k.token.entries["sha256"]?.asString != nil, "the token binds no content")
      guard let before = k.bytes else {
        throw Failed(description: "no partial")
      }
      let fm = FileManager.default
      let victim = tmpdir() + "/victim.bin"
      func resume(_ file: String, _ token: VMap) throws -> String {
        let s = Scripted { _, _, _ in rest(read, 5000) }
        let err = refused { _ = try handleOf(via(s), read).h.save(file, resumed(token), nil) }
        try check(s.calls == 0, "calls \(s.calls)")
        return code(err)
      }

      try before.write(to: URL(fileURLWithPath: victim))
      try fm.moveItem(atPath: k.part, toPath: k.part + ".away")
      if (try? fm.createSymbolicLink(atPath: k.part, withDestinationPath: victim)) != nil {
        try check(try resume(k.file, k.token) == "binary_resume_invalid", "a link")
        try check(BinaryTest.read(victim) == before, "the victim changed")
        try fm.removeItem(atPath: k.part)
      } else {
        print("binary: hardening: no symbolic link here, the link half of H25 skipped")
      }
      try fm.moveItem(atPath: k.part + ".away", toPath: k.part)

      if (try? fm.linkItem(atPath: k.part, toPath: victim + ".hard")) != nil {
        try check(try resume(k.file, k.token) == "binary_resume_invalid", "a second link")
        try fm.removeItem(atPath: victim + ".hard")
      } else {
        print("binary: hardening: no hard link here, the second-link half of H25 skipped")
      }

      var other = [UInt8](before)
      other[100] ^= 0xff
      try Data(other).write(to: URL(fileURLWithPath: k.part))
      try check(try resume(k.file, k.token) == "binary_resume_invalid", "other content")
      try check(k.bytes == Data(other), "the partial changed")
      try before.write(to: URL(fileURLWithPath: k.part))

      try check(try resume(k.dir + "/z.bin", k.token) == "binary_resume_invalid", "another destination")
      try check(try resume(k.dir + "/k", k.token) == "binary_resume_invalid", "a destination it prefixes")
      let unbound = VMap(k.token.entries)
      _ = unbound.entries.removeValue(forKey: "sha256")
      try check(try resume(k.file, unbound) == "binary_resume_invalid", "no hash")
      try check(k.bytes == before, "the partial changed")
      try check(!exists(k.file), "the destination was written")
    }

    add("H25: a partial swapped for a link while it is written is never moved into place") { _ in
      let k = try keptPartial(read)
      let victim = tmpdir() + "/victim.bin"
      try Data("VICTIM".utf8).write(to: URL(fileURLWithPath: victim))
      final class Swap {
        var done = false
        var linked = false
      }
      let swap = Swap()
      let part = k.part
      let progress: (VMap) -> Void = { _ in
        if swap.done {
          return
        }
        swap.done = true
        let fm = FileManager.default
        if (try? fm.moveItem(atPath: part, toPath: part + ".away")) != nil,
          (try? fm.createSymbolicLink(atPath: part, withDestinationPath: victim)) != nil
        {
          swap.linked = true
        }
      }
      let s = Scripted { _, _, _ in rest(read, 5000) }
      let err = refused {
        _ = try handleOf(via(s), read).h.save(k.file, resumed(k.token), vm(("progress", .nat(progress))))
      }
      try check(swap.done, "no progress was reported")
      if !swap.linked {
        print("binary: hardening: no symbolic link here, the swap half of H25 skipped")
        return
      }
      try check(code(err) == "binary_resume_invalid", seenIn(err))
      try check(BinaryTest.read(victim) == Data("VICTIM".utf8), "the victim changed")
      try check(!exists(k.file), "the destination was written")
    }

    add("H26: a failed save's token is on its error, and a later save of the slot keeps it") { _ in
      let dir = tmpdir()
      let s = Scripted { _, def, n in
        if 1 == n {
          return cutAt(read, 7000)
        }
        let ranged = (gp(def, "headers").asMap?.entries.keys ?? []).contains { $0.lowercased() == "range" }
        return ranged ? rest(read, 7000) :
          reply(200, typed(read, ("etag", "\"k1\""), ("content-length", String(rsize))), full)
      }
      let h = try handleOf(via(s, vm(("attempts", .int(1)))), read).h
      let err = refused { _ = try h.save(dir + "/a.bin", vm(("keepPartial", .bool(true))), nil) }
      guard let token = err?.resume else {
        throw Failed(description: "no token on the error: " + seenIn(err))
      }
      try check(token.entries["offset"]?.asInt == 7000, jsonify(.map(token), indent: 0))
      try check(!seenIn(err).contains(dir), "the error names a path")
      // The error masks a credential that the token's match holds.
      let raw = try h.token() ?? VMap()
      let shown = VMap(token.entries)
      shown.entries["match"] = gp(raw, "match")
      try check(stringify(.map(raw)) == stringify(.map(shown)), "the slot's token")
      _ = try h.save(dir + "/b.bin", nil, nil)
      try check(stringify(.map(try h.token() ?? VMap())) == stringify(.map(raw)), "a later save dropped it")
      _ = try h.save(dir + "/a.bin", resumed(token), nil)
      try check(BinaryTest.read(dir + "/a.bin") == full, "the file is not whole")
      try check(try h.token() == nil, "the token outlived its partial")
      try check(entries(dir) == ["a.bin", "b.bin"], entries(dir).joined(separator: ","))
    }

    add("H44: a write that fails partway through a chunk keeps the partial its token resumes") { _ in
      let dir = tmpdir()
      let file = dir + "/w.bin"
      let s = Scripted { _, _, _ in quarters(read) }
      let h = try handleOf(via(s), read).h
      let err = faulted(write: filling()) {
        refused { _ = try h.save(file, vm(("keepPartial", .bool(true))), nil) }
      }
      try check(code(err) == "binary_path_refused", seenIn(err))
      try check(s.calls == 1, "calls \(s.calls)")
      guard let token = err?.resume, let offset = token.entries["offset"]?.asInt, 0 < offset else {
        throw Failed(description: "the error carries no token")
      }
      guard let held = BinaryTest.read(dir + "/" + (token.entries["part"]?.asString ?? "")) else {
        throw Failed(description: "the token's partial is gone")
      }
      try check(Int64(held.count) == offset, "the partial holds \(held.count) bytes, its token \(offset)")
      let t = Scripted { _, _, _ in rest(read, Int(offset)) }
      _ = try handleOf(via(t), read).h.save(file, resumed(token), nil)
      try check(BinaryTest.read(file) == full, "the file is not the source")
      try check(partials(dir).isEmpty, partials(dir).joined(separator: ","))
    }

    add("H44: a partial that cannot be rolled back is not kept") { _ in
      let dir = tmpdir()
      let file = dir + "/w.bin"
      let h = try handleOf(via(Scripted { _, _, _ in quarters(read) }), read).h
      let asked = Tally()
      let err = faulted(write: filling(), truncate: stuck(asked)) {
        refused { _ = try h.save(file, vm(("keepPartial", .bool(true))), nil) }
      }
      try check(code(err) == "binary_path_refused", seenIn(err))
      let from = err?.resume?.entries["offset"]?.asInt
      try check(err?.resume == nil, "the error carries a token from \(from.map { String($0) } ?? "nowhere")")
      try check(try h.token() == nil, "the client holds a token for the slot")
      try check(partials(dir).isEmpty, "a partial is left beside the destination")
      try check(!exists(file), "the destination was written")
      try check(0 < asked.value, "the partial was never cut back")
    }

    add("H44: a restart whose truncation fails lets its answer go") { _ in
      let dir = tmpdir()
      let released = Tally()
      let s = Scripted { _, _, n in
        if 1 == n {
          return cutAt(read, 5000)
        }
        return reply(200, typed(read, ("etag", "\"k2\""), ("content-length", String(rsize))), full, nil,
          { released.add() })
      }
      let h = try handleOf(via(s), read).h
      let err = faulted(truncate: stuck(Tally())) {
        refused { _ = try h.save(dir + "/g.bin", vm(("keepPartial", .bool(true))), nil) }
      }
      try check(code(err) == "binary_path_refused", seenIn(err))
      try check(s.calls == 2, "calls \(s.calls)")
      try check(released.value == 1, "the restart's answer was let go \(released.value) time(s)")
      try check(partials(dir).isEmpty, "a partial is left beside the destination")
      try check(try h.token() == nil, "the client holds a token for the slot")
    }

    add("H45: a save whose final sync or close fails places nothing") { _ in
      let failing: (Int32) -> Int32 = { _ in
        errno = EIO
        return -1
      }
      // A close that fails has still let its descriptor go.
      let closing: (Int32) -> Int32 = { fd in
        _ = close(fd)
        errno = EIO
        return -1
      }
      for call in ["sync", "close"] {
        let dir = tmpdir()
        let file = dir + "/c.bin"
        let h = try handleOf(via(Scripted { _, _, _ in quarters(read) }), read).h
        let err = faulted(sync: "sync" == call ? failing : nil, close: "close" == call ? closing : nil) {
          refused { _ = try h.save(file, nil, nil) }
        }
        try check(code(err) == "binary_path_refused", call + ": " + seenIn(err))
        try check(!exists(file), call + ": the destination was written")
        try check(partials(dir).isEmpty, call + ": a partial is left beside the destination")
      }
      let k = try keptPartial(read)
      let h = try handleOf(via(Scripted { _, _, _ in rest(read, 5000) }), read).h
      let err = faulted(close: closing) {
        refused { _ = try h.save(k.file, resumed(k.token), nil) }
      }
      try check(code(err) == "binary_path_refused", "resumed: " + seenIn(err))
      try check(!exists(k.file), "resumed: the destination was written")
      try check(partials(k.dir).isEmpty, "resumed: a partial is left beside the destination")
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

  // The ranges each request asked from, "" for none.
  final class Asked {
    private let lock = NSLock()
    private var seen: [String] = []

    func add(_ range: String) {
      lock.lock()
      seen.append(range)
      lock.unlock()
    }

    var all: [String] {
      lock.lock()
      defer { lock.unlock() }
      return seen
    }
  }

  // Declares the whole file, sends part of it, and closes; a range is
  // answered whole from where it starts.
  static func early(_ media: String, _ asked: Asked? = nil) -> Plain {
    return Plain { head, conn in
      var start: Int? = nil
      for line in head.components(separatedBy: "\r\n") {
        let lower = line.lowercased()
        if lower.hasPrefix("range:") {
          let spec = lower.dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
          if spec.hasPrefix("bytes=") {
            start = Int(spec.dropFirst("bytes=".count).components(separatedBy: "-").first ?? "")
          }
        }
      }
      asked?.add(start.map { String($0) } ?? "")
      let from = Swift.min(start ?? 0, BinaryTest.big)
      var lines = (start == nil ? "HTTP/1.1 200 OK" : "HTTP/1.1 206 Partial Content") +
        "\r\ncontent-type: \(media)\r\ncontent-length: \(BinaryTest.big - from)\r\n" +
        "etag: \"e1\"\r\naccept-ranges: bytes\r\nrepr-digest: " + BinaryTest.sha("sha-256", BinaryTest.whole) +
        "\r\nconnection: close\r\n"
      if start != nil {
        lines += "content-range: bytes \(from)-\(BinaryTest.big - 1)/\(BinaryTest.big)\r\n"
      }
      lines += "\r\n"
      sendAll(conn, Data(lines.utf8) + (start == nil ? BinaryTest.whole.prefix(BinaryTest.cut) :
        BinaryTest.whole.subdata(in: from..<BinaryTest.big)))
      if start == nil {
        Thread.sleep(forTimeInterval: beforeClose)
      }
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

  // A download paced so that a hold applied late is told from none, to a
  // reader that takes one chunk and stops: the server's count then and every
  // quarter second after, until a second in which it grows by less than
  // `still`, the whole is sent, or time runs out. Held is such a second,
  // below half of the whole.
  static func heldBack(_ read: Slot) throws -> (held: Bool, told: String) {
    let total = 64 * 1048576
    let still = 1048576
    let step = 0.25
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
        Thread.sleep(forTimeInterval: 0.002)
      }
    }
    defer { listener.stop() }
    let reader = try handleOf(at(listener.base), read).h.stream(nil, nil)
    let took = try reader.read()?.count ?? 0
    let stopped = Date()
    var counts = [sent.value]
    var quiet = false
    while !quiet && counts[counts.count - 1] < total && counts.count <= 20 {
      Thread.sleep(until: stopped.addingTimeInterval(step * Double(counts.count)))
      counts.append(sent.value)
      quiet = 5 <= counts.count && counts[counts.count - 1] - counts[counts.count - 5] < still
    }
    reader.cancel()
    let samples = counts.enumerated().map { String(format: "%.2f", step * Double($0.offset)) + "s: \($0.element)" }
    return (quiet && counts[counts.count - 1] < total / 2, "the server sent [" + samples.joined(separator: ", ") +
      "] of \(total) bytes to a reader that took one chunk of \(took)")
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
          let once = at(listener.base, vm(("attempts", .int(1))))
          let err = refused { _ = try handleOf(once, read).h.save(dir + "/early.bin", nil, nil) }
          try check(code(err) == "binary_truncated", seenIn(err))
          try check(entries(dir).isEmpty, entries(dir).joined(separator: ","))
        }
      }

      if has("fs") && has("resume") {
        add("H23: a body closed early is asked again from where it stopped, and completes") { _ in
          let asked = Asked()
          let listener = early(media(read), asked)
          defer { listener.stop() }
          let file = tmpdir() + "/resumed.bin"
          _ = try handleOf(at(listener.base), read).h.save(file, nil, nil)
          let ranges = asked.all
          try check(2 == ranges.count && ranges[0] == "", ranges.joined(separator: ","))
          try check(0 < (Int(ranges[1]) ?? 0) && (Int(ranges[1]) ?? 0) <= cut, ranges.joined(separator: ","))
          try check(sha("sha-256", BinaryTest.read(file) ?? Data()) == sha("sha-256", whole), "the file is not whole")
        }
      }

      if featured("netsim") {
        add("H38: a simulated body fault touches a transfer and nothing else") { _ in
          let s = Scripted { url, _, _ in
            if url.hasSuffix("/h38") {
              let text = "{\"id\":\"p1\"}"
              guard let json = jsonReply(200, text).asMap else {
                return .noval
              }
              var pending: Data? = Data(text.utf8)
              let reader: () throws -> Data? = {
                let chunk = pending
                pending = nil
                return chunk
              }
              json.entries["stream"] = .nat(reader)
              return .map(json)
            }
            return reply(200, typed(read), file)
          }
          let faults = vm(("cut", .map(vm(("after", .int(10))))), ("corrupt", .map(vm(("at", .int(2))))))
          let sdk = via(s, nil, vm(("feature", .map(vm(("netsim", .map(vm(("active", .bool(true)),
            ("body", .map(faults))))))))))
          let res = sdk.direct(vm(("path", .string("h38"))))
          try check(gp(res, "ok") == .bool(true), stringify(.map(res)))
          let h = try handleOf(sdk, read).h
          let err = refused { _ = try h.bytes(nil, nil) }
          try check(code(err) == "binary_truncated", seenIn(err))
          try check(try h.bytes(nil, nil) == file, "the next read is not whole")
        }
      }

      add("faults: a cut, a corrupt byte and a stall fall on their bytes, and spend their times") { _ in
        let ctx = try ProjectNameSDK(SdkRunner.atPath(vm(("base", .string("http://api.test")), ("auth", .map(vm(("active", .bool(false)))))))).getRootCtx()
        let carried = vm(("transfer", .map(VMap())))
        let two: () -> Value = {
          var chunks = [Data("abcde".utf8), Data("fghij".utf8)]
          let reader: () throws -> Data? = {
            chunks.isEmpty ? nil : chunks.removeFirst()
          }
          return reply(200, [("content-type", "application/octet-stream")], nil, reader)
        }
        func drained(_ answer: Value) -> (Data, String?) {
          var got = Data()
          guard let reader = gp(answer, "stream").asNative as? () throws -> Data? else {
            return (got, "no body")
          }
          do {
            while let chunk = try reader() {
              got.append(chunk)
            }
          } catch {
            return (got, code(error as? ProjectNameError))
          }
          return (got, nil)
        }
        let whole = Data("abcdefghij".utf8)

        let cutting = bodyFaults(vm(("cut", .map(vm(("after", .int(4)), ("times", .int(1)))))), { _ in })
        let first = drained(cutting(ctx, two(), carried))
        try check(first.0 == Data("abcd".utf8) && first.1 == "netsim_cut", "cut: \(first)")
        try check(drained(cutting(ctx, two(), carried)).0 == whole, "cut: the next answer")

        let flipping = bodyFaults(vm(("corrupt", .map(vm(("at", .int(6)), ("times", .int(2)))))), { _ in })
        var flipped = [UInt8](whole)
        flipped[6] ^= 0xff
        for _ in 0..<2 {
          try check(drained(flipping(ctx, two(), carried)).0 == Data(flipped), "corrupt")
        }
        try check(drained(flipping(ctx, two(), carried)).0 == whole, "corrupt: the third answer")

        let slept = Asked()
        let stalling = bodyFaults(vm(("stall", .map(vm(("after", .int(3)), ("ms", .int(250)))))),
          { ms in slept.add(String(ms)) })
        try check(drained(stalling(ctx, two(), carried)).0 == whole, "stall")
        try check(slept.all == ["250"], "slept " + slept.all.joined(separator: ","))

        let untouched = bodyFaults(vm(("cut", .map(vm(("after", .int(1)), ("times", .int(-1)))))), { _ in })
        let missing = reply(404, [("content-type", "text/plain")], Data("missing".utf8))
        try check(untouched(ctx, missing, carried) == missing, "a 404 was touched")
        let empty = reply(200, [("content-type", "application/octet-stream")])
        try check(untouched(ctx, empty, carried) == empty, "a 200 without a body was touched")
        let plain = two()
        try check(untouched(ctx, plain, vm(("method", .string("GET")))) == plain, "an answer of no transfer was touched")
        try check(drained(untouched(ctx, two(), carried)).1 == "netsim_cut", "times -1 is not 1")
        try check(drained(untouched(ctx, two(), carried)).1 == nil, "times -1 is more than 1")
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
        add("the H19 measure fails URLSession here, which holds nothing back") { _ in
          let measured = try heldBack(read)
          try check(!measured.held, "a transport that holds nothing back was held: " + measured.told)
        }
        #else
        add("H19: the platform transport holds a download back for a slow reader") { _ in
          let measured = try heldBack(read)
          try check(measured.held, measured.told)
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

  // --- the arguments block -----------------------------------------------------

  static let kinds = ["query", "header", "cookie"]

  // Headers that state a transfer's length, range or condition.
  static let transferHeaders: Set<String> =
    ["accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range"]

  // Headers that the client, a transfer, or a feature that is on, sends by itself.
  static let setHeaders: Set<String> = {
    let own = gpath(SdkConfig.sharedConfig(), "options", "headers").asMap ?? VMap()
    return Set(own.entries.keys.map { $0.lowercased() }).union(BinaryTest.transferHeaders).union([
      "accept", "content-digest", "content-type", "cookie", "idempotency-key", "repr-digest",
      "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id", "x-trace-id",
    ])
  }()

  struct Arg {
    let kind: String
    let name: String
    let wire: String
    var value: Value
    let needed: Bool

    var changed: Arg {
      var other = self
      if let number = value.asInt {
        other.value = .int(number + 100)
      } else if let text = value.asString {
        other.value = .string(text + "x")
      }
      return other
    }

    func same(_ other: Arg) -> Bool {
      return kind == other.kind && name == other.name && wire == other.wire
    }
  }

  static func entityPoints(_ entity: String, _ opname: String) -> [VMap] {
    let points = gpath(SdkConfig.sharedConfig(), "entity", entity, "op", opname, "points")
    return (points.asList?.items ?? []).compactMap { $0.asMap }
  }

  static func declaredOf(_ point: VMap?, _ kind: String) -> [VMap] {
    return (gpath(point, "args", kind).asList?.items ?? []).compactMap { $0.asMap }
  }

  static func existOf(_ point: VMap?) -> [String] {
    return (gpath(point, "select", "exist").asList?.items ?? []).compactMap { $0.asString }
  }

  static func everyArg(_ point: VMap?) -> [VMap] {
    return ["params", "query", "header", "cookie"].flatMap { declaredOf(point, $0) }
  }

  static func nameOf(_ arg: VMap) -> String {
    return gp(arg, "name").asString ?? ""
  }

  static func wireOf(_ arg: VMap) -> String {
    let orig = gp(arg, "orig").asString ?? ""
    return orig.isEmpty ? nameOf(arg) : orig
  }

  // The endpoints left out, each named by one line.
  static var leftOut: Set<String> = []

  // Whether a call reaches a slot's endpoint without a transfer header, for which the
  // suite has no value: else it is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  static func reached(_ slot: Slot) -> Bool {
    let rivals = entityPoints(slot.entity, slot.op).filter {
      !slot.name.isEmpty || gpath($0, "select", "$action").asString == nil
    }
    let needed = existOf(slot.point)
    let header = declaredOf(slot.point, "header").first(where: {
      needed.contains(nameOf($0)) && transferHeaders.contains(wireOf($0).lowercased())
    })
    guard 1 < rivals.count, let arg = header else {
      return true
    }
    let label = slot.entity + "." + slot.op + (slot.name.isEmpty ? "" : ":" + slot.name)
    if leftOut.insert(label).inserted {
      print("binary: \(label) left out, its endpoint requires \(wireOf(arg))")
    }
    return false
  }

  // What a slot's entity holds: what the endpoint requires, less each transfer header, and
  // less any other header sent by itself where the endpoint is its operation's only one.
  static func heldBy(_ slot: Slot) -> VMap {
    let out = needs(slot.point)
    let sent = 1 == entityPoints(slot.entity, slot.op).count ? setHeaders : transferHeaders
    for arg in declaredOf(slot.point, "header") where sent.contains(wireOf(arg).lowercased()) {
      out.entries.removeValue(forKey: nameOf(arg))
    }
    return out
  }

  // A value of its own for the nth argument, where its type is a plain one.
  static func plainValue(_ arg: VMap, _ n: Int) -> Value? {
    let type = (gp(arg, "type").asString ?? "").filter { $0.isLetter }
    switch type {
    case "STRING", "ANY":
      return .string("a\(n)")
    case "INTEGER", "NUMBER":
      return .int(Int64(10 + n))
    case "BOOLEAN":
      return .bool(true)
    default:
      return nil
    }
  }

  // The arguments an endpoint takes outside its path that hold one plain value,
  // each by a name no other one has.
  static func slotArgs(_ point: VMap?) -> [Arg] {
    var out: [Arg] = []
    let names = everyArg(point).map(nameOf)
    for kind in kinds {
      for arg in declaredOf(point, kind) {
        let name = nameOf(arg)
        let wire = wireOf(arg)
        let set = "header" == kind && setHeaders.contains(wire.lowercased())
        let unusable = set || 1 != names.filter { $0 == name }.count
        guard let value = plainValue(arg, out.count), !unusable else {
          continue
        }
        out.append(Arg(kind: kind, name: name, wire: wire, value: value, needed: existOf(point).contains(name)))
      }
    }
    return out
  }

  static func changedArgs(_ args: [Arg], _ kinds: [String]) -> [Arg] {
    return args.map { kinds.contains($0.kind) ? $0.changed : $0 }
  }

  static func adding(_ args: [Arg], _ match: VMap) -> VMap {
    let out = VMap(match.entries)
    for arg in args {
      out.entries[arg.name] = arg.value
    }
    return out
  }

  static func cased(_ kind: String, _ name: String) -> String {
    return "header" == kind ? name.lowercased() : name
  }

  static func sentPairs(_ text: String, _ between: Character) -> [(name: String, value: String)] {
    var out: [(name: String, value: String)] = []
    for pair in text.split(separator: between) {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      if 2 == parts.count {
        out.append((name: parts[0].removingPercentEncoding ?? "", value: parts[1].removingPercentEncoding ?? ""))
      }
    }
    return out
  }

  // What a request carries under any name of these arguments, and what it is to.
  static func carriedArgs(_ url: String, _ def: VMap, _ args: [Arg]) -> [String] {
    let headers = gp(def, "headers")
    var out: [String] = []
    for kind in kinds {
      var pairs: [(name: String, value: String)] = []
      if "query" == kind {
        pairs = sentPairs(String(url.split(separator: "?", maxSplits: 1).last ?? ""), "&")
      } else if "cookie" == kind {
        pairs = sentPairs(Response.headerValue(headers, "cookie"), ";")
      } else {
        for (name, value) in headers.asMap?.entries ?? [:] {
          pairs.append((name: name, value: value.asString ?? ""))
        }
      }
      for (name, value) in pairs {
        let sent = cased(kind, name)
        if "header" == kind && setHeaders.contains(sent) {
          continue
        }
        if args.contains(where: { sent == cased(kind, $0.name) || sent == cased(kind, $0.wire) }) {
          out.append("\(kind) \(sent)=\(value)")
        }
      }
    }
    return out.sorted()
  }

  static func expectedArgs(_ args: [Arg]) -> [String] {
    return args.map { "\($0.kind) \(cased($0.kind, $0.wire))=\(stringify($0.value))" }.sorted()
  }

  // The slot's handle on an entity that holds `match` alone, and the requests
  // it sent. A read is cut short at each of `cuts` in turn, or answered by a
  // record.
  final class ArgCall {
    let slot: Slot
    let args: [Arg]
    let net: Scripted
    let ent: ProjectNameEntityBase
    let h: CodecEntities.AnyHandle

    init(_ slot: Slot, _ args: [Arg], _ match: VMap, cuts: [Int] = [], record: Bool = false,
      opts: VMap? = nil, feature: VMap = VMap(), defaults: VMap = VMap()) throws
    {
      var left = cuts
      let script = Scripted { _, def, _ in
        if record || "load" != slot.op {
          return BinaryTest.jsonReply(200, "{\"id\":\"p1\"}")
        }
        return ArgCall.part(slot, def, left.isEmpty ? nil : left.removeFirst())
      }
      let sdk = BinaryTest.via(script, opts, vm(("feature", .map(feature)), ("params", .map(defaults))))
      let made = try BinaryTest.handleOf(sdk, slot, match)
      self.slot = slot
      self.args = args
      net = script
      ent = made.ent
      h = made.h
    }

    private static func part(_ slot: Slot, _ def: VMap, _ cut: Int?) -> Value {
      let asked = Response.headerValue(gp(def, "headers"), "range")
      let span = asked.hasPrefix("bytes=") ?
        asked.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) } : []
      let ranged = 2 == span.count
      let start = ranged ? span[0] : 0
      let end = ranged ? span[1] : BinaryTest.file.count - 1
      let body = BinaryTest.file.subdata(in: start..<(end + 1))
      var headers = BinaryTest.typed(slot, ("etag", BinaryTest.etag), ("content-length", String(body.count)))
      if ranged {
        headers.append(("content-range", "bytes \(start)-\(end)/\(BinaryTest.file.count)"))
      }
      return BinaryTest.reply(ranged ? 206 : 200, headers, body.prefix(cut ?? body.count))
    }

    func send(_ ctrl: VMap? = nil) throws {
      if "load" == slot.op {
        _ = try h.bytes(nil, ctrl)
      } else {
        _ = try h.put(BinarySource.bytes(BinaryTest.file), nil, ctrl)
      }
    }

    func carried(_ want: [[String]]) throws {
      let urls = net.urls
      var got: [[String]] = []
      for (i, def) in net.defs.enumerated() {
        got.append(BinaryTest.carriedArgs(urls[i], def, args))
      }
      try BinaryTest.check(want == got, "the requests carried \(got), not \(want)")
    }

    func saved(_ path: String, _ opts: VMap? = nil) throws {
      _ = try h.save(path, opts, nil)
      try BinaryTest.check(BinaryTest.read(path) == BinaryTest.file, "the saved file differs")
      try FileManager.default.removeItem(atPath: path)
    }
  }

  // Each call through a slot's handle takes the query, header and cookie
  // arguments of its endpoint from the entity's match.
  static func argumentCases(_ slot: Slot) -> [Case] {
    let args = slotArgs(slot.point)
    let points = entityPoints(slot.entity, slot.op)
    let own = points.filter { slot.name == (gpath($0, "select", "$action").asString ?? "") }
    if args.isEmpty || 1 != own.count {
      return []
    }

    var out: [Case] = []
    let label = slot.entity + "." + slot.op + ":" + (slot.name.isEmpty ? "(unnamed)" : slot.name) + ": "
    func add(_ name: String, _ run: @escaping () throws -> Void) {
      out.append(Case(name: label + name) { _ in
        try run()
      })
    }
    let reads = "load" == slot.op
    let needed = args.filter { $0.needed }
    // The client's params are strings and numbers.
    let query = args.filter { "query" == $0.kind && $0.value.asBool == nil }
    func matching(_ given: [Arg]) -> VMap {
      return adding(given, heldBy(slot))
    }
    func lacking(_ gone: [Arg]) -> VMap {
      let match = matching(args)
      for arg in gone {
        match.entries.removeValue(forKey: arg.name)
      }
      return match
    }

    add("each argument the match holds is sent once, by its own name") {
      let call = try ArgCall(slot, args, matching(args))
      try call.send()
      var want = [expectedArgs(args)]
      if reads {
        _ = try call.h.bytes(range(0, 5), nil)
        want.append(expectedArgs(args))
        if has("stream") {
          _ = try call.h.stream(nil, nil).readAll()
          want.append(expectedArgs(args))
        }
      }
      try call.carried(want)
    }

    add("an argument the match leaves out is not sent") {
      let call = try ArgCall(slot, args, matching(needed))
      try call.send()
      try call.carried([expectedArgs(needed)])
    }

    let names = everyArg(slot.point).map(nameOf)
    let renamed = args.filter { !names.contains($0.wire) }
    if !renamed.isEmpty {
      add("the match may hold an argument by the name it is sent under") {
        let match = matching(args)
        for arg in renamed {
          match.entries.removeValue(forKey: arg.name)
          match.entries[arg.wire] = arg.value
        }
        let call = try ArgCall(slot, args, match)
        try call.send()
        try call.carried([expectedArgs(args)])
      }
    }

    add("a call leaves the match as it was, and the next one sends what it then holds") {
      let others = changedArgs(args, kinds)
      let call = try ArgCall(slot, args, matching(args))
      try call.send()
      try call.send()
      let left = call.ent.matchv(nil)
      try check(left == .map(matching(args)), "the match became " + stringify(left))
      _ = call.ent.matchv(.map(matching(others)))
      try call.send()
      try call.carried([expectedArgs(args), expectedArgs(args), expectedArgs(others)])
    }

    if let header = args.first(where: { "header" == $0.kind }) {
      add("a header the call passes itself is sent instead") {
        let call = try ArgCall(slot, args, matching(args))
        try call.send(vm(("headers", .map(vm((header.wire, .string("own")))))))
        var passed = header
        passed.value = .string("own")
        try call.carried([expectedArgs(args.filter { !$0.same(header) } + [passed])])
      }
    }

    if !query.isEmpty {
      add("the match comes before the client's params, which give what it lacks") {
        let defaults = adding(changedArgs(query, kinds), VMap())
        let call = try ArgCall(slot, args, matching(args), defaults: defaults)
        try call.send()
        _ = call.ent.matchv(.map(lacking(query)))
        try call.send()
        try call.carried([expectedArgs(args), expectedArgs(changedArgs(args, ["query"]))])
      }
    }

    // An operation's only endpoint is taken whatever the match lacks.
    if let last = needed.last, !slot.name.isEmpty, 1 < points.count {
      add("a required argument the match lacks stops the call before a request") {
        let call = try ArgCall(slot, args, lacking([last]))
        let err = refused { try call.send() }
        try check(code(err) == "point_no_match", seenIn(err))
        try call.carried([])
      }
    }

    let load = entityPoints(slot.entity, "load").first(where: {
      gpath($0, "select", "$action").asString == nil && gpath($0, "response", "binary").asBool != true
    })
    let shared = args.filter { arg in
      !existOf(load).contains(arg.name) &&
        declaredOf(load, arg.kind).contains(where: { gp($0, "name").asString == arg.name })
    }
    if let load = load, !shared.isEmpty {
      add("the entity's own load takes them from its call alone") {
        let call = try ArgCall(slot, shared, matching(args), record: true)
        _ = try call.ent.load(needs(load), nil)
        _ = try call.ent.load(adding(shared, needs(load)), nil)
        try call.carried([[], expectedArgs(shared)])
      }
    }

    // What every call gives, each a value of its type where that is a plain one.
    let given = heldBy(slot)
    let plain = everyArg(slot.point).filter { given.entries[nameOf($0)] != nil }
    for arg in plain {
      given.entries[nameOf(arg)] = plainValue(arg, 0)
    }
    if featured("validate") && plain.allSatisfy({ plainValue($0, 0) != nil }) {
      add("validate passes what the match holds, strict or not") {
        let match = adding(args, given)
        for strict in [false, true] {
          let validate = vm(("active", .bool(true)), ("strict", .bool(strict)))
          let call = try ArgCall(slot, args, match, feature: vm(("validate", .map(validate))))
          try call.send()
          try call.carried([expectedArgs(args)])
        }
      }
    }

    if reads && has("fs") && has("resume") {
      add("a save that is resumed sends them on each request, from a kept token too") {
        let path = tmpdir() + "/args.bin"
        let whole = try ArgCall(slot, args, matching(args), cuts: [400])
        try whole.saved(path)
        try whole.carried([expectedArgs(args), expectedArgs(args)])

        let first = try ArgCall(slot, args, matching(args), cuts: [400], opts: vm(("attempts", .int(1))))
        let err = refused { _ = try first.h.save(path, vm(("keepPartial", .bool(true))), nil) }
        guard let token = err?.resume else {
          throw Failed(description: "no token was kept: " + seenIn(err))
        }
        let next = try ArgCall(slot, args, matching(args))
        try next.saved(path, resumed(token))
        try next.carried([expectedArgs(args)])
      }
    }
    return out
  }

  // Upload sessions: every session entity, in its dialect, against the
  // listener's session routes and, for what a server, a token or the caller
  // may not do to a send(), a scripted system.fetch.

  struct SessionRef {
    let entity: String
    let make: (ProjectNameSDK) -> ProjectNameEntityBase
    let path: String
    let dialect: String
  }

  struct SessionCase {
    let name: String
    let run: (SessionRef, Server) throws -> Void
  }

  static let sessionSize = 5000

  static let sessionSigned = "q8Zt4LmW2xYb"

  static func sessionContent(_ seed: Int) -> Data {
    return Data((0..<sessionSize).map { UInt8(truncatingIfNeeded: $0 * 13 + seed) })
  }

  // The entities whose generated marker says they are upload sessions.
  static func sessionRefs() -> [SessionRef] {
    var out: [SessionRef] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for ename in sortedKeys(entities) {
      guard let make = CodecEntities.entities[ename], let def = make(probe).binarySession,
        let dialect = gp(def, "dialect").asString,
        let create = gpath(entities.entries[ename] ?? .noval, "op", "create", "points").asList?.items.first?.asMap
      else {
        continue
      }
      out.append(SessionRef(entity: ename, make: make, path: url(create), dialect: dialect))
    }
    return out
  }

  static func sessionOf(_ ent: ProjectNameEntityBase) throws -> CodecEntities.AnySession {
    guard let found = CodecEntities.session(ent) else {
      throw Failed(description: "no session surface for " + ent.getName())
    }
    return found
  }

  static func pluginOf(_ ref: SessionRef) -> String {
    return ref.dialect == "tus" ? "session-tus" : "session-rufh"
  }

  static let heldArguments = "send() takes the arguments its entity's match holds"

  // The arguments outside their path that both endpoints send() calls declare.
  static func sessionArgs(_ ref: SessionRef) -> [Arg] {
    let read = slotArgs(entityPoints(ref.entity, "load").first)
    let append = ["update", "patch", "create"].flatMap { entityPoints(ref.entity, $0) }.first(where: {
      gpath($0, "body", "kind").asString == "raw" && gpath($0, "body", "binary").asBool == true
    })
    let sent = slotArgs(append)
    return read.filter { arg in sent.contains(where: { $0.same(arg) }) }
  }

  static func sessionOpts(_ pairs: (String, Value)...) -> VMap {
    return vm(("session", .map(VMap(pairs))))
  }

  static func opened(_ sdk: ProjectNameSDK, _ ref: SessionRef, _ size: Int = sessionSize) throws
    -> ProjectNameEntityBase
  {
    let ent = ref.make(sdk)
    _ = try ent.create(vm(("size", .int(Int64(size)))), nil)
    return ent
  }

  static func idOf(_ ent: ProjectNameEntityBase) -> String {
    return gp(ent.data(nil), "id").asString ?? ""
  }

  static func stored(_ net: Server, _ ent: ProjectNameEntityBase) -> Data? {
    return net.upload(idOf(ent))?.bytes
  }

  static func viaJson(_ token: VMap) throws -> VMap {
    guard let back = try JSON.parse(jsonify(.map(token), indent: 0)).asMap else {
      throw Failed(description: "the token is not a JSON object")
    }
    return back
  }

  static func sha256Of(_ data: Data) -> String {
    let hash = BinarySource.Sha256()
    hash.update(data)
    return hash.finish()
  }

  static func masked(_ sdk: ProjectNameSDK, _ pairs: (String, Value)...) -> String {
    return jsonify(sdk.getUtility().clean(sdk.getRootCtx(), .map(VMap(pairs))), indent: 0)
  }

  static func conflicted(_ what: () throws -> Void, _ why: String) throws -> ProjectNameError {
    guard let err = refused(what) else {
      throw Failed(description: why + ": no error")
    }
    try check(err.code == "binary_session_conflict", why + ": " + seenIn(err))
    try check(err.status == 409, why + ": status \(err.status)")
    return err
  }

  // A session server that keeps one upload and answers as its dialect does,
  // unless the case's script answers first.
  final class SessionScript {
    let dialect: String
    var size = 0
    var bytes = Data()
    var patches = 0
    var reads = 0
    var puts: [String] = []
    var complete = false
    var location: String? = nil
    var asked = ""
    var read: ((SessionScript) -> Value?)? = nil
    var append: ((SessionScript, Int, Data, Bool) -> Value?)? = nil

    init(_ dialect: String) {
      self.dialect = dialect
    }

    func done(_ yes: Bool) -> [(String, String)] {
      return dialect == "ietf" ? [("upload-complete", yes ? "?1" : "?0")] : []
    }

    // An answer as the transport gives one: its headers, and its body as
    // text and as the JSON the pipeline reads.
    func say(_ status: Int, _ headers: [(String, String)], _ body: String? = nil) -> Value {
      let own: [(String, String)] = dialect == "tus" ? [("tus-resumable", "1.0.0")] : []
      if let text = body {
        return BinaryTest.jsonReply(status, text, own + headers)
      }
      return BinaryTest.reply(status, [("content-type", "application/json")] + own + headers)
    }

    func record(_ offset: Int) -> String {
      return "{\"id\":\"s1\",\"size\":\(size),\"offset\":\(offset)}"
    }

    var fetch: SystemFetch {
      return { [self] url, def in take(url, def) }
    }

    private func take(_ url: String, _ def: VMap) -> Value {
      let method = (gp(def, "method").asString ?? "GET").uppercased()
      var body = Data()
      let given = gp(def, "body")
      if let reader = given.asNative as? () throws -> Data? {
        do {
          while let chunk = try reader() {
            body.append(chunk)
          }
        } catch {
          return .map(vm(("err", .nat(error))))
        }
      } else if let data = bytesOf(given) {
        body = data
      } else if let text = given.asString {
        body = Data(text.utf8)
      }
      let headers = gp(def, "headers")
      if method == "POST" {
        let spec = (try? JSON.parse(String(decoding: body, as: UTF8.self))) ?? .noval
        size = Int(numericOption(gp(spec, "size"), 0))
        complete = dialect == "tus" && 0 == size
        asked = url
        let path = URLComponents(string: url)?.path ?? ""
        return say(201, [("location", location ?? path + "/s1")], record(0))
      }
      if method == "GET" {
        reads += 1
        if let scripted = read?(self) {
          return scripted
        }
        return say(200, [("upload-offset", String(bytes.count))] + done(complete), record(bytes.count))
      }
      patches += 1
      let marked = Response.headerValue(headers, "upload-complete")
      puts.append(marked)
      let offset = Int(Response.headerValue(headers, "upload-offset")) ?? -1
      let last = marked == "?1"
      if let scripted = append?(self, offset, body, last) {
        return scripted
      }
      if offset != bytes.count {
        return say(409, [("upload-offset", String(bytes.count))])
      }
      bytes.append(body)
      complete = bytes.count == size && (dialect == "tus" || last)
      return say(204, [("upload-offset", String(bytes.count))] + done(complete))
    }
  }

  static func scriptedOpen(_ ref: SessionRef, _ s: SessionScript, _ opts: VMap? = nil,
    _ size: Int = sessionSize, _ sdkopts: VMap? = nil) throws -> (sdk: ProjectNameSDK, ent: ProjectNameEntityBase)
  {
    let options = VMap(sdkopts?.entries ?? [:])
    options.entries["system"] = .map(vm(("fetch", .nat(s.fetch))))
    let sdk = at("http://api.test", opts, options)
    let ent = try opened(sdk, ref, size)
    return (sdk: sdk, ent: ent)
  }

  // A caller's stream, closed by the SDK when it lets the stream go.
  static func callerStream(_ size: Int) -> InputStream {
    return InputStream(data: Data((0..<size).map { UInt8(truncatingIfNeeded: $0 / 500) }))
  }

  // A session the server dropped after its first append, and its token.
  static func droppedSession(_ ref: SessionRef, _ content: Data) throws -> (s: SessionScript, token: VMap) {
    let s = SessionScript(ref.dialect)
    s.append = { s, _, _, _ in 2 == s.patches ? s.say(500, [], "{}") : nil }
    let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000)), ("attempts", .int(1))))
    let session = try sessionOf(opened.ent)
    try check(refused { _ = try session.send(content, nil, nil) } != nil, "the dropped send succeeded")
    let token = try viaJson(try session.token())
    return (s: s, token: token)
  }

  static func sessionCases() -> [SessionCase] {
    var out: [SessionCase] = []
    func add(_ name: String, _ run: @escaping (SessionRef, Server) throws -> Void) {
      out.append(SessionCase(name: name, run: run))
    }
    let first = sessionRefs().first?.entity

    add("send() moves the whole source in chunks, with the dialect's own headers") { ref, net in
      let sdk = client(net, sessionOpts(("chunk", .int(1000))))
      let ent = try opened(sdk, ref)
      let seen = Reports()
      let sent = try sessionOf(ent).send(sessionContent(1), nil, vm(("progress", .nat(seen.report))))
      try check(sent === ent, "send() did not resolve to the entity")
      try check(stored(net, ent) == sessionContent(1), "the upload is not what was sent")
      let patches = net.patches
      try check(patches.count == 5, "appends \(patches.count)")
      if ref.dialect == "tus" {
        try check(patches.last?.headers["tus-resumable"] == "1.0.0", "no Tus-Resumable on the last append")
      } else {
        try check(patches.last?.headers["upload-complete"] == "?1", "the last append is not complete")
        try check(patches.first?.headers["upload-complete"] == "?0", "the first append is complete")
      }
      try check(seen.last?.entries["count"] == .int(Int64(sessionSize)), "the last report is not the whole")
    }

    add(heldArguments) { ref, _ in
      let args = sessionArgs(ref)
      let s = SessionScript(ref.dialect)
      var sent: [[String]] = []
      let fetch: SystemFetch = { url, def in
        if gp(def, "method").asString != "POST" {
          sent.append(carriedArgs(url, def, args))
        }
        return s.fetch(url, def)
      }
      let system = vm(("system", .map(vm(("fetch", .nat(fetch))))))
      let ent = try opened(at("http://api.test", sessionOpts(("chunk", .int(2000))), system), ref)
      _ = ent.matchv(.map(adding(args, ent.matchv(nil).asMap ?? VMap())))
      _ = try sessionOf(ent).send(sessionContent(16), nil, nil)
      try check(s.bytes == sessionContent(16), "the upload is not what was sent")
      try check(0 < s.patches && 0 < s.reads, "appends \(s.patches), reads \(s.reads)")
      let want = Array(repeating: expectedArgs(args), count: s.patches + s.reads)
      try check(sent == want, "the requests carried \(sent), not \(want)")
    }

    add("a dropped append resumes from the offset the server holds") { ref, net in
      if !has("fs") {
        return
      }
      let file = tmpdir() + "/up.bin"
      try sessionContent(2).write(to: URL(fileURLWithPath: file))
      let sdk = client(net, sessionOpts(("chunk", .int(2000))))
      let ent = try opened(sdk, ref)
      net.plant("drop")
      _ = try sessionOf(ent).send(try BinarySource.path(sdk, file), nil, nil)
      try check(stored(net, ent) == sessionContent(2), "the upload is not the file")
    }

    add("a stream source that failed after bytes left is spent, never buffered") { ref, net in
      if !has("stream") {
        return
      }
      let sdk = client(net, sessionOpts(("chunk", .int(2000))))
      let ent = try opened(sdk, ref)
      net.plant("drop")
      let content = sessionContent(3)
      let parts = stride(from: 0, to: content.count, by: 500).map { content.subdata(in: $0..<($0 + 500)) }
      let src = try BinarySource.stream(sdk, parts, size: Int64(content.count))
      let err = refused { _ = try sessionOf(ent).send(src, nil, nil) }
      try check(code(err) == "binary_source_spent", code(err))
      try check(net.reads == 1, "offset reads \(net.reads)")
    }

    add("a 409 moves the append to the offset read after it") { ref, net in
      let sdk = client(net, sessionOpts(("chunk", .int(1000))))
      let ent = try opened(sdk, ref)
      net.plant("advance")
      _ = try sessionOf(ent).send(sessionContent(4), nil, nil)
      try check(stored(net, ent) == sessionContent(4), "the upload is not what was sent")
      try check(net.reads == 2, "offset reads \(net.reads)")
    }

    add("an expired session is final, with its status") { ref, net in
      for lapse in ["expire", "lapse"] {
        let sdk = client(net)
        let ent = try opened(sdk, ref)
        net.plant(lapse)
        let err = refused { _ = try sessionOf(ent).send(sessionContent(5), nil, nil) }
        try check(code(err) == "binary_session_expired", lapse + ": " + code(err))
        try check(err?.status == 404, lapse + ": status \(err?.status ?? 0)")
      }
    }

    add("a token resumes the session in another client") { ref, net in
      let sdk = client(net, sessionOpts(("chunk", .int(2000)), ("attempts", .int(1))))
      let ent = try opened(sdk, ref)
      net.plant("drop")
      let session = try sessionOf(ent)
      try check(refused { _ = try session.send(sessionContent(6), nil, nil) } != nil, "the dropped send succeeded")
      let token = try viaJson(try session.token())
      try check(token.entries["binary$"] == .string("session"), "binary$")
      try check(token.entries["entity"] == .string(ref.entity), "entity")
      let again = ref.make(client(net, sessionOpts(("chunk", .int(2000)))))
      let resumed = try sessionOf(again).resume(token)
      _ = try sessionOf(resumed).send(sessionContent(6), nil, nil)
      let id = token.entries["match"]?.asMap?.entries["id"]?.asString ?? ""
      try check(net.upload(id)?.bytes == sessionContent(6), "the resumed upload is not what was sent")
    }

    add("a token on the server its operations declare resumes there") { ref, net in
      let ops = gpath(SdkConfig.sharedConfig(), "entity", ref.entity, "op").asMap?.entries ?? [:]
      let points = ops.values.flatMap { gp($0, "points").asList?.items ?? [] }.compactMap { $0.asMap }
      let held = points.map { $0.entries["servers"] }
      points.forEach { $0.entries["servers"] = .list(VList([.map(vm(("url", .string(net.base))))])) }
      defer {
        for (point, was) in zip(points, held) {
          point.entries["servers"] = was
        }
      }
      let own = {
        client(net, sessionOpts(("chunk", .int(2000)), ("attempts", .int(1))), vm(("base", .string(""))))
      }
      let sdk = own()
      let ent = try opened(sdk, ref)
      net.plant("drop")
      let session = try sessionOf(ent)
      try check(refused { _ = try session.send(sessionContent(10), nil, nil) } != nil, "the dropped send succeeded")
      let token = try viaJson(try session.token())
      try check(token.entries["url"]?.asString?.hasPrefix(net.base) == true, jsonify(.map(token), indent: 0))
      let again = own()
      let resumed = try sessionOf(ref.make(again)).resume(token)
      _ = try sessionOf(resumed).send(sessionContent(10), nil, nil)
      let id = token.entries["match"]?.asMap?.entries["id"]?.asString ?? ""
      try check(net.upload(id)?.bytes == sessionContent(10), "the resumed upload is not what was sent")
      let away = VMap(token.entries)
      away.entries["url"] = .string("http://elsewhere.test/x")
      let err = refused { _ = try sessionOf(ref.make(again)).resume(away) }
      try check(code(err) == "binary_resume_invalid", code(err))
    }

    add("a token for another entity, or none, is refused") { ref, net in
      let session = try sessionOf(ref.make(client(net)))
      let tokens: [VMap] = [
        VMap(),
        vm(("binary$", .string("session")), ("entity", .string("other")), ("dialect", .string(ref.dialect)),
          ("match", .map(VMap())), ("offset", .int(0))),
        vm(("binary$", .string("session")), ("entity", .string(ref.entity)), ("dialect", .string(ref.dialect)),
          ("match", .map(vm(("id", .map(VMap()))))), ("offset", .int(0))),
        vm(("binary$", .string("session")), ("entity", .string(ref.entity)), ("dialect", .string(ref.dialect)),
          ("match", .map(VMap())), ("offset", .int(-1))),
      ]
      for token in tokens {
        let err = refused { _ = try session.resume(token) }
        try check(code(err) == "binary_resume_invalid", jsonify(.map(token), indent: 0) + ": " + code(err))
      }
    }

    add("a session on another origin is refused, and its URL is a secret") { ref, net in
      let sdk = client(net)
      net.plant("elsewhere")
      let ent = try opened(sdk, ref)
      net.plant(nil)
      let told = net.upload(idOf(ent))?.location ?? ""
      try check(!told.isEmpty && !masked(sdk, ("told", .string(told))).contains(told), "the Location was not masked")
      let bare = String(told.dropFirst("http://".count))
      let forms = Value.list([told, bare, "signature=" + sessionSigned, sessionSigned].map { .string($0) })
      let hidden = "{\"forms\":[\"[redacted]\",\"[redacted]\",\"[redacted]\",\"[redacted]\"]}"
      try check(masked(sdk, ("forms", forms)) == hidden, masked(sdk, ("forms", forms)))
      let session = try sessionOf(ent)
      let err = refused { _ = try session.send(sessionContent(7), nil, nil) }
      try check(code(err) == "binary_redirect_refused", code(err))
      let url = try session.token().entries["url"]?.asString ?? ""
      try check(url == told, "token url " + url)
      try check(!masked(sdk, ("url", .string(url))).contains(url), "the token's URL was not masked")
      let host = URLComponents(string: told)?.host ?? ""
      let later = client(net, vm(("hosts", .list([.string(host)]))))
      _ = try sessionOf(ref.make(later)).resume(session.token())
      try check(masked(later, ("forms", forms)) == hidden, masked(later, ("forms", forms)))
    }

    add("write: false refuses before any request") { ref, net in
      let ent = try opened(client(net, vm(("write", .bool(false)))), ref)
      net.sessionReset()
      let err = refused { _ = try sessionOf(ent).send(sessionContent(8), nil, nil) }
      try check(code(err) == "binary_denied", code(err))
      try check(net.patches.isEmpty, "appends \(net.patches.count)")
    }

    add("a server's max-append-size bounds each append") { ref, net in
      if ref.dialect != "ietf" {
        return
      }
      let sdk = client(net, sessionOpts(("chunk", .int(4000))))
      let ent = try opened(sdk, ref)
      net.plant("limit")
      _ = try sessionOf(ent).send(sessionContent(9), nil, nil)
      let sizes = net.patches.map { $0.length }
      try check(sizes.allSatisfy { $0 <= 1024 }, "append sizes \(sizes)")
      try check(stored(net, ent) == sessionContent(9), "the upload is not what was sent")
    }

    add("send() names the dialect's plugin when the SDK lacks it") { ref, net in
      if has(pluginOf(ref)) {
        return
      }
      let ent = try opened(client(net), ref)
      let err = refused { _ = try sessionOf(ent).send(sessionContent(10), nil, nil) }
      try check(code(err) == "binary_feature_inactive", code(err))
      try check(err?.message.contains(pluginOf(ref) + " plugin") == true, err?.message ?? "none")
    }

    add("H32: an append answered with an offset past what it sent is refused for good") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.append = { s, _, body, _ in
        s.bytes.append(body)
        return s.say(204, [("upload-offset", String(sessionSize))])
      }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
      _ = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(11), nil, nil) }, "past what was sent")
      try check(s.patches == 1, "appends \(s.patches)")
      try check(s.bytes.count == 1000, "held \(s.bytes.count)")
    }

    add("H32: an offset read past the size is refused before any append") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.read = { s in s.say(200, [("upload-offset", "999999")], s.record(999999)) }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
      _ = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(12), nil, nil) }, "read past the size")
      try check(s.patches == 0, "appends \(s.patches)")
    }

    add("H32: an offset that does not fit a safe integer is refused, read or answered") { ref, _ in
      let huge = "99999999999999999999"
      let read = SessionScript(ref.dialect)
      read.read = { s in s.say(200, [("upload-offset", huge)], "{\"id\":\"s1\",\"size\":\(s.size)}") }
      let first = try scriptedOpen(ref, read)
      _ = try conflicted({ _ = try sessionOf(first.ent).send(sessionContent(13), nil, nil) }, "read")
      try check(read.patches == 0, "appends \(read.patches)")
      let answered = SessionScript(ref.dialect)
      answered.append = { s, _, _, _ in s.say(204, [("upload-offset", huge)]) }
      let second = try scriptedOpen(ref, answered, sessionOpts(("chunk", .int(1000))))
      let err = try conflicted({ _ = try sessionOf(second.ent).send(sessionContent(13), nil, nil) }, "answered")
      try check(err.message.contains("safe integer"), err.message)
      try check(answered.patches == 1, "appends \(answered.patches)")
    }

    add("H32: a 409 is judged by the offset read after it, never by its own header") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.append = { s, _, _, _ in s.say(409, [("upload-offset", String(sessionSize))]) }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000)), ("attempts", .int(3))))
      try check(refused { _ = try sessionOf(opened.ent).send(sessionContent(14), nil, nil) } != nil, "it succeeded")
      try check(s.bytes.isEmpty, "held \(s.bytes.count)")
      try check(s.patches == 3, "appends \(s.patches)")
      try check(s.reads == 3, "offset reads \(s.reads)")
    }

    add("H32: an append answered without the offset it reached is refused") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.append = { s, _, body, _ in
        s.bytes.append(body)
        return s.say(204, [])
      }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
      let err = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(15), nil, nil) }, "no offset")
      try check(err.message.contains("without the offset"), err.message)
      try check(s.patches == 1, "appends \(s.patches)")
    }

    add("H32: an offset short of what was sent is continued from") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.append = { s, offset, body, last in
        if offset != s.bytes.count {
          return nil
        }
        s.bytes.append(body.count <= 100 ? body : body.prefix(body.count - 100))
        s.complete = s.bytes.count == s.size && (ref.dialect == "tus" || last)
        return s.say(204, [("upload-offset", String(s.bytes.count))] + s.done(s.complete))
      }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
      _ = try sessionOf(opened.ent).send(sessionContent(16), nil, nil)
      try check(s.bytes == sessionContent(16), "held \(s.bytes.count)")
    }

    add("H32: an append the server takes no bytes of is a failure") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.append = { s, _, _, _ in
        20 < s.patches ? s.say(410, [], "{}") :
          s.say(204, [("upload-offset", String(s.bytes.count))] + s.done(false))
      }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000)), ("attempts", .int(3))))
      _ = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(17), nil, nil) }, "no advance")
      try check(s.patches == 3, "appends \(s.patches)")
    }

    add("H32: an empty source completes the session the dialect's way") { ref, _ in
      for streamed in has("stream") ? [false, true] : [false] {
        let s = SessionScript(ref.dialect)
        let opened = try scriptedOpen(ref, s, nil, 0)
        let source: Any = streamed ? try BinarySource.stream(opened.sdk, [Data](), size: 0) : Data()
        try check(try sessionOf(opened.ent).send(source, nil, nil) === opened.ent, "send() did not resolve to the entity")
        try check(s.puts == (ref.dialect == "ietf" ? ["?1"] : []), "appends \(s.puts)")
        try check(s.complete, "the server does not hold the upload complete")
      }
    }

    if has("stream") {
      add("a stream that declares no bytes and gives some is refused by send()") { ref, _ in
        let s = SessionScript(ref.dialect)
        let opened = try scriptedOpen(ref, s, nil, 0)
        let source = try BinarySource.stream(opened.sdk, [Data(count: 3)], size: 0)
        let err = refused { _ = try sessionOf(opened.ent).send(source, nil, nil) }
        try check(code(err) == "binary_source_refused", seenIn(err))
        try check(s.patches == 0, "appends \(s.patches)")
      }

      add("a send given up on as its stream stalls ends at once") { ref, _ in
        let opened = try scriptedOpen(ref, SessionScript(ref.dialect), nil, 0)
        try endsAtOnce { stalled, signal in
          let source = try BinarySource.stream(opened.sdk, stalled, size: 0)
          _ = try sessionOf(opened.ent).send(source, nil, signal)
        }
      }
    }

    add("H32: the IETF upload ends only when the server says it is complete") { ref, _ in
      if ref.dialect != "ietf" {
        return
      }
      let unconfirmed = SessionScript(ref.dialect)
      unconfirmed.append = { s, offset, body, last in
        if offset != s.bytes.count {
          return nil
        }
        s.bytes.append(body)
        var said: [(String, String)] = [("upload-offset", String(s.bytes.count))]
        if last {
          said.append(("upload-complete", "?0"))
        }
        return s.say(204, said)
      }
      let first = try scriptedOpen(ref, unconfirmed, sessionOpts(("chunk", .int(1000))))
      _ = try conflicted({ _ = try sessionOf(first.ent).send(sessionContent(18), nil, nil) }, "unconfirmed")
      try check(unconfirmed.reads == 2, "offset reads \(unconfirmed.reads)")

      let confirmed = SessionScript(ref.dialect)
      confirmed.append = { s, offset, body, last in
        if offset != s.bytes.count {
          return nil
        }
        s.bytes.append(body)
        s.complete = last
        return last ? s.say(200, [("upload-complete", "?1")], "{\"id\":\"s1\"}") :
          s.say(204, [("upload-offset", String(s.bytes.count))])
      }
      let second = try scriptedOpen(ref, confirmed, sessionOpts(("chunk", .int(1000))))
      try check(try sessionOf(second.ent).send(sessionContent(18), nil, nil) === second.ent, "not the entity")
      try check(confirmed.bytes == sessionContent(18), "held \(confirmed.bytes.count)")
    }

    add("H32: an IETF append answered with Upload-Complete alone took all it was sent") { ref, _ in
      if ref.dialect != "ietf" {
        return
      }
      let s = SessionScript(ref.dialect)
      s.append = { s, offset, body, last in
        if offset != s.bytes.count {
          return nil
        }
        s.bytes.append(body)
        s.complete = last
        return s.say(204, s.done(last))
      }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
      try check(try sessionOf(opened.ent).send(sessionContent(18), nil, nil) === opened.ent, "not the entity")
      try check(s.bytes == sessionContent(18), "held \(s.bytes.count)")
      try check(s.patches == 5 && s.reads == 1, "appends \(s.patches), offset reads \(s.reads)")
    }

    add("H32: an IETF upload whose target refuses it is over") { ref, _ in
      if ref.dialect != "ietf" {
        return
      }
      for (status, nth) in [(403, 1), (422, 5)] {
        let s = SessionScript(ref.dialect)
        s.append = { s, _, body, _ in
          if nth != s.patches {
            return nil
          }
          s.bytes.append(body)
          s.complete = true
          return s.say(status, s.done(true), "{\"message\":\"refused\"}")
        }
        let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
        let session = try sessionOf(opened.ent)
        let err = refused { _ = try session.send(sessionContent(18), nil, nil) }
        try check(err?.status == status, "\(status): \(String(describing: err))")
        let again = try conflicted({ _ = try session.send(sessionContent(18), nil, nil) }, "sent again")
        try check(again.message.contains("ended with HTTP \(status)"), again.message)
        try check(s.patches == nth && s.reads == 1, "appends \(s.patches), offset reads \(s.reads)")
        let token = try viaJson(try session.token())
        try check(numericOption(gp(token, "refused"), 0) == Int64(status), "\(gp(token, "refused"))")
        let resumed = refused { _ = try sessionOf(ref.make(opened.sdk)).resume(token) }
        try check(resumed?.code == "binary_resume_invalid", "resume: \(String(describing: resumed))")
      }
    }

    add("H32: an IETF upload that is complete before its last byte is refused") { ref, _ in
      if ref.dialect != "ietf" {
        return
      }
      func early(_ patches: Int, _ s: SessionScript) throws {
        let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
        let err = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(18), nil, nil) }, "complete early")
        try check(err.message.contains("before its last byte"), err.message)
        try check(s.patches == patches && s.reads == 1, "appends \(s.patches), offset reads \(s.reads)")
      }
      let offsets: [[(String, String)]] = [[("upload-offset", "1000")], []]
      for stated in offsets {
        let s = SessionScript(ref.dialect)
        s.append = { s, _, _, _ in s.say(204, stated + s.done(true)) }
        try early(1, s)
      }
      let read = SessionScript(ref.dialect)
      read.read = { s in s.say(200, [("upload-offset", "1000")] + s.done(true), s.record(1000)) }
      try early(0, read)
    }

    add("H32: a parameter on a header of the IETF dialect changes nothing") { ref, _ in
      if ref.dialect != "ietf" {
        return
      }
      func stated(_ s: SessionScript) -> [(String, String)] {
        return [("upload-offset", "\(s.bytes.count);a=1"), ("upload-length", "\(s.size);a"),
          ("upload-complete", (s.complete ? "?1" : "?0") + ";a=\"b;c\""),
          ("upload-limit", "max-size=9000;a, max-append-size=2000;a=\"b\"")]
      }
      let s = SessionScript(ref.dialect)
      s.read = { s in s.say(200, stated(s), "{\"id\":\"s1\",\"offset\":\(s.bytes.count)}") }
      s.append = { s, offset, body, last in
        if offset != s.bytes.count {
          return nil
        }
        s.bytes.append(body)
        s.complete = last
        return s.say(204, stated(s))
      }
      let opened = try scriptedOpen(ref, s)
      try check(try sessionOf(opened.ent).send(sessionContent(18), nil, nil) === opened.ent, "not the entity")
      try check(s.bytes == sessionContent(18), "held \(s.bytes.count)")
      try check(s.patches == 3 && s.reads == 1, "appends \(s.patches), offset reads \(s.reads)")
    }

    add("H33: a server that rewinds after every success fails within attempts") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.append = { s, offset, body, _ in
        if 50 < s.patches {
          return nil
        }
        if 0 != offset {
          s.bytes = Data()
          return s.say(409, [("upload-offset", "0")])
        }
        s.bytes = body
        return s.say(204, [("upload-offset", String(s.bytes.count))] + s.done(false))
      }
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000)), ("attempts", .int(3))))
      _ = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(19), nil, nil) }, "rewinds")
      try check(s.patches <= 6, "appends sent: \(s.patches)")
    }

    // A swift progress callback cannot throw: what H22 leaves it is that a
    // report changes nothing, and the last one sees the session's record.
    add("H22: send()'s progress reports change nothing, and the last sees its record") { ref, _ in
      var sources: [(String, (ProjectNameSDK) throws -> Any)] = [("bytes", { _ in sessionContent(20) })]
      if has("stream") {
        sources.append(("stream", { sdk in
          let content = sessionContent(20)
          let parts = stride(from: 0, to: content.count, by: 500).map { content.subdata(in: $0..<($0 + 500)) }
          return try BinarySource.stream(sdk, parts, size: Int64(sessionSize))
        }))
      }
      for (kind, make) in sources {
        let s = SessionScript(ref.dialect)
        let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
        let session = try sessionOf(opened.ent)
        let calls = Tally()
        let seen = Reports()
        let progress: (VMap) -> Void = { report in
          calls.add()
          let offset = (try? session.token())?.entries["offset"] ?? .noval
          seen.report(vm(("count", report.entries["count"] ?? .noval), ("offset", offset)))
        }
        let sent = try session.send(try make(opened.sdk), nil, vm(("progress", .nat(progress))))
        try check(sent === opened.ent, kind + ": not the entity")
        try check(s.bytes == sessionContent(20), kind + ": held \(s.bytes.count)")
        try check(s.reads == 1, kind + ": offset reads \(s.reads)")
        try check(0 < calls.value, kind + ": no report")
        try check(seen.last?.entries["count"] == .int(Int64(sessionSize)) &&
          seen.last?.entries["offset"] == .int(Int64(sessionSize)),
          kind + ": the last report did not see the record: " + jsonify(.map(seen.last ?? VMap()), indent: 0))
      }
    }

    add("H22: a progress callback does not cut a put()'s body") { ref, _ in
      guard ref.entity == first, let write = slots().write.first else {
        return
      }
      let content = Data(repeating: 7, count: 70000)
      let file = tmpdir() + "/up.bin"
      try content.write(to: URL(fileURLWithPath: file))
      var sources: [(String, (ProjectNameSDK) throws -> BinarySourceBase)] = []
      if has("stream") {
        sources.append(("stream", { sdk in
          let parts = stride(from: 0, to: content.count, by: 7000).map { content.subdata(in: $0..<($0 + 7000)) }
          return try BinarySource.stream(sdk, parts, size: Int64(content.count))
        }))
      }
      if has("fs") {
        sources.append(("path", { sdk in try BinarySource.path(sdk, file) }))
      }
      for (kind, make) in sources {
        let s = Scripted { _, _, _ in jsonReply(200, "{}") }
        let sdk = at("http://api.test", nil, vm(("system", .map(vm(("fetch", .nat(s.fetch)))))))
        let (ent, h) = try handleOf(sdk, write)
        let calls = Tally()
        let progress: (VMap) -> Void = { _ in calls.add() }
        let got = try h.put(try make(sdk), nil, vm(("progress", .nat(progress))))
        try check(got === ent, kind + ": put() did not resolve to the entity")
        try check(s.sizes == [content.count], kind + ": bodies \(s.sizes)")
        try check(0 < calls.value, kind + ": no report")
      }
    }

    add("H35: send() lets the caller's stream go, whatever the end") { ref, _ in
      if !has("stream") {
        return
      }
      for status in [410, 413] {
        let s = SessionScript(ref.dialect)
        s.append = { s, _, _, _ in s.say(status, [], "{}") }
        let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
        let caller = callerStream(sessionSize)
        let source = try BinarySource.stream(opened.sdk, caller, size: Int64(sessionSize))
        try check(refused { _ = try sessionOf(opened.ent).send(source, nil, nil) } != nil, "\(status): it succeeded")
        try check(caller.streamStatus == .closed, "\(status): the caller's stream was kept")
      }
      let unread = SessionScript(ref.dialect)
      unread.read = { s in s.say(410, [], "{}") }
      let early = try scriptedOpen(ref, unread)
      let caller = callerStream(sessionSize)
      let err = refused {
        _ = try sessionOf(early.ent).send(try BinarySource.stream(early.sdk, caller, size: Int64(sessionSize)), nil, nil)
      }
      try check(code(err) == "binary_session_expired", code(err))
      try check(caller.streamStatus == .closed, "the unread stream was kept")

      let s = SessionScript(ref.dialect)
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))), 3000)
      let longer = callerStream(sessionSize)
      let sent = try sessionOf(opened.ent).send(try BinarySource.stream(opened.sdk, longer), vm(("size", .int(3000))), nil)
      try check(sent === opened.ent, "not the entity")
      try check(s.bytes.count == 3000, "held \(s.bytes.count)")
      try check(longer.streamStatus == .closed, "the longer stream was kept after the send")
    }

    add("H36: a resumed session refuses a source of another size") { ref, _ in
      let dropped = try droppedSession(ref, sessionContent(21))
      try check(dropped.token.entries["offset"] == .int(1000), "token offset")
      let s = dropped.s
      let again = try sessionOf(ref.make(at("http://api.test", nil,
        vm(("system", .map(vm(("fetch", .nat(s.fetch)))))))))
      let patches = s.patches
      let bigger = sessionContent(21) + sessionContent(21)
      var err = refused { _ = try sessionOf(try again.resume(dropped.token)).send(bigger, nil, nil) }
      try check(code(err) == "binary_resume_invalid", "bigger: " + code(err))
      err = refused {
        _ = try sessionOf(try again.resume(dropped.token)).send(sessionContent(21), vm(("size", .int(6000))), nil)
      }
      try check(code(err) == "binary_resume_invalid", "size option: " + code(err))
      try check(s.patches == patches, "appends \(s.patches - patches)")

      let fresh = SessionScript(ref.dialect)
      let freshOpened = try scriptedOpen(ref, fresh)
      err = refused { _ = try sessionOf(freshOpened.ent).send(sessionContent(21), vm(("size", .int(6000))), nil) }
      try check(code(err) == "binary_source_refused", "fresh: " + code(err))
      let told = SessionScript(ref.dialect)
      told.read = { s in s.say(200, [("upload-offset", "0"), ("upload-length", "6000")], s.record(0)) }
      let toldOpened = try scriptedOpen(ref, told)
      err = refused { _ = try sessionOf(toldOpened.ent).send(sessionContent(21), nil, nil) }
      try check(code(err) == "binary_source_refused", "told: " + code(err))
      try check(fresh.patches + told.patches == 0, "appends \(fresh.patches + told.patches)")
    }

    add("H36: a resumed session refuses a source of other content, and takes its own") { ref, _ in
      let dropped = try droppedSession(ref, sessionContent(22))
      let prefix = sessionContent(22).prefix(1000)
      try check(dropped.token.entries["sha256"] == .string(sha256Of(Data(prefix))), "token sha256")
      let s = dropped.s
      let again = try sessionOf(ref.make(at("http://api.test", sessionOpts(("chunk", .int(1000))),
        vm(("system", .map(vm(("fetch", .nat(s.fetch)))))))))
      let patches = s.patches
      let err = refused { _ = try sessionOf(try again.resume(dropped.token)).send(sessionContent(23), nil, nil) }
      try check(code(err) == "binary_resume_invalid", code(err))
      try check(s.patches == patches, "appends \(s.patches - patches)")
      let resumed = try again.resume(dropped.token)
      try check(try sessionOf(resumed).send(sessionContent(22), nil, nil) === resumed, "not the entity")
      try check(s.bytes == sessionContent(22), "held \(s.bytes.count)")
      try check(try sessionOf(resumed).token().entries["sha256"] == .string(sha256Of(sessionContent(22))),
        "the token does not bind the whole file")
    }

    add("H39: a token naming credentials, another scheme or an unlisted origin is refused") { ref, _ in
      func token(_ extra: (String, Value)) -> VMap {
        let made = vm(("binary$", .string("session")), ("entity", .string(ref.entity)),
          ("dialect", .string(ref.dialect)), ("match", .map(vm(("id", .string("s1"))))), ("offset", .int(0)),
          ("size", .int(10)))
        made.entries[extra.0] = extra.1
        return made
      }
      let session = try sessionOf(ref.make(at("http://api.test", vm(("hosts", .list([.string("cdn.test")]))))))
      let refusedTokens: [(String, Value)] = [
        ("url", .string("http://user:pw@api.test/upload/s1")),
        ("url", .string("ftp://api.test/upload/s1")),
        ("url", .string("ftp://cdn.test/upload/s1")),
        ("url", .string("javascript:alert(1)")),
        ("url", .string("http://elsewhere.test/upload/s1")),
        ("offset", .int(11)),
        ("sha256", .string("not a digest")),
      ]
      for extra in refusedTokens {
        let err = refused { _ = try session.resume(token(extra)) }
        try check(code(err) == "binary_resume_invalid", extra.0 + " " + jsonify(extra.1, indent: 0) + ": " + code(err))
      }
      for url in ["http://api.test/upload/s1", "https://cdn.test/upload/s1"] {
        let resumed = try sessionOf(try session.resume(token(("url", .string(url)))))
        try check(try resumed.token().entries["url"] == .string(url), url)
      }
    }

    add("H39: a session whose Location is a query alone keeps the path of its create") { ref, _ in
      let s = SessionScript(ref.dialect)
      s.location = "?upload_id=s1"
      let opened = try scriptedOpen(ref, s)
      let url = gp(try sessionOf(opened.ent).token(), "url").asString ?? ""
      try check(url == s.asked.components(separatedBy: "?")[0] + "?upload_id=s1", "\(url), asked at \(s.asked)")
    }

    add("H39: resume() makes the token's URL and record a secret of the client") { ref, _ in
      let sdk = at("http://api.test")
      let url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
      let id = "CAPID-o9i8u7y6t5"
      _ = try sessionOf(ref.make(sdk)).resume(vm(("binary$", .string("session")), ("entity", .string(ref.entity)),
        ("dialect", .string(ref.dialect)), ("match", .map(vm(("id", .string(id))))), ("offset", .int(0)),
        ("url", .string(url))))
      let seen = masked(sdk, ("url", .string(url)), ("id", .string(id)))
      try check(!seen.contains("CAPSIG") && !seen.contains(id), seen)
    }

    add("H39: an append limit below the floor is refused; a limit of zero is none") { ref, _ in
      if ref.dialect != "ietf" {
        return
      }
      for (limit, appends) in [("500", 0), ("0", 5)] {
        let s = SessionScript(ref.dialect)
        s.read = { s in
          s.say(200, [("upload-offset", String(s.bytes.count)), ("upload-limit", "max-append-size=" + limit)] +
            s.done(s.complete), s.record(s.bytes.count))
        }
        let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(1000))))
        if limit == "500" {
          let err = try conflicted({ _ = try sessionOf(opened.ent).send(sessionContent(24), nil, nil) }, "limit")
          try check(err.message.contains("500"), err.message)
        } else {
          _ = try sessionOf(opened.ent).send(sessionContent(24), nil, nil)
        }
        try check(s.patches == appends, "max-append-size=" + limit + ": appends \(s.patches)")
      }
    }

    add("a chunk option of 0 takes the default chunk") { ref, _ in
      let s = SessionScript(ref.dialect)
      let opened = try scriptedOpen(ref, s, sessionOpts(("chunk", .int(0))))
      _ = try sessionOf(opened.ent).send(sessionContent(25), nil, nil)
      try check(s.patches == 1, "appends \(s.patches)")
      try check(s.bytes == sessionContent(25), "held \(s.bytes.count)")
    }

    add("a source in a field the operation does not declare binary is refused, unsent") { ref, _ in
      let s = SessionScript(ref.dialect)
      let sdk = at("http://api.test", nil, vm(("system", .map(vm(("fetch", .nat(s.fetch)))))))
      let err = refused {
        _ = try ref.make(sdk).create(vm(("size", .int(5)), ("note", .nat(BinarySource.bytes("x")))), nil)
      }
      try check(code(err) == "binary_source_refused", code(err))
      try check(s.size == 0, "the create was sent")
    }

    add("a source that changes, says more than it has, or is spent is refused") { ref, _ in
      guard ref.entity == first, let write = slots().write.first else {
        return
      }
      if has("stream") {
        let more = Scripted { _, _, _ in jsonReply(200, "{}") }
        let sdk = at("http://api.test", nil, vm(("system", .map(vm(("fetch", .nat(more.fetch)))))))
        let over = try BinarySource.stream(sdk, [Data(count: 4000)], size: 3000)
        let err = refused { _ = try handleOf(sdk, write).h.put(over, nil, nil) }
        try check(code(err) == "binary_source_refused", code(err))
        try check(err?.message.contains("more than the 3000 bytes") == true, err?.message ?? "none")

        let twice = Scripted { _, _, _ in jsonReply(200, "{}") }
        let again = at("http://api.test", nil, vm(("system", .map(vm(("fetch", .nat(twice.fetch)))))))
        let once = try BinarySource.stream(again, [Data(count: 100)], size: 100)
        _ = try handleOf(again, write).h.put(once, nil, nil)
        let spent = refused { _ = try handleOf(again, write).h.put(once, nil, nil) }
        try check(code(spent) == "binary_source_spent", code(spent))
        try check(twice.sizes == [100], "bodies \(twice.sizes)")
      }
      if has("fs") {
        let s = Scripted { _, _, _ in jsonReply(200, "{}") }
        let sdk = at("http://api.test", nil, vm(("system", .map(vm(("fetch", .nat(s.fetch)))))))
        let file = tmpdir() + "/grows.bin"
        try Data(repeating: 1, count: 3000).write(to: URL(fileURLWithPath: file))
        let named = try BinarySource.path(sdk, file)
        guard let grow = FileHandle(forWritingAtPath: file) else {
          throw Failed(description: "the file cannot be opened to grow")
        }
        grow.seekToEndOfFile()
        grow.write(Data(repeating: 2, count: 10))
        grow.closeFile()
        let err = refused { _ = try handleOf(sdk, write).h.put(named, nil, nil) }
        try check(code(err) == "binary_source_refused", code(err))
        try check(err?.message.contains("changed size") == true, err?.message ?? "none")
      }
    }

    return out
  }

  // Every case for each session entity; a case that is one dialect's only
  // returns at once on the other's, and still counts as run. Without the
  // dialect's plugin only the case that names it runs.
  static func sessionRun(_ found: [SessionRef]) -> [String] {
    let net = Server()
    let other = Server()
    defer {
      net.stop()
      other.stop()
    }
    var paths: [String: String] = [:]
    for ref in found {
      paths[ref.path] = ref.dialect
    }
    net.sessions(paths, other.base)
    var ran = 0
    var failures: [String] = []
    for ref in found {
      for kase in sessionCases() {
        let named = kase.name.hasPrefix("send() names")
        if named == has(pluginOf(ref)) || (kase.name == heldArguments && sessionArgs(ref).isEmpty) {
          continue
        }
        ran += 1
        net.sessionReset()
        let label = ref.entity + " (" + ref.dialect + "): " + kase.name
        do {
          try kase.run(ref, net)
          print("ok " + label)
        } catch {
          failures.append(label + ": " + errMessage(error))
        }
      }
    }
    print("binary: session ran \(ran) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }
    return failures
  }

  // Each block prints its counted line; a block left out prints it at zero.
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
    print(label + " \(cases.count) case(s), \(failures.count) failed")
    for failure in failures {
      print("FAILED " + failure)
    }
    return failures
  }

  func testTheHardeningRulesHold() throws {
    try BinaryTest.skipWithoutSlot("hardening ")
    try BinaryTest.lacking("hardening ", BinaryTest.noSlotAtAll())
    let cases = BinaryTest.hardening()
    let failures = BinaryTest.counted("binary: hardening ran", cases)
    XCTAssertTrue(0 < cases.count, "no binary slot to harden")
    XCTAssertEqual(failures, [])
  }

  func testTheTransportHoldsATransfer() throws {
    try BinaryTest.skipWithoutSlot("transport ")
    try BinaryTest.lacking("transport ", BinaryTest.noSlotAtAll())
    let cases = BinaryTest.transport()
    let failures = BinaryTest.counted("binary: transport ran", cases)
    XCTAssertTrue(0 < cases.count, "no binary slot to send over the wire")
    XCTAssertEqual(failures, [])
  }

  func testAHandleSendsWhatTheMatchHolds() throws {
    try BinaryTest.skipWithoutSlot("arguments ")
    let found = BinaryTest.slots()
    let cases = (found.read + found.write).flatMap { BinaryTest.argumentCases($0) }
    let none = "this SDK declares no binary slot that takes an argument outside its path"
    try BinaryTest.lacking("arguments ", cases.isEmpty ? none : nil)
    XCTAssertEqual(BinaryTest.counted("binary: arguments ran", cases), [])
  }

  func testUploadSessions() throws {
    try BinaryTest.skipWithoutSlot("session ")
    let found = BinaryTest.sessionRefs()
    let none: String? = found.isEmpty ? "this SDK declares no upload session" : nil
    try BinaryTest.lacking("session ", none)
    XCTAssertEqual(BinaryTest.sessionRun(found), [])
  }
}
