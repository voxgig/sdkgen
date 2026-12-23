package SCALAPACKAGE.feature

import java.net.URI
import java.nio.charset.StandardCharsets
import java.util.{Base64, LinkedHashMap, Locale, List => JList, Map => JMap}
import java.util.function.{BiFunction, Supplier}

import scala.collection.immutable.ListMap
import scala.collection.mutable.ListBuffer

import SCALAPACKAGE.core.{Config, Context, FetcherFn, SdkClient}
import SCALAPACKAGE.utility.{Fetcher, OptionUtility, Param, PrepareHeaders}
import SCALAPACKAGE.utility.OptionUtility.OPTION
import SCALAPACKAGE.utility.struct.Struct

import com.voxgig.sekreto.{Provider, ProviderSpec, Refuse, Sekreto, SekretoError}
import voxgig.plugin.{Definition, VBool, VList, VMap, VNull, VNum, VStr, Value}

// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The scala port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, and
// structurally the GO port (tm/go/feature/secrets_feature.go), for the two
// reasons below.
//
// The credential option the client's scheme binds keeps its meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a `memory` store named `options` - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
//
// WHY THE CREDENTIAL LIVES IN FEATURE STATE, as in every port. The options
// are fixed at construction, and operations run on whatever thread the
// caller is on, so a feature that wrote the resolved value into them would
// race every concurrent operation. The credential the wire sees is
// identical, because the transport wrapper below places this value exactly
// where and as prepareAuth places it.
//
// WHY RESOLUTION HAPPENS AT THE TRANSPORT SEAM. `direct()` and `graphql()`
// run NO feature hooks at all (core/SdkClient.scala) - they go straight from
// prepare() to `utility.fetcher`. A PreSpec hook would leave both raw paths
// sending unauthenticated requests and never notice. The transport is the
// ONE seam every wire path crosses - entity ops (utility/Make.scala's
// makeRequest), direct, graphql and the exchange retries alike - so
// resolving there covers all of them with one rule.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
// vault never degrades into an unauthenticated request. The wrapper refuses
// to call `inner` while resolution stands failed, and the SekretoError
// travels out as the operation's own error (rawRequest and makeRequest both
// catch a RuntimeException from the fetcher).
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What the
// chain resolves is then a REFRESH token, which buys a short-lived ACCESS
// token from a token endpoint (`exchange.path`, relative to options.base);
// the access token is what every request carries, and when a response status
// in `exchange.statuses` (401) says it is spent the wrapper buys another and
// retries the same request once. Test mode buys nothing and answers with a
// deterministic fake token.
class SecretsFeature extends BaseFeature("secrets", "0.1.0", true) {

  private var client: SdkClient = null
  private var rootctx: Context = null

