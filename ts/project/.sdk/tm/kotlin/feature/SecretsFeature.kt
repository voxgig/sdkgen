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
import KOTLINPACKAGE.feature.secrets.sekreto.envkey
import KOTLINPACKAGE.feature.secrets.sekreto.specof
import KOTLINPACKAGE.feature.secrets.sekreto.Json as SekJson
import KOTLINPACKAGE.utility.cookieKeep
import KOTLINPACKAGE.utility.fetcher
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.callArgs
import KOTLINPACKAGE.utility.getOnlyRefusal
import KOTLINPACKAGE.utility.resolveLocation
import KOTLINPACKAGE.utility.struct.Struct

// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The kotlin port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, and (for
// the reasons below) the go file's structure rather than the ts one's.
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
// the chain resolves is then a REFRESH token, which buys a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when a
// response status in `exchange.statuses` (401) says it is spent the wrapper
// buys another and retries the same request once. Concurrent purchases
// share the one in-flight exchange; test mode buys nothing and answers with
// a deterministic fake token.
private const val REDIRECT_MAX = 5

private const val GRANT_CLIENT = "client_credentials"

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
private const val CLIENT_ID = "client.id"
private const val CLIENT_SECRET = "client.secret"

// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the purchase. A response without expires_in sets no expiry.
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
  val at = url.indexOf('?')
  val pairs = if (at < 0) listOf<String>() else url.substring(at + 1).split("&")
  val first = pairs.indexOfFirst { key == it.substringBefore("=") }
  val kept = pairs.filter { key != it.substringBefore("=") }.toMutableList()
  if (null != token) {
    kept.add(if (first < 0) kept.size else first, key + "=" + Struct.escurl(token))
  }
  val bare = if (at < 0) url else url.substring(0, at)
  return if (kept.isEmpty()) bare else bare + "?" + kept.joinToString("&")
}

// The cookie header as prepareAuth's cookie helper writes it: the other
// cookies kept in order, the credential's replaced, and no header when
// none is left.
private fun recookie(headers: MutableMap<String, Any?>, name: String, token: String?) {
  val existing = headers["cookie"]
  val kept = if (existing is String) cookieKeep(existing, listOf(name)) else mutableListOf<String>()
  if (null != token) {
    kept.add("$name=$token")
  }
  if (kept.isEmpty()) {
    headers.remove("cookie")
  } else {
    headers["cookie"] = kept.joinToString("; ")
  }
}

@Suppress("UNCHECKED_CAST")
class SecretsFeature : BaseFeature("secrets", "0.1.0", true) {

  private var client: SdkClient? = null
  private var rootctx: Context? = null

