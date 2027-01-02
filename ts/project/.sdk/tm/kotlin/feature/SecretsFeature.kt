package KOTLINPACKAGE.feature

import java.net.URI
import java.util.Base64
import java.util.concurrent.locks.ReentrantLock
import java.util.function.BiFunction
import java.util.function.Supplier

import kotlin.concurrent.withLock

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.feature.secrets.sekreto.Definition
import KOTLINPACKAGE.feature.secrets.sekreto.Provider
import KOTLINPACKAGE.feature.secrets.sekreto.ProviderSpec
import KOTLINPACKAGE.feature.secrets.sekreto.Refuse
import KOTLINPACKAGE.feature.secrets.sekreto.Sekreto
import KOTLINPACKAGE.feature.secrets.sekreto.SekretoError
import KOTLINPACKAGE.feature.secrets.sekreto.checkname
import KOTLINPACKAGE.feature.secrets.sekreto.specof
import KOTLINPACKAGE.feature.secrets.sekreto.Json as SekJson
import KOTLINPACKAGE.utility.bareOf
import KOTLINPACKAGE.utility.dropCaller
import KOTLINPACKAGE.utility.dropHeaders
import KOTLINPACKAGE.utility.fetcher
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Threads
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.getOnlyRefusal
import KOTLINPACKAGE.utility.ownNames
import KOTLINPACKAGE.utility.registerQuery
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.resolveLocation
import KOTLINPACKAGE.utility.schemeNames
import KOTLINPACKAGE.utility.sentCookies
import KOTLINPACKAGE.utility.setCookies
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.partUrl

// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The kotlin port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, and (for
// the reasons below) the go file's structure rather than the ts one's.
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
// WHERE THE CREDENTIAL LIVES. In feature state behind a lock, never in the
// options: they are fixed at construction, and a request runs on the caller's
// thread, so a feature that wrote the resolved value into them would race
// every concurrent operation. The credential is placed per request at the
// transport - where and as prepareAuth places it, from the same auth
// options, so the two cannot drift. This is go's structural deviation,
// adopted for a sharper version of go's own reason.
//
// WHERE RESOLUTION HAPPENS. At the TRANSPORT SEAM, not in the PreSpec hook.
// Resolution is effectively async (providers do IO) while prepareAuth is
// synchronous, and kotlin's feature hooks cannot fail an operation the way
// ts's awaited hook rejection can. More decisively, SdkClient.direct() and
// SdkClient.graphql() run NO feature hooks at all - both funnel through
// rawRequest, which calls `utility.fetcher` directly. The transport is the
// ONE seam every wire path crosses, so resolving there is what gives the
// raw paths the same credential the entity pipeline gets, and the same
// refusal when the chain is broken.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) FAILS the op: the wrapper
// throws, and both wire paths catch it in-band (SdkClient.rawRequest ->
// `ok: false` + `err`; utility/MakeRequest.makeRequest -> `response.err`).
// A broken vault never degrades into an unauthenticated request.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when a
// response status in `exchange.statuses` (401) says it is spent the wrapper
// refreshes it and retries the same request once. Concurrent refreshes
// share the one in-flight exchange; test mode refreshes nothing and answers with
// a deterministic fake token.
private const val REDIRECT_MAX = 5

private const val GRANT_CLIENT = "client_credentials"

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
private const val CLIENT_ID = "client.id"
private const val CLIENT_SECRET = "client.secret"

// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the refresh. A response without expires_in sets no expiry.
private fun expiry(expires: Any?): Long? {
  val seconds = when (expires) {
    is Number -> expires.toDouble()
    is String -> expires.trim().toDoubleOrNull() ?: 0.0
    else -> 0.0
  }
  return if (0 < seconds) System.currentTimeMillis() + (maxOf(seconds - 60, 1.0) * 1000).toLong() else null
}

// The form codec ships only with a model whose points send a form body, and
// the grant is chosen at run time, so its serialisation is repeated here.
private fun formPart(value: String): String = java.net.URLEncoder.encode(value, Charsets.UTF_8)

// The URL with the credential's pair in its query, as makeUrl writes one,
// holding the token in place of the one the API refused; without a token,
// the URL with no such pair.
private fun requery(url: String, name: String, token: String?): String {
  val key = Struct.escurl(name)
  val (base, query, fragment) = partUrl(url)
  val pairs = if (query.length < 2) listOf() else query.substring(1).split("&")
  val first = pairs.indexOfFirst { key == it.substringBefore("=") }
  val kept = pairs.filter { key != it.substringBefore("=") }.toMutableList()
  if (null != token) {
    kept.add(if (first < 0) kept.size else first, key + "=" + Struct.escurl(token))
  }
  return base + (if (kept.isEmpty()) "" else "?" + kept.joinToString("&")) + fragment
}

