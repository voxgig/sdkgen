// ProjectName SDK utility: fetcher - the default URLSession transport,
// mode/test blocking, and the injectable system.fetch override.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security) && canImport(CryptoKit)
import CryptoKit
import Security
#endif

// Cookies OFF on both sessions: the process-wide session carries the
// process-wide cookie storage, so one call's Set-Cookie would come back on
// the next, under a different credential. Pooling is per configuration and
// is unaffected.
func cookielessConfiguration(bare: Bool = false) -> URLSessionConfiguration {
  let cfg = URLSessionConfiguration.default
  cfg.httpCookieStorage = nil
  cfg.httpShouldSetCookies = false
  cfg.httpCookieAcceptPolicy = .never
  // The shared store would answer another origin's challenge with a credential
  // kept on the machine.
  if bare {
    cfg.urlCredentialStorage = nil
  }
  return cfg
}

// The delegate of a session that requests share, for its pooled connections:
// what comes in for a task goes to the exchange that started it. Every 3xx
// comes back as a response: defaultHttpFetch follows redirects.
private class SharedDelegate: NSObject, URLSessionDataDelegate {
  private let lock = NSLock()
  private var exchanges: [Int: Response.Exchange] = [:]

  func begin(_ session: URLSession, _ request: URLRequest, _ exchange: Response.Exchange)
    -> URLSessionDataTask
  {
    let task = session.dataTask(with: request)
    lock.lock()
    defer { lock.unlock() }
    exchanges[task.taskIdentifier] = exchange
    return task
  }

  private func exchange(_ task: URLSessionTask) -> Response.Exchange? {
    lock.lock()
    defer { lock.unlock() }
    return exchanges[task.taskIdentifier]
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    exchange(dataTask)?.headed(response)
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    exchange(dataTask)?.received(data)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    let ended = exchanges.removeValue(forKey: task.taskIdentifier)
    lock.unlock()
    ended?.completed(task.response, error)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

private let manualRedirectSession = URLSession(
  configuration: cookielessConfiguration(),
  delegate: SharedDelegate(), delegateQueue: nil)

// The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
// the authority. Empty is unset; nil for neither.
struct TlsTrust: Hashable {
  let pin: [UInt8]?
  let ca: String
}

func tlsTrust(_ ctx: Context?) throws -> TlsTrust? {
  guard let ctx = ctx else { return nil }
  let text = { (id: String) -> String in
    (option(ctx, OPTION[id]).asString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
  let fingerprint = text("tls.fingerprint")
  let ca = text("tls.ca")
  if fingerprint.isEmpty && ca.isEmpty {
    return nil
  }
  var hex = fingerprint.lowercased()
  if hex.hasPrefix("sha256:") {
    hex.removeFirst(7)
  }
  hex = hex.replacingOccurrences(of: ":", with: "")
  let digits = Array(hex.utf8)
  if !fingerprint.isEmpty && (digits.count != 64 || !hex.allSatisfy({ $0.isHexDigit })) {
    throw ctx.makeError("fetch_tls", optionPath("tls.fingerprint")
      + " is not a SHA-256 fingerprint of 64 hex digits")
  }
  let pin = fingerprint.isEmpty ? nil : stride(from: 0, to: 64, by: 2).map {
    UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)!
  }
  return TlsTrust(pin: pin, ca: ca)
}

#if canImport(Security) && canImport(CryptoKit)
// Verification is replaced, never dropped: under a pin the certificate
// presented must be the pinned one, which becomes the trust's only anchor,
// and SecTrust still checks its name and dates; a ca is the only authority.
private final class TrustDelegate: SharedDelegate {
  let trust: TlsTrust

  init(_ trust: TlsTrust) {
    self.trust = trust
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let server = challenge.protectionSpace.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    completionHandler(verified(server, challenge.protectionSpace.host)
      ? .useCredential : .cancelAuthenticationChallenge,
      URLCredential(trust: server))
  }

  private func verified(_ server: SecTrust, _ host: String) -> Bool {
    SecTrustSetPolicies(server, SecPolicyCreateSSL(true, host as CFString))
    var anchors = pemCertificates(trust.ca)
    if let pin = trust.pin {
      guard let leaf = leafOf(server),
        Array(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)) == pin
      else { return false }
      if trust.ca.isEmpty {
        anchors = [leaf]
      }
    }
    SecTrustSetAnchorCertificates(server, anchors as CFArray)
    SecTrustSetAnchorCertificatesOnly(server, true)
    return SecTrustEvaluateWithError(server, nil)
  }
}

private func leafOf(_ server: SecTrust) -> SecCertificate? {
  if #available(macOS 12.0, iOS 15.0, tvOS 15.0, watchOS 8.0, *) {
    return (SecTrustCopyCertificateChain(server) as? [SecCertificate])?.first
  }
  return SecTrustGetCertificateAtIndex(server, 0)
}

private func pemCertificates(_ pem: String) -> [SecCertificate] {
  pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { block in
    let body = block.components(separatedBy: "-----END CERTIFICATE-----")[0]
      .filter { !$0.isWhitespace }
    return Data(base64Encoded: body).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
  }
}

private let trustSessionsLock = NSLock()
private var trustSessions: [TlsTrust: URLSession] = [:]

private func sessionFor(_ trust: TlsTrust?) throws -> URLSession {
  guard let trust = trust else { return manualRedirectSession }
  trustSessionsLock.lock()
  defer { trustSessionsLock.unlock() }
  if let session = trustSessions[trust] {
    return session
  }
  let session = URLSession(
    configuration: cookielessConfiguration(), delegate: TrustDelegate(trust), delegateQueue: nil)
  trustSessions[trust] = session
  return session
}
#else
// URLSession outside Apple platforms asks no delegate about a server's
// certificate, so nothing here can pin one or name an authority: an https
// request under the tls option is refused rather than sent on the default
// trust, and a supplied system.fetch is the way to make that decision.
private func sessionFor(_ trust: TlsTrust?) throws -> URLSession {
  guard trust == nil else {
    throw ProjectNameError("fetch_tls",
      "tls cannot be honoured: URLSession here asks no delegate about a server's certificate;"
        + " supply options." + optionPath("system.fetch"), nil)
  }
  return manualRedirectSession
}
#endif

let getOnlyEnv = "VOXGIG_GETONLY_GUARD"

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
func getOnlyRefusal(_ fullurl: String, _ method: String) -> ProjectNameError? {
  let upper = method.uppercased()
  if ProcessInfo.processInfo.environment[getOnlyEnv] != "TRUE" || upper == "GET" {
    return nil
  }
  var rest = Substring(fullurl)
  if let scheme = rest.range(of: "://") {
    rest = rest[scheme.upperBound...]
    rest = rest[(rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex)...]
  }
  let path = rest[..<(rest.firstIndex(where: { "?#".contains($0) }) ?? rest.endIndex)]
  return ProjectNameError("fetch_getonly_block",
    "[GET-ONLY GUARD] blocked \(upper) \(path.isEmpty ? "/" : String(path))", nil)
}

func abortError(_ ctx: Context?) -> ProjectNameError {
  ctx?.makeError("request_aborted", "request aborted") ??
    ProjectNameError("request_aborted", "request aborted", nil)
}

// A request that failed once its signal was set failed because of it, whatever
// the transport threw for it.
func abortError(_ ctx: Context, _ err: Error) -> Error {
  ctx.ctrl.cancelled ? abortError(ctx) : err
}

let redirectStatus: Set<Int64> = [301, 302, 303, 307, 308]
let redirectMax = 5
private let credentialHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization"]

// A URL with its text as a browser reads it. Foundation takes and rewrites a
// text by rules that differ between its versions, and a signature can cover it.
struct WireUrl {
  let scheme: String
  // With its "@", or empty.
  let user: String
  // In lower case, an international name in its ASCII form.
  let host: String
  let port: Int
  let path: String
  // With its "?", or empty.
  let query: String

