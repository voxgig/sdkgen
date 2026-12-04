// In-memory mock transport for testing without a live server. Serves the
// per-entity fixture data supplied via the test feature options (`entity`) and
// answers CRUD requests the way a REST server would. An optional `net` block
// layers deterministic network-behaviour simulation over the mock.

import Foundation

// The key a list's response transform
// ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
private func testItemEnvelopeKey(_ restf: Value?) -> String? {
  guard case .list(let spec)? = restf, spec.items.count == 3,
        case .string(let each) = spec.items[0], each == "`$EACH`",
        case .string(let body) = spec.items[1], body == "body",
        case .map(let child) = spec.items[2],
        case .string(let merge)? = child.entries["`$MERGE`"],
        merge.count > 3, merge.hasPrefix("`."), merge.hasSuffix("`") else { return nil }
  let key = String(merge.dropFirst(2).dropLast(1))
  guard !key.contains(where: { $0 == "." || $0 == "`" || $0 == "$" }) else { return nil }
  return key
}

// THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
// `transform.res: `body.item`` describes an API that answers {"item": {...}},
// and the response transform unwraps that key on the way back. Returning the
// bare payload means the transform unwraps a property that is not there and
// the caller gets nothing. Mirrors the go/ts/lua/php mocks.
private func testEnvelope(_ ctx: Context, _ data: Value) -> Value {
  if case .noval = data { return data }
  if case .null = data { return data }
  guard let point = ctx.point else { return data }
  guard case .map(let tm)? = point.entries["transform"] else { return data }
  if let key = testItemEnvelopeKey(tm.entries["res"]), case .list(let items) = data {
    return .list(VList(items.items.map { item -> Value in
      let wrapped = VMap()
      wrapped.entries[key] = item
      return .map(wrapped)
    }))
  }
  guard case .string(let spec)? = tm.entries["res"] else { return data }
  // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
  // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
  guard spec.hasPrefix("`body."), spec.hasSuffix("`"), spec.count >= 8 else { return data }
  let inner = String(spec.dropFirst(6).dropLast(1))
  guard !inner.isEmpty else { return data }
  var out = data
  for seg in inner.split(separator: ".", omittingEmptySubsequences: false).reversed() {
    let wrapped = VMap()
    wrapped.entries[String(seg)] = out
    out = .map(wrapped)
  }
  return out
}

private func testRespond(_ ctx: Context, _ status: Int, _ data: Value, _ extra: VMap?) -> Value {
  let res = VMap()
  res.entries["status"] = .int(Int64(status))
  res.entries["statusText"] = .string("OK")
  let captured = testEnvelope(ctx, data)
  res.entries["json"] = .nat({ () -> Value in captured } as NativeCall0)
  // Bytes, not text: the mock offers no text.
  res.entries["body"] = .nat(Data("not-used".utf8))
  if let extra = extra {
    for (k, v) in extra.entries { res.entries[k] = v }
  }
  return .map(res)
}

private func testHeld(_ src: VMap, _ key: String) -> Bool {
  let v = gp(src, key)
  return !isNil(v) && v != .string("__UNDEFINED__")
}

// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
private func testDeclaredIdField(_ config: VMap?, _ entityName: String) -> String? {
  guard let config = config,
        let field = getpath(.map(config), jtp("entity", entityName, "id", "field")).asString,
        field != "", field != "id" else { return nil }
  return field
}

// The record the mock keeps: the request data without `$body`, which only the
// wire carries.
private func testRecord(_ reqdata: VMap) -> VMap {
  let out = VMap()
  for (k, v) in reqdata.entries where k != "$body" {
    out.entries[k] = v
  }
  return out
}

