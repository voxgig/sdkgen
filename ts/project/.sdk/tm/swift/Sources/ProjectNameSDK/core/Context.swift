// ProjectName SDK - operation context.
//
// ctxmap is a loose Swift dictionary that carries a mix of typed pipeline
// objects (client, utility, entity, spec, ...) and loose Value maps (data,
// match, options, ...), mirroring the C# donor's Dictionary<string,object?>.

import Foundation

// ctxProp reads a value from the loose ctx dictionary.
func ctxProp(_ m: [String: Any?]?, _ key: String) -> Any? {
  guard let m = m, let v = m[key] else { return nil }
  return v
}

public final class Context {
  public var id: String = ""
  public var out: [String: Any?] = [:]
  public var ctrl: Control
  public var meta: VMap
  // The client holds its own root context ("owner"), so that context holds it
  // weakly; a context made from it holds the client for as long as it lives.
  private var heldClient: ProjectNameSDK?
  private weak var ownerClient: ProjectNameSDK?
  private var owned = false
  public var client: ProjectNameSDK? {
    get { heldClient ?? ownerClient }
    set { heldClient = newValue }
  }
  public var clientFreed: Bool { owned && nil == client }
  public var utility: Utility?
  public var op: Operation?
  public var point: VMap?
  public var config: VMap?
  public var entopts: VMap?
  // Set only inside this SDK. The root context's is a copy, so a write into
  // the map reaches no request.
  public internal(set) var options: VMap?
  // The table make-options builds: each option by its slot.
  public var optable: [Value]?
  // The clean registry, beside the options rather than in them.
  public var cleancfg: Utility.CleanConfig?
  public var opmap: [String: Operation] = [:]
  public var response: Response?
  public var result: Result?
  public var spec: Spec?
  public var data: VMap
  public var reqdata: VMap
  public var match: VMap
  public var reqmatch: VMap
  // One of these four maps held itself, and is a copy that ends there.
  var circular = false
  // The values of the point's binary fields, lifted out of reqdata.
  public var sources: VMap? = nil
  // A binary handle's transfer: the control's own record, counted in place.
  public var transfer: VMap? = nil
  // The entity owns its context, so the context holds it weakly.
  public weak var entity: Entity?
  public var shared: VMap?

  public init(_ ctxmap: [String: Any?]?, _ basectx: Context?) {
    id = "C" + String(Int.random(in: 10_000_000...99_999_999))

    // Client
    if let sdk = ctxProp(ctxmap, "client") as? ProjectNameSDK {
      heldClient = sdk
    } else if let sdk = ctxProp(ctxmap, "owner") as? ProjectNameSDK {
      ownerClient = sdk
      owned = true
    } else if let b = basectx {
      heldClient = b.client
      owned = b.owned
    }

    // Utility
    if let util = ctxProp(ctxmap, "utility") as? Utility { utility = util }
    if utility == nil, let b = basectx { utility = b.utility }

    // A control or meta is made only where the base's is not taken: an
    // entity's context, made for every listed record, takes both.
    let rawctrl = ctxProp(ctxmap, "ctrl")
    if let c = rawctrl as? Control {
      ctrl = c
    } else if let cm = rawctrl as? VMap {
      ctrl = Control()
      if let t = cm.entries["throw"]?.asBool { ctrl.throwErr = t }
      if let e = cm.entries["explain"]?.asMap { ctrl.explain = e }
      if let a = cm.entries["actor"]?.asString { ctrl.actor = a }
      if let s = cm.entries["signal"]?.asNative as? () -> Bool { ctrl.signal = s }
      if let p = cm.entries["paging"]?.asMap { ctrl.paging = ringCut(.map(p)).asMap }
      if let tr = cm.entries["transfer"]?.asMap { ctrl.transfer = tr }
      if let pg = cm.entries["progress"]?.asNative as? ((VMap) -> Void) { ctrl.progress = pg }
      if let a = cm.entries["accept"]?.asString { ctrl.accept = a }
      if let h = cm.entries["headers"]?.asMap { ctrl.headers = ringCut(.map(h)).asMap }
    } else if let b = basectx, ctxProp(ctxmap, "opname") == nil {
      ctrl = b.ctrl
    } else {
      ctrl = Control()
    }
    transfer = ctrl.transfer

    // Meta
    if let mm = ctxProp(ctxmap, "meta") as? VMap {
      meta = mm
    } else if let b = basectx {
      meta = b.meta
    } else {
      meta = VMap()
    }

    // Config
    if let cfg = ctxProp(ctxmap, "config") as? VMap { config = cfg }
    if config == nil, let b = basectx { config = b.config }

    // Entopts
    if let eo = ctxProp(ctxmap, "entopts") as? VMap { entopts = eo }
    if entopts == nil, let b = basectx { entopts = b.entopts }

    // Options
    if let om = ctxProp(ctxmap, "options") as? VMap { options = ringCut(.map(om)).asMap }
    if options == nil, let b = basectx { options = b.options }
    optable = (ctxProp(ctxmap, "optable") as? [Value]) ?? basectx?.optable
    cleancfg = (ctxProp(ctxmap, "cleancfg") as? Utility.CleanConfig) ?? basectx?.cleancfg

    // Entity
    if let ent = ctxProp(ctxmap, "entity") as? Entity { entity = ent }
    if entity == nil, let b = basectx { entity = b.entity }

    // Shared
    if let sh = ctxProp(ctxmap, "shared") as? VMap { shared = sh }
    if shared == nil, let b = basectx { shared = b.shared }

    // Opmap
    if let opm = ctxProp(ctxmap, "opmap") as? [String: Operation] {
      opmap = opm
    } else if let b = basectx {
      opmap = b.opmap
    }

    // Data maps
    let given = ["data", "reqdata", "match", "reqmatch"].map { (ctxProp(ctxmap, $0) as? VMap) ?? VMap() }
    let held = given.map { ringCut(.map($0)).asMap ?? $0 }
    data = held[0]
    reqdata = held[1]
    match = held[2]
    reqmatch = held[3]
    circular = zip(given, held).contains { $0 !== $1 }

    // Point
    if let tm = ctxProp(ctxmap, "point") as? VMap { point = tm }
    if point == nil, let b = basectx { point = b.point }

    // Spec
    if let sp = ctxProp(ctxmap, "spec") as? Spec { spec = sp }
    if spec == nil, let b = basectx { spec = b.spec }

    // Result
    if let res = ctxProp(ctxmap, "result") as? Result { result = res }
    if result == nil, let b = basectx { result = b.result }

    // Response
    if let resp = ctxProp(ctxmap, "response") as? Response { response = resp }
    if response == nil, let b = basectx { response = b.response }

    // Resolve operation
    let opname = ctxProp(ctxmap, "opname") as? String ?? ""
    op = resolveOp(opname)
  }

