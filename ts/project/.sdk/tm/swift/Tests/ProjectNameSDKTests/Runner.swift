// ProjectName SDK test SUPPORT - shared infrastructure for the generated
// test suites. SUPPORT ONLY: the corpus ENGINE that used to live here
// (runSet / matchDeep, a second hand-written implementation of omni's
// runner) is retired in favour of the vendored @voxgig/omni port, driven
// through OmniResolver. The file KEEPS ITS NAME and the SdkRunner enum
// keeps its members, so every emitted call site - FeatureTest's deepEqual /
// matchString / errCode, the primary suite's makeCtxFromMap / fixCtx /
// errFromMap - needs no churn.
//
// What survives here is everything that is ABOUT THE SDK rather than about
// running a corpus: where the shared spec lives, how a loose ctx map
// becomes the typed Context a generated utility takes, and the value
// comparison the behavioural (non-corpus) suites use.

import XCTest

@testable import ProjectNameSdk

enum SdkRunner {
  // Each option the model sets elsewhere than the generator: from where, to where.
  private static let TO_PATH = moves(false)
  private static let TO_HOME = moves(true)

  private static func moves(_ back: Bool) -> [(from: String, to: String)] {
    var out: [(from: String, to: String)] = []
    for entry in OPTION.values.sorted(by: { $0.slot < $1.slot }) {
      guard let home = entry.home else { continue }
      out.append(back ? (from: entry.path, to: home) : (from: home, to: entry.path))
    }
    // Deepest first, equal depths in slot order.
    let depth = { (path: String) -> Int in path.split(separator: ".").count }
    return out.enumerated().sorted { a, b in
      let da = depth(a.element.from)
      let db = depth(b.element.from)
      return da != db ? da > db : a.offset < b.offset
    }.map { $0.element }
  }

  // Options a test writes at the generator's paths, at this SDK's model paths.
  static func atPath(_ opts: VMap?) -> VMap {
    moved(opts, TO_PATH)
  }

  // Options this SDK hands back, where the generator sets them.
  static func atHome(_ opts: VMap?) -> VMap {
    moved(opts, TO_HOME)
  }

  // Where this SDK's model sets what the generator sets at a path, and back.
  static func pathOf(_ home: String) -> String {
    renamed(home, TO_PATH)
  }

  static func homeOf(_ path: String) -> String {
    renamed(path, TO_HOME)
  }

  private static func renamed(_ path: String, _ moves: [(from: String, to: String)]) -> String {
    var best: (from: String, to: String)? = nil
    for move in moves where path == move.from || path.hasPrefix(move.from + ".") {
      if let had = best, had.from.count >= move.from.count { continue }
      best = move
    }
    guard let move = best else { return path }
    return move.to + String(path.dropFirst(move.from.count))
  }

  // Deepest first, each value leaves the maps it emptied and merges into a map
  // already at its new path. A feature list is moved as the map it names.
  private static func moved(_ opts: VMap?, _ moves: [(from: String, to: String)]) -> VMap {
    let out = clone(.map(opts ?? VMap())).asMap ?? VMap()
    if moves.isEmpty { return out }
    let named = { (item: Value) -> String? in item.asMap?.entries["name"]?.asString }
    let list = out.entries["feature"]?.asList?.items
    if let list = list {
      let fmap = VMap()
      for item in list {
        guard let name = named(item), let rest = clone(item).asMap else { continue }
        rest.entries.removeValue(forKey: "name")
        fmap.entries[name] = .map(rest)
      }
      out.entries["feature"] = .map(fmap)
    }
    for move in moves {
      if let val = take(out, keys(move.from)) {
        put(out, keys(move.to), val)
      }
    }
    if let list = list {
      let fmap = out.entries["feature"]?.asMap ?? VMap()
      var listed: [String] = []
      var rebuilt: [Value] = []
      for item in list {
        if let name = named(item) {
          listed.append(name)
          rebuilt.append(entry(name, fmap.entries[name]))
        } else {
          rebuilt.append(item)
        }
      }
      for (name, rest) in fmap.entries where !listed.contains(name) {
        rebuilt.append(entry(name, rest))
      }
      out.entries["feature"] = .list(rebuilt)
    }
    return out
  }

  private static func keys(_ path: String) -> [String] {
    path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
  }

  private static func entry(_ name: String, _ rest: Value?) -> Value {
    let out = vm(("name", .string(name)))
    for (key, val) in rest?.asMap?.entries ?? [:] {
      out.entries[key] = val
    }
    return .map(out)
  }

  private static func take(_ node: VMap, _ keys: [String]) -> Value? {
    var chain = [node]
    for key in keys.dropLast() {
      guard let next = chain[chain.count - 1].entries[key]?.asMap else { return nil }
      chain.append(next)
    }
    guard let last = keys.last,
      let val = chain[chain.count - 1].entries.removeValue(forKey: last) else { return nil }
    var at = chain.count - 1
    while 0 < at && chain[at].entries.isEmpty {
      chain[at - 1].entries.removeValue(forKey: keys[at - 1])
      at -= 1
    }
    return val
  }

