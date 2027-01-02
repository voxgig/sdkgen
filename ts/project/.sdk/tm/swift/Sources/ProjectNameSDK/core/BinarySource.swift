// ProjectName SDK - file content a caller hands the SDK, and the body a
// request streams from it.

import Foundation

// What every source answers: its size when known, whether it can be read
// again for another attempt, and a fresh reader of its content. A source
// serialised anywhere is described, never copied, and never names a path.
// In the data it travels as a native value: `.nat(source)`.
open class BinarySourceBase: CustomStringConvertible {
  public let kind: String
  public let name: String?
  public let type: String?

  public init(kind: String, name: String?, type: String?) {
    self.kind = kind
    self.name = name
    self.type = (type?.isEmpty ?? true) ? nil : type
  }

  open var size: Int64? { nil }

  open var replayable: Bool { false }

  // A source that is not replayable and has been read.
  open var spent: Bool { false }

  // One attempt's reader: each call the next chunk, nil at the end.
  open func chunks(_ ctx: Context) throws -> () throws -> Data? {
    return { nil }
  }

  // A reader from an offset. A source that cannot seek reads past the bytes
  // before it, and is read once either way.
  open func openAt(_ ctx: Context, _ offset: Int64) throws -> () throws -> Data? {
    let next = try chunks(ctx)
    var skip = offset
    return {
      while let chunk = try next() {
        if skip <= 0 {
          return chunk
        }
        if Int64(chunk.count) <= skip {
          skip -= Int64(chunk.count)
          continue
        }
        let rest = Data(chunk.dropFirst(Int(skip)))
        skip = 0
        return rest
      }
      return nil
    }
  }

  // What the source holds open is let go: a request that ended before its
  // body was read leaves nothing of the caller's open.
  open func release() {}

  public func describe() -> VMap {
    let desc = VMap()
    desc.entries["binary$"] = .string(kind)
    if let size = size {
      desc.entries["size"] = .int(size)
    }
    if let type = type {
      desc.entries["type"] = .string(type)
    }
    return desc
  }

  public var description: String { jsonify(.map(describe()), indent: 0) }
}

// Held as given. A string is content, sent as its UTF-8: nothing here reads
// a path.
public final class BinarySource: BinarySourceBase {
  public let data: Data

  init(_ data: Data, _ name: String?, _ type: String?) {
    self.data = data
    super.init(kind: "bytes", name: name, type: type)
  }

  public override var size: Int64? { Int64(data.count) }

  public override var replayable: Bool { true }

  public override func chunks(_ ctx: Context) throws -> () throws -> Data? {
    return try openAt(ctx, 0)
  }

  // Bounded chunks from the offset, so an append of a session holds and
  // copies only its own share of the content.
  public override func openAt(_ ctx: Context, _ offset: Int64) throws -> () throws -> Data? {
    let data = self.data
    var at = data.startIndex + Int(Swift.max(0, Swift.min(offset, Int64(data.count))))
    return {
      if data.endIndex <= at {
        return nil
      }
      let end = Swift.min(at + BinarySource.chunk, data.endIndex)
      let chunk = data.subdata(in: at..<end)
      at = end
      return chunk
    }
  }

  static let chunk = 65536

  // Static, not a client member: an entity named binary owns the client's Binary.
  public static func bytes(_ data: Data, name: String? = nil, type: String? = nil) -> BinarySource {
    return BinarySource(data, name, type)
  }

  public static func bytes(_ data: [UInt8], name: String? = nil, type: String? = nil) -> BinarySource {
    return BinarySource(Data(data), name, type)
  }

  public static func bytes(_ text: String, name: String? = nil, type: String? = nil) -> BinarySource {
    return BinarySource(Data(text.utf8), name, type)
  }

  // Content read as it is sent, once: an input stream, an array of Data or of
  // String, or a () -> Data? returning nil at the end. The stream plugin's.
  public static func stream(
    _ client: ProjectNameSDK, _ stream: Any, size: Int64? = nil, name: String? = nil,
    type: String? = nil
  ) throws -> BinarySourceBase {
    let feature = try plugin(client, "stream", "stream")
    return try feature.source(client.getRootCtx(), "stream", stream, size, name, type)
  }

