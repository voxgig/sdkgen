// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The swift port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, and (for the
// reasons below) the go file's structure rather than the ts one's.
//
// The credential option the client's scheme binds keeps its meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - one named `options` - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
// When the option is unset, the remaining providers (env, dotenv, a vault)
// are asked in order, and moving a credential from code to a vault becomes
// a configuration change.
//
// WHERE THE CREDENTIAL LIVES. Not in the options. prepareAuth reads the
// client's option table on EVERY request, and VMap is a reference type over
// an ordered dictionary - so a feature that wrote the resolved value into
// the options would have one thread reading them while another
// mutated them. The credential is therefore held in FEATURE STATE behind a
// lock, the options stay frozen after construction, and the
// credential is placed per request at the transport - where and as
// prepareAuth places it, from the same options.auth name and prefix, so
// the two cannot drift. This is go's structural deviation, adopted for a
// sharper version of go's own reason.
//
// WHERE RESOLUTION HAPPENS. At the TRANSPORT SEAM, not in the PreSpec hook.
// Resolution is effectively async (providers do IO) while prepareAuth is
// synchronous, and swift's feature hooks cannot fail an operation the way
// ts's awaited hook rejection can. More decisively, ProjectNameSDK.direct()
// and .graphql() run NO feature hooks at all - both funnel through
// rawRequest, which calls `utility.fetcher` directly. The transport is the
// ONE seam every wire path crosses (utility/Make.swift's makeRequest reaches
// it with the identical line), so resolving there is what gives the raw
// paths the same credential the entity pipeline gets, and the same refusal
// when the chain is broken.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) FAILS the op: the wrapper
// throws, and both wire paths catch it in-band (rawRequest -> `ok: false` +
// `err`; makeRequest -> `response.err`). A broken vault never degrades into
// an unauthenticated request.
//
// FAIL-CLOSED ON CONSTRUCTION TOO. initFeature cannot fail the client
// constructor the way ts's throwing init does, so anything that made the
// chain impossible (a malformed providers entry, an unknown plugin kind) is
// HELD in `initerr` and the transport gate refuses to send. For that to
// mean anything the wrapper has to be installed BEFORE the chain is built -
// wrap first, build second. Java shipped the opposite order, and its gate
// was dead code: a construction failure returned before the wrap, and a
// misconfigured chain sent ordinary unauthenticated requests.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when a
// response status in `exchange.statuses` (401) says it is spent the wrapper
// refreshes it and retries the same request once. Concurrent refreshes
// share the one in-flight exchange; test mode refreshes nothing and answers with
// a deterministic fake token.
//
// FetcherFunc is synchronous `throws`, so go's channel-based shared
// in-flight resolution collapses to a condition variable, and a provider
// ERROR is simply a `throw` out of the wrapper.

import Foundation

import Sekreto
import VoxgigPlugin