// The credentials given in code, each under its record's own name: a store
// keyed as the environment would meet two records whose names differ in `.` and `_`.
private class SecretsGiven(private val given: Map<String, String>) : Provider {
  override fun lookup(name: String): String? = given[name]

  override fun describe(): String = "options"
}

@Suppress("UNCHECKED_CAST")
class SecretsFeature : BaseFeature("secrets", "0.1.0", true) {

  private var client: SdkClient? = null
  private var rootctx: Context? = null

  // Every value this feature resolves or refreshes is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private fun register(value: Any?) {
    val ctx = this.client?.getRootCtx() ?: return
    ctx.utility?.cleanAdd?.invoke(ctx, value)
  }
  private var fopts: MutableMap<String, Any?>? = null

  // What prepareAuth places: the config declares auth only where it places
  // a credential, and the client's set gives each scheme's kind and placement.
  private var declared: Boolean = false
  private var target: Map<String, Any?>? = null
  private var lone: Boolean = true
  private var tokenid: String? = null

  // Each record the chain is asked for, by its option's id, in the set's
  // order; the records a scheme sends with; and what the chain held for each.
  private val names = linkedMapOf<String, String>()
  private val sends = linkedSetOf<String>()
  private val held = linkedMapOf<String, String?>()

  private var secretname: String = ""
  private var refreshname: String = ""
  private var clientnames: Pair<String, String> = CLIENT_ID to CLIENT_SECRET
  private var cache: Boolean = true
  private var sek: Sekreto? = null

  // Exchange state: null config when off; the refresh token the chain gave
  // last and the one to send, which an exchange can replace, or the client's
  // own id and secret, each guarded by `lock`.
  private var exchange: SecretsExchange? = null
  private var stored: String = ""
  private var refresh: String = ""
  private var clientid: String = ""
  private var clientsecret: String = ""

  // Anything that made construction impossible (a bad chain spec, an
  // unknown plugin kind). Held rather than thrown, because init cannot fail
  // the constructor the way ts's throwing init does - the transport gate
  // refuses to send instead, which keeps a misconfigured chain fail-closed
  // rather than silently unauthenticated.
  private var initerr: RuntimeException? = null

  private val lock = ReentrantLock()
  private val settled = lock.newCondition()
  private val ended = lock.newCondition()
  private var resolving: SecretsCall? = null
  private var refreshing: SecretsRefresh? = null

  // How many refreshes have ended, and the last of them: a request that found
  // it needed a token before a refresh ended takes that refresh's result.
  private var refreshed: Int = 0
  private var last: SecretsRefresh? = null

  // The RESOLVED credential, injected into each request at the transport
  // seam, and when a token refreshed is to be renewed. Guarded by `lock`; see
  // the note at the head of this file.
  private var cred: String = ""
  private var renewat: Long? = null

  // Normalised exchange config: null when off, so every later decision is a
  // null check rather than a repeated `true == ...active`.
  private class SecretsExchange(
    val client: Boolean,
    val path: String,
    val url: String,
    val method: String,
    val request: String,
    val response: String,
    var scope: String,
    val statuses: List<Int>,
    val retries: Int,
    val redirect: String,
  )

  // One shared in-flight resolution: late arrivals wait on `done` and read
  // `err`. What they wait for runs apart, as a refresh does: on a worker of
  // the common pool, another call could run on top of it, and wait.
  private class SecretsCall {
    var done: Boolean = false
    var err: RuntimeException? = null
  }

  // One refresh: its result, and with a token its renewal time, the refresh
  // token it sent and, where the endpoint gave one, the one to send next.
  private class SecretsRefresh {
    var done: Boolean = false
    var token: String = ""
    var err: RuntimeException? = null
    var renewat: Long? = null
    var sent: String = ""
    var next: String? = null
  }

  // The LIVE Sekreto instance, for callers who want arbitrary secrets or
  // redaction:
  //
  //   client.secretsFeature()?.sekreto()?.get("db.password")
  //   client.secretsFeature()?.sekreto()?.redact(logline)
  //
  // Never a clone: sekreto holds provider state (caches, vault leases) that
  // has to stay live to be worth anything.
  fun sekreto(): Sekreto? = this.sek

  // What the chain resolved for a record, or the token the exchange holds
  // ("" when none) - the state the transport injects. Tests and callers read
  // it HERE rather than from the options map, which this feature never mutates.
  fun credential(id: String? = null): String =
    if (id == null || id == this.tokenid) getcred() else this.lock.withLock { this.held[id] ?: "" }

  // Sync by feature contract: build the chain, never look anything up here.
  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.rootctx = ctx
    this.fopts = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    // What prepareAuth places, with auth on or off. A refreshed token goes to
    // the scheme that refreshes its token, else to the set's first that sends a credential.
    val schemes = Option.setSchemes(Option.declaredSet(ctx))
    val target = schemes.firstOrNull { this.name == it["feature"] } ?: schemes.firstOrNull { "hmac" != it["kind"] }
    this.target = target
    this.lone = 1 == schemes.size
    this.declared = Option.configOption(ctx, Option.OPTION["auth"]) is Map<*, *>
    this.tokenid = Option.slotId(target)

    if (!this.active) {
      return
    }
    ctx.client?.secrets = { id -> credential(id) }

    // The provider chain is asked for each credential by its option's id, or
    // for the one of a set of one scheme by the name the caller gives.
    val named = FeatureOptions.foptStr(options, "name", "")
    fun nameOf(scheme: Map<String, Any?>, id: String): String =
      if (this.lone && "" != named && id == Option.slotId(scheme)) named else id
    val tokenid = this.tokenid
    this.secretname = if (target == null || tokenid == null) named else nameOf(target, tokenid)
    // A refresh token is asked for by its record's id, else the credential's name.
    val refreshid = if (this.name == target?.get("feature"))
      (target["slot"] as? Map<*, *>)?.get("refresh") as? String else null
    this.refreshname = if (refreshid == null) this.secretname else if (this.lone && "" != named) named else refreshid
    this.cache = FeatureOptions.foptBool(options, "cache", true)

    // A set with no scheme to place a refreshed token refreshes none.
    val xopts = FeatureOptions.foptMap(options, "exchange")
    if (null != target && FeatureOptions.foptBool(xopts, "active", false)) {
      val statuses = mutableListOf<Int>()
      for (s in (FeatureOptions.foptList(xopts, "statuses") ?: mutableListOf())) {
        if (s is Number) {
          statuses.add(s.toInt())
        }
      }
      if (statuses.isEmpty()) {
        statuses.add(401)
      }
      this.exchange = SecretsExchange(
        client = GRANT_CLIENT == FeatureOptions.foptStr(xopts, "grant", "refresh_token"),
        path = FeatureOptions.foptStr(xopts, "path", "auth/token"),
        url = FeatureOptions.foptStr(xopts, "url", ""),
        method = FeatureOptions.foptStr(xopts, "method", "POST"),
        request = FeatureOptions.foptStr(xopts, "request", "refresh_token"),
        response = FeatureOptions.foptStr(xopts, "response", "access_token"),
        scope = FeatureOptions.foptStr(xopts, "scope", ""),
        statuses = statuses,
        retries = FeatureOptions.foptInt(xopts, "retries", 1),
        redirect = if ("same-origin" == FeatureOptions.foptStr(xopts, "redirect", "refuse"))
          "same-origin" else "refuse",
      )
    }

    // The explicit credentials, where set, are the first store in the chain.
    //
    // A scheme that refreshes its token is asked for that token alone, and with
    // the exchange on, the chain holds what refreshes it instead: a REFRESH token,
    // or the client's own id and secret. The credential option then means the
    // opposite thing - an access token the caller already holds - and is left
    // alone to serve as the starting access token (see hold).
    val x = this.exchange
    val providers = mutableListOf<Any?>()
    val seated = linkedMapOf<String, String>()

    fun give(seat: String, explicit: Any?) {
      if (explicit !is String || "" == explicit) {
        return
      }
      register(explicit)
      if ("" == seat) {
        return
      }
      try {
        seated[checkname(seat)] = explicit
      } catch (err: RuntimeException) {
        this.initerr = this.initerr ?: err
      }
    }
    fun value(id: String?): Any? = if (id == null) null else Option.option(ctx, Option.OPTION[id])

    for (scheme in schemes) {
      if (x != null && scheme === target) {
        continue
      }
      val ids = if (this.name == scheme["feature"]) listOf(Option.slotId(scheme))
        else (scheme["slot"] as? Map<*, *>)?.values?.toList() ?: listOf()
      for (id in ids) {
        if (id !is String || this.names.containsKey(id)) {
          continue
        }
        this.names[id] = nameOf(scheme, id)
        give(nameOf(scheme, id), value(id))
        if (id == Option.slotId(scheme)) {
          this.sends.add(id)
        }
      }
    }

    // The exchange reads the records of the scheme it refreshes for, where the
    // set has one, else the feature's own options.
    val slot = if (this.name == target?.get("feature")) target["slot"] as? Map<*, *> else null
    fun slotOf(key: String): String? = slot?.get(key) as? String
    if (x != null && x.client) {
      this.clientnames = (slotOf("id") ?: CLIENT_ID) to (slotOf("secret") ?: CLIENT_SECRET)
      give(this.clientnames.first,
        if (slotOf("id") != null) value(slotOf("id")) else FeatureOptions.foptStr(xopts, "clientid", ""))
      give(this.clientnames.second,
        if (slotOf("secret") != null) value(slotOf("secret")) else FeatureOptions.foptStr(xopts, "clientsecret", ""))
      if (slotOf("scope") != null) {
        x.scope = value(slotOf("scope")) as? String ?: ""
      }
    } else if (x != null) {
      give(this.refreshname,
        if (slotOf("refresh") != null) value(slotOf("refresh")) else FeatureOptions.foptStr(xopts, "refresh", ""))
    }

    if (seated.isNotEmpty()) {
      providers.add(SecretsGiven(seated))
    }

    for (p in (FeatureOptions.foptList(options, "providers") ?: mutableListOf())) {
      when (p) {
        // A live provider, or a declarative spec, joins the chain as it is:
        // the vendored Sekreto constructor takes both.
        is Provider -> providers.add(p)
        is ProviderSpec -> providers.add(p)
        is Map<*, *> -> {
          try {
            providers.add(specof(p as Map<String, Any?>))
          } catch (err: RuntimeException) {
            this.initerr = err
          }
        }
        // ANYTHING ELSE goes through to the constructor as well - a bare
        // kind name ("hashicorp"), a null, a number. Sekreto refuses it with
        // ITS OWN message ("not a provider or a provider spec"), which lands
        // in `initerr` below and closes the transport gate. This is ts's
        // shape: every entry is pushed through. A `when` without this arm
        // silently DROPPED the entry, which SHORTENED the chain instead of
        // failing it - a misconfigured providers list then sent ordinary
        // unauthenticated requests, the exact fail-open the gate exists to
        // prevent, and the one input the constructor was written to refuse
        // was the one it never saw.
        else -> providers.add(p)
      }
    }

    // The plugin DEFINITIONS the model selected for this feature, emitted by
    // Config generically from the catalogue's active `plugin.def` entries.
    // Upstream sekreto's contract since the registry was retired: a kind not
    // passed in `plugins` is unknown to that Sekreto, so the model's choice
    // of plugin groups IS the SDK's provider vocabulary.
    val plugs = mutableListOf<Definition>()
    for (d in Config.featurePlugins(this.name)) {
      if (d is Map<*, *>) {
        plugs.add(d as Definition)
      }
    }

    try {
      // A vault provider's own requests meet the GET-only guard too.
      this.sek = Sekreto(
        providers = providers,
        plugins = plugs,
        docache = this.cache,
        refuse = Refuse { method, url -> getOnlyRefusal(url, method) },
      )
    } catch (err: RuntimeException) {
      this.initerr = err
    }

    // Wrap the transport WHENEVER the feature is active - including when
    // construction failed above. The fail-closed gate needs the seam on
    // every request, and the exchange (when on) additionally needs to SEE
    // responses: a spent token is only ever discovered from one, and this
    // is the one place a response can be seen and the request tried again.
    val inner: FetcherFn = ctx.utility!!.fetcher
    ctx.utility!!.fetcher = { ctx2, url, fetchdef -> transport(ctx2, url, fetchdef, inner) }
  }

  // One resolution, shared by every concurrent caller. A settled HIT is
  // kept only when caching is on (`cache: false` means every resolve asks
  // the chain again); a FAILURE is always cleared, so a transient vault
  // outage never poisons the client permanently - the next operation asks
  // the chain again.
  //
  // A MISS is cleared too, however caching is set. That rule is sekreto's,
  // not this feature's: `A miss is never cached: the next read asks again`,
  // in sekreto's own source. Keeping a settled miss here would override
  // that from the layer above, and a secret provisioned after startup - a
  // mounted file, a policy granted a minute late - would never be picked up
  // for the life of the client. `cache` is about caching a HIT; it was
  // never a promise to keep saying no.
  fun resolve() {
    val ie = this.initerr
    if (null != ie) {
      throw ie
    }

    var mine: SecretsCall? = null
    var waited: SecretsCall? = null

    this.lock.withLock {
      val cur = this.resolving
      if (null != cur) {
        waited = cur
      } else {
        val call = SecretsCall()
        this.resolving = call
        mine = call
      }
    }

    val join = waited
    if (null != join) {
      this.lock.withLock {
        while (!join.done) {
          this.settled.await()
        }
      }
      val jerr = join.err
      if (null != jerr) {
        throw jerr
      }
      return
    }

    val call = mine!!
    var err: RuntimeException? = null
    var hit = false
    try {
      hit = Threads.apart { resolveonce() }
    } catch (e: RuntimeException) {
      err = e
    } catch (e: Exception) {
      // A provider written in Java may throw a checked exception; the wire
      // paths only catch RuntimeException, so normalise it here rather than
      // letting it escape the operation uncaught.
      err = SekretoError("secrets: " + (e.message ?: e.toString()))
    } catch (e: Throwable) {
      // An Error ends the resolution too, or its waiters would wait forever.
      err = SekretoError("secrets: the resolution ended without a result")
      throw e
    } finally {
      this.lock.withLock {
        call.err = err
        call.done = true
        if (null != err || !this.cache || !hit) {
          this.resolving = null
        }
        this.settled.signalAll()
      }
    }

    if (null != err) {
      throw err
    }
  }

  // prepareAuth's decision: auth the config declares, not switched off by the caller.
  private fun authon(): Boolean =
    this.declared && false != Option.option(this.rootctx, Option.OPTION["auth.active"])

  // Resolve once, reporting whether a credential came out of it. That
  // boolean is the whole of what resolve() needs to tell a cacheable HIT
  // from a miss it must not keep.
  private fun resolveonce(): Boolean {
    val s = this.sek ?: return false
    if (!authon()) {
      return false
    }

    // A miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit. A provider ERROR throws
    // out of here and fails the op (via the transport gate); only a MISS
    // (null) falls through.
    var hit = true
    val found = linkedMapOf<String, String?>()
    for ((id, name) in this.names) {
      found[id] = s.tryget(name)
      register(found[id])
      if (id in this.sends && null == found[id]) {
        hit = false
      }
    }
    this.lock.withLock { this.held.putAll(found) }

    if (true == this.exchange?.client) {
      val foundid = secret(s, this.clientnames.first)
      val foundsecret = secret(s, this.clientnames.second)
      this.lock.withLock {
        this.clientid = foundid
        this.clientsecret = foundsecret
      }
      return hold() && hit
    }

    if (null == this.exchange) {
      this.lock.withLock {
        // An UNCACHED miss after an earlier hit is a revocation: the chain
        // now says no provider has the secret, so the resolved value must
        // not keep going out on the wire. (An explicit credential OPTION is
        // never lost here - it seats FIRST in the chain as the `options`
        // provider, so the chain HITS while one is set.)
        this.cred = this.tokenid?.let { this.held[it] } ?: ""
      }
      return hit
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later refresh, asked for by its record's id and then by the
    // credential's name. A miss is not fatal here - the credential the caller
    // set may already be a usable access token, and the API is what gets to
    // say whether it does. A chain that answers as before leaves the token an
    // exchange gave in place of this one.
    var refresh = s.tryget(this.refreshname)
    if (null == refresh && "" != this.secretname && this.secretname != this.refreshname) {
      refresh = s.tryget(this.secretname)
    }
    register(refresh)
    val stored = refresh ?: ""
    this.lock.withLock {
      if (stored != this.stored) {
        this.stored = stored
        this.refresh = stored
      }
    }

    return hold() && hit
  }

  private fun secret(s: Sekreto, name: String): String {
    val found = s.tryget(name)
    register(found)
    return found ?: ""
  }

  private fun hold(): Boolean {
    // A starting access token supplied as the OPTION.
    val given = this.tokenid?.let { Option.option(this.rootctx, Option.OPTION[it]) }
    val seen = this.lock.withLock {
      if ("" == this.cred && given is String) {
        this.cred = given
      }
      if ("" != this.cred) {
        // A token is held. Spend it: if it is stale the API answers with an
        // expiry status and the transport wrapper refreshes it, which is the
        // same path expiry takes anyway.
        return true
      }
      this.refreshed
    }

    refreshNow(seen)

    return true
  }

  // transport wraps whatever transport was current at init.
  private fun transport(
    ctx: Context,
    url: String,
    fetchdef: MutableMap<String, Any?>,
    inner: FetcherFn,
  ): Any? {
    // A bare request carries nothing of the client's: no credential is
    // resolved, placed or refreshed for it.
    if (null != bareOf(ctx, url, fetchdef)) {
      return inner(ctx, url, fetchdef)
    }

    // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
    // direct(), graphql() and the exchange retries all come through this
    // wrapper. resolve() is shared and cached: concurrent callers join the
    // in-flight attempt, a cached success is free, and with `cache: false`
    // the chain is asked once per REQUEST, which is that option's meaning.
    // A provider ERROR refuses the request WITH THE PROVIDER'S OWN ERROR -
    // never an unauthenticated send.
    val ie = this.initerr
    if (null != ie) {
      throw ie
    }

    // A call that passes the client's one credential itself needs nothing
    // resolved or refreshed for it.
    val own = ownNames(ctx)
    val owned = owns(own, this.target)
    if (this.lone && owned) {
      registerQuery(this.rootctx!!, url)
      return inner(ctx, url, fetchdef)
    }
    resolve()
    renew()

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the credential option; the chain-resolved value lives in feature
    // state instead (see `cred`), so the wrapper writes it here - same
    // construction, same suppression rules - and the shared options map
    // stays untouched.
    val token = getcred()
    val sendurl = place(own, url, fetchdef, token)
    registerQuery(this.rootctx!!, sendurl)

    // A refusal of the call's own credential is not one of an expired token.
    if (null == this.exchange || owned) {
      return inner(ctx, sendurl, fetchdef)
    }

    return withrefresh(ctx, sendurl, fetchdef, inner, token)
  }

  // renew replaces a token past the life its refresh stated. A failed
  // refresh leaves the token held for the API to judge, as a failed refresh
  // on a refusal does.
  private fun renew() {
    val (at, seen) = this.lock.withLock { this.renewat to this.refreshed }
    if (null != at && System.currentTimeMillis() >= at) {
      try {
        refreshNow(seen)
      } catch (_: RuntimeException) {
      }
    }
  }

  // withrefresh refreshes the token and tries the request again when the API says
  // the current one is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again.
  //
  // `placed` is the token the request carries, which is what tells a stale
  // refusal apart from a fresh one.
  private fun withrefresh(
    ctx: Context,
    url: String,
    fetchdef: MutableMap<String, Any?>,
    inner: FetcherFn,
    placed: String,
  ): Any? {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!authon()) {
      return inner(ctx, url, fetchdef)
    }

    val x = this.exchange!!
    var attempt = 0
    var sendurl = url
    var sent = fetchdef
    var used = placed

    while (true) {
      val res = inner(ctx, sendurl, sent)

      if (attempt >= x.retries || !spent(res)) {
        return res
      }

      // Another request may have refreshed a token since this one's was placed:
      // use what is current before refreshing. A second exchange for a token
      // that is already fresh is wasted, and on a provider that invalidates
      // the previous credential on issuance it breaks the first request's
      // own retry.
      val (current, seen) = this.lock.withLock { this.cred to this.refreshed }
      val token: String

      if ("" != current && current != used) {
        token = current
      } else {
        try {
          token = refreshNow(seen)
        } catch (err: RuntimeException) {
          // The refresh failed: answer with the API's own refusal rather
          // than this one. The caller asked for data, and the refusal is
          // the more useful of the two - the exchange error is a symptom.
          return res
        }
      }

      release(res)
      // The token is renewed for the calls after this one even where its stream is spent.
      val body = Transfer.resendBody(sent)
        ?: throw Transfer.bodySpent(ctx, res, null, "repeated with the new token")
      if (body[0] != null) {
        sent = LinkedHashMap(sent)
        sent["body"] = body[0]
      }
      sendurl = reauth(sendurl, sent, this.target, token)
      used = token

      attempt++
    }
  }

  private fun spent(res: Any?): Boolean {
    val status = FeatureOptions.fresStatus(res)
    if (status < 0) {
      return false
    }
    return this.exchange!!.statuses.contains(status)
  }

  private fun getcred(): String {
    return this.lock.withLock { this.cred }
  }

  // Puts what the chain resolved, and the exchange refreshed, where prepareAuth
  // placed each scheme's credential, over what the caller set under a scheme's
  // name and beside what the call passes: `cred` for the scheme it goes to,
  // each other scheme's record. The hmac feature reads a signing scheme's
  // records itself, beneath this wrapper.
  private fun place(own: List<String>, url: String, fetchdef: MutableMap<String, Any?>, cred: String): String {
    val signing = true == Option.featureOption(this.rootctx, "hmac", "active")
    val tokens = mutableListOf<Pair<Map<String, Any?>, String>>()
    val lacking = mutableListOf<Map<String, Any?>>()
    for (scheme in Option.setSchemes(Option.declaredSet(this.rootctx))) {
      val signs = "hmac" == scheme["kind"]
      if ((signs && signing) || owns(own, scheme)) {
        continue
      }
      val token = if (scheme["name"] == this.target?.get("name")) cred
        else if (signs) ""
        else Option.slotId(scheme)?.let { id -> this.lock.withLock { this.held[id] } } ?: ""
      if ("" == token) lacking.add(scheme) else tokens.add(scheme to token)
    }

    if (tokens.isEmpty() || !authon()) {
      return url
    }
    var sendurl = url
    for (name in dropCaller(this.rootctx, Helpers.toMapAny(fetchdef["headers"]) ?: linkedMapOf(), own, lacking)) {
      sendurl = requery(sendurl, name, null)
    }
    for ((scheme, token) in tokens) {
      sendurl = reauth(sendurl, fetchdef, scheme, token)
    }
    return sendurl
  }

  // Whether a call passes a scheme's credential itself.
  private fun owns(own: List<String>, scheme: Map<String, Any?>?): Boolean =
    scheme != null && schemeNames(this.rootctx, listOf(scheme), this.lone).any { it in own }

  // A scheme's credential where prepareAuth places it: a header, the query of
  // the URL sent, or the cookie. A set of one scheme takes the client's
  // auth.name and auth.prefix options; several, the scheme's own.
  private fun reauth(url: String, fetchdef: MutableMap<String, Any?>, scheme: Map<String, Any?>?,
    token: String): String {
    val auth = scheme?.get("auth") as? Map<*, *>
    val given = if (this.lone) Option.option(this.rootctx, Option.OPTION["auth.name"]) else null
    val name = listOf(given, auth?.get("name")).filterIsInstance<String>().firstOrNull { "" != it } ?: "Authorization"
    val prefix = (if (this.lone) Option.option(this.rootctx, Option.OPTION["auth.prefix"]) else auth?.get("prefix"))
      as? String ?: ""
    val value = if ("basic" == scheme?.get("kind")) pair(scheme, token) else token

    val where = auth?.get("in")
    if ("query" == where) {
      return requery(url, name, value)
    }
    val headers = Helpers.toMapAny(fetchdef["headers"]) ?: return url
    if ("cookie" == where) {
      setCookies(headers, sentCookies(headers, listOf(name)) + "$name=$value")
    } else {
      // The header prepareAuth wrote, lower-cased.
      dropHeaders(headers, listOf(name))
      headers[name.lowercase()] = if ("" != prefix) "$prefix $value" else value
    }
    return url
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private fun pair(scheme: Map<String, Any?>, token: String): String {
    val pass = Option.heldOption(this.rootctx, Option.slotId(scheme, "pass")) as? String ?: ""
    val pair = Base64.getEncoder().encodeToString("$token:$pass".toByteArray(Charsets.UTF_8))
    register(pair)
    return pair
  }

  // refresh an access token with the refresh token, one refresh at a time. A
  // request that needs a token while a refresh runs takes its token or its
  // error, and so does one that found it needed a token (when `seen`
  // refreshes had ended) before a refresh ended.
  private fun refreshNow(seen: Int): String {
    // TEST MODE REFRESHES NOTHING. The test feature replaces the transport so no
    // request leaves the process; an exchange here would be the one HTTP
    // call it could not stop, and it would need a live token endpoint for a
    // suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer makeOptions gives a
    // required server variable, for the same reason.
    if ("live" != this.client!!.mode) {
      val token = "test-" + this.exchange!!.response
      register(token)
      this.lock.withLock { this.cred = token }
      return token
    }

    var mine: SecretsRefresh? = null
    var waited: SecretsRefresh? = null

    this.lock.withLock {
      val cur = this.refreshing
      if (null != cur) {
        waited = cur
      } else if (this.refreshed != seen) {
        waited = this.last
      } else {
        val b = SecretsRefresh()
        this.refreshing = b
        mine = b
      }
    }

    val join = waited
    if (null != join) {
      this.lock.withLock {
        while (!join.done) {
          this.ended.await()
        }
      }
      val jerr = join.err
      if (null != jerr) {
        throw jerr
      }
      return join.token
    }

    val b = mine!!
    var err: RuntimeException? = null
    try {
      Threads.apart { refreshonce(b) }
    } catch (e: RuntimeException) {
      err = e
    } catch (e: Exception) {
      err = SekretoError("secrets: " + (e.message ?: e.toString()))
    } catch (e: Throwable) {
      // An Error ends the refresh too, or its waiters would wait forever.
      err = SekretoError("secrets: the token refresh ended without a result")
      throw e
    } finally {
      this.lock.withLock {
        b.err = err
        b.done = true
        this.refreshing = null
        this.last = b
        this.refreshed++
        if (null == err) {
          this.cred = b.token
          this.renewat = b.renewat
          // Not in place of one the store gave since the exchange began.
          val next = b.next
          if (null != next && b.sent == this.refresh) {
            this.refresh = next
          }
        }
        this.ended.signalAll()
      }
    }

    if (null != err) {
      throw err
    }
    return b.token
  }

  // Where a 307 or 308 points, when that is on the exchange's own origin. Any
  // other redirect would drop the body or leave the origin.
  private fun moved(url: String, at: String, res: Any?): String? {
    val status = FeatureOptions.fresStatus(res)
    if (307 != status && 308 != status) {
      return null
    }
    val location = FeatureOptions.fresHeader(res, "location")
    if ("" == location) {
      return null
    }
    return try {
      val next = resolveLocation(URI.create(at), location)
      val origin = originOf(next)
      if (null != origin && origin == originOf(URI.create(url))) next.toString() else null
    } catch (e: RuntimeException) {
      null
    }
  }

  private fun originOf(uri: URI): String? {
    val scheme = uri.scheme?.lowercase() ?: return null
    val host = uri.host?.lowercase() ?: return null
    val port = if (uri.port < 0) (if ("https" == scheme) 443 else 80) else uri.port
    return scheme + "://" + host + ":" + port
  }

  private fun refreshonce(b: SecretsRefresh) {
    val x = this.exchange!!
    val (refresh, clientid, clientsecret) =
      this.lock.withLock { Triple(this.refresh, this.clientid, this.clientsecret) }

    // Each named by the option the caller sets it with.
    val slot = if (this.name == this.target?.get("feature")) this.target?.get("slot") as? Map<*, *> else null
    fun pathOf(key: String, fallback: String): String =
      (slot?.get(key) as? String)?.let { Option.OPTION[it]?.path } ?: Option.featurePath("secrets", fallback)
    if (x.client) {
      for ((held, name, at) in listOf(
        Triple(clientid, this.clientnames.first, pathOf("id", "exchange.clientid")),
        Triple(clientsecret, this.clientnames.second, pathOf("secret", "exchange.clientsecret")),
      )) {
        if ("" == held) {
          throw SekretoError(
            "secrets: no client credentials: the provider chain has no '" + name +
              "', and " + at + " is unset")
        }
      }
    } else if ("" == refresh) {
      throw SekretoError(
        "secrets: no refresh token: the provider chain has no '" + this.refreshname +
          (if ("" != this.secretname && this.secretname != this.refreshname) "' or '" + this.secretname else "") +
          "', and " + pathOf("refresh", "exchange.refresh") + " is unset")
    }

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    val baseraw = Option.option(this.rootctx, Option.OPTION["base"])
    val base = (if (baseraw is String) baseraw else "").trimEnd('/')
    val url = if ("" != x.url) x.url else base + "/" + x.path.trimStart('/')

    // The body is MARSHALLED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or newline
    // must arrive as that literal value, not as malformed JSON.
    val body = if (x.client) {
      grantbody(x)
    } else {
      SekJson.stringify(SekJson.obj(x.request to SekJson.str(refresh)))
    }

    val fetchdef = linkedMapOf<String, Any?>(
      "method" to x.method,
      "headers" to if (x.client) {
        linkedMapOf<String, Any?>(
          "content-type" to "application/x-www-form-urlencoded",
          "authorization" to "Basic " + clientpair(clientid, clientsecret),
        )
      } else {
        linkedMapOf<String, Any?>("content-type" to "application/json")
      },
      "body" to body,
      // Never followed by the client: a redirect would carry the refresh token on.
      "redirect" to "manual",
      // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
      "timeout" to 30000,
    )

    // The SDK's own transport, beneath every feature's wrapper: it holds the
    // test feature's block and the GET-only guard, and the wrapped one would
    // recurse on the first expiry.
    val rctx = this.rootctx!!
    val ask = { at: String -> fetcher(rctx, at, fetchdef) }

    var res: Any? = ask(url)

    // By option alone, and only while the exchange stays on its own origin.
    var at = url
    var hops = 0
    while ("same-origin" == x.redirect && hops < REDIRECT_MAX) {
      at = moved(url, at, res) ?: break
      release(res)
      res = ask(at)
      hops++
    }

    val status = FeatureOptions.fresStatus(res)
    if (200 > status || 300 <= status) {
      release(res)
      throw SekretoError(
        "secrets: token exchange failed: " + status + " from " + url)
    }

    val resmap = Helpers.toMapAny(res)
    var payload: Any? = null
    val jf = resmap?.get("json")
    if (resmap != null) {
      payload = if (jf is Supplier<*>) (jf as Supplier<Any?>).get() else resmap["body"]
    }

    val token = Struct.getprop(payload, x.response, null)

    if (jf !is Supplier<*>) {
      release(res)
    }

    if (token !is String || "" == token) {
      throw SekretoError(
        "secrets: token exchange returned no '" + x.response + "' field from " + url)
    }

    register(token)
    b.token = token
    b.renewat = expiry(Struct.getprop(payload, "expires_in", null))

    // The endpoint may refuse the token sent from now on, or revoke both.
    b.sent = refresh
    b.next = if (x.client) null else reissued(x, payload)
    register(b.next)
  }

  // The refresh token an answer gives in place of the one sent, by the name
  // that one had, else `refresh_token`. An exchange can also send a key or a
  // password, which it is asked with again whatever the answer holds.
  private fun reissued(x: SecretsExchange, payload: Any?): String? =
    if (!x.request.lowercase().contains("refresh")) null
    else listOf(x.request, "refresh_token").filter { it != x.response }
      .firstNotNullOfOrNull { (Struct.getprop(payload, it, null) as? String)?.ifEmpty { null } }

  // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  private fun clientpair(clientid: String, clientsecret: String): String {
    val joined = formPart(clientid) + ":" + formPart(clientsecret)
    val pair = Base64.getEncoder().encodeToString(joined.toByteArray(Charsets.UTF_8))
    register(pair)
    return pair
  }

  private fun grantbody(x: SecretsExchange): String =
    "grant_type=" + GRANT_CLIENT + (if ("" == x.scope) "" else "&scope=" + formPart(x.scope))
}
