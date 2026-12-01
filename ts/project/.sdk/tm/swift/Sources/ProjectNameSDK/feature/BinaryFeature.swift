// ProjectName SDK feature: binary - an entity's bytes moved through its
// binary handle: ranges, conditional requests, verified downloads into memory
// or a plugin's sink, uploads from any source, progress and cancellation.
// Each call is one run of the entity's own operation.

import Foundation

// The binary feature's plugins, as the generated feature-plugin table holds
// them: each sets what it provides, so a trimmed plugin leaves nothing behind.
public struct BinaryPlugin {
  public typealias Sink = (write: (Data) throws -> Void, commit: () throws -> Void, abort: () -> Void)
  public typealias Hasher = (update: (Data) -> Void, digest: () -> String)

  public let name: String
  public var source: ((Context, Any, Int64?, String?, String?) throws -> BinarySourceBase)? = nil
  public var sink: ((Context, Any) throws -> Sink)? = nil
  public var target: ((Context, String, Bool) throws -> String)? = nil
  public var folder: ((Context, String) throws -> String)? = nil
  public var inside: ((Context, String, String) throws -> String)? = nil
  public var fileSink: ((Context, String, Bool) throws -> Sink)? = nil
  public var hasher: ((String) -> Hasher)? = nil

  public init(name: String) {
    self.name = name
  }
}

public final class BinaryFeature: BaseFeature, BinaryTransfers {
  private static let progressInterval = 0.1
  private static let digests = ["sha-512", "sha-256"]

  // What a body must add up to: its declared length, else a bound named by the
  // option that sets it, and the digest to verify.
  private struct Expected {
    let length: Int64?
    let cap: Int64?
    let capName: String
    let algorithm: String?
    let value: String?
  }

  // The mark a transfer record of this feature's carries, by identity: no
  // table of records outlives one, and an object's identifier, reused once
  // it is gone, is never what tells them apart.
  private final class Mark {
    weak var owner: BinaryFeature?

    init(_ owner: BinaryFeature) {
      self.owner = owner
    }
  }

  // A deferred download's chunks, out of the transfer record that would hold
  // them in a cycle.
  private final class Holder {
    var chunks: (() throws -> Data?)? = nil
    var release: (() -> Void)? = nil
    var op = ""
  }

  private var options = VMap()
  private var plugins: [String: BinaryPlugin] = [:]
  private let lock = NSLock()

  public override init() {
    super.init()
    version = "0.1.0"
    name = "binary"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    self.options = options
    active = foptBool(options, "active", false)
    plugins = [:]
    for plugin in SdkConfig.featurePlugins(name) {
      if let one = plugin as? BinaryPlugin {
        plugins[one.name] = one
      }
    }
    if active {
      ctx.client?.binaryTransfers = self
    }
  }

  public func has(_ plugin: String) -> Bool {
    return plugins[plugin] != nil
  }

  public func source(
    _ ctx: Context, _ kind: String, _ from: Any, _ size: Int64?, _ name: String?, _ type: String?
  ) throws -> BinarySourceBase {
    let plugin = kind == "stream" ? plugins["stream"] : plugins["fs"]
    guard let make = plugin?.source else {
      throw ctx.makeError("binary_feature_inactive", "BinarySource." + kind + "() needs the binary " +
        "feature's " + (kind == "stream" ? "stream" : "fs") + " plugin, which this SDK does not have active.")
    }
    return try make(ctx, from, size, name, type)
  }

  public func info(_ entity: AnyObject, _ slot: String) -> VMap? {
    lock.lock()
    defer { lock.unlock() }
    guard let info = (entity as? ProjectNameEntityBase)?.binaryInfo[slot] else {
      return nil
    }
    return clone(.map(info)).asMap
  }