public final class SecretsFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private weak var rootctx: Context?
  private var fopts: VMap?

  // What prepareAuth places: the config declares auth only where it places
  // a credential, and the client's set gives each scheme's kind and placement.
  private var declared = false
  private var target: VMap?
  private var lone = true
  private var tokenid: String?

  // Each record the chain is asked for, by its option's id, in the set's
  // order; the records a scheme sends with; and what the chain held for each.
  private var names: [(id: String, name: String)] = []
  private var sends = Set<String>()
  private var held: [String: String] = [:]

  private var secretname = ""
  private var refreshname = ""
  private var clientnames = (id: SecretsFeature.clientID, secret: SecretsFeature.clientSecret)
  private var cache = true
  private var sek: Sekreto?

  // Exchange state: nil config when off; the refresh credential, or the
  // client's own id and secret, the chain resolved. `stored` is the refresh
  // credential the chain last gave, `refresh` the one held.
  private var exchange: SecretsExchange?
  private var stored = ""
  private var refresh = ""
  private var clientid = ""
  private var clientsecret = ""

  // Anything that made construction impossible (a bad chain spec, an
  // unknown plugin kind, a providers entry that is neither a provider nor
  // a spec). Held rather than thrown - see the note at the head of this
  // file - and read by the transport gate on every request.
  private var initerr: Error?

  // `cond` guards what the chain and the exchange resolved, for short reads
  // and writes and never across either: the one caller doing the work publishes
  // the outcome under it, and waiters block on it until then.
  private let cond = NSCondition()
  private var resolving: SecretsCall?
  private var refreshing: SecretsRefresh?

  // The refreshes ended, and the last of them.
  private var refreshed = 0
  private var last: SecretsRefresh?

  // The RESOLVED credential, injected into each request at the transport
  // seam, and when a token refreshed is to be renewed. Guarded by `cond`; see
  // the note at the head of this file.
  private var cred = ""
  private var renewat: Double?

  // Normalised exchange config: nil when off, so every later decision is a
  // nil check rather than a repeated `true == ...active`.
  private struct SecretsExchange {
    let client: Bool
    let path: String
    let url: String
    let method: String
    let request: String
    let response: String
    var scope: String
    let statuses: [Int]
    let retries: Int
    let sameOrigin: Bool
  }

  private static let redirectMax = 5

  private static let grantClient = "client_credentials"
  private static let gone = SekretoError("secrets: the client is gone")

  // An env store holds these as CLIENT_ID and CLIENT_SECRET.
  private static let clientID = "client.id"
  private static let clientSecret = "client.secret"

  // One shared in-flight resolution: late arrivals wait on `done` and read
  // `err`.
  private final class SecretsCall {
    var done = false
    var err: Error?
  }

  // One token refresh, shared: the token it was given and when to renew it, the
  // refresh token it sent, and the one given in its place.
  private final class SecretsRefresh {
    var done = false
    var token = ""
    var renewat: Double?
    var sent = ""
    var next = ""
    var err: Error?

    func result() throws -> String {
      if let e = err {
        throw e
      }
      return token
    }
  }

  public override init() {
    super.init()
    version = "0.1.0"
    name = "secrets"
    active = true
  }

  // The LIVE Sekreto instance, for callers who want arbitrary secrets or
  // redaction:
  //
  //   feature.sekreto()?.get("db.password")
  //   feature.sekreto()?.redact(logline)
  //
  // Never a clone: sekreto holds provider state (caches, vault leases) that
  // has to stay live to be worth anything.
  public func sekreto() -> Sekreto? {
    return sek
  }

  // What the chain resolved for a record, or the token the exchange holds
  // ("" when none) - the state the transport injects. Tests and callers read
  // it HERE rather than from the options map, which this feature never
  // mutates.
  public func credential(_ id: String? = nil) -> String {
    guard let id = id, id != tokenid else {
      return getcred()
    }
    return heldValue(id)
  }

  // Every value this feature resolves or refreshes is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private func register(_ value: String?) {
    guard let v = value, let ctx = client?.getRootCtx(), let add = ctx.utility?.cleanAdd else {
      return
    }
    add(ctx, .string(v))
  }

  // Sync by feature contract: build the chain, never look anything up here.
  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    rootctx = ctx
    fopts = options
    active = foptBool(options, "active", false)

    // A refreshed token goes to the scheme that refreshes its token, else to the set's
    // first that sends a credential, with auth on or off.
    let schemes = setSchemes(declaredSet(ctx))
    target = schemes.first(where: { name == gp($0, "feature").asString })
      ?? schemes.first(where: { "hmac" != gp($0, "kind").asString })
    lone = 1 == schemes.count
    declared = nil != configOption(ctx, OPTION["auth"]).asMap
    tokenid = slotId(target)

    if !active {
      return
    }

    // The provider chain is asked for each credential by its option's id, or
    // for the one of a set of one scheme by the name the caller gives.
    let named = foptStr(options, "name", "")
    func nameOf(_ scheme: VMap?, _ id: String) -> String {
      lone && "" != named && id == slotId(scheme) ? named : id
    }
    if let target = target, let tokenid = tokenid {
      secretname = nameOf(target, tokenid)
    } else {
      secretname = named
    }
    // A refresh token is asked for by its record's id, else the credential's name.
    let refreshid: String? = name == gp(target, "feature").asString
      ? gpath(target, "slot", "refresh").asString : nil
    if let refreshid = refreshid {
      refreshname = lone && "" != named ? named : refreshid
    } else {
      refreshname = secretname
    }
    cache = foptBool(options, "cache", true)

    // A set with no scheme to place a refreshed token refreshes none.
    let xopts = foptMap(options, "exchange")
    if nil != target && foptBool(xopts, "active", false) {
      var statuses: [Int] = []
      if let list = foptList(xopts, "statuses") {
        for s in list.items {
          let n = toInt(s)
          if 0 <= n { statuses.append(n) }
        }
      }
      if statuses.isEmpty {
        statuses = [401]
      }
      exchange = SecretsExchange(
        client: SecretsFeature.grantClient == foptStr(xopts, "grant", "refresh_token"),
        path: foptStr(xopts, "path", "auth/token"),
        url: foptStr(xopts, "url", ""),
        method: foptStr(xopts, "method", "POST"),
        request: foptStr(xopts, "request", "refresh_token"),
        response: foptStr(xopts, "response", "access_token"),
        scope: foptStr(xopts, "scope", ""),
        statuses: statuses,
        retries: foptInt(xopts, "retries", 1),
        sameOrigin: "same-origin" == foptStr(xopts, "redirect", "refuse"))
    }

    // WRAP FIRST, BUILD SECOND. The transport wrapper is the fail-closed
    // gate AND the credential injector, so it is installed WHENEVER the
    // feature is active - before anything below can fail - and the
    // exchange (when on) additionally needs to SEE responses: a spent token
    // is only ever discovered from one, and this is the one place a
    // response can be seen and the request tried again. Installing it after the
    // chain is built would make a construction failure fail-OPEN: the
    // error would be held and nothing would ever read it.
    let inner = ctx.utility!.fetcher!
    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      try self.transport(ctx2, url, fetchdef, inner)
    }
    // The auth step and the signer read each record as this feature holds it.
    ctx.client?.secrets = { [weak self] id in self?.credential(id) ?? "" }

    // The explicit credentials, where set, are the first store in the chain.
    //
    // A scheme that refreshes its token is asked for that token alone, and with
    // the exchange on, the chain holds what refreshes it instead: a REFRESH token,
    // or the client's own id and secret. The credential option then means the
    // opposite thing - an access token the caller already holds - and is left
    // alone to serve as the starting access token (see hold).
    var chain: [Sekreto.ChainItem] = []
    var seated: [String: String] = [:]

    func give(_ seat: String, _ value: Value) {
      guard let explicit = value.asString, "" != explicit else {
        return
      }
      register(explicit)
      if seat.isEmpty {
        return
      }
      do {
        let key = try checkname(seat)
        seated[key] = explicit
      } catch {
        initerr = initerr ?? error
      }
    }
    func value(_ id: String?) -> Value {
      guard let id = id else { return .noval }
      return option(ctx, OPTION[id])
    }

    for scheme in schemes {
      if nil != exchange && scheme === target {
        continue
      }
      let ids: [String] = name == gp(scheme, "feature").asString
        ? [slotId(scheme)].compactMap { $0 }
        : (gp(scheme, "slot").asMap?.entries.values ?? []).compactMap { $0.asString }
      for id in ids where !names.contains(where: { $0.id == id }) {
        names.append((id: id, name: nameOf(scheme, id)))
        give(nameOf(scheme, id), value(id))
        if id == slotId(scheme) {
          sends.insert(id)
        }
      }
    }

    // The exchange reads the records of the scheme it refreshes for, where the
    // set has one, else the feature's own options.
    let slot = name == gp(target, "feature").asString ? gp(target, "slot").asMap : nil
    func slotOf(_ key: String) -> String? {
      gp(slot, key).asString
    }
    if let x = exchange, x.client {
      clientnames = (id: slotOf("id") ?? SecretsFeature.clientID,
                     secret: slotOf("secret") ?? SecretsFeature.clientSecret)
      give(clientnames.id, nil != slotOf("id") ? value(slotOf("id"))
        : .string(foptStr(xopts, "clientid", "")))
      give(clientnames.secret, nil != slotOf("secret") ? value(slotOf("secret"))
        : .string(foptStr(xopts, "clientsecret", "")))
      if let scope = slotOf("scope") {
        exchange?.scope = value(scope).asString ?? ""
      }
    } else if nil != exchange {
      give(refreshname, nil != slotOf("refresh") ? value(slotOf("refresh"))
        : .string(foptStr(xopts, "refresh", "")))
    }

    if !seated.isEmpty {
      chain.append(.provider(Given(seated)))
    }

    if let providers = foptList(options, "providers") {
      for p in providers.items {
        if let raw = p.asNative {
          if let provider = raw as? Provider {
            // A live provider joins the chain as it is - the vendored
            // Sekreto's `chain:` initialiser holds providers and specs in
            // ONE ordered list, which is what keeps the explicit seat
            // first and the configured chain behind it.
            chain.append(.provider(provider))
            continue
          }
          if let spec = raw as? ProviderSpec {
            chain.append(.spec(spec))
            continue
          }
          initerr = initerr ?? SekretoError(
            "sekreto: not a provider or a provider spec: " + String(describing: raw))
          continue
        }

        if let m = p.asMap {
          // A declarative spec (the shape a config file produces), read by
          // sekreto's own `specof`. An unknown or empty `kind` is refused
          // by the constructor below, which is exactly the wording the
          // shared spec pins.
          chain.append(.spec(specof(pluginValue(.map(m)))))
          continue
        }

        // ANYTHING ELSE is refused, fail-closed - a bare kind name
        // ("hashicorp"), a null, a number. Swift's `providers` is a typed
        // Value list, so there is nothing to push a string through to the
        // constructor; the feature raises the library's own error here
        // instead, with the constructor's own wording, and the transport
        // gate refuses to send. A loop without this arm silently DROPPED
        // the entry, which SHORTENED the chain instead of failing it - a
        // misconfigured providers list then sent ordinary unauthenticated
        // requests, the exact fail-open the gate exists to prevent. Never
        // drop an entry.
        initerr = initerr ?? SekretoError(
          "sekreto: not a provider or a provider spec: " + stringify(p))
      }
    }

    // The plugin DEFINITIONS the model selected for this feature, emitted by
    // Config generically from the catalogue's active `plugin.def` entries.
    // Upstream sekreto's contract since the registry was retired: a kind not
    // passed in `plugins:` is unknown to that Sekreto, so the model's choice
    // of plugin groups IS the SDK's provider vocabulary.
    var plugs: [Definition] = []
    for d in SdkConfig.featurePlugins(name) {
      if let def = d as? Definition {
        plugs.append(def)
      }
    }

    do {
      // A vault provider's own requests meet the GET-only guard too.
      sek = try Sekreto(
        chain: chain, plugins: plugs, cache: cache,
        refuse: { method, url in getOnlyRefusal(url, method) })
    } catch {
      // The FIRST failure is the one reported: a malformed entry above is a
      // more useful message than whatever the shortened chain then failed
      // on, and the gate closes either way.
      initerr = initerr ?? error
    }
  }

  // One resolution, shared by every concurrent caller. A settled HIT is
  // kept only when caching is on (`cache: false` means every resolve asks
  // the chain again); a miss and a FAILURE are always cleared, so a
  // transient vault outage never poisons the client permanently - the next
  // operation asks the chain again.
  func resolve() throws {
    if let e = initerr {
      throw e
    }

    cond.lock()
    if let call = resolving {
      while !call.done {
        cond.wait()
      }
      let err = call.err
      cond.unlock()
      if let e = err {
        throw e
      }
      return
    }
    let call = SecretsCall()
    resolving = call
    cond.unlock()

    var err: Error? = nil
    var hit = false
    do {
      hit = try resolveonce()
    } catch {
      err = error
    }

    cond.lock()
    call.err = err
    call.done = true
    if nil != err || !cache || !hit {
      resolving = nil
    }
    cond.broadcast()
    cond.unlock()

    if let e = err {
      throw e
    }
  }

  // prepareAuth's decision: auth the config declares, not switched off by the caller.
  private func authon() -> Bool {
    return declared && option(rootctx, OPTION["auth.active"]) != .bool(false)
  }

  // Resolve once, reporting whether a credential came out of it: that is
  // what tells a cacheable HIT from a miss resolve must not retain.
  private func resolveonce() throws -> Bool {
    guard let s = sek, authon() else {
      return false
    }

    // A miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit. A provider ERROR throws
    // out of here and fails the op (via the transport gate); only a MISS
    // (nil) falls through.
    var hit = true
    var found: [(id: String, value: String?)] = []
    for (id, asked) in names {
      let value = try s.tryget(asked)
      register(value)
      found.append((id: id, value: value))
      if sends.contains(id) && nil == value {
        hit = false
      }
    }
    cond.lock()
    for (id, value) in found {
      held[id] = value
    }
    cond.unlock()

    if let x = exchange, x.client {
      let id = try secret(s, clientnames.id)
      let key = try secret(s, clientnames.secret)
      cond.lock()
      clientid = id
      clientsecret = key
      cond.unlock()
      try hold()
      return hit
    }

    if nil == exchange {
      // An UNCACHED miss after an earlier hit is a revocation: the chain
      // now says no provider has the secret, so the resolved value must
      // not keep going out on the wire. (An explicit credential OPTION is
      // never lost here - it seats FIRST in the chain as the `options`
      // provider, so the chain HITS while one is set.)
      cond.lock()
      cred = tokenid.flatMap { held[$0] } ?? ""
      cond.unlock()
      return hit
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later refresh, asked for by its record's id and then by the
    // credential's name. A miss is not fatal here - the credential the caller
    // set may already be a usable access token, and the API is what gets to
    // say whether it does. A chain that answers as before leaves the token an
    // exchange gave in place of it.
    var token = try s.tryget(refreshname)
    if nil == token && "" != secretname && secretname != refreshname {
      token = try s.tryget(secretname)
    }
    register(token)
    cond.lock()
    if stored != (token ?? "") {
      stored = token ?? ""
      refresh = stored
    }
    cond.unlock()

    try hold()
    return hit
  }

  private func secret(_ s: Sekreto, _ name: String) throws -> String {
    let found = try s.tryget(name)
    register(found)
    return found ?? ""
  }

  private func hold() throws {
    // A starting access token supplied as the OPTION: read from the
    // frozen option table (no feature ever writes it).
    let given = tokenid.flatMap { option(rootctx, OPTION[$0]).asString } ?? ""
    cond.lock()
    if "" == cred {
      cred = given
    }
    let apikey = cred
    let seen = refreshed
    cond.unlock()

    if "" != apikey {
      // Spend it: if it is stale the API answers with an expiry status and the
      // transport wrapper refreshes it, which is the same path expiry takes
      // anyway.
      return
    }

    _ = try refreshNow(seen)
  }

  // transport wraps whatever transport was current at init.
  private func transport(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                         _ inner: FetcherFunc) throws -> Value {
    // A bare request carries nothing of the client's: no credential is
    // resolved, placed or refreshed for it.
    if nil != bareOf(ctx, url, fetchdef) {
      return try inner(ctx, url, fetchdef)
    }

    // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
    // direct(), graphql() and the exchange retries all come through this
    // wrapper. resolve() is shared and cached: concurrent callers join the
    // in-flight attempt, a cached success is free, and with `cache: false`
    // the chain is asked once per REQUEST, which is that option's meaning.
    // A provider ERROR refuses the request WITH THE PROVIDER'S OWN ERROR -
    // never an unauthenticated send.
    if let e = initerr {
      throw e
    }

    // A call that passes the client's one credential itself needs nothing
    // resolved or refreshed for it.
    let own = gp(transferOf(ctx, fetchdef), "names").asNative as? [String] ?? ownNames(ctx)
    let owned = owns(own, target)
    if lone && owned {
      registerQuery(rootctx, url)
      return try inner(ctx, url, fetchdef)
    }
    try resolve()
    renew()

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the credential option; the chain-resolved value lives in feature
    // state instead (see `cred`), so the wrapper writes it here - same
    // construction, same suppression rules - and the shared options map
    // stays untouched. The token placed is the one a refusal is about.
    let token = getcred()
    let sendurl = place(own, url, fetchdef, token)
    registerQuery(rootctx, sendurl)

    // A refusal of the call's own credential is not one of an expired token.
    if nil == exchange || owned {
      return try inner(ctx, sendurl, fetchdef)
    }

    return try withrefresh(ctx, sendurl, fetchdef, inner, token)
  }

  // renew replaces a token past the life its refresh stated. A failed
  // refresh leaves the token held for the API to judge, as a failed refresh
  // on a refusal does.
  private func renew() {
    cond.lock()
    let expired = nil != renewat && Date().timeIntervalSince1970 >= renewat!
    let seen = refreshed
    cond.unlock()
    if expired {
      _ = try? refreshNow(seen)
    }
  }

  // withrefresh refreshes the token and tries the request again when the API says
  // the current one is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again. `placed` is the token the request carries: it tells a stale
  // refusal from a fresh one.
  private func withrefresh(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                           _ inner: FetcherFunc, _ placed: String) throws -> Value {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if !authon() {
      return try inner(ctx, url, fetchdef)
    }

    let x = exchange!
    var attempt = 0
    var sendurl = url
    var sent = fetchdef
    var used = placed

    while true {
      let res = try inner(ctx, sendurl, sent)

      if attempt >= x.retries || !spent(res) {
        return res
      }

      // Another request may have refreshed a token while this one was in
      // flight. Concurrent expiries share the in-flight refresh, but
      // STAGGERED ones do not - so use what is current before refreshing: a
      // second exchange for a token that is already fresh is wasted, and on
      // a provider that invalidates the previous credential on issuance it
      // breaks the first request's own retry.
      cond.lock()
      var token = cred
      let seen = refreshed
      cond.unlock()

      if "" == token || token == used {
        do {
          token = try refreshNow(seen)
        } catch {
          // The refresh failed: answer with the API's own refusal rather
          // than this one. The caller asked for data, and the refusal is
          // the more useful of the two - the exchange error is a symptom.
          return res
        }
      }

      releaseBody(res)
      // The token is renewed for the calls after this one even where its stream is spent.
      let again = resendBody(sent)
      if again.spent {
        throw bodySpent(ctx, res, nil, "repeated with the new token")
      }
      if isStreamBody(again.body) {
        sent = VMap(sent.entries)
        sent.entries["body"] = again.body
      }
      sendurl = reauth(sendurl, sent, target, token)
      used = token

      attempt += 1
    }
  }

  private func spent(_ res: Value) -> Bool {
    let (status, has) = fresStatus(res)
    if !has {
      return false
    }
    return exchange!.statuses.contains(status)
  }

  private func getcred() -> String {
    cond.lock()
    defer { cond.unlock() }
    return cred
  }

  private func heldValue(_ id: String?) -> String {
    guard let id = id else {
      return ""
    }
    cond.lock()
    defer { cond.unlock() }
    return held[id] ?? ""
  }

  // Puts what the chain resolved, and the exchange refreshed, where prepareAuth
  // placed each scheme's credential, over what the caller set under a scheme's
  // name and beside what the call passes: the token (`cred`) for the scheme it
  // goes to, each other scheme's record. The hmac feature reads a signing
  // scheme's records itself, beneath this wrapper.
  private func place(_ own: [String], _ url: String, _ fetchdef: VMap, _ cred: String) -> String {
    let signing = featureOption(rootctx, "hmac", "active") == .bool(true)
    var tokens: [(scheme: VMap, token: String)] = []
    var lacking: [VMap] = []
    for scheme in setSchemes(declaredSet(rootctx)) {
      let signs = "hmac" == gp(scheme, "kind").asString
      if (signs && signing) || owns(own, scheme) {
        continue
      }
      let refreshes = gp(scheme, "name") == gp(target, "name")
      let token = refreshes ? cred : signs ? "" : heldValue(slotId(scheme))
      if token.isEmpty {
        lacking.append(scheme)
      } else {
        tokens.append((scheme: scheme, token: token))
      }
    }

    if tokens.isEmpty || !authon() {
      return url
    }
    var sendurl = url
    for name in dropCaller(rootctx, gp(fetchdef, "headers").asMap ?? VMap(), own, lacking) {
      sendurl = SecretsFeature.requery(sendurl, name, nil)
    }
    for (scheme, token) in tokens {
      sendurl = reauth(sendurl, fetchdef, scheme, token)
    }
    return sendurl
  }

  // Whether a call passes a scheme's credential itself.
  private func owns(_ own: [String], _ scheme: VMap?) -> Bool {
    guard let scheme = scheme else {
      return false
    }
    return schemeNames(rootctx, [scheme], lone).contains { own.contains($0) }
  }

  // A scheme's credential where prepareAuth places it: a header, the query of
  // the URL sent, or the cookie. A set of one scheme takes the client's
  // auth.name and auth.prefix options; several, the scheme's own.
  private func reauth(_ url: String, _ fetchdef: VMap, _ scheme: VMap?, _ token: String) -> String {
    // The option table is FROZEN after construction (this feature never
    // writes it), so the read is safe on any thread.
    let auth = gp(scheme, "auth")
    let given = lone ? (option(rootctx, OPTION["auth.name"]).asString ?? "") : ""
    let declared = gp(auth, "name").asString ?? ""
    let name = !given.isEmpty ? given : declared.isEmpty ? "Authorization" : declared
    let prefix = (lone ? option(rootctx, OPTION["auth.prefix"]) : gp(auth, "prefix")).asString ?? ""
    let value = "basic" == gp(scheme, "kind").asString ? pair(scheme, token) : token

    let authin = gp(auth, "in").asString ?? ""
    if "query" == authin {
      return SecretsFeature.requery(url, name, value)
    }
    guard let headers = gp(fetchdef, "headers").asMap else {
      return url
    }
    if "cookie" == authin {
      setCookies(headers, sentCookies(headers, [name]) + [name + "=" + value])
    } else {
      // The header prepareAuth wrote, lower-cased. Empty prefix (raw apiKey
      // credential) must not add a leading space - prepareAuth's rule,
      // repeated here because this is the other writer.
      dropHeaders(headers, [name])
      headers.entries[name.lowercased()] = .string(prefix.isEmpty ? value : prefix + " " + value)
    }
    return url
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private func pair(_ scheme: VMap?, _ token: String) -> String {
    let pass = heldOption(rootctx, slotId(scheme, "pass")).asString ?? ""
    let pair = Data((token + ":" + pass).utf8).base64EncodedString()
    register(pair)
    return pair
  }

  // Refresh an access token by the exchange's grant, and publish it. A request
  // that needs one while a refresh runs takes that refresh, and so does one
  // that found it needed one (`seen` refreshes had ended) before it ended.
  private func refreshNow(_ seen: Int) throws -> String {
    // TEST MODE REFRESHES NOTHING. The test feature replaces the transport so no
    // request leaves the process; an exchange here would be the one HTTP
    // call it could not stop, and it would need a live token endpoint for a
    // suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer makeOptions gives a
    // required server variable, for the same reason.
    guard let client = client else {
      throw SecretsFeature.gone
    }
    if "live" != client.mode {
      let token = "test-" + exchange!.response
      cond.lock()
      cred = token
      cond.unlock()
      return token
    }

    cond.lock()
    if let b = refreshing ?? (seen < refreshed ? last : nil) {
      while !b.done {
        cond.wait()
      }
      cond.unlock()
      return try b.result()
    }
    let b = SecretsRefresh()
    refreshing = b
    cond.unlock()

    do {
      try refreshonce(b)
    } catch {
      b.err = error
    }

    cond.lock()
    if nil == b.err {
      cred = b.token
      renewat = b.renewat
      if "" != b.next && b.sent == refresh {
        refresh = b.next
      }
    }
    b.done = true
    refreshing = nil
    last = b
    refreshed += 1
    cond.broadcast()
    cond.unlock()

    return try b.result()
  }

  // One exchange, what it sent and what it was given written to `b`.
  private func refreshonce(_ b: SecretsRefresh) throws {
    let x = exchange!

    cond.lock()
    b.sent = refresh
    let (id, key) = (clientid, clientsecret)
    cond.unlock()

    // Each named by the option the caller sets it with.
    let slot = name == gp(target, "feature").asString ? gp(target, "slot").asMap : nil
    func pathOf(_ key: String, _ fallback: String) -> String {
      if let id = gp(slot, key).asString, let entry = OPTION[id] {
        return entry.path
      }
      return featurePath("secrets", fallback)
    }
    if x.client {
      for (value, asked, at) in [(id, clientnames.id, pathOf("id", "exchange.clientid")),
                                 (key, clientnames.secret, pathOf("secret", "exchange.clientsecret"))]
      where "" == value {
        throw SekretoError(
          "secrets: no client credentials: the provider chain has no '" + asked +
            "', and " + at + " is unset")
      }
    } else if "" == b.sent {
      let also = "" != secretname && secretname != refreshname ? "' or '" + secretname : ""
      throw SekretoError(
        "secrets: no refresh token: the provider chain has no '" + refreshname + also +
          "', and " + pathOf("refresh", "exchange.refresh") + " is unset")
    }

    guard nil != client else {
      throw SecretsFeature.gone
    }

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    var base = option(rootctx, OPTION["base"]).asString ?? ""
    while base.hasSuffix("/") { base = String(base.dropLast()) }
    var path = x.path
    while path.hasPrefix("/") { path = String(path.dropFirst()) }
    let url = x.url.isEmpty ? base + "/" + path : x.url

    // The body is ENCODED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or newline
    // must arrive as that literal value, not as malformed JSON.
    let body = x.client
      ? grantbody(x)
      : JSON.stringify(.map(vm((x.request, .string(b.sent)))))

    let fetchdef = VMap()
    fetchdef.entries["method"] = .string(x.method)
    fetchdef.entries["headers"] = .map(x.client
      ? vm(("content-type", .string("application/x-www-form-urlencoded")),
           ("authorization", .string("Basic " + clientpair(id, key))))
      : vm(("content-type", .string("application/json"))))
    fetchdef.entries["body"] = .string(body)
    // Never followed by the client: a redirect would carry the refresh token on.
    fetchdef.entries["redirect"] = .string("manual")
    // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
    fetchdef.entries["timeout"] = .int(30000)

    // The SDK's own transport, beneath every feature's wrapper: it holds the
    // test feature's block and the GET-only guard, and the wrapped one would
    // recurse on the first expiry.
    guard let rootctx = self.rootctx else {
      throw SecretsFeature.gone
    }
    func fetch(_ at: String) throws -> Value {
      return try fetcherUtil(rootctx, at, fetchdef)
    }

    var res = try fetch(url)

    // By option alone, and only while the exchange stays on its own origin.
    var at = url
    var hops = 0
    while x.sameOrigin, hops < SecretsFeature.redirectMax, let next = SecretsFeature.moved(url, at, res) {
      at = next
      releaseBody(res)
      res = try fetch(at)
      hops += 1
    }

    let (status, _) = fresStatus(res)
    if 200 > status || 300 <= status {
      releaseBody(res)
      throw SekretoError(
        "secrets: token exchange failed: " + String(status) + " from " + url)
    }

    var payload: Value = .noval
    let json = gp(res, "json").asNative as? NativeCall0
    if let jf = json {
      payload = jf()
    } else {
      payload = gp(res, "body")
    }

    let token = gp(payload, x.response).asString ?? ""

    if json == nil {
      releaseBody(res)
    }

    if "" == token {
      throw SekretoError(
        "secrets: token exchange returned no '" + x.response + "' field from " + url)
    }

    register(token)
    b.token = token
    b.renewat = SecretsFeature.expiry(gp(payload, "expires_in"))

    // The endpoint may refuse the token sent from now on, or revoke both.
    if !x.client, let next = SecretsFeature.reissued(x, payload) {
      register(next)
      b.next = next
    }
  }

  // The refresh token an answer gives in place of the one sent, by the name
  // that one had, else `refresh_token`. An exchange can also send a key or a
  // password, which it is asked with again whatever the answer holds.
  private static func reissued(_ x: SecretsExchange, _ payload: Value) -> String? {
    guard x.request.lowercased().contains("refresh") else {
      return nil
    }
    return [x.request, "refresh_token"]
      .filter { $0 != x.response }
      .compactMap { gp(payload, $0).asString }
      .first { !$0.isEmpty }
  }

  // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  private func clientpair(_ id: String, _ key: String) -> String {
    let joined = SecretsFeature.formPart(id) + ":" + SecretsFeature.formPart(key)
    let pair = Data(joined.utf8).base64EncodedString()
    register(pair)
    return pair
  }

  private func grantbody(_ x: SecretsExchange) -> String {
    return "grant_type=" + SecretsFeature.grantClient
      + ("" == x.scope ? "" : "&scope=" + SecretsFeature.formPart(x.scope))
  }

  // The form codec ships only with a model whose points send a form body, and
  // the grant is chosen at run time, so its serialisation is repeated here.
  private static func formPart(_ value: String) -> String {
    var out = ""
    for byte in value.utf8 {
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
        UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "*"), UInt8(ascii: "-"),
        UInt8(ascii: "."), UInt8(ascii: "_"):
        out.append(Character(UnicodeScalar(byte)))
      case UInt8(ascii: " "):
        out.append("+")
      default:
        out += String(format: "%%%02X", byte)
      }
    }
    return out
  }

  // The URL with the credential's pair in its query, as makeUrl writes one,
  // holding the token in place of the one the API refused; without a token,
  // the URL with no such pair.
  private static func requery(_ url: String, _ name: String, _ token: String?) -> String {
    let key = escurl(.string(name))
    let (bare, query, fragment) = partUrl(url)
    let pairs = query.count < 2 ? [] : query.dropFirst().components(separatedBy: "&")
    let named = { (pair: String) in key == pair.components(separatedBy: "=")[0] }
    var kept = pairs.filter { !named($0) }
    if let token = token {
      kept.insert(key + "=" + escurl(.string(token)), at: pairs.firstIndex(where: named) ?? kept.count)
    }
    return bare + (kept.isEmpty ? "" : "?" + kept.joined(separator: "&")) + fragment
  }

  // Renewed a minute early, as sekreto renews its own tokens, and never within
  // a second of the refresh. A response without expires_in sets no expiry.
  private static func expiry(_ expires: Value) -> Double? {
    var seconds = 0.0
    switch expires {
    case .int(let n): seconds = Double(n)
    case .double(let d): seconds = d
    case .string(let s): seconds = Double(s.trimmingCharacters(in: .whitespaces)) ?? 0
    default: return nil
    }
    return 0 < seconds ? Date().timeIntervalSince1970 + max(seconds - 60, 1) : nil
  }

  // Where a redirect that keeps method and body points, when that is on the
  // exchange's own origin. Any other would drop the body or leave the origin.
  private static func moved(_ url: String, _ at: String, _ res: Value) -> String? {
    let (status, _) = fresStatus(res)
    let (location, has) = fresHeader(res, "location")
    guard 307 == status || 308 == status, has, "" != location,
      let next = resolveLocation(at, location),
      let own = origin(url), own == origin(next)
    else {
      return nil
    }
    return next
  }

  private static func origin(_ url: String) -> String? {
    guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
      let host = parts.host?.lowercased()
    else {
      return nil
    }
    return "\(scheme)://\(host):\(parts.port ?? (scheme == "https" ? 443 : 80))"
  }

  // The credentials given in code, each under its record's own name: a store
  // keyed as the environment would meet two records whose names differ in `.` and `_`.
  private final class Given: Provider {
    private let given: [String: String]

    init(_ given: [String: String]) {
      self.given = given
    }

    func lookup(_ name: String) throws -> String? {
      given[name]
    }

    func describe() -> String {
      "options"
    }
  }

  // An SDK Value (a plain map from the options) as the plugin host's own
  // value model, which is what sekreto's `specof` reads. QUALIFIED, because
  // this file sees both libraries' `Value` and the SDK's own wins unqualified.
  private func pluginValue(_ v: Value) -> VoxgigPlugin.Value {
    switch v {
    case .bool(let b): return .bool(b)
    case .int(let n): return .num(Double(n))
    case .double(let d): return .num(d)
    case .string(let s): return .str(s)
    case .list(let l): return .list(l.items.map { pluginValue($0) })
    case .map(let m):
      var out: [String: VoxgigPlugin.Value] = [:]
      for (k, x) in m.entries { out[k] = pluginValue(x) }
      return .map(out)
    default: return .null
    }
  }
}
