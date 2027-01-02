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

  // Options a test writes at the generator's paths, at this SDK's model paths,
  // with each one this SDK requires that the test leaves out.
  static func atPath(_ opts: VMap?) -> VMap {
    filled(cleared(asGiven(opts)))
  }

  // The same with nothing added: for a test whose subject is an option left out.
  static func asGiven(_ opts: VMap?) -> VMap {
    moved(opts, TO_PATH)
  }

  // Options this SDK hands back, where the generator sets them.
  static func atHome(_ opts: VMap?) -> VMap {
    moved(opts, TO_HOME)
  }

  private struct Endpoint {
    let entity: String
    let op: String
    let point: VMap
  }

  private static func maps(_ list: Value) -> [VMap] {
    (list.asList?.items ?? []).compactMap { $0.asMap }
  }

  // Every endpoint of these operations, entity by entity.
  private static func endpoints(_ ops: [String]) -> [Endpoint] {
    var out: [Endpoint] = []
    let entities = gp(SdkConfig.sharedConfig(), "entity").asMap ?? VMap()
    for entity in entities.entries.keys.sorted() {
      for op in ops {
        for point in maps(gpath(entities, entity, "op", op, "points")) {
          out.append(Endpoint(entity: entity, op: op, point: point))
        }
      }
    }
    return out
  }

  // What this SDK can be asked: its lists and loads, or its writes where it
  // declares neither.
  private static func askable() -> [Endpoint] {
    let reads = endpoints(["list", "load"])
    return reads.isEmpty ? endpoints(["remove", "update", "patch", "create"]) : reads
  }

  // Why a test that calls an operation skips.
  static let UNCALLED = "this SDK declares no operation to call"

  // What a call has to give an endpoint: each argument it requires, by its
  // type, any other name that chooses the endpoint but one the client sends,
  // and its action.
  static func neededArgs(_ point: VMap) -> VMap {
    var routed: [VMap] = []
    for kind in ["query", "header", "cookie"] {
      routed.append(contentsOf: maps(gpath(point, "args", kind)))
    }
    let out = VMap()
    for field in gpath(point, "select", "exist").asList?.items ?? [] {
      if let name = field.asString, !routed.contains(where: { name == gp($0, "name").asString }) {
        out.entries[name] = .string("x01")
      }
    }
    for arg in maps(gpath(point, "args", "params")) + routed where true == gp(arg, "reqd").asBool {
      if let name = gp(arg, "name").asString {
        out.entries[name] = sample(gp(arg, "type").asString ?? "")
      }
    }
    let action = gpath(point, "select", "$action")
    if !isNil(action) {
      out.entries["$action"] = action
    }
    return out
  }

  private static func sample(_ type: String) -> Value {
    switch type.filter({ "A" <= $0 && $0 <= "Z" }) {
    case "INTEGER", "NUMBER": return .int(1)
    case "BOOLEAN": return .bool(true)
    default: return .string("x01")
    }
  }

  // The calls of a client that can reach the API, each to be run with what its
  // endpoint needs. An operation the config declares and no accessor answers
  // is an error.
  static func calls(_ client: ProjectNameSDK) throws -> [() throws -> Value] {
    var out: [() throws -> Value] = []
    for one in askable() {
      guard let make = CodecEntities.entities[one.entity] else {
        throw ProjectNameError(
          "", "no accessor of this client answers " + one.entity + "." + one.op, nil)
      }
      out.append({ try run(make(client), one.op, neededArgs(one.point)) })
    }
    return out
  }

  private static func run(_ ent: ProjectNameEntityBase, _ op: String, _ args: VMap) throws -> Value {
    switch op {
    case "list": return try ent.list(args, nil)
    case "load": return try ent.load(args, nil)
    case "remove": return try ent.remove(args, nil)
    case "update": return try ent.update(args, nil)
    case "patch": return try ent.patch(args, nil)
    default: return try ent.create(args, nil)
    }
  }

  private static func schemes() -> [Value] {
    gp(SdkConfig.sharedConfig(), "schemes").asList?.items ?? []
  }

  // The sets of schemes a client chooses between.
  static func sets() -> [Value] {
    gp(SdkConfig.sharedConfig(), "sets").asList?.items ?? []
  }

  // The option ids the first set binds, a key or user slot before a secret.
  private static let SLOTS = ["key", "token", "user", "id", "pass", "secret"]
  private static let BOUND: [String] = sets().first.map { setIds($0) } ?? slotIds(schemes().first)

  // A scheme's options by slot, the credential's slot first.
  static func slotIds(_ scheme: Value?) -> [String] {
    guard let slots = scheme.flatMap({ gp($0, "slot").asMap }) else { return [] }
    var pairs: [(slot: String, id: String)] = []
    for (slot, id) in slots.entries {
      if let id = id.asString { pairs.append((slot: slot, id: id)) }
    }
    let rank = { (slot: String) -> Int in SLOTS.firstIndex(of: slot) ?? -1 }
    return pairs.enumerated().sorted {
      rank($0.element.slot) != rank($1.element.slot)
        ? rank($0.element.slot) < rank($1.element.slot) : $0.offset < $1.offset
    }.map { $0.element.id }
  }

  // A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
  static func setIds(_ set: Value?) -> [String] {
    var ids: [String] = []
    for scheme in setSchemes(set?.asMap) {
      let kind = gp(scheme, "kind").asString ?? ""
      let bound: [String] = "client" == kind || "refresh" == kind
        ? [gpath(scheme, "slot", "token").asString ?? ""]
        : slotIds(.map(scheme))
      for id in bound where "" != id && !ids.contains(id) {
        ids.append(id)
      }
    }
    return ids
  }

  // Each option by its id and by each path it was set at. An earlier path
  // several options list names the one the first scheme binds, else the first.
  private static let BYNAME: [String: OptionEntry] = {
    var out = OPTION
    let claims = { (entry: OptionEntry) -> Int in BOUND.contains(entry.id) ? 0 : 1 }
    let ordered = OPTION_ENTRIES.enumerated().sorted {
      claims($0.element) != claims($1.element)
        ? claims($0.element) < claims($1.element) : $0.offset < $1.offset
    }.map { $0.element }
    for entry in ordered {
      for was in entry.was where true != out[was]?.active {
        out[was] = entry
      }
    }
    return out
  }()

  // The earlier names a message can quote: camel-cased or dotted, never a word.
  private static let QUOTED: [String] = BYNAME.keys
    .filter { $0 != BYNAME[$0]?.id && nil != $0.range(of: "[A-Z.]", options: .regularExpression) }
    .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }

  // A feature's option by the key its source reads, where no id or earlier
  // path names it.
  private static let BYKEY: [String: String] = {
    var out: [String: String] = [:]
    for entry in OPTION_ENTRIES where entry.active {
      guard let feature = entry.feature, let key = entry.key else { continue }
      let name = "feature." + feature + "." + key
      if nil == BYNAME[name] { out[name] = entry.id }
    }
    return out
  }()

  // Where this SDK sets an option a test names by its id or by a path it was
  // set at, and back. A name no option has, beneath one that has, follows it.
  static func pathOf(_ name: String) -> String {
    var head: String? = nil
    for known in BYNAME.keys where name == known || name.hasPrefix(known + ".") {
      if let had = head, had.count >= known.count { continue }
      head = known
    }
    guard let found = head, let entry = BYNAME[found] else { return renamed(name, TO_PATH) }
    return entry.path + String(name.dropFirst(found.count))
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
  // already at its new path.
  private static func moved(_ opts: VMap?, _ moves: [(from: String, to: String)]) -> VMap {
    let given = opts ?? VMap()
    if moves.isEmpty { return clone(.map(given)).asMap ?? VMap() }
    return changed(given) { out in
      for move in moves {
        if let val = take(out, keys(move.from)) {
          put(out, keys(move.to), val)
        }
      }
    }
  }

  private static let RETIRED = OPTION_ENTRIES.filter { nil != $0.retired }.map { $0.path }

  // Options less each retired one they only clear, which this SDK refuses in any form.
  private static func cleared(_ opts: VMap) -> VMap {
    if RETIRED.isEmpty { return opts }
    return changed(opts) { out in
      for path in RETIRED {
        let val = optionWalk(.map(out), path)
        if Value.bool(false) == val || Value.string("") == val { _ = take(out, keys(path)) }
      }
    }
  }

  // The options the model requires, each with the value a test that leaves it out gives.
  private static let ASKED = OPTION_ENTRIES.filter { !$0.example.isNoval }

  // Options at their paths, with the example of each required one a live client
  // lacks: a feature's only where they, or the model, turn the feature on, and
  // for the scheme the set their own credential chooses.
  static func filled(_ opts: VMap) -> VMap {
    if ASKED.isEmpty { return opts }
    return changed(opts) { out in
      let mocked = ["test.active", "feature.test.active"].contains {
        Value.bool(true) == optionWalk(.map(out), pathOf($0))
      }
      if mocked { return }
      for asked in ASKED where vacant(out, asked.path) {
        if let feature = asked.feature, !turnedOn(out, feature) { continue }
        var name = ""
        if "auth.scheme" == asked.id, let set = setOf(out) {
          name = gp(set, "name").asString ?? ""
        }
        put(out, keys(asked.path), name.isEmpty ? clone(asked.example) : .string(name))
      }
    }
  }

  // Whether a value put at a path would replace none.
  private static func vacant(_ opts: VMap, _ path: String) -> Bool {
    var node = Value.map(opts)
    for key in keys(path) {
      guard let map = node.asMap else { return false }
      guard let next = map.entries[key] else { return true }
      node = next
    }
    return node.isNoval
  }

  // The options of a client that sets none, read once.
  private static let STARTED: VMap? = (try? ProjectNameSDK.testSDK(nil, nil))?.options()

  static func turnedOn(_ opts: VMap, _ name: String) -> Bool {
    let path = pathOf("feature." + name + ".active")
    let given = optionWalk(.map(opts), path)
    if !isNil(given) { return Value.bool(true) == given }
    guard let started = STARTED else { return false }
    return Value.bool(true) == optionWalk(.map(started), path)
  }

  // A copy of options, changed while a feature list is the map it names.
  private static func changed(_ opts: VMap, _ change: (VMap) -> Void) -> VMap {
    let out = clone(.map(opts)).asMap ?? VMap()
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
    change(out)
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

  // The options giving a scheme (the first by default) `value` and `second` by slot.
  static func credential(_ value: Value, _ second: Value = .noval, _ scheme: Value? = nil) -> VMap {
    let opts = VMap()
    let ids = nil == scheme ? BOUND : slotIds(scheme)
    for (i, id) in ids.enumerated() {
      let val: Value = 0 == i ? value : 1 == i ? second : .noval
      if !val.isNoval { place(opts, settingPath(id), val) }
    }
    return opts
  }

  static func settingPath(_ id: String) -> String {
    guard let entry = OPTION[id] else { return id }
    return entry.home ?? entry.path
  }

  // A value at a dotted path, merged with a map already there unless it
  // replaces it. A map on the way is copied, never written into.
  static func place(_ node: VMap, _ path: String, _ value: Value, _ replace: Bool = false) {
    let names = keys(path)
    var at = node
    for key in names.dropLast() {
      let next = VMap(at.entries[key]?.asMap?.entries ?? [:])
      at.entries[key] = .map(next)
      at = next
    }
    guard let last = names.last else { return }
    if !replace, let here = at.entries[last]?.asMap, let given = value.asMap {
      let merged = VMap(here.entries)
      for (key, val) in given.entries { merged.entries[key] = val }
      at.entries[last] = .map(merged)
    } else {
      at.entries[last] = value
    }
  }

  // A corpus value in an earlier form, given to `into` in today's; true where it
  // was one. A map holding keys no option has replaced a scalar: a number sets
  // each leaf; a string sets a list of its comma-separated parts, or a number;
  // null switches it off.
  private static func former(_ name: String, _ value: Value, _ into: (String, Value) -> Void) -> Bool {
    let kind = kindOf(value)
    let map = "map" != kind || (value.asMap?.entries.keys ?? []).contains { key in
      !BYNAME.keys.contains { $0 == name + "." + key || $0.hasPrefix(name + "." + key + ".") }
    }
    let at = pathOf(name)
    guard map, let entry = OPTION_ENTRIES.first(where: {
      guard let earlier = $0.earlier else { return false }
      return (name == earlier.at || at == earlier.at) && kind == earlier.from
    }), let earlier = entry.earlier else {
      return false
    }
    if "option_moved" == earlier.code {
      into(entry.id, value)
    } else if "null" == kind {
      into(name + ".active", .bool(false))
    } else if entry.id != name {
      for each in OPTION_ENTRIES where each.active && each.id.hasPrefix(name + ".") {
        into(each.id, value)
      }
    } else if nil != entry.dflt.asList {
      let parts = (value.asString ?? "").split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      into(entry.id, .list(parts.map { Value.string($0) }))
    } else {
      into(entry.id, number(value))
    }
    return true
  }

  private static func number(_ value: Value) -> Value {
    if case .int = value { return value }
    if case .double = value { return value }
    let text = (value.asString ?? "").trimmingCharacters(in: .whitespaces)
    if let n = Int64(text) { return .int(n) }
    if let d = Double(text) { return .double(d) }
    return .double(.nan)
  }

  // The options a corpus case writes, where this SDK sets them: by id or earlier
  // path, in today's form, less any it does not take, a retired one among them.
  // A feature's options in the array form of `feature` stay in its entry.
  static func translated(_ opts: VMap?) -> VMap {
    let out = VMap()
    func visit(_ node: VMap, _ prefix: String, _ into: (String, Value) -> Void) {
      for (key, value) in node.entries {
        let name = prefix.isEmpty ? key : prefix + "." + key
        if value.isNoval || former(name, value, into) { continue }
        if let sub = value.asMap, !sub.entries.isEmpty,
          BYNAME.keys.contains(where: { $0.hasPrefix(name + ".") })
        {
          visit(sub, name, into)
        } else if false != BYNAME[name]?.active {
          into(name, value)
        }
      }
    }
    let at = { (name: String) -> String in pathOf(BYKEY[name] ?? name) }
    let feature = opts?.entries["feature"]?.asList
    let top = VMap(opts?.entries ?? [:])
    if nil != feature { top.entries.removeValue(forKey: "feature") }
    visit(top, "") { name, value in place(out, at(name), value) }
    if let feature = feature {
      let block = pathOf("feature") + "."
      var items: [Value] = []
      for item in feature.items {
        guard let fields = item.asMap, let itemName = fields.entries["name"]?.asString else {
          items.append(item)
          continue
        }
        let entry = vm(("name", .string(itemName)))
        let own = block + itemName + "."
        let rest = VMap(fields.entries)
        rest.entries.removeValue(forKey: "name")
        visit(rest, "feature." + itemName) { key, value in
          let path = at(key)
          if path.hasPrefix(own) {
            place(entry, String(path.dropFirst(own.count)), value)
          } else {
            place(out, path, value)
          }
        }
        items.append(.map(entry))
      }
      place(out, pathOf("feature"), .list(items), true)
    }
    return out
  }

  // A message naming an option by an earlier name, naming it as this SDK sets it.
  static func renamedText(_ text: String) -> String {
    var out = text
    for name in QUOTED {
      guard let entry = BYNAME[name] else { continue }
      out = regexReplace(out, "(?<![\\w.$])" + NSRegularExpression.escapedPattern(for: name)
        + "(?![\\w$])", entry.path)
    }
    return out
  }

  // The set a client of these options (at their paths) uses, and the scheme of
  // a set of one. A set is chosen by the values its schemes' slots hold too.
  static func setOf(_ opts: VMap? = nil) -> Value? {
    var ids = ["auth.active", "auth.scheme", "server.name", "base"]
    for set in sets() {
      for scheme in setSchemes(set.asMap) {
        for slot in gp(scheme, "slot").asMap?.entries.values ?? [] {
          if let id = slot.asString, !ids.contains(id) { ids.append(id) }
        }
      }
    }
    let scope = VMap()
    for id in ids {
      let val = optionWalk(.map(opts ?? VMap()), pathOf(id))
      if !val.isNoval { place(scope, pathOf(id), val) }
    }
    // Options no client takes use no set; building the client says why.
    guard let probe = try? ProjectNameSDK.testSDK(VMap(), scope) else { return nil }
    let name = optionWalk(.map(probe.options()), pathOf("auth.scheme"))
    guard !name.isNoval else { return nil }
    return sets().first(where: { name == gp($0, "name") })
  }

  static func schemeOf(_ opts: VMap? = nil) -> Value? {
    let schemes = setSchemes(setOf(opts)?.asMap)
    return 1 == schemes.count ? schemeNamed(gp(schemes[0], "name")) : nil
  }

  // The scheme this SDK declares by that name.
  static func schemeNamed(_ name: Value?) -> Value? {
    guard let name = name, !name.isNoval else { return nil }
    return schemes().first(where: { name == gp($0, "name") })
  }

  // Whether a client of these options would sign.
  static func signs(_ opts: VMap?) -> Bool {
    setSchemes(setOf(opts)?.asMap).contains(where: { "hmac" == gp($0, "kind").asString })
  }

  // The kinds of scheme that place a credential, and those that send it as given.
  static let PLACING = ["apikey", "bearer", "basic"]
  static let RAW = ["apikey", "bearer"]

  // Why a test of where the credential goes skips: no scheme places one alone where
  // the client signs or sends several, or each encodes the key a raw case sends as given.
  static let UNKEYED = "a client of these options signs or sends several credentials, and this SDK declares" +
    " no scheme placing one alone where its primary does"
  static let UNRAW = "this SDK declares no scheme sending a key as given where its primary" +
    " places one"

  // A test of where the credential goes needs a scheme of one of `kinds`, sent
  // alone. Options whose client would use another set, or that hold a
  // credential only for a scheme of those kinds the client does not choose, are
  // pinned to the first such scheme placing it where the primary does, each
  // credential at the option of its slot; nil where there is none.
  static func keyed(_ opts: VMap?, _ kinds: [String] = PLACING) -> VMap? {
    let out = clone(.map(opts ?? VMap())).asMap ?? VMap()
    guard let set = setOf(out) else {
      return out
    }
    let chosen = schemeOf(out)
    let holds = { (id: String) -> Bool in !optionWalk(.map(out), optionPath(id)).isNoval }
    let own = nil == chosen ? setIds(set) : slotIds(chosen)
    let held: Value? = own.contains(where: holds) ? nil : sets()
      .flatMap { setSchemes($0.asMap) }
      .first(where: { kinds.contains(gp($0, "kind").asString ?? "") && slotIds(.map($0)).contains(where: holds) })
      .map { Value.map($0) }
    if kinds.contains(chosen.flatMap { gp($0, "kind").asString } ?? "") && nil == held {
      return out
    }
    let alone: [Value] = sets().map { setSchemes($0.asMap) }.filter { 1 == $0.count }.map { gp($0[0], "name") }
    let all = schemes()
    let placement = { (scheme: Value?) -> String in
      let at = scheme.flatMap { gp(gp($0, "auth"), "in").asString } ?? ""
      return at.isEmpty ? "header" : at
    }
    guard let scheme = all.first(where: {
      alone.contains(gp($0, "name")) && kinds.contains(gp($0, "kind").asString ?? "")
        && placement($0) == placement(all.first)
    }) else {
      return nil
    }
    let values = (held.map { slotIds($0) } ?? own).map { (id: String) -> Value? in
      take(out, keys(optionPath(id)))
    }
    place(out, pathOf("auth.scheme"), gp(scheme, "name"))
    let to = slotIds(scheme)
    for (i, value) in values.enumerated() {
      if let value = value, i < to.count {
        place(out, optionPath(to[i]), value)
      }
    }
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

  // What that file holds, for a suite of any folder, or nil where the project has none.
  static func testSpec() throws -> Value? {
    return try FileManager.default.contents(atPath: testJsonPath())
      .map { try JSON.parse(String(decoding: $0, as: UTF8.self)) }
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

  // A listener on a loopback port of its own: its descriptor and its origin.
  static func listener() -> (Int32, String) {
    // A peer that closes first fails a write, not the process.
    _ = signal(SIGPIPE, SIG_IGN)
    #if os(Linux)
    let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
        return bind(fd, sa, len)
      }
    }
    listen(fd, 8)
    _ = withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    return (fd, "http://127.0.0.1:\(UInt16(bigEndian: addr.sin_port))")
  }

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
      ctx.options = client.options()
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
      ctx.options = ctx.client!.options()
    }
  }

  static func errFromMap(_ m: VMap?) -> Error? {
    guard let m = m, let msg = m.entries["message"]?.asString, msg != "" else { return nil }
    let code = m.entries["code"]?.asString ?? ""
    return ProjectNameError(code, msg, nil)
  }
}