  private var web: Bool { scheme == "http" || scheme == "https" }
  var authority: String { host + (port == ownPort(scheme) ? "" : ":\(port)") }
  var origin: String { web ? scheme + "://" + authority : "" }
  var text: String { web ? scheme + "://" + user + authority + path + query : scheme + ":" + path }
}

private func ownPort(_ scheme: String) -> Int {
  scheme == "https" ? 443 : 80
}

// What is no part of a URL's path, of its query and of a host: with what a
// browser leaves there and Foundation does not take.
private let pathRefused = Set("\"<>[]^`{|}".utf8)
private let queryRefused = Set("\"'<>[\\]^`{|}".utf8)
private let hostRefused = Set("#%/:<>?@[\\]^|".utf8)

private func isHex(_ one: UInt8) -> Bool {
  (0x30...0x39).contains(one) || (0x41...0x46).contains(one) || (0x61...0x66).contains(one)
}

private func escaped(_ bytes: ArraySlice<UInt8>, _ refused: Set<UInt8>) -> String {
  let hex = { (at: Int) in at < bytes.endIndex && isHex(bytes[at]) }
  var out = ""
  for (at, one) in zip(bytes.indices, bytes) {
    let stray = one == UInt8(ascii: "%") && !(hex(at + 1) && hex(at + 2))
    if one <= 0x20 || 0x7f <= one || stray || refused.contains(one) {
      out += "%" + (one < 16 ? "0" : "") + String(one, radix: 16, uppercase: true)
    } else {
      out.unicodeScalars.append(Unicode.Scalar(one))
    }
  }
  return out
}

// A path without its `.` and `..` parts.
private func dotless(_ path: String) -> String {
  let parts = (path.hasPrefix("/") ? path.dropFirst() : path[...])
    .split(separator: "/", omittingEmptySubsequences: false)
  var kept: [Substring] = []
  for (at, part) in parts.enumerated() {
    let plain = part.lowercased().replacingOccurrences(of: "%2e", with: ".")
    if plain == ".." {
      _ = kept.popLast()
    }
    if plain != "." && plain != ".." {
      kept.append(part)
    } else if at == parts.count - 1 {
      kept.append("")
    }
  }
  return "/" + kept.joined(separator: "/")
}

private func hostName(_ bytes: ArraySlice<UInt8>) -> String? {
  let text = String(decoding: bytes, as: UTF8.self)
  if bytes.first == UInt8(ascii: "[") {
    let address = bytes.dropFirst().dropLast()
    let plain = address.allSatisfy { isHex($0) || $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: ".") }
    return bytes.last == UInt8(ascii: "]") && !address.isEmpty && plain ? text.lowercased() : nil
  }
  guard let named = text.removingPercentEncoding,
    !named.utf8.contains(where: { $0 <= 0x20 || $0 == 0x7f || hostRefused.contains($0) })
  else {
    return nil
  }
  let host = named.utf8.allSatisfy({ $0 < 0x80 }) ? named : URL(string: "http://" + named + "/")?.host ?? ""
  return host.isEmpty || !host.utf8.allSatisfy({ $0 < 0x80 && !hostRefused.contains($0) }) ? nil : host.lowercased()
}

