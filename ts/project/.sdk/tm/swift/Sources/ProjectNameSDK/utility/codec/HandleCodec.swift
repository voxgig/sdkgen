// ProjectName SDK codec: handle - an entity's named bytes.

import Foundation

// Each call is one run of the entity's own operation on the slot's point. In
// core only whole, in-memory bodies move; with the binary feature active,
// every call is the feature's.
public final class BinaryHandle<E: ProjectNameEntityBase> {
  // What the entity component derived from the model: the action whose points
  // move the slot's bytes ("" for the entity's own), and the operations that
  // read and write them.
  public typealias Slot = (action: String, read: String?, write: String?)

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

  // Sends a source as the slot's body; resolves to the entity.
  @discardableResult
  public func put(_ source: Any, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> E {
    let call = try makeCall("write")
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

  // The resume token of this slot's last download kept partial, if any.
  public func token() throws -> VMap? {
    _ = try known()
    return entity.client.binaryTransfers?.token(entity, slot)
  }

  private func active(_ what: String) throws -> BinaryTransfers {
    guard let feature = entity.client.binaryTransfers else {
      throw inactive(what)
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

  private func makeCall(_ way: String) throws -> BinaryCall {
    let def = try direction(way)
    let op = (way == "read" ? def.read : def.write) ?? ""
    return BinaryCall(entity: entity, ctx: entctx, slot: slot, direction: way, select: select(def),
      run: { args, ctrl in try self.run(op, args, ctrl) })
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

  private func select(_ def: Slot) -> VMap {
    return def.action.isEmpty ? VMap() : vm(("$action", .string(def.action)))
  }

  private func known() throws -> Slot {
    guard let def = def else {
      throw entctx.makeError("binary_slot_unknown",
        "Entity \"\(entity.getName())\" has no binary slot \"\(slot)\".")
    }
    return def
  }

  private func direction(_ way: String) throws -> Slot {
    let def = try known()
    if (way == "read" ? def.read : def.write) == nil {
      throw entctx.makeError("binary_slot_direction",
        "The binary slot \"\(slot)\" of entity \"\(entity.getName())\" cannot be " +
        (way == "read" ? "read" : "written") + ".")
    }
    return def
  }

  private func inactive(_ what: String) -> ProjectNameError {
    return entctx.makeError("binary_feature_inactive",
      "The binary slot \"\(slot)\" of entity \"\(entity.getName())\" cannot " + what +
      " without the binary feature; in core it answers bytes() and put().")
  }
}