  // A plain operation that moves bytes is held to the switches too; a transfer
  // of this feature's also gets its headers.
  public override func preRequest(_ ctx: Context) {
    if let way = moves(ctx), fopt(options, way) == .bool(false) {
      ctx.out["request"] = denied(ctx, way)
      return
    }

    guard let transfer = ctx.transfer, isMine(transfer), let spec = ctx.spec else {
      return
    }

    let headers = spec.headers
    func setHeader(_ name: String, _ value: String) {
      for key in headers.entries.keys where key.lowercased() == name {
        _ = headers.entries.removeValue(forKey: key)
      }
      headers.entries[name] = .string(value)
    }

    if transfer.entries["direction"]?.asString == "read" {
      if let range = transfer.entries["range"]?.asMap {
        setHeader("range", BinaryFeature.rangeHeader(range))
      }
      if fopt(options, "identity") != .bool(false) {
        setHeader("accept-encoding", "identity")
      }
    } else if let repr = transfer.entries["reprDigest"]?.asString {
      setHeader("repr-digest", repr)
    }

    if let ifMatch = transfer.entries["ifMatch"]?.asString {
      setHeader("if-match", ifMatch)
    }
    if let ifNoneMatch = transfer.entries["ifNoneMatch"]?.asString {
      setHeader("if-none-match", ifNoneMatch)
    }
  }

  // What an upload's answer says of the stored version.
  public override func preDone(_ ctx: Context) {
    guard let transfer = ctx.transfer, isMine(transfer),
      transfer.entries["direction"]?.asString == "write"
    else {
      return
    }
    BinaryFeature.sent(transfer)
    let info = VMap()
    info.entries["status"] = .int(Int64(ctx.result?.status ?? -1))
    info.entries["size"] = transfer.entries["count"] ?? .int(0)
    let etag = Response.headerValue(.map(ctx.result?.headers ?? VMap()), "etag")
    if !etag.isEmpty {
      info.entries["etag"] = .string(etag)
    }
    transfer.entries["status"] = info.entries["status"]
    transfer.entries["info"] = .map(info)
  }

  public func bytes(_ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?) throws -> Data {
    let memory: (Context, VMap) throws -> BinaryPlugin.Sink = { _, into in
      var all = Data()
      return (
        write: { chunk in all.append(chunk) },
        commit: { into.entries["bytes"] = .nat(all) },
        abort: { all = Data() })
    }
    let transfer = try read(call, opts, ctrl, memory, "memory", Holder())
    return bytesOf(transfer.entries["bytes"] ?? .noval) ?? Data()
  }

  public func stream(_ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?) throws -> BinaryReadStream {
    _ = try plugin(call, "stream", "stream()")
    let holder = Holder()
    let transfer = try read(call, opts, ctrl, nil, "defer", holder)
    record(call, transfer)
    let chunks = BinaryFeature.reported(holder.chunks ?? { nil }, holder.op)
    return BinaryReadStream(chunks, transfer, { holder.release?() })
  }

  public func pipe(_ call: BinaryCall, _ sink: Any, _ opts: VMap?, _ ctrl: VMap?) throws {
    let plugin = try self.plugin(call, "stream", "pipe()")
    guard let make = plugin.sink else {
      throw call.ctx.makeError("binary_sink_required", "pipe() takes an OutputStream or a (Data) -> Void.")
    }
    let target = try make(call.ctx, sink)
    _ = try read(call, opts, ctrl, { _, _ in target }, "sink", Holder())
  }

  public func save(_ call: BinaryCall, _ path: String, _ opts: VMap?, _ ctrl: VMap?) throws {
    let plugin = try self.plugin(call, "fs", "save()")
    try allowed(call)
    let overwrite = opts?.entries["overwrite"] == .bool(true)
    guard let target = plugin.target, let fileSink = plugin.fileSink else {
      throw call.ctx.makeError("binary_feature_inactive", "save() needs the binary feature's fs plugin, " +
        "which this SDK does not have active.")
    }
    let file = try target(call.ctx, path, overwrite)
    _ = try read(call, opts, ctrl, { ctx, _ in try fileSink(ctx, file, overwrite) }, "sink", Holder())
  }

