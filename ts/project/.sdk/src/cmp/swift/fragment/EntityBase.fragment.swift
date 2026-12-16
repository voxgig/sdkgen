// ProjectNameEntityBase - shared entity behaviour: construction, data/match
// state (with feature hooks), the operation pipeline (runOp) and default
// unsupported-op implementations of every CRUD method. Generated entity
// classes derive from this and override the operations their API defines.

import Foundation

open class ProjectNameEntityBase: Entity {
  var name: String
  var client: ProjectNameSDK
  var utility: Utility
  var entopts: VMap
  var data: Value = .map(VMap())
  var match = VMap()
  var entctx: Context!

  // What the last transfer of each binary slot recorded: kept here, so it
  // lives exactly as long as the entity.
  var binaryInfo: [String: VMap] = [:]
  // The resume token of each slot's last download kept partial.
  var binaryTokens: [String: VMap] = [:]
  // An upload session's record: where it is and how far it has gone, kept
  // here, so it lives exactly as long as the entity.
  var binarySessionState = VMap()

  // An upload session entity's dialect and operations; nil for every other.
  open var binarySession: VMap? { nil }

  // `active` is the one entity option; any other member of the accessor's
  // argument starts the match, so `client.Moon(VMap([("planet_id", ...)]))` names the parent.
  public init(_ client: ProjectNameSDK, _ entoptsIn: VMap?, _ name: String) {
    let entopts = VMap()
    let start = VMap()
    for (k, v) in entoptsIn?.entries ?? [:] {
      if "active" == k { entopts.entries[k] = v } else { start.entries[k] = v }
    }
    self.match = clone(.map(start)).asMap ?? start
    if entopts.entries["active"] == nil {
      entopts.entries["active"] = .bool(true)
    } else if entopts.entries["active"] != .bool(false) {
      entopts.entries["active"] = .bool(true)
    }

    self.name = name
    self.client = client
    // The client's own utility, as every context of the client holds it.
    self.utility = client.getRootCtx().utility!
    self.entopts = entopts

    self.entctx = utility.makeContext(["entity": self, "entopts": entopts], client.getRootCtx())

    utility.featureHook(entctx, "PostConstructEntity")
  }

  public func getName() -> String { name }

  open func make() -> Entity {
    return ProjectNameEntityBase(client, cloneOpts(), name)
  }

  func cloneOpts() -> VMap {
    let m = VMap()
    for (k, v) in entopts.entries { m.entries[k] = v }
    return m
  }

  // A record never holds bytes or a source: they move with an operation. A
  // non-throwing data() cannot raise the refusal, so the record stays as it
  // was and dataRefusal says why; an operation then raises it.
  public private(set) var dataRefusal: ProjectNameError? = nil

  @discardableResult
  public func data(_ newdata: Value?) -> Value {
    if let nd = newdata, !isNil(nd), let stray = sourceIn(nd) {
      dataRefusal = entctx.makeError("binary_source_refused", "A binary source was passed to " +
        "data() in \"" + stray + "\": a record never holds one. Send it with the operation that " +
        "declares the field, or with entity.binary(slot).put().")
      return clone(data)
    }
    if let nd = newdata, !isNil(nd) {
      dataRefusal = nil
      data = clone(nd)
      utility.featureHook(entctx, "SetData")
    }
    utility.featureHook(entctx, "GetData")
    return clone(data)
  }

  @discardableResult
  public func matchv(_ newmatch: Value?) -> Value {
    if let nm = newmatch, !isNil(nm) {
      match = clone(nm).asMap ?? VMap()
      utility.featureHook(entctx, "SetMatch")
    }
    utility.featureHook(entctx, "GetMatch")
    return clone(.map(match))
  }

  open func load(_ reqmatch: VMap?, _ ctrl: VMap?) throws -> Value {
    throw unsupportedOp("load", name)
  }

  open func list(_ reqmatch: VMap?, _ ctrl: VMap?) throws -> Value {
    throw unsupportedOp("list", name)
  }

  open func create(_ reqdata: VMap?, _ ctrl: VMap?) throws -> Value {
    throw unsupportedOp("create", name)
  }

  open func update(_ reqdata: VMap?, _ ctrl: VMap?) throws -> Value {
    throw unsupportedOp("update", name)
  }

  open func patch(_ reqdata: VMap?, _ ctrl: VMap?) throws -> Value {
    throw unsupportedOp("patch", name)
  }

  open func remove(_ reqmatch: VMap?, _ ctrl: VMap?) throws -> Value {
    throw unsupportedOp("remove", name)
  }

  // Every operation resolves to the entity; a remove additionally marks
  // it deleted. The instance KEEPS the data it held — a caller can still
  // read what was deleted — but it is no longer a live record.
  private var deletedFlag: Bool = false

