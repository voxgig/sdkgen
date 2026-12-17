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
  public let scheme = OptionSlot(slot: OPTION_SIZE + 2, derive: nil)
  public let allowmethod = OptionSlot(slot: OPTION_SIZE + 3, derive: { options in
    allowSet(optionWalk(options, optionPath("allow.method")))
  })
  public let allowop = OptionSlot(slot: OPTION_SIZE + 4, derive: { options in
    allowSet(optionWalk(options, optionPath("allow.op")))
  })
}

public let DERIVED = OptionDerived()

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

// A context built by hand has no table: its options map is read as
// make-options would read it, else its client's table, else its client's options.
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
    options = .map(client.optionsMap())
  }
  if let derive = derive {
    return derive(options)
  }
  guard let entry = entry else { return .noval }
  return entry.active ? optionWalk(options, entry.path) : clone(entry.dflt)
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
}

// A feature's options in the shape its own model declares, wherever a project sets them.
public func featureOptions(_ ctx: Context?, _ name: String) -> VMap {
  let out = VMap()
  if let given = option(ctx, OPTION["feature"]).asMap?.entries[name]?.asMap {
    for (key, val) in given.entries {
      out.entries[key] = val
    }
  }
  if let own = OPTION_FEATURE[name] {
    let prefix = optionPath("feature") + "." + name + "."
    // Every moved key goes before any is restored, since options may swap paths.
    for (key, entry) in own where entry.path.hasPrefix(prefix) && entry.path != prefix + key {
      let rest = entry.path.dropFirst(prefix.count)
      let first = rest.split(separator: ".", omittingEmptySubsequences: false)[0]
      out.entries.removeValue(forKey: String(first))
    }
    for (key, entry) in own {
      let val = option(ctx, entry)
      if !val.isNoval {
        out.entries[key] = val
      }
    }
  }
  return out
}

// Each option read once at its path, or its default where it is off, then the derived values.
func makeOptionTable(_ opts: VMap, _ featureorder: [Value], _ testmode: Bool, _ scheme: VMap?,
                     _ allowmethod: Value, _ allowop: Value) -> [Value] {
  var table = [Value](repeating: .noval, count: OPTION_SIZE + 5)
  for entry in OPTION_ENTRIES {
    table[entry.slot] = entry.active ? optionWalk(.map(opts), entry.path) : clone(entry.dflt)
  }
  table[DERIVED.featureorder.slot] = .list(VList(featureorder))
  table[DERIVED.testmode.slot] = .bool(testmode)
  if let scheme = scheme {
    table[DERIVED.scheme.slot] = .map(scheme)
  }
  table[DERIVED.allowmethod.slot] = allowmethod
  table[DERIVED.allowop.slot] = allowop
  return table
}

// Where a caller set a moved or retired option: the first, by id.
func refusedOption(_ opts: VMap) -> (entry: OptionEntry, at: String, moved: Bool)? {
  for entry in OPTION_ENTRIES {
    for at in entry.was where !optionWalk(.map(opts), at).isNoval {
      return (entry, at, true)
    }
    if nil != entry.retired && !optionWalk(.map(opts), entry.path).isNoval {
      return (entry, entry.path, false)
    }
  }
  return nil
}

// The names a comma-separated allow option lists, upper-cased.
public func allowSet(_ list: Value) -> Value {
  var out = Set<String>()
  for name in list.asString?.split(separator: ",", omittingEmptySubsequences: false) ?? [] {
    let upper = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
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

// A value at a dotted path through nested maps; absent where any step is not a map.
public func optionWalk(_ map: Value, _ path: String) -> Value {
  var node = map
  for key in path.split(separator: ".", omittingEmptySubsequences: false) {
    guard let m = node.asMap else { return .noval }
    node = m.entries[String(key)] ?? .noval
  }
  return node
}
