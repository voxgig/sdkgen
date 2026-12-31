// Behavioural tests for the hmac feature - the swift port of
// tm/ts/test/feature/hmac/Hmac.test.ts. The client is in test mode unless a
// case says otherwise, and its system.fetch records what it is sent.
//
// This file lives in the test `feature/` container on purpose: `target add`
// trims it, with the feature source, for a project whose model does not
// select `hmac`.

import Foundation
import XCTest

@testable import ProjectNameSdk

// The vendor's published example request, and the same request as a POST.
private let APIKEY = "api_0c169931aa624727a6d7202ab1e9d320"
private let SECRET = "6bf6b48e1794489598bbef89aab69948"
private let NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
private let NOW = 1664932648.0
private let BASE = "https://api.payconex.net"
private let PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
private let GET_HEADER = "Hmac id=\"\(APIKEY)\", nonce=\"\(NONCE)\", timestamp=\"1664932648\", "
  + "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""
private let POSTED_BODY = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}"
private let POSTED_HEADER = "Hmac id=\"\(APIKEY)\", nonce=\"\(NONCE)\", timestamp=\"1664932648\", "
  + "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""

// The vendor's format as the generator compiles it.
private let VENDOR_FORMAT = """
  {"header":"authorization",\
  "value":["Hmac id=\\"","id","\\", nonce=\\"","nonce","\\", timestamp=\\"","timestamp",\
  "\\", response=\\"","signature","\\""],\
  "sign":["","method"," ","path","\\n","nonce","\\n","timestamp","\\n\\n","bodyhash",""],\
  "digest":"sha256","decode":"utf8","output":"hex",\
  "body":{"digest":"sha256","output":"hex"},\
  "nonce":{"bytes":32,"output":"hex"},"time":"unix","path":"path"}
  """

private func hmacScheme() -> VMap? {
  (gp(SdkConfig.sharedConfig(), "schemes").asList?.items ?? [])
    .compactMap { $0.asMap }.first { "hmac" == gp($0, "kind").asString }
}

// Options for a client signing with the hmac scheme: its credential where the
// scheme binds it, and paths with no prefix or suffix.
private func signingOptions(_ id: String, _ secret: String, _ more: [(String, Value)]) -> VMap {
  let opts = SdkRunner.credential(.string(id), .string(secret), hmacScheme().map { Value.map($0) })
  opts.entries["path"] = .map(vm(("prefix", .string("")), ("suffix", .string(""))))
  opts.entries["auth"] = .map(vm(("scheme", .string(gp(hmacScheme(), "name").asString ?? ""))))
  for (key, val) in more { opts.entries[key] = val }
  return opts
}

private func noScheme() -> String? {
  nil == hmacScheme() ? "this SDK's API declares no hmac scheme" : nil
}

// Whether the project requires the credential of the set the scheme is sent alone in.
private func hmacRequired() -> Bool {
  guard let name = gp(hmacScheme(), "name").asString else { return false }
  let alone = SdkRunner.sets().first { (set: Value) -> Bool in
    let schemes = setSchemes(set.asMap)
    return 1 == schemes.count && name == gp(schemes[0], "name").asString
  }
  return !(gp(alone?.asMap, "credential").asList?.items.isEmpty ?? true)
}

// Equal as data: a map's keys in any order, a list's items in its own.
private func deepSame(_ a: Value, _ b: Value) -> Bool {
  if let am = a.asMap, let bm = b.asMap {
    return am.entries.count == bm.entries.count
      && am.entries.allSatisfy { k, v in deepSame(v, bm.entries[k] ?? .noval) }
  }
  if let al = a.asList, let bl = b.asList {
    return al.items.count == bl.items.count
      && zip(al.items, bl.items).allSatisfy { deepSame($0, $1) }
  }
  return stringify(a) == stringify(b)
}

private func noVendor() -> String? {
  if let why = noScheme() { return why }
  let vendor = (try? JSON.parse(VENDOR_FORMAT)) ?? .noval
  return deepSame(vendor, gp(hmacScheme(), "hmac")) ? nil
    : "this SDK's hmac scheme does not sign as the vendor example does"
}

private func without(_ name: String) -> String? {
  nil != gpath(SdkConfig.sharedConfig(), "feature", name).asMap ? nil
    : "this SDK was generated without the \(name) feature"
}