// A URL, or a reference from another one, or nil for none. An http URL without
// its two slashes is none.
func readUrl(_ from: WireUrl?, _ text: String?) -> WireUrl? {
  var said = Array((text ?? "").utf8).drop { $0 <= 0x20 }
  while let last = said.last, last <= 0x20 {
    said.removeLast()
  }
  said = said.filter { $0 != 9 && $0 != 10 && $0 != 13 }.prefix { $0 != UInt8(ascii: "#") }

  var named = ""
  if let colon = said.firstIndex(of: UInt8(ascii: ":")), schemed(said[..<colon]) {
    named = String(decoding: said[..<colon], as: UTF8.self).lowercased()
    said = said[(colon + 1)...]
  }
  let scheme = named.isEmpty ? from?.scheme ?? "" : named
  if scheme != "http" && scheme != "https" {
    return named.isEmpty ? nil : WireUrl(scheme: named, user: "", host: "", port: 0,
      path: escaped(said, []), query: "")
  }

  let slash = { (one: UInt8) in one == UInt8(ascii: "/") || one == UInt8(ascii: "\\") }
  var user = from?.user ?? ""
  var host = from?.host ?? ""
  var port = from?.port ?? 0
  let absolute = 2 <= said.count && said.prefix(2).allSatisfy(slash)
  if absolute {
    var authority = said.dropFirst(2).prefix { !slash($0) && $0 != UInt8(ascii: "?") }
    said = said[authority.endIndex...]
    user = ""
    if let mark = authority.lastIndex(of: UInt8(ascii: "@")) {
      user = escaped(authority[...mark], [])
      authority = authority[(mark + 1)...]
    }
    let closed = authority.lastIndex(of: UInt8(ascii: "]")) ?? authority.startIndex
    let colon = authority[closed...].firstIndex(of: UInt8(ascii: ":")) ?? authority.endIndex
    let stated = authority[colon...].dropFirst()
    guard let name = hostName(authority[..<colon]), stated.allSatisfy({ 0x30 <= $0 && $0 <= 0x39 }),
      let number = stated.isEmpty ? ownPort(scheme) : Int(String(decoding: stated, as: UTF8.self)),
      number <= 65535
    else {
      return nil
    }
    host = name
    port = number
  } else if !named.isEmpty {
    return nil
  }

  let mark = said.firstIndex(of: UInt8(ascii: "?")) ?? said.endIndex
  var path = escaped(said[..<mark].map { $0 == UInt8(ascii: "\\") ? UInt8(ascii: "/") : $0 }[...], pathRefused)
  var query = escaped(said[mark...], queryRefused)
  if !absolute, !path.hasPrefix("/"), let base = from {
    query = path.isEmpty && query.isEmpty ? base.query : query
    path = path.isEmpty ? base.path
      : String(base.path[...(base.path.lastIndex(of: "/") ?? base.path.startIndex)]) + path
  }
  return WireUrl(scheme: scheme, user: user, host: host, port: port, path: dotless(path), query: query)
}

private func schemed(_ bytes: ArraySlice<UInt8>) -> Bool {
  let letter = { (one: UInt8) in (0x41...0x5a).contains(one & 0xdf) }
  return letter(bytes.first ?? 0) && bytes.allSatisfy {
    letter($0) || (0x30...0x39).contains($0) || "+-.".utf8.contains($0)
  }
}

// The Location resolved against the URL that answered with it.
func resolveLocation(_ base: String, _ location: String) -> String? {
  readUrl(readUrl(nil, base), location)?.text
}

// What another origin is not sent: the names every client drops, and
// whatever the SDK holds as a secret, by its name or by its value. A call
// with no context is answered from the schema's sensitive names.
private func isCredential(_ ctx: Context?, _ name: String, _ value: Value) -> Bool {
  if credentialHeaders.contains(name.lowercased()) {
    return true
  }
  let secret = ctx?.utility?.cleanSecret ?? cleanSecretUtil
  return secret(ctx ?? Context(nil, nil), name, value)
}