private func testBuildArgs(_ ctx: Context, _ op: Operation, _ args: VMap?) -> Value {
  let opname = op.name

  let cfg: Value = ctx.config == nil ? .noval : .map(ctx.config!)
  let points = getpath(cfg, jtp("entity", ctx.entity!.getName(), "op", opname, "points"))

  // Pick the entity's own endpoint from config, not a cross-reference from
  // another resource that also returns it — the same rule makePoint falls
  // back to, so the seed-data query is built from the endpoint the request
  // will actually be sent to: a terminal `{id}` marks a record route, and
  // failing that the shallower path wins.
  func pointPartsLen(_ p: Value) -> Int {
    return getprop(p, .string("parts")).asList?.items.count ?? 0
  }
  func pointTerminalParam(_ p: Value) -> Bool {
    guard let items = getprop(p, .string("parts")).asList?.items, let last = items.last else {
      return false
    }
    return (last.asString ?? "").hasPrefix("{")
  }

  var point = getelem(points, .int(0))
  if let candidates = points.asList?.items {
    for cand in candidates {
      let candTerm = pointTerminalParam(cand)
      let bestTerm = pointTerminalParam(point)
      if candTerm != bestTerm {
        if candTerm { point = cand }
      }
      else if pointPartsLen(cand) < pointPartsLen(point) {
        point = cand
      }
    }
  }

  // Path AND query: a path-only read misses a query-addressed record
  // (e.g. GET /result?trace_id=), which has no path param at all.
  let reqdArgs = VList()
  for kind in ["params", "query"] {
    let argsPath = getpath(point, jtp("args", kind))
    reqdArgs.items.append(contentsOf: select(argsPath, .map(vm(("reqd", .bool(true))))).asList?.items ?? [])
  }
  let reqd = transformKept(.list(reqdArgs), jtp("`$EACH`", "", "`$KEY.name`"))

  let qand = VList()
  let q = VMap()
  q.entries["`$AND`"] = .list(qand)

  let entityName = ctx.entity!.getName()
  let idfrom = getpath(cfg, jtp("entity", entityName, "id", "from"))

  var names: [String] = args == nil ? [] : keysof(.map(args!))

  // With no id in the call, the entity's held id (or composite parts) stands in.
  if args == nil || isNil(gp(args!, "id")) {
    let declared = getpath(cfg, jtp("entity", entityName, "id", "parts")).asList?.items
    let parts: [Value] = declared ?? (opname == "list" ? [] : [.string("id")])
    for part in parts {
      let pname = part.asString ?? stringify(part)
      if !names.contains(pname) && (testHeld(ctx.match, pname) || testHeld(ctx.data, pname)) {
        names.append(pname)
      }
    }
  }

  for key in names {
    let isId = key == "id"
    let selected = select(reqd, .string(key))
    let isReqd = !isempty(selected)

    if isId || isReqd {
      let v = ctx.utility!.param(ctx, .string(key))
      let ka = gp(op.alias, key)

      let qor = VList()
      let qm1 = VMap()
      qm1.entries[key] = v
      qor.items.append(.map(qm1))
      if let kas = ka.asString {
        let qm2 = VMap()
        qm2.entries[kas] = v
        qor.items.append(.map(qm2))
      }

      // An alternative, never a replacement: a seed keeping the parameter
      // flat is still found.
      if let kf = getprop(idfrom, .string(key)).asString, kf != key {
        var nest: Value = v
        for seg in kf.split(separator: ".").reversed() {
          let m = VMap()
          m.entries[String(seg)] = nest
          nest = .map(m)
        }
        qor.items.append(nest)
      }

      let qorm = VMap()
      qorm.entries["`$OR`"] = .list(qor)
      qand.items.append(.map(qorm))
    }
  }

  if let explain = ctx.ctrl.explain {
    let tm = VMap()
    tm.entries["query"] = .map(q)
    explain.entries["test"] = .map(tm)
  }

  return .map(q)
}

public final class TestFeature: BaseFeature {
  private var client: ProjectNameSDK?
  private var options: VMap?
  private var netcalls = 0