  public func markDeleted() {
    self.deletedFlag = true
  }

  public func deleted() -> Bool {
    return self.deletedFlag
  }


  func runOp(_ ctx: Context, _ postDone: () -> Void) throws -> Value {
    if let refused = dataRefusal {
      dataRefusal = nil
      return try utility.makeError(ctx, refused)
    }

    var predone = false
    // A refusal or a failed step left before PreDone.
    defer {
      if !predone {
        utility.featureHook(ctx, "PreDone")
      }
    }

    // #PrePoint-Hook

    do {
      let point = try utility.makePoint(ctx)
      ctx.out["point"] = point
    } catch {
      return try utility.makeError(ctx, error)
    }

    // #PreSpec-Hook

    do {
      let spec = try utility.makeSpec(ctx)
      ctx.out["spec"] = spec
    } catch {
      return try utility.makeError(ctx, error)
    }

    // #PreRequest-Hook

    do {
      let resp = try utility.makeRequest(ctx)
      ctx.out["request"] = resp
    } catch {
      return try utility.makeError(ctx, error)
    }

    // #PreResponse-Hook

    do {
      let resp2 = try utility.makeResponse(ctx)
      ctx.out["response"] = resp2
    } catch {
      return try utility.makeError(ctx, error)
    }

    // #PreResult-Hook

    do {
      let result = try utility.makeResult(ctx)
      ctx.out["result"] = result
    } catch {
      return try utility.makeError(ctx, error)
    }

    predone = true
    // #PreDone-Hook

    postDone()

    let out = try utility.done(ctx)

    // An operation resolves to the ENTITY, not the raw data. Entities are
    // stateful: postDone has just absorbed resdata/resmatch into this
    // instance, and the caller reaches the record through data(). Two
    // structural exceptions: `list` resolves to the ARRAY of entity
    // instances makeResult built, and a failed op with throwing disabled
    // hands back the error payload unchanged. A remove additionally marks
    // the entity deleted; it KEEPS its data, so a caller can still read
    // what was removed.
    let opname = ctx.op?.name

    if let result = ctx.result, result.ok, "list" != opname {
      if "remove" == opname {
        self.markDeleted()
      }
      return .native(NativeRef(self))
    }

    return out
  }

  // Streaming operations. Runs `action` through the full pipeline and returns
  // an AsyncStream over result items, so the `streaming` feature's incremental
  // output, when that feature is active, is reachable from a generated entity
  // (a normal op call materialises the whole result). `callopts` parameterises
  // the call:
  //   - inbound (download): iterate the yielded items/chunks (from the
  //     streaming feature when active, else the materialised items);
  //   - callopts["ctrl"] threads pipeline control and callopts["signal"] (a
  //     native () -> Bool that returns true when aborted) is honoured between
  //     yields.
  public func stream(_ action: String, _ args: VMap? = nil, _ callopts: VMap? = nil)
    throws -> AsyncStream<Value>
  {
    let opts = callopts ?? VMap()

    let signal = opts.entries["signal"]?.asNative as? @Sendable () -> Bool

    // A copy: the caller's ctrl gains no key, and explain stays its own record.
    let ctrl = VMap()
    if let given = opts.entries["ctrl"]?.asMap {
      ctrl.entries = given.entries
    }
    ctrl.entries["stream"] = .map(opts)

    var ctxmap: [String: Any?] = [
      "opname": action,
      "ctrl": ctrl,
      "match": match,
      "data": data.asMap ?? VMap(),
    ]
    if let a = args {
      // The context reads reqmatch and reqdata as a VMap, never a Value.
      for (k, v) in a.entries { ctxmap[k] = v.asMap ?? v }
    }

    let ctx = utility.makeContext(ctxmap, entctx)

    // Run the same pipeline the op methods run.
    let materialised = try runOp(ctx, {})

    // Inbound: prefer the streaming feature's incremental iterator; else fall
    // back to the materialised items so `stream` always yields.
    var items: [Value] = []
    if let result = ctx.result, let streamFn = result.stream {
      items = streamFn()
    } else if let list = materialised.asList {
      items = list.items
    } else if !isNil(materialised) {
      items = [materialised]
    }

    return AsyncStream { continuation in
      for item in items {
        if let s = signal, s() { break }
        continuation.yield(item)
      }
      continuation.finish()
    }
  }
}

// An entity prints as its data, as ts and go do: `match` can hold a query
// credential from the response match, and `dump` walks every stored property.
extension ProjectNameEntityBase: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: Swift.String { name + " " + jsonify(data, indent: 0) }
  public var debugDescription: Swift.String { description }
  public var customMirror: Swift.Mirror {
    Swift.Mirror(self, children: ["name": name, "data": jsonify(data, indent: 0)])
  }
}