private func withoutCredentials(_ ctx: Context?, _ fetchdef: VMap) -> VMap {
  let copy = VMap(fetchdef.entries)
  if let headers = gp(fetchdef, "headers").asMap {
    var kept = headers.entries
    for key in kept.keys where isCredential(ctx, key, kept[key] ?? .noval) {
      _ = kept.removeValue(forKey: key)
    }
    copy.entries["headers"] = .map(VMap(kept))
  }
  return copy
}

// Whether a request's body is a file, its operation's or one written by a link.
private func sendsFile(_ ctx: Context?, _ fetchdef: VMap) -> Bool {
  carriesFile(ctx) || (!isNil(gp(fetchdef, "body")) &&
    gp(transferOf(ctx, fetchdef), "direction").asString == "write")
}

private func isLeg(_ ctx: Context?, _ fetchdef: VMap) -> Bool {
  gp(transferOf(ctx, fetchdef), "leg").asBool == true
}

// Whether the pipeline reads a request's answer itself: a raw one, and each at
// a link, whose operation answers JSON.
private func unread(_ ctx: Context?, _ fetchdef: VMap) -> Bool {
  isLeg(ctx, fetchdef) || gpath(ctx?.point, "response", "kind").asString == "raw"
}

private func redirects(_ status: Int64, _ headers: Value) -> Bool {
  redirectStatus.contains(status) && !Response.headerValue(headers, "location").isEmpty
}

// URLSession on Linux drops the trailing slash of a Location it follows, so
// redirects are followed here, by followRedirects.
func defaultHttpFetch(_ fullurl: String, _ fetchdef: VMap, _ ctx: Context? = nil) throws -> Value {
  let trust = try tlsTrust(ctx)
  let res = try followRedirects(ctx, fullurl, fetchdef, true) { url, def in
    let held = nil != trust && url.lowercased().hasPrefix("https:") && trustHolds(ctx, url, fullurl, def)
    return try sendOnce(url, def, held ? trust : nil, ctx)
  }
  // A redirect that no one followed is an answer like any other.
  if !unread(ctx, fetchdef), let answer = res.asMap, redirects(gp(res, "status").asInt ?? 0, gp(res, "headers")),
    let next = gp(res, "stream").asNative as? () throws -> Data?
  {
    answer.entries["stream"] = nil
    answer.entries["cancel"] = nil
    return .map(told(answer, try wholeText(next)))
  }
  return res
}

private func wholeText(_ next: () throws -> Data?) throws -> String {
  var all = Data()
  while let chunk = try next() {
    all.append(chunk)
  }
  // Bytes that are not text still reach the unreadable-body error.
  return String(decoding: all, as: UTF8.self)
}

// An answer with its body's text and the JSON in it.
private func told(_ answer: VMap, _ text: String) -> VMap {
  let json = try? readJson(text)
  Response.TextJson.set(answer, text, json ?? .noval)
  answer.entries["unreadable"] = .bool(json == nil)
  return answer
}

private let fileRedirect: Set<Int64> = [301, 302, 307, 308]

// Lets a body go that is not read to its end.
func releaseBody(_ res: Value) {
  (gp(res, "cancel").asNative as? () -> Void)?()
}