  private static func put(_ node: VMap, _ keys: [String], _ val: Value) {
    var at = node
    for key in keys.dropLast() {
      if let next = at.entries[key]?.asMap {
        at = next
      } else {
        let next = VMap()
        at.entries[key] = .map(next)
        at = next
      }
    }
    guard let last = keys.last else { return }
    if let had = at.entries[last]?.asMap, let given = val.asMap {
      let merged = VMap(given.entries)
      for (key, kept) in had.entries {
        merged.entries[key] = kept
      }
      at.entries[last] = .map(merged)
    } else {
      at.entries[last] = val
    }
  }

  // A client with features of a test's own, given as `extend`. Where this SDK
  // retires that option, each active one joins the client after construction,
  // at the end of its features, as the constructor would have added it.
  static func extendedClient(
    _ opts: VMap?, _ build: (VMap) throws -> ProjectNameSDK = { try ProjectNameSDK($0) }
  ) throws -> ProjectNameSDK {
    let placed = atPath(opts)
    guard nil != OPTION["extend"]?.retired, let extend = placed.entries["extend"]?.asList else {
      return try build(placed)
    }
    placed.entries.removeValue(forKey: "extend")
    let client = try build(placed)
    let root = client.getRootCtx()
    let utility = client.getUtility()
    for feature in extend.items.compactMap({ $0.asNative as? BaseFeature }) {
      guard featureOption(root, feature.getName(), "active").asBool ?? feature.getActive() else {
        continue
      }
      utility.featureAdd(root, feature)
      // A swift feature does nothing until initialised, as the constructor does.
      utility.featureInit(root, feature)
    }
    return client
  }

  // Whether a client of these options would sign: its scheme is one the hmac
  // feature signs with.
  static func signs(_ opts: VMap?) -> Bool {
    let scope = VMap()
    for key in ["auth", "server", "base"] {
      if let v = opts?.entries[key] { scope.entries[key] = v }
    }
    let schemes = gp(SdkConfig.sharedConfig(), "schemes").asList?.items ?? []
    // Options no client takes sign nothing; building the client says why.
    guard let probe = try? ProjectNameSDK.testSDK(nil, atPath(scope)) else { return false }
    let name = gpath(atHome(probe.optionsMap()), "auth", "scheme")
    return schemes.contains(where: { name == gp($0, "name") && "hmac" == gp($0, "kind").asString })
  }

  static let UNKEYED = "a client of these options signs, and this SDK declares" +
    " no scheme placing a credential where its primary does"

  // A test of where the credential goes needs a scheme that places one. Where
  // a client of these options would sign, they are pinned to the first
  // declared scheme placing a key where the primary does; nil where there is
  // none.
  static func keyed(_ opts: VMap?) -> VMap? {
    let out = VMap(opts?.entries ?? [:])
    guard signs(out) else { return out }
    let schemes = gp(SdkConfig.sharedConfig(), "schemes").asList?.items ?? []
    let placement = { (auth: Value) -> String in gp(auth, "in").asString ?? "header" }
    let primary = placement(gp(atHome(gp(SdkConfig.sharedConfig(), "options").asMap), "auth"))
    guard let scheme = schemes.first(where: {
      "hmac" != gp($0, "kind").asString && primary == placement(gp($0, "auth"))
    }) else { return nil }
    let auth = VMap(out.entries["auth"]?.asMap?.entries ?? [:])
    auth.entries["scheme"] = gp(scheme, "name")
    out.entries["auth"] = .map(auth)
    return out
  }

  // A client that would sign is refused while the signer is off, so where
  // this SDK carries the signer these options switch it on, as a caller would.
  static func signed(_ opts: VMap?) -> VMap {
    let out = VMap(opts?.entries ?? [:])
    guard gp(SdkConfig.sharedConfig(), "feature").asMap?.entries["hmac"] != nil, signs(out) else { return out }
    let feature = VMap(out.entries["feature"]?.asMap?.entries ?? [:])
    let hmac = VMap(feature.entries["hmac"]?.asMap?.entries ?? [:])
    hmac.entries["active"] = .bool(true)
    feature.entries["hmac"] = .map(hmac)
    out.entries["feature"] = .map(feature)
    return out
  }

  // The shared SDK test spec lives at <project>/.sdk/test/test.json, reached
  // from this package's directory (swift/Tests/ProjectNameSDKTests -> swift).
  static func testJsonPath(_ file: String = #filePath) -> String {
    let dir = URL(fileURLWithPath: file)
      .deletingLastPathComponent()  // ProjectNameSDKTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // swift
      .appendingPathComponent("SDKREL")  // project (holds .sdk)
    return dir.appendingPathComponent(".sdk").appendingPathComponent("test")
      .appendingPathComponent("test.json").path
  }