  // A file named in code, the only path the SDK reads. The fs plugin's.
  public static func path(
    _ client: ProjectNameSDK, _ path: String, name: String? = nil, type: String? = nil
  ) throws -> BinarySourceBase {
    let feature = try plugin(client, "fs", "path")
    return try feature.source(client.getRootCtx(), "path", path, nil, name, type)
  }

  // The file at a URL the caller holds, a String or a URL.
  public static func link(_ client: ProjectNameSDK, _ url: Any?, _ opts: VMap? = nil) throws -> BinaryFar {
    return try links(client, "link").source(client.getRootCtx(), url, opts)
  }

  // Ends the upload session that a slot's token names, with what it holds.
  public static func abort(_ client: ProjectNameSDK, _ token: VMap?, _ ctrl: VMap? = nil) throws {
    try links(client, "abort").abort(client.getRootCtx(), token, ctrl)
  }

  private static func links(_ client: ProjectNameSDK, _ method: String) throws -> BinaryLinks {
    return try plugin(client, "indirect", method).links!
  }

  private static func plugin(_ client: ProjectNameSDK, _ plugin: String, _ method: String) throws
    -> BinaryTransfers
  {
    guard let feature = client.binaryTransfers, feature.has(plugin) else {
      throw client.getRootCtx().makeError("binary_feature_inactive", "BinarySource." + method +
        "() needs the binary feature's " + plugin + " plugin, which this SDK does not have active.")
    }
    return feature
  }
}

// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one. Its parts are Data and
// BinarySourceBase, in wire order.
public final class BodyPlan: CustomStringConvertible {
  public let parts: [Any]
  public let type: String?

  // What the reads of this body leave behind. Only the attempt under way
  // counts: a read that lands after its request is over changes nothing.
  private final class Reads {
    private let lock = NSLock()
    private var attempt = 0
    private var failed: Error? = nil

    var failure: Error? {
      lock.lock()
      defer { lock.unlock() }
      return failed
    }

    func begin(_ change: () -> Void) -> Int {
      lock.lock()
      defer { lock.unlock() }
      attempt += 1
      change()
      return attempt
    }

    func current(_ mine: Int) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return mine == attempt
    }

    func count(_ mine: Int, _ change: () -> (() -> Void)?) -> (() -> Void)? {
      lock.lock()
      defer { lock.unlock() }
      return mine == attempt ? change() : nil
    }

