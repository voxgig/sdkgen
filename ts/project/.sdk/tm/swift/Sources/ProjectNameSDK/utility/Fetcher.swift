// ProjectName SDK utility: fetcher - the default URLSession transport,
// mode/test blocking, and the injectable system.fetch override.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Cookies OFF on both sessions: the process-wide session carries the
// process-wide cookie storage, so one call's Set-Cookie would come back on
// the next, under a different credential. Pooling is per configuration and
// is unaffected.
private func cookielessConfiguration() -> URLSessionConfiguration {
  let cfg = URLSessionConfiguration.default
  cfg.httpCookieStorage = nil
  cfg.httpShouldSetCookies = false
  cfg.httpCookieAcceptPolicy = .never
  return cfg
}

// Every 3xx comes back as a response: defaultHttpFetch follows redirects.
private final class ManualRedirectDelegate: NSObject, URLSessionTaskDelegate {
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
  delegate: ManualRedirectDelegate(), delegateQueue: nil)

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

let redirectStatus: Set<Int64> = [301, 302, 303, 307, 308]
let redirectMax = 5
private let credentialHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization"]

// The Location resolved against the URL that answered with it.
func resolveLocation(_ base: String, _ location: String) -> String? {
  let trimmed = location.filter { !$0.isWhitespace }
  guard let resolved = URL(string: trimmed, relativeTo: URL(string: base)) else { return nil }
  return String(resolved.absoluteString.prefix { $0 != "#" })
}

