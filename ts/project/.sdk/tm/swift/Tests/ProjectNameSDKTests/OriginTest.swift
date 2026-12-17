// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import Foundation
import XCTest

@testable import ProjectNameSdk

private let KEY = "APIKEY-canary-k4f8w2"
private let BEARER = "BEARER-canary-b7d2x5"
private let OPT = "OPTION-canary-o5h3j7"
private let COOKIE = "COOKIE-canary-c2m8l6"
private let STATED = "STATED-canary-l1k5m3"

struct OriginArrival {
  let host: String
  let method: String
  let path: String
  let headers: [String: String]
  let body: String
}

// A listener on 127.0.0.1 that keeps each request as it arrived and answers
// it with the status, and the location, `answer` gives.
final class OriginListener {
  let port: Int
  private let fd: Int32
  private let lock = NSLock()
  private var arrived: [OriginArrival] = []

  init(_ answer: @escaping (OriginArrival) -> (Int, String?)) {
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
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
    }
    listen(fd, 16)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    self.fd = fd
    port = Int(UInt16(bigEndian: addr.sin_port))
    Thread.detachNewThread { [self] in
      while true {
        let conn = accept(fd, nil, nil)
        if conn < 0 {
          return
        }
        #if !os(Linux)
        var one: Int32 = 1
        setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        if let arrival = OriginListener.receive(conn) {
          lock.lock()
          arrived.append(arrival)
          lock.unlock()
          let (status, location) = answer(arrival)
          let body = location != nil || "HEAD" == arrival.method ? "" : "{}"
          OriginListener.transmit(conn, "HTTP/1.1 \(status) X\r\n"
            + (location.map { "Location: \($0)\r\n" } ?? "")
            + "Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n" + body)
        }
        close(conn)
      }
    }
  }

  var seen: [OriginArrival] {
    lock.lock()
    defer { lock.unlock() }
    return arrived
  }

  func clear() {
    lock.lock()
    arrived = []
    lock.unlock()
  }

  func stop() {
    #if os(Linux)
    shutdown(fd, Int32(SHUT_RDWR))
    #else
    shutdown(fd, SHUT_RDWR)
    #endif
    close(fd)
  }

  private static func transmit(_ conn: Int32, _ text: String) {
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { raw -> Int in
      #if os(Linux)
      return send(conn, raw.baseAddress, raw.count, Int32(MSG_NOSIGNAL))
      #else
      return send(conn, raw.baseAddress, raw.count, 0)
      #endif
    }
  }

  // The head, then a body of its stated length or in chunks.
  private static func receive(_ conn: Int32) -> OriginArrival? {
    var data: [UInt8] = []
    var buf = [UInt8](repeating: 0, count: 65536)
    func fill() -> Bool {
      let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
      if got <= 0 {
        return false
      }
      data.append(contentsOf: buf[0..<got])
      return true
    }
    var end: Int? = nil
    while nil == end {
      if !fill() {
        return nil
      }
      end = find(data, [13, 10, 13, 10], 0)
    }
    let head = String(decoding: data[0..<end!], as: UTF8.self).components(separatedBy: "\r\n")
    let first = head[0].split(separator: " ")
    var headers: [String: String] = [:]
    for line in head.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[name] = headers[name].map { $0 + ", " + value } ?? value
    }
    if "100-continue" == headers["expect"]?.lowercased() {
      transmit(conn, "HTTP/1.1 100 Continue\r\n\r\n")
    }
    let start = end! + 4
    var body: [UInt8] = []
    if let length = headers["content-length"].flatMap({ Int($0) }) {
      while data.count - start < length && fill() {}
      body = Array(data[start..<min(data.count, start + length)])
    } else if true == headers["transfer-encoding"]?.lowercased().contains("chunked") {
      while true {
        if let whole = dechunk(Array(data[start...])) {
          body = whole
          break
        }
        if !fill() {
          break
        }
      }
    }
    let target = 1 < first.count ? String(first[1]) : ""
    return OriginArrival(host: headers["host"] ?? "", method: first.first.map(String.init) ?? "",
      path: String(target.prefix { $0 != "?" }), headers: headers,
      body: String(decoding: body, as: UTF8.self))
  }

  private static func find(_ data: [UInt8], _ what: [UInt8], _ from: Int) -> Int? {
    guard what.count <= data.count - from else { return nil }
    for i in from...(data.count - what.count) where Array(data[i..<i + what.count]) == what {
      return i
    }
    return nil
  }

  // A chunked body, or nil until all of it has arrived.
  private static func dechunk(_ data: [UInt8]) -> [UInt8]? {
    var out: [UInt8] = []
    var at = 0
    while true {
      guard let eol = find(data, [13, 10], at) else { return nil }
      let line = String(decoding: data[at..<eol], as: UTF8.self)
      guard let size = Int(line.split(separator: ";").first.map(String.init) ?? "", radix: 16) else {
        return nil
      }
      at = eol + 2
      if 0 == size {
        return nil == find(data, [13, 10], at) ? nil : out
      }
      guard at + size + 2 <= data.count else { return nil }
      out += data[at..<at + size]
      at += size + 2
    }
  }
}