  // Every value this feature resolves or buys is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private fun register(value: Any?) {
    val ctx = this.client?.getRootCtx() ?: return
    ctx.utility?.cleanAdd?.invoke(ctx, value)
  }
  private var fopts: MutableMap<String, Any?>? = null

  // What prepareAuth was generated from: the config declares auth only
  // where it places a credential, and composes Basic where the primary or a
  // scheme the caller may choose is Basic.
  private var declared: Boolean = false
  private var basic: Boolean = false
  private var where: String = "header"
  private var credname: String = "Authorization"

  private var secretname: String = ""
  private var cache: Boolean = true
  private var sek: Sekreto? = null

  // Exchange state: null config when off; the refresh credential, or the
  // client's own id and secret, the chain resolved; the single in-flight
  // purchase.
  private var exchange: SecretsExchange? = null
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
  private val purchased = lock.newCondition()
  private var resolving: SecretsCall? = null
  private var buying: SecretsBuy? = null

  // The RESOLVED credential, injected into each request at the transport
  // seam, and when a token bought is to be renewed. Guarded by `lock`; see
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
    val scope: String,
    val statuses: List<Int>,
    val retries: Int,
    val redirect: String,
  )

  // One shared in-flight resolution: late arrivals wait on `done` and read
  // `err`.
  private class SecretsCall {
    var done: Boolean = false
    var err: RuntimeException? = null
  }

  private class SecretsBuy {
    var done: Boolean = false
    var token: String = ""
    var err: RuntimeException? = null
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

  // The resolved credential ("" when none) - the state the transport
  // injects. Tests and callers read it HERE rather than from the options
  // map, which this feature never mutates.
  fun credential(): String = getcred()

  // Sync by feature contract: build the chain, never look anything up here.
  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.rootctx = ctx
    this.fopts = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    // What prepareAuth places: the config declares auth only where it places
    // a credential, and the client's scheme gives its kind and placement.
    val scheme = Option.authScheme(ctx)
    this.declared = Option.configOption(ctx, Option.OPTION["auth"]) is Map<*, *>
    this.basic = "basic" == scheme?.get("kind")
    val where = Struct.getprop(scheme?.get("auth"), "in", null)
    this.where = if ("query" == where || "cookie" == where) where.toString() else "header"
    val credname = Option.configOption(ctx, Option.OPTION["auth.name"])
    this.credname = if (credname is String && "" != credname) credname else "Authorization"

    if (!this.active) {
      return
    }

    // The provider chain is asked for the credential by its option's id.
    this.secretname = FeatureOptions.foptStr(options, "name", "").ifEmpty { Option.slotId(scheme) ?: "" }
    this.cache = FeatureOptions.foptBool(options, "cache", true)

    val xopts = FeatureOptions.foptMap(options, "exchange")
    if (FeatureOptions.foptBool(xopts, "active", false)) {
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

    // The explicit credential, when set, is the first store in the chain.
    //
    // WHICH option that is depends on the exchange. Without one, the secret
    // being resolved IS the credential the transport sends, so the scheme's
    // credential option is it. With one, the secret is a REFRESH token, or
    // the client's own id and secret, and the credential option means the
    // opposite thing - an access token the caller already holds - so the
    // explicit seats belong to the exchange's options, and the credential is
    // left alone to serve as the starting access token (see hold).
    val x = this.exchange
    val seats = when {
      null == x -> listOf(this.secretname to (Option.slotOption(ctx, scheme) as? String ?: ""))
      x.client -> listOf(
        CLIENT_ID to FeatureOptions.foptStr(xopts, "clientid", ""),
        CLIENT_SECRET to FeatureOptions.foptStr(xopts, "clientsecret", ""),
      )
      else -> listOf(this.secretname to FeatureOptions.foptStr(xopts, "refresh", ""))
    }

    val providers = mutableListOf<Any?>()
    val seated = linkedMapOf<String, String>()

    for ((seat, explicit) in seats) {
      if ("" == explicit) {
        continue
      }
      register(explicit)
      try {
        seated[envkey(seat)] = explicit
      } catch (err: RuntimeException) {
        this.initerr = this.initerr ?: err
      }
    }

    if (seated.isNotEmpty()) {
      providers.add(ProviderSpec(kind = "memory", name = "options", values = seated))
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
      hit = resolveonce()
    } catch (e: RuntimeException) {
      err = e
    } catch (e: Exception) {
      // A provider written in Java may throw a checked exception; the wire
      // paths only catch RuntimeException, so normalise it here rather than
      // letting it escape the operation uncaught.
      err = SekretoError("secrets: " + (e.message ?: e.toString()))
    }

    this.lock.withLock {
      call.err = err
      call.done = true
      if (null != err || !this.cache || !hit) {
        this.resolving = null
      }
      this.settled.signalAll()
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

    if (true == this.exchange?.client) {
      val foundid = secret(s, CLIENT_ID)
      val foundsecret = secret(s, CLIENT_SECRET)
      this.lock.withLock {
        this.clientid = foundid
        this.clientsecret = foundsecret
      }
      return hold()
    }

    // A provider ERROR throws out of here and fails the op (via the
    // transport gate); only a MISS (null) falls through.
    val found = s.tryget(this.secretname)
    register(found)

    if (null == this.exchange) {
      this.lock.withLock {
        // An UNCACHED miss after an earlier hit is a revocation: the chain
        // now says no provider has the secret, so the resolved value must
        // not keep going out on the wire. (An explicit credential OPTION is
        // never lost here - it seats FIRST in the chain as a memory
        // provider, so the chain HITS while one is set and this branch is
        // unreachable.)
        this.cred = found ?: ""
      }
      return null != found
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later purchase. A miss is not fatal here - an explicit credential
    // may already hold a usable access token, and the API is what gets to
    // say whether it does.
    this.refresh = found ?: ""

    return hold()
  }

  private fun secret(s: Sekreto, name: String): String {
    val found = s.tryget(name)
    register(found)
    return found ?: ""
  }

  private fun hold(): Boolean {
    var apikey = getcred()
    if ("" == apikey) {
      // A starting access token supplied as the OPTION.
      val given = Option.slotOption(this.rootctx, Option.authScheme(this.rootctx))
      if (given is String) {
        apikey = given
      }
      this.lock.withLock { this.cred = apikey }
    }
    if ("" != apikey) {
      // A starting access token was supplied. Spend it: if it is stale the
      // API answers with an expiry status and the transport wrapper buys
      // another, which is the same path expiry takes anyway.
      return true
    }

    buy()

    return true
  }

  // transport wraps whatever transport was current at init.
  private fun transport(
    ctx: Context,
    url: String,
    fetchdef: MutableMap<String, Any?>,
    inner: FetcherFn,
  ): Any? {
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
    resolve()
    renew()

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the credential option; the chain-resolved value lives in feature
    // state instead (see `cred`), so the wrapper writes it here - same
    // construction, same suppression rules - and the shared options map
    // stays untouched.
    // A call that passes its own credential header sends that, as
    // prepareAuth leaves it, and buys nothing on its refusal.
    var sendurl = url
    val own = own(ctx)
    val token = getcred()
    if ("" != token && !own) {
      sendurl = reauth(sendurl, fetchdef, token)
    }

    if (null == this.exchange || own) {
      return inner(ctx, sendurl, fetchdef)
    }

    return withrefresh(ctx, sendurl, fetchdef, inner)
  }

  // The header prepareAuth writes: auth.name, or the declared name, lower-cased.
  private fun headername(): String {
    val given = Option.option(this.rootctx, Option.OPTION["auth.name"])
    return (if (given is String && "" != given) given else this.credname).lowercase()
  }

  // prepareAuth's first exit: the call passes the credential header itself,
  // under the declared or the run-time name, in any case.
  private fun own(ctx: Context): Boolean {
    if ("header" != this.where) {
      return false
    }
    val named = listOf(this.credname.lowercase(), headername())
    return callArgs(ctx, "header").any { it.v != null && it.wire.lowercase() in named } ||
      (ctx.ctrl.headers?.any { (key, value) -> value != null && key.lowercase() in named } ?: false)
  }

  // prepareAuth's other exit: a signing scheme's credential is the signature
  // the hmac feature writes on each attempt.
  private fun signs(): Boolean = "hmac" == Option.authScheme(this.rootctx)?.get("kind")

  // renew replaces a token past the life its purchase stated. A failed
  // purchase leaves the token held for the API to judge, as a failed purchase
  // on a refusal does.
  private fun renew() {
    val at = this.lock.withLock { this.renewat } ?: return
    if (System.currentTimeMillis() >= at) {
      try {
        buy()
      } catch (_: RuntimeException) {
      }
    }
  }

  // withrefresh buys a token and tries the request again when the API says
  // the current one is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again.
  private fun withrefresh(
    ctx: Context,
    url: String,
    fetchdef: MutableMap<String, Any?>,
    inner: FetcherFn,
  ): Any? {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!authon()) {
      return inner(ctx, url, fetchdef)
    }

    val x = this.exchange!!
    var attempt = 0
    var sendurl = url

    while (true) {
      // The credential THIS attempt goes out with, captured before it
      // leaves: it is what tells a stale refusal apart from a fresh one.
      val used = getcred()

      val res = inner(ctx, sendurl, fetchdef)

      if (attempt >= x.retries || !spent(res)) {
        return res
      }

      // Another request may have bought a token while this one was in
      // flight. Concurrent expiries share the in-flight purchase, but
      // STAGGERED ones do not - so spend what is current before buying: a
      // second exchange for a token that is already fresh is wasted, and on
      // a provider that invalidates the previous credential on issuance it
      // breaks the first request's own retry.
      val current = getcred()
      val token: String

      if ("" != current && current != used) {
        token = current
      } else {
        try {
          token = buy()
        } catch (err: RuntimeException) {
          // The purchase failed: answer with the API's own refusal rather
          // than this one. The caller asked for data, and the refusal is
          // the more useful of the two - the exchange error is a symptom.
          return res
        }
      }

      sendurl = reauth(sendurl, fetchdef, token)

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

  // Where prepareAuth placed the credential the API refused: a header, the
  // query of the URL sent again, or the cookie.
  private fun reauth(url: String, fetchdef: MutableMap<String, Any?>, token: String): String {
    if (signs()) {
      return url
    }

    // Auth switched off means NO credential, the same answer prepareAuth
    // gives. Reached defensively - withrefresh does not retry at all when
    // auth is off - but this is the function that writes the credential, so
    // it is where the rule has to hold.
    val on = authon()
    val given = Option.option(this.rootctx, Option.OPTION["auth.name"])
    val name = if (given is String && "" != given) given else this.credname

    if ("query" == this.where) {
      return requery(url, name, if (on) token else null)
    }

    val headers = Helpers.toMapAny(fetchdef["headers"]) ?: return url

    if ("cookie" == this.where) {
      recookie(headers, name, if (on) token else null)
      return url
    }

    // As prepareAuth: with auth off the headers go as they are.
    if (!on) {
      return url
    }

    val header = headername()

    val value = if (this.basic) pair(token) else token

    // The credential replaces a header of either name, whatever its case, as
    // prepareAuth's does.
    val declared = this.credname.lowercase()
    headers.keys.removeAll { it != header && (it.lowercase() == header || it.lowercase() == declared) }

    val prefix = Option.option(this.rootctx, Option.OPTION["auth.prefix"])
    headers[header] =
      if (prefix is String && "" != prefix) "$prefix $value" else value
    return url
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private fun pair(token: String): String {
    val pass = Option.slotOption(this.rootctx, Option.authScheme(this.rootctx), "pass") as? String ?: ""
    val pair = Base64.getEncoder().encodeToString("$token:$pass".toByteArray(Charsets.UTF_8))
    register(pair)
    return pair
  }

  // buy an access token with the refresh token. Concurrent callers share the
  // ONE in-flight purchase; the slot is cleared once settled, so the next
  // expiry buys a fresh token rather than replaying this result.
  private fun buy(): String {
    // TEST MODE BUYS NOTHING. The test feature replaces the transport so no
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

    var mine: SecretsBuy? = null
    var waited: SecretsBuy? = null

    this.lock.withLock {
      val cur = this.buying
      if (null != cur) {
        waited = cur
      } else {
        val b = SecretsBuy()
        this.buying = b
        mine = b
      }
    }

    val join = waited
    if (null != join) {
      this.lock.withLock {
        while (!join.done) {
          this.purchased.await()
        }
      }
      val jerr = join.err
      if (null != jerr) {
        throw jerr
      }
      return join.token
    }

    val b = mine!!
    var token = ""
    var err: RuntimeException? = null
    try {
      token = buyonce()
      register(token)
    } catch (e: RuntimeException) {
      err = e
    } catch (e: Exception) {
      err = SekretoError("secrets: " + (e.message ?: e.toString()))
    }

    this.lock.withLock {
      b.token = token
      b.err = err
      b.done = true
      this.buying = null
      if (null == err) {
        // Publish HERE, before the waiters wake: one writer, under the lock
        // - waiters consume the returned value.
        this.cred = token
      }
      this.purchased.signalAll()
    }

    if (null != err) {
      throw err
    }
    return token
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

  private fun buyonce(): String {
    val x = this.exchange!!
    val (clientid, clientsecret) = this.lock.withLock { this.clientid to this.clientsecret }

    if (x.client) {
      for ((held, name, option) in listOf(
        Triple(clientid, CLIENT_ID, "exchange.clientid"),
        Triple(clientsecret, CLIENT_SECRET, "exchange.clientsecret"),
      )) {
        if ("" == held) {
          throw SekretoError(
            "secrets: no client credentials: the provider chain has no '" + name +
              "', and " + Option.featurePath("secrets", option) + " is unset")
        }
      }
    } else if ("" == this.refresh) {
      throw SekretoError(
        "secrets: no refresh token: the provider chain has no '" +
          this.secretname + "', and " + Option.featurePath("secrets", "exchange.refresh") + " is unset")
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
      SekJson.stringify(SekJson.obj(x.request to SekJson.str(this.refresh)))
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
      res = ask(at)
      hops++
    }

    val status = FeatureOptions.fresStatus(res)
    if (200 > status || 300 <= status) {
      throw SekretoError(
        "secrets: token exchange failed: " + status + " from " + url)
    }

    val resmap = Helpers.toMapAny(res)
    var payload: Any? = null
    if (resmap != null) {
      val jf = resmap["json"]
      payload = if (jf is Supplier<*>) (jf as Supplier<Any?>).get() else resmap["body"]
    }

    val token = Struct.getprop(payload, x.response, null)

    if (token !is String || "" == token) {
      throw SekretoError(
        "secrets: token exchange returned no '" + x.response + "' field from " + url)
    }

    val renewal = expiry(Struct.getprop(payload, "expires_in", null))
    this.lock.withLock { this.renewat = renewal }

    return token
  }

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