private func redirectOrigin(_ url: String) -> String {
  guard let parts = URLComponents(string: url) else { return url }
  let scheme = parts.scheme?.lowercased() ?? ""
  return "\(scheme)://\(parts.host?.lowercased() ?? ""):\(parts.port ?? (scheme == "https" ? 443 : 80))"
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

// URLSession on Linux drops the trailing slash of a Location it follows, so
// redirects are followed here. A GET or HEAD follows one, unless the fetch
// definition says "manual", each hop passing the GET-only guard first; past
// redirectMax hops, or where a body would go to another origin, the 3xx is
// the answer. Another origin is not sent the request's credentials.
func defaultHttpFetch(_ fullurl: String, _ fetchdef: VMap, _ ctx: Context? = nil) throws -> Value {
  let raw = gp(fetchdef, "method").asString ?? "GET"
  var method = raw.isEmpty ? "GET" : raw.uppercased()
  let manual = gp(fetchdef, "redirect").asString == "manual"
  let transfer = transferOf(ctx, fetchdef)
  var url = fullurl
  var def = fetchdef
  var hops = 0
  while true {
    if let refused = getOnlyRefusal(url, method) {
      throw refused
    }
    let res = try sendOnce(url, def, ctx)
    let follow = !manual && (transfer != nil || method == "GET" || method == "HEAD")
    guard follow, hops < redirectMax, let status = gp(res, "status").asInt,
      redirectStatus.contains(status), let location = gp(gp(res, "headers"), "location").asString,
      let next = resolveLocation(url, location)
    else {
      return res
    }
    let cross = redirectOrigin(next) != redirectOrigin(url)

    // A file transfer decides each hop for itself: a 303, or a 301 or 302 to
    // a POST, becomes a GET without the body, as a platform would.
    if let transfer = transfer {
      let toget = 303 == status ? method != "HEAD" && method != "GET" :
        method == "POST" && 307 != status && 308 != status
      let body = toget ? Value.noval : gp(def, "body")
      if cross {
        registerCapability(ctx, next)
      }
      let resent = isNil(body) ? (body: Value.noval, spent: false) : resendBody(def)
      if let why = hopRefusal(ctx, transfer, def, url, next) ??
        (resent.spent ? "its body, a stream, cannot be sent again" : nil)
      {
        (gp(res, "cancel").asNative as? () -> Void)?()
        throw redirectRefused(ctx, status, why)
      }
      (gp(res, "cancel").asNative as? () -> Void)?()
      let nextdef = cross ? withoutCredentials(ctx, def) : VMap(def.entries)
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
      if isNil(resent.body) {
        _ = nextdef.entries.removeValue(forKey: "body")
      } else {
        nextdef.entries["body"] = resent.body
      }
      def = nextdef
    } else if cross {
      if !isNil(gp(def, "body")) {
        return res
      }
      def = withoutCredentials(ctx, def)
    }
    url = next
    hops += 1
  }
}

private func sendOnce(_ fullurl: String, _ fetchdef: VMap, _ ctx: Context?) throws -> Value {
  // A request that cannot be sent fails the operation.
  guard let url = URL(string: fullurl) else {
    throw ProjectNameError("fetch_transport", "the URL could not be parsed", nil)
  }

  var req = URLRequest(url: url)
  req.httpMethod = gp(fetchdef, "method").asString ?? "GET"

  let body = gp(fetchdef, "body")
  if let text = body.asString, text != "" {
    req.httpBody = text.data(using: .utf8)
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
  } else if case .native(let ref) = body {
    if let data = ref.value as? Data {
      req.httpBody = data
    } else if let bytes = ref.value as? [UInt8] {
      req.httpBody = Data(bytes)
    } else if let reader = ref.value as? (() throws -> Data?) {
      // A data task sends a body it holds whole, so a streamed body is read
      // here, at the request, rather than as the connection takes it.
      var all = Data()
      while let chunk = try reader() {
        all.append(chunk)
      }
      req.httpBody = all
    }
  }

  var hasUA = false
  if let headers = gp(fetchdef, "headers").asMap {
    for (k, v) in headers.entries {
      if let sv = v.asString {
        if k.lowercased() == "user-agent" { hasUA = true }
        req.setValue(sv, forHTTPHeaderField: k)
      }
    }
  }
  // The default User-Agent is recorded with the headers the request sent.
  if !hasUA {
    let agent = "PROJECTUSERAGENT"
    req.setValue(agent, forHTTPHeaderField: "User-Agent")
    if let sent = gp(fetchdef, "headers").asMap {
      sent.entries["user-agent"] = .string(agent)
    }
  }

  // Also per request, so no store reached another way can rewrite the
  // Cookie header set above — an `apiKey in: cookie` scheme sets one.
  req.httpShouldHandleCookies = false

  let raw = gpath(ctx?.point, "response", "kind").asString == "raw"
  let transfer = transferOf(ctx, fetchdef)
  let limits = transferLimits(ctx)
  let watch = transfer == nil || (0 >= limits.connect && 0 >= limits.idle) ? nil :
    TransferWatch(ctx, limits.connect, limits.idle)
  let signal = ctx?.ctrl.signal
  let aborted: () -> Error = {
    ctx?.makeError("request_aborted", "The request was aborted.") ??
      ProjectNameError("request_aborted", "The request was aborted.", nil)
  }

  var respData: Data? = nil
  var http: HTTPURLResponse? = nil
  var exchange: Response.Exchange? = nil

  // A file transfer is read as it arrives, under its connect and idle
  // limits, which replace any deadline on the whole exchange.
  if raw || transfer != nil {
    let streamed = Response.Exchange(watch)
    http = try streamed.start(req, signal, aborted)
    exchange = streamed
  } else {
    final class FetchBox: @unchecked Sendable {
      var data: Data?
      var resp: URLResponse?
      var err: Error?
    }
    let box = FetchBox()
    let sem = DispatchSemaphore(value: 0)
    let task = manualRedirectSession.dataTask(with: req) { d, r, e in
      box.data = d; box.resp = r; box.err = e; sem.signal()
    }
    task.resume()
    sem.wait()

    if let e = box.err { throw e }

    respData = box.data
    http = box.resp as? HTTPURLResponse
  }

  let status = http?.statusCode ?? 0

  let resheaders = VMap()
  if let http = http {
    for (k, v) in http.allHeaderFields {
      if let ks = k as? String {
        resheaders.entries[ks.lowercased()] = .string("\(v)")
      }
    }
  }

  // A raw success body is the raw codec's to read as it arrives; any other
  // answer to a raw point is read whole, as every answer is.
  if let streamed = exchange {
    if raw, 200 <= status, status < 300 {
      let reader: () throws -> Data? = { try streamed.next(signal, aborted) }
      let release: () -> Void = { streamed.cancel() }
      let m = VMap()
      m.entries["status"] = .int(Int64(status))
      m.entries["statusText"] = .string(HTTPURLResponse.localizedString(forStatusCode: status))
      m.entries["headers"] = .map(resheaders)
      m.entries["stream"] = .nat(reader)
      m.entries["cancel"] = .nat(release)
      return .map(m)
    }
    var all = Data()
    while let chunk = try streamed.next(signal, aborted) {
      all.append(chunk)
    }
    respData = all
  }

  // Bytes that are not text still reach the unreadable-body error.
  let bodyText = respData.map { String(decoding: $0, as: UTF8.self) } ?? ""

  var jsonBody: Value = .noval
  var unreadable = false
  if !bodyText.allSatisfy({ $0.isWhitespace }) {
    if let parsed = try? JSON.parse(bodyText) { jsonBody = parsed } else { unreadable = true }
  }
  let captured = jsonBody

  let m = VMap()
  m.entries["status"] = .int(Int64(status))
  m.entries["statusText"] = .string(HTTPURLResponse.localizedString(forStatusCode: status))
  m.entries["headers"] = .map(resheaders)
  m.entries["json"] = .nat({ () -> Value in captured } as NativeCall0)
  m.entries["body"] = .string(bodyText)
  m.entries["unreadable"] = .bool(unreadable)
  return .map(m)
}

func fetcherUtil(_ ctx: Context, _ fullurl: String, _ fetchdef: VMap) throws -> Value {
  if ctx.client!.mode != "live" {
    throw ctx.makeError("fetch_mode_block",
      "Request blocked by mode: \"\(ctx.client!.mode)\" (URL was: \"\(fullurl)\")")
  }

  let options = ctx.client!.optionsMap()
  if gpath(options, "feature", "test", "active") == .bool(true) {
    throw ctx.makeError("fetch_test_block",
      "Request blocked as test feature is active (URL was: \"\(fullurl)\")")
  }

  let sysFetch = gpath(options, "system", "fetch")
  if isNil(sysFetch) {
    return try defaultHttpFetch(fullurl, fetchdef, ctx)
  }

  if let fn = sysFetch.asNative as? SystemFetch {
    return transferOf(ctx, fetchdef) == nil ? fn(fullurl, fetchdef) :
      try timedTransfer(ctx, fetchdef) { def in fn(fullurl, def) }
  }

  throw ctx.makeError("fetch_invalid", "system.fetch is not a valid function")
}


extension Response {
  // An answer read as it arrives: URLSession hands each chunk in on its own
  // queue, and the pipeline takes them in order, waiting for the next. Every
  // wait is short, so a caller's cancellation is seen while the body stalls.
  final class Exchange: NSObject, URLSessionDataDelegate {
    private let watch: TransferWatch?
    private let lock = NSLock()
    private let headed = DispatchSemaphore(value: 0)
    private let arrived = DispatchSemaphore(value: 0)
    private var chunks: [Data] = []
    private var finished = false
    private var failure: Error? = nil
    private var answer: URLResponse? = nil
    private var task: URLSessionDataTask? = nil

    init(_ watch: TransferWatch? = nil) {
      self.watch = watch
      super.init()
    }

    // Sends the request, and returns once the headers are in.
    func start(_ req: URLRequest, _ signal: (() -> Bool)?, _ aborted: () -> Error) throws
      -> HTTPURLResponse?
    {
      let session = URLSession(configuration: cookielessConfiguration(), delegate: self,
        delegateQueue: nil)
      let started = session.dataTask(with: req)
      lock.lock()
      task = started
      lock.unlock()
      started.resume()
      session.finishTasksAndInvalidate()

      while headed.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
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

    // The next chunk of the body, nil at its end.
    func next(_ signal: (() -> Bool)?, _ aborted: () -> Error) throws -> Data? {
      while true {
        lock.lock()
        if !chunks.isEmpty {
          let chunk = chunks.removeFirst()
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
      lock.unlock()
      running?.cancel()
    }

    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      lock.lock()
      answer = response
      lock.unlock()
      watch?.moved()
      headed.signal()
      completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      lock.lock()
      chunks.append(data)
      lock.unlock()
      watch?.moved()
      arrived.signal()
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
      totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
      watch?.moved()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      lock.lock()
      finished = true
      failure = error
      lock.unlock()
      headed.signal()
      arrived.signal()
    }

    // Every 3xx comes back as the answer, as for every other request.
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
}