  public func saveInto(_ call: BinaryCall, _ dir: String, _ opts: VMap?, _ ctrl: VMap?) throws {
    let plugin = try self.plugin(call, "fs", "saveInto()")
    try allowed(call)
    let overwrite = opts?.entries["overwrite"] == .bool(true)
    guard let folder = plugin.folder, let inside = plugin.inside, let target = plugin.target,
      let fileSink = plugin.fileSink
    else {
      throw call.ctx.makeError("binary_feature_inactive", "saveInto() needs the binary feature's fs " +
        "plugin, which this SDK does not have active.")
    }
    let into = try folder(call.ctx, dir)
    let given = BinaryFeature.safeName(opts?.entries["name"]?.asString)
    _ = try read(call, opts, ctrl, { ctx, transfer in
      // A name the server gives never replaces a file; overwrite is the caller's, for its own.
      if let served = transfer.entries["info"]?.asMap?.entries["name"]?.asString {
        do {
          let file = try target(ctx, try inside(ctx, into, served), false)
          return try fileSink(ctx, file, false)
        } catch let exists as ProjectNameError where "binary_exists" == exists.code {
          throw ctx.makeError("binary_exists", "The server named the file \"" + served + "\", and a " +
            "file of that name exists: a name the server gives never replaces a file.")
        }
      }
      guard let name = given else {
        throw ctx.makeError("binary_path_refused", "The server gave no usable file name, and " +
          "saveInto() was given none in its name option.")
      }
      let file = try target(ctx, try inside(ctx, into, name), overwrite)
      return try fileSink(ctx, file, overwrite)
    }, "sink", Holder())
  }

  public func put(_ call: BinaryCall, _ source: Any, _ opts: VMap?, _ ctrl: VMap?) throws {
    try allowed(call)
    let transfer = newTransfer(call, opts, ctrl)
    if let src = source as? BinarySourceBase, let size = src.size {
      transfer.entries["total"] = .int(size)
    } else if let data = source as? Data {
      transfer.entries["total"] = .int(Int64(data.count))
    } else if let text = source as? String {
      transfer.entries["total"] = .int(Int64(text.utf8.count))
    }

    if let algorithm = opts?.entries["digest"], !isNil(algorithm) {
      transfer.entries["reprDigest"] = .string(try uploadDigest(call, source, algorithm))
    }

    let reqdata = VMap(call.select.entries)
    if let value = source as? Value {
      reqdata.entries[rawBodyKey] = value
    } else if let text = source as? String {
      reqdata.entries[rawBodyKey] = .string(text)
    } else {
      reqdata.entries[rawBodyKey] = .nat(source)
    }
    _ = try call.run(reqdata, withTransfer(ctrl, transfer))

    BinaryFeature.sent(transfer)
    finish(call, transfer)
  }

  // A body sent from memory is counted whole once its request is answered;
  // a streamed one counted itself as it went.
  private static func sent(_ transfer: VMap) {
    if 0 == (transfer.entries["attempt"]?.asInt ?? 0) {
      transfer.entries["attempt"] = .int(1)
      transfer.entries["count"] = transfer.entries["total"] ?? .int(0)
    }
  }

  private func moves(_ ctx: Context) -> String? {
    if gpath(ctx.point, "response", "kind").asString == "raw",
      gpath(ctx.point, "response", "binary").asBool == true, ctx.transfer != nil
    {
      return "read"
    }
    if (gpath(ctx.point, "body", "kind").asString == "raw" && gpath(ctx.point, "body", "binary").asBool == true)
      || 0 < (ctx.sources?.entries.count ?? 0)
    {
      return "write"
    }
    return nil
  }

  private func denied(_ ctx: Context, _ way: String) -> ProjectNameError {
    return ctx.makeError("binary_denied", "This SDK's binary feature is set not to " +
      (way == "read" ? "download" : "upload") + " bytes (option " + way + ": false).")
  }

  private func allowed(_ call: BinaryCall) throws {
    if fopt(options, call.direction) == .bool(false) {
      throw denied(call.ctx, call.direction)
    }
  }

  private func plugin(_ call: BinaryCall, _ name: String, _ what: String) throws -> BinaryPlugin {
    guard let found = plugins[name] else {
      throw call.ctx.makeError("binary_feature_inactive", what + " needs the binary feature's " + name +
        " plugin, which this SDK does not have active.")
    }
    return found
  }

