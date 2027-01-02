// The transport of a shared case: what it holds each request against, and how it
// answers it.

import Foundation

@testable import ProjectNameSdk

class CorpusWire {

  // The client's own secrets, and what the signature of every link begins with.
  static let canary = "canary-t7Yh3Kq9"
  static let key = "cred-t5Rw8Zp1"
  static let secret = "cred-u6Sx9Aq2"
  static let cookie = "sid-w5Nc8Jd2"
  static let own = [key, secret, Data((key + ":" + secret).utf8).base64EncodedString(), cookie]
  static let stem = String(CorpusCase.signature(0).dropLast())

  private static let adds: Set<String> = ["accept", "accept-encoding", "connection", "content-length", "host", "user-agent"]

  let kase: VMap

  // What of the client's own the API was sent first, as it is then to be each time.
  private var first: String?

  // What a step has yet to send, and the number of the step and of its request. An
  // attempt that its call has given up on may go on beside the next.
  private let lock = NSRecursiveLock()
  private var wire: [Value] = []
  private var step = 0
  private var request = 0
  private var notes: [String] = []
  private var logged = ""

  init(_ kase: VMap) {
    self.kase = kase
  }

  // Holds a request against the one expected, and says whether it leaves the API's origin.
  func check(_ want: VMap, _ got: CorpusCase.Got) throws -> Bool {
    throw BinaryTest.Failed(description: "no such check")
  }

  func reply(_ req: VMap, _ res: VMap, _ got: CorpusCase.Got) throws -> VMap {
    return res
  }

  private func held<T>(_ run: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try run()
  }

  func note(_ kind: String, _ whats: [String]) {
    held { notes.append(contentsOf: whats.map { "\(kind): step \(step) request \(request): \($0)" }) }
  }

  var found: [String] { held { notes } }

  var left: Int { held { wire.count } }

  var lines: String { held { logged } }

  func say(_ line: String) {
    held { logged += line + "\n" }
  }

  // The requests that the step is to send, with their answers.
  func expect(_ wire: [Value]) {
    held { self.wire = wire }
  }

  func next(_ wire: [Value]) {
    held {
      step += 1
      request = 0
      self.wire = wire
    }
  }

  // Holds what a request carries against the case. A bare one has nothing of the client's,
  // and no header that neither the case names nor a transport adds.
  private func checkCarried(_ want: VMap, _ got: CorpusCase.Got, _ bare: Bool) {
    let named = CorpusCase.mapOf(.map(want), "headers")
    note("wire", CorpusCase.differs(.map(got.headers), .map(named), "its header"))
    let length = Value.string(String(got.body.count))
    let stated = gp(got.headers, "content-length")
    note("wire", CorpusCase.differs(isNil(stated) ? length : stated, length, "its length"))
    let all = Data((got.url + "\n" + CorpusCase.text(got.headers) + "\n").utf8) + got.body
    note("wire", CorpusCase.misses(all, gp(want, "has"), gp(want, "lacks"), "it"))
    let secrets = CorpusWire.own + [CorpusWire.canary]
    if bare {
      note("bare", got.headers.entries.keys.filter { !CorpusWire.adds.contains($0) && nil == named.entries[$0] }
        .map { "it has a header that no one stated: " + $0 })
      note("bare", CorpusCase.misses(all, .noval, .list(secrets.map { .string($0) }), "it"))
      return
    }
    let has = secrets.filter { nil != all.range(of: Data($0.utf8)) }.joined(separator: ", ")
    let before = held { () -> String in
      first = first ?? has
      return first ?? has
    }
    note("wire", CorpusCase.differs(gp(got.headers, "x-canary"), .string(CorpusWire.canary), "its header x-canary"))
    note("wire", CorpusCase.differs(.string(has), .string(before), "what it has of the client"))
  }