  // Every value this feature resolves or buys is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private def register(value: Object): Unit = {
    if (this.client == null) return
    val ctx = this.client.getRootCtx()
    if (ctx != null && ctx.utility != null && ctx.utility.cleanAdd != null) {
      ctx.utility.cleanAdd(ctx, value)
    }
  }

  // What prepareAuth was generated from: the config declares auth only
  // where it places a credential, and composes Basic where the primary or a
  // scheme the caller may choose is Basic.
  private var declared: Boolean = false
  private var basic: Boolean = false
  private var where: String = "header"
  private var credname: String = "Authorization"

  private var secretname: String = ""
  private var docache: Boolean = true
  private var sek: Sekreto = null

  // A chain that would not build. Held rather than thrown, because init
  // cannot fail construction the way ts's throwing init can; the transport
  // gate below refuses to send instead, which keeps a misconfigured chain
  // fail-closed rather than silently unauthenticated.
  private var initerr: RuntimeException = null

  // Exchange config, normalised once at init. `xactive` false means off, so
  // every later decision is one boolean rather than a repeated option read.
  private var xactive: Boolean = false
  private var xpath: String = "auth/token"
  private var xurl: String = ""
  private var xmethod: String = "POST"
  private var xrequest: String = "refresh_token"
  private var xresponse: String = "access_token"
  private var xstatuses: List[Int] = List(401)
  private var xretries: Int = 1
  private var xredirect: String = "refuse"
  private var xclient: Boolean = false
  private var xscope: String = ""

  // The refresh credential, or the client's own id and secret, the chain
  // resolved, for every later purchase.
  private var refresh: String = ""
  private var clientid: String = ""
  private var clientsecret: String = ""

  // The RESOLVED credential, injected into each request at the transport
  // seam and never written into the shared options map; and when a token
  // bought is to be renewed, 0 for never.
  private var cred: String = ""
  private var renewat: Long = 0L

  // Has a SUCCESSFUL resolution been kept? Only ever set when caching is on:
  // `cache: false` means every resolve asks the chain again, and a FAILURE
  // is never kept at all, so a transient vault outage cannot poison the
  // client permanently - the next operation asks the chain again.
  private var settled: Boolean = false

  // Concurrency: go shares one in-flight resolution over a channel; the
  // scala pipeline is blocking throughout, so the same contract is reached
  // by BLOCKING on one monitor - concurrent callers wait for the attempt in
  // flight and then see its result, instead of each opening their own. The
  // monitor is reentrant, which is what lets resolveonce() buy a token
  // through the same lock the retry path takes.
  private val lock = new Object()

  // The LIVE Sekreto instance, for callers who want arbitrary secrets or
  // redaction (the scala spelling of ts's public sekreto() accessor). Never
  // a clone: sekreto holds provider state that has to stay live to be worth
  // anything.
  def sekreto(): Sekreto = this.sek

  // The resolved credential (empty when none) - the state the transport
  // injects. Tests and callers read it here rather than from the options
  // map, which this feature never mutates.
  def credential(): String = lock.synchronized { this.cred }

  // Sync by feature contract: build the chain, never look anything up here.
  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.rootctx = ctx
    this.active = FeatureOptions.foptBool(options, "active", false)

    // What prepareAuth places: the config declares auth only where it places
    // a credential, and the client's scheme gives its kind and placement.
    val scheme = OptionUtility.authScheme(ctx)
    this.declared = OptionUtility.configOption(ctx, OPTION.get("auth")).isInstanceOf[JMap[_, _]]
    this.basic = scheme != null && "basic" == scheme.get("kind")
    Struct.getprop(if (scheme == null) null else scheme.get("auth"), "in", null) match {
      case s: String if "query" == s || "cookie" == s => this.where = s
      case _ =>
    }
    OptionUtility.configOption(ctx, OPTION.get("auth.name")) match {
      case s: String if s.nonEmpty => this.credname = s
      case _ =>
    }

    if (!this.active) return

    // The provider chain is asked for the credential by its option's id.
    this.secretname = FeatureOptions.foptStr(options, "name", "") match {
      case "" => Option(OptionUtility.slotId(scheme)).getOrElse("")
      case named => named
    }
    this.docache = FeatureOptions.foptBool(options, "cache", true)

    val xopts = FeatureOptions.foptMap(options, "exchange")
    if (FeatureOptions.foptBool(xopts, "active", false)) {
      this.xactive = true
      this.xpath = FeatureOptions.foptStr(xopts, "path", "auth/token")
      this.xurl = FeatureOptions.foptStr(xopts, "url", "")
      this.xmethod = FeatureOptions.foptStr(xopts, "method", "POST")
      this.xrequest = FeatureOptions.foptStr(xopts, "request", "refresh_token")
      this.xresponse = FeatureOptions.foptStr(xopts, "response", "access_token")
      this.xretries = FeatureOptions.foptInt(xopts, "retries", 1)
      this.xclient = SecretsFeature.GRANT_CLIENT == FeatureOptions.foptStr(xopts, "grant", "refresh_token")
      this.xscope = FeatureOptions.foptStr(xopts, "scope", "")
      this.xredirect =
        if ("same-origin" == FeatureOptions.foptStr(xopts, "redirect", "refuse")) "same-origin"
        else "refuse"

      val statuses = ListBuffer.empty[Int]
      val slist = FeatureOptions.foptList(xopts, "statuses")
      if (slist != null) {
        val sit = slist.iterator()
        while (sit.hasNext) sit.next() match {
          case n: java.lang.Number => statuses += n.intValue()
          case _ =>
        }
      }
      if (statuses.nonEmpty) this.xstatuses = statuses.toList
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
    val seats =
      if (!this.xactive) List(this.secretname -> slotstr(scheme))
      else if (this.xclient) List(
        SecretsFeature.CLIENT_ID -> FeatureOptions.foptStr(xopts, "clientid", ""),
        SecretsFeature.CLIENT_SECRET -> FeatureOptions.foptStr(xopts, "clientsecret", ""),
      )
      else List(this.secretname -> FeatureOptions.foptStr(xopts, "refresh", ""))

    // Widened to Any: an entry sekreto cannot use is handed to it anyway, so
    // the refusal is SEKRETO'S own ("not a provider or a provider spec"),
    // naming the entry. Dropping it here would leave a chain quietly shorter
    // than the one the caller wrote.
    val entries = ListBuffer.empty[Any]
    var seated = ListMap.empty[String, String]

    for ((seat, explicit) <- seats if "" != explicit) {
      register(explicit)
      try seated = seated.updated(com.voxgig.sekreto.envkey(seat, None), explicit)
      catch {
        // An unusable secret NAME. Not fatal here: the same name is about to
        // be asked of the chain, where checkname raises it again and the
        // transport gate turns it into a refusal.
        case _: RuntimeException =>
      }
    }

    if (seated.nonEmpty) {
      entries += ProviderSpec(kind = "memory", name = Some("options"), values = Some(seated))
    }

    val plist = FeatureOptions.foptList(options, "providers")
    if (plist != null) {
      val pit = plist.iterator()
      while (pit.hasNext) pit.next() match {
        case spec: ProviderSpec => entries += spec
        case prov: Provider => entries += prov
        case m: JMap[_, _] =>
          // A spec given as a plain map - what a JSON config supplies. The
          // scala sekreto port has no map-taking SpecOf, so the map is
          // converted to plugin's value model and read back by specof, the
          // same function a plugin's own `define` uses.
          try entries += com.voxgig.sekreto.specof(tovalue(m.asInstanceOf[JMap[String, Object]]))
          catch { case err: RuntimeException => if (null == this.initerr) this.initerr = err }
        case other => entries += other
      }
    }

    // The plugin DEFINITIONS the model selected for this feature, emitted by
    // Config from the catalogue's active `plugin.def` entries. Upstream
    // sekreto's contract since the registry was retired: a kind not passed in
    // `plugins` is unknown to this Sekreto, so the model's choice of plugin
    // groups IS the SDK's provider vocabulary. Config types the list as
    // List[Any] so core never names a vendored type.
    val plugs = ListBuffer.empty[Definition]
    val dit = Config.featurePlugins(this.name).iterator
    while (dit.hasNext) dit.next() match {
      case one: Definition => plugs += one
      case _ =>
    }

    try
      this.sek = new Sekreto(
        providers = entries.toList.asInstanceOf[List[Provider | ProviderSpec]],
        plugins = plugs.toList,
        docache = this.docache,
        // A vault provider's own requests meet the GET-only guard too.
        refuse = Some(new Refuse {
          def apply(method: String, url: String): Option[Throwable] =
            Option(Fetcher.getOnlyRefusal(url, method))
        }),
      )
    catch { case err: RuntimeException => if (null == this.initerr) this.initerr = err }

    // Wrap the transport UNCONDITIONALLY, once the feature is active.
    //
    // Not only when exchanging, and not only when the chain built: the
    // fail-closed gate needs this seam precisely when init went wrong, and a
    // wrapper installed only on the happy path would let a client whose
    // chain refused to build send every request unauthenticated - the one
    // outcome this feature exists to prevent. (This is a DELIBERATE
    // divergence from the go port, whose Init returns before wrapping when
    // sekreto.New fails, so `initerr` is never consulted and a client with an
    // unbuildable chain sends unauthenticated. SecretsTestMain's
    // failClosedUnbuildableChain case pins the scala behaviour.)
    val inner: FetcherFn = ctx.utility.fetcher
    ctx.utility.fetcher = (ctx2, url, fetchdef) => transport(ctx2, url, fetchdef, inner)
  }

  // ---- the transport seam -------------------------------------------------

  private def transport(
    ctx: Context,
    url: String,
    fetchdef: JMap[String, Object],
    inner: FetcherFn,
  ): Object = {
    // Fail-closed, at the ONE seam every wire path crosses. A provider ERROR
    // refuses the request WITH THE PROVIDER'S OWN error - never an
    // unauthenticated send.
    if (this.initerr != null) throw this.initerr
    resolve()
    renew()

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the credential option; the chain-resolved value lives in feature
    // state instead, so the wrapper writes it here - same construction, same
    // suppression rules - and the shared options map stays untouched.
    // A call that passes its own credential header sends that, as
    // prepareAuth leaves it, and buys nothing on its refusal.
    val own = owns(ctx)
    val token = credential()
    val sendurl = if ("" != token && !own) reauth(url, fetchdef, token) else url

    if (!this.xactive || own) inner(ctx, sendurl, fetchdef)
    else withrefresh(ctx, sendurl, fetchdef, inner)
  }

  // The header prepareAuth writes: auth.name, or the declared name, lower-cased.
  private def headername(): String = {
    val named = optstr("auth.name")
    (if (named.nonEmpty) named else this.credname).toLowerCase(Locale.ROOT)
  }

  // prepareAuth's first exit: the call passes the credential header itself,
  // under the declared or the run-time name, in any case.
  private def owns(ctx: Context): Boolean = {
    if ("header" != this.where || ctx == null) return false
    val named = Set(this.credname.toLowerCase(Locale.ROOT), headername())
    if (Param.callArgs(ctx, "header").exists { case (_, wire, v) =>
      v != null && named.contains(wire.toLowerCase(Locale.ROOT)) }) return true
    val call = if (ctx.ctrl == null) null else ctx.ctrl.headers
    call != null && call.entrySet().stream().anyMatch(e =>
      e.getValue != null && named.contains(String.valueOf(e.getKey).toLowerCase(Locale.ROOT)))
  }

  // prepareAuth's other exit: a signing scheme's credential is the signature
  // the hmac feature writes on each attempt.
  private def signs(): Boolean = {
    val scheme = OptionUtility.authScheme(this.rootctx)
    scheme != null && "hmac" == scheme.get("kind")
  }

  // One resolution, shared by every concurrent caller. A settled HIT is
  // kept only when caching is on; a FAILURE is never kept, so the next
  // operation asks the chain again.
  //
  // A MISS is not kept either, however caching is set. That rule is
  // sekreto's, not this feature's: `A miss is never cached: the next read
  // asks again`, in sekreto's own source. Keeping a settled miss here would
  // override that from the layer above, and a secret provisioned after
  // startup - a mounted file, a policy granted a minute late - would never
  // be picked up for the life of the client. `cache` is about caching a
  // HIT; it was never a promise to keep saying no.
  private def resolve(): Unit = lock.synchronized {
    if (!this.settled) {
      val hit = resolveonce()
      if (this.docache && hit) this.settled = true
    }
  }

  // Replaces a token past the life its purchase stated. A failed purchase
  // leaves the token held for the API to judge, as a failed purchase on a
  // refusal does.
  private def renew(): Unit = lock.synchronized {
    if (0L != this.renewat && System.currentTimeMillis() >= this.renewat) {
      try buyonce()
      catch { case _: RuntimeException => }
    }
  }

  // prepareAuth's decision: auth the config declares, not switched off by the caller.
  private def authon(): Boolean =
    this.declared && java.lang.Boolean.FALSE != OptionUtility.option(this.rootctx, OPTION.get("auth.active"))

  // Resolve once, reporting whether a credential came out of it. That
  // boolean is the whole of what resolve() needs to tell a cacheable HIT
  // from a miss it must not keep.
  private def resolveonce(): Boolean = {
    if (this.sek == null || !authon()) return false

    if (this.xactive && this.xclient) {
      this.clientid = secret(SecretsFeature.CLIENT_ID)
      this.clientsecret = secret(SecretsFeature.CLIENT_SECRET)
      return hold()
    }

    // tryget returns None for a MISS and RAISES for an ERROR. That is the
    // whole miss-vs-error rule, and it is sekreto's, not this feature's.
    val found = this.sek.tryget(this.secretname)
    register(found.orNull)

    if (!this.xactive) {
      // An UNCACHED miss after an earlier hit is a revocation: the chain now
      // says no provider has the secret, so the resolved value must not keep
      // going out on the wire. (An explicit credential OPTION is never lost
      // here - it seats FIRST in the chain as a memory provider, so the
      // chain HITS while one is set and this branch is unreachable.)
      this.cred = found.getOrElse("")
      return found.isDefined
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later purchase. A miss is not fatal here - an explicit credential
    // may already hold a usable access token, and the API is what gets to
    // say whether it does.
    this.refresh = found.getOrElse("")

    hold()
  }

  private def secret(name: String): String = {
    val found = this.sek.tryget(name)
    register(found.orNull)
    found.getOrElse("")
  }

  private def hold(): Boolean = {
    if ("" == this.cred) this.cred = slotstr(OptionUtility.authScheme(this.rootctx))

    // A starting access token was supplied. Spend it: if it is stale the API
    // answers with an expiry status and the wrapper buys another, which is
    // the same path expiry takes anyway.
    if ("" != this.cred) return true

    buyonce()

    true
  }

  // Buy a token and try the request again when the API says the current one
  // is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again. Rebuilt the way prepareAuth builds it, from the same options
  // auth name and prefix, so the two cannot drift.
  private def withrefresh(
    ctx: Context,
    url: String,
    fetchdef: JMap[String, Object],
    inner: FetcherFn,
  ): Object = {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!authon()) {
      return inner(ctx, url, fetchdef)
    }

    var sendurl = url
    var attempt = 0
    while (true) {
      // The credential THIS attempt goes out with, captured before it
      // leaves: it is what tells a stale refusal apart from a fresh one.
      val used = credential()

      val res = inner(ctx, sendurl, fetchdef)

      if (attempt >= this.xretries || !spent(res)) return res

      // Another request may have bought a token while this one was in
      // flight. Spend what is current before buying: a second exchange for a
      // token that is already fresh is wasted, and on a provider that
      // invalidates the previous credential on issuance it breaks the first
      // request's own retry.
      var token: String = null
      lock.synchronized {
        val current = this.cred
        if ("" != current && current != used) token = current
        else {
          try token = buyonce()
          catch {
            // The purchase failed: answer with the API's own refusal rather
            // than this one. The caller asked for data, and the refusal is
            // the more useful of the two - the exchange error is a symptom.
            case _: RuntimeException => token = null
          }
        }
      }

      if (token == null) return res

      sendurl = reauth(sendurl, fetchdef, token)
      attempt += 1
    }

    null
  }

  private def spent(res: Object): Boolean = {
    val status = FeatureOptions.fresStatus(res)
    if (0 > status) false else this.xstatuses.contains(status)
  }

  // Where prepareAuth placed the credential the API refused: a header, the
  // query of the URL sent again, or the cookie. CALLED UNDER NO LOCK: it
  // touches this request's own fetchdef and reads options fixed at
  // construction, neither of which is shared mutable state.
  private def reauth(url: String, fetchdef: JMap[String, Object], token: String): String = {
    if (signs()) return url

    // Auth switched off means NO credential, the same answer prepareAuth
    // gives. Reached defensively on the exchange path - withrefresh does not
    // retry at all when auth is off - but this is the function that writes
    // the credential, so it is where the rule has to hold.
    val on = authon()
    val placed = if (on) token else null
    val named = optstr("auth.name")
    val name = if (named.nonEmpty) named else this.credname

    if ("query" == this.where) return SecretsFeature.requery(url, name, placed)

    if (fetchdef == null) return url
    val headers = fetchdef.get("headers") match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => null
    }
    if (headers == null) return url

    if ("cookie" == this.where) {
      SecretsFeature.recookie(headers, name, placed)
      return url
    }

    // As prepareAuth: with auth off the headers go as they are.
    if (on) {
      val header = headername()
      // The credential replaces a header of either name, whatever its case,
      // as prepareAuth's does.
      val declared = this.credname.toLowerCase(Locale.ROOT)
      headers.keySet().removeIf(key => key != header &&
        (key.toLowerCase(Locale.ROOT) == header || key.toLowerCase(Locale.ROOT) == declared))
      val value = if (this.basic) pair(token) else token
      val prefix = optstr("auth.prefix")
      if ("" == prefix) headers.put(header, value)
      else headers.put(header, prefix + " " + value)
    }
    url
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private def pair(token: String): String = {
    val pass = slotstr(OptionUtility.authScheme(this.rootctx), "pass")
    val pair = Base64.getEncoder.encodeToString((token + ":" + pass).getBytes(StandardCharsets.UTF_8))
    register(pair)
    pair
  }

  // ---- the access-token exchange -----------------------------------------

  // Buy an access token with the refresh token, and publish it. ALWAYS
  // called holding `lock`, which is what makes concurrent expiries share one
  // purchase: the second caller blocks, then finds a credential that differs
  // from the one it spent and reuses it (see withrefresh).
  private def buyonce(): String = {
    // TEST MODE BUYS NOTHING. The test feature replaces the transport so no
    // request leaves the process; an exchange here would be the one HTTP
    // call it could not stop, and it would need a live token endpoint for a
    // suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer makeOptions gives a
    // required server variable, for the same reason.
    if ("live" != this.client.mode) {
      this.cred = "test-" + this.xresponse
      register(this.cred)
      return this.cred
    }

    if (this.xclient) {
      for ((held, name, option) <- List(
        (this.clientid, SecretsFeature.CLIENT_ID, "exchange.clientid"),
        (this.clientsecret, SecretsFeature.CLIENT_SECRET, "exchange.clientsecret"),
      ) if "" == held) {
        throw new SekretoError(
          "secrets: no client credentials: the provider chain has no '" + name +
            "', and " + OptionUtility.featurePath("secrets", option) + " is unset")
      }
    }
    else if ("" == this.refresh) {
      throw new SekretoError(
        "secrets: no refresh token: the provider chain has no '" +
          this.secretname + "', and " + OptionUtility.featurePath("secrets", "exchange.refresh") + " is unset")
    }

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    val base = optstr("base").replaceAll("/+$", "")
    val url = if ("" != this.xurl) this.xurl else base + "/" + this.xpath.replaceAll("^/+", "")

    // The body is MARSHALLED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or newline
    // must arrive as that literal value, not as malformed JSON.
    val bodymap = new LinkedHashMap[String, Object]()
    bodymap.put(this.xrequest, this.refresh)
    val flags = new LinkedHashMap[String, Object]()
    flags.put("indent", java.lang.Integer.valueOf(0))

    val headers = new LinkedHashMap[String, Object]()
    if (this.xclient) {
      headers.put("content-type", "application/x-www-form-urlencoded")
      headers.put("authorization", "Basic " + clientpair())
    }
    else headers.put("content-type", "application/json")

    val fetchdef = new LinkedHashMap[String, Object]()
    fetchdef.put("method", this.xmethod)
    fetchdef.put("headers", headers)
    fetchdef.put("body", if (this.xclient) grantbody() else Struct.jsonify(bodymap, flags))
    // Never followed by the client: a redirect would carry the refresh token on.
    fetchdef.put("redirect", "manual")
    // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
    fetchdef.put("timeout", java.lang.Integer.valueOf(30000))

    var res = exchangefetch(url, fetchdef)

    // By option alone, and only while the exchange stays on its own origin.
    var at = url
    var hops = 0
    var next = if ("same-origin" == this.xredirect) moved(url, at, res) else null
    while (next != null && hops < SecretsFeature.REDIRECT_MAX) {
      at = next
      res = exchangefetch(at, fetchdef)
      hops += 1
      next = moved(url, at, res)
    }
    if (res == null) {
      throw new SekretoError("secrets: token exchange failed: no response from " + url)
    }

    val status = res.get("status") match {
      case n: java.lang.Number => n.intValue()
      case _ => 0
    }
    if (200 > status || 300 <= status) {
      throw new SekretoError(
        "secrets: token exchange failed: " + status + " from " + url)
    }

    val body = res.get("json") match {
      case sup: Supplier[_] => sup.asInstanceOf[Supplier[Object]].get()
      case _ => res.get("body")
    }

    val token = body match {
      case m: JMap[_, _] =>
        m.asInstanceOf[JMap[String, Object]].get(this.xresponse) match {
          case s: String => s
          case _ => ""
        }
      case _ => ""
    }

    if ("" == token) {
      throw new SekretoError(
        "secrets: token exchange returned no '" + this.xresponse +
          "' field from " + url)
    }

    register(token)
    this.cred = token
    this.renewat = body match {
      case m: JMap[_, _] => SecretsFeature.expiry(m.get("expires_in"))
      case _ => 0L
    }
    token
  }

  // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  private def clientpair(): String = {
    val joined = SecretsFeature.formPart(this.clientid) + ":" + SecretsFeature.formPart(this.clientsecret)
    val pair = Base64.getEncoder.encodeToString(joined.getBytes(StandardCharsets.UTF_8))
    register(pair)
    pair
  }

  private def grantbody(): String =
    "grant_type=" + SecretsFeature.GRANT_CLIENT +
      (if ("" == this.xscope) "" else "&scope=" + SecretsFeature.formPart(this.xscope))

  // The SDK's own transport, beneath every feature's wrapper: it holds the
  // test feature's block and the GET-only guard, and the wrapped one would
  // recurse on the first expiry.
  private def exchangefetch(
    url: String,
    fetchdef: JMap[String, Object],
  ): JMap[String, Object] =
    Fetcher.fetcher(this.rootctx, url, fetchdef) match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => null
    }

  // Where a 307 or 308 points, when that is on the exchange's own origin. Any
  // other redirect would drop the body or leave the origin.
  private def moved(url: String, at: String, res: JMap[String, Object]): String = {
    val status = FeatureOptions.fresStatus(res)
    if (307 != status && 308 != status) return null
    val location = FeatureOptions.fresHeader(res, "location")
    if ("" == location) return null
    try {
      val next = Fetcher.resolveLocation(URI.create(at), location)
      val origin = originOf(next)
      if (origin != null && origin == originOf(URI.create(url))) next.toString else null
    }
    catch { case _: RuntimeException => null }
  }

  private def originOf(uri: URI): String = {
    if (uri.getScheme == null || uri.getHost == null) return null
    val scheme = uri.getScheme.toLowerCase(Locale.ROOT)
    val port = if (uri.getPort < 0) (if ("https" == scheme) 443 else 80) else uri.getPort
    scheme + "://" + uri.getHost.toLowerCase(Locale.ROOT) + ":" + port
  }

  // ---- support ------------------------------------------------------------

  // An option of the client's, by id, as text.
  private def optstr(id: String): String =
    OptionUtility.option(this.rootctx, OPTION.get(id)) match {
      case s: String => s
      case _ => ""
    }

  // The option a slot of the scheme reads, as text.
  private def slotstr(scheme: JMap[String, Object], slot: String = null): String =
    OptionUtility.slotOption(this.rootctx, scheme, slot) match {
      case s: String => s
      case _ => ""
    }

  // A java.util value tree as voxgig/plugin's value model, so `specof` can
  // read a provider spec that arrived as a plain map. The scala sekreto port
  // has no map-taking SpecOf of its own (go does), and this is the whole of
  // the gap: nothing here interprets a spec, it only changes its
  // representation.
  private def tovalue(value: Object): Value = value match {
    case null => VNull
    case s: String => VStr(s)
    case b: java.lang.Boolean => VBool(b.booleanValue())
    case n: java.lang.Number => VNum(n.doubleValue())
    case m: JMap[_, _] =>
      var out = ListMap.empty[String, Value]
      val it = m.asInstanceOf[JMap[Object, Object]].entrySet().iterator()
      while (it.hasNext) {
        val e = it.next()
        out = out.updated(String.valueOf(e.getKey), tovalue(e.getValue))
      }
      VMap(out)
    case l: JList[_] =>
      val out = ListBuffer.empty[Value]
      val it = l.asInstanceOf[JList[Object]].iterator()
      while (it.hasNext) out += tovalue(it.next())
      VList(out.toList)
    // Anything else is not part of the spec vocabulary (which is strings,
    // numbers, booleans and maps). Stringified rather than dropped, so a
    // wrong-typed field is rejected by the provider that reads it instead of
    // silently reading as absent.
    case other => VStr(String.valueOf(other))
  }
}

