// ProjectName SDK utility: the operation pipeline stages - point resolution,
// spec/url/fetchdef construction, transport request, and response/result
// shaping.

import Foundation

// The {name} placeholders in a text, in order.
func pathPlaceholders(_ text: String) -> [String] {
  var out: [String] = []
  var open: String.Index? = nil
  for i in text.indices {
    let ch = text[i]
    if ch == "{" {
      open = i
    } else if ch == "}" || ch == "/" {
      if ch == "}", let o = open, text.index(after: o) < i {
        out.append(String(text[o...i]))
      }
      open = nil
    }
  }
  return out
}

// The path parameters of a point that neither the call nor the entity gives a
// value for, looked up as paramUtil looks them up.
private func unfilledParams(_ ctx: Context, _ point: VMap) -> [String] {
  var missing: [String] = []
  for part in gp(point, "parts").asList?.items ?? [] {
    guard let text = part.asString, pathPlaceholders(text) == [text] else { continue }
    let name = String(text.dropFirst().dropLast())
    if isNil(paramValue(ctx, point, name)) { missing.append(name) }
  }
  return missing
}

private func pointParams(_ point: VMap) -> [String] {
  return (gpath(point, "args", "params").asList?.items ?? []).compactMap { gp($0, "name").asString }
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever paramUtil would find it, any other key
// in the call's argument, the entity's selector or what a handle's call takes.
private func pointHas(_ ctx: Context, _ reqselector: VMap, _ selector: VMap, _ point: VMap,
  _ key: String) -> Bool {
  if pointParams(point).contains(key) {
    return !isNil(paramValue(ctx, point, key))
  }
  if !isNil(getprop(.map(reqselector), .string(key))) || !isNil(getprop(.map(selector), .string(key))) {
    return true
  }
  return ["query", "header", "cookie"].contains { kind in
    declaredArgs(point, kind).contains { arg in
      gp(arg, "name").asString == key && !isNil(handleArg(ctx, point, kind, arg))
    }
  }
}

// Whether the call gives what another point asks for beyond all this one does.
private func pointOutdone(_ ctx: Context, _ reqselector: VMap, _ point: VMap) -> Bool {
  return (gpath(point, "select", "unless").asList?.items ?? []).contains { names in
    (names.asList?.items ?? []).allSatisfy { pointHas(ctx, reqselector, VMap(), point, $0.asString ?? "") }
  }
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
private func pointNamed(_ reqselector: VMap, _ point: VMap) -> Int {
  return pointParams(point).filter { name in
    let akey = paramAlias(point, name)
    return !isNil(gp(reqselector, name)) || (akey != "" && !isNil(gp(reqselector, akey)))
  }.count
}

// Once the point is known, a body of bytes it answers is refused and the
// sources its binary fields carry are lifted out of the data.
func makePointUtil(_ ctx: Context) throws -> VMap? {
  let point = try selectPoint(ctx)
  try bytesRefused(ctx)
  try liftSources(ctx)
  return point
}

private func selectPoint(_ ctx: Context) throws -> VMap? {
  if let stored = ctx.out["point"], let sp = stored {
    // A PrePoint feature hook (e.g. rbac) may short-circuit the operation by
    // storing an error here; surface it before any endpoint resolution.
    if let err = sp as? Error { throw err }
    if let tm = sp as? VMap { ctx.point = tm; return tm }
  }

  let op = ctx.op!

  let allowop = option(ctx, DERIVED.allowop)
  if !opKeys(ctx).contains(where: { allows(allowop, $0) }) {
    let action = opAction(ctx).map { ":" + $0 } ?? ""
    let allowOp = listText(option(ctx, OPTION["allow.op"]))
    throw ctx.makeError("point_op_allow",
      "Operation \"\(op.name)\(action)\" not allowed by SDK option " + optionPath("allow.op")
        + " value: \"\(allowOp)\"")
  }

  if op.points.isEmpty {
    throw ctx.makeError("point_no_points",
      "Operation \"\(op.name)\" has no endpoint definitions.")
  }

  let reqselector: VMap
  let selector: VMap
  if op.input == "data" {
    reqselector = ctx.reqdata
    selector = ctx.data
  } else {
    reqselector = ctx.reqmatch
    selector = ctx.match
  }

  // A lone point still needs the call's action to agree with its own; the
  // selection below refuses a mismatch either way.
  if op.points.count == 1 &&
    gp(reqselector, "$action") == gp(gp(op.points[0], "select"), "$action") {
    ctx.point = op.points[0]
  } else {
    // Of the points the call satisfies, the one whose path it names most
    // closely; the first of equals.
    var point: VMap? = nil
    var best = -1
    for candidate in op.points {
      let selectDef = gp(candidate, "select").asMap
      var found = true

      if let selectDef = selectDef {
        if let existList = gp(selectDef, "exist").asList {
          for ek in existList.items {
            if !pointHas(ctx, reqselector, selector, candidate, ek.asString ?? "") {
              found = false; break
            }
          }
        }
      }

      if found {
        let reqAction = gp(reqselector, "$action")
        let selectAction = gp(selectDef == nil ? .noval : .map(selectDef!), "$action")
        if reqAction != selectAction { found = false }
      }

      if found && !pointOutdone(ctx, reqselector, candidate) {
        let score = pointNamed(reqselector, candidate)
        if best < score {
          point = candidate
          best = score
        }
      }
    }
    let matched = -1 < best

    // select.exist can list more than the params needed to pick a point (for
    // /boards/{id} it is Trello's 17 optional query-includes), so a plain
    // {id} call matches NOTHING. Fall back to the entity's own route rather
    // than whichever point came last.
    if !matched {
      // A request naming an action reaches here only because that action's
      // own point failed its exist test, so it is unbuildable whatever we
      // pick. Refuse it BEFORE choosing a fallback: the guard below compares
      // the chosen point's $action and would wave the request through
      // whenever the fallback lands on the action point itself.
      let unmatchedAction = gp(reqselector, "$action")
      let acting = isNil(unmatchedAction) ? [] :
        op.points.filter { unmatchedAction == gp(gp($0, "select"), "$action") }
      if !acting.isEmpty {
        var missing: [String] = []
        for cand in acting {
          for ek in gp(gp(cand, "select"), "exist").asList?.items ?? [] {
            let key = ek.asString ?? stringify(ek)
            if !pointHas(ctx, reqselector, selector, cand, key) && !missing.contains(key) {
              missing.append(key)
            }
          }
        }
        throw ctx.makeError("point_no_match",
          "Operation \"\(op.name)\" action \"\(stringify(unmatchedAction))\" has no endpoint " +
            "whose required fields are all given (missing: \(missing.joined(separator: ", "))).")
      }
      if !isNil(unmatchedAction) {
        throw ctx.makeError("point_action_invalid",
          "Operation \"\(op.name)\" action \"\(stringify(unmatchedAction))\" is not valid.")
      }

      // A terminal parameter marks a record route (/boards/{id}); a
      // cross-reference ends in the relationship's name (/posts/{id}/author).
      // Failing that, the shallower path wins. The same rule runs at
      // generation time, in helpers/opShape.ts — both sides must move
      // together.
      func partsLen(_ p: VMap) -> Int {
        return gp(p, "parts").asList?.items.count ?? 0
      }
      func terminalParam(_ p: VMap) -> Bool {
        guard let items = gp(p, "parts").asList?.items, let last = items.last else {
          return false
        }
        return (last.asString ?? "").hasPrefix("{")
      }

      func ownPoint(_ points: [VMap]) -> VMap {
        var best = points[0]
        for candidate in points {
          let candTerm = terminalParam(candidate)
          let bestTerm = terminalParam(best)
          if candTerm != bestTerm {
            if candTerm { best = candidate }
          }
          else if partsLen(candidate) < partsLen(best) {
            best = candidate
          }
        }
        return best
      }

      // A call without an action falls back to a point without one, as
      // generation does, and only to a route the call can fill.
      let plain = op.points.filter { isNil(gp(gp($0, "select"), "$action")) }
      if plain.isEmpty {
        throw ctx.makeError("point_action_required",
          "Operation \"\(op.name)\" has only action endpoints; pass $action to choose one.")
      }

      let fillable = plain.filter { unfilledParams(ctx, $0).isEmpty }

      if fillable.isEmpty {
        throw ctx.makeError("point_no_match",
          "Operation \"\(op.name)\" has no endpoint whose path parameters are all given (missing: " +
          unfilledParams(ctx, ownPoint(plain)).joined(separator: ", ") + ").")
      }

      point = ownPoint(fillable)
    }

    let reqAction = gp(reqselector, "$action")
    if !isNil(reqAction), let point = point {
      let pointSelect = gp(point, "select").asMap
      let pointAction = gp(pointSelect == nil ? .noval : .map(pointSelect!), "$action")
      if reqAction != pointAction {
        throw ctx.makeError("point_action_invalid",
          "Operation \"\(op.name)\" action \"\(stringify(reqAction))\" is not valid.")
      }
    }

    ctx.point = point
  }

  return ctx.point
}

func makeSpecUtil(_ ctx: Context) throws -> Spec {
  if let stored = ctx.out["spec"], let sp = stored {
    // A PreSpec feature hook (e.g. validate) may short-circuit the operation
    // by storing an error here; surface it before the request is built, the
    // same way makePointUtil surfaces out["point"].
    if let err = sp as? Error { throw err }
    if let cached = sp as? Spec {
      ctx.spec = cached
      return cached
    }
  }

  let utility = ctx.utility!

  let basev = try specBase(ctx)
  let prefix = option(ctx, OPTION["path.prefix"]).asString ?? ""
  let suffix = option(ctx, OPTION["path.suffix"]).asString ?? ""
  let parts = gp(ctx.point, "parts").asList

  let specmap = VMap()
  specmap.entries["base"] = .string(basev)
  specmap.entries["prefix"] = .string(prefix)
  specmap.entries["parts"] = parts == nil ? .noval : .list(parts!)
  specmap.entries["suffix"] = .string(suffix)
  specmap.entries["step"] = .string("start")

  ctx.spec = Spec(specmap)
  ctx.spec!.method = utility.prepareMethod(ctx)

  if !allows(option(ctx, DERIVED.allowmethod), ctx.spec!.method) {
    let allowMethod = listText(option(ctx, OPTION["allow.method"]))
    throw ctx.makeError("spec_method_allow",
      "Method \"\(ctx.spec!.method)\" not allowed by SDK option " + optionPath("allow.method")
        + " value: \"\(allowMethod)\"")
  }

  ctx.spec!.params = utility.prepareParams(ctx)
  ctx.spec!.query = utility.prepareQuery(ctx)
  ctx.spec!.headers = utility.prepareHeaders(ctx)

  // A call's accept names one declared response type, and wins over the client's.
  if let want = ctx.ctrl.accept {
    guard let accept = chosenMedia(ctx.point, want) else {
      let declared = declaredMedia(ctx.point).joined(separator: ", ")
      throw ctx.makeError("spec_accept_undeclared",
        "Accept \"\(want)\" is not a response type operation \"\(ctx.op?.name ?? "")\" declares " +
          "(declared: \(declared.isEmpty ? "none" : declared)).")
    }
    for key in ctx.spec!.headers.entries.keys where "accept" == key.lowercased() {
      ctx.spec!.headers.entries[key] = nil
    }
    ctx.spec!.headers.entries["accept"] = .string(accept)
  }

  if "graphql" == gp(ctx.point, "kind").asString {
    // GraphQL addresses one endpoint: no path parts, no query string, and
    // the body carries the operation. prepareBody is skipped deliberately —
    // it builds only a REST body, whereas every GraphQL op
    // posts one, including load/list/remove.
    ctx.spec!.body = utility.graphqlBody(ctx)
    ctx.spec!.path = ""
    // prepareQuery already copied the op's match arguments into the query
    // string. Those same values are bound as operation variables, so
    // leaving them would send /graphql?id=i1.
    ctx.spec!.query = VMap()
    ctx.spec!.headers.entries["content-type"] = .string(graphqlContentType)
  }
  else {
    ctx.spec!.body = try utility.prepareBody(ctx)
    ctx.spec!.path = utility.preparePath(ctx)
  }

  if let explain = ctx.ctrl.explain {
    explain.entries["spec"] = .nat(ctx.spec!)
  }

  // Whatever prepareAuth sets in the query, under whichever name, is a
  // credential, and so is what the caller sends under a scheme's name.
  let query = ctx.spec!.query.entries

  let spec = try utility.prepareAuth(ctx)
  let names = credentialNames(ctx, configSets(ctx))
  spec.authquery = spec.query.entries.keys.filter {
    query[$0] != spec.query.entries[$0] || names.contains(placed("query", $0))
  }
  ctx.spec = spec
  return spec
}

// An operation goes to the first server its point declares, unless the
// caller gave a base.
private func specBase(_ ctx: Context) throws -> String {
  guard let server = gp(ctx.point, "servers").asList?.items.first,
    gp(option(ctx, DERIVED.server), "base") == .bool(false)
  else {
    return option(ctx, OPTION["base"]).asString ?? ""
  }
  let filled = serverUrl(ctx, server)
  if let name = filled.missing.first {
    let template = gp(server, "template").asString ?? ""
    throw ctx.makeError("server_var_required", "The server variable '" + name
      + "' is required: operation \"" + (ctx.op?.name ?? "_") + "\" is sent to "
      + (template.isEmpty ? gp(server, "url").asString ?? "" : template)
      + ", which has no default for it. Pass it in the SDK option "
      + optionPath("server.variable") + ".")
  }
  return filled.url
}

func makeUrlUtil(_ ctx: Context) throws -> String {
  guard let spec = ctx.spec else {
    throw ctx.makeError("url_no_spec", "Expected context spec property to be defined.")
  }
  guard let result = ctx.result else {
    throw ctx.makeError("url_no_result", "Expected context result property to be defined.")
  }

  // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  let (route, asked, anchor) = partUrl(spec.path)
  var tail = asked + anchor
  var url = join(jtp(spec.base, spec.prefix, route, spec.suffix), "/", true)
  if spec.followed {
    let rest = route.hasPrefix("/") ? route.dropFirst() : Substring(route)
    url = spec.base + "/" + String(spec.base.isEmpty ? rest.drop(while: { "/" == $0 }) : rest)
  }
  let handled = throughHandle(ctx)
  let resmatch = handled ? VMap(ctx.match.entries) : VMap()

  // Sent with the request, never recorded as the entity's match.
  let authquery = spec.authquery

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  // A followed link keeps its own ending, whatever the route's.
  let orig = spec.followed ? "" : gp(ctx.point, "orig").asString ?? ""
  let slashed = partUrl(orig).route.hasSuffix("/") || route.hasSuffix("/")
  if slashed, spec.suffix.isEmpty, !url.hasSuffix("/") {
    url += "/"
  }
  if let authority = url.range(of: "://"), url.startIndex < authority.lowerBound,
     !url[authority.upperBound...].contains(where: { "/?#".contains($0) }) {
    url += "/"
  }

  for item in items(.map(spec.params)) {
    let key = item[0].asString ?? ""
    let val = item[1]
    let sent = simpleItems(val)
    if !sent.isEmpty {
      // A whole . or .. in the route is a dot segment, which moves the request to another one.
      let text = sent.map(escKey).joined(separator: ",")
      if nil != url.range(of: "{" + key + "}") && (text == "." || text == "..") {
        throw ctx.makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + text + "\".")
      }
      let pattern = "\\{" + escre(.string(key)) + "\\}"
      url = regexReplace(url, pattern, text)
      tail = regexReplace(tail, pattern, text)
      resmatch.entries[key] = val
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  var base = spec.base
  while base.hasSuffix("/") { base.removeLast() }
  let filled = !base.isEmpty && url.hasPrefix(base) ? String(url.dropFirst(base.count)) : url
  let unfilled = pathPlaceholders(filled + tail)
  if !unfilled.isEmpty {
    throw ctx.makeError("url_param_missing",
      "URL path has no value for " + unfilled.joined(separator: ", ") + ".")
  }

  let (_, own, fragment) = partUrl(tail)
  url += own
  var qsep = own.isEmpty ? "?" : own.hasSuffix("?") || own.hasSuffix("&") ? "" : "&"
  for item in items(.map(spec.query)) {
    let key = item[0].asString ?? ""
    let val = item[1]
    if !isNil(val) {
      for pair in queryPairs(ctx, key, val) {
        url += qsep + pair
        qsep = "&"
      }
      if !handled && !authquery.contains(key) {
        resmatch.entries[key] = val
      }
    }
  }

  result.resmatch = resmatch
  return url + fragment
}

// A URL's or a path's route, its query with the ?, and its fragment with the #.
func partUrl(_ url: String) -> (route: String, query: String, fragment: String) {
  let hash = url.firstIndex(of: "#") ?? url.endIndex
  let mark = url[..<hash].firstIndex(of: "?") ?? hash
  return (String(url[..<mark]), String(url[mark..<hash]), String(url[hash...]))
}

// What the simple style of a path or a header sends: a list's items, or a map's
// names and values in turn, without a null one.
func simpleItems(_ val: Value) -> [String] {
  let all = ismap(val) ? items(val).filter { !isNil($0[1]) }.flatMap { $0 } : val.asList?.items ?? [val]
  return all.filter { !isNil($0) }.map { wireText($0) }
}

private let queryDelimiter: [String: String] = [
  "spaceDelimited": "%20", "pipeDelimited": "%7C", "tabDelimited": "%09",
]

private func escKey(_ key: String) -> String { escurl(.string(key)) }

private func escVal(_ val: Value) -> String {
  if case .null = val { return "" }
  return escurl(.string(wireText(val)))
}

// What a name of a deepObject's map holds: a list of plain values is one text,
// with commas, and a null an empty one.
private func deepHeld(_ val: Value) -> Value {
  if isNil(val) { return .string("") }
  if !isFlat(val) { return val }
  let texts = simpleItems(val)
  return texts.isEmpty ? .noval : .string(texts.joined(separator: ","))
}

private func bracketed(_ name: String, _ val: Value) -> [String] {
  return deepPairs(name, val).map { escKey($0.name) + "=" + escVal($0.value) }
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
private func queryPairs(_ ctx: Context, _ key: String, _ val: Value) -> [String] {
  let isList = islist(val)
  let isMap = ismap(val)
  if !isList && !isMap {
    return [escKey(key) + "=" + escVal(val)]
  }
  // A name that a followed link repeats goes out as the link has it.
  let followed = ctx.spec?.followed ?? false
  let args = followed ? [] : gpath(ctx.point, "args", "query").asList?.items ?? []
  let arg = args.first { gp($0, "orig").asString == key }
    ?? args.first { gp($0, "name").asString == key }
    ?? .noval
  let style = gp(arg, "style").asString ?? "form"
  let explode = gp(arg, "explode").asBool ?? ("form" == style)
  let deep = "deepObject" == style
  if isList && deep { return bracketed(key, val) }
  var pairs: [String] = []
  var parts: [String] = []
  for item in items(val) {
    let k = item[0].asString ?? ""
    let v = item[1]
    if deep {
      pairs += bracketed(key + "[" + k + "]", deepHeld(v))
    } else if explode {
      pairs.append(escKey(isList ? key : k) + "=" + escVal(v))
    } else if isList {
      parts.append(escVal(v))
    } else {
      parts.append(escKey(k))
      parts.append(escVal(v))
    }
  }
  if !parts.isEmpty {
    pairs.append(escKey(key) + "=" + parts.joined(separator: queryDelimiter[style] ?? ","))
  }
  return pairs
}

func makeFetchDefUtil(_ ctx: Context) throws -> VMap {
  guard let spec = ctx.spec else {
    throw ctx.makeError("fetchdef_no_spec", "Expected context spec property to be defined.")
  }

  if ctx.result == nil { ctx.result = Result(nil) }

  spec.step = "prepare"

  let url = try ctx.utility!.makeUrl(ctx)
  spec.url = url
  dropUnusedType(ctx, spec)

  let fetchdef = VMap()
  fetchdef.entries["url"] = .string(url)
  fetchdef.entries["method"] = .string(spec.method)
  fetchdef.entries["headers"] = .map(spec.headers)
  if let signal = ctx.ctrl.signal {
    fetchdef.entries["signal"] = .nat(signal)
  }

  if let transfer = ctx.transfer {
    fetchdef.entries["transfer"] = .map(transfer)

    // The core read, without the binary feature, asks for the bytes as stored.
    if transfer.entries["direction"]?.asString == "read",
      !(transfer.entries["receive"]?.asNative is (Context, Response) throws -> Void)
    {
      let headers = VMap()
      for (key, value) in spec.headers.entries where key.lowercased() != "accept-encoding" {
        headers.entries[key] = value
      }
      headers.entries["accept-encoding"] = .string("identity")
      fetchdef.entries["headers"] = .map(headers)
    }
  }

  if let plan = spec.body.asNative as? BodyPlan {
    if plan.spent {
      throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one " +
        "has been: build a new one to send it again.")
    }
    planBody(ctx, plan, fetchdef)
  } else if !isNil(spec.body) {
    fetchdef.entries["body"] = requestBody(ctx.point, spec.body)
  }

  return fetchdef
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
private func dropUnusedType(_ ctx: Context, _ spec: Spec) {
  let bare = isNil(spec.body) && !["GET", "HEAD"].contains(spec.method)
  if bare && !ownNames(ctx).contains(placed("header", "content-type")) {
    dropHeaders(spec.headers, ["content-type"])
  }
}

// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
private func planBody(_ ctx: Context, _ plan: BodyPlan, _ fetchdef: VMap) {
  let reader: () throws -> Data? = plan.reader(ctx)
  fetchdef.entries["body"] = .nat(reader)
  let headers = VMap()
  for (key, value) in gp(fetchdef, "headers").asMap?.entries ?? [:] where key.lowercased() != "content-length" {
    headers.entries[key] = value
  }
  if let size = plan.size {
    headers.entries["content-length"] = .string(String(size))
  }
  fetchdef.entries["headers"] = .map(headers)
  if plan.replayable {
    let reopen: () -> (() throws -> Data?) = { plan.reader(ctx) }
    fetchdef.entries["reopen"] = .nat(reopen)
  }
}

func makeRequestUtil(_ ctx: Context) throws -> Response {
  if let stored = ctx.out["request"], let sp = stored {
    // A PreRequest feature hook (the binary feature's switches) refuses the
    // request by storing its error here.
    if let err = sp as? Error { throw err }
    if let cached = sp as? Response { return cached }
  }

  let utility = ctx.utility!

  var response = Response(nil)
  let result = Result(nil)
  ctx.result = result

  guard let spec = ctx.spec else {
    throw ctx.makeError("request_no_spec", "Expected context spec property to be defined.")
  }

  let fetchdef: VMap
  do {
    fetchdef = try utility.makeFetchDef(ctx)
  } catch {
    response.err = error
    ctx.response = response
    spec.step = "postrequest"
    return response
  }

  // Not the transfer record, which later holds an in-memory read's bytes.
  if let explain = ctx.ctrl.explain {
    let shown = VMap(fetchdef.entries)
    _ = shown.entries.removeValue(forKey: "transfer")
    _ = shown.entries.removeValue(forKey: "reopen")
    explain.entries["fetchdef"] = .map(shown)
  }

  // What the transport is handed, for the hooks after this step.
  ctx.out["fetchdef"] = fetchdef

  spec.step = "prerequest"

  let url = gp(fetchdef, "url").asString ?? ""

  var fetched: Value = .noval
  var fetchErr: Error? = nil
  do {
    if ctx.ctrl.cancelled {
      throw ctx.makeError("request_aborted", "request aborted")
    }
    if let plan = spec.body.asNative as? BodyPlan,
      let reader = gp(fetchdef, "body").asNative as? () throws -> Data?
    {
      try plan.checkEmpty(ctx, reader, ctx.ctrl.signal)
    }
    fetched = try utility.fetcher(ctx, url, fetchdef)
  } catch {
    fetchErr = error
  }

  // A request that failed once its signal cancelled failed because of it,
  // whatever the transport threw for it.
  if fetchErr != nil && ctx.ctrl.cancelled {
    response.err = ctx.makeError("request_aborted", "request aborted")
  } else if let fe = fetchErr {
    response.err = fe
  } else if isNil(fetched) {
    let m = VMap()
    m.entries["err"] = .nat(ctx.makeError("request_no_response", "response: undefined"))
    response = Response(m)
  } else if let fm = fetched.asMap {
    registerLocation(ctx, url, fetched)
    response = Response(fm)
  } else {
    response.err = ctx.makeError("request_invalid_response", "response: invalid type")
  }

  // A source that failed while the transport read it says why; the
  // transport's own report names only itself.
  if let plan = spec.body.asNative as? BodyPlan, let failure = plan.failure, response.err != nil,
    ctx.ctrl.signal?() != true
  {
    response.err = failure
  }

  // Whatever the request ended with, the sources it did not read are let go.
  (spec.body.asNative as? BodyPlan)?.release()

  spec.step = "postrequest"
  ctx.response = response
  return response
}

func makeResponseUtil(_ ctx: Context) throws -> Response {
  if let cached = ctx.out["response"] as? Response { return cached }

  let utility = ctx.utility!

  guard let spec = ctx.spec else {
    throw ctx.makeError("response_no_spec", "Expected context spec property to be defined.")
  }
  guard let response = ctx.response else {
    throw ctx.makeError("response_no_response", "Expected context response property to be defined.")
  }
  guard let result = ctx.result else {
    throw ctx.makeError("response_no_result", "Expected context result property to be defined.")
  }

  spec.step = "response"

  _ = utility.resultBasic(ctx)
  _ = utility.resultHeaders(ctx)
  _ = utility.resultBody(ctx)

  // GraphQL reports failures as a top-level `errors` array under HTTP 200,
  // so resultBasic's status check never sees them. Lift them here, before
  // the response transform tries to unwrap data that is not there.
  _ = utility.graphqlErrors(ctx)

  _ = utility.transformResponse(ctx)

  if result.err == nil {
    result.ok = true
  }

  if let explain = ctx.ctrl.explain {
    explain.entries["result"] = .nat(result)
  }

  return response
}

func makeResultUtil(_ ctx: Context) throws -> Result {
  if let cached = ctx.out["result"] as? Result { return cached }

  let op = ctx.op!
  let entity = ctx.entity

  guard let spec = ctx.spec else {
    throw ctx.makeError("result_no_spec", "Expected context spec property to be defined.")
  }
  guard let result = ctx.result else {
    throw ctx.makeError("result_no_result", "Expected context result property to be defined.")
  }

  spec.step = "result"

  _ = ctx.utility!.transformResponse(ctx)

  if op.name == "list" {
    let resdata = result.resdata
    result.resdata = .list([])

    if let list = resdata.asList, list.items.count > 0, let entity = entity {
      let entities = VList()
      for entry in list.items {
        let ent = entity.make()
        ent.data(entry)
        entities.items.append(.nat(ent))
      }
      result.resdata = .list(entities)
    }
  }

  if let explain = ctx.ctrl.explain {
    explain.entries["result"] = .nat(result)
  }

  return result
}
