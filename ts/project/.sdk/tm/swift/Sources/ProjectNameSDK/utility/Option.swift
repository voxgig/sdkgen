// ProjectName SDK utility: option - a client's options, read through the
// table make-options builds.

import Foundation

public let OPTION: [String: OptionEntry] = SdkSchema.option

// Each option in slot order, then what make-options derives, in the slots after.
let OPTION_ENTRIES: [OptionEntry] = OPTION.values.sorted { $0.slot < $1.slot }
let OPTION_SIZE = OPTION_ENTRIES.count

// A value make-options derives, in a slot after the options.
public struct OptionSlot {
  public let slot: Int
  let derive: ((Value) -> Value)?
}

// What make-options derives, each in its own slot.
public struct OptionDerived {
  public let featureorder = OptionSlot(slot: OPTION_SIZE, derive: nil)
  public let testmode = OptionSlot(slot: OPTION_SIZE + 1, derive: nil)
  public let set = OptionSlot(slot: OPTION_SIZE + 2, derive: nil)
  public let allowmethod = OptionSlot(slot: OPTION_SIZE + 3, derive: { options in
    allowSet(optionGiven(options, OPTION["allow.method"]))
  })
  public let allowop = OptionSlot(slot: OPTION_SIZE + 4, derive: { options in
    allowSet(optionGiven(options, OPTION["allow.op"]))
  })
  // A base the caller gave wins over a point's servers; its variables fill theirs.
  public let server = OptionSlot(slot: OPTION_SIZE + 5, derive: { options in
    .map(vm(("base", .bool(true)), ("variable", optionGiven(options, OPTION["server.variable"]))))
  })
}

public let DERIVED = OptionDerived()

// The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
private let CREDENTIAL_SLOT: [String: String] = [
  "apikey": "key", "bearer": "token", "basic": "user", "hmac": "id",
  "client": "token", "refresh": "token",
]

// Each feature's options by the key its source reads.
private let OPTION_FEATURE: [String: [String: OptionEntry]] = {
  var out: [String: [String: OptionEntry]] = [:]
  for entry in OPTION_ENTRIES {
    if let feature = entry.feature, let key = entry.key {
      out[feature, default: [:]][key] = entry
    }
  }
  return out
}()

// The active options by the path a caller sets them at.
private let OPTION_AT: [String: OptionEntry] = {
  var out: [String: OptionEntry] = [:]
  for entry in OPTION_ENTRIES where entry.active {
    out[entry.path] = entry
  }
  return out
}()

// The path a caller sets an option at, by its id.
public func optionPath(_ id: String) -> String {
  OPTION[id]?.path ?? id
}

// An option's value, from the table the client's context carries.
public func option(_ ctx: Context?, _ entry: OptionEntry?) -> Value {
  guard let entry = entry else { return .noval }
  if let table = ctx?.optable { return table[entry.slot] }
  return untabled(ctx, entry.slot, entry, nil)
}

// A value make-options derives, from the same table.
public func option(_ ctx: Context?, _ slot: OptionSlot) -> Value {
  if let table = ctx?.optable { return table[slot.slot] }
  return untabled(ctx, slot.slot, nil, slot.derive)
}

// A hand-built context has no table: read as make-options would, else from its client.
private func untabled(_ ctx: Context?, _ slot: Int, _ entry: OptionEntry?,
                      _ derive: ((Value) -> Value)?) -> Value {
  let client = ctx?.client
  if nil == ctx?.options, let table = client?.getRootCtx().optable {
    return table[slot]
  }
  var options: Value = .noval
  if let given = ctx?.options {
    options = .map(given)
  } else if let client = client {
    options = .map(client.options())
  }
  if let derive = derive {
    return derive(options)
  }
  guard let entry = entry else { return .noval }
  return entry.active ? optionGiven(options, entry) : clone(entry.dflt)
}

// The value at an option's path, else the default make-options fills there.
func optionGiven(_ options: Value, _ entry: OptionEntry?) -> Value {
  guard let entry = entry else { return .noval }
  let val = optionWalk(options, entry.path)
  return val.isNoval && entry.active ? clone(entry.dflt) : val
}

public func configOption(_ ctx: Context?, _ entry: OptionEntry?) -> Value {
  guard let entry = entry, let config = ctx?.config else { return .noval }
  return optionWalk(config.entries["options"] ?? .noval, entry.path)
}

// The option a caller sets at a path, as the config's `needs` names it.
public func optionAt(_ ctx: Context?, _ path: String) -> Value {
  option(ctx, OPTION_AT[path])
}

// A feature's option by the key its source reads. The feature need not be in
// this SDK: one supplied by `extend` has only its place in the feature map.
public func featureOption(_ ctx: Context?, _ name: String, _ key: String) -> Value {
  if let entry = OPTION_FEATURE[name]?[key] {
    return option(ctx, entry)
  }
  let fopts = option(ctx, OPTION["feature"]).asMap?.entries[name] ?? .noval
  return fopts.asMap?.entries[key] ?? .noval
}