    func fail(_ mine: Int, _ error: Error) {
      lock.lock()
      defer { lock.unlock() }
      if mine == attempt {
        failed = error
      }
    }
  }
  private let reads = Reads()

  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  public var failure: Error? { reads.failure }

  public init(_ parts: [Any], _ type: String?) {
    self.parts = parts
    self.type = type
  }

  public var size: Int64? {
    var total: Int64 = 0
    for part in parts {
      if let source = part as? BinarySourceBase {
        guard let n = source.size else { return nil }
        total += n
      } else if let bytes = part as? Data {
        total += Int64(bytes.count)
      }
    }
    return total
  }

  public var replayable: Bool {
    return parts.allSatisfy { ($0 as? BinarySourceBase)?.replayable ?? true }
  }

  public var spent: Bool {
    return parts.contains { ($0 as? BinarySourceBase)?.spent ?? false }
  }

  public func release() {
    _ = reads.begin {}
    for part in parts {
      (part as? BinarySourceBase)?.release()
    }
  }

  // One attempt's body: each chunk counted into the transfer as it is read.
  public func reader(_ ctx: Context) -> () throws -> Data? {
    return reader(ctx, ctx.transfer)
  }

  // Counts the bytes of the plan's sources into the transfer, not those of a
  // form around them.
  func reader(_ ctx: Context, _ transfer: VMap?) -> () throws -> Data? {
    let reads = self.reads
    let mine = reads.begin {
      if let transfer = transfer {
        transfer.entries["attempt"] = .int((transfer.entries["attempt"]?.asInt ?? 0) + 1)
        transfer.entries["count"] = .int(0)
      }
    }
    let parts = self.parts
    var at = 0
    var current: (() throws -> Data?)? = nil

    func counted(_ chunk: Data, _ size: Int) -> Data {
      let report = reads.count(mine) {
        guard let transfer = transfer else {
          return nil
        }
        transfer.entries["count"] = .int((transfer.entries["count"]?.asInt ?? 0) + Int64(size))
        let due = transfer.entries["due"]?.asNative as? (Bool) -> (() -> Void)?
        return due.flatMap { $0(false) }
      }
      // The caller's callback runs outside the lock: one that waits never
      // holds up the call.
      report?()
      return chunk
    }

    func next() throws -> Data? {
      while true {
        if let reading = current {
          if let chunk = try reading() {
            if !chunk.isEmpty {
              return counted(chunk, chunk.count)
            }
            continue
          }
          current = nil
        }
        if at >= parts.count {
          return nil
        }
        let part = parts[at]
        at += 1
        if let source = part as? BinarySourceBase {
          current = try source.chunks(ctx)
        } else if let bytes = part as? Data, !bytes.isEmpty {
          return counted(bytes, 0)
        }
      }
    }

    return {
      // A transport may read on after its answer, when the source is let go.
      if !reads.current(mine) {
        throw URLError(.requestBodyStreamExhausted)
      }
      do {
        return try next()
      } catch {
        reads.fail(mine, error)
        throw error
      }
    }
  }

  public func describe() -> VMap {
    let desc = VMap()
    desc.entries["binary$"] = .string("stream")
    if let size = size {
      desc.entries["size"] = .int(size)
    }
    if let type = type {
      desc.entries["type"] = .string(type)
    }
    return desc
  }

  public var description: String { jsonify(.map(describe()), indent: 0) }
}

// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
public final class BinaryReadStream {
  private let source: () throws -> Data?
  private let transfer: VMap
  private let stop: () -> Void
  private var done = false

  public init(_ source: @escaping () throws -> Data?, _ transfer: VMap, _ stop: @escaping () -> Void) {
    self.source = source
    self.transfer = transfer
    self.stop = stop
  }

  // What the server said of the file.
  public var info: VMap? { transfer.entries["info"]?.asMap }

  // The next chunk, nil at the end.
  public func read() throws -> Data? {
    if done {
      return nil
    }
    if let chunk = try source() {
      return chunk
    }
    done = true
    (transfer.entries["tick"]?.asNative as? (Bool) -> Void)?(true)
    return nil
  }

  public func readAll() throws -> Data {
    var all = Data()
    while let chunk = try read() {
      all.append(chunk)
    }
    return all
  }

  public func cancel() {
    done = true
    stop()
  }
}

// The run of an entity's own operation a binary handle asks the feature for.
public struct BinaryCall {
  public let entity: ProjectNameEntityBase?
  public let ctx: Context
  public let slot: String
  public let direction: String
  public let select: VMap
  public let run: (VMap, VMap) throws -> Value

  // The operation that the call runs.
  var op = ""

  // The file at a link of the caller's own, in place of an entity.
  var far: BinaryFar? = nil

  // The call that would move the bytes directly, where a link moves them.
  var filed: Filed? = nil

  // Whether an upload in parts makes the call.
  var parts = false

  var name: String { entity?.getName() ?? "link" }

  var match: VMap { clone(.map(entity?.match ?? VMap())).asMap ?? VMap() }

  // What is kept of whose bytes the call moves.
  var held: BinaryHeld { far?.held ?? entity!.binaryHeld }
}

// What the SDK keeps of an entity's bytes, or of those at a link, for as long
// as that one lives.
final class BinaryHeld {
  // A token, in a holder that each slot which keeps the same upload session
  // shares: what ends the session empties it.
  final class Kept {
    var token: VMap? = nil
  }

  // What the last transfer of each slot recorded.
  var info: [String: VMap] = [:]

  // What resumes each slot's last partial download or session upload: `own` is
  // what of it is this slot's, whoever filled the holder.
  var tokens: [String: (kept: Kept, own: VMap)] = [:]

  // An upload session entity's record of its session, which the feature makes.
  var session: AnyObject? = nil
}

