// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The swift port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, and (for the
// reasons below) the go file's structure rather than the ts one's.
//
// The credential option the client's scheme binds keeps its meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a `memory` store named `options` - so an explicit value always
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
// the chain resolves is then a REFRESH token, which buys a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when a
// response status in `exchange.statuses` (401) says it is spent the wrapper
// buys another and retries the same request once. Concurrent purchases
// share the one in-flight exchange; test mode buys nothing and answers with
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

  // What prepareAuth was generated from: the config declares auth only
  // where it places a credential, and composes Basic where the primary or a
  // scheme the caller may choose is Basic.
  private var declared = false
  private var basic = false
  private var credin = "header"
  private var credname = "Authorization"

  private var secretname = ""
  private var cache = true
  private var sek: Sekreto?

  // Exchange state: nil config when off; the refresh credential, or the
  // client's own id and secret, the chain resolved; the single in-flight
  // purchase.
  private var exchange: SecretsExchange?
  private var refresh = ""
  private var clientid = ""
  private var clientsecret = ""

  // Anything that made construction impossible (a bad chain spec, an
  // unknown plugin kind, a providers entry that is neither a provider nor
  // a spec). Held rather than thrown - see the note at the head of this
  // file - and read by the transport gate on every request.
  private var initerr: Error?

  // `mu` guards `cred`; `cond` coordinates the shared in-flight resolution
  // and purchase (waiters block on it until the one caller doing the work
  // publishes the outcome).
  private let mu = NSLock()
  private let cond = NSCondition()
  private var resolving: SecretsCall?
  private var buying: SecretsBuy?

  // The RESOLVED credential, injected into each request at the transport
  // seam, and when a token bought is to be renewed. Guarded by `mu`; see the
  // note at the head of this file.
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
    let scope: String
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

  private final class SecretsBuy {
    var done = false
    var token = ""
    var err: Error?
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

  // The resolved credential ("" when none) - the state the transport
  // injects. Tests and callers read it HERE rather than from the options
  // map, which this feature never mutates.
  public func credential() -> String {
    return getcred()
  }

  // Every value this feature resolves or buys is a secret the SDK handles,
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

    // What prepareAuth places: the config declares auth only where it places
    // a credential, and the client's scheme gives its kind and placement.
    let scheme = authScheme(ctx)
    declared = nil != configOption(ctx, OPTION["auth"]).asMap
    basic = "basic" == gp(scheme, "kind").asString
    let authin = gpath(scheme, "auth", "in").asString ?? ""
    credin = "query" == authin || "cookie" == authin ? authin : "header"
    let authname = configOption(ctx, OPTION["auth.name"]).asString ?? ""
    credname = "" == authname ? "Authorization" : authname

    if !active {
      return
    }

    // The hmac feature signs with what this feature holds, without naming it.
    let held: () -> String = { [weak self] in self?.credential() ?? "" }
    ctx.shared?.entries["secrets"] = .nat(held)

    // The provider chain is asked for the credential by its option's id.
    secretname = foptStr(options, "name", "")
    if secretname.isEmpty {
      secretname = slotId(scheme) ?? ""
    }
    cache = foptBool(options, "cache", true)

    let xopts = foptMap(options, "exchange")
    if foptBool(xopts, "active", false) {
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

    // The explicit credential, when set, is the first store in the chain.
    //
    // WHICH option that is depends on the exchange. Without one, the secret
    // being resolved IS the credential the transport sends, so the scheme's
    // credential option is it. With one, the secret is a REFRESH token, or
    // the client's own id and secret, and the credential option means the
    // opposite thing - an access token the caller already holds - so the
    // explicit seats belong to the exchange's options, and the credential is
    // left alone to serve as the starting access token (see hold).
    var seats: [(String, String)] = [(secretname, slotOption(ctx, scheme).asString ?? "")]
    if let x = exchange {
      seats = x.client
        ? [(SecretsFeature.clientID, foptStr(xopts, "clientid", "")),
           (SecretsFeature.clientSecret, foptStr(xopts, "clientsecret", ""))]
        : [(secretname, foptStr(xopts, "refresh", ""))]
    }

    var chain: [Sekreto.ChainItem] = []
    var seated: [(String, String)] = []

    for (seat, explicit) in seats where "" != explicit {
      register(explicit)
      do {
        seated.append((try envkey(seat), explicit))
      } catch {
        initerr = initerr ?? error
      }
    }

    if !seated.isEmpty {
      chain.append(.spec(ProviderSpec(
        kind: "memory",
        name: "options",
        values: Ordered<String>(seated))))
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

  // One resolution, shared by every concurrent caller. A settled SUCCESS is
  // kept only when caching is on (`cache: false` means every resolve asks
  // the chain again); a FAILURE is always cleared, so a transient vault
  // outage never poisons the client permanently - the next operation asks
  // the chain again.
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
    do {
      try resolveonce()
    } catch {
      err = error
    }

    cond.lock()
    call.err = err
    call.done = true
    if nil != err || !cache {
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

  private func resolveonce() throws {
    guard let s = sek, authon() else {
      return
    }

    if let x = exchange, x.client {
      clientid = try secret(s, SecretsFeature.clientID)
      clientsecret = try secret(s, SecretsFeature.clientSecret)
      return try hold()
    }

    // A provider ERROR throws out of here and fails the op (via the
    // transport gate); only a MISS (nil) falls through.
    let found = try s.tryget(secretname)
    register(found)

    if nil == exchange {
      // An UNCACHED miss after an earlier hit is a revocation: the chain
      // now says no provider has the secret, so the resolved value must
      // not keep going out on the wire. (An explicit credential OPTION is
      // never lost here - it seats FIRST in the chain as a memory
      // provider, so the chain HITS while one is set and this branch is
      // unreachable.)
      setcred(found ?? "")
      return
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later purchase. A miss is not fatal here - an explicit credential
    // may already hold a usable access token, and the API is what gets to
    // say whether it does.
    refresh = found ?? ""

    try hold()
  }

  private func secret(_ s: Sekreto, _ name: String) throws -> String {
    let found = try s.tryget(name)
    register(found)
    return found ?? ""
  }

  private func hold() throws {
    var apikey = getcred()
    if "" == apikey {
      // A starting access token supplied as the OPTION: read from the
      // frozen option table (no feature ever writes it).
      apikey = slotOption(rootctx, authScheme(rootctx)).asString ?? ""
      setcred(apikey)
    }
    if "" != apikey {
      // A starting access token was supplied. Spend it: if it is stale the
      // API answers with an expiry status and the transport wrapper buys
      // another, which is the same path expiry takes anyway.
      return
    }

    _ = try buy()
  }

  // transport wraps whatever transport was current at init.
  private func transport(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                         _ inner: FetcherFunc) throws -> Value {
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
    try resolve()
    renew()

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the credential option; the chain-resolved value lives in feature
    // state instead (see `cred`), so the wrapper writes it here - same
    // construction, same suppression rules - and the shared options map
    // stays untouched.
    // A call that passes its own credential header sends that, as
    // prepareAuth leaves it, and buys nothing on its refusal.
    var sendurl = url
    let own = owns(ctx)
    let token = getcred()
    if "" != token && !own {
      sendurl = reauth(sendurl, fetchdef, token)
    }

    if nil == exchange || own {
      return try inner(ctx, sendurl, fetchdef)
    }

    return try withrefresh(ctx, sendurl, fetchdef, inner)
  }

  // The header prepareAuth writes: auth.name, or the declared name, lower-cased.
  private func headername() -> String {
    let given = option(rootctx, OPTION["auth.name"]).asString ?? ""
    return ("" == given ? credname : given).lowercased()
  }

  // prepareAuth's first exit: the call passes the credential header itself,
  // under the declared or the run-time name, in any case.
  private func owns(_ ctx: Context) -> Bool {
    guard "header" == credin else {
      return false
    }
    let named = [credname.lowercased(), headername()]
    if callArgs(ctx, "header").contains(where: { !isNil($0.val) && named.contains($0.wire.lowercased()) }) {
      return true
    }
    return (ctx.ctrl.headers?.entries ?? [:]).contains(where: { !isNil($0.value) && named.contains($0.key.lowercased()) })
  }

  // prepareAuth's other exit: a signing scheme's credential is the signature
  // the hmac feature writes on each attempt.
  private func signs() -> Bool {
    return "hmac" == gp(authScheme(rootctx), "kind").asString
  }

  // renew replaces a token past the life its purchase stated. A failed
  // purchase leaves the token held for the API to judge, as a failed purchase
  // on a refusal does.
  private func renew() {
    mu.lock()
    let expired = nil != renewat && Date().timeIntervalSince1970 >= renewat!
    mu.unlock()
    if expired {
      _ = try? buy()
    }
  }

  // withrefresh buys a token and tries the request again when the API says
  // the current one is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again.
  private func withrefresh(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                           _ inner: FetcherFunc) throws -> Value {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if !authon() {
      return try inner(ctx, url, fetchdef)
    }

    let x = exchange!
    var attempt = 0
    var sendurl = url

    while true {
      // The credential THIS attempt goes out with, captured before it
      // leaves: it is what tells a stale refusal apart from a fresh one.
      let used = getcred()

      let res = try inner(ctx, sendurl, fetchdef)

      if attempt >= x.retries || !spent(res) {
        return res
      }

      // Another request may have bought a token while this one was in
      // flight. Concurrent expiries share the in-flight purchase, but
      // STAGGERED ones do not - so spend what is current before buying: a
      // second exchange for a token that is already fresh is wasted, and on
      // a provider that invalidates the previous credential on issuance it
      // breaks the first request's own retry.
      let current = getcred()
      var token = ""

      if "" != current && current != used {
        token = current
      } else {
        do {
          token = try buy()
        } catch {
          // The purchase failed: answer with the API's own refusal rather
          // than this one. The caller asked for data, and the refusal is
          // the more useful of the two - the exchange error is a symptom.
          return res
        }
      }

      sendurl = reauth(sendurl, fetchdef, token)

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
    mu.lock()
    defer { mu.unlock() }
    return cred
  }

  private func setcred(_ value: String) {
    mu.lock()
    cred = value
    mu.unlock()
  }

  // Where prepareAuth placed the credential the API refused: a header, the
  // query of the URL sent again, or the cookie.
  private func reauth(_ url: String, _ fetchdef: VMap, _ token: String) -> String {
    if signs() {
      return url
    }

    // Auth switched off means NO credential, the same answer prepareAuth
    // gives. Reached defensively - withrefresh does not retry at all when
    // auth is off - but this is the function that writes the credential, so
    // it is where the rule has to hold. The option table is FROZEN after
    // construction (this feature never writes it), so the read is safe
    // on any thread.
    let on = authon()
    let given = option(rootctx, OPTION["auth.name"]).asString ?? ""
    let name = "" == given ? credname : given

    if "query" == credin {
      return SecretsFeature.requery(url, name, on ? token : nil)
    }

    guard let headers = gp(fetchdef, "headers").asMap else {
      return url
    }

    if "cookie" == credin {
      SecretsFeature.recookie(headers, name, on ? token : nil)
      return url
    }

    // As prepareAuth: with auth off the headers go as they are.
    guard on else {
      return url
    }

    let header = headername()

    // The credential replaces a header of either name, whatever its case, as
    // prepareAuth's does.
    let declared = credname.lowercased()
    for key in Array(headers.entries.keys) where key != header &&
      (key.lowercased() == header || key.lowercased() == declared) {
      headers.entries.removeValue(forKey: key)
    }

    let value = basic ? pair(token) : token

    let prefix = option(rootctx, OPTION["auth.prefix"]).asString ?? ""
    // Empty prefix (raw apiKey credential) must not add a leading space -
    // prepareAuth's rule, repeated here because this is the other writer.
    headers.entries[header] = .string("" == prefix ? value : prefix + " " + value)
    return url
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private func pair(_ token: String) -> String {
    let pass = slotOption(rootctx, authScheme(rootctx), "pass").asString ?? ""
    let pair = Data((token + ":" + pass).utf8).base64EncodedString()
    register(pair)
    return pair
  }

  // buy an access token with the refresh token. Concurrent callers share the
  // ONE in-flight purchase; the slot is cleared once settled, so the next
  // expiry buys a fresh token rather than replaying this result.
  private func buy() throws -> String {
    // TEST MODE BUYS NOTHING. The test feature replaces the transport so no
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
      setcred(token)
      return token
    }

    cond.lock()
    if let b = buying {
      while !b.done {
        cond.wait()
      }
      let err = b.err
      let token = b.token
      cond.unlock()
      if let e = err {
        throw e
      }
      return token
    }
    let b = SecretsBuy()
    buying = b
    cond.unlock()

    var token = ""
    var err: Error? = nil
    do {
      token = try buyonce()
    } catch {
      err = error
    }

    cond.lock()
    b.token = token
    b.err = err
    b.done = true
    buying = nil
    if nil == err {
      // Publish HERE, before the waiters wake: one writer, under the lock
      // - waiters consume the returned value.
      setcred(token)
    }
    cond.broadcast()
    cond.unlock()

    if let e = err {
      throw e
    }
    return token
  }

  private func buyonce() throws -> String {
    let x = exchange!

    if x.client {
      for (held, name, option) in [(clientid, SecretsFeature.clientID, "exchange.clientid"),
                                   (clientsecret, SecretsFeature.clientSecret, "exchange.clientsecret")]
      where "" == held {
        throw SekretoError(
          "secrets: no client credentials: the provider chain has no '" + name +
            "', and " + featurePath("secrets", option) + " is unset")
      }
    } else if "" == refresh {
      throw SekretoError(
        "secrets: no refresh token: the provider chain has no '" +
          secretname + "', and " + featurePath("secrets", "exchange.refresh") + " is unset")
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
      : JSON.stringify(.map(vm((x.request, .string(refresh)))))

    let fetchdef = VMap()
    fetchdef.entries["method"] = .string(x.method)
    fetchdef.entries["headers"] = .map(x.client
      ? vm(("content-type", .string("application/x-www-form-urlencoded")),
           ("authorization", .string("Basic " + clientpair())))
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
      res = try fetch(at)
      hops += 1
    }

    let (status, _) = fresStatus(res)
    if 200 > status || 300 <= status {
      throw SekretoError(
        "secrets: token exchange failed: " + String(status) + " from " + url)
    }

    var payload: Value = .noval
    if let jf = gp(res, "json").asNative as? NativeCall0 {
      payload = jf()
    } else {
      payload = gp(res, "body")
    }

    let token = gp(payload, x.response).asString ?? ""

    if "" == token {
      throw SekretoError(
        "secrets: token exchange returned no '" + x.response + "' field from " + url)
    }

    register(token)

    let renewal = SecretsFeature.expiry(gp(payload, "expires_in"))
    mu.lock()
    renewat = renewal
    mu.unlock()

    return token
  }

  // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  private func clientpair() -> String {
    let joined = SecretsFeature.formPart(clientid) + ":" + SecretsFeature.formPart(clientsecret)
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
    let at = url.firstIndex(of: "?")
    let pairs = at.map { url[url.index(after: $0)...].components(separatedBy: "&") } ?? []
    let named = { (pair: String) in key == pair.components(separatedBy: "=")[0] }
    var kept = pairs.filter { !named($0) }
    if let token = token {
      kept.insert(key + "=" + escurl(.string(token)), at: pairs.firstIndex(where: named) ?? kept.count)
    }
    let bare = at.map { String(url[..<$0]) } ?? url
    return kept.isEmpty ? bare : bare + "?" + kept.joined(separator: "&")
  }

  // The cookie header as prepareAuth's cookie helper writes it: the other
  // cookies kept in order, the credential's replaced, and no header when
  // none is left.
  private static func recookie(_ headers: VMap, _ name: String, _ token: String?) {
    var kept = headers.entries["cookie"]?.asString.map { cookieKeep($0, [name]) } ?? []
    if let token = token {
      kept.append(name + "=" + token)
    }
    if kept.isEmpty {
      headers.entries.removeValue(forKey: "cookie")
    } else {
      headers.entries["cookie"] = .string(kept.joined(separator: "; "))
    }
  }

  // Renewed a minute early, as sekreto renews its own tokens, and never within
  // a second of the purchase. A response without expires_in sets no expiry.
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