public func featurePath(_ name: String, _ key: String) -> String {
  OPTION_FEATURE[name]?[key]?.path ?? optionPath("feature") + "." + name + "." + key
}

// One predicate for the constructor's credential check and the mark a call carries.
public func secretsActive(_ ctx: Context?) -> Bool {
  featureOption(ctx, "secrets", "active") == .bool(true)
    || featureOption(ctx, "station", "active") == .bool(true)
}

// A feature's options by the keys its source reads, a dotted key as a member.
public func featureOptions(_ ctx: Context?, _ name: String) -> VMap {
  var out = option(ctx, OPTION["feature"]).asMap?.entries[name]?.asMap ?? VMap()
  if let own = OPTION_FEATURE[name]?.sorted(by: { $0.value.slot < $1.value.slot }) {
    let prefix = optionPath("feature") + "." + name + "."
    // Every path a key replaces goes before any key is placed: a key may be another's path.
    for (key, entry) in own where entry.path.hasPrefix(prefix) && entry.path != prefix + key {
      out = optionWithout(out, optionKeys(String(entry.path.dropFirst(prefix.count))))
    }
    for (key, entry) in own {
      let val = option(ctx, entry)
      if !val.isNoval {
        out = optionWithin(.map(out), optionKeys(key), val)
      }
    }
  }
  return VMap(out.entries)
}

private func optionKeys(_ path: String) -> [String] {
  path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
}

// A copy of a map without the value at a path, and without a map that held only it.
private func optionWithout(_ map: VMap, _ keys: [String]) -> VMap {
  let key = keys[0]
  guard let inner = map.entries[key] else { return map }
  let out = VMap(map.entries)
  if 1 == keys.count {
    out.entries.removeValue(forKey: key)
  } else if let innerMap = inner.asMap {
    let rest = optionWithout(innerMap, Array(keys.dropFirst()))
    if rest.entries.isEmpty {
      out.entries.removeValue(forKey: key)
    } else {
      out.entries[key] = .map(rest)
    }
  } else {
    return map
  }
  return out
}

// A copy of a map with a value at a path, making the maps on the way.
private func optionWithin(_ map: Value, _ keys: [String], _ val: Value) -> VMap {
  let out = map.asMap.map { VMap($0.entries) } ?? VMap()
  let key = keys[0]
  out.entries[key] = 1 == keys.count ? val
    : .map(optionWithin(out.entries[key] ?? .noval, Array(keys.dropFirst()), val))
  return out
}

// Each option read once at its path, or its default where it is off, then the derived values.
func makeOptionTable(_ opts: VMap, _ featureorder: [Value], _ testmode: Bool, _ set: VMap?,
                     _ allowmethod: Value, _ allowop: Value, _ server: VMap) -> [Value] {
  var table = [Value](repeating: .noval, count: OPTION_SIZE + 6)
  for entry in OPTION_ENTRIES {
    table[entry.slot] = entry.active ? optionWalk(.map(opts), entry.path) : clone(entry.dflt)
  }
  table[DERIVED.featureorder.slot] = .list(VList(featureorder))
  table[DERIVED.testmode.slot] = .bool(testmode)
  if let set = set {
    table[DERIVED.set.slot] = .map(set)
  }
  table[DERIVED.allowmethod.slot] = allowmethod
  table[DERIVED.allowop.slot] = allowop
  table[DERIVED.server.slot] = .map(server)
  return table
}

// The refusal for the deepest path a caller set in a former form or path, or at
// all where retired or unused, the first by id of paths as deep: its code, the
// path, and the words that follow it. A path an active option lists as its
// former one stays moved.
func refusedOption(_ opts: VMap) -> (code: String, at: String, text: String)? {
  let given = Value.map(opts)
  var refused: (code: String, at: String, text: String)? = nil
  func deeper(_ at: String) -> Bool {
    guard let refused = refused else { return true }
    return optionDepth(refused.at) < optionDepth(at)
  }
  for entry in OPTION_ENTRIES {
    if let earlier = entry.earlier, deeper(earlier.at),
       optionFormer(optionWalk(given, earlier.at), earlier.at, earlier.from) {
      refused = (earlier.code, earlier.at, earlier.text)
    }
    for at in entry.was where entry.active && deeper(at) && !optionWalk(given, at).isNoval {
      refused = ("option_moved", at, "has moved: set " + optionMovedTo(at) + " instead")
    }
    if let retired = entry.retired, deeper(entry.path), !optionWalk(given, entry.path).isNoval {
      refused = ("option_retired", entry.path, "is retired: " + retired)
    }
    guard let unused = entry.unused else { continue }
    for at in [entry.path] + entry.was where deeper(at) && !optionWalk(given, at).isNoval &&
      !OPTION_ENTRIES.contains(where: { $0.active && $0.was.contains(at) }) {
      refused = ("option_unused", at, "is not used: " + unused)
    }
  }
  return refused
}

