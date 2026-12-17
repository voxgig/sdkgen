// ProjectName SDK utility: makeOptions - merge, validate and derive the
// client options.

import Foundation


private let CLEAN = ["active", "keys", "values", "mask", "hint", "min"]

// The auth options a scheme sets, by the key after `auth.` in each option's id.
private let SCHEME_AUTH = ["prefix", "basic", "in", "name"]

// A credential is one by its record, wherever the model moves it.
private let SECRETS = OPTION_ENTRIES.filter { $0.active && $0.secret }


// The secrets feature supplies the credential at the transport, after the
// construction check and the auth step.
func secretsActive(_ options: VMap) -> Bool {
  secretsActive(Context(["options": options], nil))
}


// The initializer cannot throw, so a refusal traps, with the error's message.
func makeOptionsUtil(_ ctx: Context) -> VMap {
  do {
    return try makeOptionsThrowing(ctx)
  } catch {
    fatalError(errMessage(error))
  }
}


func makeOptionsThrowing(_ ctx: Context) throws -> VMap {
  let options = ctx.options ?? VMap()

  // `auth: .null` disables auth outright, and it cannot survive validate:
  // depending on the struct port a stored null is either REPLACED by the
  // optspec default - transmitting the credential the caller withheld - or
  // REJECTED outright. Withhold it for validate, then put the null back.
  let authSuppressed = optionRead(options, "auth").isNull

  let opts = clone(.map(options)).asMap ?? VMap()

  if authSuppressed {
    place(opts, optionPath("auth"), .noval)
  }

  let config = ctx.config ?? VMap()
  var cfgopts = gp(config, "options").asMap ?? VMap()
  var sdkname = gpath(config, "main", "name").asString ?? ""
  if sdkname.isEmpty { sdkname = "SDK" }

  // The registry exists BEFORE validation, so rejecting a mistyped credential
  // is clean too. An absent setting is left out, or merge would erase the defaults.
  let cleancfg = makeCleanConfig(merge(.list([.map(VMap()), cleanLayer(SdkSchema.optspec),
    clone(cleanLayer(.map(cfgopts))), cleanLayer(.map(opts))])))
  let cleanctx = Context(["cleancfg": cleancfg], nil)
  cleanAddOptions(cleanctx, opts)
  for raw in cleanSplitValues(optionRead(cfgopts, "clean.values"))
    + cleanSplitValues(optionRead(opts, "clean.values")) {
    cleanAddUtil(cleanctx, .string(raw))
  }

  // Feature add-order. options.feature may be given as an ordered LIST of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or as a { name: {opts} } map. A list is normalised
  // to a map, and its order remembered.
  var featureorder: [Value] = []
  if let flist = opts.entries["feature"]?.asList {
    let fmap = VMap()
    for entry in flist.items {
      if let em = entry.asMap, let fname = em.entries["name"]?.asString, fname != "" {
        let fopts = VMap()
        for (k, v) in em.entries where k != "name" { fopts.entries[k] = v }
        fmap.entries[fname] = .map(fopts)
        featureorder.append(.string(fname))
      }
    }
    opts.entries["feature"] = .map(fmap)
  }
  addSecrets(cleanctx, opts)

  // Refused before validation: a moved or retired option, naming where it is set now.
  try masked(cleanctx) { try refuseOption(opts, sdkname, ctx) }

  if let fdefaults = featureDefaults(gp(config, "feature"), opts.entries["feature"] ?? .noval) {
    opts.entries["feature"] = .map(fdefaults)
  }

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  let scheme = try masked(cleanctx) {
    try authScheme(config, options, authSuppressed, sdkname, ctx)
  }
  if let auth = scheme.flatMap({ gp($0, "auth").asMap }) {
    cfgopts = schemeAuth(cfgopts, auth)
  }

  // `fetcher` REPLACES the member; every other key is attached as a custom
  // extra. Shelving the fetcher too made `utility: ["fetcher": ...]`, the
  // documented transport seam, a silent no-op here while ts honoured it - and
  // it is the seam the shared feature corpus scripts.
  //
  // PARTIAL, DELIBERATELY. The other members are replaceable in principle -
  // Value.native carries any Swift value - but each has a distinct closure
  // type, so honouring them means one `as?` arm per member with the signature
  // written exactly. `fetcher` is the documented seam and the one the corpus
  // needs; the rest stay in `custom` until a swift toolchain can compile the
  // arms rather than have them written blind.
  if let customUtils = optionRead(opts, "utility").asMap, let utility = ctx.utility {
    for (k, v) in customUtils.entries {
      let native = v.asNative ?? v
      if "fetcher" == k, let fn = native as? FetcherFunc {
        utility.fetcher = fn
      }
      else if "multipartBoundary" == k, let fn = native as? ((Context) -> String) {
        utility.multipartBoundary = fn
      }
      else {
        utility.custom[k] = native
      }
    }
  }

  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: from the option records,
  // plus one entry per feature this target carries. An option added to the
  // model is validated by every ported target.
  let optspec = SdkSchema.optspec

  // Validation reshapes the system block, so the caller's transport is kept
  // aside and put back.
  let sysFetch = optionRead(opts, "system.fetch")

  // CLONE the config side: `config` is a process-wide singleton
  // (SdkConfig.sharedConfig) and merge uses its nested maps as merge TARGETS,
  // so without this one client's options (headers, server, ...) are written
  // into the shared config and inherited by every client built afterwards.
  let merged = merge(.list([.map(VMap()), clone(.map(cfgopts)), .map(opts)]))
  addSecrets(cleanctx, merged.asMap ?? VMap())
  let vinj = Injection(val: .noval, parent: .noval)
  vinj.errs = VList()
  let validated = (try? validate(merged, givenOptspec(optspec, merged), vinj)) ?? .noval
  if !vinj.errs.items.isEmpty {
    let text = vinj.errs.items.map { $0.asString ?? stringify($0) }.joined(separator: " | ")
    let err = ProjectNameError("options_invalid", "invalid options: " + text, nil)
    _ = cleanUtil(cleanctx, .nat(err))
    throw err
  }
  let result = validated.asMap ?? VMap()

  if !isNil(sysFetch) {
    place(result, optionPath("system.fetch"), sysFetch)
  }

  // Restore the suppression the optspec default would otherwise erase.
  if authSuppressed {
    place(result, optionPath("auth"), .null)
  }

  let testmode = optionRead(result, "test.active") == .bool(true)
    || optionWalk(.map(result), featurePath("test", "active")) == .bool(true)

  try masked(cleanctx) { try requireOptions(result, sdkname, testmode, ctx) }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its own variables' defaults.
  var variables: VMap? = nil
  if let named = try masked(cleanctx, { try namedServer(options, config, sdkname, ctx) }) {
    if (optionRead(options, "base").asString ?? "").isEmpty {
      place(result, optionPath("base"), gp(named, "url"))
    }
    variables = gp(named, "variables").asMap ?? VMap()
  }

  if let base = optionRead(result, "base").asString, base.contains("{") {
    let resolved = try resolveServerBase(base, result, config, ctx, variables)
    place(result, optionPath("base"), .string(resolved))
  }

  try masked(cleanctx) {
    try requireKnownFeatures(result, config, sdkname, ctx)

    let exempt = authSuppressed || testmode || secretsActive(result)
    try requireCredential(result, config, sdkname, exempt, ctx,
                          scheme.flatMap { gp($0, "credential").asList })
    if let chosen = scheme {
      try requireSigner(result, config, chosen, sdkname, testmode, ctx)
    }
  }

  featureorder.append(contentsOf: restOrder(result, config, featureorder))

  // Beside the options, not in them: optionsMap hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddOptions(cleanctx, result)

  // Last, once the options are final: each is read here, once, by its path.
  ctx.optable = makeOptionTable(result, featureorder, testmode,
    authSuppressed ? nil : scheme.flatMap { clone(.map($0)).asMap },
    allowSet(optionRead(result, "allow.method")), allowSet(optionRead(result, "allow.op")))

  return result
}