  private func isMine(_ transfer: VMap) -> Bool {
    return (transfer.entries["mark$"]?.asNative as? Mark)?.owner === self
  }

  private func withTransfer(_ ctrl: VMap?, _ transfer: VMap) -> VMap {
    let merged = ctrl.map { VMap($0.entries) } ?? VMap()
    merged.entries["transfer"] = .map(transfer)
    return merged
  }

  private func newTransfer(_ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?) -> VMap {
    let transfer = vm(
      ("slot", .string(call.slot)), ("direction", .string(call.direction)),
      ("count", .int(0)), ("attempt", .int(0)))
    for key in ["ifMatch", "ifNoneMatch"] {
      if let given = opts?.entries[key]?.asString {
        transfer.entries[key] = .string(given)
      }
    }
    let progress = ctrl?.entries["progress"]?.asNative as? ((VMap) -> Void)
    var last = 0.0
    let tick: (Bool) -> Void = { [weak transfer] final in
      guard let transfer = transfer, let progress = progress else {
        return
      }
      let now = Date().timeIntervalSince1970
      if final || BinaryFeature.progressInterval <= now - last {
        last = now
        let attempt = transfer.entries["attempt"]?.asInt ?? 0
        progress(vm(
          ("slot", transfer.entries["slot"] ?? .noval),
          ("direction", transfer.entries["direction"] ?? .noval),
          ("count", transfer.entries["count"] ?? .int(0)),
          ("total", transfer.entries["total"] ?? .noval),
          ("attempt", .int(attempt)),
          ("restarted", .bool(1 < attempt))))
      }
    }
    transfer.entries["tick"] = .nat(tick)
    transfer.entries["mark$"] = .nat(Mark(self))
    return transfer
  }

  private func read(
    _ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?,
    _ sink: ((Context, VMap) throws -> BinaryPlugin.Sink)?, _ mode: String, _ holder: Holder
  ) throws -> VMap {
    try allowed(call)
    let range = opts?.entries["range"] ?? .noval
    if !isNil(range) && !BinaryFeature.validRange(range) {
      throw call.ctx.makeError("binary_range_invalid", "A range is { start, length } or { last }, " +
        "in whole bytes, with length and last at least 1.")
    }
    let transfer = newTransfer(call, opts, ctrl)
    if let asked = range.asMap {
      transfer.entries["range"] = .map(VMap(asked.entries))
    }
    transfer.entries["acceptWhole"] = .bool(opts?.entries["acceptWhole"] == .bool(true))
    // A stream is handed over when the headers arrive: no count is recorded for it.
    if mode == "defer" {
      transfer.entries["streamed"] = .bool(true)
    }
    let receive: (Context, Response) throws -> Void = { [weak self, weak transfer] ctx, response in
      guard let self = self, let transfer = transfer else {
        return
      }
      try self.receive(ctx, response, transfer, sink, mode, holder)
    }
    transfer.entries["receive"] = .nat(receive)
    defer {
      _ = transfer.entries.removeValue(forKey: "receive")
    }

    _ = try call.run(call.select, withTransfer(ctrl, transfer))

    if mode != "defer" {
      finish(call, transfer)
    }
    return transfer
  }

  // The record first, so the last report sees it.
  private func finish(_ call: BinaryCall, _ transfer: VMap) {
    record(call, transfer)
    (transfer.entries["tick"]?.asNative as? ((Bool) -> Void))?(true)
  }

  private func record(_ call: BinaryCall, _ transfer: VMap) {
    guard let info = transfer.entries["info"]?.asMap else {
      return
    }
    lock.lock()
    defer { lock.unlock() }
    call.entity.binaryInfo[call.slot] = info
  }

