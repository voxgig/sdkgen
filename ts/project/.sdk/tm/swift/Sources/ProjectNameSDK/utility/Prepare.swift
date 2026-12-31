// ProjectName SDK utility: request preparation steps (method, path, params,
// query, headers, body) plus param resolution. The auth step is GENERATED
// into utility/PrepareAuth.swift - see the note below.

import Foundation

private let methodMap: [String: String] = [
  "create": "POST",
  "update": "PUT",
  "load": "GET",
  "list": "GET",
  "remove": "DELETE",
  "patch": "PATCH",
]

func prepareMethodUtil(_ ctx: Context) -> String {
  let opname = ctx.op!.name

  // The API definition is authoritative: a POST-only or PATCH-based API
  // exposes `update` as POST or PATCH, not the PUT the op name implies.
  // Only fall back to the op-name convention when the point has no method.
  if let pm = gp(ctx.point, "method").asString, !pm.isEmpty {
    return pm.uppercased()
  }

  // No default: an op name outside the convention resolves to NO method,
  // exactly as the ts reference (`methodMap[key]` is undefined there) and
  // go's "" spelling of the same no-value. The silent-pass inline runner
  // hid a stray "GET" fallback here; the shared corpus (prepareMethod,
  // opname "bad" -> null) pins it now.
  return methodMap[opname] ?? ""
}

func preparePathUtil(_ ctx: Context) -> String {
  let parts = gp(ctx.point, "parts").asList ?? VList()
  return join(.list(parts), "/", true)
}

// The arguments a point declares in one location, query or header, each with
// the name it travels under, the value this call passes in its match or else
// its data, and whether the entity's match holds that. It gives one only to a
// call through a binary handle, which takes none of its own; no stored data
// gives one.
func callArgs(_ ctx: Context, _ kind: String) -> [(name: String, wire: String, val: Value, held: Bool)] {
  var out: [(name: String, wire: String, val: Value, held: Bool)] = []
  for ad in declaredArgs(ctx.point, kind) {
    guard let name = gp(ad, "name").asString, !name.isEmpty else { continue }
    let orig = gp(ad, "orig").asString ?? ""
    var own = gp(ctx.reqmatch, name)
    if isNil(own) { own = gp(ctx.reqdata, name) }
    let val = isNil(own) ? heldArg(ctx, ctx.point, ad) : own
    out.append((name: name, wire: orig.isEmpty ? name : orig, val: val, held: isNil(own) && !isNil(val)))
  }
  return out
}

func declaredArgs(_ point: VMap?, _ kind: String) -> [Value] {
  return gpath(point, "args", kind).asList?.items ?? []
}

// Whether a binary handle, or an upload session, makes the call.
func throughHandle(_ ctx: Context) -> Bool {
  return ctx.ctrl.transfer != nil
}

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
private func heldArg(_ ctx: Context, _ point: VMap?, _ arg: Value) -> Value {
  guard throughHandle(ctx) else { return .noval }
  let val = gp(ctx.match, gp(arg, "name").asString ?? "")
  guard isNil(val), let orig = gp(arg, "orig").asString, !orig.isEmpty else { return val }
  let taken = ["params", "query", "header", "cookie"].contains { kind in
    declaredArgs(point, kind).contains { gp($0, "name").asString == orig }
  }
  return taken ? val : gp(ctx.match, orig)
}

// That or, for a query argument, what the client's params option gives.
func handleArg(_ ctx: Context, _ point: VMap?, _ kind: String, _ arg: Value) -> Value {
  let held = heldArg(ctx, point, arg)
  if !isNil(held) || "query" != kind || !throughHandle(ctx) { return held }
  return paramDefault(ctx, gp(arg, "name").asString ?? "", gp(arg, "orig").asString)
}

// A header's value as the text that goes out.
func headerText(_ name: String, _ val: Value) -> String {
  simpleItems(val).joined(separator: "cookie" == name.lowercased() ? "; " : ",")
}

// A call's own headers, each value as the text that goes out. A null stays,
// since it drops the client's header of its name.
private func callHeaders(_ ctx: Context) -> VMap {
  let out = VMap()
  for (name, val) in ctx.ctrl.headers?.entries ?? [:] {
    out.entries[name] = isNil(val) ? val : .string(headerText(name, val))
  }
  return out
}