// The URLs a recording system.fetch was asked for.
final class OriginSent {
  private let lock = NSLock()
  private var urls: [String] = []

  func add(_ url: String) {
    lock.lock()
    urls.append(url)
    lock.unlock()
  }

  var all: [String] {
    lock.lock()
    defer { lock.unlock() }
    return urls
  }
}

final class OriginTest: XCTestCase {
  private static var api: OriginListener!
  private static var other: OriginListener!
  private static var apibase = ""
  // One listener, reached by two names: a declared server, and another host.
  private static var declared = ""
  private static var otherhost = ""

  override class func setUp() {
    super.setUp()
    let away = OriginListener { arrival in
      switch arrival.path {
      case "/hop": return (302, OriginTest.otherhost + "/landed")
      case "/hop-same": return (302, "/landed")
      case "/denied": return (403, nil)
      default: return (200, nil)
      }
    }
    declared = "http://127.0.0.1:\(away.port)"
    otherhost = "http://localhost:\(away.port)"
    let home = OriginListener { arrival in
      switch arrival.path {
      case "/up": return (307, OriginTest.declared + "/landed")
      case "/up-other": return (307, OriginTest.otherhost + "/landed")
      default: return (200, nil)
      }
    }
    apibase = "http://127.0.0.1:\(home.port)"
    other = away
    api = home
  }

  override class func tearDown() {
    api?.stop()
    other?.stop()
    super.tearDown()
  }

  override func setUp() {
    super.setUp()
    OriginTest.api.clear()
    OriginTest.other.clear()
  }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  private func liveClient(_ extra: [(String, Value)] = []) -> ProjectNameSDK {
    let opts = vm(("base", .string(OriginTest.apibase)), ("apikey", .string(KEY)),
      ("headers", .map(vm(("x-opt", .string(OPT)), ("cookie", .string("sid=" + COOKIE))))))
    for (k, v) in extra {
      opts.entries[k] = v
    }
    return ProjectNameSDK(SdkRunner.atPath(SdkRunner.keyed(opts) ?? SdkRunner.signed(opts)))
  }