private func header() -> String {
  gpath(hmacScheme(), "hmac", "header").asString ?? ""
}

// Test mode answers from the mock unless the test feature is switched off,
// as these clients' own transport must answer.
private func unmocked(_ feature: Value) -> Value {
  if nil != without("test") {
    return feature
  }
  let off = vm(("active", .bool(false)))
  if let list = feature.asList {
    off.entries["name"] = .string("test")
    return .list(VList(list.items + [.map(off)]))
  }
  let out = vm(("test", .map(off)))
  for (k, v) in feature.asMap?.entries ?? [:] { out.entries[k] = v }
  return .map(out)
}

// The recording transport: what each attempt was sent, answered with the
// statuses given, the last repeating.
final class HmacWire {
  private let lock = NSLock()
  private var recorded: [VMap] = []
  var statuses: [Int] = [200]

  lazy var fetch: SystemFetch = { [unowned self] _, fetchdef in
    self.lock.lock()
    defer { self.lock.unlock() }
    self.recorded.append(clone(.map(fetchdef)).asMap ?? VMap())
    let status = self.statuses[min(self.recorded.count, self.statuses.count) - 1]
    let payload: Value = .map(vm(("id", .string("i1"))))
    return .map(vm(
      ("status", .int(Int64(status))),
      ("statusText", .string(status < 400 ? "OK" : "ERR")),
      ("headers", .map(vm(("content-type", .string("application/json"))))),
      ("json", .nat({ () -> Value in payload } as NativeCall0))))
  }

  var sent: [VMap] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  func header(_ i: Int, _ name: String) -> String? {
    let all = sent
    return i < all.count ? gp(gp(all[i], "headers"), name).asString : nil
  }
}

struct HmacOver {
  var feature: Value = .map(vm(("hmac", .map(vm(("active", .bool(true)))))))
  var statuses: [Int] = [200]
  var seam: [(String, Value)] = [("now", .double(NOW)), ("nonce", .string(NONCE))]
  var live = false
  var apikey = APIKEY
  var secret = SECRET
}

final class HmacFeatureTest: XCTestCase {

  private func skipped(_ why: String?) throws {
    if let why = why {
      throw XCTSkip(why)
    }
  }

  private func options(_ o: HmacOver, _ w: HmacWire) -> VMap {
    w.statuses = o.statuses
    let system = VMap()
    for (k, v) in o.seam { system.entries[k] = v }
    system.entries["fetch"] = .nat(w.fetch)
    return signingOptions(o.apikey, o.secret, [
      ("test", .map(vm(("active", .bool(!o.live))))),
      ("base", .string(BASE)),
      ("system", .map(system)),
      ("feature", unmocked(o.feature))])
  }

  private func client(_ o: HmacOver, _ w: HmacWire) throws -> ProjectNameSDK {
    try ProjectNameSDK(SdkRunner.atPath(options(o, w)))
  }

  private func direct(_ sdk: ProjectNameSDK, _ method: String, _ body: String? = nil,
                      _ headers: VMap? = nil) -> VMap {
    let args = vm(("method", .string(method)), ("path", .string(PATH)))
    if let body = body { args.entries["body"] = .string(body) }
    if let headers = headers { args.entries["headers"] = .map(headers) }
    return sdk.direct(args)
  }

  private func ok(_ res: VMap) -> Bool { .bool(true) == res.entries["ok"] }

  private func message(_ res: VMap) -> String {
    (res.entries["err"]?.asNative as? ProjectNameError)?.message ?? ""
  }

  private func feature(_ sdk: ProjectNameSDK) -> HmacFeature? {
    sdk.features.compactMap { $0 as? HmacFeature }.first
  }

  private func retry() -> VMap {
    vm(("active", .bool(true)), ("delay", .map(vm(("min", .int(1)), ("max", .int(1))))),
       ("jitter", .bool(false)))
  }

  private func named(_ name: String, _ opts: VMap) -> Value {
    opts.entries["name"] = .string(name)
    return .map(opts)
  }