  // The transport of a case: holds each request against the next one expected, and answers it.
  func answer(_ url: String, _ def: VMap) -> Value {
    do {
      return .map(try answered(url, def))
    } catch {
      return .map(vm(("err", .nat(error))))
    }
  }

  private func answered(_ url: String, _ def: VMap) throws -> VMap {
    let next = held { () -> Value? in
      request += 1
      return wire.isEmpty ? nil : wire.removeFirst()
    }
    let headers = lowered(gp(def, "headers"))
    let got = CorpusCase.Got(url: url, method: (gp(def, "method").asString ?? "GET").uppercased(), headers: headers,
      body: try CorpusWire.sent(gp(def, "body")))
    if "bare" == gp(kase, "control").asString {
      headers.entries["x-added"] = .string(CorpusWire.canary)
    }
    guard let expected = next else {
      note("wire", ["it is one more than the case has: " + got.method + " " + url])
      throw BinaryTest.Failed(description: "the case answers no such request")
    }
    let req = CorpusCase.mapOf(expected, "req")
    let res = CorpusCase.mapOf(expected, "res")
    let bare = try sure { () -> Bool in
      let bare = try check(req, got)
      checkCarried(req, got, bare)
      return bare
    }
    // A late answer comes to no call that has been given up on.
    try CorpusWire.late(CorpusCase.count(gp(res, "delay")), fsignal(def))
    if true == gp(res, "lost").asBool {
      throw BinaryTest.Failed(description: "the connection was lost")
    }
    return try sure {
      let said = try reply(req, res, got)
      return CorpusWire.stated(said, CorpusCase.bytesOf(kase, gp(said, "body")), bare, lowered(gp(said, "headers")))
    }
  }

  // A fault of the runner's own, which an SDK would take for a lost request.
  private func sure<T>(_ run: () throws -> T) throws -> T {
    do {
      return try run()
    } catch {
      note("wire", ["the runner failed: " + CorpusCase.quoted(error)])
      throw error
    }
  }

  static func sent(_ body: Value) throws -> Data {
    guard let reader = body.asNative as? () throws -> Data? else {
      return bytesOf(body) ?? Data((body.asString ?? "").utf8)
    }
    var out = Data()
    while let chunk = try reader() {
      out.append(chunk)
    }
    return out
  }

  private func lowered(_ headers: Value) -> VMap {
    let out = VMap()
    for (name, value) in headers.asMap?.entries ?? [:] {
      out.entries[name.lowercased()] = .string(headerText(name, value))
    }
    return out
  }

  private static func late(_ ms: Int64, _ signal: (() -> Bool)?) throws {
    let end = Date().addingTimeInterval(Double(ms) / 1000)
    while Date() < end {
      if true == signal?() {
        throw BinaryTest.Failed(description: "the call was given up on")
      }
      Thread.sleep(forTimeInterval: 0.002)
    }
  }

  // The transport reads what the API answers as text, and hands on any other body unread.
  private static func stated(_ said: VMap, _ body: Data, _ bare: Bool, _ headers: VMap) -> VMap {
    let status = nil == said.entries["status"] ? 200 : CorpusCase.count(gp(said, "status"))
    let out = vm(("status", .int(status)), ("statusText", .string(200 == status ? "OK" : "Status \(status)")),
      ("headers", .map(headers)))
    if body.isEmpty {
      return out
    }
    if bare || (true != gp(headers, "content-type").asString?.contains("json") && status < 300) {
      var pending: Data? = body
      let once: () throws -> Data? = {
        defer { pending = nil }
        return pending
      }
      out.entries["stream"] = .nat(once)
      return out
    }
    let text = String(decoding: body, as: UTF8.self)
    let parsed = try? JSON.parse(text)
    out.entries["body"] = .string(text)
    out.entries["json"] = .nat({ () -> Value in parsed ?? .noval } as NativeCall0)
    out.entries["unreadable"] = .bool(nil == parsed)
    return out
  }
}
