// ProjectName SDK codec: handle - an entity's named bytes.

import Foundation

// Each call is one run of the entity's own operation on the slot's point. In
// core only whole, in-memory bodies move; with the binary feature active,
// every call is the feature's.
public final class BinaryHandle<E: ProjectNameEntityBase> {
  // What the entity component derived from the model: the action whose points
  // move the slot's bytes ("" for the entity's own), and the operations that
  // read and write them. `max` is the most bytes that the write takes, nil where
  // the API states no limit, and `link` the operation that hands out a link to
  // them, by direction.
  public struct Slot {
    public let action: String
    public let read: String?
    public let write: String?
    public var max: Int64? = nil
    public var link: [String: Link] = [:]

    func op(_ way: String) -> String? { "read" == way ? read : write }
  }

  // `session` names the kinds of upload session that the link to a write can open.
  public struct Link {
    public let op: String
    public let action: String
    public var session: [String]? = nil
  }

  private let entity: E
  private let entctx: Context
  private let slot: String
  private let def: Slot?

  public init(_ entity: E, _ entctx: Context, _ slots: [String: Slot], _ slot: String? = nil) {
    self.entity = entity
    self.entctx = entctx
    self.slot = slot ?? ""
    self.def = slots[slot ?? ""]
  }

  public var name: String { slot }