// The hop rule, around any fetch. The SDK's own transport follows a GET or
// HEAD, unless the fetch definition says "manual", each hop passing the
// GET-only guard first; past redirectMax hops, or where a body would go to
// another origin, the 3xx is the answer, and another origin is not sent the
// request's credentials. A file transfer, or a request that carries a file,
// is held to the hop rule whatever fetch sends it: the fetch is asked not to
// follow, an answer it followed itself is refused, and a request carrying a
// file never resolves on a redirect.
func followRedirects(
  _ ctx: Context?, _ fullurl: String, _ fetchdef: VMap, _ own: Bool,
  _ send: (String, VMap) throws -> Value
) throws -> Value {
  let gov = governed(ctx, fetchdef)
  let given = gp(fetchdef, "redirect").asString
  let follows = (own || gov) && (given == nil || given == "follow")
  var url = fullurl
  var def = VMap(fetchdef.entries)
  if gov {
    def.entries["redirect"] = .string("manual")
  }
  let raw = gp(def, "method").asString ?? "GET"
  var method = raw.isEmpty ? "GET" : raw.uppercased()
  var hops = 0
  var resign = false
  var left = false
  while true {
    if own, let refused = getOnlyRefusal(url, method) {
      throw refused
    }
    // A signature covers one request, so a hop is signed afresh while the
    // chain stays on the API's origins; once it has left them, no hop is
    // signed, and a bare request never is.
    if resign, !isBare(def), let ctx = ctx, let signer = ctx.client?.signer {
      def = try signer(ctx, url, def)
    }
    // Every attempt and every hop: a file can have grown since the last one.
    if let ctx = ctx {
      try checkEmpty(ctx, def)
    }
    let res = try send(url, def)
    if !follows {
      return res
    }
    let status = gp(res, "status").asInt ?? 0

    // A fetch that followed a redirect itself took the hop out of the rule.
    let landed = gp(res, "url").asString ?? ""
    if gov && (gp(res, "redirected").asBool == true ||
      (!landed.isEmpty && originOf(landed) != originOf(url)))
    {
      releaseBody(res)
      throw redirectRefused(ctx, status, "the transport followed a redirect itself")
    }

    let transfer = transferOf(ctx, def)
    let filed = transfer == nil && carriesFile(ctx) && fileRedirect.contains(status)
    let unfollowed: (String) -> Error = { why in
      releaseBody(res)
      return redirectRefused(ctx, status, why)
    }

    let location = Response.headerValue(gp(res, "headers"), "location")
    guard !location.isEmpty, redirectStatus.contains(status), hops < redirectMax else {
      if filed {
        throw unfollowed(location.isEmpty ? "it names no location" : "it is past the redirect limit")
      }
      return res
    }
    guard let here = readUrl(nil, url), let there = readUrl(here, location) else {
      if filed {
        throw unfollowed("its location is not a URL")
      }
      return res
    }
    let next = there.text
    let cross = here.origin != there.origin
    // A credential crosses origins only between two of the API's own.
    let link = linkOf(ctx, def)
    let leaves = cross && !(apiOrigin(ctx, url, link) && apiOrigin(ctx, next, link))
    left = left || leaves
    resign = !left

    // As a platform would: a 303, or a 301 or 302 to a POST, becomes a GET
    // without the body.
    let seeOther = method != "HEAD" && method != "GET"
    let postMoved = method == "POST" && 307 != status && 308 != status
    let toget = 303 == status ? seeOther : postMoved
    var body = toget ? Value.noval : gp(def, "body")

    if toget && 303 != status && sendsFile(ctx, def) {
      throw unfollowed("it would send the request again without its file")
    }

    // A file transfer, or a body that carries a file, decides each hop for itself.
    let bodyTransfer: VMap? = !isNil(body) && carriesFile(ctx) ? vm(("direction", .string("write"))) : nil
    let hopTransfer = transfer ?? bodyTransfer
    if let deciding = hopTransfer {
      if cross {
        registerCapability(ctx, next)
      }
      let resent = isNil(body) ? (body: Value.noval, spent: false) : resendBody(def)
      if let why = hopRefusal(ctx, deciding, def, here, there) ??
        (resent.spent ? "its body, a stream, cannot be sent again" : nil)
      {
        throw unfollowed(why)
      }
      body = resent.body
    } else if !(toget && gov) && ((method != "GET" && method != "HEAD") || (cross && !isNil(body))) {
      return res
    }

    releaseBody(res)
    let nextdef = leaves ? withoutCredentials(ctx, def) : VMap(def.entries)
    if toget, let headers = gp(nextdef, "headers").asMap {
      let kept = VMap(headers.entries)
      for key in headers.entries.keys where key.lowercased().hasPrefix("content-") {
        _ = kept.entries.removeValue(forKey: key)
      }
      nextdef.entries["headers"] = .map(kept)
    }
    if toget {
      method = "GET"
      nextdef.entries["method"] = .string("GET")
    }
    if isNil(body) {
      _ = nextdef.entries.removeValue(forKey: "body")
    } else {
      nextdef.entries["body"] = body
    }
    def = nextdef
    url = next
    hops += 1
  }
}