  public override init() {
    super.init()
    version = "0.0.1"
    name = "test"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options

    let entity = gp(options, "entity").asMap ?? VMap()

    client!.mode = "test"

    // Ensure entity ids are correct.
    _ = walk(.map(entity), { key, val, _, path in
      if path.count == 2, val.isMap, key.asString != nil {
        val.asMap!.entries["id"] = .string(strkey(key))
        if let idField = testDeclaredIdField(ctx.config, path[0]) {
          val.asMap!.entries[idField] = .string(strkey(key))
        }
      }
      return val
    }, nil)

    let testFetcher: FetcherFunc = { ctx2, _fullurl, _fetchdef in
      let op = ctx2.op!
      let entmap = gp(entity, op.entity).asMap ?? VMap()

      if op.name == "load" {
        let args = testBuildArgs(ctx2, op, ctx2.reqmatch)
        let found = select(.map(entmap), args)
        let ent = getelem(found, .int(0))
        if isNil(ent) {
          let extra = VMap()
          extra.entries["statusText"] = .string("Not found")
          return testRespond(ctx2, 404, .noval, extra)
        }
        _ = try? delprop(ent, .string("$KEY"))
        return testRespond(ctx2, 200, clone(ent), nil)
      } else if op.name == "list" {
        let args = testBuildArgs(ctx2, op, ctx2.reqmatch)
        let found = select(.map(entmap), args)
        if isNil(found) {
          let extra = VMap()
          extra.entries["statusText"] = .string("Not found")
          return testRespond(ctx2, 404, .noval, extra)
        }
        if let fl = found.asList {
          for item in fl.items { _ = try? delprop(item, .string("$KEY")) }
        }
        return testRespond(ctx2, 200, clone(found), nil)
      } else if op.name == "update" || op.name == "patch" {
        let args = testBuildArgs(ctx2, op, testRecord(ctx2.reqdata))
        let found = select(.map(entmap), args)
        let ent = getelem(found, .int(0))
        if isNil(ent) {
          // update miss: 404, never another record
          let extra = VMap()
          extra.entries["statusText"] = .string("Not found")
          return testRespond(ctx2, 404, .noval, extra)
        }
        if ent.isMap {
          _ = merge(.list(VList([ent, .map(testRecord(ctx2.reqdata))])))
        }
        _ = try? delprop(ent, .string("$KEY"))
        return testRespond(ctx2, 200, clone(ent), nil)
      } else if op.name == "remove" {
        let args = testBuildArgs(ctx2, op, ctx2.reqmatch)
        let found = select(.map(entmap), args)
        let ent = getelem(found, .int(0))
        if let entm2 = ent.asMap {
          let id = gp(entm2, "id")
          _ = try? delprop(.map(entmap), id)
        }
        return testRespond(ctx2, 200, .noval, nil)
      } else if op.name == "create" {
        _ = testBuildArgs(ctx2, op, ctx2.reqdata)
        var id = ctx2.utility!.param(ctx2, .string("id"))
        if isNil(id) {
          id = .string(String(
            format: "%04x%04x%04x%04x",
            Int.random(in: 0..<0x10000), Int.random(in: 0..<0x10000),
            Int.random(in: 0..<0x10000), Int.random(in: 0..<0x10000)))
        }
        let ent = clone(.map(testRecord(ctx2.reqdata)))
        if let entm = ent.asMap {
          entm.entries["id"] = id
          if let idField = testDeclaredIdField(ctx2.config, op.entity), isNil(entm.entries[idField] ?? .noval) {
            entm.entries[idField] = id
          }
          if let idStr = id.asString { entmap.entries[idStr] = .map(entm) }
          _ = try? delprop(.map(entm), .string("$KEY"))
          return testRespond(ctx2, 200, clone(.map(entm)), nil)
        }
        return testRespond(ctx2, 200, ent, nil)
      }

      let extra = VMap()
      extra.entries["statusText"] = .string("Unknown operation")
      return testRespond(ctx2, 404, .noval, extra)
    }

    // Optional network behaviour simulation over the mock transport.
    let net = gp(options, "net").asMap
    ctx.utility!.fetcher = net == nil ? testFetcher : makeNetsim(net!, testFetcher)
  }

  private func makeNetsim(_ net: VMap, _ inner: @escaping FetcherFunc) -> FetcherFunc {
    netcalls = 0

    func pickLatency() -> Int {
      let l = gp(net, "latency")
      if isNil(l) { return 0 }
      if let lm = l.asMap {
        let mn = foptInt(lm, "min", 0)
        let mx = foptInt(lm, "max", mn)
        if mx <= mn { return mn }
        return mn + ((mx - mn) >> 1)
      }
      let fixedMs = foptInt(net, "latency", 0)
      return fixedMs < 0 ? 0 : fixedMs
    }

    func sleepMs(_ ctx: Context, _ fetchdef: VMap, _ ms: Int) throws {
      if fwait(net, fetchdef, ms) {
        throw ctx.makeError("request_aborted", "request aborted")
      }
    }

    return { [weak self] ctx, url, fetchdef in
      guard let self = self else { return try inner(ctx, url, fetchdef) }
      self.netcalls += 1
      let call = self.netcalls

      if foptBool(net, "offline", false) {
        try sleepMs(ctx, fetchdef, pickLatency())
        throw ctx.makeError("netsim_offline", "Simulated network offline (URL was: \"\(url)\")")
      }
      if call <= foptInt(net, "errorTimes", 0) {
        try sleepMs(ctx, fetchdef, pickLatency())
        throw ctx.makeError("netsim_conn", "Simulated connection error (call \(call))")
      }
      if call <= foptInt(net, "failTimes", 0) {
        try sleepMs(ctx, fetchdef, pickLatency())
        let status = foptInt(net, "failStatus", 503)
        let r = VMap()
        r.entries["status"] = .int(Int64(status))
        r.entries["statusText"] = .string("Simulated Failure")
        r.entries["body"] = .nat(Data("not-used".utf8))
        r.entries["json"] = .nat({ () -> Value in .noval } as NativeCall0)
        r.entries["headers"] = .map(VMap())
        return .map(r)
      }
      try sleepMs(ctx, fetchdef, pickLatency())
      return try inner(ctx, url, fetchdef)
    }
  }
}