// A refusal carries no secret the options registered.
private func masked<T>(_ cleanctx: Context, _ body: () throws -> T) throws -> T {
  do {
    return try body()
  } catch {
    _ = cleanUtil(cleanctx, .nat(error))
    throw error
  }
}


// An option's value at its path in a map, by its id.
private func optionRead(_ map: VMap, _ id: String) -> Value {
  optionWalk(.map(map), optionPath(id))
}


// The clean settings of one layer, each read where its record puts it.
private func cleanLayer(_ block: Value) -> Value {
  let out = VMap()
  for key in CLEAN {
    let val = optionWalk(block, optionPath("clean." + key))
    if !val.isNoval {
      out.entries[key] = val
    }
  }
  return .map(out)
}


private func addSecrets(_ cleanctx: Context, _ opts: VMap) {
  for entry in SECRETS {
    cleanAddSecretUtil(cleanctx, optionWalk(.map(opts), entry.path))
  }
}


// A value as a caller passes it at a path.
private func passed(_ path: String, _ value: String) -> String {
  let keys = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
  let inner = keys.dropFirst().reversed().reduce(value) { inner, key in
    ".map([(\"" + key + "\", " + inner + ")])"
  }
  return "options.entries[\"" + keys[0] + "\"] = " + inner
}


// Sets a value at a path, making the maps on the way; .noval removes it.
private func place(_ map: VMap, _ path: String, _ value: Value) {
  let keys = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
  var node = map
  for key in keys.dropLast() {
    if let next = node.entries[key]?.asMap {
      node = next
      continue
    }
    if value.isNoval {
      return
    }
    let next = VMap()
    node.entries[key] = .map(next)
    node = next
  }
  if value.isNoval {
    node.entries.removeValue(forKey: keys[keys.count - 1])
  } else {
    node.entries[keys[keys.count - 1]] = value
  }
}


// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
private func schemeAuth(_ cfgopts: VMap, _ auth: VMap) -> VMap {
  let out = clone(.map(cfgopts)).asMap ?? VMap()
  place(out, optionPath("auth"), .map(VMap()))
  for key in SCHEME_AUTH {
    place(out, optionPath("auth." + key), clone(auth.entries[key] ?? .noval))
  }
  return out
}


// A moved or retired option is refused where the caller set it.
func refuseOption(_ opts: VMap, _ sdkname: String, _ ctx: Context?) throws {
  guard let refused = refusedOption(opts) else { return }
  let entry = refused.entry
  if refused.moved {
    throw ProjectNameError("option_moved", sdkname + ": the " + refused.at
      + " option has moved: set " + entry.path + " instead", ctx)
  }
  let reason = entry.retired ?? ""
  throw ProjectNameError("option_retired", sdkname + ": the " + refused.at
    + " option is retired" + ("" == reason ? "" : ": " + reason), ctx)
}


// An option the model requires is refused unset, outside test mode.
func requireOptions(_ opts: VMap, _ sdkname: String, _ testmode: Bool, _ ctx: Context?) throws {
  if testmode { return }
  let unset = OPTION_ENTRIES.first { entry in
    let val = optionWalk(.map(opts), entry.path)
    return entry.required && (isNil(val) || val == .string(""))
  }
  if let entry = unset {
    throw ProjectNameError("option_required", sdkname + ": the " + entry.path
      + " option is required", ctx)
  }
}


// Names an explicit list order leaves out follow it test-first, then sorted,
// so the outcome is deterministic and `test` is the base transport of a map.
// A feature this SDK generates is placed too where its switch sits outside the map.
private func restOrder(_ opts: VMap, _ config: VMap, _ featureorder: [Value]) -> [Value] {
  let given = Set(featureorder.compactMap { $0.asString })
  let generated = gp(config, "feature").asMap?.entries.keys.map { $0 } ?? []
  let listed = gp(opts, "feature").asMap?.entries.keys.map { $0 } ?? []
  var names = (listed + generated.filter { name in
    !listed.contains(name) && optionWalk(.map(opts), featurePath(name, "active")) == .bool(true)
  }).filter { !given.contains($0) }.sorted()
  if let ti = names.firstIndex(of: "test") {
    names.remove(at: ti)
    names.insert("test", at: 0)
  }

  // Station's transport wrap must sit immediately outside the base transport,
  // inside every other wrap, so it follows test, or leads where there is none.
  if let si = names.firstIndex(of: "station") {
    names.remove(at: si)
    names.insert("station", at: (names.firstIndex(of: "test") ?? -1) + 1)
  }
  return names.map { .string($0) }
}


// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
private let givenOptspecLock = NSLock()
private var givenOptspecs: [String: Value] = [:]

private func givenOptspec(_ optspec: Value, _ opts: Value) -> Value {
  let top = unusedOptional(optspec, opts)
  let named = unusedOptional(gp(optspec, "feature"), gp(opts, "feature"))
  if top.isEmpty && named.isEmpty {
    return optspec
  }
  let key = top.joined(separator: "\u{0}") + "\u{1}" + named.joined(separator: "\u{0}")
  givenOptspecLock.lock()
  defer { givenOptspecLock.unlock() }
  if let spec = givenOptspecs[key] {
    return spec
  }
  let spec = clone(optspec)
  top.forEach { _ = try? delprop(spec, .string($0)) }
  named.forEach { _ = try? delprop(gp(spec, "feature"), .string($0)) }
  givenOptspecs[key] = spec
  return spec
}

// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
private func unusedOptional(_ spec: Value, _ given: Value) -> [String] {
  let given = given.isNoval || given.isNull ? Value.map(VMap()) : given
  if !ismap(spec) || !ismap(given) {
    return []
  }
  let names = keysof(given)
  let keys = keysof(spec)
  let drop = keys.filter { !$0.contains("$") && !names.contains($0) && optionalEntry(gp(spec, $0)) }
  let named = keys.contains { !$0.contains("$") && !drop.contains($0) }
  return named || haskey(spec, .string("`$CHILD`")) ? drop : []
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
private func optionalEntry(_ spec: Value) -> Bool {
  let count = getelem(spec, .int(1))
  guard islist(spec), case .string("`$NOF`") = getelem(spec, .int(0)),
    case .string("`$NIL`") = getelem(spec, .int(-1)), ismap(count), 1 == keysof(count).count
  else {
    return false
  }
  switch gp(count, "min") {
  case .int(let least): return 1 == least
  case .double(let least): return 1 == least
  default: return false
  }
}

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
private func featureDefaults(_ cfgfeature: Value, _ feature: Value) -> VMap? {
  if !isNil(feature) && feature.asMap == nil {
    return nil
  }
  let out = VMap()
  for (k, v) in feature.asMap?.entries ?? [:] { out.entries[k] = v }
  for (name, fdef) in cfgfeature.asMap?.entries ?? [:] {
    guard let dflt = gp(fdef, "options").asMap else { continue }
    let given = out.entries[name] ?? .noval
    if (isNil(given) && gp(.map(dflt), "active") != .bool(true)) ||
      (!isNil(given) && given.asMap == nil) {
      continue
    }
    let merged = clone(.map(dflt)).asMap ?? VMap()
    for (k, v) in given.asMap?.entries ?? [:] { merged.entries[k] = v }
    out.entries[name] = .map(merged)
  }
  return out
}

// A server named by the caller, or nil where the option is not a name.
func namedServer(_ options: VMap, _ config: VMap, _ sdkname: String, _ ctx: Context?) throws -> VMap? {
  guard let wanted = optionRead(options, "server.name").asString else { return nil }
  var names: [String] = []
  var named: VMap? = nil
  for entry in gp(config, "servers").asList?.items ?? [] {
    guard let em = entry.asMap, let en = gp(em, "name").asString else { continue }
    names.append(en)
    if named == nil && en == wanted { named = em }
  }
  guard let found = named else {
    throw ProjectNameError("server_unknown", "\(sdkname): no server is named '\(wanted)': the API"
      + " declares " + (names.isEmpty ? "none" : names.joined(separator: ", ")), ctx)
  }
  return found
}

// An active feature is one this SDK generates, or one an extend instance
// carries (station's adopt path): the constructor can add no other.
func requireKnownFeatures(_ opts: VMap, _ config: VMap, _ sdkname: String,
                          _ ctx: Context?) throws {
  let generated = (gp(config, "feature").asMap?.entries.keys.map { $0 } ?? []).sorted()
  var known = Set(generated)
  for item in optionRead(opts, "extend").asList?.items ?? [] {
    if let feat = item.asNative as? BaseFeature { known.insert(feat.getName()) }
  }
  let fmap = gp(opts, "feature").asMap?.entries ?? [:]
  for fname in fmap.keys.sorted() where !known.contains(fname) {
    if gp(fmap[fname] ?? .noval, "active") == .bool(true) {
      throw ProjectNameError("feature_unknown", "\(sdkname): no feature is named '\(fname)': the"
        + " SDK generates " + (generated.isEmpty ? "none" : generated.joined(separator: ", ")), ctx)
    }
  }
}

// Refused without the credential the API's scheme needs, unless exempt: auth
// is off, the client is in test mode, or the secrets feature supplies it later.
func requireCredential(_ opts: VMap, _ config: VMap, _ sdkname: String, _ exempt: Bool,
                       _ ctx: Context?, _ credential: VList? = nil) throws {
  if exempt { return }
  var missing: [String] = []
  for item in (credential ?? gp(config, "credential").asList)?.items ?? [] {
    guard let path = item.asString else { continue }
    if (optionWalk(.map(opts), path).asString ?? "").isEmpty { missing.append(path) }
  }
  if missing.isEmpty { return }
  throw ProjectNameError("auth_required", "\(sdkname): the API requires a credential: set the "
    + missing.joined(separator: " and ") + " option" + (missing.count > 1 ? "s" : "")
    + ", or, for a client that calls only endpoints needing no credential, pass "
    + passed(optionPath("auth"), ".null"), ctx)
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
func authScheme(_ config: VMap, _ given: VMap, _ suppressed: Bool, _ sdkname: String,
                _ ctx: Context?) throws -> VMap? {
  let schemes = (gp(config, "schemes").asList?.items ?? []).compactMap { $0.asMap }
  if suppressed || schemes.isEmpty { return nil }

  let servers = (gp(config, "servers").asList?.items ?? []).compactMap { $0.asMap }
  var server: VMap? = nil
  if let named = optionRead(given, "server.name").asString {
    server = servers.first { gp($0, "name").asString == named }
  } else if (optionRead(given, "base").asString ?? "").isEmpty {
    server = servers.first
  }
  var name = optionRead(given, "auth.scheme").asString ?? ""
  if name.isEmpty, let s = server { name = gp(s, "scheme").asString ?? "" }
  if name.isEmpty { return schemes[0] }

  // A declared name, else a kind exactly one scheme has.
  let kinded = schemes.filter { gp($0, "kind").asString == name }
  guard let found = schemes.first(where: { gp($0, "name").asString == name })
    ?? (1 == kinded.count ? kinded[0] : nil) else {
    let names = (1 < kinded.count ? kinded : schemes).compactMap { gp($0, "name").asString }
      .filter { !$0.isEmpty }.joined(separator: ", ")
    if 1 < kinded.count {
      throw ProjectNameError("scheme_ambiguous", "\(sdkname): the API declares \(kinded.count)"
        + " '\(name)' schemes: name one of \(names)", ctx)
    }
    throw ProjectNameError("scheme_unknown", "\(sdkname): no auth scheme is named '\(name)':"
      + " the API declares " + (names.isEmpty ? "none" : names), ctx)
  }

  // prepareAuth places a credential where the primary scheme does, and nowhere else.
  let own = gpath(found, "auth", "in").asString ?? "header"
  let primary = optionWalk(gp(config, "options"), optionPath("auth.in")).asString ?? "header"
  if "hmac" != gp(found, "kind").asString && own != primary {
    throw ProjectNameError("scheme_placement", "\(sdkname): the auth scheme '\(name)' sends its"
      + " credential in the \(own), and this client places one in the \(primary)", ctx)
  }
  return found
}

// A signing scheme is refused outside test mode without the feature that signs,
// and where it needs a digest the signer does not carry.
func requireSigner(_ opts: VMap, _ config: VMap, _ scheme: VMap, _ sdkname: String,
                   _ testmode: Bool, _ ctx: Context?) throws {
  let name = gp(scheme, "name").asString ?? ""
  place(opts, optionPath("auth.scheme"), .string(name))
  if "hmac" != gp(scheme, "kind").asString || testmode { return }
  if optionWalk(.map(opts), featurePath("hmac", "active")) != .bool(true) {
    let inside = gpath(config, "feature", "hmac").asMap != nil
    throw ProjectNameError("hmac_inactive", "\(sdkname): the auth scheme '\(name)' signs every"
      + " request, and the hmac feature that signs " + (inside
        ? "is not active: set " + featurePath("hmac", "active") + ", or" : "is not in this SDK:")
      + " choose another scheme with " + optionPath("auth.scheme"), ctx)
  }
  if let digest = uncarriedDigest(scheme) {
    throw ProjectNameError("hmac_digest", digestRefusal(sdkname, name, digest), ctx)
  }
}

// The digests the signer carries: the vendored crypto has SHA-256 alone.
let SIGN_DIGESTS: Set<String> = ["sha256"]

// The first digest a signing scheme needs that this SDK cannot compute.
func uncarriedDigest(_ scheme: VMap) -> String? {
  for d in [gpath(scheme, "hmac", "digest"), gpath(scheme, "hmac", "body", "digest")] {
    if let name = d.asString, !SIGN_DIGESTS.contains(name) { return name }
  }
  return nil
}

func digestRefusal(_ sdkname: String, _ scheme: String, _ digest: String) -> String {
  "\(sdkname): the auth scheme '\(scheme)' signs with \(digest), which this SDK's language"
    + " does not carry yet: choose another scheme with " + optionPath("auth.scheme")
}

// A templated base URL takes each {name} from the server variables: the named
// server's, else options.server. An empty value cannot make a working URL, so
// it is an error, except in test mode, where it becomes test-<name>.
func resolveServerBase(_ base: String, _ opts: VMap, _ config: VMap, _ ctx: Context?,
                       _ variables: VMap? = nil) throws -> String {
  let testmode = optionRead(opts, "test.active") == .bool(true)
    || optionWalk(.map(opts), featurePath("test", "active")) == .bool(true)
  let server = variables ?? optionRead(opts, "server.name").asMap ?? VMap()
  var sdkname = gpath(config, "main", "name").asString ?? ""
  if sdkname.isEmpty { sdkname = "SDK" }

  let chars = Array(base)
  var out = ""
  var i = 0
  while i < chars.count {
    var j = i + 1
    if "{" == chars[i] {
      while j < chars.count, "_" == chars[j] || (chars[j].isASCII && (chars[j].isLetter || chars[j].isNumber)) {
        j += 1
      }
    }
    // A placeholder only when it closes and the name is [A-Za-z0-9_]+.
    if "{" != chars[i] || j == i + 1 || j >= chars.count || "}" != chars[j] {
      out.append(chars[i])
      i += 1
      continue
    }
    let name = String(chars[(i + 1)..<j])
    let value = gp(server, name).asString ?? ""
    if !value.isEmpty {
      out += value
    } else if testmode {
      out += "test-" + name
    } else {
      let hint = passed(optionPath("server.name"), ".map(server)")
        + " with server.entries[\"\(name)\"] = .string(\"...\")"
      throw ProjectNameError("server_var_required",
        "\(sdkname): the server variable '\(name)' is required: the API base URL is '\(base)'"
          + " - pass \(hint) in the SDK options", ctx)
    }
    i = j + 1
  }
  return out
}

// A feature's name is not a field name: only the sensitive names inside its
// settings count, so `secrets` does not make every setting a secret. Entity
// blocks hold entity settings and seeded records, never a credential, rbac's
// rules are keyed by entity and operation names, and the clean settings are
// skipped wherever the model places them.
private func cleanAddOptions(_ ctx: Context, _ given: VMap) {
  var opts = given
  for path in ["clean"] + CLEAN.map({ optionPath("clean." + $0) }) {
    opts = without(opts, path)
  }
  let top = cleanOmit(opts, ["feature", "entity"])
  if let test = top.entries["test"] {
    top.entries["test"] = cleanPlain(test, nil)
  }
  cleanAddSensitiveUtil(ctx, .map(top))
  let feature = opts.entries["feature"] ?? .noval
  var settings: [(String?, Value)] = []
  if let fmap = feature.asMap {
    for (name, fopts) in fmap.entries {
      settings.append((name, fopts))
    }
  } else if let flist = feature.asList {
    for fopts in flist.items {
      settings.append((fopts.asMap?.entries["name"]?.asString, fopts))
    }
  } else {
    settings.append((nil, feature))
  }
  for (name, fopts) in settings {
    cleanAddSensitiveUtil(ctx, cleanPlain(fopts, name))
  }
}

private func cleanPlain(_ block: Value, _ name: String?) -> Value {
  guard let m = block.asMap else { return block }
  return .map(cleanOmit(m, "rbac" == name ? ["entity", "rules"] : ["entity"]))
}

private func cleanOmit(_ src: VMap, _ names: [String]) -> VMap {
  let out = VMap()
  for (k, v) in src.entries where !names.contains(k) {
    out.entries[k] = v
  }
  return out
}

// A copy of a map without the value at a path; the maps on the way are copied.
private func without(_ map: VMap, _ path: String) -> VMap {
  let keys = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
  guard let val = map.entries[keys[0]] else { return map }
  let out = cleanOmit(map, [])
  if 1 == keys.count {
    out.entries.removeValue(forKey: keys[0])
  } else if let inner = val.asMap {
    out.entries[keys[0]] = .map(without(inner, keys.dropFirst().joined(separator: ".")))
  }
  return out
}
