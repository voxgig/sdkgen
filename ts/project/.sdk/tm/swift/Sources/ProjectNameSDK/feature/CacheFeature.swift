// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.
// Foundation on Linux has no HMAC: the seeded Hasher over a random per-client
// salt separates header sets within one store without holding a header value.
// It is not a cryptographic commitment.

import Foundation

public final class CacheFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?
  private var salt: [UInt8] = []

  private static let safeMethods: Set<String> = ["GET", "HEAD"]
  private static let unstored: Set<String> = ["no-store", "private", "no-cache"]

  // The store, its order, the total of its entries' sizes and the activity
  // tracking (mirrors the ts client._cache record) change under the lock.
  private let lock = NSLock()
  private var store: [String: CacheEntry] = [:]
  private var order: [String] = []
  public var size = 0
  public var hit = 0
  public var miss = 0
  public var bypass = 0

  private final class CacheEntry {
    var expiry: Int64 = 0
    var scope: String = ""
    var size = 0
    var snapshot: CacheSnapshot = CacheSnapshot()
  }

  private final class CacheSnapshot {
    var status: Int = 0
    var statusText: String = ""
    var headers: VMap = VMap()
    var text: String? = nil
    var url: String? = nil
    var empty = false
    // The body, where it is these values rather than the text.
    var data: Value? = nil
  }

  public override init() {
    super.init()
    version = "0.0.1"
    name = "cache"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    if !active {
      return
    }

    store = [:]
    order = []
    size = 0
    var rng = SystemRandomNumberGenerator()
    salt = (0..<32).map { _ in UInt8.random(in: 0...255, using: &rng) }

    let inner = ctx.utility!.fetcher!

    // A request to another origin is not the API's to keep.
    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      try nil != bareOf(ctx2, url, fetchdef) ? inner(ctx2, url, fetchdef)
        : self.through(ctx2, url, fetchdef, inner)
    }
  }

  private func through(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                       _ inner: FetcherFunc) throws -> Value {
    var method = "GET"
    if let m = fetchdef.entries["method"]?.asString, m != "" {
      method = m.uppercased()
    }

    let methods = foptStrList(options, "methods") ?? ["GET"]
    let cacheable = methods.contains { $0.uppercased() == method }
    if !cacheable {
      if CacheFeature.safeMethods.contains(method) {
        return try inner(ctx, url, fetchdef)
      }
      defer { invalidate(url) }
      return try inner(ctx, url, fetchdef)
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if !isNil(gp(ctx.point, "links")) {
      bypassed()
      return try inner(ctx, url, fetchdef)
    }

    let key = method + " " + url + " " + digest(ctx, fetchdef.entries["headers"])
    let now = foptNow(options)()

    lock.lock()
    if let entry = store[key], entry.expiry > now {
      hit += 1
      lock.unlock()
      return CacheFeature.replay(entry.snapshot, CacheFeature.body(entry.snapshot))
    }
    drop(key)
    lock.unlock()

    let res: Value
    do {
      res = try inner(ctx, url, fetchdef)
    } catch {
      bypassed()
      throw error
    }

    var ttl: Int64 = 0
    if storable(res) {
      ttl = CacheFeature.lifetime(
        gp(res, "headers").asMap ?? VMap(), Int64(foptInt(options, "ttl", 5000)))
    }

    if ttl > 0 {
      let snap = CacheFeature.snapshot(res)
      let data = CacheFeature.keep(snap, res)
      let entry = CacheEntry()
      entry.expiry = now + ttl
      entry.scope = CacheFeature.scope(url)
      entry.size = CacheFeature.sizeOf(snap)
      entry.snapshot = snap
      lock.lock()
      if sizeMax() < Double(entry.size) {
        bypass += 1
      } else {
        put(key, entry)
        miss += 1
      }
      lock.unlock()
      return CacheFeature.replay(snap, data)
    }

    bypassed()
    return res
  }

  // A header that a feature writes anew for each call is no part of the request.
  private func digest(_ ctx: Context, _ headers: Value?) -> String {
    let percall = ctx.out["percall"] as? [String] ?? []
    var pairs: [(String, String)] = []
    if let hm = headers?.asMap {
      for (k, v) in hm.entries {
        if !percall.contains(k) && !isNil(v) {
          pairs.append((k.lowercased(), headerText(k, v)))
        }
      }
    }
    pairs.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    var hasher = Hasher()
    hasher.combine(salt)
    for (k, v) in pairs {
      hasher.combine(k + ":" + v + "\n")
    }
    return String(UInt64(bitPattern: Int64(hasher.finalize())), radix: 16)
  }

  private func bypassed() {
    lock.lock()
    bypass += 1
    lock.unlock()
  }

  private func invalidate(_ url: String) {
    let path = CacheFeature.scope(url)
    let collection = CacheFeature.parent(path)
    lock.lock()
    defer { lock.unlock() }
    for (key, entry) in store
      where CacheFeature.under(entry.scope, path) || entry.scope == collection {
      drop(key)
    }
  }

  // put and drop run under the lock. The oldest entries go first.
  private func put(_ key: String, _ entry: CacheEntry) {
    drop(key)
    let max = foptInt(options, "max", 256)
    while !order.isEmpty
      && (store.count >= max || sizeMax() < Double(size + entry.size)) {
      drop(order[0])
    }
    store[key] = entry
    order.append(key)
    size += entry.size
  }

  private func drop(_ key: String) {
    if let entry = store.removeValue(forKey: key) {
      order.removeAll { $0 == key }
      size -= entry.size
    }
  }

  // No text where the store may hold no entry.
  private func sizeMax() -> Double {
    return foptInt(options, "max", 256) < 1 ? -1 : foptNum(foptMap(options, "size"), "max", 33554432)
  }

  // The configured ttl capped by the response's Cache-Control; zero when the
  // response may not be stored.
  private static func lifetime(_ headers: VMap, _ ttl: Int64) -> Int64 {
    var control = ""
    for (k, v) in headers.entries where k.lowercased() == "cache-control" {
      control = headerText(k, v).lowercased()
    }
    var life = ttl
    for part in control.split(separator: ",", omittingEmptySubsequences: false) {
      let directive = part.trimmingCharacters(in: .whitespaces)
      if unstored.contains(directive) {
        return 0
      }
      if directive.hasPrefix("max-age") {
        var value = directive.dropFirst("max-age".count).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("=") {
          value = value.dropFirst().trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
          if !value.isEmpty, value.count < 16, value.allSatisfy({ $0.isASCII && $0.isNumber }),
             let secs = Int64(value) {
            life = min(life, secs * 1000)
          }
        }
      }
    }
    return life
  }

  private static func scope(_ url: String) -> String {
    var out = String(url.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "?" || $0 == "#" }[0])
    while out.hasSuffix("/") {
      out.removeLast()
    }
    return out
  }

  private static func parent(_ scope: String) -> String {
    let chars = Array(scope)
    var root = 0
    if let scheme = scope.range(of: "://") {
      let after = scope.distance(from: scope.startIndex, to: scheme.upperBound)
      guard let slash = chars[after...].firstIndex(of: "/") else {
        return scope
      }
      root = slash
    }
    let cut = chars.lastIndex(of: "/") ?? 0
    return String(chars[0..<Swift.max(cut, root)])
  }

  private static func under(_ scope: String, _ prefix: String) -> Bool {
    return scope == prefix || scope.hasPrefix(prefix + "/")
  }

  // A body the transport could not read as JSON passes through, for the operation to report.
  // A body that declares another type than JSON, or is too long, passes by unread.
  private func storable(_ res: Value) -> Bool {
    let (status, has) = fresStatus(res)
    // An answer that says when to ask again is none for the request that does.
    if !has || status < 200 || status >= 300 || (202 == status && fresHeader(res, "retry-after").1) {
      return false
    }
    if gp(res, "unreadable") == .bool(true) || !CacheFeature.json(res) {
      return false
    }
    guard let text = gp(res, "body").asString else {
      return true
    }
    return Double(text.utf8.count) <= sizeMax()
  }

  private static func json(_ res: Value) -> Bool {
    let type = Response.headerValue(gp(res, "headers"), "content-type")
    return type.isEmpty || isJsonMedia(.string(type))
  }

  private static func snapshot(_ res: Value) -> CacheSnapshot {
    let snap = CacheSnapshot()

    let (status, has) = fresStatus(res)
    if has {
      snap.status = status
    }
    if let rm = res.asMap {
      if let st = rm.entries["statusText"]?.asString {
        snap.statusText = st
      }
      snap.text = rm.entries["body"]?.asString
      snap.empty = !Response.hasBody(rm)
      let json = rm.entries["json"]?.asNative as? NativeCall0
      if (snap.empty || json == nil) && snap.text == nil {
        releaseBody(res)
      }
      if let headers = rm.entries["headers"]?.asMap {
        for (k, v) in headers.entries {
          snap.headers.entries[k.lowercased()] = v
        }
      }
      snap.url = rm.entries["url"]?.asString
    }

    return snap
  }

  // The body of this answer, once the snapshot has it too. It keeps the text
  // where reading it gives what the answer's json gave, else a copy of those
  // values.
  private static func keep(_ snap: CacheSnapshot, _ res: Value) -> Value {
    let told = !snap.empty && (res.asMap.map(Response.TextJson.unread) ?? false)
    var given: Value = .noval
    if !snap.empty, let f = gp(res, "json").asNative as? NativeCall0 {
      given = f()
    }
    if told {
      return given
    }
    if snap.text != nil {
      let data = body(snap)
      if same(data, given) {
        return data
      }
    }
    snap.data = clone(given)
    return body(snap)
  }

  // A body of one answer's own.
  private static func body(_ snap: CacheSnapshot) -> Value {
    if let data = snap.data {
      return clone(data)
    }
    return (try? readJson(snap.text ?? "")) ?? .noval
  }

  // Whether two bodies are the same in kind, in value and in order. Neither a
  // Value's `==` nor a String's is that exact. What the reader never makes is
  // not the same.
  private static func same(_ a: Value, _ b: Value) -> Bool {
    switch (a, b) {
    case (.noval, .noval), (.null, .null): return true
    case (.bool(let x), .bool(let y)): return x == y
    case (.int(let x), .int(let y)): return x == y
    case (.double(let x), .double(let y)): return x.bitPattern == y.bitPattern
    case (.string(let x), .string(let y)): return x.utf8.elementsEqual(y.utf8)
    case (.list(let x), .list(let y)): return all(x.items, y.items)
    case (.map(let x), .map(let y)):
      return all(x.entries.keys.map { Value.string($0) }, y.entries.keys.map { Value.string($0) })
        && all(x.entries.values, y.entries.values)
    default: return false
    }
  }

  private static func all(_ a: [Value], _ b: [Value]) -> Bool {
    return a.count == b.count && a.indices.allSatisfy { same(a[$0], b[$0]) }
  }

  private static func sizeOf(_ snap: CacheSnapshot) -> Int {
    let size = snap.text?.utf8.count ?? 0
    guard let data = snap.data else {
      return size
    }
    return size + jsonify(data, indent: 0).utf8.count
  }

  // Replay builds a fresh transport-shaped response. Its body is the text the
  // transport read, or bytes when it read none, so a replay offers no text the
  // original did not.
  private static func replay(_ snap: CacheSnapshot, _ data: Value) -> Value {
    let headers = VMap()
    for (k, v) in snap.headers.entries {
      headers.entries[k] = v
    }
    let r = VMap()
    r.entries["status"] = .int(Int64(snap.status))
    r.entries["statusText"] = .string(snap.statusText)
    // Where the answer came from, which the cost feature checks before it reads a price.
    if let url = snap.url {
      r.entries["url"] = .string(url)
    }
    let body = snap.text.map { Value.string($0) } ?? standIn
    r.entries["body"] = snap.empty ? .null : body
    r.entries["json"] = .nat({ () -> Value in data } as NativeCall0)
    r.entries["headers"] = .map(headers)
    return .map(r)
  }
}