  private func contextOf(_ client: ProjectNameSDK, _ point: VMap? = nil) -> Context {
    var ctxmap: [String: Any?] = ["opname": "load"]
    if let point = point {
      ctxmap["point"] = point
    }
    return client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

  private func status(_ res: Value) -> Int {
    gp(res, "status").asInt.map { Int($0) } ?? -1
  }

  private func stated() -> VMap {
    vm(("Content-Type", .string("application/octet-stream")), ("Range", .string("bytes=0-9")))
  }

  private func servers(_ urls: String...) -> VMap {
    vm(("servers", .list(urls.map { .map(vm(("url", .string($0)))) })))
  }

  private func refused(_ run: () throws -> Value, file: StaticString = #filePath,
                       line: UInt = #line) -> ProjectNameError? {
    do {
      _ = try run()
      XCTFail("expected a refusal", file: file, line: line)
    } catch let err as ProjectNameError {
      return err
    } catch {
      XCTFail("expected a refusal, got \(error)", file: file, line: line)
    }
    return nil
  }

  // --- apiOrigin -------------------------------------------------------------

  func testTheBaseAServerThePointDeclaresAndALinksOriginAreTheApis() {
    let client = ProjectNameSDK.testSDK(nil, SdkRunner.atPath(
      vm(("base", .string("https://api.example.test/v1")))))
    let none = contextOf(client)
    for url in ["https://api.example.test/v2/x", "https://API.example.test",
                "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d"] {
      XCTAssertTrue(apiOrigin(none, url), url)
    }

    let point = servers("https://upload.example.test/api/2.0", "https://{region}.example.test")
    XCTAssertTrue(apiOrigin(contextOf(client, point), "https://upload.example.test/v1/x"))

    let link: Value = .map(vm(("origins", .list([.string("https://files.example.test")]))))
    XCTAssertTrue(apiOrigin(none, "https://files.example.test/a/b", link))
  }

  func testAnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot() {
    let client = ProjectNameSDK.testSDK(nil, SdkRunner.atPath(
      vm(("base", .string("https://api.example.test/v1")))))
    let none = contextOf(client)
    let urls: [String?] = ["http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
      "https://upload.example.test/v1/x", "https://example.test/v1",
      "https://api.example.test.evil.test/v1", "https://user:pw@api.example.test.evil.test/",
      "//api.example.test/x", "/v1/x", "v1/x", "", "not a url", "file:///etc/passwd", nil]
    for url in urls {
      XCTAssertFalse(apiOrigin(none, url), url ?? "nil")
    }

    let pointed = contextOf(client, servers("https://upload.example.test/api/2.0",
      "https://{region}.example.test"))
    XCTAssertFalse(apiOrigin(contextOf(client, servers()), "https://upload.example.test/v1/x"),
      "another point's server")
    XCTAssertFalse(apiOrigin(pointed, "http://upload.example.test/v1/x"))
    XCTAssertFalse(apiOrigin(pointed, "https://eu.example.test/x"),
      "a server still naming a variable")

    XCTAssertFalse(apiOrigin(none, "https://files.example.test/a", .map(vm(("origins", .list([]))))))
    XCTAssertFalse(apiOrigin(none, "https://files.example.test:444/a",
      .map(vm(("origins", .list([.string("https://files.example.test")]))))))

    let local = ProjectNameSDK.testSDK(nil, SdkRunner.atPath(
      vm(("base", .string(OriginTest.declared)))))
    XCTAssertTrue(apiOrigin(contextOf(local), OriginTest.declared + "/x"))
    XCTAssertFalse(apiOrigin(contextOf(local), OriginTest.otherhost + "/x"),
      "127.0.0.1 and localhost are two origins")
  }

  // --- the bare request -------------------------------------------------------

  func testABareRequestToAnotherOriginIsSentNothingOfTheClients() throws {
    let client = liveClient()
    let ctx = contextOf(client)

    // The control: the API is sent the options' header and cookie, and the
    // credential where this SDK places one.
    let prepared = try client.prepare(vm(("path", .string("/ok"))))
    var canaries = [KEY, OPT, COOKIE]
    for (_, value) in gp(prepared, "headers").asMap?.entries ?? [:] {
      if let text = value.asString, ctx.utility!.cleanSecret(ctx, "x-probe", value) {
        canaries.append(text)
      }
    }
    XCTAssertEqual(200, status(try ctx.utility!.fetcher(ctx, gp(prepared, "url").asString ?? "",
      prepared)))
    let control = OriginTest.api.seen.first
    XCTAssertEqual(OPT, control?.headers["x-opt"])
    XCTAssertTrue((control?.headers["cookie"] ?? "").contains(COOKIE))
    for canary in canaries.dropFirst(3) {
      XCTAssertTrue(control?.headers.values.contains(canary) == true, "the API was not sent " + canary)
    }

    for method in ["GET", "HEAD", "PUT"] {
      let spec = vm(("method", .string(method)), ("headers", .map(stated())))
      if "PUT" == method {
        spec.entries["body"] = .string("BYTES")
      }
      XCTAssertEqual(403, status(try bareRequest(ctx, OriginTest.declared + "/denied", spec)), method)
    }

    let away = OriginTest.other.seen
    XCTAssertEqual(3, away.count)
    for a in away {
      XCTAssertEqual("application/octet-stream", a.headers["content-type"], a.method)
      XCTAssertEqual("bytes=0-9", a.headers["range"], a.method)
      XCTAssertNotEqual("PROJECTUSERAGENT", a.headers["user-agent"], a.method)
      for name in ["authorization", "cookie", "x-opt", "x-api-key"] {
        XCTAssertNil(a.headers[name], a.method + " " + name)
      }
      for canary in canaries {
        XCTAssertFalse("\(a.headers)".contains(canary) || a.path.contains(canary),
          a.method + " carries " + canary)
      }
    }
  }

  func testACredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn() throws {
    let ctx = contextOf(liveClient([("auth", .null)]))
    XCTAssertFalse(ctx.utility!.cleanSecret(ctx, "x-note", .string("Token " + STATED)))

    XCTAssertEqual(200, status(try bareRequest(ctx, OriginTest.declared + "/landed", vm(
      ("method", .string("GET")),
      ("headers", .map(vm(("authorization", .string("Token " + STATED)),
                          ("x-amz-meta-note", .string("kept")))))))))
    let a = OriginTest.other.seen.first
    XCTAssertEqual("Token " + STATED, a?.headers["authorization"])
    XCTAssertEqual("kept", a?.headers["x-amz-meta-note"])

    XCTAssertTrue(ctx.utility!.cleanSecret(ctx, "x-note", .string("Token " + STATED)))
    XCTAssertFalse(stringify(ctx.utility!.clean(ctx, .map(vm(("note", .string("the token is " + STATED))))))
      .contains(STATED))
  }

  func testARedirectedBareRequestKeepsItsCredentialOnItsOwnOrigin() throws {
    let ctx = contextOf(liveClient([("auth", .null)]))
    for path in ["/hop-same", "/hop"] {
      XCTAssertEqual(200, status(try bareRequest(ctx, OriginTest.declared + path, vm(
        ("method", .string("GET")),
        ("headers", .map(vm(("authorization", .string("Token " + STATED)))))))), path)
    }
    var seen: [String] = []
    for a in OriginTest.other.seen {
      seen.append(a.host + a.path + " " + (a.headers["authorization"] ?? "-"))
      XCTAssertNotEqual("PROJECTUSERAGENT", a.headers["user-agent"], a.path)
    }
    let one = String(OriginTest.declared.dropFirst(7))
    let two = String(OriginTest.otherhost.dropFirst(7))
    XCTAssertEqual([one + "/hop-same Token " + STATED, one + "/landed Token " + STATED,
                    one + "/hop Token " + STATED, two + "/landed -"], seen)
  }

  func testAStreamBodyReachesAnotherOriginWithItsBytes() throws {
    let ctx = contextOf(liveClient([("auth", .null)]))
    var chunks = [Data("STREAMED-".utf8), Data("BYTES".utf8)]
    let reader: () throws -> Data? = { chunks.isEmpty ? nil : chunks.removeFirst() }
    XCTAssertEqual(200, status(try bareRequest(ctx, OriginTest.declared + "/landed", vm(
      ("method", .string("PUT")),
      ("headers", .map(vm(("content-type", .string("application/octet-stream"))))),
      ("body", .nat(reader))))))
    XCTAssertEqual(1, OriginTest.other.seen.count)
    XCTAssertNotEqual("PROJECTUSERAGENT", OriginTest.other.seen.first?.headers["user-agent"])
    XCTAssertEqual("STREAMED-BYTES", OriginTest.other.seen.first?.body)
  }

  // A test-only wrapper beneath every feature, through options.utility: it
  // changes what reaches the base transport, which a recording system.fetch
  // stands in for the network beneath.
  private func wrapped(_ change: @escaping (VMap) -> VMap, _ sent: OriginSent) -> ProjectNameSDK {
    let recorder: SystemFetch = { url, _ in
      sent.add(url)
      let payload: Value = .map(VMap())
      return .map(vm(("status", .int(200)), ("statusText", .string("OK")),
        ("headers", .map(vm(("content-type", .string("application/json"))))),
        ("json", .nat({ () -> Value in payload } as NativeCall0))))
    }
    let wrapper: FetcherFunc = { ctx, url, def in try fetcherUtil(ctx, url, change(def)) }
    return ProjectNameSDK(SdkRunner.atPath(vm(("base", .string(OriginTest.apibase)),
      ("apikey", .string(KEY)), ("auth", .null), ("system", .map(vm(("fetch", .nat(recorder))))),
      ("utility", .map(vm(("fetcher", .nat(wrapper))))))))
  }

  private func headed(_ def: VMap, _ headers: Value) -> VMap {
    let out = VMap(def.entries)
    out.entries["headers"] = headers
    return out
  }

  private func plus(_ def: VMap, _ name: String, _ value: Value) -> VMap {
    let headers = VMap(gp(def, "headers").asMap?.entries ?? [:])
    headers.entries[name] = value
    return headed(def, .map(headers))
  }

  func testAWrapperThatAddsChangesOrRespellsAHeaderFailsABareRequest() throws {
    let changes: [(String, (VMap) -> VMap)] = [
      ("x-added", { self.plus($0, "x-added", .string("added-value")) }),
      ("x-added ", { def in
        gp(def, "headers").asMap?.entries["X-Added"] = .string("added-value")
        return def
      }),
      ("range", { self.plus($0, "range", .string("bytes=0-99999")) }),
      ("range ", { self.plus($0, "range", .null) }),
      ("authorization", { self.plus($0, "Authorization", .string("Bearer " + BEARER)) }),
    ]

    for (label, change) in changes {
      let name = label.trimmingCharacters(in: .whitespaces)
      let sent = OriginSent()
      let ctx = contextOf(wrapped(change, sent))
      for method in ["GET", "HEAD", "PUT"] {
        let headers = stated()
        headers.entries["authorization"] = .string("Token " + STATED)
        let spec = vm(("method", .string(method)), ("headers", .map(headers)))
        if "PUT" == method {
          spec.entries["body"] = .string("BYTES")
        }
        let err = refused { try bareRequest(ctx, OriginTest.declared + "/landed", spec) }
        XCTAssertEqual("binary_link_refused", err?.code, label + method)
        let message = err?.message ?? ""
        XCTAssertTrue(message.contains(name), message)
        for value in ["added-value", "99999", BEARER, STATED] {
          XCTAssertFalse(message.contains(value), message)
        }
      }
      XCTAssertEqual([], sent.all, label + ": a refused request was sent")

      _ = try ctx.utility!.fetcher(ctx, OriginTest.apibase + "/ok", vm(("method", .string("GET")),
        ("headers", .map(vm(("x-opt", .string(OPT)))))))
      XCTAssertEqual([OriginTest.apibase + "/ok"], sent.all, label + ": the API request")
    }
  }

  func testHeadersHandedOnInAnotherCarrierAreReadOrRefused() {
    let bearer = "Bearer " + BEARER
    let carriers: [(String, (VMap) -> Value)] = [
      ("a map in another order", { headers in
        let out = VMap()
        for (k, v) in headers.entries.reversed() {
          out.entries[k] = v
        }
        out.entries["authorization"] = .string(bearer)
        return .map(out)
      }),
      ("a list of pairs", { _ in .list([.list([.string("authorization"), .string(bearer)])]) }),
      ("text", { _ in .string("authorization: " + bearer) }),
      ("a dictionary of text", { _ in .nat(["authorization": bearer]) }),
      ("a value that is not text", { headers in
        let out = VMap(headers.entries)
        out.entries["authorization"] = .list([.string(bearer)])
        return .map(out)
      }),
      ("a number", { headers in
        let out = VMap(headers.entries)
        out.entries["x-count"] = .int(5)
        return .map(out)
      }),
    ]

    for (label, carrier) in carriers {
      let sent = OriginSent()
      let client = wrapped({ def in self.headed(def, carrier(gp(def, "headers").asMap ?? VMap())) }, sent)
      let err = refused {
        try bareRequest(contextOf(client), OriginTest.declared + "/landed",
          vm(("method", .string("GET")), ("headers", .map(stated()))))
      }
      XCTAssertEqual("binary_link_refused", err?.code, label)
      let message = err?.message ?? ""
      XCTAssertFalse(message.contains(BEARER), message)
      XCTAssertTrue(message.contains("authorization") || message.contains("cannot be read"),
        label + ": " + message)
      XCTAssertEqual([], sent.all, label + ": a refused request was sent")
    }
  }

  // --- the redirect loop ------------------------------------------------------

  private func apiHeaders() -> VMap {
    vm(("authorization", .string("Bearer " + BEARER)), ("x-api-key", .string(KEY)),
       ("cookie", .string("sid=" + COOKIE)), ("x-opt", .string(OPT)))
  }

  func testAHopToTheServerThePointDeclaresKeepsTheCredential() throws {
    let ctx = contextOf(liveClient([("auth", .null)]), servers(OriginTest.declared + "/api/2.0"))
    XCTAssertEqual(200, status(try ctx.utility!.fetcher(ctx, OriginTest.apibase + "/up",
      vm(("method", .string("GET")), ("headers", .map(apiHeaders()))))))
    let landed = OriginTest.other.seen
    XCTAssertEqual(1, landed.count)
    XCTAssertEqual(String(OriginTest.declared.dropFirst(7)), landed.first?.host)
    XCTAssertEqual("Bearer " + BEARER, landed.first?.headers["authorization"])
    XCTAssertEqual(KEY, landed.first?.headers["x-api-key"])
    XCTAssertEqual("sid=" + COOKIE, landed.first?.headers["cookie"])
    XCTAssertEqual(OPT, landed.first?.headers["x-opt"])
  }

  func testTheSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone() throws {
    let point = servers(OriginTest.declared + "/api/2.0")
    let cases: [(String, VMap?)] = [("/up-other", point), ("/up", VMap()), ("/up", nil)]
    for (path, declares) in cases {
      OriginTest.other.clear()
      let ctx = contextOf(liveClient([("auth", .null)]), declares)
      XCTAssertEqual(200, status(try ctx.utility!.fetcher(ctx, OriginTest.apibase + path,
        vm(("method", .string("GET")), ("headers", .map(apiHeaders()))))), path)
      let landed = OriginTest.other.seen
      XCTAssertEqual(1, landed.count, path)
      for name in ["authorization", "x-api-key", "cookie"] {
        XCTAssertNil(landed.first?.headers[name], path + ": " + name)
      }
      XCTAssertEqual(OPT, landed.first?.headers["x-opt"], path)
    }
  }
}