  // Field for field: what a field holds is shared, but `out` is a value.
  init(copying live: Context) {
    id = live.id
    out = live.out
    ctrl = live.ctrl
    meta = live.meta
    heldClient = live.client
    owned = live.owned
    utility = live.utility
    op = live.op
    point = live.point
    config = live.config
    entopts = live.entopts
    options = live.options
    optable = live.optable
    cleancfg = live.cleancfg
    opmap = live.opmap
    response = live.response
    result = live.result
    spec = live.spec
    data = live.data
    reqdata = live.reqdata
    match = live.match
    reqmatch = live.reqmatch
    circular = live.circular
    sources = live.sources
    transfer = live.transfer
    entity = live.entity
    shared = live.shared
  }

  private func resolveOp(_ opname: String) -> Operation {
    // Cache key `<entity>:<opname>` so two entities with the same op get
    // distinct cached Operations.
    let entname = entity?.getName() ?? ""
    let cacheKey = entname + ":" + opname

    if let cached = opmap[cacheKey] { return cached }

    if opname == "" {
      return Operation(VMap())
    }

    let store: Value = config == nil ? .noval : .map(config!)
    let opcfg = getpath(store, jtp("entity", entname, "op", opname))

    let input = (opname == "update" || opname == "create" || opname == "patch") ? "data" : "match"

    var points: VList = VList()
    if let ocm = opcfg.asMap, let tl = ocm.entries["points"]?.asList {
      points = tl
    }

    let opm = VMap()
    opm.entries["entity"] = .string(entname)
    opm.entries["name"] = .string(opname)
    opm.entries["input"] = .string(input)
    opm.entries["points"] = .list(points)

    // Each context holds its own copy of the cache, so a request racing
    // another builds its own Operation, a read-only descriptor.
    let op = Operation(opm)
    opmap[cacheKey] = op
    return op
  }

  public func makeError(_ code: String, _ msg: String) -> ProjectNameError {
    return ProjectNameError(code, msg, self)
  }

  // The record form: what the context says about the operation, never its
  // client, options or config.
  func rawRecord() -> VMap {
    let record = VMap()
    record.entries["id"] = .string(id)
    record.entries["op"] = op == nil ? .noval : .nat(op!)
    record.entries["spec"] = spec == nil ? .noval : .nat(spec!)
    record.entries["entity"] = entity == nil ? .noval : .string(entity!.getName())
    record.entries["result"] = result == nil ? .noval : .nat(result!)
    record.entries["response"] = response == nil ? .noval : .nat(response!)
    record.entries["meta"] = .map(meta)
    return record
  }

  // The serialised context leaves the pipeline (a logger, an error dump), so
  // it is cleaned; the live fields stay raw for the pipeline's own use.
  public func record() -> VMap {
    let record = rawRecord()
    guard let clean = utility?.clean else { return record }
    return clean(self, .map(record)).asMap ?? record
  }
}

// Every default print of a context is the cleaned record, `dump` included.
extension Context: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "Context " + jsonify(.map(record()), indent: 0) }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["record": jsonify(.map(record()), indent: 0)]) }
}