// The arguments a call gives in its headers or cookies. One that the entity's
// match holds gives way to the call's own headers.
private func carriedArgs(_ ctx: Context, _ kind: String)
  -> [(name: String, wire: String, val: Value, held: Bool)]
{
  let headers = callHeaders(ctx)
  let own = headers.entries.keys.map { placed("header", $0) } +
    sentCookies(headers, []).map { placed("cookie", parted($0).name) }
  return callArgs(ctx, kind).filter { arg in
    !isNil(arg.val) && !(arg.held && own.contains(placed(kind, arg.wire)))
  }
}

func prepareHeadersUtil(_ ctx: Context) -> VMap {
  // A call's own headers replace the client's of the same name, whatever its case.
  let own = clone(option(ctx, OPTION["headers"])).asMap ?? VMap()
  let call = callHeaders(ctx)
  cleanAddSensitiveUtil(ctx, .map(VMap([("headers", .map(call))])))
  for (name, val) in call.entries {
    dropHeaders(own, [name])
    if !isNil(val) {
      own.entries[name] = val
    }
  }

  let out = mediaHeaders(ctx.point, own)

  // A header argument replaces a default of the same name, whatever its case.
  for arg in carriedArgs(ctx, "header") {
    dropHeaders(out, [arg.wire])
    out.entries[arg.wire.lowercased()] = .string(headerText(arg.wire, arg.val))
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  let args = carriedArgs(ctx, "cookie")
  let names = args.flatMap { arg in
    arg.val.asMap != nil ? keysof(arg.val).map { escurl(.string($0)) } : [arg.wire]
  }
  // One cookie header goes out, however often the caller spells its name.
  if !names.isEmpty || 1 < out.entries.keys.filter({ "cookie" == $0.lowercased() }).count {
    let pairs = args.map { cookiePair($0.wire, $0.val) }.filter { !$0.isEmpty }
    setCookies(out, sentCookies(out, names) + pairs)
  }
  return out
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
private func cookiePair(_ wire: String, _ val: Value) -> String {
  let esc = { (v: Value) in escurl(.string(wireText(v))) }
  var pairs: [String] = []
  if let items = val.asList?.items {
    for item in items { pairs.append(wire + "=" + esc(item)) }
  } else if let entries = val.asMap?.entries {
    for key in keysof(val) { pairs.append(escurl(.string(key)) + "=" + esc(entries[key] ?? .null)) }
  } else {
    pairs.append(wire + "=" + esc(val))
  }
  return pairs.joined(separator: "; ")
}

// The caller's cookie pieces with the named cookies removed: a cookie is one
// ;-delimited piece, whatever its value holds.
private func cookieKeep(_ header: String, _ names: [String]) -> [String] {
  var kept: [String] = []
  for piece in header.split(separator: ";", omittingEmptySubsequences: false) {
    let cookie = piece.trimmingCharacters(in: .whitespaces)
    let name = cookie.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      .first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    if !cookie.isEmpty && !names.contains(name) { kept.append(cookie) }
  }
  return kept
}

// The cookies these headers send, however the header is spelled, less the named ones.
func sentCookies(_ headers: VMap, _ names: [String]) -> [String] {
  headers.entries.keys.filter { "cookie" == $0.lowercased() }.flatMap { key in
    headers.entries[key]?.asString.map { cookieKeep($0, names) } ?? []
  }
}

func setCookies(_ headers: VMap, _ cookies: [String]) {
  dropHeaders(headers, ["cookie"])
  if !cookies.isEmpty {
    headers.entries["cookie"] = .string(cookies.joined(separator: "; "))
  }
}

// Removes every header of these names, whatever its case.
func dropHeaders(_ headers: VMap, _ names: [String]) {
  let drop = names.map { $0.lowercased() }
  for key in headers.entries.keys where drop.contains(key.lowercased()) {
    headers.entries.removeValue(forKey: key)
  }
}

// The control of a direct call, with the headers it passes beside it over the control's own.
func directCtrl(_ fetchargs: VMap?) -> VMap {
  let ctrl = VMap()
  for (k, v) in gp(fetchargs, "ctrl").asMap?.entries ?? [:] {
    ctrl.entries[k] = v
  }
  if let own = gp(fetchargs, "headers").asMap {
    let headers = VMap()
    for (k, v) in ctrl.entries["headers"]?.asMap?.entries ?? [:] {
      headers.entries[k] = v
    }
    dropHeaders(headers, own.entries.keys)
    for (k, v) in own.entries {
      headers.entries[k] = v
    }
    ctrl.entries["headers"] = .map(headers)
  }
  return ctrl
}

// A name after the place it is sent in. A header's has no case; a cookie's
// and a query parameter's have one.
func placed(_ at: String, _ name: String) -> String {
  at + ":" + ("header" == at ? name.lowercased() : name)
}

private func parted(_ pair: String) -> (name: String, value: String) {
  let at = pair.firstIndex(of: "=") ?? pair.endIndex
  return (name: pair[..<at].trimmingCharacters(in: .whitespaces),
    value: pair[at...].dropFirst().trimmingCharacters(in: .whitespaces))
}

private func unescaped(_ text: String) -> String {
  text.removingPercentEncoding ?? text
}

// The names, decoded, and the values of the query a path holds.
private func pathQuery(_ path: String) -> [(name: String, value: String)] {
  partUrl(path).query.dropFirst().split(separator: "&").map { pair in
    let (name, value) = parted(String(pair))
    return (name: unescaped(name), value: value)
  }
}

private func namesIn(_ headers: VMap?, _ query: VMap?, _ path: String) -> [String] {
  var names: [String] = []
  for (name, val) in headers?.entries ?? [:] where !isNil(val) {
    names.append(placed("header", name))
  }
  for (name, val) in query?.entries ?? [:] where !isNil(val) {
    names.append(placed("query", name))
  }
  names += sentCookies(headers ?? VMap(), []).map { placed("cookie", parted($0).name) }
  names += pathQuery(path).map { placed("query", $0.name) }
  return names
}

// The names a call passes itself: in its headers, in the header and cookie
// arguments its operation declares, and in the query of a direct call or of
// the path. A query argument gives way to the client's credential: the types
// name it, so a call may pass a placeholder there.
func ownNames(_ ctx: Context) -> [String] {
  let direct = ctx.out["direct"] as? VMap
  let path = gp(direct, "path").asString ?? gp(ctx.point, "orig").asString ?? ""
  var own = namesIn(callHeaders(ctx), gp(direct, "query").asMap, path)
  for at in ["header", "cookie"] {
    for arg in carriedArgs(ctx, at) {
      let names = "cookie" == at ? cookieKeep(cookiePair(arg.wire, arg.val), []).map { parted($0).name } : [arg.wire]
      own += names.map { placed(at, $0) }
    }
  }
  return own
}

// The names what the request carries is sent under.
func sentNames(_ ctx: Context) -> [String] {
  namesIn(ctx.spec?.headers, ctx.spec?.query, ctx.spec?.path ?? "")
}

func schemeNames(_ ctx: Context?, _ schemes: [VMap], _ lone: Bool) -> [String] {
  let asked: Value = lone ? option(ctx, OPTION["auth.name"]) : .noval
  return schemes.flatMap { scheme -> [String] in
    let auth = gp(scheme, "auth")
    let signs = "hmac" == gp(scheme, "kind").asString
    let at = signs ? "header" : gp(auth, "in").asString ?? "header"
    let names: [Value] = signs ? [gpath(scheme, "hmac", "header")] : [gp(auth, "name"), asked]
    return names.compactMap { $0.asString }.filter { !$0.isEmpty }.map { placed(at, $0) }
  }
}

// The names these sets and the client's own send a credential under.
func credentialNames(_ ctx: Context?, _ sets: [VMap]) -> [String] {
  let set = setSchemes(declaredSet(ctx))
  return schemeNames(ctx, set, 1 == set.count) + sets.flatMap { schemeNames(ctx, setSchemes($0), false) }
}

// Beside a credential of the client's, what the caller set under a scheme's
// name stays only where the call passes it or its scheme lacks a credential.
// Takes the rest out of the headers, and returns the query parameters that go.
func dropCaller(_ ctx: Context?, _ headers: VMap, _ own: [String], _ lacking: [VMap]) -> [String] {
  let lone = 1 == setSchemes(declaredSet(ctx)).count
  let kept = own + schemeNames(ctx, lacking, lone)
  let gone = credentialNames(ctx, Array(configSets(ctx).prefix(1))).filter { !kept.contains($0) }
  let goneFrom = { (at: String) -> [String] in
    gone.filter { $0.hasPrefix(at + ":") }.map { String($0.dropFirst(at.count + 1)) }
  }
  dropHeaders(headers, goneFrom("header"))
  let cookies = sentCookies(headers, goneFrom("cookie"))
  if cookies.count < sentCookies(headers, []).count {
    setCookies(headers, cookies)
  }
  return goneFrom("query")
}

private func registerNamed(_ ctx: Context, _ names: [String], _ at: String, _ name: String, _ values: Value...) {
  if names.contains(placed(at, name)) {
    for val in values where !isNil(val) {
      ctx.utility!.cleanAdd(ctx, .string(wireText(val)))
    }
  }
}

// A value the caller sends under a scheme's name is a credential: a redirect
// to another origin and a cleaned copy drop only what the registry knows. A
// parameter the call does not pass itself may yet give way to what the secrets
// feature resolves, so that feature registers those it leaves.
func registerCaller(_ ctx: Context, _ own: [String]) {
  guard let spec = ctx.spec else {
    return
  }
  let names = credentialNames(ctx, configSets(ctx))
  for (name, val) in spec.headers.entries {
    registerNamed(ctx, names, "header", name, val)
  }
  for cookie in sentCookies(spec.headers, []) {
    let (name, value) = parted(cookie)
    registerNamed(ctx, names, "cookie", name, .string(value), .string(unescaped(value)))
  }
  let resolves = featureOption(ctx, "secrets", "active") == .bool(true)
  for (name, val) in spec.query.entries where !resolves || own.contains(placed("query", name)) {
    registerNamed(ctx, names, "query", name, val)
  }
  registerQuery(ctx, spec.path, spec.params)
}

// Registers what the query of a URL or a path carries under a scheme's name.
func registerQuery(_ ctx: Context?, _ url: String, _ params: VMap? = nil) {
  guard let ctx = ctx else {
    return
  }
  let names = credentialNames(ctx, configSets(ctx))
  for (name, value) in pathQuery(url) {
    if value.hasPrefix("{") && value.hasSuffix("}") {
      registerNamed(ctx, names, "query", name, gp(params, String(value.dropFirst().dropLast())))
    } else {
      registerNamed(ctx, names, "query", name, .string(value), .string(unescaped(value)))
    }
  }
}

func configSets(_ ctx: Context?) -> [VMap] {
  (gp(ctx?.config, "sets").asList?.items ?? []).compactMap { $0.asMap }
}

func prepareParamsUtil(_ ctx: Context) -> VMap {
  let utility = ctx.utility!
  var paramdefs: VList = VList()
  if let argsMap = gp(ctx.point, "args").asMap, let pl = gp(argsMap, "params").asList {
    paramdefs = pl
  }

  let prepared = VMap()
  for pv in paramdefs.items {
    guard let pdm = pv.asMap else { continue }
    let pd = ParamDef(pdm)
    let val = utility.param(ctx, pd)
    if !isNil(val) && pd.name != "" { prepared.entries[pd.name] = val }
  }
  return prepared
}

func prepareQueryUtil(_ ctx: Context) -> VMap {
  let reqmatch = ctx.reqmatch

  var paramnames: [Value] = []
  if let pl = gp(ctx.point, "params").asList { paramnames.append(contentsOf: pl.items) }
  // A path parameter travels in the path. The generated config lists them as
  // args.params, which prepareParams reads; params is the older list of names.
  if let apl = gpath(ctx.point, "args", "params").asList {
    for pd in apl.items {
      paramnames.append(gp(pd, "name"))
    }
  }
  // A header or cookie parameter travels in the headers, which prepareHeaders
  // fills, and a field the point's body declares travels in the body, which
  // prepareBody fills, unless a query parameter shares its name: then both
  // are sent.
  var declared: [Value] = []
  if let dql = gpath(ctx.point, "args", "query").asList {
    for qd in dql.items {
      declared.append(gp(qd, "name"))
    }
  }
  for located in [gpath(ctx.point, "args", "header"), gpath(ctx.point, "args", "cookie")] {
    guard let defs = located.asList else { continue }
    for hd in defs.items {
      let name = gp(hd, "name")
      if let s = name.asString, !containsStr(declared, s) {
        paramnames.append(name)
      }
    }
  }
  for name in gp(ctx.point, "fields").asList?.items ?? [] {
    if let s = name.asString, !containsStr(declared, s) {
      paramnames.append(name)
    }
  }

  // A query parameter travels under the name the definition gives it, its
  // orig, which the model may have renamed for the caller.
  var wire: [String: String] = [:]
  if let aql = gpath(ctx.point, "args", "query").asList {
    for qd in aql.items {
      if let name = gp(qd, "name").asString, let orig = gp(qd, "orig").asString, !orig.isEmpty {
        wire[name] = orig
      }
    }
  }

  let query = VMap()
  for item in items(.map(reqmatch)) {
    let key = item[0].asString ?? ""
    let val = item[1]
    if !isNil(val) && "$action" != key && !containsStr(paramnames, key) {
      query.entries[wire[key] ?? key] = val
    }
  }

  // A create or update passes its query arguments in its data, and the
  // client's params option gives one the call does not.
  for arg in callArgs(ctx, "query") where !containsStr(paramnames, arg.name) {
    var val = arg.val
    if isNil(val) && isNil(query.entries[arg.wire] ?? .noval) {
      val = paramDefault(ctx, arg.name, arg.wire)
    }
    if !isNil(val) { query.entries[arg.wire] = val }
  }
  return query
}

private func containsStr(_ list: [Value], _ s: String) -> Bool {
  return list.contains { $0.asString == s }
}

// The name a call gives an argument: the model's, unless only the other is given.
private func givenName(_ ctx: Context, _ name: String, _ other: String) -> String {
  return [name, other].first { key in
    !key.isEmpty && [ctx.reqmatch, ctx.reqdata, ctx.match, ctx.data].contains { !isNil(gp($0, key)) }
  } ?? name
}

// The model's name for the query argument that travels under this one.
private func queryName(_ point: VMap?, _ wire: String) -> String {
  for arg in declaredArgs(point, "query") {
    let name = gp(arg, "name").asString ?? ""
    let orig = gp(arg, "orig").asString ?? ""
    if !name.isEmpty && wire == (orig.isEmpty ? name : orig) { return name }
  }
  return wire
}

// An argument that holds itself has no text: it is refused by name.
func refuseCircularArg(_ ctx: Context) throws {
  func check(_ val: Value, _ name: () -> String) throws {
    guard let at = ringAt(val) else { return }
    let place = at.isEmpty ? name() : name() + "." + at
    throw ctx.makeError("request_param_encode", "the value of \"\(place)\" has no text (a circular reference)")
  }

  if "graphql" != gp(ctx.point, "kind").asString {
    for (key, val) in ctx.spec?.params.entries ?? [:] {
      try check(val) { givenName(ctx, key, paramAlias(ctx.point, key)) }
    }
    for (key, val) in ctx.spec?.query.entries ?? [:] {
      try check(val) { givenName(ctx, queryName(ctx.point, key), key) }
    }
  }
  for kind in ctx.circular ? ["header", "cookie"] : [] {
    for arg in callArgs(ctx, kind) { try check(arg.val) { arg.name } }
  }
  for headers in [ctx.ctrl.headers, ctx.spec?.headers] {
    for (name, val) in headers?.entries ?? [:] { try check(val) { name } }
  }
}

// A body that holds itself has no JSON form: it is refused by name.
func refuseCircularBody(_ ctx: Context, _ body: Value) throws {
  guard let at = ringAt(body) else { return }
  let place = at.isEmpty ? "" : " of \"\(at)\""
  throw ctx.makeError("request_body_encode",
    "request body: the value\(place) has no JSON form (a circular reference)")
}

func prepareBodyUtil(_ ctx: Context) throws -> Value {
  let op = ctx.op!
  let kind = gpath(ctx.point, "body", "kind").asString ?? ""
  var body: Value = .noval
  if op.input == "data" {
    try liftSources(ctx)
    if isRawRequest(ctx.point) { return try rawBodyOf(ctx, ctx.sources ?? VMap()) }
    body = ctx.utility!.transformRequest(ctx)
    if kind == "form" || kind == "multipart" {
      try refuseCircularBody(ctx, body)
      try refuseCircularBody(ctx, .map(ctx.sources ?? VMap()))
      return try encodeBody(ctx, kind, body)
    }
  } else if let fields = gp(ctx.point, "fields").asList, !fields.items.isEmpty {
    body = .map(matchBody(ctx, fields))
  }
  return kind == "none" ? undeclaredBody(body) : body
}

// The definition declares no body, so one goes out only where the call gives
// more than the operation's arguments.
private func undeclaredBody(_ body: Value) -> Value {
  return isempty(body) ? .noval : body
}

// The encoded body, with its content type replacing any the headers carry: a
// multipart boundary is the encoder's alone to choose.
private func encodeBody(_ ctx: Context, _ kind: String, _ data: Value) throws -> Value {
  guard let encode = ctx.utility?.codec[kind] as? Utility.BodyEncoder else {
    throw ctx.makeError("body_codec_missing", "This SDK was generated without a \(kind) encoder.")
  }

  let files = ctx.sources ?? VMap()
  let deep = (gpath(ctx.point, "body", "fields").asList?.items ?? [])
    .filter { gp($0, "style").asString == "deepObject" }.map { gp($0, "name").asString }
  for (name, file) in files.entries {
    for (i, item) in (file.asList?.items ?? [file]).enumerated() {
      let place = file.isList ? name + "." + String(i) : name
      try refuseFormless(ctx, item, place)
      if deep.contains(name) { try refuseInner(ctx, item, place) }
    }
  }

  let encoded = try encode(ctx, data, files)

  if let headers = ctx.spec?.headers {
    for k in headers.entries.keys where k.lowercased() == "content-type" {
      _ = headers.entries.removeValue(forKey: k)
    }
    headers.entries["content-type"] = .string(encoded.media)
  }

  return encoded.body
}

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
private func matchBody(_ ctx: Context, _ fields: VList) -> VMap {
  var routed: [Value] = gp(ctx.point, "params").asList?.items ?? []
  for pd in gpath(ctx.point, "args", "params").asList?.items ?? [] {
    routed.append(gp(pd, "name"))
  }
  for kind in ["header", "cookie", "query"] {
    for ad in gpath(ctx.point, "args", kind).asList?.items ?? [] where gp(ad, "field").asBool != true {
      routed.append(gp(ad, "name"))
    }
  }

  let body = VMap()
  for field in fields.items {
    guard let name = field.asString else { continue }
    let val = gp(ctx.reqmatch, name)
    if !isNil(val) && "$action" != name && !containsStr(routed, name) {
      body.entries[name] = val
    }
  }
  return body
}

// prepareAuth IS NOT HERE. It was, and it hardcoded
//
//   private let headerAuth = "authorization"
//
// WHERE THE CREDENTIAL GOES IS A FACT ABOUT THE API - header, query or
// cookie, and under what name - and apidef resolves it into
// main.kit.info.security. A template can only hold one answer, so an
// apiKey-in-query API (joplin's `?token=`) got an Authorization header it
// does not read and never got the query parameter it does.
//
// So `prepareAuthUtil` is GENERATED, into utility/PrepareAuth.swift beside
// this file, by cmp/swift/PrepareAuth_swift.ts. Same module, same internal
// symbol, so utility/Register.swift still binds it with
// `u.prepareAuth = prepareAuthUtil` and nothing else moved. Declaring it
// here as well would be an "invalid redeclaration" that fails the whole
// SwiftPM target.
//
// The seven functions above and paramUtil below do not depend on the model,
// so they stay templated, and so does the lookup it shares with makePoint.

func paramUtil(_ ctx: Context, _ paramdef: ParamDef) -> Value {
  let key = paramdef.name

  let akey = paramAlias(ctx.point, key)
  if let sp = ctx.spec, akey != "", isNil(gp(ctx.reqmatch, key)), isNil(gp(ctx.match, key)) {
    sp.alias.entries[akey] = .string(key)
  }

  return paramValue(ctx, ctx.point, key)
}

// The name a point gives a parameter in the call, if it renames it.
func paramAlias(_ point: VMap?, _ key: String) -> String {
  if let alias = gp(point, "alias").asMap, let ak = gp(alias, key).asString {
    return ak
  }
  return ""
}

// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
func paramValue(_ ctx: Context, _ point: VMap?, _ key: String) -> Value {
  let akey = paramAlias(point, key)

  var val = gp(ctx.reqmatch, key)
  if isNil(val) { val = gp(ctx.match, key) }
  if isNil(val) && akey != "" { val = gp(ctx.reqmatch, akey) }
  if isNil(val) { val = gp(ctx.reqdata, key) }
  if isNil(val) { val = gp(ctx.data, key) }

  if isNil(val) && akey != "" {
    val = gp(ctx.reqdata, akey)
    if isNil(val) { val = gp(ctx.data, akey) }
  }

  if isNil(val), let pl = gpath(point, "args", "params").asList,
    let pd = pl.items.first(where: { gp($0, "name").asString == key }) {
    val = paramDefault(ctx, key, gp(pd, "orig").asString)
  }

  return val
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
func paramDefault(_ ctx: Context, _ name: String, _ orig: String? = nil) -> Value {
  let params = option(ctx, OPTION["params"])

  var val = gp(params, name)
  if isNil(val), let orig = orig, !orig.isEmpty { val = gp(params, orig) }

  return val
}

// A model-names table beside the config it came from.
private let modelNamesLock = NSLock()
private var modelNamesLast: (config: VMap, names: [String: [String]])?

private func valuesOf(_ v: Value) -> [Value] { v.asMap.map { Array($0.entries.values) } ?? [] }

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
private func modelNames(_ config: VMap?) -> [String: [String]] {
  modelNamesLock.lock()
  defer { modelNamesLock.unlock() }
  if let config = config, let last = modelNamesLast, last.config === config {
    return last.names
  }

  var found: [String: Set<String>] = [:]
  for entity in valuesOf(gp(config, "entity")) {
    for op in valuesOf(gp(entity, "op")) {
      for point in gp(op, "points").asList?.items ?? [] {
        for pd in gpath(point, "args", "params").asList?.items ?? [] {
          if let name = gp(pd, "name").asString, !name.isEmpty,
            let orig = gp(pd, "orig").asString, !orig.isEmpty {
            found[orig, default: []].insert(name)
          }
        }
      }
    }
  }

  let names = found.mapValues { $0.sorted() }
  if let config = config {
    modelNamesLast = (config, names)
  }
  return names
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
private func directDefault(_ ctx: Context, _ name: String) -> Value {
  for model in modelNames(ctx.config)[name] ?? [] {
    let val = paramDefault(ctx, model)
    if !isNil(val) { return val }
  }
  return paramDefault(ctx, name)
}

private func withQuery(_ path: String, _ given: String) -> String {
  let text = given.hasPrefix("?") || given.hasPrefix("&") ? String(given.dropFirst()) : given
  if text.isEmpty { return path }
  let (route, query, fragment) = partUrl(path)
  let sep = query.isEmpty ? "?" : query.hasSuffix("?") || query.hasSuffix("&") ? "" : "&"
  return route + query + sep + text + fragment
}

// A raw request's arguments as the pipeline reads them: its path takes a query
// given as text. One that holds no names is refused.
func directArgs(_ ctx: Context, _ given: VMap?) throws -> VMap {
  let args = VMap(given.flatMap { ringCut(.map($0)).asMap }?.entries ?? [:])
  if let text = gp(args, "query").asString {
    args.entries["path"] = .string(withQuery(gp(args, "path").asString ?? "", text))
    args.entries["query"] = .null
  }
  for name in ["headers", "query", "params"] {
    let val = gp(args, name)
    if isNil(val) || val.asMap != nil { continue }
    throw ctx.makeError("request_args_invalid",
      "raw request: \"\(name)\" takes names with their values, got " + kindOf(val))
  }
  return args
}

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
func directParams(_ ctx: Context, _ path: String, _ params: VMap?) -> VMap {
  let out = VMap(params?.entries ?? [:])

  for placeholder in pathPlaceholders(path) {
    let name = String(placeholder.dropFirst().dropLast())
    if isNil(out.entries[name] ?? .noval) {
      let val = directDefault(ctx, name)
      if !isNil(val) { out.entries[name] = val }
    }
  }

  return out
}
