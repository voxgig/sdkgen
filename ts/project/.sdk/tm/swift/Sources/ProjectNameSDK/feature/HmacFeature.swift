// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.

import Foundation

public final class HmacFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?
  private var format: VMap?

  // Activity tracking (mirrors the ts client._hmac record).
  private let lock = NSLock()
  private var signedCount = 0
  private var refusedCount = 0

  public override init() {
    super.init()
    version = "0.0.1"
    name = "hmac"
    active = true
  }

  public var signed: Int { lock.lock(); defer { lock.unlock() }; return signedCount }
  public var refused: Int { lock.lock(); defer { lock.unlock() }; return refusedCount }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    if !active {
      return
    }

    format = hmacSigningFormat(ctx)
    guard let format = format else {
      return
    }

    // The signature's header is masked by its name, as a credential header is.
    let header = gp(format, "header").asString ?? ""
    let norm = header.lowercased().replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: "_", with: "")
    if let cfg = ctx.cleancfg, !cfg.keys.contains(where: { norm.contains($0) }) {
      cfg.keys.append(norm)
    }

    let inner = ctx.utility!.fetcher!

    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      try inner(ctx2, url, try self.sign(ctx2, url, fetchdef, format))
    }

    // The base transport asks it to sign each redirect hop it follows itself.
    ctx.client?.signer = { ctx2, url, fetchdef in try self.sign(ctx2, url, fetchdef, format) }
  }

  private func sign(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                    _ format: VMap) throws -> VMap {
    if nil != bareOf(ctx, url, fetchdef) {
      return fetchdef
    }
    let testmode = option(ctx, DERIVED.testmode) == .bool(true)

    let scheme = hmacSigningScheme(ctx)
    // Each read as the secrets feature resolved it, where it is on.
    let secret = heldOption(ctx, slotId(scheme, "secret")).asString ?? ""
    let id = heldOption(ctx, slotId(scheme, "id")).asString ?? ""
    if id.isEmpty || secret.isEmpty {
      if testmode { return fetchdef }
      throw refuse(ctx, "hmac_credential", "the hmac scheme signs with the "
        + hmacSlotPath(scheme, "id") + " and " + hmacSlotPath(scheme, "secret") + " options, and "
        + hmacSlotPath(scheme, id.isEmpty ? "id" : "secret") + " is not set")
    }

    if let scheme = scheme, let digest = uncarriedDigest(scheme) {
      var sdkname = gpath(ctx.config, "main", "name").asString ?? ""
      if sdkname.isEmpty { sdkname = "SDK" }
      throw refuse(ctx, "hmac_digest",
        digestRefusal(sdkname, gp(scheme, "name").asString ?? "", digest))
    }

    let decode = gp(format, "decode").asString ?? ""
    guard let key = hmacKeyBytes(secret, decode) else {
      throw refuse(ctx, "hmac_secret", "the " + hmacSlotPath(scheme, "secret") + " option is not "
        + decode)
    }

    let signParts = hmacParts(format, "sign")
    let valueParts = hmacParts(format, "value")
    let hashed = signParts.contains("bodyhash") || valueParts.contains("bodyhash")
    var body: [UInt8] = []
    if hashed {
      switch hmacBodyBytes(ctx, fetchdef) {
      case .success(let bytes):
        body = bytes
      case .failure(let kind):
        throw refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a "
          + kind.kind + " body cannot be hashed without buffering it")
      }
    }

    var fetchdef = fetchdef
    if signParts.contains("contenttype") || valueParts.contains("contenttype") {
      fetchdef = hmacWithBodyType(fetchdef)
    }

    let seamNonce = testmode ? option(ctx, OPTION["system.nonce"]) : .noval
    let seamNow = testmode ? option(ctx, OPTION["system.now"]) : .noval
    let (host, path, search) = hmacSplitURL(url)
    let nonce = seamNonce.asString ?? hmacEncode(
      hmacRandom(hmacNonceSize(format)), gpath(format, "nonce", "output").asString ?? "")
    let ms: Int64 = seamNow.asDouble.map { Int64($0 * 1000) }
      ?? Int64(Date().timeIntervalSince1970 * 1000)

    var values: [String: String] = [
      "method": (gp(fetchdef, "method").asString ?? "GET").uppercased(),
      "path": "path+query" == gp(format, "path").asString ? path + search : path,
      "query": search.isEmpty ? "" : String(search.dropFirst()),
      "host": host,
      "contenttype": Response.headerValue(gp(fetchdef, "headers"), "content-type"),
      "nonce": nonce,
      "timestamp": hmacStamp(ms, gp(format, "time").asString ?? ""),
      "bodyhash": hashed ? hmacEncode(digestSHA256(body),
        gpath(format, "body", "output").asString ?? "") : "",
      "id": id,
    ]
    values["signature"] = hmacEncode(
      HmacFeature.hmac(key, Array(hmacFill(signParts, values).utf8)),
      gp(format, "output").asString ?? "")

    track(signed: true)
    return hmacWithHeader(fetchdef, gp(format, "header").asString ?? "",
      hmacFill(valueParts, values))
  }

  // HMAC-SHA256: the one digest the vendored crypto carries.
  public static func hmac(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
    hmacSHA256(key, data)
  }

  private func refuse(_ ctx: Context, _ code: String, _ why: String) -> ProjectNameError {
    track(signed: false)
    return ctx.makeError(code, cleanUtil(ctx, .string(why)).asString ?? why)
  }

  private func track(signed: Bool) {
    lock.lock()
    defer { lock.unlock() }
    if signed { signedCount += 1 } else { refusedCount += 1 }
  }
}