// The active binary feature, as the client and the handle reach it.
protocol BinaryTransfers: AnyObject {
  func has(_ plugin: String) -> Bool
  func source(
    _ ctx: Context, _ kind: String, _ from: Any, _ size: Int64?, _ name: String?, _ type: String?
  ) throws -> BinarySourceBase
  func bytes(_ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?) throws -> Data
  func stream(_ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?) throws -> BinaryReadStream
  func pipe(_ call: BinaryCall, _ sink: Any, _ opts: VMap?, _ ctrl: VMap?) throws
  func save(_ call: BinaryCall, _ path: String, _ opts: VMap?, _ ctrl: VMap?) throws
  func saveInto(_ call: BinaryCall, _ dir: String, _ opts: VMap?, _ ctrl: VMap?) throws
  func put(_ call: BinaryCall, _ source: Any, _ opts: VMap?, _ ctrl: VMap?) throws
  func info(_ entity: AnyObject, _ slot: String) -> VMap?
  func token(_ entity: AnyObject, _ slot: String) -> VMap?
  // An upload session entity's send(), token() and resume().
  func sessionSend(_ entity: ProjectNameEntityBase, _ source: Any, _ opts: VMap?, _ ctrl: VMap?) throws
    -> ProjectNameEntityBase
  func sessionToken(_ entity: ProjectNameEntityBase) throws -> VMap
  func sessionResume(_ entity: ProjectNameEntityBase, _ token: VMap) throws -> ProjectNameEntityBase

  // Where a slot's bytes move, as its link states it; none of them moves.
  func link(_ call: BinaryCall, _ opts: VMap?, _ ctrl: VMap?) throws -> VMap

  // The active plugin that moves files by links, or nil.
  var links: BinaryLinks? { get }

  // What plays a session dialect's far end in the mock, or nil where none speaks
  // it at a link.
  func spoken(_ dialect: Value) -> SessionFar?

  // What plays the far end of uploads in parts there, or nil.
  var partsFar: PartsFar? { get }
}

// Files at a caller's own links, and the end of an upload session.
protocol BinaryLinks: AnyObject {
  func source(_ ctx: Context, _ url: Any?, _ opts: VMap?) throws -> BinaryFar
  func abort(_ ctx: Context, _ token: VMap?, _ ctrl: VMap?) throws
}

// A file at a URL the caller holds, moved as a slot handle moves an entity's.
// The plugin that moves files by links says where each call goes.
public class BinaryFar {
  let ctx: Context
  let url: String
  let held = BinaryHeld()

  init(_ ctx: Context, _ url: String) {
    self.ctx = ctx
    self.url = url
  }

  private var feature: BinaryTransfers { ctx.client!.binaryTransfers! }

  private func call(_ direction: String) -> BinaryCall {
    return BinaryCall(entity: nil, ctx: ctx, slot: "", direction: direction, select: VMap(),
      run: { _, _ in .noval }, op: "direct", far: self, filed: Filed("", nil))
  }

  public func bytes(_ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> Data {
    return try feature.bytes(call("read"), opts, ctrl)
  }

  @discardableResult
  public func put(_ source: Any, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryFar {
    try feature.put(call("write"), source, opts, ctrl)
    return self
  }

  public func stream(_ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryReadStream {
    return try feature.stream(call("read"), opts, ctrl)
  }

  public func open(_ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryReadStream {
    return try stream(opts, ctrl)
  }

  @discardableResult
  public func pipe(_ sink: Any, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryFar {
    try feature.pipe(call("read"), sink, opts, ctrl)
    return self
  }

  @discardableResult
  public func save(_ path: String, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryFar {
    try feature.save(call("read"), path, opts, ctrl)
    return self
  }

  @discardableResult
  public func saveInto(_ dir: String, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryFar {
    try feature.saveInto(call("read"), dir, opts, ctrl)
    return self
  }

  public func info() -> VMap? {
    return feature.info(self, "")
  }

  public func token() -> VMap? {
    return feature.token(self, "")
  }
}

// The URL is a capability, so the file is described and its URL never shown.
extension BinaryFar: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "{\"binary$\":\"link\"}" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: [:]) }
}
