package SCALAPACKAGE.feature

import java.net.URI
import java.nio.charset.StandardCharsets
import java.util.{Base64, LinkedHashMap, Locale, List => JList, Map => JMap}
import java.util.concurrent.{CompletableFuture, CompletionException, CountDownLatch}
import java.util.function.{BiFunction, Supplier}

import scala.collection.immutable.ListMap
import scala.collection.mutable.ListBuffer

import SCALAPACKAGE.core.{Config, Context, FetcherFn, Helpers, SdkClient}
import SCALAPACKAGE.utility.{Fetcher, MakeUrl, OptionUtility, Origin, PrepareHeaders, Threads, Transfer}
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
// provider - one named `options` - so an explicit value always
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
// chain resolves is then a REFRESH token, which refreshes a short-lived ACCESS
// token from a token endpoint (`exchange.path`, relative to options.base);
// the access token is what every request carries, and when a response status
// in `exchange.statuses` (401) says it is spent the wrapper refreshes it and
// retries the same request once. Test mode refreshes nothing and answers with a
// deterministic fake token.
class SecretsFeature extends BaseFeature("secrets", "0.1.0", true) {

  private var client: SdkClient = null
  private var rootctx: Context = null

  // Every value this feature resolves or refreshes is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  private def register(value: Object): Unit = {
    if (this.client == null) return
    val ctx = this.client.getRootCtx()
    if (ctx != null && ctx.utility != null && ctx.utility.cleanAdd != null) {
      ctx.utility.cleanAdd(ctx, value)
    }
  }

  // What prepareAuth places: the config declares auth only where it places
  // a credential, and the client's set gives each scheme's kind and placement.
  private var declared: Boolean = false
  private var target: JMap[String, Object] = null
  private var lone: Boolean = true
  private var tokenid: String = null

  // Each record the chain is asked for, by its option's id, in the set's
  // order; the records a scheme sends with; and what the chain held for each.
  private val names = scala.collection.mutable.LinkedHashMap.empty[String, String]
  private val sends = scala.collection.mutable.LinkedHashSet.empty[String]
  private val held = scala.collection.mutable.HashMap.empty[String, String]

  private var secretname: String = ""
  private var refreshname: String = ""
  private var clientnames: (String, String) = (SecretsFeature.CLIENT_ID, SecretsFeature.CLIENT_SECRET)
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

  // The refresh token the chain gave last and the one to send, which an
  // exchange can replace, or the client's own id and secret.
  private var stored: String = ""
  private var refresh: String = ""
  private var clientid: String = ""
  private var clientsecret: String = ""

  // The RESOLVED credential, injected into each request at the transport
  // seam and never written into the shared options map; and when a token
  // refreshed is to be renewed, 0 for never.
  private var cred: String = ""
  private var renewat: Long = 0L

  // Has a SUCCESSFUL resolution been kept? Only ever set when caching is on:
  // `cache: false` means every resolve asks the chain again, and a FAILURE
  // is never kept at all, so a transient vault outage cannot poison the
  // client permanently - the next operation asks the chain again.
  private var settled: Boolean = false

  // Held only to read or write this state, never across the provider chain
  // or a token exchange. A resolution and a refresh are each shared: a
  // request that needs one while it runs waits for it and takes its result,
  // its error included. What it waits for runs apart: on a worker of the
  // common pool, another call could run on top of it, and wait.
  private val lock = new Object()
  private var resolving: CompletableFuture[Unit] = null
  private var refreshing: CompletableFuture[String] = null

  // How many refreshes have ended, and the last of them: a request that found
  // it needed a token before a refresh ended takes that refresh's result.
  private var refreshed: Int = 0
  private var last: CompletableFuture[String] = null

  // The LIVE Sekreto instance, for callers who want arbitrary secrets or
  // redaction (the scala spelling of ts's public sekreto() accessor). Never
  // a clone: sekreto holds provider state that has to stay live to be worth
  // anything.
  def sekreto(): Sekreto = this.sek

  // What the chain resolved for a record, or the token the exchange holds
  // (empty when none) - the state the transport injects. Tests and callers
  // read it here rather than from the options map, which this feature never
  // mutates.
  def credential(id: String = null): String = lock.synchronized {
    if (id == null || id == this.tokenid) this.cred else this.held.getOrElse(id, "")
  }

  // Sync by feature contract: build the chain, never look anything up here.
  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.rootctx = ctx
    this.active = FeatureOptions.foptBool(options, "active", false)

    // What prepareAuth places, with auth on or off. A refreshed token goes to
    // the scheme that refreshes its token, else to the set's first that sends a credential.
    val schemes = OptionUtility.setSchemes(OptionUtility.declaredSet(ctx))
    val target = schemes.find(s => this.name == s.get("feature"))
      .orElse(schemes.find(s => "hmac" != s.get("kind"))).orNull
    this.target = target
    this.lone = 1 == schemes.size
    this.declared = OptionUtility.configOption(ctx, OPTION.get("auth")).isInstanceOf[JMap[_, _]]
    this.tokenid = OptionUtility.slotId(target)

    if (!this.active) return
    ctx.client.secrets = id => credential(id)

    // The provider chain is asked for each credential by its option's id, or
    // for the one of a set of one scheme by the name the caller gives.
    val named = FeatureOptions.foptStr(options, "name", "")
    def nameOf(scheme: JMap[String, Object], id: String): String =
      if (this.lone && "" != named && id == OptionUtility.slotId(scheme)) named else id
    this.secretname = if (target == null || this.tokenid == null) named else nameOf(target, this.tokenid)
    // A refresh token is asked for by its record's id, else the credential's name.
    val refreshid = if (target != null && this.name == target.get("feature")) slotOf(target, "refresh") else null
    this.refreshname =
      if (refreshid == null) this.secretname else if (this.lone && "" != named) named else refreshid
    this.docache = FeatureOptions.foptBool(options, "cache", true)

    // A set with no scheme to place a refreshed token refreshes none.
    val xopts = FeatureOptions.foptMap(options, "exchange")
    if (target != null && FeatureOptions.foptBool(xopts, "active", false)) {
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

    // The explicit credentials, where set, are the first store in the chain.
    //
    // A scheme that refreshes its token is asked for that token alone, and with
    // the exchange on, the chain holds what refreshes it instead: a REFRESH token,
    // or the client's own id and secret. The credential option then means the
    // opposite thing - an access token the caller already holds - and is left
    // alone to serve as the starting access token (see hold).

    // Widened to Any: an entry sekreto cannot use is handed to it anyway, so
    // the refusal is SEKRETO'S own ("not a provider or a provider spec"),
    // naming the entry. Dropping it here would leave a chain quietly shorter
    // than the one the caller wrote.
    val entries = ListBuffer.empty[Any]
    var seated = ListMap.empty[String, String]

    // An unusable secret NAME is not refused here: the chain is asked for it,
    // where checkname raises it and the transport gate turns it into a refusal.
    def give(seat: String, explicit: Object): Unit = explicit match {
      case value: String if value.nonEmpty =>
        register(value)
        if ("" != seat) seated = seated.updated(seat, value)
      case _ =>
    }
    def value(id: String): Object = if (id == null) null else OptionUtility.option(ctx, OPTION.get(id))

    for (scheme <- schemes if !(this.xactive && (scheme eq target))) {
      val ids: List[String] =
        if (this.name == scheme.get("feature")) List(OptionUtility.slotId(scheme))
        else Helpers.toMapAny(scheme.get("slot")) match {
          case null => Nil
          case slot => slot.values.toArray.toList.collect { case id: String => id }
        }
      for (id <- ids if id != null && !this.names.contains(id)) {
        this.names.put(id, nameOf(scheme, id))
        give(nameOf(scheme, id), value(id))
        if (id == OptionUtility.slotId(scheme)) this.sends += id
      }
    }

    // The exchange reads the records of the scheme it refreshes for, where the
    // set has one, else the feature's own options.
    def own(key: String): String =
      if (target != null && this.name == target.get("feature")) slotOf(target, key) else null
    if (this.xactive && this.xclient) {
      this.clientnames = (Option(own("id")).getOrElse(SecretsFeature.CLIENT_ID),
        Option(own("secret")).getOrElse(SecretsFeature.CLIENT_SECRET))
      give(this.clientnames._1,
        if (own("id") != null) value(own("id")) else FeatureOptions.foptStr(xopts, "clientid", ""))
      give(this.clientnames._2,
        if (own("secret") != null) value(own("secret")) else FeatureOptions.foptStr(xopts, "clientsecret", ""))
      if (own("scope") != null) this.xscope = value(own("scope")) match {
        case s: String => s
        case _ => ""
      }
    }
    else if (this.xactive) {
      give(this.refreshname,
        if (own("refresh") != null) value(own("refresh")) else FeatureOptions.foptStr(xopts, "refresh", ""))
    }

    if (seated.nonEmpty) {
      entries += SecretsFeature.givenStore(seated)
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
    // A bare request carries nothing of the client's: no credential is
    // resolved, placed or refreshed for it.
    if (Origin.bareOf(ctx, url, fetchdef) != null) return inner(ctx, url, fetchdef)

    // Fail-closed, at the ONE seam every wire path crosses. A provider ERROR
    // refuses the request WITH THE PROVIDER'S OWN error - never an
    // unauthenticated send.
    if (this.initerr != null) throw this.initerr

    // A call that passes the client's one credential itself needs nothing
    // resolved or refreshed for it.
    val own = PrepareHeaders.ownNames(ctx)
    val owned = owns(own, this.target)
    if (this.lone && owned) {
      PrepareHeaders.registerQuery(this.rootctx, url)
      return inner(ctx, url, fetchdef)
    }
    resolve()
    renew()

    // Inject the resolved credential into THIS request, where prepareAuth
    // placed the credential option; the chain-resolved value lives in feature
    // state instead, so the wrapper writes it here - same construction, same
    // suppression rules - and the shared options map stays untouched.
    val token = credential()
    val sendurl = place(own, url, fetchdef, token)
    PrepareHeaders.registerQuery(this.rootctx, sendurl)

    // A refusal of the call's own credential is not one of an expired token.
    if (!this.xactive || owned) inner(ctx, sendurl, fetchdef)
    else withrefresh(ctx, sendurl, fetchdef, inner, token)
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
  private def resolve(): Unit = {
    var mine = false
    val call = lock.synchronized {
      if (this.settled) null
      else if (this.resolving != null) this.resolving
      else {
        mine = true
        this.resolving = new CompletableFuture[Unit]()
        this.resolving
      }
    }
    if (call == null) return
    if (mine) {
      val result = try Right(Threads.apart(() => resolveonce())) catch { case err: Throwable => Left(err) }
      lock.synchronized {
        if (this.docache && result.getOrElse(false)) this.settled = true
        this.resolving = null
      }
      result.fold(call.completeExceptionally, _ => call.complete(()))
    }
    SecretsFeature.outcome(call)
  }

  // Replaces a token past the life its refresh stated. A failed refresh
  // leaves the token held for the API to judge, as a failed refresh on a
  // refusal does.
  private def renew(): Unit = {
    val seen = lock.synchronized {
      if (0L != this.renewat && System.currentTimeMillis() >= this.renewat) this.refreshed else -1
    }
    if (0 <= seen) {
      try refreshNow(seen)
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

    // tryget returns None for a MISS and RAISES for an ERROR. That is the
    // whole miss-vs-error rule, and it is sekreto's, not this feature's. A
    // miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit.
    val resolved = this.names.toList.map { case (id, name) =>
      val found = this.sek.tryget(name)
      register(found.orNull)
      (id, found)
    }
    val hit = !resolved.exists { case (id, found) => found.isEmpty && this.sends.contains(id) }
    lock.synchronized {
      for ((id, found) <- resolved) found match {
        case Some(v) => this.held.put(id, v)
        case None => this.held.remove(id)
      }
    }

    if (this.xactive && this.xclient) {
      val id = secret(this.clientnames._1)
      val key = secret(this.clientnames._2)
      lock.synchronized {
        this.clientid = id
        this.clientsecret = key
      }
      return hold() && hit
    }

    if (!this.xactive) {
      // An UNCACHED miss after an earlier hit is a revocation: the chain now
      // says no provider has the secret, so the resolved value must not keep
      // going out on the wire. (An explicit credential OPTION is never lost
      // here - it seats FIRST in the chain as the `options` provider, so the
      // chain HITS while one is set.)
      lock.synchronized {
        this.cred = if (this.tokenid == null) "" else this.held.getOrElse(this.tokenid, "")
      }
      return hit
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later refresh, asked for by its record's id and then by the
    // credential's name. A miss is not fatal here - the credential the caller
    // set may already be a usable access token, and the API is what gets to
    // say whether it does. A chain that answers as before leaves the token an
    // exchange gave in place of this one.
    var found = this.sek.tryget(this.refreshname)
    if (found.isEmpty && "" != this.secretname && this.secretname != this.refreshname) {
      found = this.sek.tryget(this.secretname)
    }
    register(found.orNull)
    val stored = found.getOrElse("")
    lock.synchronized {
      if (stored != this.stored) {
        this.stored = stored
        this.refresh = stored
      }
    }

    hold() && hit
  }

  private def secret(name: String): String = {
    val found = this.sek.tryget(name)
    register(found.orNull)
    found.getOrElse("")
  }

  private def hold(): Boolean = {
    // A starting access token supplied as the OPTION.
    val starting = if (this.tokenid == null) "" else optstr(this.tokenid)
    val (held, seen) = lock.synchronized {
      if ("" == this.cred) this.cred = starting
      (this.cred, this.refreshed)
    }

    // A token held is spent: if it is stale the API answers with an expiry
    // status and the wrapper refreshes it, which is the same path expiry
    // takes anyway.
    if ("" == held) refreshNow(seen)

    true
  }

  // Refresh the token and try the request again when the API says the current one
  // is spent.
  //
  // The retry rewrites the credential where the synchronous prepareAuth
  // placed it before this request left, holding the token that just failed:
  // a header or the cookie IN PLACE on the fetchdef, or the query of the URL
  // sent again. Rebuilt the way prepareAuth builds it, from the same options
  // auth name and prefix, so the two cannot drift.
  //
  // `placed` is the token the request carries, which is what tells a stale
  // refusal apart from a fresh one.
  private def withrefresh(
    ctx: Context,
    url: String,
    fetchdef: JMap[String, Object],
    inner: FetcherFn,
    placed: String,
  ): Object = {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!authon()) {
      return inner(ctx, url, fetchdef)
    }

    var sendurl = url
    var sent = fetchdef
    var used = placed
    var attempt = 0
    while (true) {
      val res = inner(ctx, sendurl, sent)

      if (attempt >= this.xretries || !spent(res)) return res

      // Another request may have refreshed a token since this one's was
      // placed. Use what is current before refreshing: a second exchange for a
      // token that is already fresh is wasted, and on a provider that
      // invalidates the previous credential on issuance it breaks the first
      // request's own retry.
      val (current, seen) = lock.synchronized { (this.cred, this.refreshed) }
      val token =
        if ("" != current && current != used) current
        else {
          try refreshNow(seen)
          catch {
            // The refresh failed: answer with the API's own refusal rather
            // than this one. The caller asked for data, and the refusal is
            // the more useful of the two - the exchange error is a symptom.
            case _: RuntimeException => null
          }
        }

      if (token == null) return res

      Fetcher.closeBody(res)
      // The token is renewed for the calls after this one even where its stream is spent.
      val (body, gone) = Transfer.resendBody(sent)
      if (gone) throw Transfer.bodySpent(ctx, res, null, "repeated with the new token")
      if (body != null) {
        sent = new LinkedHashMap[String, Object](sent)
        sent.put("body", body)
      }
      sendurl = reauth(sendurl, sent, this.target, token)
      used = token
      attempt += 1
    }

    null
  }

  private def spent(res: Object): Boolean = {
    val status = FeatureOptions.fresStatus(res)
    if (0 > status) false else this.xstatuses.contains(status)
  }

  // Puts what the chain resolved, and the exchange refreshed, where prepareAuth
  // placed each scheme's credential, over what the caller set under a scheme's
  // name and beside what the call passes: `cred` for the scheme it goes to,
  // each other scheme's record. The hmac feature reads a signing scheme's
  // records itself, beneath this wrapper.
  private def place(own: List[String], url: String, fetchdef: JMap[String, Object], cred: String): String = {
    val signing = java.lang.Boolean.TRUE == OptionUtility.featureOption(this.rootctx, "hmac", "active")
    val targeted = if (this.target == null) null else this.target.get("name")
    def tokenOf(scheme: JMap[String, Object]): String = {
      val id = OptionUtility.slotId(scheme)
      if (targeted != null && targeted == scheme.get("name")) cred
      else if ("hmac" == scheme.get("kind") || id == null) ""
      else lock.synchronized { this.held.getOrElse(id, "") }
    }
    val (placed, lacking) = OptionUtility.setSchemes(OptionUtility.declaredSet(this.rootctx))
      .filter(scheme => !(signing && "hmac" == scheme.get("kind")) && !owns(own, scheme))
      .map(scheme => (scheme, tokenOf(scheme)))
      .partition { case (_, token) => "" != token }

    if (placed.isEmpty || !authon()) return url
    val headers = headersOf(fetchdef)
    var sendurl = url
    for (name <- PrepareHeaders.dropCaller(this.rootctx,
        if (headers == null) new LinkedHashMap[String, Object]() else headers, own, lacking.map(_._1))) {
      sendurl = SecretsFeature.requery(sendurl, name, null)
    }
    for ((scheme, token) <- placed) sendurl = reauth(sendurl, fetchdef, scheme, token)
    sendurl
  }

  // Whether a call passes a scheme's credential itself.
  private def owns(own: List[String], scheme: JMap[String, Object]): Boolean =
    scheme != null && PrepareHeaders.schemeNames(this.rootctx, List(scheme), this.lone)
      .exists(name => own.contains(name))

  private def headersOf(fetchdef: JMap[String, Object]): JMap[String, Object] =
    if (fetchdef == null) null else Helpers.toMapAny(fetchdef.get("headers"))

  // A scheme's credential where prepareAuth places it: a header, the query of
  // the URL sent, or the cookie. A set of one scheme takes the client's
  // auth.name and auth.prefix options; several, the scheme's own.
  // CALLED UNDER NO LOCK: it touches this request's own fetchdef and reads
  // options fixed at construction, neither of which is shared mutable state.
  private def reauth(url: String, fetchdef: JMap[String, Object], scheme: JMap[String, Object],
      token: String): String = {
    val auth = if (scheme == null) null else Helpers.toMapAny(scheme.get("auth"))
    def authstr(key: String): String = (if (auth == null) null else auth.get(key)) match {
      case s: String => s
      case _ => ""
    }
    val named = if (this.lone) optstr("auth.name") else ""
    val name = if ("" != named) named else if ("" != authstr("name")) authstr("name") else "Authorization"
    val prefix = if (this.lone) optstr("auth.prefix") else authstr("prefix")
    val value = if (scheme != null && "basic" == scheme.get("kind")) pair(scheme, token) else token

    if ("query" == authstr("in")) return SecretsFeature.requery(url, name, value)
    val headers = headersOf(fetchdef)
    if (headers == null) return url
    if ("cookie" == authstr("in")) {
      PrepareHeaders.setCookies(headers, PrepareHeaders.sentCookies(headers, List(name)) :+ (name + "=" + value))
    }
    else {
      // The header prepareAuth wrote, lower-cased.
      PrepareHeaders.dropHeaders(headers, List(name))
      headers.put(name.toLowerCase(java.util.Locale.ROOT), if ("" == prefix) value else prefix + " " + value)
    }
    url
  }

  // Under Basic the token is the user half: prepareAuth's pair.
  private def pair(scheme: JMap[String, Object], token: String): String = {
    val pass = OptionUtility.heldOption(this.rootctx, OptionUtility.slotId(scheme, "pass")) match {
      case s: String => s
      case _ => ""
    }
    val pair = Base64.getEncoder.encodeToString((token + ":" + pass).getBytes(StandardCharsets.UTF_8))
    register(pair)
    pair
  }

  // ---- the access-token exchange -----------------------------------------

  // Refresh an access token and publish it, one refresh at a time. A request
  // that needs a token while a refresh runs takes its token or its error, and
  // so does one that found it needed a token (when `seen` refreshes had ended)
  // before a refresh ended.
  private def refreshNow(seen: Int): String = {
    // TEST MODE REFRESHES NOTHING. The test feature replaces the transport so no
    // request leaves the process; an exchange here would be the one HTTP
    // call it could not stop, and it would need a live token endpoint for a
    // suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer makeOptions gives a
    // required server variable, for the same reason.
    if ("live" != this.client.mode) {
      val token = "test-" + this.xresponse
      register(token)
      lock.synchronized { this.cred = token }
      return token
    }

    var mine = false
    val shared = lock.synchronized {
      if (this.refreshing != null) this.refreshing
      else if (this.refreshed != seen) this.last
      else {
        mine = true
        this.refreshing = new CompletableFuture[String]()
        this.refreshing
      }
    }
    if (mine) {
      val result = try Right(Threads.apart(() => refreshonce())) catch { case err: Throwable => Left(err) }
      lock.synchronized {
        this.refreshing = null
        this.last = shared
        this.refreshed += 1
        for (got <- result) {
          this.cred = got.token
          this.renewat = got.renewat
          // Not in place of one the store gave since the exchange began.
          if (got.next != null && got.sent == this.refresh) this.refresh = got.next
        }
      }
      result.fold(shared.completeExceptionally, got => shared.complete(got.token))
    }
    SecretsFeature.outcome(shared)
  }

  private def refreshonce(): SecretsFeature.Refreshed = {
    val (refresh, clientid, clientsecret) =
      lock.synchronized { (this.refresh, this.clientid, this.clientsecret) }

    // Each named by the option the caller sets it with.
    def pathOf(key: String, fallback: String): String = {
      val id = if (this.target != null && this.name == this.target.get("feature")) slotOf(this.target, key) else null
      val option = if (id == null) null else OPTION.get(id)
      if (option != null) option.path else OptionUtility.featurePath("secrets", fallback)
    }
    if (this.xclient) {
      for ((held, name, at) <- List(
        (clientid, this.clientnames._1, pathOf("id", "exchange.clientid")),
        (clientsecret, this.clientnames._2, pathOf("secret", "exchange.clientsecret")),
      ) if "" == held) {
        throw new SekretoError(
          "secrets: no client credentials: the provider chain has no '" + name +
            "', and " + at + " is unset")
      }
    }
    else if ("" == refresh) {
      throw new SekretoError(
        "secrets: no refresh token: the provider chain has no '" + this.refreshname +
          (if ("" != this.secretname && this.secretname != this.refreshname) "' or '" + this.secretname else "") +
          "', and " + pathOf("refresh", "exchange.refresh") + " is unset")
    }

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    val base = optstr("base").replaceAll("/+$", "")
    val url = if ("" != this.xurl) this.xurl else base + "/" + this.xpath.replaceAll("^/+", "")

    // The body is MARSHALLED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or newline
    // must arrive as that literal value, not as malformed JSON.
    val bodymap = new LinkedHashMap[String, Object]()
    bodymap.put(this.xrequest, refresh)
    val flags = new LinkedHashMap[String, Object]()
    flags.put("indent", java.lang.Integer.valueOf(0))

    val headers = new LinkedHashMap[String, Object]()
    if (this.xclient) {
      headers.put("content-type", "application/x-www-form-urlencoded")
      headers.put("authorization", "Basic " + clientpair(clientid, clientsecret))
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
      Fetcher.closeBody(res)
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
      Fetcher.closeBody(res)
      throw new SekretoError(
        "secrets: token exchange failed: " + status + " from " + url)
    }

    val read = res.get("json").isInstanceOf[Supplier[_]]
    val body = res.get("json") match {
      case sup: Supplier[_] => sup.asInstanceOf[Supplier[Object]].get()
      case _ => res.get("body")
    }

    val answer = body match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => new LinkedHashMap[String, Object]()
    }
    val token = answer.get(this.xresponse) match {
      case s: String => s
      case _ => ""
    }

    if (!read) Fetcher.closeBody(res)

    if ("" == token) {
      throw new SekretoError(
        "secrets: token exchange returned no '" + this.xresponse +
          "' field from " + url)
    }

    register(token)

    // The endpoint may refuse the token sent from now on, or revoke both.
    val fresh = if (this.xclient) null else reissued(answer)
    register(fresh)
    SecretsFeature.Refreshed(token, SecretsFeature.expiry(answer.get("expires_in")), refresh, fresh)
  }

  // The refresh token an answer gives in place of the one sent, by the name
  // that one had, else `refresh_token`. An exchange can also send a key or a
  // password, which it is asked with again whatever the answer holds.
  private def reissued(answer: JMap[String, Object]): String =
    if (!this.xrequest.toLowerCase(Locale.ROOT).contains("refresh")) null
    else List(this.xrequest, "refresh_token").filter(_ != this.xresponse).map(answer.get)
      .collectFirst { case next: String if next.nonEmpty => next }.orNull

  // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  private def clientpair(clientid: String, clientsecret: String): String = {
    val joined = SecretsFeature.formPart(clientid) + ":" + SecretsFeature.formPart(clientsecret)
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

  // The id of the option a slot of the scheme reads.
  private def slotOf(scheme: JMap[String, Object], key: String): String =
    Helpers.toMapAny(scheme.get("slot")) match {
      case null => null
      case slot => slot.get(key) match {
        case id: String => id
        case _ => null
      }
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

  // What an exchange gave: a token, its renewal time, the refresh token it sent
  // and, where the endpoint gave one, the one to send next.
  private final case class Refreshed(token: String, renewat: Long, sent: String, next: String)

  // What a shared call ended with: its value, or its error thrown again.
  private def outcome[T](call: CompletableFuture[T]): T = {
    val ended = new CountDownLatch(1)
    call.whenComplete((_, _) => ended.countDown())
    try {
      Threads.await(ended, Long.MaxValue, null)
      call.join()
    }
    catch {
      case err: CompletionException if err.getCause != null => throw err.getCause
      case _: InterruptedException =>
        Thread.currentThread().interrupt()
        throw new SekretoError("secrets: interrupted while resolving")
    }
  }

  private val GRANT_CLIENT = "client_credentials"

  // An env store holds these as CLIENT_ID and CLIENT_SECRET.
  private val CLIENT_ID = "client.id"
  private val CLIENT_SECRET = "client.secret"

  // The credentials given in code, each under its record's own name: a store
  // keyed as the environment would meet two records whose names differ in `.` and `_`.
  private def givenStore(values: ListMap[String, String]): Provider = new Provider {
    def lookup(name: String): Option[String] = values.get(name)
    def describe(): String = "options"
  }

  // Renewed a minute early, as sekreto renews its own tokens, and never
  // within a second of the refresh. A response without expires_in sets no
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
    val (bare, query, fragment) = MakeUrl.partUrl(url)
    val pairs = if (query.length < 2) Array.empty[String] else query.substring(1).split("&", -1)
    val first = pairs.indexWhere(pair => key == pair.split("=", 2)(0))
    val kept = ListBuffer.from(pairs.filter(pair => key != pair.split("=", 2)(0)))
    if (token != null) kept.insert(if (first < 0) kept.length else first, key + "=" + Struct.escurl(token))
    bare + (if (kept.isEmpty) "" else "?" + kept.mkString("&")) + fragment
  }
}