// The chosen set's signing scheme; none where the client authenticates some other way.
private func hmacSigningScheme(_ ctx: Context) -> VMap? {
  setSchemes(authSet(ctx)).first(where: { "hmac" == gp($0, "kind").asString })
}

private func hmacSigningFormat(_ ctx: Context) -> VMap? {
  gp(hmacSigningScheme(ctx), "hmac").asMap
}

// Where a caller sets the option a slot of the scheme reads.
private func hmacSlotPath(_ scheme: VMap?, _ slot: String) -> String {
  optionPath(slotId(scheme, slot) ?? slot)
}

private func hmacParts(_ format: VMap, _ key: String) -> [String] {
  (gp(format, key).asList?.items ?? []).map { $0.asString ?? "" }
}

private func hmacFill(_ parts: [String], _ values: [String: String]) -> String {
  parts.enumerated().map { i, part in 0 == i % 2 ? part : (values[part] ?? "") }.joined()
}

private func hmacNonceSize(_ format: VMap) -> Int {
  let n = gpath(format, "nonce", "bytes").asDouble ?? 0
  return 1 <= n ? Int(n) : 16
}

private func hmacRandom(_ n: Int) -> [UInt8] {
  var rng = SystemRandomNumberGenerator()
  return (0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }
}

private struct HmacUnhashable: Error {
  let kind: String
}

// The bytes the transport sends, or the kind of a body it would have to buffer.
// The SDK's own Result class shadows the standard library's.
private func hmacBodyBytes(_ ctx: Context, _ fetchdef: VMap) -> Swift.Result<[UInt8], HmacUnhashable> {
  let type = Response.headerValue(gp(fetchdef, "headers"), "content-type").lowercased()
  if "multipart" == gpath(ctx.point, "body", "kind").asString || type.hasPrefix("multipart/") {
    return .failure(HmacUnhashable(kind: "multipart"))
  }
  let body = gp(fetchdef, "body")
  if isNil(body) {
    return .success([])
  }
  if let text = body.asString {
    return .success(Array(text.utf8))
  }
  if let native = body.asNative {
    if let data = native as? Data { return .success([UInt8](data)) }
    if let bytes = native as? [UInt8] { return .success(bytes) }
    return .failure(HmacUnhashable(kind: "stream"))
  }
  return .success(Array(stringify(body).utf8))
}