  // Canonical sorted-key JSON with .noval/.null unification, for the
  // BEHAVIOURAL suites' own assertions (FeatureTest). The corpus lanes
  // compare through omni's deepequal/matchval instead - .noval and .null
  // are DISTINCT there, which is the whole point of the `null` flag.
  static func canon(_ v: Value) -> String { stringify(normaliseAbsent(v)) }

  private static func normaliseAbsent(_ v: Value) -> Value {
    switch v {
    case .noval: return .null
    case .list(let l): return .list(l.items.map { normaliseAbsent($0) })
    case .map(let m):
      let nm = VMap()
      for (k, vv) in m.entries { nm.entries[k] = normaliseAbsent(vv) }
      return .map(nm)
    default: return v
    }
  }

  static func deepEqual(_ a: Value, _ b: Value) -> Bool { canon(a) == canon(b) }

  static func errCode(_ e: Error?) -> String {
    (e as? ProjectNameError)?.code ?? ""
  }

  // matchString: /regex/ or case-insensitive contains.
  static func matchString(_ pattern: String, _ val: String) -> Bool {
    if pattern.count >= 2, pattern.hasPrefix("/"), pattern.hasSuffix("/") {
      let inner = String(pattern.dropFirst().dropLast())
      if let re = try? NSRegularExpression(pattern: inner) {
        return re.firstMatch(in: val, range: NSRange(val.startIndex..., in: val)) != nil
      }
      return false
    }
    return val.lowercased().contains(pattern.lowercased())
  }

  // nativeCtx converts a loose Value ctx map into the native [String:Any?]
  // shape Context expects: opname -> String, map fields -> VMap, spec/result/
  // response omitted (materialised as typed objects by the caller).
  static func nativeCtx(_ ctxmap: VMap) -> [String: Any?] {
    var nctx: [String: Any?] = [:]
    for (k, v) in ctxmap.entries {
      if k == "spec" || k == "result" || k == "response" { continue }
      if k == "opname" {
        nctx["opname"] = v.asString ?? ""
      } else if let m = v.asMap {
        nctx[k] = m
      } else {
        nctx[k] = v
      }
    }
    return nctx
  }

  // makeCtxFromMap builds a Context from a JSON test entry's ctx/args map,
  // materialising typed spec/result/response from their JSON shapes.
  static func makeCtxFromMap(_ ctxmapIn: VMap?, _ client: ProjectNameSDK?, _ utility: Utility?)
    -> Context
  {
    let ctxmap = ctxmapIn ?? VMap()

    let ctx = Context(nativeCtx(ctxmap), nil)

    if let client = client {
      ctx.client = client
      ctx.utility = utility
    }
    // The corpus writes options where the generator sets them.
    if let given = ctxmap.entries["options"]?.asMap {
      ctx.options = atPath(given)
    } else if let client = client {
      ctx.options = client.optionsMap()
    }

    if let specMap = ctxmap.entries["spec"]?.asMap {
      ctx.spec = Spec(specMap)
    }

    if let resMap = ctxmap.entries["result"]?.asMap {
      ctx.result = Result(resMap)
      if let errMap = resMap.entries["err"]?.asMap, let msg = errMap.entries["message"]?.asString {
        ctx.result!.err = ProjectNameError("", msg, nil)
      }
    }

    if let respMap = ctxmap.entries["response"]?.asMap {
      ctx.response = Response(respMap)
      if let body = respMap.entries["body"], !isNil(body) {
        let captured = body
        ctx.response!.jsonFunc = { () -> Value in captured }
      }
      if let headers = respMap.entries["headers"]?.asMap {
        let lower = VMap()
        for (k, v) in headers.entries { lower.entries[k.lowercased()] = v }
        ctx.response!.headers = .map(lower)
      }
    }

    // A context starts with no step output; a case may set some, such as the
    // auth step's mark. A map goes in as the VMap the pipeline stores there.
    if let outMap = ctxmap.entries["out"]?.asMap {
      for (k, v) in outMap.entries {
        if let m = v.asMap { ctx.out[k] = m } else { ctx.out[k] = v }
      }
    }

    return ctx
  }

  static func fixCtx(_ ctx: Context, _ client: ProjectNameSDK) {
    if ctx.client != nil && ctx.options == nil {
      ctx.options = ctx.client!.optionsMap()
    }
  }

  static func errFromMap(_ m: VMap?) -> Error? {
    guard let m = m, let msg = m.entries["message"]?.asString, msg != "" else { return nil }
    let code = m.entries["code"]?.asString ?? ""
    return ProjectNameError(code, msg, nil)
  }
}