private func sendOnce(
  _ fullurl: String, _ fetchdef: VMap, _ trust: TlsTrust?, _ ctx: Context?
) throws -> Value {
  // A request that cannot be sent fails the operation.
  guard let url = URL(string: readUrl(nil, fullurl)?.text ?? fullurl) else {
    throw ProjectNameError("fetch_transport", "the URL could not be parsed", nil)
  }

  var req = URLRequest(url: url)
  req.httpMethod = gp(fetchdef, "method").asString ?? "GET"
  // A bound in milliseconds, for a caller beneath the timeout feature.
  if let ms = gp(fetchdef, "timeout").asDouble, ms > 0 {
    req.timeoutInterval = ms / 1000
  }

  let body = gp(fetchdef, "body")
  var streamedBody: (() throws -> Data?)? = nil
  if let data = sentBytes(body) {
    if body.asNative != nil {
      req.httpBody = data
    } else if !data.isEmpty {
      req.httpBody = data
      if !isBare(fetchdef) {
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      }
    }
  } else if let reader = body.asNative as? (() throws -> Data?) {
    // Read as the connection takes it, by the exchange below.
    streamedBody = reader
  }

  var hasUA = false
  if let headers = gp(fetchdef, "headers").asMap {
    for (k, v) in headers.entries where !isNil(v) {
      if k.lowercased() == "user-agent" { hasUA = true }
      req.setValue(headerText(k, v), forHTTPHeaderField: k)
    }
  }
  // The default User-Agent is recorded with the headers the request sent; a
  // bare request is sent none.
  if !hasUA && !isBare(fetchdef) {
    let agent = "PROJECTUSERAGENT"
    req.setValue(agent, forHTTPHeaderField: "User-Agent")
    if let sent = gp(fetchdef, "headers").asMap {
      sent.entries["user-agent"] = .string(agent)
    }
  }

  // Also per request, so no store reached another way can rewrite the
  // Cookie header set above — an `apiKey in: cookie` scheme sets one.
  req.httpShouldHandleCookies = false

  let raw = unread(ctx, fetchdef)
  let transfer = transferOf(ctx, fetchdef)
  let limits = transferLimits(ctx)
  let watch = transfer == nil || (0 >= limits.connect && 0 >= limits.idle) ? nil :
    TransferWatch(ctx, limits.connect, limits.idle)
  let signal = (gp(fetchdef, "signal").asNative as? () -> Bool) ?? ctx?.ctrl.signal
  let aborted: () -> Error = { abortError(ctx) }

  // A file transfer is read under its connect and idle limits, which replace
  // any deadline on the whole exchange, in a session of its own. So is a bare
  // request, whose session is configured apart.
  let exchange = Response.Exchange(watch, trust)
  let bare = isBare(fetchdef)
  let http = try exchange.start(req, signal, aborted, streamedBody,
    shared: !bare && !raw && transfer == nil && streamedBody == nil, bare: bare)
  let status = http?.statusCode ?? 0

  let resheaders = VMap()
  if let http = http {
    for (k, v) in http.allHeaderFields {
      if let ks = k as? String {
        resheaders.entries[ks.lowercased()] = .string("\(v)")
      }
    }
  }

  let answer = vm(("status", .int(Int64(status))),
    ("statusText", .string(HTTPURLResponse.localizedString(forStatusCode: status))),
    ("headers", .map(resheaders)),
    // Where the answer came from, which the cost feature checks before it reads a price.
    ("url", .string(fullurl)))

  // A raw point's body is read as it arrives: a success's by the raw codec,
  // an error's by the result, to a bound. So is an event stream to a JSON
  // call, by the result, and the body of a redirect, which whoever follows it
  // lets go.
  let reader: () throws -> Data? = { try exchange.next(signal, aborted) }
  if raw || redirects(Int64(status), .map(resheaders)) ||
    ctx.map({ answerReader($0, status, .map(resheaders)).reader }) == "events"
  {
    let release: () -> Void = { exchange.cancel() }
    answer.entries["stream"] = .nat(reader)
    answer.entries["cancel"] = .nat(release)
    return .map(answer)
  }
  return .map(told(answer, try wholeText(reader)))
}

// readJson reads the text of a body, past a byte-order mark at its start: a
// blank one gives none.
func readJson(_ text: String) throws -> Value {
  let marked = text.unicodeScalars.first == "\u{FEFF}"
  let json = marked ? String(text.unicodeScalars.dropFirst()) : text
  if json.allSatisfy({ $0.isWhitespace }) {
    return .noval
  }
  return try JSON.parse(json)
}

func fetcherUtil(_ ctx: Context, _ fullurl: String, _ fetchdef: VMap) throws -> Value {
  guard let client = ctx.client else {
    throw ctx.clientFreed
      ? ctx.makeError("client_freed",
        "Client freed: the ProjectNameSDK client of this context has been dropped (URL was: \"\(fullurl)\")")
      : ctx.makeError("fetch_no_client", "Expected context client.")
  }
  // The steps below read the client from the context again.
  defer { withExtendedLifetime(client) {} }

  let fetchdef = try bareChecked(ctx, fullurl, fetchdef)

  if client.mode != "live" {
    throw ctx.makeError("fetch_mode_block",
      "Request blocked by mode: \"\(client.mode)\" (URL was: \"\(fullurl)\")")
  }

  if featureOption(ctx, "test", "active") == .bool(true) {
    throw ctx.makeError("fetch_test_block",
      "Request blocked as test feature is active (URL was: \"\(fullurl)\")")
  }

  let sysFetch = option(ctx, OPTION["system.fetch"])
  if isNil(sysFetch) {
    return try defaultHttpFetch(fullurl, fetchdef, ctx)
  }

  if let fn = sysFetch.asNative as? SystemFetch {
    let one: (String, VMap) throws -> Value = { url, def in
      if transferOf(ctx, def) == nil {
        return fn(url, def)
      }
      return try timedTransfer(ctx, def) { timed in fn(url, timed) }
    }
    if governed(ctx, fetchdef) {
      return try followRedirects(ctx, fullurl, fetchdef, false, one)
    }
    return try one(fullurl, fetchdef)
  }

  throw ctx.makeError("fetch_invalid", optionPath("system.fetch") + " is not a valid function")
}