  func testGetSignedAsVendor() throws {
    try skipped(noVendor())
    let w = HmacWire()
    let sdk = try client(HmacOver(), w)
    XCTAssertTrue(ok(direct(sdk, "GET")), "get: the request completes")
    XCTAssertEqual(w.header(0, "authorization"), GET_HEADER, "get: the vendor's signature")
    XCTAssertEqual(feature(sdk)?.signed, 1, "get: signed once")
    XCTAssertEqual(feature(sdk)?.refused, 0, "get: refused none")
  }

  func testPostHashesBody() throws {
    try skipped(noVendor())
    let w = HmacWire()
    let sdk = try client(HmacOver(), w)
    XCTAssertTrue(ok(direct(sdk, "POST", POSTED_BODY)), "post: the request completes")
    XCTAssertEqual(gp(w.sent.first, "body").asString, POSTED_BODY, "post: the body as sent")
    XCTAssertEqual(w.header(0, "authorization"), POSTED_HEADER, "post: the body's signature")

    let bodies: [(Value, String)] = [(.int(42), "42"), (.double(2.5), "2.5"), (.bool(true), "true"),
                                     (.bool(false), "false")]
    for (body, text) in bodies {
      let w = HmacWire()
      let res = try client(HmacOver(), w)
        .direct(vm(("method", .string("POST")), ("path", .string(PATH)), ("body", body)))
      XCTAssertTrue(ok(res), "post: \(text) completes")
      XCTAssertEqual(gp(w.sent.first, "body").asString, text, "post: \(text) as sent")
      _ = verify("POST", PATH, w.header(0, "authorization") ?? "", SECRET, text)
    }
    // What a hook leaves in the definition is sent, and so signed, as its JSON.
    XCTAssertEqual(sentBytes(.map(vm(("a", .bool(true))))), Data("{\"a\":true}".utf8))
  }

  // The client signing with the format given in place of its API's.
  private func signingAs(_ sdk: ProjectNameSDK, _ format: VMap) {
    let signing = setSchemes(option(sdk.getRootCtx(), DERIVED.set).asMap)
      .first { "hmac" == gp($0, "kind").asString }
    let held = gp(signing, "hmac").asMap ?? VMap()
    for (k, v) in format.entries { held.entries[k] = v }
  }

  private func vendorFormat() -> VMap {
    ((try? JSON.parse(VENDOR_FORMAT)) ?? .noval).asMap ?? VMap()
  }

  private func field(_ value: String, _ name: String) -> String {
    guard let start = value.range(of: name + "=\"") else { return "" }
    let rest = value[start.upperBound...]
    return String(rest[..<(rest.firstIndex(of: "\"") ?? rest.endIndex)])
  }

  private func hexMac(_ key: String, _ data: String) -> String {
    hexDigest(HmacFeature.hmac(Array(key.utf8), Array(data.utf8)))
  }

  // What the vendor's format signs for a request, keyed by the secret given;
  // the nonce it was signed with.
  private func verify(_ method: String, _ path: String, _ value: String, _ secret: String,
                      _ body: String = "") -> String {
    let nonce = field(value, "nonce")
    let signing = method + " " + path + "\n" + nonce + "\n" + field(value, "timestamp") + "\n\n"
      + hexDigest(digestSHA256(Array(body.utf8)))
    XCTAssertEqual(field(value, "response"), hexMac(secret, signing), "verifies over " + path)
    return nonce
  }

  func testUntypedBodySignedWithItsType() throws {
    try skipped(noScheme())
    let w = HmacWire()
    let sdk = try client(HmacOver(), w)
    let format = vendorFormat()
    format.entries["sign"] = .list(VList(["", "method", " ", "path", "\n", "contenttype", "\n",
      "nonce", "\n", "timestamp", ""].map { Value.string($0) }))
    signingAs(sdk, format)
    // The request reaches the signer untyped, whatever this SDK's default headers say.
    let util = sdk.getRootCtx().utility!
    let signing = util.fetcher!
    util.fetcher = { ctx, url, def in
      let untyped = VMap(def.entries)
      if let headers = gp(def, "headers").asMap {
        untyped.entries["headers"] = .map(VMap(headers.entries.filter { $0.key.lowercased() != "content-type" }))
      }
      return try signing(ctx, url, untyped)
    }
    XCTAssertTrue(ok(direct(sdk, "POST", POSTED_BODY)), "type: the request completes")
    // sendOnce sends text as JSON when no type is given.
    let type = w.header(0, "content-type")
    XCTAssertEqual(type, "application/json", "type: the type sent")
    let signed = "POST " + PATH + "\n" + (type ?? "") + "\n" + NONCE + "\n" + String(Int64(NOW))
    XCTAssertEqual(field(w.header(0, "authorization") ?? "", "response"), hexMac(SECRET, signed),
      "type: the type sent is the type signed")
  }