  private func receive(
    _ ctx: Context, _ response: Response, _ transfer: VMap,
    _ sink: ((Context, VMap) throws -> BinaryPlugin.Sink)?, _ mode: String, _ holder: Holder
  ) throws {
    let expect: Expected
    do {
      expect = try expectOf(ctx, response, transfer, mode)
    } catch {
      response.cancel?()
      throw error
    }

    holder.op = ctx.op?.name ?? ""
    let chunks = verified(ctx, response, transfer, expect)
    guard let make = sink, mode != "defer" else {
      holder.chunks = chunks
      holder.release = { response.cancel?() }
      return
    }

    let out: BinaryPlugin.Sink
    do {
      out = try make(ctx, transfer)
    } catch {
      response.cancel?()
      throw error
    }

    do {
      while let chunk = try chunks() {
        try out.write(chunk)
      }
      try out.commit()
    } catch {
      out.abort()
      response.cancel?()
      throw error
    }
  }

  // The checks an answer must pass before a byte of it is taken, and what its
  // body must then add up to.
  private func expectOf(_ ctx: Context, _ response: Response, _ transfer: VMap, _ mode: String) throws
    -> Expected
  {
    let headers = response.headers
    let status = response.status
    let info = VMap()
    info.entries["status"] = .int(Int64(status))
    transfer.entries["status"] = .int(Int64(status))
    transfer.entries["info"] = .map(info)

    try fileStatus(ctx, response, true)

    let type = try answeredFile(ctx, headers, fopt(options, "identity") != .bool(false))
    let encoded = !contentCoding(headers).isEmpty
    info.entries["type"] = .string(type)

    let etag = Response.headerValue(headers, "etag")
    if !etag.isEmpty {
      info.entries["etag"] = .string(etag)
    }
    if let name = BinaryFeature.dispositionName(Response.headerValue(headers, "content-disposition")) {
      info.entries["name"] = .string(name)
    }

    var declared: Int64? = nil
    if !encoded {
      switch headerInteger(headers, "content-length") {
      case .value(let n):
        declared = n
      case .unfit:
        throw ctx.makeError("binary_too_large", "response: body declares a length that does not fit " +
          "a safe integer")
      case .undeclared:
        break
      }
    }
    var length = declared
    let range = transfer.entries["range"]?.asMap

    if 206 == status {
      let span = contentRange(Response.headerValue(headers, "content-range"))
      guard let got = span, rangeAnswered(range, span) else {
        throw ctx.makeError("binary_truncated", range.map { asked in
          "The server answered a range other than the one asked for (" +
            BinaryFeature.rangeHeader(asked).replacingOccurrences(of: "bytes=", with: "") + ")."
        } ?? "The server answered part of a file where the whole was asked for.")
      }
      length = got.last - got.first + 1
      let spanInfo = vm(("start", .int(got.first)), ("end", .int(got.last)))
      if let total = got.total {
        spanInfo.entries["total"] = .int(total)
        info.entries["size"] = .int(total)
      }
      info.entries["range"] = .map(spanInfo)
    } else if range != nil && transfer.entries["acceptWhole"] != .bool(true) {
      throw ctx.makeError("binary_range_ignored", "The server answered the whole file where a " +
        "range was asked for; pass acceptWhole: true to take it.")
    } else if let declared = declared {
      info.entries["size"] = .int(declared)
    }

    transfer.entries["total"] = length.map { Value.int($0) } ?? .noval

    let memory = mode == "memory"
    let max = maxBuffer(ctx)
    if memory, let length = length, length > max {
      throw ctx.makeError("binary_too_large", "response: body of \(length) bytes exceeds maxBuffer (\(max) bytes)")
    }

    let named = BinaryFeature.offeredDigest(Response.headerValue(headers, "content-digest")) ??
      BinaryFeature.offeredDigest(206 == status ? "" : Response.headerValue(headers, "repr-digest"))
    // Both digest fields cover the coded bytes (RFC 9530), and a coded answer
    // reaches the SDK decoded: neither can be compared.
    let digest = encoded ? nil : named
    if let digest = digest, digest.invalid {
      throw ctx.makeError("binary_digest_mismatch", "The server's " + digest.algorithm +
        " digest is not a base64 value.")
    }
    let requireDigest = fopt(options, "requireDigest") == .bool(true)
    if digest == nil && requireDigest {
      throw ctx.makeError("binary_digest_required", encoded ? "The server answered a coded file, " +
        "whose digest cannot be verified, and this SDK requires one (option requireDigest)." :
        "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one " +
        "(option requireDigest).")
    }
    if encoded, let named = named, !named.invalid {
      info.entries["digest"] = .map(vm(("algorithm", .string(named.algorithm)), ("verified", .bool(false)),
        ("reason", .string("coded"))))
    }
    let hashing = plugins["digest"]?.hasher != nil
    if let digest = digest {
      if !hashing && requireDigest {
        throw ctx.makeError("binary_feature_inactive", "A digest cannot be verified without the " +
          "binary feature's digest plugin, which this SDK does not have active.")
      }
      info.entries["digest"] = .map(vm(("algorithm", .string(digest.algorithm)), ("verified", .bool(false))))
    }

    let maxBytes = numericOption(fopt(options, "maxBytes"), 1073741824)
    return Expected(
      length: length,
      cap: memory ? max : (length == nil ? maxBytes : nil),
      capName: memory ? "maxBuffer" : "maxBytes",
      algorithm: hashing ? digest?.algorithm : nil,
      value: hashing ? digest?.value : nil)
  }