  // The whole body, or one range of it, within maxBuffer.
  public func bytes(_ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> Data {
    let call = try makeCall("read")
    if let feature = entity.client.binaryTransfers {
      return try feature.bytes(call, opts, ctrl)
    }
    if let range = opts?.entries["range"], !isNil(range) {
      throw inactive("read a range")
    }
    let transfer = vm(("slot", .string(slot)), ("direction", .string("read")))
    _ = try call.run(call.select, withTransfer(ctrl, transfer))
    return bytesOf(transfer.entries["bytes"] ?? .noval) ?? Data()
  }

  // Sends a source as the slot's body, or the rest of it to the upload session
  // of the token given as `resume`; resolves to the entity.
  @discardableResult
  public func put(_ source: Any, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> E {
    let call = isNil(opts?.entries["resume"] ?? .noval) ? try makeCall("write", source, opts) : try resumed()
    if let feature = entity.client.binaryTransfers {
      try feature.put(call, source, opts, ctrl)
      return entity
    }
    let transfer = vm(("slot", .string(slot)), ("direction", .string("write")))
    let reqdata = VMap(call.select.entries)
    reqdata.entries[rawBodyKey] = bodyValue(source)
    _ = try call.run(reqdata, withTransfer(ctrl, transfer))
    return entity
  }

  // Where the slot's bytes move, for a caller that moves them itself: a
  // capability, so a secret. The entity's record is left as it is.
  public func link(_ way: String, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> VMap {
    let call = try linked(way)
    return try active("link").link(call, opts, ctrl)
  }

  // The body as it arrives, at constant memory.
  public func stream(_ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryReadStream {
    let feature = try active("stream")
    return try feature.stream(try makeCall("read"), opts, ctrl)
  }

  public func open(_ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> BinaryReadStream {
    let feature = try active("open")
    return try feature.stream(try makeCall("read"), opts, ctrl)
  }

  // The body copied into an OutputStream or a (Data) -> Void; resolves to the entity.
  @discardableResult
  public func pipe(_ sink: Any, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> E {
    let feature = try active("pipe")
    try feature.pipe(try makeCall("read"), sink, opts, ctrl)
    return entity
  }

  // The body written to the caller's path; resolves to the entity.
  @discardableResult
  public func save(_ path: String, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> E {
    let feature = try active("save")
    try feature.save(try makeCall("read"), path, opts, ctrl)
    return entity
  }

  // Under the server's name, once made safe; resolves to the entity.
  @discardableResult
  public func saveInto(_ dir: String, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> E {
    let feature = try active("saveInto")
    try feature.saveInto(try makeCall("read"), dir, opts, ctrl)
    return entity
  }

  // What the server said of the last completed transfer of this slot; a slot
  // the entity does not have is refused, as every call of the handle refuses it.
  public func info() throws -> VMap? {
    _ = try known()
    return entity.client.binaryTransfers?.info(entity, slot)
  }

  // What resumes this slot's last partial download or session upload: a secret.
  public func token() throws -> VMap? {
    _ = try known()
    return entity.client.binaryTransfers?.token(entity, slot)
  }

  private func active(_ what: String) throws -> BinaryTransfers {
    guard let feature = entity.client.binaryTransfers else {
      throw nil == def?.read && nil != def?.link["read"] ? unlinked("read") : inactive(what)
    }
    return feature
  }

  private func bodyValue(_ source: Any) -> Value {
    if let value = source as? Value {
      return value
    }
    if let text = source as? String {
      return .string(text)
    }
    return .nat(source)
  }

  private func makeCall(_ way: String, _ source: Any? = nil, _ opts: VMap? = nil) throws -> BinaryCall {
    let def = try known()
    if nil != def.link[way], try nil == def.op(way) || over(def, source, opts) {
      return try linked(way)
    }
    guard let op = def.op(way) else {
      throw refused(way, ".")
    }
    return call(way, op, def.action)
  }

  private func resumed() throws -> BinaryCall {
    let def = try known()
    let link = def.link["write"]
    if nil == link?.session && (nil != def.write || nil != link) {
      throw entctx.makeError("binary_resume_invalid", "The binary slot \"\(slot)\" of entity \"" +
        "\(entity.getName())\" is not written in an upload session, so no token resumes a write of it.")
    }
    return try linked("write")
  }

  // More than the direct write takes, which goes by the link where this SDK can.
  private func over(_ def: Slot, _ source: Any?, _ opts: VMap?) throws -> Bool {
    guard let max = def.max else {
      return false
    }
    let sized = nil == def.link["write"]?.session ? 0 : numericOption(opts?.entries["size"] ?? .noval, 0)
    return max < source.flatMap({ asSource($0)?.size }) ?? sized && links
  }

  private var links: Bool { true == entity.client.binaryTransfers?.has("indirect") }

  // The call that gets the slot's link, filed as the one it stands for.
  private func linked(_ way: String) throws -> BinaryCall {
    let def = try known()
    guard let link = def.link[way] else {
      throw refused(way, " by a link.")
    }
    if !links {
      throw unlinked(way)
    }
    let writes = ["create", "update", "patch"].contains(link.op) ? link.op : "update"
    var made = call(way, link.op, link.action)
    made.filed = Filed(def.op(way) ?? ("read" == way ? "load" : writes), slot)
    return made
  }

  private func call(_ way: String, _ op: String, _ action: String) -> BinaryCall {
    let select = action.isEmpty ? VMap() : vm(("$action", .string(action)))
    return BinaryCall(entity: entity, ctx: entctx, slot: slot, direction: way, select: select,
      run: { args, ctrl in try self.run(op, args, ctrl) }, op: op)
  }

  private func run(_ op: String, _ args: VMap, _ ctrl: VMap) throws -> Value {
    switch op {
    case "load": return try entity.load(args, ctrl)
    case "create": return try entity.create(args, ctrl)
    case "update": return try entity.update(args, ctrl)
    case "patch": return try entity.patch(args, ctrl)
    default: throw unsupportedOp(op, entity.getName())
    }
  }

  private func withTransfer(_ ctrl: VMap?, _ transfer: VMap) -> VMap {
    let merged = ctrl.map { VMap($0.entries) } ?? VMap()
    merged.entries["transfer"] = .map(transfer)
    return merged
  }

  private func known() throws -> Slot {
    guard let def = def else {
      throw entctx.makeError("binary_slot_unknown",
        "Entity \"\(entity.getName())\" has no binary slot \"\(slot)\".")
    }
    return def
  }

  private func refused(_ way: String, _ why: String) -> ProjectNameError {
    return entctx.makeError("binary_slot_direction",
      "The binary slot \"\(slot)\" of entity \"\(entity.getName())\" cannot be " +
      (way == "read" ? "read" : "written") + why)
  }

  private func unlinked(_ way: String) -> ProjectNameError {
    return entctx.makeError("binary_feature_inactive",
      "The binary slot \"\(slot)\" of entity \"\(entity.getName())\" is " +
      (way == "read" ? "read" : "written") + " by a link: that needs the binary feature's indirect " +
      "plugin, which this SDK does not have active.")
  }

  private func inactive(_ what: String) -> ProjectNameError {
    return entctx.makeError("binary_feature_inactive",
      "The binary slot \"\(slot)\" of entity \"\(entity.getName())\" cannot " + what +
      " without the binary feature; in core it answers bytes() and put().")
  }
}