  func testHexKeySignsAsItsBytes() throws {
    try skipped(noScheme())
    var headers: [String] = []
    for (key, decode) in [("Jefe", "utf8"), ("4a656665", "hex")] {
      var o = HmacOver()
      o.secret = key
      let w = HmacWire()
      let sdk = try client(o, w)
      let format = vendorFormat()
      format.entries["decode"] = .string(decode)
      signingAs(sdk, format)
      XCTAssertTrue(ok(direct(sdk, "GET")), "hex: the request completes, " + decode)
      XCTAssertEqual(feature(sdk)?.signed, 1, "hex: signed once, " + decode)
      XCTAssertEqual(feature(sdk)?.refused, 0, "hex: refused none, " + decode)
      let value = w.header(0, "authorization") ?? ""
      _ = verify("GET", PATH, value, "Jefe")
      headers.append(value)
    }
    XCTAssertEqual(headers[0], headers[1], "hex: the same signature")
  }

  func testRedirectOnSameOriginSignedAfresh() throws {
    try skipped(noScheme())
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
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
        #if os(Linux)
        return bind(fd, sa, len)
        #else
        // A bare bind here names an instance method XCTestCase inherits.
        return Darwin.bind(fd, sa, len)
        #endif
      }
    }
    listen(fd, 8)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    let base = "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"
    defer { close(fd) }

    let lock = NSLock()
    var seen: [(path: String, authorization: String)] = []
    Thread.detachNewThread {
      for _ in 0..<2 {
        let conn = accept(fd, nil, nil)
        if conn < 0 { return }
        var head = ""
        var buf = [UInt8](repeating: 0, count: 4096)
        while !head.contains("\r\n\r\n") {
          let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
          if got <= 0 { break }
          head += String(decoding: buf[0..<got], as: UTF8.self)
        }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        let path = 1 < first.count ? String(first[1]) : ""
        let authorization = lines.first { $0.lowercased().hasPrefix("authorization:") }
          .map { String($0.dropFirst(14)).trimmingCharacters(in: .whitespaces) } ?? ""
        lock.lock(); seen.append((path: path, authorization: authorization)); lock.unlock()
        let body = path == "/first" ? "" : "{\"id\":\"i1\"}"
        let status = path == "/first" ? "307 X\r\nLocation: /second" : "200 X"
        let reply = Array(("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n" +
          "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)").utf8)
        _ = reply.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
        close(conn)
      }
    }

    let sdk = try ProjectNameSDK(SdkRunner.atPath(signingOptions(APIKEY, SECRET, [
      ("test", .map(vm(("active", .bool(false))))),
      ("base", .string(base)),
      ("feature", .map(vm(("hmac", .map(vm(("active", .bool(true))))))))])))
    signingAs(sdk, vendorFormat())
    let res = sdk.direct(vm(("method", .string("GET")), ("path", .string("/first"))))
    XCTAssertTrue(ok(res), "redirect: the request completes: " + message(res))
    lock.lock(); let arrived = seen; lock.unlock()
    XCTAssertEqual(arrived.map { $0.path }, ["/first", "/second"], "redirect: each path asked")
    let nonces = arrived.map { verify("GET", $0.path, $0.authorization, SECRET) }
    XCTAssertEqual(nonces.count, 2)
    XCTAssertNotEqual(nonces.first, nonces.last, "redirect: the nonces differ")
    XCTAssertEqual(feature(sdk)?.signed, 2, "redirect: signed twice")
    XCTAssertEqual(feature(sdk)?.refused, 0, "redirect: refused none")
  }

  func testRedirectChainLeftOriginNeverSignedAgain() throws {
    try skipped(noScheme())
    func listener() -> (Int32, String) {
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
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
          #if os(Linux)
          return bind(fd, sa, len)
          #else
          // A bare bind here names an instance method XCTestCase inherits.
          return Darwin.bind(fd, sa, len)
          #endif
        }
      }
      listen(fd, 8)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
      }
      return (fd, "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))")
    }
    let (homefd, home) = listener()
    let (awayfd, away) = listener()
    defer {
      close(homefd)
      close(awayfd)
    }

    let onward = ["/first": away + "/second", "/second": "/third", "/third": home + "/fourth"]
    let lock = NSLock()
    var seen: [(at: String, authorization: String?)] = []
    for (fd, name) in [(homefd, "home"), (awayfd, "away")] {
      Thread.detachNewThread {
        for _ in 0..<2 {
          let conn = accept(fd, nil, nil)
          if conn < 0 { return }
          var head = ""
          var buf = [UInt8](repeating: 0, count: 4096)
          while !head.contains("\r\n\r\n") {
            let got = buf.withUnsafeMutableBytes { read(conn, $0.baseAddress, $0.count) }
            if got <= 0 { break }
            head += String(decoding: buf[0..<got], as: UTF8.self)
          }
          let lines = head.components(separatedBy: "\r\n")
          let first = lines[0].split(separator: " ")
          let path = 1 < first.count ? String(first[1]) : ""
          let authorization = lines.first { $0.lowercased().hasPrefix("authorization:") }
            .map { String($0.dropFirst(14)).trimmingCharacters(in: .whitespaces) }
          lock.lock(); seen.append((at: name + " " + path, authorization: authorization)); lock.unlock()
          let location = onward[path]
          let body = nil == location ? "{\"id\":\"i1\"}" : ""
          let status = location.map { "307 X\r\nLocation: " + $0 } ?? "200 X"
          let reply = Array(("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n" +
            "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)").utf8)
          _ = reply.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
          close(conn)
        }
      }
    }

    let sdk = try ProjectNameSDK(SdkRunner.atPath(signingOptions(APIKEY, SECRET, [
      ("test", .map(vm(("active", .bool(false))))),
      ("base", .string(home)),
      ("feature", .map(vm(("hmac", .map(vm(("active", .bool(true))))))))])))
    signingAs(sdk, vendorFormat())
    let res = sdk.direct(vm(("method", .string("GET")), ("path", .string("/first"))))
    XCTAssertTrue(ok(res), "chain: the request completes: " + message(res))
    lock.lock(); let arrived = seen; lock.unlock()
    XCTAssertEqual(arrived.map { $0.at }, ["home /first", "away /second", "away /third", "home /fourth"],
      "chain: each request in order")
    _ = verify("GET", "/first", arrived.first?.authorization ?? "", SECRET)
    for request in arrived.dropFirst() {
      XCTAssertNil(request.authorization, "chain: " + request.at + " carries a signature")
    }
    XCTAssertEqual(feature(sdk)?.signed, 1, "chain: signed once")
    XCTAssertEqual(feature(sdk)?.refused, 0, "chain: refused none")
  }

  // A live client of the listener at base, signing as the vendor does.
  private func liveSigner(_ base: String) throws -> ProjectNameSDK {
    let sdk = try ProjectNameSDK(SdkRunner.atPath(signingOptions(APIKEY, SECRET, [
      ("test", .map(vm(("active", .bool(false))))),
      ("base", .string(base)),
      ("feature", .map(vm(("hmac", .map(vm(("active", .bool(true))))))))])))
    signingAs(sdk, vendorFormat())
    return sdk
  }

  // A request to another origin goes bare: neither it nor a hop of it is
  // signed, and the credential it states goes as stated.
  func testABareRequestIsNeverSignedNorIsAHopOfIt() throws {
    try skipped(noScheme())
    let away = OriginListener { $0.path == "/hop" ? (302, "/landed") : (200, nil) }
    let home = OriginListener { _ in (200, nil) }
    defer {
      away.stop()
      home.stop()
    }
    let sdk = try liveSigner("http://127.0.0.1:\(home.port)")
    let ctx = sdk.getUtility().makeContext(["opname": "load"], sdk.getRootCtx())
    let res = try bareRequest(ctx, "http://127.0.0.1:\(away.port)/hop",
      vm(("headers", .map(vm(("Authorization", .string("Token STATED")))))))
    XCTAssertEqual(200, gp(res, "status").asInt, "bare: the request completes")
    XCTAssertEqual(["/hop", "/landed"], away.seen.map { $0.path }, "bare: the hop followed")
    for request in away.seen {
      XCTAssertEqual("Token STATED", request.headers["authorization"], request.path + " was signed")
    }
    XCTAssertEqual(feature(sdk)?.signed, 0, "bare: signed none")
    XCTAssertEqual(feature(sdk)?.refused, 0, "bare: refused none")

    let own = sdk.direct(vm(("method", .string("GET")), ("path", .string("/own"))))
    XCTAssertTrue(ok(own), "bare: the API's own request completes: " + message(own))
    _ = verify("GET", "/own", home.seen.first?.headers["authorization"] ?? "", SECRET)
    XCTAssertEqual(feature(sdk)?.signed, 1, "bare: the API's own request signed")
  }

  // A hop to a server the request's point declares stays on the API's
  // origins, so it is signed again.
  func testAHopToAServerThePointDeclaresIsSignedAgain() throws {
    try skipped(noScheme())
    let away = OriginListener { _ in (200, nil) }
    let awaybase = "http://127.0.0.1:\(away.port)"
    let home = OriginListener { _ in (307, awaybase + "/landed") }
    defer {
      away.stop()
      home.stop()
    }
    let sdk = try liveSigner("http://127.0.0.1:\(home.port)")
    let point = vm(("servers", .list([.map(vm(("url", .string(awaybase + "/api/2.0"))))])))
    let ctx = sdk.getUtility().makeContext(["opname": "load", "point": point], sdk.getRootCtx())
    let res = try ctx.utility!.fetcher(ctx, "http://127.0.0.1:\(home.port)/up",
      vm(("method", .string("GET")), ("headers", .map(VMap()))))
    XCTAssertEqual(200, gp(res, "status").asInt, "declared: the request completes")
    XCTAssertEqual(1, away.seen.count, "declared: the hop followed")
    let first = verify("GET", "/up", home.seen.first?.headers["authorization"] ?? "", SECRET)
    let again = verify("GET", "/landed", away.seen.first?.headers["authorization"] ?? "", SECRET)
    XCTAssertNotEqual(first, again, "declared: the hop to a declared server kept the first signature")
    XCTAssertEqual(feature(sdk)?.signed, 2, "declared: signed twice")
    XCTAssertEqual(feature(sdk)?.refused, 0, "declared: refused none")
  }

  // Once a chain leaves the API's origins no later hop is signed, one back on
  // the API included.
  func testAHopAfterTheChainLeftTheApiIsNeverSigned() throws {
    try skipped(noScheme())
    final class Home { var base = "" }
    let back = Home()
    let away = OriginListener { _ in (307, back.base + "/home") }
    let home = OriginListener {
      $0.path == "/away-back" ? (307, "http://localhost:\(away.port)/back") : (200, nil)
    }
    defer {
      away.stop()
      home.stop()
    }
    back.base = "http://127.0.0.1:\(home.port)"
    let sdk = try liveSigner(back.base)
    let declared = "http://127.0.0.1:\(away.port)/api/2.0"
    let point = vm(("servers", .list([.map(vm(("url", .string(declared))))])))
    let ctx = sdk.getUtility().makeContext(["opname": "load", "point": point], sdk.getRootCtx())
    let res = try ctx.utility!.fetcher(ctx, back.base + "/away-back",
      vm(("method", .string("GET")), ("headers", .map(VMap()))))
    XCTAssertEqual(200, gp(res, "status").asInt, "left: the request completes")
    XCTAssertEqual(feature(sdk)?.signed, 1, "left: signed once")
    XCTAssertEqual(feature(sdk)?.refused, 0, "left: refused none")
    let mark = { (a: OriginArrival) -> String in nil == a.headers["authorization"] ? " -" : " signed" }
    let seen = home.seen.map { "home " + $0.path + mark($0) } + away.seen.map { "away " + $0.path + mark($0) }
    XCTAssertEqual(["home /away-back signed", "home /home -", "away /back -"], seen)
  }

  // SHA-512 is not carried: the client refuses a scheme that needs it instead.
  func testRfc4231Case2() {
    let mac = HmacFeature.hmac(Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))
    XCTAssertEqual(hexDigest(mac),
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843", "rfc 4231: case 2")
  }

  func testUncarriedDigestRefused() {
    let body = vm(("digest", .string("sha512")))
    let s = vm(("name", .string("hmac")),
               ("hmac", .map(vm(("digest", .string("sha256")), ("body", .map(body))))))
    XCTAssertEqual(uncarriedDigest(s), "sha512", "digest: sha512 is not carried")
    XCTAssertTrue(digestRefusal("SDK", "hmac", "sha512").contains("'hmac' signs with sha512"))
    body.entries["digest"] = .string("sha256")
    XCTAssertNil(uncarriedDigest(s), "digest: sha256 is carried")
  }

  func testRetrySignedAfresh() throws {
    try skipped(noScheme() ?? without("retry"))
    let on = { vm(("active", .bool(true))) }
    let features: [Value] = [
      .list(VList([named("hmac", on()), named("retry", retry())])),
      .list(VList([named("retry", retry()), named("hmac", on())])),
      .map(vm(("hmac", .map(on())), ("retry", .map(retry())))),
    ]
    for f in features {
      var o = HmacOver()
      o.feature = f
      o.statuses = [503, 200]
      o.seam = [("now", .double(NOW))]
      let w = HmacWire()
      let sdk = try client(o, w)
      XCTAssertTrue(ok(direct(sdk, "GET")), "retry: the request completes")
      XCTAssertEqual(w.sent.count, 2, "retry: two attempts")
      XCTAssertNotEqual(w.header(0, header()), w.header(1, header()),
        "retry: one signature per attempt")
      XCTAssertEqual(feature(sdk)?.signed, 2, "retry: signed twice")
    }
  }

  func testCacheNeverSigned() throws {
    try skipped(noScheme() ?? without("cache"))
    var o = HmacOver()
    o.feature = .map(vm(
      ("cache", .map(vm(("active", .bool(true)), ("ttl", .int(10000))))),
      ("hmac", .map(vm(("active", .bool(true)))))))
    let w = HmacWire()
    let sdk = try client(o, w)
    _ = direct(sdk, "GET")
    _ = direct(sdk, "GET")
    XCTAssertEqual(w.sent.count, 1, "cache: one request sent")
    XCTAssertEqual(feature(sdk)?.signed, 1, "cache: signed once")
  }

  // A multipart body is one this signer cannot hash without buffering it.
  func testMultipartRefused() throws {
    try skipped(noScheme())
    let h = gp(hmacScheme(), "hmac")
    try skipped(stringify(gp(h, "sign")).contains("bodyhash")
      || stringify(gp(h, "value")).contains("bodyhash")
      ? nil : "this SDK's hmac scheme does not hash the body")
    let w = HmacWire()
    let sdk = try client(HmacOver(), w)
    let res = direct(sdk, "POST", "--x--",
      vm(("content-type", .string("multipart/form-data; boundary=x"))))
    XCTAssertFalse(ok(res), "multipart: refused")
    XCTAssertTrue(message(res).contains("a multipart body"), message(res))
    XCTAssertEqual(w.sent.count, 0, "multipart: nothing sent")
    XCTAssertEqual(feature(sdk)?.signed, 0, "multipart: signed none")
    XCTAssertEqual(feature(sdk)?.refused, 1, "multipart: refused once")

    // A body the transport reads while sending is refused the same way, unread.
    final class Reads { var count = 0 }
    let reads = Reads()
    let reader: () throws -> Data? = { reads.count += 1; return nil }
    let streamed = sdk.direct(vm(("method", .string("POST")), ("path", .string(PATH)),
      ("body", .nat(reader))))
    XCTAssertFalse(ok(streamed), "stream: refused")
    XCTAssertEqual((streamed.entries["err"]?.asNative as? ProjectNameError)?.code, "hmac_body")
    XCTAssertTrue(message(streamed).contains("a stream body cannot be hashed without buffering it"),
      message(streamed))
    XCTAssertEqual(reads.count, 0, "stream: never read")
    XCTAssertEqual(w.sent.count, 0, "stream: nothing sent")
    XCTAssertEqual(feature(sdk)?.signed, 0, "stream: signed none")
    XCTAssertEqual(feature(sdk)?.refused, 2, "stream: refused once more")
  }

  func testSeamInTestModeOnly() throws {
    try skipped(noScheme())
    let w1 = HmacWire()
    let w2 = HmacWire()
    let w3 = HmacWire()
    _ = try direct(client(HmacOver(), w1), "GET")
    _ = try direct(client(HmacOver(), w2), "GET")
    XCTAssertEqual(w1.header(0, header()), w2.header(0, header()),
      "seam: the same signature twice in test mode")

    var o = HmacOver()
    o.live = true
    _ = try direct(client(o, w3), "GET")
    let live = w3.header(0, header())
    XCTAssertNotNil(live, "seam: live signs")
    XCTAssertNotEqual(live, w1.header(0, header()), "seam: live signs afresh")
    XCTAssertFalse((live ?? "").contains(NONCE), "seam: live ignores the nonce option")
  }

  func testTestClientUnsigned() throws {
    try skipped(noScheme())
    var o = HmacOver()
    o.apikey = ""
    o.secret = ""
    let w = HmacWire()
    let sdk = try client(o, w)
    XCTAssertTrue(ok(direct(sdk, "GET")), "unsigned: the request completes")
    XCTAssertNil(w.header(0, header()), "unsigned: no signature")
    XCTAssertEqual(feature(sdk)?.signed, 0, "unsigned: signed none")
    XCTAssertEqual(feature(sdk)?.refused, 0, "unsigned: refused none")
  }

  // Switched off by name: an empty map keeps a model default that turns it on.
  // Where the project requires the credential the client is refused; else it
  // sends the request unsigned, and the refusal names the feature.
  func testLiveWithoutFeatureRefusedOnlyWhereItsCredentialIsRequired() throws {
    try skipped(noScheme())
    var o = HmacOver()
    o.live = true
    o.feature = .map(vm(("hmac", .map(vm(("active", .bool(false)))))))
    if hmacRequired() {
      XCTAssertThrowsError(try client(o, HmacWire())) { error in
        let err = error as? ProjectNameError
        XCTAssertEqual("hmac_inactive", err?.code, String(describing: error))
        let why = err?.message ?? String(describing: error)
        XCTAssertTrue(why.contains("signs every request"), why)
      }
      return
    }
    o.statuses = [401]
    let w = HmacWire()
    let sdk = try client(o, w)
    let utility = sdk.getUtility()
    let point = vm(
      ("parts", .list(VList())), ("args", .map(vm(("params", .list(VList()))))),
      ("params", .list(VList())), ("alias", .map(VMap())), ("transform", .map(VMap())))
    let ctx = utility.makeContext(["opname": "list", "point": point], sdk.getRootCtx())
    _ = try utility.makeSpec(ctx)
    _ = try utility.makeRequest(ctx)
    _ = try utility.makeResponse(ctx)
    XCTAssertEqual(w.sent.count, 1, "unsigned: one request sent")
    XCTAssertNil(w.header(0, header()), "unsigned: no signature")
    XCTAssertEqual(401, ctx.result?.status)
    let said = (ctx.result?.err as? ProjectNameError)?.message ?? ""
    XCTAssertTrue(said.hasSuffix(": the hmac feature is not active"), said)
    print("hmac: a client without the feature constructed and its 401 named the feature")
  }

  func testNothingReachesADiagnostic() throws {
    try skipped(noScheme())
    let canary = ["CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4"]
    var o = HmacOver()
    o.apikey = canary[0]
    o.secret = canary[1]
    o.statuses = [200, 401, 200, 401]
    let w = HmacWire()
    let sdk = try client(o, w)
    var swept = ""
    for body in [nil, POSTED_BODY, nil, POSTED_BODY] {
      let res = direct(sdk, nil == body ? "GET" : "POST", body)
      let err = res.entries["err"]?.asNative as? ProjectNameError
      swept += stringify(.map(res)) + (err.map { stringify(.map($0.record())) } ?? "")
    }
    XCTAssertEqual(w.sent.count, 4, "sweep: every call sent")
    for c in canary {
      XCTAssertFalse(swept.contains(c), c)
      XCTAssertFalse(swept.contains(Data(c.utf8).base64EncodedString()), c)
    }
    for i in 0..<w.sent.count {
      let sig = w.header(i, header())
      XCTAssertNotNil(sig, "sweep: every call signed")
      XCTAssertFalse(swept.contains(sig ?? "\u{0}"), "sweep: a signature was emitted")
    }
  }
}