  // The body's chunks, counted and hashed as they pass; the last read fails
  // when the count or the digest is not what the answer declared.
  private func verified(_ ctx: Context, _ response: Response, _ transfer: VMap, _ expect: Expected)
    -> () throws -> Data?
  {
    let hasher: BinaryPlugin.Hasher? = expect.algorithm.flatMap { algorithm in
      plugins["digest"]?.hasher?(algorithm)
    }
    let tick = transfer.entries["tick"]?.asNative as? ((Bool) -> Void)
    transfer.entries["attempt"] = .int((transfer.entries["attempt"]?.asInt ?? 0) + 1)
    transfer.entries["count"] = .int(0)
    let next = BinaryFeature.bodyChunks(ctx, response)
    var count: Int64 = 0
    var ended = false

    func take() throws -> Data? {
      let got: Data?
      do {
        got = try next()
      } catch {
        throw bodyFailure(ctx, error, count, expect.length)
      }
      if let chunk = got {
        count += Int64(chunk.count)
        transfer.entries["count"] = .int(count)
        if let failed = lengthFailure(ctx, count, expect.length, false) {
          throw failed
        }
        if let cap = expect.cap, cap < count {
          throw ctx.makeError("binary_too_large",
            "response: body is longer than \(expect.capName) (\(cap) bytes)")
        }
        hasher?.update(chunk)
        tick?(false)
        return chunk
      }
      ended = true
      if let failed = lengthFailure(ctx, count, expect.length, true) {
        throw failed
      }
      if let hasher = hasher {
        if hasher.digest() != expect.value {
          throw ctx.makeError("binary_digest_mismatch",
            "The file does not match its " + (expect.algorithm ?? "") + " digest.")
        }
        if let digest = transfer.entries["info"]?.asMap?.entries["digest"]?.asMap {
          digest.entries["verified"] = .bool(true)
        }
      }
      return nil
    }

    // A body that fails is let go.
    return {
      if ended {
        return nil
      }
      do {
        return try take()
      } catch {
        ended = true
        response.cancel?()
        throw error
      }
    }
  }

  // A failure met while the caller reads a stream is the SDK's error, with
  // the prefix every other error of the operation carries.
  private static func reported(_ chunks: @escaping () throws -> Data?, _ op: String) -> () throws -> Data? {
    let prefix = "ProjectNameSDK: " + (op.isEmpty || op == "_" ? "unknown operation" : op) + ": "
    return {
      do {
        return try chunks()
      } catch let err as ProjectNameError {
        if !err.message.hasPrefix(prefix) {
          err.message = prefix + err.message
        }
        throw err
      }
    }
  }

  // Every chunk of a response body: from its reader where it has one, which a
  // cancelled control stops between chunks.
  private static func bodyChunks(_ ctx: Context, _ response: Response) -> () throws -> Data? {
    if let reader = response.stream {
      let signal = ctx.ctrl.signal
      return {
        if signal?() == true {
          response.cancel?()
          throw ctx.makeError("request_aborted", "The request was aborted.")
        }
        return try reader()
      }
    }
    var pending: Data?
    switch response.body {
    case .noval, .null:
      pending = nil
    case .string(let text):
      pending = Data(text.utf8)
    default:
      pending = bytesOf(response.body) ?? Data(itemText(response.body).utf8)
    }
    return {
      let chunk = pending
      pending = nil
      return chunk
    }
  }