object SecretsFeature {
  private val REDIRECT_MAX = 5

  private val GRANT_CLIENT = "client_credentials"

  // An env store holds these as CLIENT_ID and CLIENT_SECRET.
  private val CLIENT_ID = "client.id"
  private val CLIENT_SECRET = "client.secret"

  // Renewed a minute early, as sekreto renews its own tokens, and never
  // within a second of the purchase. A response without expires_in sets no
  // expiry.
  private def expiry(expires: Object): Long = {
    val seconds = expires match {
      case n: java.lang.Number => n.doubleValue()
      case s: String => s.trim.toDoubleOption.getOrElse(0.0)
      case _ => 0.0
    }
    if (0 < seconds) System.currentTimeMillis() + (math.max(seconds - 60, 1) * 1000).toLong else 0L
  }

  // The form codec ships only with a model whose points send a form body, and
  // the grant is chosen at run time, so its serialisation is repeated here.
  private def formPart(value: String): String = java.net.URLEncoder.encode(value, StandardCharsets.UTF_8)

  // The URL with the credential's pair in its query, as makeUrl writes one,
  // holding the token in place of the one the API refused; without a token,
  // the URL with no such pair.
  private def requery(url: String, name: String, token: String): String = {
    val key = Struct.escurl(name)
    val at = url.indexOf('?')
    val pairs = if (at < 0) Array.empty[String] else url.substring(at + 1).split("&", -1)
    val first = pairs.indexWhere(pair => key == pair.split("=", 2)(0))
    val kept = ListBuffer.from(pairs.filter(pair => key != pair.split("=", 2)(0)))
    if (token != null) kept.insert(if (first < 0) kept.length else first, key + "=" + Struct.escurl(token))
    val bare = if (at < 0) url else url.substring(0, at)
    if (kept.isEmpty) bare else bare + "?" + kept.mkString("&")
  }

  // The cookie header as prepareAuth's cookie helper writes it: the other
  // cookies kept in order, the credential's replaced, and no header when
  // none is left.
  private def recookie(headers: JMap[String, Object], name: String, token: String): Unit = {
    val kept = headers.get("cookie") match {
      case s: String => PrepareHeaders.cookieKeep(s, Seq(name))
      case _ => scala.collection.mutable.ArrayBuffer.empty[String]
    }
    if (token != null) kept += name + "=" + token
    if (kept.isEmpty) headers.remove("cookie")
    else headers.put("cookie", kept.mkString("; "))
  }
}
