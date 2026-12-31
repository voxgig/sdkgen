// ProjectName SDK utility: makeOptions - merge, validate and derive the
// client options.

import Foundation


// The auth options a scheme sets, by the key after `auth.` in each option's id.
private let SCHEME_AUTH = ["prefix", "name"]

// A credential is one by its record, wherever the model moves it.
private let SECRETS = OPTION_ENTRIES.filter { $0.active && $0.secret }

// The options whose type the spec cannot default: lists and integers.
private let TYPED = OPTION_ENTRIES.filter { $0.active && !$0.dflt.isNoval }

private let CLEAN_DEFAULTS = cleanDefaults()

// The clean settings, wherever the model places them.
private let CLEAN_PATHS = ["clean"] + CLEAN_DEFAULTS.entries.keys.map { optionPath("clean." + $0) }


func makeOptionsUtil(_ ctx: Context) throws -> VMap {
  let options = ctx.options ?? VMap()

  var config = ctx.config ?? VMap()
  var cfgopts = gp(config, "options").asMap ?? VMap()
  var sdkname = gpath(config, "main", "name").asString ?? ""
  if sdkname.isEmpty { sdkname = "SDK" }
  if let at = ringAt(.map(options)) {
    throw ctx.makeError("options_invalid", sdkname + ": the " + at + " option is a circular reference")
  }
  var opts = clone(.map(options)).asMap ?? VMap()
  let given = options

  // Registered BEFORE validation, so refusing a mistyped credential is clean too.
  let cleanopts = VMap(CLEAN_DEFAULTS.entries)
  for layer in [cfgopts, opts] {
    for (key, dflt) in CLEAN_DEFAULTS.entries {
      let val = optionRead(layer, "clean." + key)
      if !val.isNoval && kindOf(val) == kindOf(dflt) {
        cleanopts.entries[key] = val
      }
    }
  }
  let cleancfg = makeCleanConfig(.map(cleanopts))
  let cleanctx = Context(["cleancfg": cleancfg], nil)
  cleanAddSensitiveUtil(cleanctx, settings(opts))
  for raw in cleanValues(optionRead(cfgopts, "clean.values"))
    + cleanValues(optionRead(opts, "clean.values")) {
    cleanAddUtil(cleanctx, .string(raw))
  }

  var featureorder: [Value] = []
  if let flist = opts.entries["feature"]?.asList {
    let fmap = VMap()
    for entry in flist.items {
      if let em = entry.asMap, let fname = em.entries["name"]?.asString {
        let fopts = VMap(em.entries)
        fopts.entries.removeValue(forKey: "name")
        fmap.entries[fname] = .map(fopts)
        featureorder.append(.string(fname))
      }
    }
    opts.entries["feature"] = .map(fmap)
  }
  addSecrets(cleanctx, opts)

  // Refused before validation: an option in a former form, at a former path,
  // retired, or one no scheme of the SDK reads, naming what to set now.
  if let refused = refusedOption(opts) {
    throw refusal(cleanctx, ctx, refused.code,
      sdkname + ": the " + refused.at + " option " + refused.text)
  }

  // Either switch puts the client in test mode; the mock transport is on
  // unless the caller switched the feature off itself.
  if optionRead(opts, "test.active") == .bool(true) && !isNil(gpath(config, "feature", "test"))
    && optionWalk(.map(opts), featurePath("test", "active")).isNoval {
    place(opts, featurePath("test", "active"), .bool(true))
  }

  // The chosen set's auth options and exchange sit beneath the caller's, as
  // the primary's do. A set of several schemes places each where the API
  // declares it.
  let chosen = try authSet(ctx, cleanctx, config, given, opts, cfgopts, sdkname)
  let set = chosen?.set
  if let set = set {
    let schemes = setSchemes(set)
    let lone: VMap? = 1 == schemes.count ? schemes[0] : nil
    let setname = gp(set, "name").asString ?? ""
    if nil == lone, let placed = SCHEME_AUTH.first(where: { key in
      let val = optionRead(given, "auth." + key)
      return !isNil(val) && val != .string("")
    }) {
      throw refusal(cleanctx, ctx, "set_placement", "\(sdkname): the auth set '\(setname)' places"
        + " each of its schemes where the API declares it, so it takes no "
        + optionPath("auth." + placed) + " option")
    }
    if nil == lone, !isNil(gpath(config, "feature", "secrets")),
      let secretname = optionWalk(.map(opts), featurePath("secrets", "name")).asString,
      !secretname.isEmpty {
      throw refusal(cleanctx, ctx, "secrets_name", "\(sdkname): the auth set '\(setname)' asks the"
        + " secrets feature for each of its credentials by its option's id, so it takes no "
        + featurePath("secrets", "name") + " option")
    }
    let loneauth = lone.flatMap { gp($0, "auth").asMap }
    if nil == lone || nil != loneauth {
      cfgopts = schemeAuth(cfgopts, loneauth ?? VMap())
    }
    (config, cfgopts) = setExchange(config, cfgopts, set)
  }

  let fdefaults = featureDefaults(gp(config, "feature"), opts, cfgopts)
  if !fdefaults.isNoval {
    opts.entries["feature"] = fdefaults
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

  // CLONE the config side: `config` is a process-wide singleton
  // (SdkConfig.sharedConfig), and overlay writes into its base, so without
  // this one client's options would be inherited by every client built after.
  let beneath = clone(.map(cfgopts)).asMap ?? VMap()
  // A header of the caller's replaces the default of its name in any case.
  if let defaults = optionRead(beneath, "headers").asMap, let own = optionRead(opts, "headers").asMap {
    dropHeaders(defaults, own.entries.filter { !$0.value.isNoval }.map { $0.key })
  }
  opts = overlay(.map(beneath), .map(opts)).asMap ?? VMap()
  for entry in TYPED where optionWalk(.map(opts), entry.path).isNoval {
    place(opts, entry.path, clone(entry.dflt))
  }
  addSecrets(cleanctx, opts)

  // Validation reshapes the system block, so the caller's transport is kept
  // aside and put back.
  let sysFetch = optionRead(opts, "system.fetch")

  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: from the option records,
  // plus one entry per feature this target carries.
  let vinj = Injection(val: .noval, parent: .noval)
  vinj.errs = VList()
  let validated = (try? validate(.map(opts), givenOptspec(SdkSchema.optspec, .map(opts)), vinj))
    ?? .noval
  if !vinj.errs.items.isEmpty {
    throw refusal(cleanctx, ctx, "options_invalid", join(.list(vinj.errs), " | "))
  }
  opts = validated.asMap ?? VMap()

  if !isNil(sysFetch) {
    place(opts, optionPath("system.fetch"), sysFetch)
  }

  let authoff = optionRead(opts, "auth.active") == .bool(false)

  let testmode = optionRead(opts, "test.active") == .bool(true)
    || optionWalk(.map(opts), featurePath("test", "active")) == .bool(true)

  // A feature's option is required only where that feature is active.
  if !testmode, let unset = OPTION_ENTRIES.first(where: { entry in
    let val = optionWalk(.map(opts), entry.path)
    return entry.required && (isNil(val) || val == .string(""))
      && (nil == entry.feature || featureActive(opts, entry.feature ?? ""))
  }) {
    throw refusal(cleanctx, ctx, "option_required",
      sdkname + ": the " + unset.path + " option is required")
  }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its variables' defaults, beneath the caller's.
  var variables = optionRead(opts, "server.variable")
  if let named = optionRead(given, "server.name").asString {
    let servers = (gp(config, "servers").asList?.items ?? []).compactMap { $0.asMap }
    guard let found = servers.first(where: { gp($0, "name").asString == named }) else {
      let names = servers.map { gp($0, "name").asString ?? "" }
      throw refusal(cleanctx, ctx, "server_unknown", sdkname + ": no server is named '" + named
        + "': the API declares " + (names.isEmpty ? "none" : names.joined(separator: ", ")))
    }
    if (optionRead(given, "base").asString ?? "").isEmpty {
      place(opts, optionPath("base"), gp(found, "url"))
    }
    let fvars = gp(found, "variables")
    variables = overlay(clone(isNil(fvars) ? .map(VMap()) : fvars),
      optionRead(given, "server.variable"))
    place(opts, optionPath("server.variable"), variables)
  }

  if let base = optionRead(opts, "base").asString, base.contains("{") {
    let resolved = try serverBase(base, variables.asMap ?? VMap()) { name in
      if testmode {
        return "test-" + name
      }
      throw refusal(cleanctx, ctx, "server_var_required",
        "\(sdkname): the server variable '\(name)' is required: the API base URL is '\(base)'"
          + " — pass " + passed(optionPath("server.variable"), "{ \(name): '...' }")
          + " in the SDK options")
    }
    place(opts, optionPath("base"), .string(resolved))
  }

  // An active feature is one this SDK generates or an extend instance carries.
  let generated = (gp(config, "feature").asMap?.entries.keys ?? []).sorted()
  var known = Set(generated)
  for item in optionRead(opts, "extend").asList?.items ?? [] {
    if let feat = item.asNative as? BaseFeature { known.insert(feat.getName()) }
  }
  let fmap = gp(opts, "feature").asMap?.entries ?? [:]
  if let unknown = fmap.keys.sorted().first(where: { fname in
    gp(fmap[fname] ?? .noval, "active") == .bool(true) && !known.contains(fname)
  }) {
    throw refusal(cleanctx, ctx, "feature_unknown", "\(sdkname): no feature is named '\(unknown)':"
      + " the SDK generates " + (generated.isEmpty ? "none" : generated.joined(separator: ", ")))
  }

  // Where the project requires its credential, a client is refused without
  // the chosen set's, unless auth is off, the client is in test mode, or the
  // secrets or station feature supplies it later. With none chosen, every set
  // is named.
  let required = configMaps(config, "sets").filter { !ids(gp($0, "credential")).isEmpty }
  let credential = set.map { ids(gp($0, "credential")).map(optionPath) }
    ?? ids(gp(config, "credential"))
  let missing = credential.filter { (optionWalk(.map(opts), $0).asString ?? "").isEmpty }
  if !missing.isEmpty && !authoff && !testmode && !secretsActive(opts) {
    let ask = "first" == chosen?.by && 1 < required.count
      ? "set " + required.map { one in
        ids(gp(one, "credential")).map { "`" + optionPath($0) + "`" }.joined(separator: " and ")
      }.joined(separator: ", or ")
      : "set the " + missing.joined(separator: " and ") + " option" + (missing.count > 1 ? "s" : "")
    throw refusal(cleanctx, ctx, "auth_required", "\(sdkname): the API requires a credential: "
      + ask + ", or, for a client that calls only endpoints needing no credential, set "
      + optionPath("auth.active") + " to false")
  }

  if let set = set, !authoff {
    place(opts, optionPath("auth.scheme"), gp(set, "name"))
    if let signs = setSchemes(set).first(where: { "hmac" == gp($0, "kind").asString }), !testmode {
      let name = gp(signs, "name").asString ?? ""
      let signing = optionWalk(.map(opts), featurePath("hmac", "active")) == .bool(true)
      if !ids(gp(set, "credential")).isEmpty && !signing {
        throw refusal(cleanctx, ctx, "hmac_inactive", "\(sdkname): the auth scheme '\(name)' signs"
          + " every request, and the hmac feature that signs " + (generated.contains("hmac")
            ? "is not active: set " + featurePath("hmac", "active") + ", or" : "is not in this SDK:")
          + " choose another scheme with " + optionPath("auth.scheme"))
      }
      // The signer, where it is on, computes no digest the vendored crypto lacks.
      if signing, let digest = uncarriedDigest(signs) {
        throw refusal(cleanctx, ctx, "hmac_digest", digestRefusal(sdkname, name, digest))
      }
    }
  }

  featureorder.append(contentsOf: restOrder(opts, generated, featureorder))

  // Beside the options, not in them: options() hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddSensitiveUtil(cleanctx, settings(opts))

  // Last, once the options are final: each is read here, once, by its path.
  ctx.optable = makeOptionTable(opts, featureorder, testmode,
    authoff ? nil : set.flatMap { clone(.map($0)).asMap },
    allowSet(optionRead(opts, "allow.method")), allowSet(optionRead(opts, "allow.op")),
    vm(("base", .bool(!(optionRead(given, "base").asString ?? "").isEmpty)),
      ("variable", clone(ownVariables(given)))))

  return opts
}


// A refusal carries no secret the options registered.
private func refusal(_ cleanctx: Context, _ ctx: Context, _ code: String,
                     _ message: String) -> ProjectNameError {
  let err = ProjectNameError(code, message, ctx)
  _ = cleanUtil(cleanctx, .nat(err))
  return err
}


// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it.
private func overlay(_ base: Value, _ over: Value) -> Value {
  guard let bm = base.asMap, let om = over.asMap else {
    return over.isNoval ? base : over
  }
  for (key, val) in om.entries {
    let merged = overlay(bm.entries[key] ?? .noval, val)
    if !merged.isNoval {
      bm.entries[key] = merged
    }
  }
  return base
}


// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
private func schemeAuth(_ cfgopts: VMap, _ auth: VMap) -> VMap {
  let out = clone(.map(cfgopts)).asMap ?? VMap()
  for key in SCHEME_AUTH {
    place(out, optionPath("auth." + key), clone(auth.entries[key] ?? .noval))
  }
  return out
}


// The caller's own variables, else the option's own default; never the base URL's.
private func ownVariables(_ given: VMap) -> Value {
  let own = optionRead(given, "server.variable")
  guard isNil(own), let entry = OPTION["server.variable"], entry.active else {
    return own
  }
  return entry.dflt
}


// An option's value at its path in a map, by its id.
private func optionRead(_ map: VMap, _ id: String) -> Value {
  optionWalk(.map(map), optionPath(id))
}


private func addSecrets(_ cleanctx: Context, _ opts: VMap) {
  for entry in SECRETS {
    cleanAddSensitiveUtil(cleanctx, optionWalk(.map(opts), entry.path), true)
  }
}


// A value as a caller passes it at a path: `{ a: { b: value } }`.
private func passed(_ path: String, _ value: String) -> String {
  path.split(separator: ".", omittingEmptySubsequences: false).reversed()
    .reduce(value) { inner, key in "{ " + key + ": " + inner + " }" }
}


// Sets a value at a path, making the maps absent on the way; .noval removes
// it. A value on the way that is not a map is left for validation to refuse.
private func place(_ map: VMap, _ path: String, _ value: Value) {
  let keys = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
  var node = map
  for key in keys.dropLast() {
    if let next = node.entries[key]?.asMap {
      node = next
      continue
    }
    if value.isNoval || !isNil(node.entries[key] ?? .noval) {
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


// Each {name} in a templated base URL, where the name is [A-Za-z0-9_]+, takes
// its variable's value; an unset or empty one is the caller's to answer.
private func serverBase(_ base: String, _ variables: VMap,
                        _ unset: (String) throws -> String) rethrows -> String {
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
    if "{" != chars[i] || j == i + 1 || j >= chars.count || "}" != chars[j] {
      out.append(chars[i])
      i += 1
      continue
    }
    let name = String(chars[(i + 1)..<j])
    let value = gp(variables, name).asString ?? ""
    if value.isEmpty {
      out += try unset(name)
    } else {
      out += value
    }
    i = j + 1
  }
  return out
}


// The maps a config lists under a key.
private func configMaps(_ config: VMap, _ key: String) -> [VMap] {
  (gp(config, key).asList?.items ?? []).compactMap { $0.asMap }
}

// The option ids, or paths, a list holds.
private func ids(_ list: Value) -> [String] {
  (list.asList?.items ?? []).compactMap { $0.asString }
}

// The caller's set, else the named server's, else the default server's
// where the caller gave no base; else the first set whose every scheme has
// what it sends with; else the first.
private func authSet(_ ctx: Context, _ cleanctx: Context, _ config: VMap, _ given: VMap,
                     _ opts: VMap, _ cfgopts: VMap, _ sdkname: String) throws -> (set: VMap, by: String)? {
  let sets = configMaps(config, "sets")
  if optionRead(given, "auth.active") == .bool(false) || sets.isEmpty {
    return nil
  }

  let servers = configMaps(config, "servers")
  var server: VMap? = nil
  if let named = optionRead(given, "server.name").asString {
    server = servers.first { gp($0, "name").asString == named }
  } else if (optionRead(given, "base").asString ?? "").isEmpty {
    server = servers.first
  }
  var name = optionRead(given, "auth.scheme").asString ?? ""
  if name.isEmpty, let s = server {
    name = gp(s, "set").asString ?? gp(s, "scheme").asString ?? ""
  }
  if !name.isEmpty {
    return (set: try namedSet(ctx, cleanctx, sets, name, sdkname), by: "name")
  }

  let value = { (id: Value) -> Bool in
    guard let at = id.asString else { return false }
    let val = optionWalk(.map(opts), optionPath(at))
    return !((isNil(val) ? optionWalk(.map(cfgopts), optionPath(at)) : val).asString ?? "").isEmpty
  }
  if let met = sets.first(where: { one in setSchemes(one).allSatisfy { schemeMet($0, value) } }) {
    return (set: met, by: "met")
  }
  return (set: sets[0], by: "first")
}

// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
private func schemeMet(_ scheme: VMap, _ value: (Value) -> Bool) -> Bool {
  let slot = gp(scheme, "slot").asMap ?? VMap()
  switch gp(scheme, "kind").asString ?? "" {
  case "client":
    return value(gp(slot, "token")) || (value(gp(slot, "id")) && value(gp(slot, "secret")))
  case "refresh":
    return value(gp(slot, "token")) || value(gp(slot, "refresh"))
  default:
    return slot.entries.values.allSatisfy { value($0) }
  }
}

// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
private func namedSet(_ ctx: Context, _ cleanctx: Context, _ sets: [VMap], _ name: String,
                      _ sdkname: String) throws -> VMap {
  func nameOf(_ node: VMap) -> String { gp(node, "name").asString ?? "" }
  func key(_ text: String) -> String {
    text.split(separator: "+", omittingEmptySubsequences: false).map(String.init).sorted()
      .joined(separator: "+")
  }
  if let found = sets.first(where: { key(name) == key(nameOf($0)) }) {
    return found
  }

  let schemes = sets.flatMap { setSchemes($0) }
  var kinded: [String] = []
  for one in schemes where name == gp(one, "kind").asString && !kinded.contains(nameOf(one)) {
    kinded.append(nameOf(one))
  }
  let scheme: String? = schemes.contains(where: { name == nameOf($0) }) ? name
    : 1 == kinded.count ? kinded[0] : nil
  func holding(_ names: [String]) -> [String] {
    sets.filter { one in setSchemes(one).contains { names.contains(nameOf($0)) } }.map { nameOf($0) }
  }

  if let scheme = scheme {
    if let alone = sets.first(where: { one in
      let only = setSchemes(one)
      return 1 == only.count && scheme == nameOf(only[0])
    }) {
      return alone
    }
    let sending = holding([scheme])
    throw refusal(cleanctx, ctx, "scheme_unknown", "\(sdkname): no set sends the auth scheme"
      + " '\(scheme)' alone: name " + (1 == sending.count ? "the set " : "one of the sets ")
      + sending.map { "'" + $0 + "'" }.joined(separator: ", "))
  }

  if 1 < kinded.count {
    throw refusal(cleanctx, ctx, "scheme_ambiguous", "\(sdkname): the API declares"
      + " \(kinded.count) '\(name)' schemes: name one of " + holding(kinded).joined(separator: ", "))
  }

  let names = sets.map { nameOf($0) }.filter { !$0.isEmpty }
  throw refusal(cleanctx, ctx, "scheme_unknown", "\(sdkname): no auth scheme is named"
    + " '\(name)': the API declares " + (names.isEmpty ? "none" : names.joined(separator: ", ")))
}

// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option.
// Copies: the config is the one every client starts from.
private func setExchange(_ config: VMap, _ cfgopts: VMap, _ set: VMap) -> (VMap, VMap) {
  guard let scheme = setSchemes(set).first(where: { nil != gp($0, "exchange").asMap }),
    let exchange = gp(scheme, "exchange").asMap,
    let secrets = gpath(config, "feature", "secrets").asMap,
    let fopts = gp(secrets, "options").asMap else {
    return (config, cfgopts)
  }
  let block = featurePath("secrets", "exchange")
  let own = VMap()
  var placed = cfgopts
  for (key, val) in exchange.entries {
    let bound = "scope" == key ? gpath(scheme, "slot", "scope").asString : nil
    let at = bound.map { optionPath($0) } ?? featurePath("secrets", "exchange." + key)
    if block + "." + key == at {
      own.entries[key] = clone(val)
    } else {
      if placed === cfgopts {
        placed = clone(.map(cfgopts)).asMap ?? VMap()
      }
      place(placed, at, clone(val))
    }
  }
  let options = VMap(fopts.entries)
  options.entries["exchange"] = overlay(clone(fopts.entries["exchange"] ?? .map(VMap())), .map(own))
  let withoptions = VMap(secrets.entries)
  withoptions.entries["options"] = .map(options)
  let feature = VMap(gp(config, "feature").asMap?.entries ?? [:])
  feature.entries["secrets"] = .map(withoptions)
  let withset = VMap(config.entries)
  withset.entries["feature"] = .map(feature)
  return (withset, placed)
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


// Whether a feature starts: its switch may sit outside the feature map.
private func starts(_ name: String, _ dflt: Value, _ opts: VMap, _ cfgopts: VMap) -> Bool {
  let path = featurePath(name, "active")
  var on = optionWalk(.map(opts), path)
  if isNil(on) {
    on = optionWalk(.map(cfgopts), path)
  }
  return .bool(true) == (isNil(on) ? gp(dflt, "active") : on)
}


// The model's options for a feature sit beneath the caller's.
private func featureDefaults(_ cfgfeature: Value, _ opts: VMap, _ cfgopts: VMap) -> Value {
  let feature = opts.entries["feature"] ?? .noval
  if !isNil(feature) && !feature.isMap {
    return feature
  }
  let out = VMap(feature.asMap?.entries ?? [:])
  for (name, fdef) in cfgfeature.asMap?.entries ?? [:] {
    let dflt = gp(fdef, "options")
    let given = out.entries[name] ?? .noval
    if !dflt.isMap || (isNil(given) && !starts(name, dflt, opts, cfgopts))
      || (!isNil(given) && !given.isMap) {
      continue
    }
    out.entries[name] = overlay(clone(dflt), given)
  }
  return isNil(feature) && out.entries.isEmpty ? feature : .map(out)
}


// Names an explicit list order leaves out follow it test-first, then sorted,
// so the outcome is deterministic and `test` is the base transport of a map.
// A feature this SDK generates is placed too where its switch sits outside the map.
private func restOrder(_ opts: VMap, _ generated: [String], _ featureorder: [Value]) -> [Value] {
  let given = Set(featureorder.compactMap { $0.asString })
  let listed = gp(opts, "feature").asMap?.entries.keys ?? []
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


// Registration skips rbac's rules, keyed by entity and op names, the test
// feature's entity data, and the clean settings wherever the model places them.
private func settings(_ opts: VMap) -> Value {
  func plain(_ block: Value, _ name: String?) -> Value {
    guard let m = block.asMap else { return block }
    let out = VMap(m.entries)
    out.entries.removeValue(forKey: "entity")
    if "rbac" == name {
      out.entries.removeValue(forKey: "rules")
    }
    return .map(out)
  }
  let out = VMap(opts.entries)
  if let flist = opts.entries["feature"]?.asList {
    out.entries["feature"] = .list(VList(flist.items.map { plain($0, gp($0, "name").asString) }))
  } else if let fmap = opts.entries["feature"]?.asMap {
    let named = VMap()
    for (k, v) in fmap.entries {
      named.entries[k] = plain(v, k)
    }
    out.entries["feature"] = .map(named)
  }
  return CLEAN_PATHS.reduce(Value.map(out)) { without($0, $1) }
}

private func without(_ map: Value, _ path: String) -> Value {
  let keys = path.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    .map(String.init)
  guard let m = map.asMap, let val = m.entries[keys[0]] else { return map }
  let out = VMap(m.entries)
  if 1 == keys.count {
    out.entries.removeValue(forKey: keys[0])
  } else {
    out.entries[keys[0]] = without(val, keys[1])
  }
  return .map(out)
}


// The secrets and station features supply the credential at the transport,
// after the construction check and the auth step.
func secretsActive(_ options: VMap) -> Bool {
  secretsActive(Context(["options": options], nil))
}

// Whether the constructor turns a feature on, asked before there is a table.
private func featureActive(_ options: VMap, _ name: String) -> Bool {
  featureOption(Context(["options": options], nil), name, "active") == .bool(true)
}