  private func uploadDigest(_ call: BinaryCall, _ source: Any, _ algorithm: Value) throws -> String {
    let plugin = try self.plugin(call, "digest", "put() with a digest")
    let ctx = call.ctx
    guard let alg = algorithm.asString, BinaryFeature.digests.contains(alg),
      let hasher = plugin.hasher?(alg)
    else {
      throw ctx.makeError("binary_source_refused", "A digest is sha-256 or sha-512.")
    }
    var src: BinarySourceBase? = source as? BinarySourceBase
    if src == nil, let data = source as? Data {
      src = BinarySource.bytes(data)
    }
    if src == nil, let text = source as? String {
      src = BinarySource.bytes(text)
    }
    guard let replayable = src, replayable.replayable else {
      throw ctx.makeError("binary_source_refused", "A digest is sent only for a source that can be " +
        "read twice: bytes or a file.")
    }
    let next = try replayable.chunks(ctx)
    while let chunk = try next() {
      hasher.update(chunk)
    }
    return alg + "=:" + hasher.digest() + ":"
  }

  // The capture groups of a pattern's first match, any case.
  private static func groups(_ pattern: String, _ text: String) -> [String?]? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
      let found = re.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    else {
      return nil
    }
    return (0..<found.numberOfRanges).map { at in
      Range(found.range(at: at), in: text).map { String(text[$0]) }
    }
  }

  // The name a server gives a file, made safe to join to a directory: its base
  // name, without control, format or reserved characters, no leading dot,
  // never `.` or `..`.
  static func safeName(_ name: String?) -> String? {
    guard let name = name else {
      return nil
    }
    let last = name.unicodeScalars.split(omittingEmptySubsequences: false,
      whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { String(String.UnicodeScalarView($0)) } ?? ""
    var base = String(String.UnicodeScalarView(last.unicodeScalars.filter { !BinaryFeature.unsafeScalar($0) }))
    while let head = base.unicodeScalars.first, head == "." {
      base.unicodeScalars.removeFirst()
    }
    while let tail = base.unicodeScalars.last, tail == "." || tail == " " {
      base.unicodeScalars.removeLast()
    }
    if base.unicodeScalars.allSatisfy({ $0 == "." || $0.properties.isWhitespace }) {
      return nil
    }
    if groups("^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\\.|$)", base) != nil {
      base = "_" + base
    }
    return cutUtf8(base, 255)
  }

  // C0 and C1 controls, the line and paragraph separators, every format
  // character (the bidirectional controls among them) and the reserved.
  private static func unsafeScalar(_ scalar: Unicode.Scalar) -> Bool {
    let code = scalar.value
    return code < 0x20 || (0x7f <= code && code <= 0x9f) || code == 0x2028 || code == 0x2029 ||
      scalar.properties.generalCategory == .format || ":*?\"<>|".unicodeScalars.contains(scalar)
  }

  // The parameters after the disposition type, each a token or a quoted
  // string; the first of a name wins.
  static func dispositionParams(_ header: String) -> [String: String] {
    let text = Array(header.unicodeScalars)
    var params: [String: String] = [:]
    func find(_ scalar: Unicode.Scalar, _ from: Int) -> Int? {
      var i = from
      while i < text.count {
        if text[i] == scalar {
          return i
        }
        i += 1
      }
      return nil
    }
    func string(_ from: Int, _ to: Int) -> String {
      return from < to ? String(String.UnicodeScalarView(text[from..<to])) : ""
    }
    var at = find(";", 0)
    while let semi = at {
      guard let eq = find("=", semi + 1) else {
        break
      }
      if let next = find(";", semi + 1), next < eq {
        at = next
        continue
      }
      let name = string(semi + 1, eq).trimmingCharacters(in: .whitespaces).lowercased()
      var i = eq + 1
      while i < text.count && (text[i] == " " || text[i] == "\t") {
        i += 1
      }
      var value = ""
      if i < text.count && text[i] == "\"" {
        var quoted = String.UnicodeScalarView()
        i += 1
        while i < text.count && text[i] != "\"" {
          if text[i] == "\\" && i + 1 < text.count {
            i += 1
          }
          quoted.append(text[i])
          i += 1
        }
        value = String(quoted)
        at = find(";", i)
      } else {
        at = find(";", i)
        value = string(i, at ?? text.count).trimmingCharacters(in: .whitespaces)
      }
      if params[name] == nil {
        params[name] = value
      }
    }
    return params
  }

  // RFC 6266: an extended `filename*` in UTF-8 wins over a plain `filename`;
  // one that does not decode is passed over.
  static func dispositionName(_ header: String) -> String? {
    let params = dispositionParams(header)
    if let ext = params["filename*"], ext.lowercased().hasPrefix("utf-8'") {
      let rest = ext.dropFirst("utf-8'".count)
      if let quote = rest.firstIndex(of: "'"),
        let decoded = String(rest[rest.index(after: quote)...]).removingPercentEncoding
      {
        return safeName(decoded)
      }
    }
    return safeName(params["filename"])
  }

  // Digest fields: the strongest SHA-2 digest offered, the last of an
  // algorithm counting; one that is not `:<base64>:` is invalid.
  static func offeredDigest(_ header: String) -> (algorithm: String, value: String, invalid: Bool)? {
    var found: [String: String] = [:]
    for item in header.split(separator: ",") {
      let text = String(item)
      guard let eq = text.firstIndex(of: "=") else {
        continue
      }
      let name = text[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
      if !name.isEmpty && name.utf8.allSatisfy({ (0x61 <= $0 && $0 <= 0x7a) || (0x30 <= $0 && $0 <= 0x39) || $0 == 0x2d }) {
        found[name] = String(text[text.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
      }
    }
    let offered = digests.filter { found[$0] != nil }
    if let bad = offered.first(where: { !base64Field(found[$0] ?? "") }) {
      return (algorithm: bad, value: "", invalid: true)
    }
    guard let algorithm = offered.first, let value = found[algorithm] else {
      return nil
    }
    return (algorithm: algorithm, value: String(value.dropFirst().dropLast()), invalid: false)
  }

  // `:<base64>:`, padded, at least one quad.
  static func base64Field(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard 6 <= bytes.count, bytes[0] == 0x3a, bytes[bytes.count - 1] == 0x3a else {
      return false
    }
    let body = Array(bytes[1..<(bytes.count - 1)])
    let pad = body.reversed().prefix(while: { $0 == 0x3d }).count
    guard 0 == body.count % 4, pad <= 2 else {
      return false
    }
    return body.dropLast(pad).allSatisfy { b in
      (0x41 <= b && b <= 0x5a) || (0x61 <= b && b <= 0x7a) || (0x30 <= b && b <= 0x39) || b == 0x2b || b == 0x2f
    }
  }

  static func rangeHeader(_ range: VMap) -> String {
    if let last = range.entries["last"]?.asInt {
      return "bytes=-\(last)"
    }
    let start = range.entries["start"]?.asInt ?? 0
    let length = range.entries["length"]?.asInt ?? 1
    return "bytes=\(start)-\(start + length - 1)"
  }

  // Whole numbers within 2^53 - 1, the last byte asked for among them.
  private static func validRange(_ range: Value) -> Bool {
    guard let given = range.asMap else {
      return false
    }
    let start = given.entries["start"] ?? .noval
    let length = given.entries["length"] ?? .noval
    let last = given.entries["last"] ?? .noval
    func whole(_ value: Value, _ least: Int64) -> Int64? {
      guard let n = value.asInt, least <= n, n <= safeIntegerMax else { return nil }
      return n
    }
    if whole(last, 1) != nil && isNil(start) && isNil(length) {
      return true
    }
    guard let first = whole(start, 0), let size = whole(length, 1), isNil(last) else {
      return false
    }
    return first <= safeIntegerMax - size + 1
  }
}