// The one way to send a request to another origin: bare, with the headers
// given and nothing of the client's. A credential among them is the link's
// own, sent as stated and masked for its call.
func bareRequest(_ ctx: Context, _ url: String, _ spec: VMap? = nil) throws -> Value {
  let headers = VMap()
  for (name, value) in gp(spec, "headers").asMap?.entries ?? [:] {
    let text = isNil(value) ? "null" : headerText(name, value)
    headers.entries[name.lowercased()] = .string(text)
    if isCredential(ctx, name, .string(text)) {
      stated(ctx, text)
    }
  }
  let method = gp(spec, "method").asString ?? ""
  let fetchdef = vm(("method", .string(method.isEmpty ? "GET" : method.uppercased())),
    ("headers", .map(headers)))
  for key in ["body", "signal", "transfer", "reopen"] where !isNil(gp(spec, key)) {
    fetchdef.entries[key] = gp(spec, key)
  }
  let record = bareOf(nil, url, markBare(url, fetchdef))!
  bareSent(ctx, record, false)
  defer {
    bareSent(ctx, record, true)
  }
  return try ctx.utility!.fetcher(ctx, url, fetchdef)
}

private let schemeToken = try! NSRegularExpression(pattern: "^[A-Za-z][A-Za-z0-9_.+-]*\\s+(\\S+)$")

// The whole value, and the token after a scheme word.
private func stated(_ ctx: Context, _ value: String) {
  guard let add = ctx.utility?.cleanAddCall else {
    return
  }
  add(ctx, .string(value))
  let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
  if let found = schemeToken.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
    let token = Range(found.range(at: 1), in: trimmed)
  {
    add(ctx, .string(String(trimmed[token])))
  }
}


#if canImport(FoundationNetworking)
// URLSession here reads a request body through InputStream's read: this one
// pulls each chunk from the body as the connection asks for it, so the body
// is never held whole.
final class PulledBody: InputStream {
  private let next: () throws -> Data?
  private var pending = Data()
  private var ended = false
  private var status: Stream.Status = .notOpen
  private var failure: Error? = nil

  init(_ next: @escaping () throws -> Data?) {
    self.next = next
    super.init(data: Data())
  }

  override func open() {
    status = .open
  }

  override func close() {
    status = .closed
  }

  override var streamStatus: Stream.Status { status }

  override var streamError: Error? { failure }

  override var hasBytesAvailable: Bool { !ended || !pending.isEmpty }

  override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
    while pending.isEmpty && !ended {
      do {
        if let chunk = try next() {
          pending = Data(chunk)
        } else {
          ended = true
        }
      } catch {
        failure = error
        ended = true
        status = .error
        return -1
      }
    }
    if pending.isEmpty {
      status = .atEnd
      return 0
    }
    let count = Swift.min(len, pending.count)
    pending.copyBytes(to: buffer, count: count)
    pending = pending.subdata(in: count..<pending.count)
    return count
  }
}
#else
// A request body fed to URLSession through a bound pair of streams, a chunk
// at a time on a thread of its own: the pair's buffer and one chunk are all
// that is held.
final class FedBody {
  let input: InputStream
  private let output: OutputStream
  private let next: () throws -> Data?
  private let lock = NSLock()
  private var stopped = false

  init?(_ next: @escaping () throws -> Data?) {
    var reading: InputStream? = nil
    var writing: OutputStream? = nil
    Stream.getBoundStreams(withBufferSize: 65536, inputStream: &reading, outputStream: &writing)
    guard let input = reading, let output = writing else {
      return nil
    }
    self.input = input
    self.output = output
    self.next = next
  }

  // A source that fails ends the request, through failed.
  func start(_ failed: @escaping () -> Void) {
    Thread.detachNewThread { [self] in
      pump(failed)
    }
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
  }

  private var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  private func pump(_ failed: () -> Void) {
    output.open()
    defer { output.close() }
    while !isStopped {
      let chunk: Data?
      do {
        chunk = try next()
      } catch {
        failed()
        return
      }
      guard let data = chunk else {
        return
      }
      let bytes = [UInt8](data)
      var at = 0
      while at < bytes.count {
        if isStopped || output.streamStatus == .error || output.streamStatus == .closed {
          return
        }
        if !output.hasSpaceAvailable {
          Thread.sleep(forTimeInterval: 0.002)
          continue
        }
        let wrote = bytes[at...].withUnsafeBufferPointer { buf -> Int in
          guard let base = buf.baseAddress else { return -1 }
          return output.write(base, maxLength: buf.count)
        }
        if wrote <= 0 {
          return
        }
        at += wrote
      }
    }
  }
}
#endif

extension Response {
  // An answer read as it arrives: URLSession hands each chunk in on its own
  // queue, and the pipeline takes them in order, waiting for the next. Every
  // wait is short, so a caller's cancellation is seen while the body stalls.
  // A request body is sent as the connection takes it. Where URLSession can
  // hold a task back, a reader that falls behind holds the download back.
  final class Exchange: NSObject, URLSessionDataDelegate {
    private static let highWater = 1048576
    private static let lowWater = 262144

    private let watch: TransferWatch?
    private let trust: TlsTrust?
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private let arrived = DispatchSemaphore(value: 0)
    private var chunks: [Data] = []
    private var queued = 0
    private var held = false
    private var finished = false
    private var failure: Error? = nil
    private var answer: URLResponse? = nil
    private var task: URLSessionDataTask? = nil
    #if !canImport(FoundationNetworking)
    private var fed: FedBody? = nil
    #endif