private func hmacKeyBytes(_ secret: String, _ decode: String) -> [UInt8]? {
  if "hex" == decode {
    let chars = Array(secret.utf8)
    if chars.isEmpty || 0 != chars.count % 2 { return nil }
    var out: [UInt8] = []
    var i = 0
    while i < chars.count {
      guard let b = UInt8(String(decoding: chars[i..<i + 2], as: UTF8.self), radix: 16) else {
        return nil
      }
      out.append(b)
      i += 2
    }
    return out
  }
  if "base64" == decode {
    return hmacUnbase64(secret)
  }
  return Array(secret.utf8)
}

// As lenient as atob: padding may be left off, never misplaced.
private func hmacUnbase64(_ text: String) -> [UInt8]? {
  var raw = Substring(text)
  while raw.hasSuffix("=") { raw = raw.dropLast() }
  if 1 == raw.count % 4 || 2 < text.count - raw.count { return nil }
  let padded = String(raw) + String(repeating: "=", count: (4 - raw.count % 4) % 4)
  return Data(base64Encoded: padded).map { [UInt8]($0) }
}

private func hmacEncode(_ bytes: [UInt8], _ output: String) -> String {
  if "hex" == output {
    return hexDigest(bytes)
  }
  let b64 = Data(bytes).base64EncodedString()
  if "base64url" != output {
    return b64
  }
  var url = b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
  while url.hasSuffix("=") { url.removeLast() }
  return url
}

private func hmacStamp(_ ms: Int64, _ time: String) -> String {
  if "unixms" == time { return String(ms) }
  if "iso" == time {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    fmt.timeZone = TimeZone(identifier: "UTC")
    return fmt.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
  }
  let s = ms / 1000
  return String(ms < 0 && 0 != ms % 1000 ? s - 1 : s)
}

// The request's host, path and query, the query with its `?`; a bare path has no host.
private func hmacSplitURL(_ url: String) -> (String, String, String) {
  let bare = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    .first.map(String.init) ?? ""
  var host = ""
  var rest = bare
  if let at = bare.range(of: "://") {
    let after = bare[at.upperBound...]
    let end = after.firstIndex { "/" == $0 || "?" == $0 } ?? after.endIndex
    host = String(after[..<end])
    rest = String(after[end...])
  }
  var path = rest
  var search = ""
  if let q = rest.firstIndex(of: "?") {
    path = String(rest[..<q])
    search = String(rest[q...])
  }
  if path.isEmpty { path = "/" }
  if "?" == search { search = "" }
  return (host, path, search)
}

// The type the transport sends a body with when none is given: sendOnce's
// JSON for text, and URLSession's form type for a POST's bytes.
private func hmacWithBodyType(_ fetchdef: VMap) -> VMap {
  if !Response.headerValue(gp(fetchdef, "headers"), "content-type").isEmpty {
    return fetchdef
  }
  let body = gp(fetchdef, "body")
  var type = ""
  if let text = body.asString, !text.isEmpty {
    type = "application/json"
  } else if let native = body.asNative,
    "POST" == (gp(fetchdef, "method").asString ?? "").uppercased(),
    let bytes = (native as? Data).map({ [UInt8]($0) }) ?? (native as? [UInt8]), !bytes.isEmpty {
    type = "application/x-www-form-urlencoded"
  }
  return type.isEmpty ? fetchdef : hmacWithHeader(fetchdef, "content-type", type)
}

// A copy, so the signature never lands in the spec a later attempt starts from.
private func hmacWithHeader(_ fetchdef: VMap, _ name: String, _ value: String) -> VMap {
  let out = VMap()
  for (k, v) in fetchdef.entries { out.entries[k] = v }
  let headers = VMap()
  for (k, v) in gp(fetchdef, "headers").asMap?.entries ?? [:] where name != k.lowercased() {
    headers.entries[k] = v
  }
  headers.entries[name] = .string(value)
  out.entries["headers"] = .map(headers)
  return out
}
