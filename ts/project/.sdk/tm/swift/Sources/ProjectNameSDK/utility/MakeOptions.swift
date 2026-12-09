// ProjectName SDK utility: makeOptions - merge, validate and derive the
// client options.

import Foundation


// The secrets feature supplies the credential at the transport, after the
// construction check and the auth step.
func secretsActive(_ options: VMap) -> Bool {
  gpath(options, "feature", "secrets", "active") == .bool(true)
}


func makeOptionsUtil(_ ctx: Context) -> VMap {
  let options = ctx.options ?? VMap()

  // Merge utility overrides from options onto the utility object. Read from
  // the original options before clone for safety.
  //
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
  if let customUtils = gp(options, "utility").asMap {
    if let utility = ctx.utility {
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
  }

  // `auth: .null` is the documented way to disable auth outright, and
  // prepareAuth honours it before it ever reads the apikey. It cannot survive
  // validate: depending on the struct port a stored null is either REPLACED
  // by the optspec default - transmitting the credential the caller withheld
  // - or REJECTED outright. Withhold the key for validate, then put the null
  // back. Same fix as ts/js/go makeOptions.
  //
  // `isNull` rather than `isNil`: the latter is also true for Noval, so it
  // cannot tell an ABSENT auth from a suppressed one, and only the latter is
  // a suppression.
  let authSuppressed = options.entries["auth"]?.isNull ?? false

  let opts = clone(.map(options)).asMap ?? VMap()

  if authSuppressed {
    opts.entries.removeValue(forKey: "auth")
  }

  let config = ctx.config ?? VMap()
  var cfgopts = gp(config, "options").asMap ?? VMap()

  // The secret registry exists BEFORE validation, fed from the raw input, so
  // the constructor's own rejection of a mistyped credential is clean too.
  // (Here validate never throws - the struct port collects its errors - so
  // there is no rejection to clean; the registry is early for the same
  // reason regardless.)
  var cleanlayers: [Value] = [.map(VMap()), clone(gp(SdkSchema.optspec, "clean"))]
  // Maps only: merge lets any other value replace the defaults outright.
  for block in [gp(cfgopts, "clean"), opts.entries["clean"] ?? .noval] {
    if let m = block.asMap {
      cleanlayers.append(clone(.map(m)))
    }
  }
  let cleancfg = makeCleanConfig(merge(.list(cleanlayers)))
  let cleanctx = Context(["cleancfg": cleancfg], nil)
  cleanAddOptions(cleanctx, cleanOmit(opts, ["clean"]))
  let cleanvalues = cleanSplitValues(gpath(cfgopts, "clean", "values"))
    + cleanSplitValues(gpath(opts, "clean", "values"))
  for raw in cleanvalues {
    cleanAddUtil(cleanctx, .string(raw))
  }

  // Feature add-order. options.feature may be given as an ordered LIST of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or as a { name: {opts} } map. Normalize a list to a
  // map (so merge/validate/init are unchanged) and remember the explicit
  // order; a map defaults to test-first so the `test` mock transport is
  // installed as the base of the transport wrapper chain.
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

  if let fdefaults = featureDefaults(gp(config, "feature"), opts.entries["feature"] ?? .noval) {
    opts.entries["feature"] = .map(fdefaults)
  }

  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  //
  // Built from the model: `main.kit.optspec` for the standard options, plus
  // one entry per feature this target carries, from that feature's own
  // `config.options` / `config.optspec`. Editing this file to add an option
  // would put it back where it was - one of twenty hand-maintained copies of
  // a schema nothing cross-checked - so add it to the model instead and every
  // ported target validates it.
  //
  // Already parsed, and shared: makeOptions validates AGAINST the spec and
  // writes into the options, never into the spec.
  let optspec = SdkSchema.optspec

  var sdkname = gpath(config, "main", "name").asString ?? ""
  if sdkname.isEmpty { sdkname = "SDK" }

  // The chosen scheme's auth options sit beneath the caller's, as the
  // primary's do. The initializer cannot throw, so a refusal traps.
  var scheme: VMap? = nil
  do {
    scheme = try authScheme(config, options, authSuppressed, sdkname, ctx)
  } catch {
    fatalError(cleanUtil(cleanctx, .string(errMessage(error))).asString ?? errMessage(error))
  }
  if let auth = scheme.flatMap({ gp($0, "auth").asMap }) {
    let schemed = clone(.map(cfgopts)).asMap ?? VMap()
    schemed.entries["auth"] = clone(.map(auth))
    cfgopts = schemed
  }

  // Preserve system.fetch across merge/validate (closures survive Clone, but
  // validation reshapes the system block).
  let sysFetch = gpath(opts, "system", "fetch")

  // CLONE the config side: `config` is a process-wide singleton
  // (SdkConfig.sharedConfig) and merge uses its nested maps as merge TARGETS,
  // so without this one client's options (headers, server, ...) are written
  // into the shared config and inherited by every client built afterwards.
  let merged = merge(.list([.map(VMap()), clone(.map(cfgopts)), .map(opts)]))
  let vinj = Injection(val: .noval, parent: .noval)
  vinj.errs = VList()
  let validated = (try? validate(merged, givenOptspec(optspec, merged), vinj)) ?? .noval
  if !vinj.errs.items.isEmpty {
    let verrs = vinj.errs
    // The initializer cannot throw, so a construction error traps, as zig's panics.
    let text = verrs.items.map { $0.asString ?? stringify($0) }.joined(separator: " | ")
    fatalError(errMessage(ProjectNameError("options_invalid",
      cleanUtil(cleanctx, .string("invalid options: " + text)).asString ?? "invalid options", nil)))
  }
  let result = validated.asMap ?? VMap()

  // Restore the suppression the optspec default would otherwise erase.
  if authSuppressed {
    result.entries["auth"] = .null
  }

  // Restore system.fetch.
  if !isNil(sysFetch) {
    if let sm = gp(result, "system").asMap {
      sm.entries["fetch"] = sysFetch
    } else {
      let sm = VMap()
      sm.entries["fetch"] = sysFetch
      result.entries["system"] = .map(sm)
    }
  }

  let testmode = gpath(result, "test", "active") == .bool(true)
    || gpath(result, "feature", "test", "active") == .bool(true)

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its own variables' defaults. The initializer cannot throw, so a
  // construction error traps, as zig's panics.
  var variables: VMap? = nil
  do {
    if let named = try namedServer(options, config, sdkname, ctx) {
      if (options.entries["base"]?.asString ?? "").isEmpty {
        result.entries["base"] = gp(named, "url")
      }
      variables = gp(named, "variables").asMap ?? VMap()
    }
  } catch {
    fatalError(cleanUtil(cleanctx, .string(errMessage(error))).asString ?? errMessage(error))
  }

  if let base = result.entries["base"]?.asString, base.contains("{") {
    do {
      let resolved = try resolveServerBase(base, result, config, ctx, variables)
      result.entries["base"] = .string(resolved)
    } catch {
      fatalError(errMessage(error))
    }
  }

  do {
    try requireKnownFeatures(result, config, sdkname, ctx)
  } catch {
    fatalError(cleanUtil(cleanctx, .string(errMessage(error))).asString ?? errMessage(error))
  }

  do {
    let exempt = authSuppressed || testmode || secretsActive(result)
    try requireCredential(result, config, sdkname, exempt, ctx,
                          scheme.flatMap { gp($0, "credential").asList })
    if let chosen = scheme {
      try requireSigner(result, config, chosen, sdkname, testmode, ctx)
    }
  } catch {
    fatalError(cleanUtil(cleanctx, .string(errMessage(error))).asString ?? errMessage(error))
  }

  // Resolve the feature add-order: an explicit list order (above) wins, and
  // the names it leaves out follow it test-first, then sorted, so the outcome
  // is deterministic and `test` is the base transport of a map.
  do {
    let fmap = gp(result, "feature").asMap ?? VMap()
    let given = Set(featureorder.compactMap { $0.asString })
    let names = fmap.entries.keys.filter { !given.contains($0) }.sorted()
    var rest: [Value] = []
    if names.contains("test") {
      rest.append(.string("test"))
      for n in names where n != "test" { rest.append(.string(n)) }
    } else {
      for n in names { rest.append(.string(n)) }
    }

    // Station special case, mirroring test's: its transport wrap must
    // sit immediately outside the base transport (inside every other
    // transport wrap), so map-form activation hoists it to just after
    // test - or first, when no test entry exists. Without this the
    // sorted default would init station last and wrap OUTSIDE the
    // recording features, turning its wire-truth events into fiction.
    if let si = rest.firstIndex(where: { $0.asString == "station" }) {
      rest.remove(at: si)
      let ti = rest.firstIndex(where: { $0.asString == "test" })
      rest.insert(.string("station"), at: (ti ?? -1) + 1)
    }
    featureorder.append(contentsOf: rest)
  }

  let derived = VMap()
  derived.entries["featureorder"] = .list(VList(featureorder))
  derived.entries["testmode"] = .bool(testmode)
  if let chosen = scheme {
    derived.entries["scheme"] = clone(.map(chosen))
  }
  result.entries["__derived__"] = .map(derived)

  // Beside the options, not in them: optionsMap hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddOptions(cleanctx, cleanOmit(result, ["clean", "__derived__"]))

  return result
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
  guard let wanted = options.entries["server"]?.asString else { return nil }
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
  for item in gp(opts, "extend").asList?.items ?? [] {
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
    guard let name = item.asString else { continue }
    if (gp(opts, name).asString ?? "").isEmpty { missing.append(name) }
  }
  if missing.isEmpty { return }
  throw ProjectNameError("auth_required", "\(sdkname): the API requires a credential: set the "
    + missing.joined(separator: " and ") + " option" + (missing.count > 1 ? "s" : "")
    + ", or, for a client that calls only endpoints needing no credential, pass"
    + " options.entries[\"auth\"] = .null", ctx)
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
func authScheme(_ config: VMap, _ given: VMap, _ suppressed: Bool, _ sdkname: String,
                _ ctx: Context?) throws -> VMap? {
  let schemes = (gp(config, "schemes").asList?.items ?? []).compactMap { $0.asMap }
  if suppressed || schemes.isEmpty { return nil }

  let servers = (gp(config, "servers").asList?.items ?? []).compactMap { $0.asMap }
  var server: VMap? = nil
  if let named = given.entries["server"]?.asString {
    server = servers.first { gp($0, "name").asString == named }
  } else if (given.entries["base"]?.asString ?? "").isEmpty {
    server = servers.first
  }
  var name = gpath(given, "auth", "scheme").asString ?? ""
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
  let primary = gpath(config, "options", "auth", "in").asString ?? "header"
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
  if let auth = gp(opts, "auth").asMap { auth.entries["scheme"] = .string(name) }
  if "hmac" != gp(scheme, "kind").asString || testmode { return }
  if gpath(opts, "feature", "hmac", "active") != .bool(true) {
    let inside = gpath(config, "feature", "hmac").asMap != nil
    throw ProjectNameError("hmac_inactive", "\(sdkname): the auth scheme '\(name)' signs every"
      + " request, and the hmac feature that signs " + (inside
        ? "is not active: set feature.hmac.active, or" : "is not in this SDK:")
      + " choose another scheme with auth.scheme", ctx)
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
    + " does not carry yet: choose another scheme with auth.scheme"
}

// A templated base URL takes each {name} from the server variables: the named
// server's, else options.server. An empty value cannot make a working URL, so
// it is an error, except in test mode, where it becomes test-<name>.
func resolveServerBase(_ base: String, _ opts: VMap, _ config: VMap, _ ctx: Context?,
                       _ variables: VMap? = nil) throws -> String {
  let testmode = gpath(opts, "test", "active") == .bool(true)
    || gpath(opts, "feature", "test", "active") == .bool(true)
  let server = variables ?? gp(opts, "server").asMap ?? VMap()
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
      let hint = "options.entries[\"server\"] = .map(server) with server.entries[\"\(name)\"]"
        + " = .string(\"...\")"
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
// blocks hold entity settings and seeded records, never a credential, and
// rbac's rules are keyed by entity and operation names.
private func cleanAddOptions(_ ctx: Context, _ opts: VMap) {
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