private func optionDepth(_ path: String) -> Int {
  optionKeys(path).count
}

// A value of the kind an option's former form took. A map where the options
// now sit beneath the same path is the former form only with a key of its own.
private func optionFormer(_ val: Value, _ at: String, _ from: String) -> Bool {
  if kindOf(val) != from {
    return false
  }
  if "map" != from {
    return true
  }
  let keys = OPTION_ENTRIES.filter { $0.active && $0.path.hasPrefix(at + ".") }
    .map { optionKeys(String($0.path.dropFirst(at.count + 1)))[0] }
  return keys.isEmpty || (val.asMap?.entries.keys ?? []).contains { !keys.contains($0) }
}

// Where an option set at a former path is set now: each option that names it.
private func optionMovedTo(_ at: String) -> String {
  OPTION_ENTRIES.filter { $0.active && $0.was.contains(at) }.map { $0.path }.sorted()
    .joined(separator: " or ")
}

// A value's kind as the table's former forms name it.
public func kindOf(_ val: Value) -> String {
  switch val {
  case .null: return "null"
  case .list: return "list"
  case .map: return "map"
  case .string: return "string"
  case .int, .double: return "number"
  case .bool: return "boolean"
  default: return "other"
  }
}

// The client's set of schemes, none where auth is off; declaredSet either way.
public func authSet(_ ctx: Context?) -> VMap? {
  option(ctx, OPTION["auth.active"]) == .bool(false) ? nil : declaredSet(ctx)
}

public func declaredSet(_ ctx: Context?) -> VMap? {
  option(ctx, DERIVED.set).asMap ?? ctx?.config?.entries["sets"]?.asList?.items.first?.asMap
}

// A set's schemes.
public func setSchemes(_ set: VMap?) -> [VMap] {
  (gp(set, "scheme").asList?.items ?? []).compactMap { $0.asMap }
}

// A credential's value: what the secrets feature resolved, else the option's.
public func heldOption(_ ctx: Context?, _ id: String?) -> Value {
  guard let id = id else { return .noval }
  if let held = ctx?.client?.secrets?(id), !held.isEmpty {
    return .string(held)
  }
  return option(ctx, OPTION[id])
}

// The id of the option a slot of a scheme reads; the credential's slot by default.
public func slotId(_ scheme: VMap?, _ slot: String? = nil) -> String? {
  guard let scheme = scheme,
        let name = slot ?? CREDENTIAL_SLOT[gp(scheme, "kind").asString ?? ""] else {
    return nil
  }
  return gp(gp(scheme, "slot"), name).asString
}

// Unused here, kept for a project's own code: the set's first scheme, a slot's option.
public func authScheme(_ ctx: Context?) -> VMap? {
  option(ctx, OPTION["auth.active"]) == .bool(false) ? nil : declaredScheme(ctx)
}

public func declaredScheme(_ ctx: Context?) -> VMap? {
  let first = setSchemes(declaredSet(ctx)).first
  let name = gp(first, "name")
  return (ctx?.config?.entries["schemes"]?.asList?.items ?? []).compactMap { $0.asMap }
    .first(where: { !name.isNoval && name == gp($0, "name") }) ?? first
}

public func slotOption(_ ctx: Context?, _ scheme: VMap?, _ slot: String? = nil) -> Value {
  guard let id = slotId(scheme, slot) else { return .noval }
  return option(ctx, OPTION[id])
}

// The names an allow option lists, upper-cased.
public func allowSet(_ list: Value) -> Value {
  var out = Set<String>()
  for name in list.asList?.items ?? [] {
    guard let text = name.asString else { continue }
    let upper = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if !upper.isEmpty {
      out.insert(upper)
    }
  }
  return .nat(out)
}

public func allows(_ set: Value, _ item: String?) -> Bool {
  guard let item = item, let names = set.asNative as? Set<String> else { return false }
  return names.contains(item.uppercased())
}

// An allow list as a refusal names it: its entries joined by commas.
public func listText(_ val: Value) -> String {
  if let items = val.asList?.items {
    return items.map { $0.asString ?? stringify($0) }.joined(separator: ",")
  }
  return val.asString ?? (isNil(val) ? "" : stringify(val))
}

// A value at a dotted path through nested maps; absent where any step is not a map.
public func optionWalk(_ map: Value, _ path: String) -> Value {
  var node = map
  for key in path.split(separator: ".", omittingEmptySubsequences: false) {
    guard let m = node.asMap else { return .noval }
    node = m.entries[String(key)] ?? .noval
  }
  return node
}