    init(_ watch: TransferWatch? = nil, _ trust: TlsTrust? = nil) {
      self.watch = watch
      self.trust = trust
      super.init()
    }

    // Sends the request, and returns once the headers are in. A shared session
    // keeps its connections for the next request.
    func start(
      _ req: URLRequest, _ signal: (() -> Bool)?, _ aborted: () -> Error,
      _ body: (() throws -> Data?)? = nil, shared: Bool = false, bare: Bool = false
    ) throws -> HTTPURLResponse? {
      // Refuses a trust this platform cannot honour before anything is sent.
      let common = try sessionFor(trust)
      var request = req
      if let reader = body {
        #if canImport(FoundationNetworking)
        request.httpBodyStream = PulledBody(reader)
        // It sends every stream in chunks, which servers refuse beside a
        // length. Its curl does not where the coding is named and left blank.
        if request.value(forHTTPHeaderField: "Content-Length") != nil {
          request.setValue(" ", forHTTPHeaderField: "Transfer-Encoding")
        }
        #else
        if let pair = FedBody(reader) {
          request.httpBodyStream = pair.input
          fed = pair
        } else {
          var all = Data()
          while let chunk = try reader() {
            all.append(chunk)
          }
          request.httpBody = all
        }
        #endif
      }
      let own = shared ? nil : URLSession(
        configuration: cookielessConfiguration(bare: bare), delegate: self, delegateQueue: nil)
      let started = own?.dataTask(with: request)
        ?? (common.delegate as! SharedDelegate).begin(common, request, self)
      lock.lock()
      task = started
      lock.unlock()
      started.resume()
      #if !canImport(FoundationNetworking)
      fed?.start { [weak self] in
        self?.cancel()
      }
      #endif
      own?.finishTasksAndInvalidate()

      while ready.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
        if signal?() == true {
          cancel()
          throw aborted()
        }
        if let lapsed = watch?.lapsed() {
          cancel()
          throw lapsed
        }
      }
      lock.lock()
      defer { lock.unlock() }
      if answer == nil, let failure = failure {
        throw failure
      }
      return answer as? HTTPURLResponse
    }

    // The next chunk of the body, nil at its end. The idle limit times the
    // network from the moment a read waits, never a reader that took its time.
    func next(_ signal: (() -> Bool)?, _ aborted: () -> Error) throws -> Data? {
      var waiting = false
      while true {
        lock.lock()
        if !chunks.isEmpty {
          let chunk = chunks.removeFirst()
          queued -= chunk.count
          if held && queued < Exchange.lowWater {
            held = false
            task?.resume()
          }
          lock.unlock()
          return chunk
        }
        if finished {
          let failed = failure
          lock.unlock()
          if let failed = failed {
            throw failed
          }
          return nil
        }
        lock.unlock()
        if !waiting {
          waiting = true
          watch?.waiting()
        }
        if signal?() == true {
          cancel()
          throw aborted()
        }
        if let lapsed = watch?.lapsed() {
          cancel()
          throw lapsed
        }
        _ = arrived.wait(timeout: .now() + .milliseconds(50))
      }
    }

    func cancel() {
      lock.lock()
      let running = task
      held = false
      lock.unlock()
      #if !canImport(FoundationNetworking)
      fed?.stop()
      #endif
      running?.cancel()
    }

    // Apple's loader holds an answer back until it has the bytes it reads a
    // type from, so there the connect limit runs until then.
    func headed(_ response: URLResponse) {
      lock.lock()
      answer = response
      lock.unlock()
      watch?.moved()
      ready.signal()
    }

    // Held back past the high water mark. URLSession outside Apple platforms
    // cannot pause a transfer it has begun (a suspended task starts it again
    // from nothing), so there the body is queued as it arrives.
    func received(_ data: Data) {
      lock.lock()
      chunks.append(data)
      queued += data.count
      #if !canImport(FoundationNetworking)
      if !held && Exchange.highWater < queued && !finished {
        held = true
        task?.suspend()
      }
      #endif
      lock.unlock()
      watch?.moved()
      arrived.signal()
    }

    func completed(_ response: URLResponse?, _ error: Error?) {
      lock.lock()
      answer = answer ?? response
      finished = true
      failure = error
      lock.unlock()
      #if !canImport(FoundationNetworking)
      fed?.stop()
      #endif
      ready.signal()
      arrived.signal()
    }

    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      headed(response)
      completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      received(data)
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
      totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
      watch?.moved()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      completed(task.response, error)
    }

    // Every 3xx comes back as the answer, as for every other request.
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }

    #if canImport(Security) && canImport(CryptoKit)
    // The tls option is answered as for every other request.
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      didReceive challenge: URLAuthenticationChallenge,
      completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
      guard let trust = trust else {
        completionHandler(.performDefaultHandling, nil)
        return
      }
      TrustDelegate(trust).urlSession(session, task: task, didReceive: challenge,
        completionHandler: completionHandler)
    }
    #endif
  }
}
