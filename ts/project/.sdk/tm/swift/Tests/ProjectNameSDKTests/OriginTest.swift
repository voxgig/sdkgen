// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest

@testable import ProjectNameSdk

private let KEY = "APIKEY-canary-k4f8w2"
private let BEARER = "BEARER-canary-b7d2x5"
private let OPT = "OPTION-canary-o5h3j7"
private let COOKIE = "COOKIE-canary-c2m8l6"
private let STATED = "STATED-canary-l1k5m3"
private let SECRET = "SECRET-canary-s9p4v1"
private let CAPSIG = "CAPSIG-p9o8i7u6y5"
private let CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
private let CAPTOKEN = "captok-7"
// As a store signs a download, plain values beside the secret ones.
private let SIGNED = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential="
  + CAPKEY.replacingOccurrences(of: "/", with: "%2F")
  + "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" + CAPTOKEN
  + "&X-Amz-Signature=" + CAPSIG + "&response-content-type=application%2Foctet-stream"
  + "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"
// Under a name no scheme places its credential in.
private let CRUMB = "origin-probe=" + COOKIE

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
            + (401 == status ? "WWW-Authenticate: Basic realm=\"origin\"\r\n" : "")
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
      case "/hop-locked": return (302, OriginTest.otherhost + "/locked")
      case "/locked": return (401, nil)
      case "/denied": return (403, nil)
      default: return (200, nil)
      }
    }
    declared = "http://127.0.0.1:\(away.port)"
    otherhost = "http://localhost:\(away.port)"
    // An operation's path is the SDK's own, so a call names its redirect in a header.
    let home = OriginListener { arrival in
      let route = arrival.headers["x-origin-route"] ?? ""
      if "/up" == arrival.path || "declared" == route {
        return (307, OriginTest.declared + "/landed")
      }
      if "/up-other" == arrival.path || "elsewhere" == route {
        return (307, OriginTest.otherhost + "/landed")
      }
      if ["/signed", "/created"].contains(arrival.path) {
        return ("/signed" == arrival.path ? 307 : 201, OriginTest.otherhost + SIGNED)
      }
      return ("/denied" == arrival.path ? 403 : 200, nil)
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

  private static func sdk(_ opts: VMap) throws -> ProjectNameSDK {
    try ProjectNameSDK(SdkRunner.atPath(SdkRunner.keyed(opts) ?? SdkRunner.signed(opts)))
  }

  // Whether this SDK's credential is itself a header named Cookie, which the
  // API is then sent in place of the options'.
  private func replaced() -> Bool {
    let opts = SdkRunner.keyed(SdkRunner.credential(.string(KEY), .string(SECRET)))
    let auth = gp(opts.flatMap { SdkRunner.schemeOf($0) } ?? .noval, "auth")
    return !["query", "cookie"].contains(gp(auth, "in").asString ?? "")
      && "cookie" == gp(auth, "name").asString?.lowercased()
  }

  private func authOff() -> (String, Value) {
    ("auth", .map(vm(("active", .bool(false)))))
  }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  private func client(_ extra: [(String, Value)] = []) throws -> ProjectNameSDK {
    let opts = SdkRunner.credential(.string(KEY), .string(SECRET))
    opts.entries["base"] = .string(OriginTest.apibase)
    opts.entries["headers"] = .map(vm(("x-opt", .string(OPT)), ("cookie", .string(CRUMB))))
    for (k, v) in extra {
      opts.entries[k] = v
    }
    return try OriginTest.sdk(opts)
  }

  private func contextOf(_ client: ProjectNameSDK, _ point: VMap? = nil) -> Context {
    var ctxmap: [String: Any?] = ["opname": "load"]
    if let point = point {
      ctxmap["point"] = point
    }
    return client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

  // What the client masks in every call.
  private func kept(_ client: ProjectNameSDK) -> [String] {
    client.getRootCtx().cleancfg!.values
  }

  private func status(_ res: Value) -> Int {
    gp(res, "status").asInt.map { Int($0) } ?? -1
  }

  private func message(_ res: VMap) -> String {
    (res.entries["err"]?.asNative as? ProjectNameError)?.message ?? ""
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

  private func sent() -> Int {
    OriginTest.api.seen.count + OriginTest.other.seen.count
  }

  // --- apiOrigin -------------------------------------------------------------

  func testTheBaseAServerThePointDeclaresAndALinksOriginAreTheApis() throws {
    let client = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(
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

  func testAnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot() throws {
    let client = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(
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

    let local = try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(
      vm(("base", .string(OriginTest.declared)))))
    XCTAssertTrue(apiOrigin(contextOf(local), OriginTest.declared + "/x"))
    XCTAssertFalse(apiOrigin(contextOf(local), OriginTest.otherhost + "/x"),
      "127.0.0.1 and localhost are two origins")
  }

  // --- the bare request -------------------------------------------------------

  func testABareRequestToAnotherOriginIsSentNothingOfTheClients() throws {
    let client = try self.client()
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
    XCTAssertTrue(replaced() || (control?.headers["cookie"] ?? "").contains(CRUMB))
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
    let ctx = contextOf(try client([authOff()]))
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

  func testACredentialTheLinkStatesEndsWithItsCall() throws {
    let client = try self.client([authOff()])
    let kept = self.kept(client)
    let ctx = contextOf(client)
    XCTAssertEqual(200, status(try bareRequest(ctx, OriginTest.declared + "/landed", vm(
      ("method", .string("GET")),
      ("headers", .map(vm(("authorization", .string("Token " + STATED)))))))))
    XCTAssertTrue(ctx.utility!.cleanSecret(ctx, "x-note", .string("Token " + STATED)))
    XCTAssertFalse(ctx.utility!.cleanSecret(contextOf(client), "x-note", .string("Token " + STATED)),
      "a later call masks it")
    XCTAssertEqual(kept, self.kept(client), "the client keeps it")
  }

  func testARedirectedBareRequestKeepsItsCredentialOnItsOwnOrigin() throws {
    let ctx = contextOf(try client([authOff()]))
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

  // Apple's URLSession answers a challenge from the shared store. Elsewhere no
  // stored credential matches one, so the configuration is read as well.
  func testABareRequestIsSentNoCredentialTheMachineStores() throws {
    XCTAssertNil(cookielessConfiguration(bare: true).urlCredentialStorage)

    let stored = URLCredential(user: "machine", password: SECRET, persistence: .forSession)
    let spaces = ["127.0.0.1", "localhost"].map {
      URLProtectionSpace(host: $0, port: OriginTest.other.port, protocol: "http", realm: "origin",
        authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
    }
    spaces.forEach { URLCredentialStorage.shared.setDefaultCredential(stored, for: $0) }
    defer { spaces.forEach { URLCredentialStorage.shared.remove(stored, for: $0) } }

    let ctx = contextOf(try client())
    for path in ["/locked", "/hop-locked"] {
      XCTAssertEqual(401, status(try bareRequest(ctx, OriginTest.declared + path,
        vm(("method", .string("GET"))))), path)
    }
    var seen: [String] = []
    for a in OriginTest.other.seen {
      let line = a.path + " " + (a.headers["authorization"] ?? "-")
      // Apple's URLSession sends a refused request once more.
      if line != seen.last { seen.append(line) }
    }
    XCTAssertEqual(["/locked -", "/hop-locked -", "/locked -"], seen)
  }

  func testARefusalThatAsksForALoginIsTheAnswer() throws {
    let client = try self.client([("base", .string(OriginTest.declared))])
    for n in 1...3 {
      let res = client.direct(vm(("path", .string("locked"))))
      XCTAssertEqual(401, status(.map(res)), "\(n): \(message(res))")
    }
    XCTAssertEqual(["/locked"], Array(Set(OriginTest.other.seen.map { $0.path })))
  }

  func testAStreamBodyReachesAnotherOriginWithItsBytes() throws {
    let ctx = contextOf(try client([authOff()]))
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
  private func wrapped(_ change: @escaping (VMap) -> VMap, _ sent: OriginSent) throws -> ProjectNameSDK {
    let recorder: SystemFetch = { url, _ in
      sent.add(url)
      let payload: Value = .map(VMap())
      return .map(vm(("status", .int(200)), ("statusText", .string("OK")),
        ("headers", .map(vm(("content-type", .string("application/json"))))),
        ("json", .nat({ () -> Value in payload } as NativeCall0))))
    }
    let wrapper: FetcherFunc = { ctx, url, def in try fetcherUtil(ctx, url, change(def)) }
    let opts = SdkRunner.credential(.string(KEY), .string(SECRET))
    opts.entries["base"] = .string(OriginTest.apibase)
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    opts.entries["system"] = .map(vm(("fetch", .nat(recorder))))
    opts.entries["utility"] = .map(vm(("fetcher", .nat(wrapper))))
    return try ProjectNameSDK(SdkRunner.atPath(opts))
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
      let ctx = contextOf(try wrapped(change, sent))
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

  func testHeadersHandedOnInAnotherCarrierAreReadOrRefused() throws {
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
      let client = try wrapped({ def in self.headed(def, carrier(gp(def, "headers").asMap ?? VMap())) }, sent)
      let err = refused {
        try bareRequest(contextOf(client), OriginTest.declared + "/landed",
          vm(("method", .string("GET")), ("headers", .map(stated()))))
      }
      XCTAssertEqual("binary_link_refused", err?.code, label)
      let message = err?.message ?? ""
      XCTAssertFalse(message.contains(BEARER), message)
      XCTAssertTrue(["authorization", "x-count", "cannot be read"].contains { message.contains($0) },
        label + ": " + message)
      XCTAssertEqual([], sent.all, label + ": a refused request was sent")
    }
  }

  // --- the redirect loop ------------------------------------------------------

  private func apiHeaders() -> VMap {
    vm(("authorization", .string("Bearer " + BEARER)), ("x-api-key", .string(KEY)),
       ("cookie", .string(CRUMB)), ("x-opt", .string(OPT)))
  }

  func testAHopToTheServerThePointDeclaresKeepsTheCredential() throws {
    let ctx = contextOf(try client([authOff()]), servers(OriginTest.declared + "/api/2.0"))
    XCTAssertEqual(200, status(try ctx.utility!.fetcher(ctx, OriginTest.apibase + "/up",
      vm(("method", .string("GET")), ("headers", .map(apiHeaders()))))))
    let landed = OriginTest.other.seen
    XCTAssertEqual(1, landed.count)
    XCTAssertEqual(String(OriginTest.declared.dropFirst(7)), landed.first?.host)
    XCTAssertEqual("Bearer " + BEARER, landed.first?.headers["authorization"])
    XCTAssertEqual(KEY, landed.first?.headers["x-api-key"])
    XCTAssertEqual(CRUMB, landed.first?.headers["cookie"])
    XCTAssertEqual(OPT, landed.first?.headers["x-opt"])
  }

  func testTheSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone() throws {
    let point = servers(OriginTest.declared + "/api/2.0")
    let cases: [(String, VMap?)] = [("/up-other", point), ("/up", VMap()), ("/up", nil)]
    for (path, declares) in cases {
      OriginTest.other.clear()
      let ctx = contextOf(try client([authOff()]), declares)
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

  func testWhatARedirectNamesIsMaskedForItsCallAndTheClientKeepsNone() throws {
    let client = try self.client()
    let kept = self.kept(client)
    let seen = ["CAPSIG", CAPSIG, CAPKEY, CAPTOKEN, OriginTest.otherhost + SIGNED].joined(separator: " ")
    let plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    let download = contextOf(client)
    XCTAssertEqual(200, status(try download.utility!.fetcher(download, OriginTest.apibase + "/signed",
      vm(("method", .string("GET")), ("headers", .map(apiHeaders())),
        ("transfer", .map(vm(("slot", .string("file")), ("direction", .string("read")))))))))
    XCTAssertEqual(1, OriginTest.other.seen.count)

    // An answer that names a resource there, as the create of an upload session does.
    let create = contextOf(client, VMap())
    create.spec = Spec(vm(("base", .string(OriginTest.apibase)), ("path", .string("created")),
      ("method", .string("POST"))))
    XCTAssertEqual(201, try create.utility!.makeRequest(create).status)

    for call in [download, create] {
      XCTAssertEqual("CAPSIG" + String(repeating: " [redacted]", count: 4),
        call.utility!.clean(call, .string(seen)).asString)
      XCTAssertEqual(plain, call.utility!.clean(call, .string(plain)).asString)
    }
    let later = contextOf(client)
    XCTAssertEqual(seen, later.utility!.clean(later, .string(seen)).asString, "a later call masks it")
    XCTAssertEqual(kept, self.kept(client), "the client keeps it")
  }

  func testTheAnswerNamesTheUrlItCameFrom() throws {
    let ctx = contextOf(try client([authOff()]), servers(OriginTest.declared + "/api/2.0"))
    let res = try ctx.utility!.fetcher(ctx, OriginTest.apibase + "/up",
      vm(("method", .string("GET")), ("headers", .map(apiHeaders()))))
    XCTAssertEqual(OriginTest.declared + "/landed", gp(res, "url").asString)
    let direct = try ctx.utility!.fetcher(ctx, OriginTest.apibase + "/ok",
      vm(("method", .string("GET")), ("headers", .map(VMap()))))
    XCTAssertEqual(OriginTest.apibase + "/ok", gp(direct, "url").asString)
  }

  // --- a point carries its servers --------------------------------------------

  func testAPointCarriesTheServersItDeclares() {
    let declares: [Value] = [
      .map(vm(("url", .string("https://upload.example.test/api/2.0")))),
      .map(vm(("url", .string("https://eu.upload.example.test")),
        ("template", .string("https://{region}.upload.example.test")),
        ("variables", .map(vm(("region", .string("eu"))))))),
    ]
    let carried = Point(vm(("servers", .list(declares)))).servers
    XCTAssertTrue(SdkRunner.deepEqual(.list(declares), carried.map { Value.list($0) } ?? .noval))
    XCTAssertNil(Point(VMap()).servers)
  }

  // --- apiOrigin without a base -------------------------------------------------

  // A live client of no credential, which a project may require, and of a base
  // where none is given, since the API's own may name a variable.
  private func open(_ opts: VMap) throws -> ProjectNameSDK {
    let out = vm(("base", .string(OriginTest.apibase)), authOff())
    for (k, v) in opts.entries {
      out.entries[k] = v
    }
    return try ProjectNameSDK(SdkRunner.atPath(out))
  }

  private func live(_ opts: VMap?) throws -> Context {
    contextOf(try open(opts ?? VMap()))
  }

  func testWithoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin() throws {
    let client = try open(vm(("base", .string(""))))
    XCTAssertFalse(apiOrigin(contextOf(client), OriginTest.apibase + "/x"))
    XCTAssertFalse(apiOrigin(contextOf(client, servers("/relative")), OriginTest.apibase + "/x"))
  }

  func testWithoutABaseTheUrlADirectCallWasGivenNamesOne() throws {
    let direct = { () -> VMap in
      vm(("path", .string(OriginTest.otherhost + "/direct")), ("query", .map(VMap())))
    }
    let unbased = try live(vm(("base", .string(""))))
    unbased.out["direct"] = direct()
    XCTAssertTrue(apiOrigin(unbased, OriginTest.otherhost + "/elsewhere"))
    XCTAssertFalse(apiOrigin(unbased, OriginTest.apibase + "/elsewhere"))
    let based = try live(vm(("base", .string(OriginTest.apibase))))
    based.out["direct"] = direct()
    XCTAssertFalse(apiOrigin(based, OriginTest.otherhost + "/elsewhere"))
  }

  func testTheTlsTrustHoldsThereAndWhereARequestThatIsNotBareBegan() throws {
    let client = try open(vm(("base", .string("https://api.example.test"))))
    let api = "https://api.example.test/x"
    let files = "https://files.example.test/f"
    let moved = "https://eu.example.test/x"
    let bare = markBare(files, vm(("headers", .map(VMap()))))
    let declared = servers("https://files.example.test")
    let rows: [(String, String, VMap, VMap?, Bool)] = [
      (api, api, VMap(), nil, true), (files, api, VMap(), nil, false),
      ("http://api.example.test/x", api, VMap(), nil, false),
      // A chain that comes back, and a server that the operation declares.
      (api, files, VMap(), nil, true), (files, api, VMap(), declared, true),
      // A request that a feature sent elsewhere, credentials and all.
      (moved, moved, VMap(), nil, true), (files, moved, VMap(), nil, false),
      (files, files, bare, nil, false), (api, files, bare, nil, true),
    ]
    for (url, first, fetchdef, point, held) in rows {
      XCTAssertEqual(trustHolds(contextOf(client, point), url, first, fetchdef), held, url + " after " + first)
    }
  }

  // --- a server a point declares, as the client reaches it --------------------

  private func server() -> VMap {
    vm(("url", .string("https://eu.files.example.test/v1")),
       ("template", .string("https://{region}.files.example.test/{version}")),
       ("variables", .map(vm(("region", .string("eu")), ("version", .string("v1"))))))
  }

  private func reached(_ ctx: Context, _ server: VMap, _ url: String, _ missing: [String] = [],
                       file: StaticString = #filePath, line: UInt = #line) {
    let filled = serverUrl(ctx, .map(server))
    XCTAssertEqual(url, filled.url, file: file, line: line)
    XCTAssertEqual(missing, filled.missing, file: file, line: line)
  }

  private func variables(_ kv: [(String, String)]) -> VMap {
    vm(("server", .map(vm(("variable", .map(VMap(kv.map { ($0.0, Value.string($0.1)) })))))))
  }

  func testEachServerVariableTakesTheServerOptionsValueByItsNameElseItsDefault() throws {
    reached(try live(nil), server(), "https://eu.files.example.test/v1")
    let given = try live(variables([("region", "us"), ("other", "x")]))
    reached(given, server(), "https://us.files.example.test/v1")
    // Without the template, only a variable the URL still names can be given.
    let plain = vm(("url", server().entries["url"] ?? .noval),
      ("variables", server().entries["variables"] ?? .noval))
    reached(given, plain, "https://eu.files.example.test/v1")
  }

  // A VMap has no inherited entries, so the ts case of a variable on the
  // option's prototype has no counterpart here.
  func testAServerVariableWithNeitherIsMissingAndAStandInInTestMode() throws {
    let open = vm(("url", .string("https://{tenant}.example.test")), ("variables", .map(VMap())))
    reached(try live(nil), open, "https://{tenant}.example.test", ["tenant"])
    let mock = contextOf(try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(VMap())))
    reached(mock, open, "https://test-tenant.example.test")
  }

  func testARelativeServerResolvesAgainstTheBase() throws {
    let based = try live(vm(("base", .string("https://api.example.test/v2/"))))
    XCTAssertEqual("https://api.example.test/upload",
      serverUrl(based, .map(vm(("url", .string("/upload"))))).url)
    XCTAssertEqual("https://api.example.test/v2/upload",
      serverUrl(based, .map(vm(("url", .string("upload"))))).url)
    XCTAssertEqual("https://api.example.test/open?next=https://files.example.test/a",
      serverUrl(based, .map(vm(("url", .string("/open?next=https://files.example.test/a"))))).url)
    let bare = try live(vm(("base", .string("https://api.example.test/v2"))))
    XCTAssertEqual("https://api.example.test/v2?version=2",
      serverUrl(bare, .map(vm(("url", .string("?version=2"))))).url)
  }

  func testAVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme() throws {
    let lead = vm(("url", .string("https://files.example.test/files")),
      ("template", .string("{origin}/files")),
      ("variables", .map(vm(("origin", .string("files.example.test"))))))
    reached(try live(nil), lead, "https://files.example.test/files")
    let local = try live(variables([("origin", "http://localhost:9000")]))
    XCTAssertEqual("http://localhost:9000/files", serverUrl(local, .map(lead)).url)
    let host = variables([("host", "eu.example.test:8443")])
    host.entries["base"] = .string("https://api.example.test/v2/")
    XCTAssertEqual("https://eu.example.test:8443/v1",
      serverUrl(try live(host), .map(vm(("url", .string("{host}/v1"))))).url)
    let path = variables([("host", "/up")])
    path.entries["base"] = .string("https://api.example.test/v2/")
    XCTAssertEqual("https://api.example.test/up/v1",
      serverUrl(try live(path), .map(vm(("url", .string("{host}/v1"))))).url)
    reached(try live(nil), vm(("url", .string("{host}/v1"))), "{host}/v1", ["host"])
  }

  func testAVariableWhoseNameHasAHyphenIsFilledToo() throws {
    let box = vm(("url", .string("https://upload.box.test/api/2.0")),
      ("template", .string("https://{box-upload-server}/api/2.0")),
      ("variables", .map(vm(("box-upload-server", .string("upload.box.test"))))))
    reached(try live(nil), box, "https://upload.box.test/api/2.0")
    let given = try live(variables([("box-upload-server", "eu.box.test")]))
    XCTAssertEqual("https://eu.box.test/api/2.0", serverUrl(given, .map(box)).url)
    XCTAssertEqual(["tenant-id"],
      serverUrl(try live(nil), .map(vm(("url", .string("https://{tenant-id}.example.test"))))).missing)
  }

  func testAServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing() throws {
    let opts = variables([("region", "us")])
    opts.entries["base"] = .string("https://api.example.test")
    let given = try open(opts)
    let point = vm(("servers", .list([.map(server())])))
    XCTAssertTrue(apiOrigin(contextOf(given, point), "https://us.files.example.test/f"))
    XCTAssertFalse(apiOrigin(contextOf(given, point), "https://eu.files.example.test/f"))
    let unset = try open(vm(("base", .string("https://api.example.test"))))
    XCTAssertFalse(apiOrigin(contextOf(unset, servers("https://{tenant}.example.test")),
      "https://acme.example.test/f"))
  }

  // --- a wrapper that moves or rebuilds a bare request ------------------------

  // A client whose transport, beneath every feature, is the given wrapper of
  // the client's own.
  private func wrapping(_ wrap: (@escaping FetcherFunc) -> FetcherFunc) throws -> ProjectNameSDK {
    let opts = SdkRunner.credential(.string(KEY), .string(SECRET))
    opts.entries["base"] = .string(OriginTest.apibase)
    opts.entries["auth"] = .map(vm(("active", .bool(false))))
    opts.entries["utility"] = .map(vm(("fetcher", .nat(wrap(fetcherUtil)))))
    return try ProjectNameSDK(SdkRunner.atPath(opts))
  }

  private func held(_ ctx: Context) -> [BareRecord]? {
    guard let one = ctx.out["bare"], let records = one as? [BareRecord] else {
      return nil
    }
    return records
  }

  func testAWrapperThatMovesABareRequestToAnotherUrlOrMethodFailsIt() throws {
    let wraps: [(String, (@escaping FetcherFunc) -> FetcherFunc)] = [
      ("URL", { inner in { ctx, _, def in try inner(ctx, OriginTest.otherhost + "/moved", def) } }),
      ("method", { inner in { ctx, url, def in
        let posted = VMap(def.entries)
        posted.entries["method"] = .string("POST")
        return try inner(ctx, url, posted)
      } }),
    ]
    for (label, wrap) in wraps {
      OriginTest.api.clear()
      OriginTest.other.clear()
      let ctx = contextOf(try wrapping(wrap))
      let err = refused {
        try bareRequest(ctx, OriginTest.declared + "/landed", vm(("method", .string("GET"))))
      }
      XCTAssertEqual("binary_link_refused", err?.code, label)
      XCTAssertTrue((err?.message ?? "").contains(label), err?.message ?? "")
      XCTAssertEqual(0, sent(), label + ": a refused request was sent")
    }
  }

  func testAWrapperThatRebuildsABareRequestWithoutItsMarkLeavesItBare() throws {
    let ctx = contextOf(try wrapping { inner in { c, url, def in
      try inner(c, url, vm(("method", gp(def, "method")),
        ("headers", .map(VMap(gp(def, "headers").asMap?.entries ?? [:])))))
    } })
    XCTAssertEqual(403, status(try bareRequest(ctx, OriginTest.declared + "/denied",
      vm(("method", .string("GET")), ("headers", .map(vm(("range", .string("bytes=0-9")))))))))
    let away = OriginTest.other.seen
    XCTAssertEqual(1, away.count)
    XCTAssertEqual("bytes=0-9", away.first?.headers["range"])
    for name in ["authorization", "cookie", "x-api-key"] {
      XCTAssertNil(away.first?.headers[name], name)
    }
    XCTAssertNotEqual("PROJECTUSERAGENT", away.first?.headers["user-agent"])
    XCTAssertEqual(0, held(ctx)?.count, "the call still holds the record of a finished request")

    OriginTest.other.clear()
    let added = contextOf(try wrapping { inner in { c, url, def in
      let headers = VMap(gp(def, "headers").asMap?.entries ?? [:])
      headers.entries["authorization"] = .string("Bearer " + BEARER)
      return try inner(c, url, vm(("method", gp(def, "method")), ("headers", .map(headers))))
    } })
    let err = refused {
      try bareRequest(added, OriginTest.declared + "/landed", vm(("method", .string("GET"))))
    }
    XCTAssertEqual("binary_link_refused", err?.code)
    let message = err?.message ?? ""
    XCTAssertTrue(message.contains("authorization") && !message.contains(BEARER), message)
    XCTAssertEqual(0, OriginTest.other.seen.count, "a refused request was sent")
  }

  // A signer as the hmac feature is one, which not every SDK carries: it
  // leaves a bare request alone.
  private func signing(_ inner: @escaping FetcherFunc, _ signed: OriginSent) -> FetcherFunc {
    return { ctx, url, def in
      if nil != bareOf(ctx, url, def) {
        return try inner(ctx, url, def)
      }
      signed.add(url)
      return try inner(ctx, url, self.plus(def, "x-hmac", .string("signed")))
    }
  }

  func testAWrapperThatRebuildsABareRequestAndMovesItFailsIt() throws {
    let moves: [(String, (String) -> String)] = [
      ("adds a query", { $0 + "?added=1" }),
      ("another host", { _ in OriginTest.otherhost + "/moved" }),
    ]
    let adds: [VMap] = [VMap(), vm(("authorization", .string("Bearer " + BEARER)))]
    for (label, move) in moves {
      for added in adds {
        let signed = OriginSent()
        let ctx = contextOf(try wrapping { inner in { c, url, def in
          let headers = VMap(gp(def, "headers").asMap?.entries ?? [:])
          for (k, v) in added.entries {
            headers.entries[k] = v
          }
          return try self.signing(inner, signed)(c, move(url),
            vm(("method", gp(def, "method")), ("headers", .map(headers))))
        } })
        let err = refused {
          try bareRequest(ctx, OriginTest.declared + "/landed", vm(("method", .string("GET"))))
        }
        XCTAssertEqual("binary_link_refused", err?.code, label)
        let message = err?.message ?? ""
        XCTAssertTrue(message.contains("URL") && !message.contains(BEARER), message)
        XCTAssertEqual([], signed.all, label + ": a request to another origin was signed")
        XCTAssertEqual(0, sent(), label + ": a refused request was sent")
      }
    }
  }

  func testARequestToTheApiBesideABareOneOfTheSameCallIsTheApis() throws {
    let signed = OriginSent()
    let ctx = contextOf(try wrapping { inner in
      let signer = self.signing(inner, signed)
      return { c, url, def in
        let res = try signer(c, OriginTest.apibase + "/ok",
          vm(("method", .string("GET")), ("headers", .map(VMap()))))
        XCTAssertEqual(200, self.status(res))
        XCTAssertEqual(0, OriginTest.other.seen.count, "the bare request was sent first")
        return try signer(c, url, def)
      }
    })
    XCTAssertEqual(200, status(try bareRequest(ctx, OriginTest.declared + "/landed",
      vm(("method", .string("GET"))))))
    let arrived = { (at: OriginListener) in
      at.seen.map { $0.path + (nil == $0.headers["x-hmac"] ? "" : " signed") }
    }
    XCTAssertEqual(["/ok signed"], arrived(OriginTest.api))
    XCTAssertEqual(["/landed"], arrived(OriginTest.other))
  }

  // --- what a client sends to another origin, through its operations ----------

  private typealias Op = (entity: String, name: String)

  private static let OPS = ["load", "list", "create", "update", "patch", "remove"]

  private static func answer() -> Value {
    let payload: Value = .map(VMap())
    return .map(vm(("status", .int(200)), ("statusText", .string("OK")),
      ("headers", .map(vm(("content-type", .string("application/json"))))),
      ("json", .nat({ () -> Value in payload } as NativeCall0))))
  }

  @discardableResult
  private static func call(_ client: ProjectNameSDK, _ op: Op) throws -> Value {
    guard let made = CodecEntities.entities[op.entity] else {
      throw XCTSkip("this SDK has no entity " + op.entity)
    }
    let ent = made(client)
    switch op.name {
    case "load": return try ent.load(VMap(), nil)
    case "list": return try ent.list(VMap(), nil)
    case "create": return try ent.create(VMap(), nil)
    case "update": return try ent.update(VMap(), nil)
    case "patch": return try ent.patch(VMap(), nil)
    default: return try ent.remove(VMap(), nil)
    }
  }

  private static var found: [Bool: Op?] = [:]

  // An operation of this SDK that the API answers with no arguments, or one
  // whose redirect this SDK follows, found by driving each in turn, since no
  // case names an entity.
  private func usable(_ followed: Bool) -> Op? {
    if let found = OriginTest.found[followed] {
      return found
    }
    defer { OriginTest.api.clear() }
    var usable: Op? = nil
    search: for name in OriginTest.OPS {
      for entity in CodecEntities.entities.keys.sorted() {
        OriginTest.api.clear()
        let op: Op = (entity: entity, name: name)
        guard nil != (try? OriginTest.call(client(), op)) else {
          continue
        }
        let got = OriginTest.api.seen
        if 1 == got.count && (!followed || hops(got[0])) {
          usable = op
          break search
        }
      }
    }
    OriginTest.found[followed] = .some(usable)
    return usable
  }

  private func op() throws -> Op {
    guard let op = usable(false) else {
      throw XCTSkip("no operation of this SDK completes with no arguments")
    }
    return op
  }

  // Whether a redirect to another origin is followed: only a GET or a HEAD is, without a body.
  private func hops(_ arrival: OriginArrival) -> Bool {
    arrival.body.isEmpty && ["GET", "HEAD"].contains(arrival.method)
  }

  private func hopping() throws -> Op {
    guard let op = usable(true) else {
      throw XCTSkip("no operation of this SDK completes with no arguments and is a GET")
    }
    return op
  }

  // The path an operation adds to its server's own: none for a GraphQL one.
  private func route(_ op: Op) throws -> String {
    try OriginTest.call(try bearing(OriginTest.apibase + "/control", nil, nil), op)
    let path = OriginTest.api.seen.first?.path ?? ""
    XCTAssertTrue(path.hasPrefix("/control"), path)
    OriginTest.api.clear()
    return String(path.dropFirst("/control".count))
  }

  // The point each call selects, with the server added, as a model that
  // declares it for the operation would give. This target's options.utility
  // honours the fetcher alone, so the client's own utility takes it.
  private static func serving(_ client: ProjectNameSDK, _ server: VMap) {
    client.getRootCtx().utility!.makePoint = { ctx in
      let made = try makePointUtil(ctx)
      let point = VMap(made?.entries ?? [:])
      point.entries["servers"] = .list([.map(server)])
      ctx.point = point
      return point
    }
  }

  private static func headers(_ route: String?) -> VMap {
    let out = vm(("x-opt", .string(OPT)), ("cookie", .string(CRUMB)))
    if let route = route {
      out.entries["x-origin-route"] = .string(route)
    }
    return out
  }

  // A live client, its credential placed where this SDK places one, beside a
  // header and a cookie set as options. Without a base it has none, whatever
  // the model's default.
  private func bearing(_ base: String?, _ route: String?, _ server: VMap?,
                       _ extra: VMap? = nil) throws -> ProjectNameSDK {
    let opts = SdkRunner.credential(.string(BEARER), .string(SECRET))
    opts.entries["headers"] = .map(OriginTest.headers(route))
    opts.entries["base"] = .string(base ?? "")
    for (k, v) in extra?.entries ?? [:] {
      opts.entries[k] = v
    }
    let client = try OriginTest.sdk(opts)
    if let server = server {
      OriginTest.serving(client, server)
    }
    return client
  }

  // The headers this client sends the API that carry a credential, and its
  // cookie, which a scheme may place one beside.
  private func credentials(_ client: ProjectNameSDK) throws -> [String: String] {
    let ctx = contextOf(client)
    var out: [String: String] = [:]
    let prepared = try client.prepare(vm(("path", .string("/ok")), ("method", .string("GET"))))
    for (name, value) in gp(prepared, "headers").asMap?.entries ?? [:] {
      if let text = value.asString,
        "cookie" == name.lowercased() || ctx.utility!.cleanSecret(ctx, "x-probe", value)
      {
        out[name.lowercased()] = text
      }
    }
    XCTAssertTrue(replaced() || (out["cookie"] ?? "").contains(CRUMB), out["cookie"] ?? "")
    return out
  }

  private func carries(_ got: OriginArrival?, _ credentials: [String: String],
                       file: StaticString = #filePath, line: UInt = #line) {
    for (name, value) in credentials {
      XCTAssertEqual(value, got?.headers[name], name, file: file, line: line)
    }
    XCTAssertEqual(OPT, got?.headers["x-opt"], file: file, line: line)
  }

  func testDirectWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin() throws {
    let client = try bearing(nil, nil, nil)
    let res = client.direct(vm(("path", .string(OriginTest.otherhost + "/direct")),
      ("method", .string("GET"))))
    XCTAssertEqual(.bool(true), res.entries["ok"], message(res))
    XCTAssertEqual(0, OriginTest.api.seen.count)
    XCTAssertEqual(1, OriginTest.other.seen.count)
    XCTAssertEqual(String(OriginTest.otherhost.dropFirst(7)), OriginTest.other.seen.first?.host)
    carries(OriginTest.other.seen.first, try credentials(client))
  }

  func testDirectWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin() throws {
    _ = try bearing(OriginTest.apibase, nil, nil).direct(vm(
      ("path", .string(OriginTest.otherhost + "/direct")), ("method", .string("GET"))))
    XCTAssertEqual(0, OriginTest.other.seen.count)
    XCTAssertEqual(1, OriginTest.api.seen.count)
    let path = OriginTest.api.seen.first?.path ?? ""
    XCTAssertTrue(path.hasSuffix("/direct"), path)
  }

  func testAnOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential() throws {
    let op = try hopping()
    let client = try bearing(OriginTest.apibase, "declared", vm(("url", .string(OriginTest.declared))))
    try OriginTest.call(client, op)
    let got = OriginTest.other.seen
    XCTAssertEqual([String(OriginTest.declared.dropFirst(7)) + "/landed"], got.map { $0.host + $0.path })
    carries(got.first, try credentials(client))
  }

  func testAnOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase() throws {
    let op = try self.op()
    let served = try bearing(nil, nil, vm(("url", .string(OriginTest.declared))))
    try OriginTest.call(served, op)
    let got = OriginTest.other.seen
    XCTAssertEqual(1, got.count)
    XCTAssertEqual(String(OriginTest.declared.dropFirst(7)), got.first?.host)
    XCTAssertEqual(0, OriginTest.api.seen.count)
    carries(got.first, try credentials(served))

    OriginTest.api.clear()
    OriginTest.other.clear()
    try OriginTest.call(try bearing(OriginTest.apibase, nil, vm(("url", .string(OriginTest.declared)))), op)
    XCTAssertEqual(1, OriginTest.api.seen.count)
    XCTAssertEqual(0, OriginTest.other.seen.count)
  }

  func testAServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue() throws {
    let op = try self.op()
    let route = try self.route(op)
    let versioned = vm(("url", .string(OriginTest.declared + "/{ver}")))
    try OriginTest.call(try bearing(nil, nil, versioned, variables([("ver", "v9")])), op)
    let got = OriginTest.other.seen
    XCTAssertEqual(1, got.count)
    XCTAssertEqual("/v9" + route, got.first?.path)

    OriginTest.api.clear()
    OriginTest.other.clear()
    let unset = try bearing(nil, nil, versioned)
    let err = refused { try OriginTest.call(unset, op) }
    XCTAssertEqual("server_var_required", err?.code)
    let message = err?.message ?? ""
    XCTAssertTrue(message.contains("'ver'") && message.contains(optionPath("server.variable")), message)
    XCTAssertEqual(0, sent())
  }

  func testTheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption() throws {
    guard let dflt = OPTION["server.variable"]?.dflt.asMap, let key = dflt.entries.keys.first else {
      throw XCTSkip("the server.variable option has no default in this SDK's model")
    }
    let first = (key: key, value: dflt.entries[key] ?? .noval)
    let server = vm(("url", .string(OriginTest.declared + "/{" + first.key + "}")))
    let op = try self.op()
    let route = try self.route(op)

    try OriginTest.call(try bearing(nil, nil, server), op)
    XCTAssertEqual(1, OriginTest.other.seen.count)
    let value = first.value.asString ?? stringify(first.value)
    XCTAssertEqual("/" + value + route, OriginTest.other.seen.first?.path)

    OriginTest.other.clear()
    try OriginTest.call(try bearing(nil, nil, server, variables([(first.key, "given-value")])), op)
    XCTAssertEqual(1, OriginTest.other.seen.count)
    XCTAssertEqual("/given-value" + route, OriginTest.other.seen.first?.path)

    OriginTest.other.clear()
    let other = try bearing(nil, nil, server, variables([("not-" + first.key, "v9")]))
    let err = refused { try OriginTest.call(other, op) }
    XCTAssertEqual("server_var_required", err?.code)
    XCTAssertTrue((err?.message ?? "").contains("'" + first.key + "'"), err?.message ?? "")
    XCTAssertEqual(0, sent())
  }

  func testTheCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock() throws {
    let sent = OriginSent()
    let mine: FetcherFunc = { _, url, def in
      sent.add(url + " " + stringify(gp(def, "headers")))
      return OriginTest.answer()
    }
    let built = { () -> VMap in
      vm(("method", .string("GET")), ("headers", .map(vm(("range", .string("bytes=0-9"))))),
        ("bare", .nat(BareRecord(OriginTest.declared + "/file", "GET", ["range": "bytes=0-9"]))))
    }
    let clients = [
      try bearing(OriginTest.apibase, nil, nil, vm(("utility", .map(vm(("fetcher", .nat(mine))))))),
      try ProjectNameSDK.testSDK(nil, SdkRunner.atPath(VMap())),
    ]
    for client in clients {
      let ctx = client.getUtility().makeContext(["opname": "direct"], client.getRootCtx())
      let added = built()
      gp(added, "headers").asMap?.entries["authorization"] = .string("Bearer " + BEARER)
      for (url, def) in [(OriginTest.declared + "/file", added), (OriginTest.otherhost + "/file", built())] {
        let err = refused { try client.getUtility().fetcher(ctx, url, def) }
        XCTAssertEqual("binary_link_refused", err?.code, url)
      }
    }
    XCTAssertEqual([], sent.all)
    let ctx = clients[0].getUtility().makeContext(["opname": "direct"], clients[0].getRootCtx())
    XCTAssertEqual(200, status(try clients[0].getUtility().fetcher(ctx, OriginTest.declared + "/file",
      built())))
    XCTAssertEqual([OriginTest.declared + "/file " + stringify(.map(vm(("range", .string("bytes=0-9")))))],
      sent.all)
  }

  func testRedirectedElsewhereOrFromAPointThatDeclaresNoServerAnOperationCarriesNoneButTheHeadersOption()
    throws
  {
    let op = try hopping()
    let clients = [
      try bearing(OriginTest.apibase, "elsewhere", vm(("url", .string(OriginTest.declared)))),
      try bearing(OriginTest.apibase, "declared", nil),
    ]
    for client in clients {
      OriginTest.api.clear()
      OriginTest.other.clear()
      let credentials = try self.credentials(client)
      try OriginTest.call(client, op)
      let got = OriginTest.other.seen
      XCTAssertEqual(1, got.count)
      for name in credentials.keys {
        XCTAssertNil(got.first?.headers[name], name)
      }
      XCTAssertNil(got.first?.headers["cookie"])
      XCTAssertEqual(OPT, got.first?.headers["x-opt"])
    }
  }
}
