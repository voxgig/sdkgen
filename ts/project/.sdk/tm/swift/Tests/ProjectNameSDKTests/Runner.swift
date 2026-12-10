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
  // Whether a client of these options would sign: its scheme is one the hmac
  // feature signs with.
  static func signs(_ opts: VMap?) -> Bool {
    let scope = VMap()
    for key in ["auth", "server", "base"] {
      if let v = opts?.entries[key] { scope.entries[key] = v }
    }
    let schemes = gp(SdkConfig.sharedConfig(), "schemes").asList?.items ?? []
    let name = gpath(ProjectNameSDK.testSDK(nil, scope).optionsMap(), "auth", "scheme")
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
    let primary = placement(gpath(SdkConfig.sharedConfig(), "options", "auth"))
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
    if ctx.options == nil, let client = client {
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
