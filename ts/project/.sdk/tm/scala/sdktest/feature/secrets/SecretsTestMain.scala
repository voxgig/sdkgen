// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) - the
// scala port of tm/go/test/feature/secrets/secrets_feature_test.go.
//
// The contract under test: the credential OPTION the client's scheme binds
// keeps its exact meaning and always wins, because SecretsFeature places it
// FIRST in the provider chain (a provider named `options`) -
// explicit-beats-lookup falls out of sekreto's first-hit rule rather than
// from special-case logic. With the feature inactive nothing changes at all.
// With it active and the option unset, the chain supplies the credential
// instead.
//
// EVERY ASSERTION IS ON THE WIRE. Each case builds a LIVE client whose
// `system.fetch` is the recorder below, so the thing being counted IS the
// transport - not a harness mock that replaced it. That distinction is the
// whole difference between a fail-closed test and a test that would pass on
// an SDK with no secrets feature at all: under the test-mode harness the
// TestFeature swaps `ctx.utility.fetcher` for its own in-memory mock, so a
// counter hung off `system.fetch` is never reached and "no request went out"
// holds vacuously. So each fail-closed case carries a CONTROL leg - the same
// construction with a WORKING provider - which must reach the same recorder
// exactly once, and the refusal is matched on the PROVIDER'S OWN message so
// that an unrelated failure cannot stand in for fail-closed.
//
// The feature is CONSTRUCTED DIRECTLY and handed in through the `extend`
// option when the generated config did not already install it, so these
// tests hold in any generated tree - whether or not the project's model
// activated the feature.
//
// This file lives in the `feature/` container on purpose: it is per-feature
// source, and travels with the feature.

import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Base64, LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.{CountDownLatch, ForkJoinPool, TimeUnit}
import java.util.concurrent.atomic.{AtomicBoolean, AtomicReference}
import java.util.concurrent.locks.ReentrantLock
import java.util.function.{BiFunction, Supplier}

import scala.collection.mutable.ListBuffer

import SCALAPACKAGE.core._
import SCALAPACKAGE.feature._
import SCALAPACKAGE.utility.{Fetcher, Json, OptionUtility}

object SecretsTestMain {

  // ---- assertion harness --------------------------------------------------

  private var npass = 0
  private val failures = new ArrayList[String]()

  // An SDK generated without the feature has no option for what a refresh spends.
  private def spends(id: String): Boolean = {
    val taken = SdkTestSupport.takesOption(id)
    if (!taken) println("SKIP secrets: this SDK has no option " + id)
    taken
  }

  // The scheme these clients use, the option it reads its credential from,
  // and the name a memory or env store holds that secret under.
  private lazy val SCHEME: JMap[String, Object] = SdkTestSupport.schemeOf(keyed(null))
  private lazy val KEY: String = SdkTestSupport.slotIds(SCHEME).headOption.getOrElse("apikey")
  private lazy val ENVKEY: String = com.voxgig.sekreto.envkey(KEY, None)

  private def pairs(map: JMap[String, Object]): List[(String, Object)] = {
    val out = ListBuffer.empty[(String, Object)]
    map.forEach((k, v) => out += (k -> v))
    out.toList
  }

  // The credential at its option, for the scheme these clients use.
  private def cred(value: Object, second: Object = null): List[(String, Object)] =
    pairs(SdkTestSupport.credential(value, second, SCHEME))

  private def credOption(client: ProjectNameSDK): String =
    OptionUtility.walk(client.options(), SdkTestSupport.pathOf(KEY)) match {
      case s: String => s
      case _ => ""
    }

  // Where the credential travels, as the scheme places it, and under the
  // DEFAULT client's auth.name, a header's lower-cased. Read from a default
  // client because a test switching auth off leaves no name to read.
  private lazy val CREDIN: String =
    (if (SCHEME == null) null else SCHEME.get("auth")) match {
      case auth: JMap[_, _] => auth.get("in") match {
        case s: String if s.nonEmpty => s
        case _ => "header"
      }
      case _ => "header"
    }

  private lazy val CREDNAME: String =
    SdkTestSupport.atHome(ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(keyed(null))).options())
      .get("auth") match {
      case auth: JMap[_, _] => auth.asInstanceOf[JMap[String, Object]].get("name") match {
        case s: String if s.nonEmpty => if ("header" == CREDIN) s.toLowerCase(java.util.Locale.ROOT) else s
        case _ => "authorization"
      }
      case _ => "authorization"
    }

  // The credential a request carries where the scheme places it. A request
  // carrying it more than once reads as every copy, joined, so one still
  // holding the refused credential fails.
  private def placed(url: String, headers: JMap[String, Object]): Option[String] = {
    val found = ListBuffer.empty[String]
    if ("query" == CREDIN) {
      val at = if (url == null) -1 else url.indexOf('?')
      for (pair <- if (at < 0) Array.empty[String] else url.substring(at + 1).split("&")) {
        val kv = pair.split("=", 2)
        if (CREDNAME == URLDecoder.decode(kv(0), StandardCharsets.UTF_8)) {
          found += URLDecoder.decode(if (1 < kv.length) kv(1) else "", StandardCharsets.UTF_8)
        }
      }
    }
    else if ("cookie" == CREDIN) {
      val cookie = if (headers == null) null else headers.get("cookie")
      for (piece <- if (cookie == null) Array.empty[String] else String.valueOf(cookie).split(";")) {
        val kv = piece.trim.split("=", 2)
        if (CREDNAME == kv(0)) found += (if (1 < kv.length) kv(1) else "")
      }
    }
    else if (headers != null && headers.containsKey(CREDNAME)) {
      found += (headers.get(CREDNAME) match { case s: String => s; case _ => "" })
    }
    if (found.isEmpty) None else Some(found.mkString(", "))
  }

  private def credentialOf(fetchdef: JMap[String, Object]): Option[String] =
    placed(fetchdef.get("url") match { case s: String => s; case _ => null },
      fetchdef.get("headers") match {
        case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
        case _ => null
      })

  private def pass(): Unit = { npass += 1 }
  private def fail(name: String, msg: String): Unit = failures.add(name + ": " + msg)
  private def check(name: String, cond: Boolean, msg: String): Unit =
    if (cond) pass() else fail(name, msg)
  private def eqs(name: String, exp: String, act: String): Unit =
    check(name, exp == act, "expected \"" + exp + "\", got \"" + act + "\"")
  private def eqs(name: String, exp: String, act: String, why: String): Unit =
    check(name, exp == act,
      "expected \"" + exp + "\", got \"" + act + "\" - " + why)
  private def eqi(name: String, exp: Int, act: Int): Unit =
    check(name, exp == act, "expected " + exp + ", got " + act)

  // The form prepareAuth writes, from the DEFAULT client's auth: under Basic
  // the token is the user half of the encoded pair, and a prefix is
  // space-joined. The query and the cookie take the key as it is.
  private lazy val CREDFORM: (String, Boolean) =
    if ("header" != CREDIN) ("", false)
    else SdkTestSupport.atHome(ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(keyed(null))).options())
      .get("auth") match {
      case auth: JMap[_, _] =>
        (auth.get("prefix") match { case s: String => s; case _ => "" },
          SCHEME != null && "basic" == SCHEME.get("kind"))
      case _ => ("", false)
    }

  // The header value prepareAuth writes for a token.
  private def credential(token: String, secret: String): String = {
    val value =
      if (CREDFORM._2) Base64.getEncoder.encodeToString((token + ":" + secret).getBytes(StandardCharsets.UTF_8))
      else token
    if ("" == CREDFORM._1) value else CREDFORM._1 + " " + value
  }

  private def credentialIs(name: String, header: String, token: String, secret: String = ""): Unit =
    eqs(name, credential(token, secret), if (header == null) "" else header,
      "the " + CREDIN + " " + CREDNAME + " carries " + token)

  // ---- the recording transport --------------------------------------------
  //
  // system.fetch for a LIVE client: one status per API call (the last
  // repeating), plus a token endpoint for the exchange cases.

  final class Wire {
    val calls = new ArrayList[JMap[String, Object]]()
    var apistatus: List[Int] = List(200)
    var tokens: List[String] = List("ACCESS01", "ACCESS02", "ACCESS03")
    var tokenpath: String = "auth/token"
    var respfield: String = "access_token"
    var tokenstatus: List[Int] = List(200)
    // The expires_in each token answer states, when set.
    var expires: Option[Int] = None

    private var issued = 0
    private var apicalls = 0
    private var tokencalls = 0

    val fetch: BiFunction[String, JMap[String, Object], Object] =
      (url: String, fetchdef: JMap[String, Object]) => this.synchronized {
        val headers = fetchdef.get("headers") match {
          case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
          case _ => new LinkedHashMap[String, Object]()
        }
        val call = new LinkedHashMap[String, Object]()
        val auth = placed(url, headers)
        call.put("url", url)
        call.put("has", java.lang.Boolean.valueOf(auth.isDefined))
        call.put("auth", auth.getOrElse(""))
        call.put("values", headers.values().toArray.map(v => String.valueOf(v)).mkString("\n"))
        call.put("body", fetchdef.get("body") match { case s: String => s; case _ => "" })
        call.put("redirect", fetchdef.get("redirect"))
        call.put("ctype", headers.get("content-type"))
        call.put("authz", headers.get("authorization"))
        // Each header by lower-cased name, a name spelled twice joined.
        val lowered = new LinkedHashMap[String, String]()
        headers.forEach((k, v) => lowered.merge(k.toLowerCase(java.util.Locale.ROOT), String.valueOf(v),
          (one: String, two: String) => one + ", " + two))
        call.put("headers", lowered)
        calls.add(call)

        if (url.endsWith("/" + tokenpath)) {
          val status = tokenstatus(math.min(tokencalls, tokenstatus.length - 1))
          tokencalls += 1
          val token = tokens(math.min(issued, tokens.length - 1))
          issued += 1
          val payload = new LinkedHashMap[String, Object]()
          if (200 <= status && 300 > status) payload.put(respfield, token)
          else payload.put("error", "nope")
          expires.foreach(seconds => payload.put("expires_in", java.lang.Integer.valueOf(seconds)))
          response(status, payload)
        } else {
          val status = apistatus(math.min(apicalls, apistatus.length - 1))
          apicalls += 1
          val payload = new LinkedHashMap[String, Object]()
          payload.put("ok", java.lang.Boolean.valueOf(400 > status))
          response(status, payload)
        }
      }

    private def response(status: Int, data: JMap[String, Object]): JMap[String, Object] = {
      val js: Supplier[Object] = () => data
      val out = new LinkedHashMap[String, Object]()
      out.put("status", java.lang.Integer.valueOf(status))
      out.put("statusText", if (400 <= status) "ERR" else "OK")
      out.put("headers", new LinkedHashMap[String, Object]())
      out.put("json", js)
      out
    }

    private def matching(token: Boolean): List[JMap[String, Object]] = {
      val out = ListBuffer.empty[JMap[String, Object]]
      val it = calls.iterator()
      while (it.hasNext) {
        val c = it.next()
        val url = c.get("url") match { case s: String => s; case _ => "" }
        if (url.endsWith("/" + tokenpath) == token) out += c
      }
      out.toList
    }

    // Only the calls that went to the API, and only those that went to the
    // token endpoint.
    def api(): List[JMap[String, Object]] = matching(false)
    def token(): List[JMap[String, Object]] = matching(true)

    def authof(call: JMap[String, Object]): String =
      call.get("auth") match { case s: String => s; case _ => "" }
    def hasauth(call: JMap[String, Object]): Boolean =
      java.lang.Boolean.TRUE == call.get("has")

    // What went out, for a failure message that names the leak rather than
    // just its count.
    def report(): String =
      api().map(c => String.valueOf(c.get("url")) + " auth=\"" + authof(c) + "\"")
        .mkString(", ")
  }

  // ---- small builders ------------------------------------------------------

  private val ENVPREFIX = "PROJECTENV_TEST_SECRETS_"
  private val BASE = "http://secrets.test/api"

  private def jmap(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  private def jlist(xs: Object*): JList[Object] = {
    val l = new ArrayList[Object]()
    xs.foreach(l.add)
    l
  }

  private def sdkopts(w: Wire, extra: (String, Object)*): JMap[String, Object] = {
    val opts = jmap("base" -> BASE, "system" -> jmap("fetch" -> w.fetch))
    extra.foreach { case (k, v) => opts.put(k, v) }
    keyed(opts)
  }

  // Where the API's scheme signs, each client is pinned to one placing a key.
  private def keyed(opts: JMap[String, Object]): JMap[String, Object] = {
    val pinned = SdkTestSupport.keyed(opts)
    if (null == pinned) opts else pinned
  }

  // Options with the feature off, whatever the project's model says.
  private def inactive(opts: (String, Object)*): JMap[String, Object] =
    jmap((opts :+ ("feature" -> jmap("secrets" -> jmap("active" -> java.lang.Boolean.FALSE))))*)

  // The feature options: a chain of one MEMORY store unless a case says
  // otherwise. `memory` rather than `env` because a JVM cannot set its own
  // environment - see the `env` case at the end, which proves the env
  // built-in is live by reading a variable that is already there.
  private def secretsOpts(providers: JList[Object], extra: (String, Object)*): JMap[String, Object] = {
    val fopts = jmap(
      "active" -> java.lang.Boolean.TRUE,
      "providers" -> providers,
    )
    extra.foreach { case (k, v) => fopts.put(k, v) }
    jmap("secrets" -> fopts)
  }

  private def memchain(values: (String, Object)*): JList[Object] =
    jlist(jmap("kind" -> "memory", "values" -> jmap(values*)))

  private def secretsFeatureOf(client: ProjectNameSDK): SecretsFeature = {
    val it = client.features.iterator()
    while (it.hasNext) it.next() match {
      case sf: SecretsFeature => return sf
      case _ =>
    }
    null
  }

  // Build the client and ADOPT the feature via `extend` ONLY when the
  // generated config does not carry it - when this SDK was generated with
  // `secrets` model-active the ordinary factory path builds the instance,
  // and adding a second via extend would DOUBLE the feature: two transport
  // wraps, two resolutions, and a token refresh the assertions could not
  // account for. The config decides, not a trial client: one switching on a
  // feature its config lacks is refused. (go's withSecrets and py's
  // _has_feature guard the same way.)
  private def withSecrets(build: Boolean => ProjectNameSDK): ProjectNameSDK =
    build(!secretsInConfig())

  private def secretsClient(w: Wire, extra: (String, Object)*): ProjectNameSDK =
    withSecrets { extend =>
      val opts = sdkopts(w, extra*)
      if (extend) opts.put("extend", jlist(new SecretsFeature()))
      SdkTestSupport.extendedClient(opts)
    }

  private def testModeClient(w: Wire, extra: (String, Object)*): ProjectNameSDK =
    withSecrets { extend =>
      val opts = sdkopts(w, extra*)
      if (extend) opts.put("extend", jlist(new SecretsFeature()))
      SdkTestSupport.extendedClient(opts, o => ProjectNameSDK.testSDK(null, o))
    }

  // ---- driving real entity operations --------------------------------------
  //
  // The calls are read off the SDK's config, because no project's entity
  // names are known to a TEMPLATE. Each op's own outcome is irrelevant (no
  // seeded data, a scripted response); an op may fail before it reaches the
  // transport, which is why several may need driving.

  // Raised by a case that calls an operation where this SDK declares none.
  private final class Skipped(reason: String) extends RuntimeException(reason)

  // Drive entity ops until `stop` reports the state the case is waiting for.
  // Returns the last error thrown by an op, which is where a fail-closed
  // refusal surfaces on the entity path.
  private def driveUntil(client: ProjectNameSDK, stop: () => Boolean): (Boolean, String) = {
    val calls = SdkTestSupport.calls(client)
    if (calls.isEmpty) throw new Skipped(SdkTestSupport.UNCALLED)
    var lasterr = ""
    var done = false
    // A plain while, not a for-comprehension: a `return` out of a
    // for-comprehension is a NON-LOCAL return, which scala 3 has deprecated.
    var index = 0
    while (!done && index < calls.length) {
      try calls(index)()
      catch { case err: Throwable => lasterr = errtext(err) }
      if (stop()) done = true
      index += 1
    }
    (done, lasterr)
  }

  // An op's failure, with its causes: an SdkError names the operation and
  // carries the underlying refusal beneath it.
  private def errtext(err: Throwable): String = {
    val out = new StringBuilder()
    var cur: Throwable = err
    var depth = 0
    while (cur != null && depth < 8) {
      out.append(String.valueOf(cur.getMessage)).append(" | ")
      cur = cur.getCause
      depth += 1
    }
    out.toString
  }

  // Drive until ONE request reaches the recorder.
  private def driveOneCall(client: ProjectNameSDK, w: Wire): Boolean = {
    val before = w.api().length
    driveUntil(client, () => before < w.api().length)._1
  }

  // ---- providers written in code -------------------------------------------

  final class CodeProvider(
    val answer: String => Option[String],
    val label: String = "custom",
  ) extends com.voxgig.sekreto.Provider {
    val asked = new ArrayList[String]()
    override def lookup(name: String): Option[String] = {
      asked.add(name)
      answer(name)
    }
    override def describe(): String = label + ":test"
  }

  private def broken(): CodeProvider =
    new CodeProvider(_ => throw new com.voxgig.sekreto.SekretoError("vault unreachable"), "broken")

  private def working(token: String): CodeProvider =
    new CodeProvider(name => if (KEY == name) Some(token) else None, "working")

  // =========================================================================
  // The feature-inactive baseline: bit-identical behaviour.

  private def testInactive(): Unit = {
    val client = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(keyed(inactive(cred("OPTKEY01")*))))
    val fetchdef = client.prepare(jmap("path" -> "/"))
    credentialIs("inactive.credential", credentialOf(fetchdef).orNull, "OPTKEY01")

    check("inactive.nofeature", null == secretsFeatureOf(client),
      "the feature is switched off: it must not be installed")

    val bare = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(keyed(inactive())))
    val found = credentialOf(bare.prepare(jmap("path" -> "/")))
    check("inactive.nocredential", found.isEmpty,
      "unexpected " + CREDIN + " " + CREDNAME + ": " + found.getOrElse(""))
  }

  // =========================================================================
  // The chain, driven through real entity operations.

  private def testOptionWins(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      (cred("OPTKEY01") :+ ("feature" -> secretsOpts(memchain(ENVKEY -> "CHAINKEY01"))))*)

    check("chain.optionwins.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) {
      credentialIs("chain.optionwins", w.authof(w.api().head), "OPTKEY01")
    }

    // The explicit option is a real STORE, not a special case: a directed
    // read names it like any other.
    val sf = secretsFeatureOf(client)
    check("chain.optionwins.feature", null != sf, "the extend seam did not install the feature")
    if (null != sf && null != sf.sekreto()) {
      eqs("chain.optionwins.store", "OPTKEY01",
        sf.sekreto().tryfrom("options", KEY).getOrElse(""))
    }
  }

  private def testOmittedDefers(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      "feature" -> secretsOpts(memchain(ENVKEY -> "CHAINKEY02")))

    // Before any op, nothing has been resolved.
    eqs("chain.omitted.unresolved", "", secretsFeatureOf(client).credential())

    check("chain.omitted.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) credentialIs("chain.omitted", w.authof(w.api().head), "CHAINKEY02")

    // Resolution happens AT THE TRANSPORT - the one seam every wire path
    // crosses - so the credential is on the wire, not merely resolved. It is
    // held in FEATURE STATE; the options map is never mutated, so it stays
    // safe to read from every concurrent operation.
    eqs("chain.omitted.state", "CHAINKEY02", secretsFeatureOf(client).credential())
    eqs("chain.omitted.optionsfrozen", "", credOption(client))
  }

  private def testResolvedKeyPaired(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      (cred(null, "PASS01") :+ ("feature" -> secretsOpts(memchain(ENVKEY -> "CHAINKEY05"))))*)

    check("chain.paired.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) credentialIs("chain.paired", w.authof(w.api().head), "CHAINKEY05", "PASS01")
  }

  private def testCustomProvider(): Unit = {
    val w = new Wire()
    val prov = working("CUSTOM01")
    val client = secretsClient(w, "feature" -> secretsOpts(jlist(prov)))

    check("chain.custom.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) credentialIs("chain.custom", w.authof(w.api().head), "CUSTOM01")
    check("chain.custom.asked", prov.asked.toArray.toList == SdkTestSupport.slotIds(SCHEME),
      "the custom provider was asked " + prov.asked + ", want " + SdkTestSupport.slotIds(SCHEME))
  }

  // A spec given as a plain MAP - what a JSON config supplies. The scala
  // sekreto port has no map-taking SpecOf, so SecretsFeature converts the map
  // to plugin's value model itself; a shape that converter mishandles would
  // be lost in silence, which is why it is pinned here.
  private def testSpecFromMap(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      "feature" -> secretsOpts(jlist(jmap(
        "kind" -> "memory",
        "name" -> "config",
        "prefix" -> "CFG_",
        "values" -> jmap(("CFG_" + ENVKEY) -> "MAPPED01"),
      ))))

    check("chain.specmap.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) credentialIs("chain.specmap", w.authof(w.api().head), "MAPPED01")

    // Every field crossed: `name` made the store addressable, `prefix`
    // reached the provider (without it the value would not have been found).
    val sf = secretsFeatureOf(client)
    if (null != sf && null != sf.sekreto()) {
      eqs("chain.specmap.store", "MAPPED01",
        sf.sekreto().tryfrom("config", KEY).getOrElse(""))
    }
  }

  private def testMissLeavesHeaderOff(): Unit = {
    val w = new Wire()
    val client = secretsClient(w, "feature" -> secretsOpts(memchain("OTHER" -> "x")))

    check("chain.miss.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) {
      check("chain.miss", !w.hasauth(w.api().head),
        "a chain MISS must fall through to an unauthenticated request, got header \"" +
          w.authof(w.api().head) + "\"")
    }
  }

  private def testAuthOffSuppresses(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      (cred("OPTKEY01") ++ List(
        "auth" -> jmap("active" -> java.lang.Boolean.FALSE),
        "feature" -> secretsOpts(memchain(ENVKEY -> "CHAINKEY03"))))*)

    check("chain.authoff.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) {
      check("chain.authoff", !w.hasauth(w.api().head),
        "auth switched off must suppress the credential, got header \"" + w.authof(w.api().head) + "\"")
    }

    // The switch survives option validation rather than being replaced by
    // the spec's default.
    val active = OptionUtility.walk(SdkTestSupport.atHome(client.options()), "auth.active")
    check("chain.authoff.survives", java.lang.Boolean.FALSE == active,
      "options auth.active must stay false, got " + active)
  }

  // =========================================================================
  // FAIL CLOSED. A provider MISS falls through; a provider ERROR must fail
  // the operation. Conflating them turns a broken vault into a silent
  // unauthenticated request.

  private def testFailClosedEntity(): Unit = {
    val prov = broken()
    val w = new Wire()
    val client = secretsClient(w, "feature" -> secretsOpts(jlist(prov)))

    // THE RULE, asserted first so a regression reports the leak itself.
    val (_, err) = driveUntil(client, () => !prov.asked.isEmpty)
    check("failclosed.entity.asked", !prov.asked.isEmpty,
      "the chain was never consulted - this case proves nothing")
    eqi("failclosed.entity.silent " + w.report(), 0, w.api().length)
    check("failclosed.entity.message", err.contains("vault unreachable"),
      "the operation must fail with the PROVIDER'S OWN error, got: " + err)

    // CONTROL, which makes that zero mean REFUSED rather than UNWIRED: the
    // same construction with a WORKING provider must reach the same
    // transport, once, carrying the credential.
    val cw = new Wire()
    val control = secretsClient(cw, "feature" -> secretsOpts(jlist(working("RAWKEY01"))))
    check("failclosed.entity.control.drive", driveOneCall(control, cw),
      "the control request never reached system.fetch, so this case cannot " +
        "observe a request going out at all")
    eqi("failclosed.entity.control.count", 1, cw.api().length)
    if (cw.api().nonEmpty) {
      credentialIs("failclosed.entity.control.auth", cw.authof(cw.api().head), "RAWKEY01")
    }
  }

  // THE RAW PATHS, which run NO feature hooks at all. If resolution lived in
  // a PreSpec hook these would send an unauthenticated request and never
  // notice; they are covered because resolution is at the TRANSPORT.
  private def testFailClosedRaw(): Unit = {
    val allow = jmap("op" -> jlist("direct", "graphql"))

    // ---- direct()
    val w = new Wire()
    val client = secretsClient(w,
      "allow" -> allow,
      "feature" -> secretsOpts(jlist(broken())))
    val res = client.direct(jmap("path" -> "/thing"))

    eqi("failclosed.direct.silent " + w.report(), 0, w.api().length)
    check("failclosed.direct.refused", java.lang.Boolean.FALSE == res.get("ok"),
      "a broken chain must refuse the raw path fail-closed, got " + res)
    check("failclosed.direct.message",
      errtext(res.get("err").asInstanceOf[Throwable]).contains("vault unreachable"),
      "direct must report the PROVIDER'S OWN error, got: " + res.get("err"))

    // ---- graphql()
    val gw = new Wire()
    val gclient = secretsClient(gw,
      "allow" -> allow,
      "feature" -> secretsOpts(jlist(broken())))
    val gres = gclient.graphql("{ thing }", null, null)

    eqi("failclosed.graphql.silent " + gw.report(), 0, gw.api().length)
    check("failclosed.graphql.refused", java.lang.Boolean.FALSE == gres.get("ok"),
      "a broken chain must refuse graphql fail-closed, got " + gres)
    check("failclosed.graphql.message",
      errtext(gres.get("err").asInstanceOf[Throwable]).contains("vault unreachable"),
      "graphql must report the PROVIDER'S OWN error, got: " + gres.get("err"))

    // ---- CONTROL: the same construction, a working provider, one call each,
    // carrying the credential. Without this the two zeros above would also
    // hold for an SDK that never wires system.fetch at all.
    val cw = new Wire()
    val control = secretsClient(cw,
      "allow" -> allow,
      "feature" -> secretsOpts(jlist(working("RAWKEY02"))))

    val ok = control.direct(jmap("path" -> "/thing"))
    check("failclosed.direct.control.ok", java.lang.Boolean.TRUE == ok.get("ok"),
      "the control direct() failed: " + ok)
    eqi("failclosed.direct.control.count", 1, cw.api().length)
    if (cw.api().nonEmpty) {
      credentialIs("failclosed.direct.control.auth", cw.authof(cw.api().head), "RAWKEY02")
    }

    val gcw = new Wire()
    val gcontrol = secretsClient(gcw,
      "allow" -> allow,
      "feature" -> secretsOpts(jlist(working("RAWKEY03"))))
    gcontrol.graphql("{ thing }", null, null)
    eqi("failclosed.graphql.control.count", 1, gcw.api().length)
    if (gcw.api().nonEmpty) {
      credentialIs("failclosed.graphql.control.auth", gcw.authof(gcw.api().head), "RAWKEY03")
    }
  }

  // A chain that will not BUILD at all - an unknown provider kind, the shape
  // a typo or a plugin group the model did not select produces. Init cannot
  // fail construction the way ts's throwing init can, so the refusal has to
  // come from the transport gate; a feature that skipped wrapping on a failed
  // init would send every request unauthenticated instead, and no other case
  // here would notice.
  private def testFailClosedUnbuildableChain(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> secretsOpts(jlist(jmap("kind" -> "nosuchkind"))))

    val res = client.direct(jmap("path" -> "/thing"))

    eqi("failclosed.unbuildable.silent " + w.report(), 0, w.api().length)
    check("failclosed.unbuildable.refused", java.lang.Boolean.FALSE == res.get("ok"),
      "a chain that would not build must refuse, got " + res)
    check("failclosed.unbuildable.message",
      errtext(res.get("err").asInstanceOf[Throwable]).contains("nosuchkind"),
      "the refusal must name the unknown kind, got: " + res.get("err"))
  }

  // A failed resolution is NEVER kept: a transient vault outage must not
  // poison the client permanently.
  private def testTransientRecovery(): Unit = {
    var calls = 0
    val prov = new CodeProvider(name => {
      calls += 1
      if (1 == calls) throw new com.voxgig.sekreto.SekretoError("vault unreachable")
      if (KEY == name) Some("RECOVERED01") else None
    }, "flaky")

    val w = new Wire()
    val client = secretsClient(w, "feature" -> secretsOpts(jlist(prov)))

    driveUntil(client, () => 0 < calls)
    eqi("recovery.firstsilent", 0, w.api().length)

    check("recovery.drive", driveOneCall(client, w), "the second op never reached the transport")
    if (w.api().nonEmpty) credentialIs("recovery.fresh", w.authof(w.api().head), "RECOVERED01")
  }

  // Makes a call on a thread of its own, or on a worker of a pool, as a
  // parallel stream does. A lookup of the chain leaves only the second.
  private def calling(pooled: Boolean)(call: => Unit): Thread =
    if (!pooled) {
      val thread = new Thread(() => call)
      thread.start()
      thread
    } else {
      val pool = new ForkJoinPool(1)
      val worker = new AtomicReference[Thread]()
      val begun = new CountDownLatch(1)
      val task: Runnable = () => {
        worker.set(Thread.currentThread())
        begun.countDown()
        try call
        finally pool.shutdown()
      }
      pool.execute(task)
      check("calling.begun", begun.await(10, TimeUnit.SECONDS), "the pool never ran the call")
      worker.get()
    }

  // A provider that hangs, as a child process can, ends with the call that
  // asked it once that call's thread is interrupted. The next call asks again.
  private def testInterruptEndsLookup(): Unit = for (pooled <- List(false, true)) {
    val asked = new CountDownLatch(1)
    val ended = new AtomicBoolean()
    val prov = new CodeProvider(name => {
      if (0L < asked.getCount) {
        asked.countDown()
        try Thread.sleep(20000)
        catch {
          case _: InterruptedException =>
            ended.set(true)
            throw new com.voxgig.sekreto.SekretoError("vault unreachable")
        }
      }
      if (KEY == name) Some("RECOVERED01") else None
    }, "hanging")

    val w = new Wire()
    val client = secretsClient(w,
      "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> secretsOpts(jlist(prov)))

    val call = calling(pooled) { client.direct(jmap("path" -> "/one")) }
    check("interrupt.asked", asked.await(10, TimeUnit.SECONDS), "the chain was not asked")
    call.interrupt()
    call.join(10000)
    check("interrupt.ended", ended.get(), "the lookup outlived its call, on a worker of a pool: " + pooled)
    eqi("interrupt.silent", 0, w.api().length)

    client.direct(jmap("path" -> "/two"))
    eqi("interrupt.again", 1, w.api().length)
    if (w.api().nonEmpty) credentialIs("interrupt.fresh", w.authof(w.api().head), "RECOVERED01")
  }

  // A provider finds the class loader that a server set for the call, and its
  // inheritable locals, on whatever thread it is asked.
  private def testProviderFindsClassLoader(): Unit = {
    val local = new InheritableThreadLocal[String]()
    val loader = new ClassLoader(getClass.getClassLoader) {}
    for (pooled <- List(false, true)) {
      val found = new AtomicBoolean()
      val prov = new CodeProvider(name => {
        found.set(loader eq Thread.currentThread().getContextClassLoader)
        if (KEY == name) Some("KEY-" + local.get()) else None
      }, "loading")

      val w = new Wire()
      val client = secretsClient(w,
        "allow" -> jmap("op" -> jlist("direct")),
        "feature" -> secretsOpts(jlist(prov)))

      calling(pooled) {
        Thread.currentThread().setContextClassLoader(loader)
        local.set("LOCAL01")
        client.direct(jmap("path" -> "/one"))
      }.join(10000)
      check("loader.found", found.get(), "another class loader, on a worker of a pool: " + pooled)
      if (w.api().nonEmpty) credentialIs("loader.local", w.authof(w.api().head), "KEY-LOCAL01")
    }
  }

  // A program may hold a lock while it calls that its provider takes, or its
  // own fetch during a refresh: both run on the call's thread.
  private def testLockOfTheCall(): Unit = {
    val held = new ReentrantLock()
    val took = java.util.Collections.synchronizedList(new ArrayList[String]())
    def take(who: String): Unit = if (held.tryLock(5, TimeUnit.SECONDS)) {
      took.add(who)
      held.unlock()
    }
    val w = new Wire()
    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
      take(if (url.endsWith("/" + w.tokenpath)) "the refresh" else "the request")
      w.fetch.apply(url, fetchdef)
    }
    val prov = new CodeProvider(name => {
      take("the lookup")
      if ("refresh_token" == name) Some("REFRESH01") else None
    }, "locking")
    val client = secretsClient(w,
      "allow" -> jmap("op" -> jlist("direct")),
      "system" -> jmap("fetch" -> fetch),
      "feature" -> secretsOpts(jlist(prov), "name" -> "refresh_token",
        "exchange" -> jmap("active" -> java.lang.Boolean.TRUE)))

    calling(pooled = false) {
      held.lock()
      try client.direct(jmap("path" -> "/one"))
      finally held.unlock()
    }.join(20000)
    for (who <- List("the lookup", "the refresh", "the request"))
      check("lock." + who.drop(4), took.contains(who), "it never got the lock that its call holds: " + took)
    if (w.api().nonEmpty) credentialIs("lock.sent", w.authof(w.api().head), "ACCESS01")
  }

  // `cache: false` is documented as "every resolve asks the chain again", and
  // an uncached MISS after an earlier hit is a REVOCATION: the resolved value
  // must stop going out.
  private def testUncachedMissRetracts(): Unit = {
    var have = true
    var calls = 0
    val prov = new CodeProvider(name => {
      if (KEY != name) None
      else {
        calls += 1
        if (have) Some("REVOCABLE01") else None
      }
    }, "revocable")

    val w = new Wire()
    val client = secretsClient(w,
      "feature" -> secretsOpts(jlist(prov), "cache" -> java.lang.Boolean.FALSE))

    check("uncached.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) credentialIs("uncached.first", w.authof(w.api().head), "REVOCABLE01")

    val asked = calls
    have = false
    check("uncached.drive2", driveOneCall(client, w), "the second op never reached the transport")
    check("uncached.reasked", asked < calls,
      "the chain was asked once and cached, despite cache: false")

    val last = w.api().last
    check("uncached.retracted", !w.hasauth(last) || "" == w.authof(last),
      "after the chain reports a miss, the retracted credential must not go " +
        "out; the wire saw \"" + w.authof(last) + "\"")
  }

  // A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
  // feature used to override from the layer above.
  //
  // DEFAULT caching here, which is the whole point: `cache: true` is about
  // holding a HIT, and keeping the settled resolution after a miss meant the
  // chain was never asked again for the life of the client. A secret
  // provisioned after startup (a mounted file, a vault policy granted a
  // minute late) was invisible forever, and the only workaround was giving
  // up hit caching entirely.
  private def testCachedMissIsReasked(): Unit = {
    var present = false
    var calls = 0
    val prov = new CodeProvider(name => {
      if (KEY != name) None
      else {
        calls += 1
        if (present) Some("LATEKEY01") else None
      }
    }, "late")

    val w = new Wire()
    val client = secretsClient(w, "feature" -> secretsOpts(jlist(prov)))

    check("cachedmiss.drive", driveOneCall(client, w),
      "no entity op reached the transport")
    if (w.api().nonEmpty) {
      val first = w.api().head
      check("cachedmiss.nocred", !w.hasauth(first) || "" == w.authof(first),
        "the chain has nothing yet, so no credential should go out")
    }

    val asked = calls
    check("cachedmiss.asked", 0 < asked, "the chain was never asked")

    // The secret is provisioned while the client is live.
    present = true
    check("cachedmiss.drive2", driveOneCall(client, w),
      "the second op never reached the transport")

    check("cachedmiss.reasked", asked < calls,
      "the MISS was cached: a secret that appears later can never be picked up")
    if (w.api().nonEmpty) {
      credentialIs("cachedmiss.late", w.authof(w.api().last), "LATEKEY01")
    }
  }

  // The other half of the same rule: a HIT is still cached by default, so
  // the fix above must not turn every request into a chain walk.
  private def testCachedHitIsKept(): Unit = {
    var calls = 0
    val prov = new CodeProvider(name => {
      if (KEY != name) None
      else {
        calls += 1
        Some("STABLEKEY01")
      }
    }, "counting")

    val w = new Wire()
    val client = secretsClient(w, "feature" -> secretsOpts(jlist(prov)))

    check("cachedhit.drive", driveOneCall(client, w),
      "no entity op reached the transport")
    check("cachedhit.drive2", driveOneCall(client, w),
      "the second op never reached the transport")

    eqi("cachedhit.once", 1, calls)
  }

  private def testSecretNameConfigurable(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      "feature" -> secretsOpts(memchain("API_TOKEN" -> "TOKKEY01"), "name" -> "api.token"))

    check("name.drive", driveOneCall(client, w), "no entity op reached the transport")
    if (w.api().nonEmpty) credentialIs("name.configurable", w.authof(w.api().head), "TOKKEY01")
  }

  // The live Sekreto: arbitrary secrets and redaction, the scala spelling of
  // ts's sdk.secrets().
  private def testSekretoIsLive(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      "feature" -> secretsOpts(memchain(ENVKEY -> "KEY01", "DB_PASSWORD" -> "dbpass01")))

    val sek = secretsFeatureOf(client).sekreto()
    check("sekreto.live", null != sek, "no live Sekreto instance")
    if (null != sek) {
      eqs("sekreto.get", "dbpass01", sek.get("db.password"))
      eqs("sekreto.redact", "the password is [redacted], keep it safe",
        sek.redact("the password is dbpass01, keep it safe"))
    }
  }

  // Every vendored provider MODULE, and the kinds it defines. The pairing is
  // the model's `plugin.<group>.def.scala` map read from the other side, and
  // it is written out here on purpose: a test that asked Config for the
  // mapping would be asking the thing under test.
  //
  // plugins/Httpjson.scala and plugins/Sigv4.scala are absent because they
  // define no kind - they are the two UNGROUPED helper files that ship with
  // the feature core whatever the model selects.
  private val PLUGINMODULES: List[(String, List[String])] = List(
    "Aws" -> List("awsparams", "awssecrets"),
    "Azuresecrets" -> List("azuresecrets"),
    "Boru" -> List("boru"),
    "Doppler" -> List("doppler"),
    "Gcpsecrets" -> List("gcpsecrets"),
    "Hashicorp" -> List("hashicorp"),
    "Infisical" -> List("infisical"),
    "Minivault" -> List("minivault"),
    "Onepassword" -> List("onepassword"),
    "Secretspec" -> List("secretspec"),
  )

  // A kind no module defines and no model can select, for the negative
  // control. Deliberately not a plausible provider name.
  private val CONTROLKIND = "vocabulary-control-kind"

  // Did this SDK compile plugins/<file>.scala? A scala 3 top-level `val`
  // lives in the synthetic `<File>$package` class, so the classloader answers
  // for the FILE - which is what the generate-time plugin trim adds or
  // removes. Asked by name and not by reference: a direct mention of
  // `com.voxgig.sekreto.plugins.hashicorp` would stop this file compiling in
  // every tree the trim did its job on.
  private def moduleShipped(file: String): Boolean =
    try {
      Class.forName("com.voxgig.sekreto.plugins." + file + "$package",
        false, getClass.getClassLoader)
      true
    }
    catch { case _: Throwable => false }

  // Did the MODEL activate the feature in this SDK? Config's `feature` map is
  // built from the model's active features alone, so the key is present only
  // where an activation put it - which is exactly when the plugin trim ran.
  private def secretsInConfig(): Boolean =
    Config.sharedConfig().get("feature") match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]].containsKey("secrets")
      case _ => false
    }

  // THE PROVIDER VOCABULARY. Since sekreto retired its import-time registry a
  // kind not passed in `plugins` is unknown to that Sekreto, so an SDK whose
  // model selected plugin groups but whose Config failed to hand them over
  // would compile, ship every plugin module, and refuse every one of their
  // kinds at runtime while the built-in cases stayed green.
  //
  // THE EXPECTATION IS DERIVED FROM THE SHIPPED MODULES, NOT FROM CONFIG.
  // The first cut of this read Config.featurePlugins for both sides and
  // looped over it - so on a model selecting no plugin group the list was
  // empty, the loop ran zero times, and deleting the whole emission from
  // Config_scala left the suite green on the same score. Config is the thing
  // under test; it cannot also be the oracle.
  //
  // The independent oracle is the generate-time plugin trim. It deletes an
  // inactive group's FILES, so the set of provider modules compiled into
  // this SDK records what the model selected, and Config's list has to name
  // exactly their kinds - no more (a symbol the trim deleted is a build
  // break) and no fewer (a module whose kind never reaches the feature is
  // refused at runtime).
  private def testPluginVocabulary(): Unit = {
    // (1) The table below has to cover the whole vendored vocabulary, or a
    // kind added upstream would be invisible to every check under it.
    // KINDS.plugin is sekreto's own list, so it answers for upstream.
    val tabled = PLUGINMODULES.flatMap(_._2).toSet
    val untabled = com.voxgig.sekreto.KINDS.plugin.filterNot(tabled.contains)
    check("vocabulary.table", untabled.isEmpty,
      "sekreto ships provider kinds this test does not know about: " +
        untabled.mkString(", ") + " - add them to PLUGINMODULES, and to a " +
        "`plugin` group in model/feature/secrets.aontu")

    // The memory store holds every record the set asks for, so the chain
    // answers from it and the vault is never asked.
    val ids = KEY :: SdkTestSupport.slotIds(SCHEME).drop(1)
    val held = ids.zipWithIndex.map { case (id, i) => com.voxgig.sekreto.envkey(id, None) -> ("VOCAB0" + (i + 1)) }
    val w = new Wire()
    val client = secretsClient(w, "feature" -> secretsOpts(memchain(held*)))
    val sek = secretsFeatureOf(client).sekreto()
    check("vocabulary.live", null != sek, "no live Sekreto instance")
    if (null == sek) return

    // (2) CONTROL, both ways. Without these a green run below could mean
    // "catalog.has says yes to anything" or "the `plugins` seam is dead", and
    // on an SDK that selected no group there would be nothing else asserted
    // at all. So: the catalog must be able to say NO to a kind nothing
    // defines, and a definition handed to the SAME constructor parameter
    // Config.featurePlugins feeds must make it say YES.
    check("vocabulary.control.unknown", !sek.catalog.has(CONTROLKIND),
      "the catalog claims to know \"" + CONTROLKIND + "\", which nothing " +
        "defines - catalog.has cannot witness anything")

    val probe = new com.voxgig.sekreto.Sekreto(
      plugins = List(com.voxgig.sekreto.providerplugin(
        CONTROLKIND, _ => new CodeProvider(_ => None, CONTROLKIND))))
    check("vocabulary.control.handedin", probe.catalog.has(CONTROLKIND),
      "a definition passed in `plugins` did not reach the catalog - the seam " +
        "Config.featurePlugins feeds is dead, so every check here is vacuous")

    // (3) What Config actually emitted.
    val names = ListBuffer.empty[String]
    for (one <- Config.featurePlugins("secrets")) one match {
      case d: voxgig.plugin.Definition => names += d.name
      case other => fail("vocabulary.type", "not a plugin definition: " + other)
    }
    for (name <- names) {
      check("vocabulary." + name, sek.catalog.has(name),
        "the model selected the " + name + " plugin, but this SDK's Sekreto " +
          "does not know that kind - Config.featurePlugins is not reaching the feature")
      check("vocabulary.known." + name, tabled.contains(name),
        "Config declares a kind no vendored module defines: " + name)
    }

    // (4) THE SEAM. Both halves of the model are asserted, because the trim
    // that produces the oracle has a half for each: Main_scala excludes an
    // ACTIVE feature's inactive groups, and every group of a feature that is
    // itself off. Each branch names its own failure - a mismatch means
    // something different on either side.
    val shipped = PLUGINMODULES.filter(one => moduleShipped(one._1))
    val here = if (shipped.isEmpty) "(none)" else shipped.map(_._1).mkString(", ")
    val got = names.toList.sorted.mkString(",")

    if (secretsInConfig()) {
      eqs("vocabulary.matchesmodules", shipped.flatMap(_._2).sorted.mkString(","), got,
        "this SDK compiled the provider modules " + here + ", so " +
          "Config.featurePlugins must name exactly their kinds - it is the " +
          "model's plugin selection that put those modules here")
    }
    else {
      // The model never activated secrets, so it selected no provider kind.
      eqs("vocabulary.off.notrimmed", "", shipped.map(_._1).mkString(","),
        "this SDK's model left secrets off, so no provider client should have " +
          "reached it - Main_scala's inactive-feature plugin trim did not run")
      eqs("vocabulary.off.nodefs", "", got,
        "this SDK's model left secrets off, so Config.featurePlugins must " +
          "declare nothing for it")
    }
  }

  // The `env` built-in is LIVE. A JVM cannot set its own environment, so this
  // reads a variable that is already there rather than staging one.
  private def testEnvBuiltin(): Unit = {
    val path = System.getenv("PATH")
    if (null == path || path.isEmpty) return

    val w = new Wire()
    val client = secretsClient(w,
      "feature" -> secretsOpts(jlist(jmap("kind" -> "env")), "name" -> "path"))
    val sek = secretsFeatureOf(client).sekreto()
    eqs("env.builtin", path, if (null == sek) "" else sek.tryget("path").getOrElse(""))
  }

  // =========================================================================
  // The access-token exchange.

  private def exchangeOpts(extra: (String, Object)*): JMap[String, Object] = {
    val x = jmap("active" -> java.lang.Boolean.TRUE)
    extra.foreach { case (k, v) => x.put(k, v) }
    secretsOpts(
      memchain("REFRESH_TOKEN" -> "REFRESH01"),
      "name" -> "refresh_token",
      "exchange" -> x)
  }

  private def testExchangeRefreshesAndRetries(): Unit = {
    val w = new Wire()
    // First API call is refused, the retry succeeds.
    w.apistatus = List(401, 200)

    val client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts())
    val res = client.direct(jmap("path" -> "/thing"))

    eqi("exchange.refreshes", 2, w.token().length)
    if (w.token().nonEmpty) {
      eqs("exchange.redirect", "manual", String.valueOf(w.token().head.get("redirect")),
        "the exchange must ask its transport to follow no redirect")
    }
    eqi("exchange.retried", 2, w.api().length)
    if (2 <= w.api().length) {
      credentialIs("exchange.first", w.authof(w.api()(0)), "ACCESS01")
      // The retry must carry the NEW token, not the spent one.
      credentialIs("exchange.retry", w.authof(w.api()(1)), "ACCESS02")
    }
    check("exchange.result", java.lang.Boolean.TRUE == res.get("ok"),
      "the caller sees the successful retry, got " + res)
  }

  // A body that is read once goes out again only from a fresh copy; the calls
  // after it carry the renewed token either way.
  private def testExchangeRefusedStream(): Unit = {
    val stream: Supplier[Object] = () => new java.io.ByteArrayInputStream("FILE".getBytes(StandardCharsets.UTF_8))

    // A PUT with the keys given, refused once.
    def sent(extra: (String, Object)*): (ProjectNameSDK, Wire, String, SdkError) = {
      val w = new Wire()
      w.apistatus = List(401, 200)
      val bodies = ListBuffer.empty[String]
      val fetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
        if (!url.endsWith("/" + w.tokenpath)) {
          bodies += ((if (fetchdef.containsKey("body")) fetchdef.get("body") else "none") match {
            case in: java.io.InputStream => new String(in.readAllBytes(), StandardCharsets.UTF_8)
            case other => String.valueOf(other)
          })
        }
        w.fetch.apply(url, fetchdef)
      }
      val client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts(),
        "system" -> jmap("fetch" -> fetch))
      val utility = client.getUtility()
      val ctx = utility.makeContext(jmap("opname" -> "direct"), client.getRootCtx())
      val fetchdef = client.prepare(jmap("path" -> "/thing"))
      fetchdef.remove("body")
      fetchdef.put("method", "PUT")
      extra.foreach { case (k, v) => fetchdef.put(k, v) }
      val (status, err) =
        try (utility.fetcher(ctx, String.valueOf(fetchdef.get("url")), fetchdef).asInstanceOf[JMap[String, Object]].get("status"), null)
        catch { case e: SdkError => (e.code, e) }
      (client, w, s"$status ${bodies.mkString(",")} ${w.token().length}", err)
    }

    val (_, whole, wholly, _) = sent("body" -> stream.get(), "reopen" -> stream)
    eqs("exchange.stream.whole", "200 FILE,FILE 2", wholly)
    credentialIs("exchange.stream.whole.retry", whole.authof(whole.api()(1)), "ACCESS02")

    val (client, once, onced, err) = sent("body" -> stream.get())
    eqs("exchange.stream.once", "binary_source_spent FILE 2", onced)
    check("exchange.stream.cause", null != err && err.getMessage.contains("(status 401)"), String.valueOf(err))
    client.direct(jmap("path" -> "/thing"))
    eqi("exchange.stream.next", 2, once.token().length)
    if (2 <= once.api().length) credentialIs("exchange.stream.next", once.authof(once.api()(1)), "ACCESS02")

    eqs("exchange.stream.none", "200 none,none 2", sent()._3)
  }

  // A bare request to another origin carries nothing the feature resolves or
  // refreshes, and a refusal from there refreshes nothing.
  private def testExchangeRefusalElsewhere(): Unit = {
    val w = new Wire()
    w.apistatus = List(403, 200, 403)

    val client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> exchangeOpts("statuses" -> jlist(Integer.valueOf(401), Integer.valueOf(403))))
    client.direct(jmap("path" -> "/thing"))

    eqi("exchange.elsewhere.own", 2, w.token().length)
    if (2 <= w.api().length) credentialIs("exchange.elsewhere.retry", w.authof(w.api()(1)), "ACCESS02")

    val ctx = client.getUtility().makeContext(jmap("opname" -> "load"), client.getRootCtx())
    val res = Fetcher.bareRequest(ctx, "http://elsewhere.test/denied",
      jmap("headers" -> jmap("Range" -> "bytes=0-9")))
    eqs("exchange.elsewhere.status", "403",
      res match { case m: JMap[_, _] => String.valueOf(m.get("status")); case _ => String.valueOf(res) })
    eqi("exchange.elsewhere.refreshed", 2, w.token().length)
    eqi("exchange.elsewhere.sent", 3, w.api().length)
    if (3 <= w.api().length) {
      val bare = w.api()(2)
      check("exchange.elsewhere.bare", !w.hasauth(bare), "a credential went to another origin: " + w.report())
      eqs("exchange.elsewhere.stated", "bytes=0-9", String.valueOf(bare.get("values")),
        "another origin was sent more than was stated")
      for (secret <- List("REFRESH01", "ACCESS01", "ACCESS02")) {
        check("exchange.elsewhere.url", !String.valueOf(bare.get("url")).contains(secret),
          secret + " went to another origin")
      }
    }
  }

  private def testExchangeRetryPaired(): Unit = {
    val w = new Wire()
    w.apistatus = List(401, 200)

    val client = secretsClient(w, (cred(null, "PASS01") ++ List(
      "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts()))*)
    client.direct(jmap("path" -> "/thing"))

    eqi("exchange.paired.retried", 2, w.api().length)
    if (2 <= w.api().length) {
      credentialIs("exchange.paired.first", w.authof(w.api()(0)), "ACCESS01", "PASS01")
      credentialIs("exchange.paired.retry", w.authof(w.api()(1)), "ACCESS02", "PASS01")
    }
  }

  // Whichever scheme the client chose, the re-placed token is what
  // prepareAuth places with it as the credential.
  private def testExchangeRePlacedAsPrepareAuth(): Unit = {
    val schemes = SCALAPACKAGE.core.Config.sharedConfig().get("schemes") match {
      case l: JList[_] => l.toArray.toList.collect { case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]] }
      case _ => Nil
    }
    def where(scheme: JMap[String, Object]): String = (if (null == scheme) null else scheme.get("auth")) match {
      case auth: JMap[_, _] => auth.get("in") match {
        case s: String if s.nonEmpty => s
        case _ => "header"
      }
      case _ => "header"
    }
    val auths = jmap() :: schemes.filter(s => "" != String.valueOf(s.get("name")) &&
      (null == SCHEME || SCHEME.get("name") != s.get("name")) &&
      SdkTestSupport.PLACING.contains(s.get("kind")) && where(s) == where(schemes.headOption.orNull))
      .map(s => jmap("scheme" -> s.get("name")))
    for (auth <- auths) {
      val chosen = Option(SdkTestSupport.schemeNamed(auth.get("scheme"))).getOrElse(SCHEME)
      val sdkopts = SdkTestSupport.credential(null, "PASS01", chosen)
      sdkopts.put("auth", auth)
      val w = new Wire()
      w.apistatus = List(401, 200)
      secretsClient(w, (pairs(sdkopts) ++ List(
        "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts()))*).direct(jmap("path" -> "/thing"))

      val held = new LinkedHashMap[String, Object](sdkopts)
      held.putAll(SdkTestSupport.credential("ACCESS02", "PASS01", chosen))
      val fetchdef = ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(keyed(held))).prepare(jmap("path" -> "/"))

      eqi("exchange.replaced.retried", 2, w.api().length)
      if (2 <= w.api().length) {
        // The wire records a request that carries no credential as "".
        eqs("exchange.replaced", credentialOf(fetchdef).getOrElse(""), w.authof(w.api()(1)),
          "auth " + auth + ": the re-placed token differs from prepareAuth's")
      }
    }
    println("secrets: re-placed " + auths.length + " refreshed token(s) in the " + CREDIN +
      " as prepareAuth places one")
  }

  // The refresh grant renews a token past its expires_in before it is sent,
  // as the client grant does, and keeps one still in its life.
  private def testExchangeRenewsOnExpiry(): Unit = {
    var w = new Wire()
    w.expires = Some(3600)
    var client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts())
    client.direct(jmap("path" -> "/one"))
    client.direct(jmap("path" -> "/two"))
    eqi("exchange.expiry.kept", 1, w.token().length)

    w = new Wire()
    w.expires = Some(1)
    client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts())
    client.direct(jmap("path" -> "/one"))
    val before = w.token().length
    Thread.sleep(1100)
    client.direct(jmap("path" -> "/two"))
    val renewed = w.token().length - before
    check("exchange.expiry.renewed", 0 < renewed, "an expired token went out instead of a new one")
    w.token().foreach { call =>
      val body = call.get("body") match { case s: String => s; case _ => "" }
      check("exchange.expiry.refresh", body.contains("REFRESH01"),
        "the renewal sends the refresh token, body was: " + body)
    }
    eqi("exchange.expiry.sent", 2, w.api().length)
    if (2 <= w.api().length) {
      credentialIs("exchange.expiry.token", w.authof(w.api()(1)), "ACCESS0" + w.token().length)
    }
    println("secrets: refresh grant renewed " + renewed + " token(s) on expiry")
  }

  // The wire's transport, its token answers holding what `more` gives for the
  // body of the request too, or refusing it where that is null.
  private def answering(w: Wire)(more: String => JMap[String, Object]): BiFunction[String, JMap[String, Object], Object] =
    (url, fetchdef) => {
      val res = w.fetch.apply(url, fetchdef).asInstanceOf[JMap[String, Object]]
      if (url.endsWith("/auth/token")) {
        val extra = more(String.valueOf(fetchdef.get("body")))
        val body = new LinkedHashMap[String, Object](
          res.get("json").asInstanceOf[Supplier[Object]].get().asInstanceOf[JMap[String, Object]])
        if (null == extra) res.put("status", java.lang.Integer.valueOf(401)) else body.putAll(extra)
        val json: Supplier[Object] = () => body
        res.put("json", json)
      }
      res
    }

  // A new refresh token an answer gives is the one sent next, until the store
  // changes its own.
  private def testExchangeRotated(): Unit = {
    var held = 0
    var uncached = 0
    var changed = 0
    var kept = 0

    for (cache <- List(true, false)) {
      // An endpoint that takes each refresh token once, and answers with the next.
      var store = "REFRESH01"
      var takes = store
      val sent = ListBuffer.empty[String]
      val w = new Wire()
      w.apistatus = List(401, 200, 401, 200, 401, 200)
      val fetch = answering(w) { body =>
        val token = Json.parse(body) match {
          case m: JMap[_, _] => String.valueOf(m.get("refresh_token"))
          case _ => ""
        }
        sent += token
        if (takes != token) null
        else {
          takes = "ROTATED0" + sent.length
          jmap("refresh_token" -> takes)
        }
      }
      val client = secretsClient(w,
        "allow" -> jmap("op" -> jlist("direct")),
        "system" -> jmap("fetch" -> fetch),
        "feature" -> secretsOpts(
          jlist(new CodeProvider(name => if ("refresh_token" == name) Some(store) else None)),
          "name" -> "refresh_token",
          "cache" -> java.lang.Boolean.valueOf(cache),
          "exchange" -> jmap("active" -> java.lang.Boolean.TRUE)))
      def took(path: String): Boolean = java.lang.Boolean.TRUE == client.direct(jmap("path" -> path)).get("ok")

      val name = "exchange.rotated.cache:" + cache
      for (path <- List("/one", "/two")) {
        val ok = took(path)
        check(name + path, ok, "refused, having sent " + sent)
        if (ok && cache) held += 1
        if (ok && !cache) uncached += 1
      }
      eqs(name + ".sent", "REFRESH01, ROTATED01, ROTATED02", sent.mkString(", "))

      val said = String.valueOf(client.getUtility().clean(client.getRootCtx(), "sent ROTATED01, then ROTATED02"))
      check(name + ".clean", !said.contains("ROTATED0"), "the clean registry lacks a new refresh token: " + said)

      if (!cache) {
        store = "REFRESH02"
        takes = store
        val ok = took("/three")
        check(name + ".store", ok, "refused a changed store's token, having sent " + sent)
        eqs(name + ".store.sent", "REFRESH02", sent.lift(3).getOrElse(""))
        if (ok) changed += 1
      }
    }

    // What each kind of request sends next, by what the answer holds.
    for ((request, answer, next) <- List(
      ("refresh", jmap("refresh" -> "NEXT01"), "NEXT01"),
      ("refreshToken", jmap("refreshToken" -> "NEXT01", "refresh_token" -> "OTHER01"), "NEXT01"),
      ("refreshToken", jmap("refresh_token" -> "NEXT01"), "NEXT01"),
      ("refresh_token", jmap("refresh_token" -> ""), "REFRESH01"),
      ("api_key", jmap("api_key" -> "OTHER01", "refresh_token" -> "OTHER01"), "REFRESH01"),
    )) {
      val w = new Wire()
      w.apistatus = List(401, 200)
      secretsClient(w,
        "allow" -> jmap("op" -> jlist("direct")),
        "system" -> jmap("fetch" -> answering(w)(_ => answer)),
        "feature" -> exchangeOpts("request" -> request)).direct(jmap("path" -> "/thing"))
      val bodies = w.token().map(call => String.valueOf(call.get("body"))).mkString(" then ")
      val expected = "{\"" + request + "\":\"REFRESH01\"} then {\"" + request + "\":\"" + next + "\"}"
      eqs("exchange.rotated." + request, expected, bodies, "answered " + answer)
      if (expected == bodies && "REFRESH01" == next) kept += 1
    }

    println("secrets: rotated refresh tokens: sent next " + held + " of 2, with cache off " + uncached +
      " of 2, a changed store's " + changed + " of 1, another kind's kept " + kept + " of 2")
  }

  // exchange.url is the token endpoint and path is not read, and a client
  // cannot be built with a url that is not absolute http(s).
  private def testExchangeUrl(): Unit = {
    val url = "https://auth.example.com/auth/token"
    val w = new Wire()
    val client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> exchangeOpts("url" -> url, "path" -> "not/here"))
    client.direct(jmap("path" -> "/thing"))

    eqi("exchange.url.refreshed", 1, w.token().length)
    if (1 == w.token().length) {
      eqs("exchange.url.endpoint", url, String.valueOf(w.token()(0).get("url")))
    }
    eqi("exchange.url.api", 1, w.api().length)
    if (1 == w.api().length) {
      val apiurl = String.valueOf(w.api()(0).get("url"))
      check("exchange.url.base", apiurl.startsWith(BASE + "/"), "the API left the base: " + apiurl)
      credentialIs("exchange.url.token", w.authof(w.api()(0)), "ACCESS01")
    }

    // trim: false ships this suite into trees whose model leaves secrets off,
    // and there the option spec holds none of its options to refuse.
    val specced = OptionUtility.walk(Schema.optspec, OptionUtility.path("feature")) match {
      case f: JMap[_, _] => f.containsKey("secrets")
      case _ => false
    }
    if (!specced) {
      println("secrets: exchange.url refusal not checked, the option spec does not cover secrets")
      return
    }

    var refused = 0
    for (bad <- List("auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
      "auth.example.com/token", "http://?x")) {
      val message =
        try {
          secretsClient(new Wire(), "allow" -> jmap("op" -> jlist("direct")),
            "feature" -> exchangeOpts("url" -> bad))
          ""
        }
        catch { case err: Throwable => String.valueOf(err.getMessage) }
      check("exchange.url.refused", message.contains("feature.secrets") && message.contains("url:" + bad),
        "exchange.url " + bad + " was not refused at construction: " + message)
      refused += 1
    }
    println("secrets: exchange.url refreshed " + w.token().length +
      " token(s) at its endpoint, and construction refused " + refused + " url(s)")
  }

  private def testExchangeOneRefreshManyRequests(): Unit = {
    val w = new Wire()
    val client = secretsClient(w, "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts())

    client.direct(jmap("path" -> "/one"))
    client.direct(jmap("path" -> "/two"))
    client.direct(jmap("path" -> "/three"))

    eqi("exchange.onerefresh", 1, w.token().length)
    eqi("exchange.threecalls", 3, w.api().length)
  }

  // The body is MARSHALLED, never concatenated: a refresh token carrying a
  // quote, backslash or newline must arrive as that literal value.
  private def testExchangeBodyIsJson(): Unit = if (spends("refresh")) {
    val tricky = "re\"fresh\\to\nken"
    val w = new Wire()
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    val client = secretsClient(w,
      "refresh" -> tricky,
      "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> exchangeOpts("url" -> (BASE + "/auth/token")))

    client.direct(jmap("path" -> "/thing"))

    check("exchange.body.refreshed", 1 <= w.token().length, "no token refresh was made")
    if (w.token().nonEmpty) {
      val body = w.token().head.get("body") match { case s: String => s; case _ => "" }
      val parsed = Json.parse(body) match {
        case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
        case _ => null
      }
      check("exchange.body.json", null != parsed,
        "the exchange body must be valid JSON, got: " + body)
      if (null != parsed) {
        eqs("exchange.body.literal", tricky,
          parsed.get("refresh_token") match { case s: String => s; case _ => "" })
      }
    }
  }

  // An explicit refresh option takes the first seat in the chain, so it wins
  // by sekreto's own first-hit rule.
  private def testExchangeExplicitRefreshWins(): Unit = if (spends("refresh")) {
    val w = new Wire()
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    val client = secretsClient(w,
      "refresh" -> "EXPLICIT01",
      "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> exchangeOpts("url" -> (BASE + "/auth/token")))

    client.direct(jmap("path" -> "/thing"))

    if (w.token().nonEmpty) {
      val body = w.token().head.get("body") match { case s: String => s; case _ => "" }
      check("exchange.explicitrefresh", body.contains("EXPLICIT01"),
        "an explicit refresh option must win over the chain, body was: " + body)
    } else {
      fail("exchange.explicitrefresh", "no token refresh was made")
    }
  }

  // A refusal of a deliberately unauthenticated request is not an expired
  // token: refreshing it and retrying would transmit exactly the credential the
  // caller suppressed.
  private def testExchangeAuthOffNotRetried(): Unit = {
    val w = new Wire()
    w.apistatus = List(401)

    val client = secretsClient(w,
      "auth" -> jmap("active" -> java.lang.Boolean.FALSE),
      "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> exchangeOpts())

    client.direct(jmap("path" -> "/thing"))

    eqi("exchange.authoff.noretry", 1, w.api().length)
    if (w.api().nonEmpty) {
      check("exchange.authoff.nocred", !w.hasauth(w.api().head),
        "no credential may be sent when auth is suppressed, got \"" +
          w.authof(w.api().head) + "\"")
    }

    // AND NO REFRESH. resolve() runs before withrefresh's suppression
    // check, so the refresh token used to go to the token endpoint in a
    // request body even here. Stopping the retry does not unsend it, and
    // only the token endpoint can see this.
    eqi("exchange.authoff.norefresh", 0, w.token().length)
  }

  // No refresh token anywhere is an ERROR, not an unauthenticated call.
  private def testExchangeNoRefresh(): Unit = {
    val w = new Wire()
    val client = secretsClient(w,
      "allow" -> jmap("op" -> jlist("direct")),
      "feature" -> secretsOpts(
        memchain("SOMETHINGELSE" -> "x"),
        "name" -> "refresh_token",
        "exchange" -> jmap("active" -> java.lang.Boolean.TRUE)))

    val res = client.direct(jmap("path" -> "/thing"))

    eqi("exchange.norefresh.silent", 0, w.api().length)
    check("exchange.norefresh.refused", java.lang.Boolean.FALSE == res.get("ok"),
      "an empty chain must refuse rather than send unauthenticated, got " + res)
  }

  // Two real listeners and the SDK's raw HTTP path: a stub follows nothing.
  // The origin answers the exchange as `answer` says and records what else
  // it gets.
  private final class Origins {
    val elsewhere = java.util.Collections.synchronizedList(new ArrayList[String]())
    val followed = java.util.Collections.synchronizedList(new ArrayList[String]())
    val exchanged = new java.util.concurrent.atomic.AtomicInteger()
    @volatile var answer: (Int, String) = (307, "")
    var origin = ""
    var base = ""
    var away = ""
  }

  private def withOrigins(run: Origins => Unit): Unit = {
    val o = new Origins()

    val other = com.sun.net.httpserver.HttpServer.create(
      new java.net.InetSocketAddress("127.0.0.1", 0), 0)
    other.createContext("/", (ex: com.sun.net.httpserver.HttpExchange) => {
      val body = new String(ex.getRequestBody.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8)
      o.elsewhere.add(ex.getRequestMethod + " " + ex.getRequestURI.getRawPath + " " + body)
      val out = "{\"access_token\":\"ELSEWHERE01\"}".getBytes
      ex.getResponseHeaders.set("Content-Type", "application/json")
      ex.sendResponseHeaders(200, out.length.toLong)
      ex.getResponseBody.write(out)
      ex.close()
    })
    val origin = com.sun.net.httpserver.HttpServer.create(
      new java.net.InetSocketAddress("127.0.0.1", 0), 0)
    origin.createContext("/", (ex: com.sun.net.httpserver.HttpExchange) => {
      val body = new String(ex.getRequestBody.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8)
      val query = ex.getRequestURI.getRawQuery
      val path = ex.getRequestURI.getRawPath + (if (query == null) "" else "?" + query)
      if ("/api/auth/token" == path) {
        o.exchanged.incrementAndGet()
        val answer = o.answer
        ex.getResponseHeaders.set("Location", answer._2)
        ex.sendResponseHeaders(answer._1, -1)
        ex.close()
      } else {
        o.followed.add((ex.getRequestMethod + " " + path + " " + body).trim)
        val out = "{\"access_token\":\"MOVED01\"}".getBytes
        ex.getResponseHeaders.set("Content-Type", "application/json")
        ex.sendResponseHeaders(200, out.length.toLong)
        ex.getResponseBody.write(out)
        ex.close()
      }
    })
    other.start()
    origin.start()

    o.origin = "http://127.0.0.1:" + origin.getAddress.getPort
    o.base = o.origin + "/api"
    o.away = "http://127.0.0.1:" + other.getAddress.getPort + "/api/auth/token"

    try run(o)
    finally {
      origin.stop(0)
      other.stop(0)
    }
  }

  private def redirectClient(o: Origins, exchange: (String, Object)*): ProjectNameSDK =
    withSecrets { extend =>
      // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
      val x = jmap("active" -> java.lang.Boolean.TRUE, "url" -> (o.base + "/auth/token"))
      for ((k, v) <- exchange) x.put(k, v)
      val opts = jmap(
        "base" -> o.base,
        "refresh" -> "REFRESH01",
        "allow" -> jmap("op" -> jlist("direct")),
        "feature" -> jmap("secrets" -> jmap(
          "active" -> java.lang.Boolean.TRUE,
          "name" -> "refresh_token",
          "exchange" -> x)))
      if (extend) opts.put("extend", jlist(new SecretsFeature()))
      SdkTestSupport.extendedClient(keyed(opts))
    }

  // The direct call's result, and its error message (the result when none).
  private def directOutcome(client: ProjectNameSDK): (JMap[String, Object], String) =
    try {
      val res = client.direct(jmap("path" -> "/thing"))
      res.get("err") match {
        case err: Throwable => (res, errtext(err))
        case _ => (res, String.valueOf(res))
      }
    }
    catch { case err: RuntimeException => (null, errtext(err)) }

  private def testExchangeRedirectRefused(): Unit = if (spends("refresh")) withOrigins { o =>
    val answers = List((307, o.away), (308, o.away), (302, o.away), (307, "/api/moved/token"))
    val allowed = ListBuffer.empty[String]
    var refused = 0

    for (a <- answers) {
      o.answer = a
      val message = directOutcome(redirectClient(o))._2

      if (message.contains("token exchange failed: " + a._1 + " from " + o.base + "/auth/token")) {
        refused += 1
      } else {
        allowed += (a._1.toString + " to " + a._2 + ": " + message)
      }
    }

    println("secrets: exchange refused " + refused + " redirect(s), " +
      (o.elsewhere.size() + o.followed.size()) + " followed")

    check("exchange.redirect.elsewhere", o.elsewhere.isEmpty,
      "the exchange reached another origin: " + o.elsewhere)
    check("exchange.redirect.followed", o.followed.isEmpty,
      "a request followed a refused exchange: " + o.followed)
    check("exchange.redirect.allowed", allowed.isEmpty,
      "a redirect was not a failed exchange: " + allowed.mkString("; "))
    eqi("exchange.redirect.refused", answers.length, refused)
  }

  private def testExchangeRedirectSameOrigin(): Unit = if (spends("refresh")) withOrigins { o =>
    val sent = " {\"refresh_token\":\"REFRESH01\"}"
    // Each case: the status, the Location, and the path the exchange is
    // asked again at, or null where the redirect is refused.
    val cases: List[(Int, String, String)] = List(
      (307, "/api/moved/token", "/api/moved/token"),
      (308, o.origin + "/api/moved/token", "/api/moved/token"),
      // A Location of a query alone keeps the path that answered.
      (307, "?step=2", "/api/auth/token?step=2"),
      (307, o.away, null),
      (302, "/api/moved/token", null),
      (307, "/api/auth/token", null),
    )

    val wrong = ListBuffer.empty[String]
    var followed = 0
    var refused = 0
    var looped = 0

    for ((status, location, path) <- cases) {
      o.answer = (status, location)
      o.followed.clear()
      o.exchanged.set(0)

      val (res, message) = directOutcome(redirectClient(o, "redirect" -> "same-origin"))
      val seen = status.toString + " to " + location + ": " + message + " " + o.followed

      if (path != null) {
        if (res != null && java.lang.Boolean.TRUE == res.get("ok") &&
          2 == o.followed.size() && ("POST " + path + sent) == o.followed.get(0)) followed += 1
        else wrong += seen
      } else if (o.followed.isEmpty && message.contains(
          "token exchange failed: " + status + " from " + o.base + "/auth/token")) {
        refused += 1
      } else {
        wrong += seen
      }

      if ("/api/auth/token" == location) looped = o.exchanged.get()
    }

    println("secrets: exchange opt-in followed " + followed +
      " redirect(s) on its own origin, refused " + refused + ", " +
      o.elsewhere.size() + " elsewhere")

    check("exchange.sameorigin.elsewhere", o.elsewhere.isEmpty,
      "the exchange reached another origin: " + o.elsewhere)
    check("exchange.sameorigin.wrong", wrong.isEmpty, wrong.mkString("; "))
    eqi("exchange.sameorigin.followed", 3, followed)
    eqi("exchange.sameorigin.refused", 3, refused)
    // A redirect to itself stops at the hop limit.
    eqi("exchange.sameorigin.looped", 6, looped)
  }

  // An answer the exchange or its retry does not hand on is let go once: a
  // refusal retried, a refresh refused, a hop followed. One read for its
  // token is not. direct() hands on no reader, so it lets go of the answer
  // the call ends with.
  private def testExchangeLetsGo(): Unit = {
    val retried = new Wire()
    retried.apistatus = List(401, 200)
    val refused = new Wire()
    refused.apistatus = List(401)
    refused.tokenstatus = List(200, 500)
    val moved = new Wire()
    val movedfetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) =>
      if (url.endsWith("/auth/token")) jmap("status" -> java.lang.Integer.valueOf(307),
        "statusText" -> "Temporary Redirect", "headers" -> jmap("location" -> "/api/moved/token"))
      else moved.fetch.apply(url.replace("/moved/token", "/auth/token"), fetchdef)

    eqs("exchange.letGo.retried",
      "200 /auth/token: 0, 401 /thing: 1, 200 /auth/token: 0, 200 /thing: 1",
      heldBy(retried.fetch))
    eqs("exchange.letGo.refused", "200 /auth/token: 0, 401 /thing: 1, 500 /auth/token: 1",
      heldBy(refused.fetch))
    eqs("exchange.letGo.moved", "307 /auth/token: 1, 200 /moved/token: 0, 200 /thing: 1",
      heldBy(movedfetch, "redirect" -> "same-origin"))
  }

  // Each answer a direct call came by, with the times it was let go. It is
  // named by its path alone, since a query may carry the credential.
  private def heldBy(fetch: BiFunction[String, JMap[String, Object], Object],
      exchange: (String, Object)*): String = {
    val held = ListBuffer.empty[(String, FhLetGo)]
    val counting: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) =>
      fetch.apply(url, fetchdef) match {
        case answer: JMap[_, _] =>
          val res = answer.asInstanceOf[JMap[String, Object]]
          val body = new FhLetGo()
          res.put("body", body)
          val path = url.substring(BASE.length).takeWhile(_ != '?')
          held += ((String.valueOf(res.get("status")) + " " + path, body))
          res
        case other => other
      }
    exchangeClient(counting, exchange*).direct(jmap("path" -> "/thing"))
    held.map { case (name, body) => name + ": " + body.count }.mkString(", ")
  }

  // A client that refreshes its token with a refresh token, through `fetch`.
  private def exchangeClient(fetch: BiFunction[String, JMap[String, Object], Object],
      exchange: (String, Object)*): ProjectNameSDK =
    withSecrets { extend =>
      // The project may give every client a prefix, which the paths a test names leave out.
      val opts = keyed(jmap("base" -> BASE, "path" -> jmap("prefix" -> ""), "system" -> jmap("fetch" -> fetch),
        "allow" -> jmap("op" -> jlist("direct")), "feature" -> exchangeOpts(exchange*)))
      if (extend) opts.put("extend", jlist(new SecretsFeature()))
      SdkTestSupport.extendedClient(opts)
    }

  // An exchange answer without json() is let go once its token is taken or
  // found missing; one read by its json is not. Only a reader is let go, so
  // the answer whose body is data carries the reader it came by as its stream.
  private def testExchangeAnswerLetsGo(): Unit = {
    val got = ListBuffer.empty[String]
    var data: Wire = null
    for (shape <- Seq("a reader", "data", "read by its json")) {
      val wire = new Wire()
      val held = ListBuffer.empty[FhLetGo]
      val fetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
        val res = wire.fetch.apply(url, fetchdef).asInstanceOf[JMap[String, Object]]
        if (url.endsWith("/auth/token")) {
          val reader = new FhLetGo()
          if ("data" == shape) {
            res.put("body", res.get("json").asInstanceOf[Supplier[Object]].get())
            res.put("stream", reader)
          }
          else res.put("body", reader)
          if ("read by its json" != shape) res.remove("json")
          held += reader
        }
        res
      }
      exchangeClient(fetch).direct(jmap("path" -> "/thing"))
      got += shape + ": " + held.map(_.count).mkString(" ")
      if ("data" == shape) data = wire
    }
    credentialIs("exchange.letGo.unread.token", data.authof(data.api()(0)), "ACCESS01")
    eqs("exchange.letGo.unread", "a reader: 1, data: 1, read by its json: 0", got.mkString(", "))
  }

  // TEST MODE REFRESHES NOTHING and needs no token endpoint.
  private def testExchangeTestMode(): Unit = {
    val w = new Wire()
    val client = testModeClient(w, "feature" -> exchangeOpts())

    driveUntil(client, () => "" != secretsFeatureOf(client).credential())

    eqi("exchange.testmode.noio", 0, w.calls.size())
    eqs("exchange.testmode.token", "test-access_token", secretsFeatureOf(client).credential())
  }

  // Off by the config where it declares no auth, else by `auth.active: false`:
  // either way the feature places no credential, refreshes no token and retries
  // nothing.
  private def testAuthOff(declared: Boolean): Unit = {
    val secrets = List("OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01")
    def carries(call: JMap[String, Object]): Boolean = {
      val values = String.valueOf(call.get("values"))
      val url = String.valueOf(call.get("url"))
      java.lang.Boolean.TRUE == call.get("has") || secrets.exists(s => values.contains(s) || url.contains(s))
    }
    val sent = ListBuffer.empty[JMap[String, Object]]
    var refreshed = 0
    var unnamed = 0

    // An unnamed exchange names its secret as with auth on, by the scheme's
    // credential option, or not at all where the API declares no scheme.
    val scenarios = List[(String, List[(String, Object)], List[Int])](
      ("a key the chain resolves",
        List("feature" -> secretsOpts(memchain(ENVKEY -> "OFFKEY01"))), List(200)),
      ("an explicit credential",
        cred("OFFKEY02") :+ ("feature" -> secretsOpts(jlist())), List(200)),
      ("a refusal", List("feature" -> secretsOpts(memchain("REFRESH_TOKEN" -> "OFFREFRESH01"),
        "name" -> "refresh_token", "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))), List(401)),
      ("an unnamed refresh exchange", List("refresh" -> "OFFREFRESH01",
        "feature" -> secretsOpts(jlist(), "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))), List(401)),
      ("an unnamed client credentials exchange",
        List("client" -> jmap("id" -> "OFFKEY01", "secret" -> "OFFKEY02"),
          "feature" -> secretsOpts(jlist(), "exchange" -> jmap("active" -> java.lang.Boolean.TRUE,
            "grant" -> "client_credentials"))), List(401)),
    ).filter { case (_, opts, _) =>
      opts.forall { case (k, _) => ("refresh" != k || spends(k)) && ("client" != k || spends("client.id")) }
    }

    for ((what, opts, statuses) <- scenarios) {
      val w = new Wire()
      w.apistatus = statuses
      val off: List[(String, Object)] =
        if (declared) List("auth" -> jmap("active" -> java.lang.Boolean.FALSE)) else Nil
      val client = secretsClient(w, (("allow" -> jmap("op" -> jlist("direct"))) :: opts ++ off)*)

      client.direct(jmap("path" -> "/thing"))

      eqi("authoff.noretry: " + what, 1, w.api().length)
      eqi("authoff.norefresh: " + what, 0, w.token().length)
      check("authoff.nocred: " + what, w.api().nonEmpty && !carries(w.api().head),
        "a credential was sent with auth off: " + w.report())
      eqs("authoff.unresolved: " + what, "", secretsFeatureOf(client).credential())

      sent ++= w.api()
      refreshed += w.token().length
      if (what.startsWith("an unnamed")) unnamed += 1
    }

    println("secrets: auth off by " + (if (declared) "option" else "config") + ": " +
      sent.length + " request(s), " + sent.count(carries) + " credential(s), " +
      refreshed + " token(s)")
    println("secrets: auth off with an unnamed exchange: " + unnamed + " client(s) built")
  }

  // =========================================================================
  // The client-credentials grant: a form body, the client's own Basic
  // credentials, and the token renewed on a refusal or once its life is
  // spent.

  private val CLIENTID = "CLIENT01"
  // Each half is form-encoded before the pair is joined: the colon, the slash
  // and the space must not reach the Basic value as they are.
  private val CLIENTSECRET = "S3CR:ET/01 x"
  private val CLIENTPAIR = "CLIENT01:S3CR%3AET%2F01+x"
  private val GRANTFORM = "grant_type=client_credentials"

  // A store of its own, so the options the caller set do not carry the pair.
  private def clientStore(): CodeProvider =
    new CodeProvider({
      case "client.id" => Some(CLIENTID)
      case "client.secret" => Some(CLIENTSECRET)
      case _ => None
    }, "client")

  private def grantOpts(store: Object, extra: (String, Object)*): JMap[String, Object] = {
    val x = jmap("active" -> java.lang.Boolean.TRUE, "grant" -> "client_credentials")
    extra.foreach { case (k, v) => x.put(k, v) }
    secretsOpts(jlist(store), "exchange" -> x)
  }

  // A grant client with no system.fetch, asked once: the refusal it gets.
  def getOnlyGrantProbe(): String =
    directOutcome(withSecrets { extend =>
      val opts = jmap(
        "base" -> "http://127.0.0.1:9/api",
        "allow" -> jmap("op" -> jlist("direct")),
        "feature" -> grantOpts(clientStore()))
      if (extend) opts.put("extend", jlist(new SecretsFeature()))
      SdkTestSupport.extendedClient(keyed(opts))
    })._2

  private def testClientCredentialsGrant(): Unit = if (spends("client.id")) {
    val probe = jmap("path" -> "/thing")
    var refreshed = 0

    def grant(w: Wire, store: Object, client: (String, Object)*): ProjectNameSDK =
      secretsClient(w, (List("allow" -> jmap("op" -> jlist("direct")), "feature" -> grantOpts(store)) ++
        (if (client.isEmpty) Nil else List("client" -> jmap(client*))))*)

    def errof(res: JMap[String, Object]): String = res.get("err") match {
      case err: Throwable => errtext(err)
      case _ => ""
    }

    // Every refresh was the grant: this form body, and the client's own
    // Basic credentials.
    def granted(w: Wire, body: String, pair: String, what: String): Unit = {
      for (t <- w.token()) {
        eqs("grant.ctype: " + what, "application/x-www-form-urlencoded", String.valueOf(t.get("ctype")))
        eqs("grant.basic: " + what,
          "Basic " + Base64.getEncoder.encodeToString(pair.getBytes(StandardCharsets.UTF_8)),
          String.valueOf(t.get("authz")))
        eqs("grant.body: " + what, body, String.valueOf(t.get("body")))
        eqs("grant.redirect: " + what, "manual", String.valueOf(t.get("redirect")))
      }
      refreshed += w.token().length
    }

    var w = new Wire()
    var res = grant(w, clientStore(), "scope" -> "payments:read accounts").direct(probe)
    check("grant.ok", java.lang.Boolean.TRUE == res.get("ok"), errof(res))
    eqi("grant.one", 1, w.token().length)
    granted(w, GRANTFORM + "&scope=payments%3Aread+accounts", CLIENTPAIR, "with a scope")
    if (w.api().nonEmpty) credentialIs("grant.token", w.authof(w.api().head), "ACCESS01")

    w = new Wire()
    w.expires = Some(3600)
    var client = grant(w, clientStore())
    client.direct(probe)
    client.direct(jmap("path" -> "/next"))
    eqi("grant.kept", 1, w.token().length)
    granted(w, GRANTFORM, CLIENTPAIR, "without a scope")
    if (2 <= w.api().length) credentialIs("grant.next", w.authof(w.api()(1)), "ACCESS01")

    val explicit = Seq[(String, Object)]("id" -> "EXPLICITID01", "secret" -> "EXPLICITSECRET01")
    // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
    val exchanging = OptionUtility.setSchemes(SdkTestSupport.setOf(SdkTestSupport.atPath(jmap("client" -> jmap(explicit*), "base" -> BASE))))
      .find(s => null != exchangeOf(s))
    val exchange = exchanging.map(exchangeOf).orNull
    val exchangeUrl = if (null == exchange) null else text(exchange.get("url"))
    val exchangeScope = if (null == exchange) null else text(exchange.get("scope"))
    w = new Wire()
    exchanging.foreach(s => w.tokenpath = tokenPath(s))
    client = grant(w, clientStore(), explicit*)
    res = client.direct(probe)
    check("grant.explicit.ok", java.lang.Boolean.TRUE == res.get("ok"), errof(res))
    eqi("grant.explicit.one", 1, w.token().length)
    if (null != exchangeUrl && w.token().nonEmpty) {
      eqs("grant.explicit.url", exchangeUrl, String.valueOf(w.token().head.get("url")))
    }
    granted(w, GRANTFORM + (if (null == exchangeScope) "" else
      "&scope=" + java.net.URLEncoder.encode(exchangeScope, StandardCharsets.UTF_8)),
      "EXPLICITID01:EXPLICITSECRET01", "explicit options")
    eqs("grant.explicit", "EXPLICITID01",
      secretsFeatureOf(client).sekreto().getfrom("options", "client.id"))

    w = new Wire()
    w.apistatus = List(401, 200)
    res = grant(w, clientStore()).direct(probe)
    check("grant.refusal.ok", java.lang.Boolean.TRUE == res.get("ok"), errof(res))
    eqi("grant.refusal.refreshed", 2, w.token().length)
    eqi("grant.refusal.retried", 2, w.api().length)
    if (2 <= w.api().length) credentialIs("grant.refusal.retry", w.authof(w.api()(1)), "ACCESS02")
    granted(w, GRANTFORM, CLIENTPAIR, "on a refusal")
    val refusal = w.token().length - 1

    w = new Wire()
    w.expires = Some(1)
    client = grant(w, clientStore())
    client.direct(probe)
    Thread.sleep(1100)
    client.direct(probe)
    eqi("grant.expiry.refreshed", 2, w.token().length)
    eqi("grant.expiry.sent", 2, w.api().length)
    if (2 <= w.api().length) credentialIs("grant.expiry.renewed", w.authof(w.api()(1)), "ACCESS02")
    granted(w, GRANTFORM, CLIENTPAIR, "on expiry")
    val expiry = w.token().length - 1

    w = new Wire()
    res = grant(w, new CodeProvider(_ => None, "empty")).direct(probe)
    check("grant.none.refused", java.lang.Boolean.FALSE == res.get("ok"), errof(res))
    check("grant.none.message", errof(res).contains("no client credentials: the provider chain has no " +
      "'client.id', and " + OptionUtility.path("client.id") + " is unset"), errof(res))
    eqi("grant.none.silent", 0, w.calls.size())

    // No system.fetch: a supplied one is the caller's, and is not guarded.
    // Nothing listens on port 9, so a refresh the guard let through fails
    // there. A JVM cannot set its own environment, so the probe runs in a
    // child JVM.
    // It gets this JVM's heap ceiling, which a larger test heap raises.
    val out =
      if ("TRUE" == System.getenv("VOXGIG_GETONLY_GUARD")) getOnlyGrantProbe()
      else {
        val pb = new ProcessBuilder(
          ProcessHandle.current().info().command().orElse("java"),
          s"-Xmx${Runtime.getRuntime.maxMemory / 1048576}m", "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
          "-cp", System.getProperty("java.class.path"), "SecretsGrantProbe")
        pb.environment().put("VOXGIG_GETONLY_GUARD", "TRUE")
        pb.redirectError(ProcessBuilder.Redirect.INHERIT)
        val proc = pb.start()
        val text = new String(proc.getInputStream.readAllBytes(), StandardCharsets.UTF_8)
        eqi("grant.getonly.exit", 0, proc.waitFor())
        text
      }
    val getonly = if (out.contains("[GET-ONLY GUARD] blocked POST /api/auth/token")) 1 else 0
    eqi("grant.getonly", 1, getonly)

    // Refreshed, refused, and the second refresh fails: the refusal is the
    // answer. Then the first refresh fails.
    w = new Wire()
    w.apistatus = List(401)
    w.tokenstatus = List(200, 500)
    client = grant(w, clientStore())
    val failed = client.direct(probe)
    eqi("grant.failed.refreshed", 2, w.token().length)
    check("grant.failed.answer", java.lang.Boolean.FALSE == failed.get("ok"), errof(failed))
    val wb = new Wire()
    wb.tokenstatus = List(500)
    val broken = grant(wb, clientStore()).direct(probe)
    check("grant.broken", errof(broken).contains("token exchange failed: 500"), errof(broken))

    val basic = Base64.getEncoder.encodeToString(CLIENTPAIR.getBytes(StandardCharsets.UTF_8))
    val rootctx = client.getRootCtx()
    val cleaned = rootctx.utility.clean(rootctx, "id " + CLIENTID + ", secret " + CLIENTSECRET + ", basic " + basic)
    val surfaces = List(String.valueOf(client.options()), errof(failed), errof(broken), String.valueOf(cleaned))
    val leaks = surfaces.count(text => List(CLIENTID, CLIENTSECRET, basic).exists(text.contains))
    eqi("grant.leaks", 0, leaks)

    println("secrets: client credentials grant refreshed " + refreshed + " token(s), renewed " + refusal +
      " on a refusal and " + expiry + " on expiry, refused " + getonly + " under GET-only, " +
      leaks + " leak(s)")
  }

  // =========================================================================

  // With the feature active the auth step leaves no mark, since the
  // credential is placed later, at the transport: a refusal reads as the
  // server sent it.
  private def testRefusalReadsBare(): Unit = {
    val bare = "request: 401: [^:]*$".r
    def refused(name: String, w: Wire, feature: JMap[String, Object]): Unit = {
      val client = secretsClient(w, "feature" -> feature)
      val before = w.api().length
      val (reached, lasterr) = driveUntil(client, () => before < w.api().length)
      check(name + ".drive", reached, "no entity op reached the transport")
      val msg = lasterr.split(" \\| ").headOption.getOrElse("")
      check(name, bare.findFirstIn(msg).isDefined, "expected a bare message, got: " + lasterr)
    }
    val seen = Array(0, 0, 0)
    var failed = failures.size()
    def count(i: Int): Unit = {
      if (failed == failures.size()) seen(i) += 1
      failed = failures.size()
    }

    var w = new Wire()
    w.apistatus = List(401)
    refused("bare.resolved", w, secretsOpts(memchain(ENVKEY -> "BAREKEY01")))
    if (w.api().nonEmpty) credentialIs("bare.resolved.sent", w.authof(w.api().head), "BAREKEY01")
    count(0)

    w = new Wire()
    w.apistatus = List(401, 401)
    refused("bare.refreshed", w, secretsOpts(memchain("REFRESH_TOKEN" -> "BAREREFRESH01"),
      "name" -> "refresh_token", "exchange" -> jmap("active" -> java.lang.Boolean.TRUE)))
    eqi("bare.refreshed.tokens", 2, w.token().length)
    eqi("bare.refreshed.retried", 2, w.api().length)
    if (2 <= w.api().length) credentialIs("bare.refreshed.retry", w.authof(w.api()(1)), "ACCESS02")
    count(1)

    w = new Wire()
    w.apistatus = List(401)
    refused("bare.none", w, secretsOpts(memchain("OTHER" -> "x")))
    if (w.api().nonEmpty) check("bare.none.sent", !w.hasauth(w.api().head),
      "nothing resolved, yet a credential went out")
    count(2)

    println("secrets: 401 bare with a resolved credential: " + seen(0) +
      ", after a refresh: " + seen(1) + ", with none: " + seen(2))
  }

  // =========================================================================
  // Beside a credential the caller set.

  private val STATES = List("option", "empty", "key", "token")

  // A header name in lower case, and with its first letter upper case.
  private def spellings(name: String): List[String] = {
    val lower = name.toLowerCase(java.util.Locale.ROOT)
    List(lower, lower.substring(0, 1).toUpperCase(java.util.Locale.ROOT) + lower.substring(1))
  }

  private def whereOf(scheme: JMap[String, Object]): String = OptionUtility.walk(scheme, "auth.in") match {
    case where: String if where.nonEmpty => where
    case _ => "header"
  }

  private def nameOf(scheme: JMap[String, Object]): String = OptionUtility.walk(scheme, "auth.name") match {
    case name: String if name.nonEmpty => name
    case _ => "Authorization"
  }

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  private def ways(scheme: JMap[String, Object], value: String): List[(String, Object)] = {
    val name = nameOf(scheme)
    whereOf(scheme) match {
      case "query" => List("params" -> jmap(name -> value))
      case "cookie" => spellings("cookie").map(header => "headers" -> jmap(header -> ("theme=dark; " + name + "=" + value)))
      case _ => spellings(name).map(header => "headers" -> jmap(header -> value))
    }
  }

  // A value that went out as a credential is one the cleaned copies mask.
  private def registered(sdk: ProjectNameSDK, value: String): Boolean =
    !String.valueOf(sdk.getUtility().clean(sdk.getRootCtx(), value)).contains(value)

  // An operation that declares the scheme's name as an argument, which its match
  // gives or not, through the steps it takes to its response.
  private def operate(client: ProjectNameSDK, scheme: JMap[String, Object], reqmatch: (String, Object)*): Unit = {
    val utility = client.getUtility()
    val arg = jmap("name" -> nameOf(scheme), "orig" -> nameOf(scheme), "kind" -> whereOf(scheme))
    val point = jmap("parts" -> jlist("thing"), "args" -> jmap("params" -> jlist(), whereOf(scheme) -> jlist(arg)),
      "params" -> jlist(), "alias" -> jmap(), "transform" -> jmap())
    val ctx = utility.makeContext(jmap("opname" -> "load", "point" -> point, "reqmatch" -> jmap(reqmatch*)),
      client.getRootCtx())
    utility.makeSpec(ctx)
    utility.makeRequest(ctx)
  }

  private lazy val OWNED: JMap[String, Object] = jmap("auth" -> jmap("in" -> CREDIN, "name" -> CREDNAME))

  // The options of a client: the key as its option with the feature off, or the
  // feature on with a chain that resolves nothing, the key, or a refresh token
  // that gets one.
  private def chained(state: String): List[(String, Object)] = {
    val feature: JMap[String, Object] = state match {
      case "option" => jmap("secrets" -> jmap("active" -> java.lang.Boolean.FALSE))
      case "key" => secretsOpts(memchain(ENVKEY -> "HELDKEY01"))
      case "token" => exchangeOpts()
      case _ => secretsOpts(memchain("OTHER" -> "x"))
    }
    val held: List[(String, Object)] = if ("option" == state) cred("HELDKEY01", "PASS01") else Nil
    held ++ List("allow" -> jmap("op" -> jlist("direct")), "feature" -> feature)
  }

  // What a call passes itself goes out as passed, and its refusal refreshes nothing.
  private def testCallPasses(): Unit = {
    var own = 0
    var kept = 0
    for (state <- STATES; way <- ways(OWNED, "OWN01")) {
      val label = "own." + state + "." + way
      val w = new Wire()
      w.apistatus = List(401)
      val client = secretsClient(w, chained(state)*)
      val calls: List[(String, Object)] =
        if ("query" == CREDIN) List("query" -> jmap(CREDNAME -> "OWN01"), "path" -> ("/thing?" + CREDNAME + "=OWN01"))
        else List("ctrl" -> jmap(way), way)
      for (call <- calls) client.direct(jmap("path" -> "/thing", call))
      // A query argument is not the call's own.
      val argued = "query" != CREDIN
      if (argued) operate(client, OWNED, CREDNAME -> "OWN01")

      eqi(label + ".refreshed", 0, w.token().length)
      eqi(label + ".requests", if (argued) 3 else 2, w.api().length)
      own += w.api().length
      for (call <- w.api()) {
        val held = "OWN01" == carried(call, OWNED)
        check(label + ".kept", held, "sent " + call.get("url") + " " + call.get("headers"))
        if (held) kept += 1
      }
    }
    println("secrets: the call's own " + CREDIN + " kept on " + kept + " of " + own + " request(s)")
  }

  // What the client sets gives way to a credential the client holds, and to nothing else.
  private def testClientGivesWay(): Unit = {
    var sent = 0
    var replaced = 0
    // A query argument does as the client's own parameter.
    val argued: List[(List[(String, Object)], List[(String, Object)])] =
      if ("query" == CREDIN) List((Nil, List(CREDNAME -> "OWN01"))) else Nil
    val cases = ways(OWNED, "OWN01").map(way => (List(way), Nil: List[(String, Object)])) ++ argued
    for (on <- List(true, false); state <- STATES; (way, reqmatch) <- cases) {
      val label = "given." + (if (on) "" else "off.") + state + "." + way
      val w = new Wire()
      w.apistatus = List(401)
      val auth: List[(String, Object)] = if (on) Nil else List("auth" -> jmap("active" -> java.lang.Boolean.FALSE))
      val client = secretsClient(w, (chained(state) ++ auth ++ way)*)
      operate(client, OWNED, reqmatch*)

      val refreshed = on && "token" == state
      val held = on && "empty" != state
      eqi(label + ".refreshed", if (refreshed) 2 else 0, w.token().length)
      eqi(label + ".requests", if (refreshed) 2 else 1, w.api().length)
      for ((call, i) <- w.api().zipWithIndex) {
        val value = carried(call, OWNED)
        if (held) {
          credentialIs(label + ".replaced", value,
            if (refreshed) "ACCESS0" + (1 + i) else "HELDKEY01", if ("option" == state) "PASS01" else "")
          replaced += 1
        }
        else {
          eqs(label + ".sent", "OWN01", value)
          sent += 1
        }
      }
      check(label + ".clean", reqmatch.isEmpty || held != registered(client, "OWN01"), "OWN01")
    }
    println("secrets: the client's " + CREDIN + " sent on " + sent + " request(s), replaced on " + replaced)
  }

  // =========================================================================
  // The sets of schemes this SDK chooses between: the chain is asked for each
  // record of the chosen set by the record's id.

  // What the set cases found: records asked, sets of several schemes, Basic
  // sets, signing sets, client sets, refresh tokens asked by their own id and
  // by the credential's name, values given in code, scopes, sets asked again,
  // and the caller's credential beside a set, given way to one, and sent for one.
  private val setsSeen = Array(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

  private def setsSummary(): Unit = {
    val n = setsSeen
    println("secrets: sets asked the chain for " + n(0) + " record(s) of " + n(1) + " set(s) of several " +
      "schemes, " + n(2) + " Basic set(s) and " + n(3) + " signing set(s), and spent the caller's token first " +
      "in " + n(4) + " client set(s)")
    println("secrets: refresh sets asked the chain for the refresh token by its own id in " + n(5) +
      " set(s), and by the credential's name where that held none in " + n(6))
    println("secrets: " + n(7) + " value(s) given in code reached their own scheme, " + n(8) +
      " token request(s) carried their scheme's scope, and " + n(9) + " set(s) resolved in part were asked again")
    println("secrets: the caller's credential went out beside " + n(10) + " set(s) resolved in part, gave way to " +
      n(11) + " other set(s), and went out for " + n(12) + " that resolved none")
  }

  private def text(v: Object): String = v match { case s: String => s; case _ => null }

  // A LIVE client of the set these options name, wired to the recorder and
  // pinned to no other scheme.
  private def setClient(w: Wire, opts: JMap[String, Object]): ProjectNameSDK =
    withSecrets { extend =>
      val all = jmap("base" -> BASE, "system" -> jmap("fetch" -> w.fetch))
      all.putAll(opts)
      if (extend) all.put("extend", jlist(new SecretsFeature()))
      SdkTestSupport.extendedClient(all)
    }

  // What a request carries under one scheme of a set, where that scheme places it.
  private def carried(call: JMap[String, Object], scheme: JMap[String, Object]): String = {
    val where = whereOf(scheme)
    val name = nameOf(scheme)
    val headers = Helpers.toMapAny(call.get("headers"))
    val found = ListBuffer.empty[String]
    if ("query" == where) {
      val url = String.valueOf(call.get("url"))
      val at = url.indexOf('?')
      for (pair <- if (at < 0) Array.empty[String] else url.substring(at + 1).split("&")) {
        val kv = pair.split("=", 2)
        if (name == URLDecoder.decode(kv(0), StandardCharsets.UTF_8)) {
          found += URLDecoder.decode(if (1 < kv.length) kv(1) else "", StandardCharsets.UTF_8)
        }
      }
    }
    else if ("cookie" == where) {
      val cookie = if (headers == null) null else text(headers.get("cookie"))
      for (piece <- if (cookie == null) Array.empty[String] else cookie.split(";")) {
        val kv = piece.trim.split("=", 2)
        if (name == kv(0)) found += (if (1 < kv.length) kv(1) else "")
      }
    }
    else {
      val lower = name.toLowerCase(java.util.Locale.ROOT)
      if (headers != null && headers.containsKey(lower)) found += String.valueOf(headers.get(lower))
    }
    if (found.isEmpty) null else found.mkString(", ")
  }

  private def formed(scheme: JMap[String, Object], value: String): String = {
    val auth = Helpers.toMapAny(scheme.get("auth"))
    val where = Option(if (auth == null) null else text(auth.get("in"))).getOrElse("header")
    val prefix = if ("header" == where && auth != null && text(auth.get("prefix")) != null)
      text(auth.get("prefix")) else ""
    if ("" == prefix) value else prefix + " " + value
  }

  // A store holding each of these records, under the name the chain asks for it by.
  private def memory(entries: (String, String)*): JList[Object] =
    jlist(jmap("kind" -> "memory", "values" -> jmap(entries.map { case (id, value) =>
      com.voxgig.sekreto.envkey(id, None) -> (value: Object) }*)))

  // Options holding each of these records, at its option's path.
  private def holding(entries: (String, String)*): JMap[String, Object] = {
    val opts = new LinkedHashMap[String, Object]()
    for ((id, value) <- entries) SdkTestSupport.place(opts, OptionUtility.path(id), value)
    opts
  }

  private def slotOf(scheme: JMap[String, Object], key: String): String =
    text(Helpers.toMapAny(scheme.get("slot")).get(key))

  private def exchangeOf(scheme: JMap[String, Object]): JMap[String, Object] =
    Helpers.toMapAny(scheme.get("exchange"))

  // The path of the endpoint a scheme's declared exchange refreshes at.
  private def tokenPath(scheme: JMap[String, Object]): String =
    Option(exchangeOf(scheme)).flatMap(x => Option(text(x.get("url"))))
      .map(url => new java.net.URI(url).getPath.replaceAll("^/+", "")).getOrElse("auth/token")

  private def allow(): JMap[String, Object] = jmap("op" -> jlist("direct", "graphql"))

  private def bodyField(body: Object, field: String): String =
    Json.parse(String.valueOf(body)) match {
      case m: JMap[_, _] => text(m.asInstanceOf[JMap[String, Object]].get(field))
      case _ => null
    }

  // A set of one scheme, of this kind and passing this test, where there is one.
  private def alone(kind: String, test: JMap[String, Object] => Boolean = _ => true): JMap[String, Object] =
    SdkTestSupport.sets().find(set => OptionUtility.setSchemes(set) match {
      case List(one) => kind == one.get("kind") && test(one)
      case _ => false
    }).orNull

  // The kinds of scheme that send a key as given, and those that refresh a token.
  private val RAWKINDS = Set("apikey", "bearer")
  private val REFRESHING = Set("client", "refresh")

  // A set of several schemes that each send a key as given.
  private def keys(set: JMap[String, Object]): Boolean = {
    val schemes = OptionUtility.setSchemes(set)
    1 < schemes.length && schemes.forall(x => RAWKINDS.contains(text(x.get("kind"))))
  }

  // How many environment names a set's records take.
  private def envNames(set: JMap[String, Object]): Int =
    SdkTestSupport.setIds(set).map(id => com.voxgig.sekreto.envkey(id, None)).distinct.length

  // A field of a form-encoded body.
  private def formField(body: String, field: String): String =
    body.split("&").map(_.split("=", 2)).find(kv => field == URLDecoder.decode(kv(0), StandardCharsets.UTF_8))
      .map(kv => URLDecoder.decode(if (1 < kv.length) kv(1) else "", StandardCharsets.UTF_8)).orNull

  private def okOf(name: String, res: JMap[String, Object]): Unit =
    check(name + ".ok", java.lang.Boolean.TRUE == res.get("ok"), "direct refused: " + (res.get("err") match {
      case err: Throwable => errtext(err)
      case other => String.valueOf(other)
    }))

  private def testSetRecordsByOwnId(): Unit = {
    // Records that meet as environment names are one variable there.
    val set = SdkTestSupport.sets().find(s => keys(s) && envNames(s) == SdkTestSupport.setIds(s).length).orNull
    if (null == set) return println("SKIP secrets: no set of this SDK sends several schemes that each place a key")
    val ids = SdkTestSupport.setIds(set)
    val failed = failures.size()
    val w = new Wire()
    val client = setClient(w, jmap("auth" -> jmap("scheme" -> set.get("name")), "allow" -> allow(),
      "feature" -> secretsOpts(memory(ids.zipWithIndex.map { case (id, i) => id -> ("CHAINED0" + i) }*))))

    val res = client.direct(jmap("path" -> "/thing"))

    okOf("sets.records", res)
    check("sets.records.sent", w.api().nonEmpty, "no request reached the transport")
    if (w.api().nonEmpty) for (scheme <- OptionUtility.setSchemes(set)) {
      val id = SdkTestSupport.slotIds(scheme).head
      eqs("sets.records." + scheme.get("name"), formed(scheme, "CHAINED0" + ids.indexOf(id)),
        carried(w.api().head, scheme))
    }
    if (failed == failures.size()) {
      setsSeen(0) += ids.length
      setsSeen(1) += 1
    }
  }

  private def testSetNameRefused(): Unit = {
    // The constructor refuses it for a feature of the SDK's own config alone.
    if (!secretsInConfig()) return println("SKIP secrets: this SDK's config declares no secrets feature")
    val set = SdkTestSupport.sets().find(s => 1 < OptionUtility.setSchemes(s).length).orNull
    if (null == set) return println("SKIP secrets: every set of this SDK holds one scheme")
    val err = try {
      ProjectNameSDK.testSDK(null, SdkTestSupport.atPath(jmap("auth" -> jmap("scheme" -> set.get("name")),
        "feature" -> secretsOpts(memory(), "name" -> "zzname"))))
      null
    } catch { case e: SdkError => e }
    check("sets.name", err != null, "a name for a set of several schemes was not refused")
    if (err != null) {
      eqs("sets.name.code", "secrets_name", err.code)
      check("sets.name.words", err.msg.contains("'" + set.get("name") + "'"), err.msg)
    }
  }

  private def testSetBasicByIds(): Unit = {
    val set = alone("basic")
    if (null == set) return println("SKIP secrets: no set of this SDK sends HTTP Basic alone")
    val scheme = OptionUtility.setSchemes(set).head
    val slots = SdkTestSupport.slotIds(scheme)
    val (user, pass) = (slots(0), slots(1))
    val failed = failures.size()
    val w = new Wire()
    val client = setClient(w, jmap("auth" -> jmap("scheme" -> set.get("name")), "allow" -> allow(),
      "feature" -> secretsOpts(memory(user -> "CHAINUSER01", pass -> "CHAINPASS01"))))

    val res = client.direct(jmap("path" -> "/thing"))

    okOf("sets.basic", res)
    check("sets.basic.sent", w.api().nonEmpty, "no request reached the transport")
    if (w.api().nonEmpty) eqs("sets.basic.carried", formed(scheme, Base64.getEncoder.encodeToString(
      "CHAINUSER01:CHAINPASS01".getBytes(StandardCharsets.UTF_8))), carried(w.api().head, scheme))
    if (failed == failures.size()) {
      setsSeen(0) += 2
      setsSeen(2) += 1
    }
  }

  private def testSetSignerByIds(): Unit = {
    val set = alone("hmac")
    val features = Helpers.toMapAny(SCALAPACKAGE.core.Config.sharedConfig().get("feature"))
    if (null == set || features == null || features.get("hmac") == null) {
      return println("SKIP secrets: no set of this SDK signs alone with the hmac feature generated")
    }
    val scheme = OptionUtility.setSchemes(set).head
    val slots = SdkTestSupport.slotIds(scheme)
    val (id, secret) = (slots(0), slots(1))
    val header = Option(Helpers.toMapAny(scheme.get("hmac"))).flatMap(h => Option(text(h.get("header"))))
      .getOrElse("authorization").toLowerCase(java.util.Locale.ROOT)
    val every = ListBuffer.empty[(String, Object)]
    var requests = 0
    def signedBy(opts: JMap[String, Object]): String = {
      val sent = new ArrayList[JMap[String, Object]]()
      val fetch: BiFunction[String, JMap[String, Object], Object] =
        (_: String, fetchdef: JMap[String, Object]) => sent.synchronized {
          val lowered = new LinkedHashMap[String, Object]()
          Option(Helpers.toMapAny(fetchdef.get("headers"))).foreach(_.forEach((k, v) =>
            lowered.put(k.toLowerCase(java.util.Locale.ROOT), String.valueOf(v))))
          sent.add(lowered)
          val json: Supplier[Object] = () => new LinkedHashMap[String, Object]()
          jmap("status" -> java.lang.Integer.valueOf(200), "statusText" -> "OK",
            "headers" -> jmap("content-type" -> "application/json"), "json" -> json)
        }
      val feature = new LinkedHashMap[String, Object]()
      Option(Helpers.toMapAny(opts.get("feature"))).foreach(feature.putAll)
      feature.put("hmac", jmap("active" -> java.lang.Boolean.TRUE))
      if (features.get("test") != null) feature.put("test", jmap("active" -> java.lang.Boolean.FALSE))
      val all = new LinkedHashMap[String, Object](opts)
      all.putAll(jmap("test" -> jmap("active" -> java.lang.Boolean.TRUE), "base" -> "http://sign.test",
        "path" -> jmap("prefix" -> "", "suffix" -> ""), "auth" -> jmap("scheme" -> set.get("name")),
        "allow" -> allow(), "system" -> jmap("fetch" -> fetch, "now" -> java.lang.Long.valueOf(1664932648L),
          "nonce" -> "n0"), "feature" -> feature))
      new ProjectNameSDK(SdkTestSupport.atPath(all)).direct(jmap("method" -> "GET", "path" -> "/thing"))
      sent.synchronized {
        requests += sent.size()
        sent.forEach(headers => every ++= pairs(headers))
        if (sent.isEmpty) null else text(sent.get(0).get(header))
      }
    }

    val failed = failures.size()
    val signed = signedBy(holding(id -> "SIGNID01", secret -> "SIGNSECRET01"))
    val chained = signedBy(jmap("feature" -> secretsOpts(memory(id -> "SIGNID01", secret -> "SIGNSECRET01"))))
    check("sets.signer.given", signed != null && "" != signed, "the signer signed nothing with its key given")
    eqs("sets.signer.chained", signed, chained)
    if (failed == failures.size()) {
      // With the exchange on, the set has no scheme to place a refreshed token:
      // it refreshes none, and its request goes out signed as before.
      val exchanging = holding(id -> "SIGNID01", secret -> "SIGNSECRET01")
      exchanging.put("refresh", "REFRESH01")
      exchanging.put("feature", jmap("secrets" -> jmap("active" -> java.lang.Boolean.TRUE,
        "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))))
      eqs("sets.signer.exchanged", chained, signedBy(exchanging),
        "with the exchange on, the signing set did not sign as without it")
      val beside = every.toList.filter { case (name, value) => header != name && ("authorization" == name ||
        List("SIGNID01", "SIGNSECRET01", "ACCESS").exists(part => String.valueOf(value).contains(part))) }
      eqi("sets.signer.requests", 3, requests)
      check("sets.signer.beside", beside.isEmpty, "a header beside the signature carried a credential: " + beside)
      println("secrets: signed " + requests + " request(s) in " + header + ", " + beside.length +
        " credential header(s) beside it")
    }
    if (failed == failures.size()) {
      setsSeen(0) += 2
      setsSeen(3) += 1
    }
  }

  // Where a scheme sends, and under what name, whatever a header's case.
  private def sentAt(scheme: JMap[String, Object]): String = {
    val name = nameOf(scheme)
    whereOf(scheme) + " " + (if ("header" == whereOf(scheme)) name.toLowerCase(java.util.Locale.ROOT) else name)
  }

  // The one request of a client of a set, with what the caller set and a chain
  // that holds these options.
  private def calledWith(label: String, set: JMap[String, Object], scheme: JMap[String, Object],
      way: (String, Object), ids: List[String]): Option[JMap[String, Object]] = {
    val w = new Wire()
    operate(setClient(w, jmap("auth" -> jmap("scheme" -> set.get("name")), "allow" -> allow(),
      "feature" -> secretsOpts(memory(ids.map(id => id -> "CHAINED01")*)), way)), scheme)
    eqi(label + ".calls", 1, w.api().length)
    w.api().headOption
  }

  // As the auth step has it for the options' own credentials: what the caller
  // sets stands in for the scheme it names, and under the first set's name
  // gives way to another set the chain resolves.
  private def testSetCaller(): Unit = {
    val sets = SdkTestSupport.sets()
    val firsts = sets.take(1).flatMap(set => OptionUtility.setSchemes(set)).filter(x => "hmac" != x.get("kind"))
    val raw = sets.filter(set => envNames(set) == SdkTestSupport.setIds(set).length &&
      OptionUtility.setSchemes(set).forall(x => RAWKINDS.contains(text(x.get("kind")))))
    val several = raw.filter(set => 1 < OptionUtility.setSchemes(set).length)
    val others = raw.filter(set => (set ne sets.head) && firsts.nonEmpty && !OptionUtility.setSchemes(set)
      .exists(x => firsts.exists(one => sentAt(one) == sentAt(x))))
    if (several.isEmpty && others.isEmpty) {
      return println("SKIP secrets: no set of this SDK leaves a name for the caller to set")
    }
    for (set <- several) {
      val schemes = OptionUtility.setSchemes(set)
      for (scheme <- schemes; way <- ways(scheme, "CALLER01")) {
        val label = "sets.caller." + set.get("name") + "." + way
        val rest = schemes.filter(x => x ne scheme)
        for (call <- calledWith(label, set, scheme, way, rest.flatMap(x => SdkTestSupport.slotIds(x)))) {
          eqs(label, "CALLER01", carried(call, scheme))
          rest.foreach(x => eqs(label + "." + x.get("name"), formed(x, "CHAINED01"), carried(call, x)))
          setsSeen(10) += 1
        }
      }
    }
    for (set <- others; scheme <- firsts; way <- ways(scheme, "CALLER01")) {
      val label = "sets.caller." + set.get("name") + "." + way
      for (call <- calledWith(label, set, scheme, way, SdkTestSupport.setIds(set))) {
        eqs(label + ".gave", null, carried(call, scheme))
        setsSeen(11) += 1
      }
      for (call <- calledWith(label, set, scheme, way, Nil)) {
        eqs(label + ".alone", "CALLER01", carried(call, scheme))
        setsSeen(12) += 1
      }
    }
  }

  private def testSetClientTokenFirst(): Unit = {
    val set = alone("client", scheme => exchangeOf(scheme) != null)
    if (null == set) {
      return println("SKIP secrets: no set of this SDK sends a client credentials scheme with a declared exchange")
    }
    val scheme = OptionUtility.setSchemes(set).head
    val url = text(exchangeOf(scheme).get("url"))
    val failed = failures.size()
    val w = new Wire()
    w.apistatus = List(401, 200)
    w.tokenpath = tokenPath(scheme)
    val opts = holding(slotOf(scheme, "token") -> "CALLER01", slotOf(scheme, "id") -> "CLIENT01",
      slotOf(scheme, "secret") -> "SECRET01")
    opts.putAll(jmap("auth" -> jmap("scheme" -> set.get("name")), "allow" -> allow(),
      "feature" -> secretsOpts(jlist(), "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))))
    val client = setClient(w, opts)

    val res = client.direct(jmap("path" -> "/thing"))

    okOf("sets.client", res)
    val api = w.api()
    eqi("sets.client.calls", 2, api.length)
    if (2 <= api.length) {
      eqs("sets.client.first", formed(scheme, "CALLER01"), carried(api.head, scheme))
      eqs("sets.client.retry", formed(scheme, "ACCESS01"), carried(api(1), scheme))
    }
    val refreshed = w.token()
    eqi("sets.client.refreshed", 1, refreshed.length)
    if (refreshed.nonEmpty) {
      if (url != null) eqs("sets.client.url", url, text(refreshed.head.get("url")))
      val body = Option(text(refreshed.head.get("body"))).getOrElse("")
      check("sets.client.grant", body.startsWith("grant_type=client_credentials"), body)
      eqs("sets.client.authz", "Basic " + Base64.getEncoder.encodeToString(
        "CLIENT01:SECRET01".getBytes(StandardCharsets.UTF_8)), text(refreshed.head.get("authz")))
    }
    if (failed == failures.size()) setsSeen(4) += 1
  }

  private def testSetRefreshByOwnId(): Unit = {
    val set = alone("refresh", scheme => exchangeOf(scheme) != null && slotOf(scheme, "refresh") != null)
    if (null == set) {
      return println("SKIP secrets: no set of this SDK sends a refresh scheme with a declared exchange")
    }
    val scheme = OptionUtility.setSchemes(set).head
    val field = Option(text(exchangeOf(scheme).get("request"))).getOrElse("refresh_token")
    val token = slotOf(scheme, "token")
    val renew = slotOf(scheme, "refresh")
    def refreshed(label: String, chain: (String, String)*): String = {
      val w = new Wire()
      w.apistatus = List(401, 200)
      w.tokenpath = tokenPath(scheme)
      val opts = holding(token -> "CALLER01")
      opts.putAll(jmap("auth" -> jmap("scheme" -> set.get("name")), "allow" -> allow(),
        "feature" -> secretsOpts(memory(chain*), "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))))
      val res = setClient(w, opts).direct(jmap("path" -> "/thing"))
      okOf(label, res)
      val api = w.api()
      eqi(label + ".calls", 2, api.length)
      if (2 <= api.length) {
        eqs(label + ".first", formed(scheme, "CALLER01"), carried(api.head, scheme))
        eqs(label + ".retry", formed(scheme, "ACCESS01"), carried(api(1), scheme))
      }
      eqi(label + ".refreshed", 1, w.token().length)
      if (w.token().isEmpty) null else bodyField(w.token().head.get("body"), field)
    }

    var failed = failures.size()
    eqs("sets.refresh.own", "CHAINREFRESH01", refreshed("sets.refresh.own", renew -> "CHAINREFRESH01",
      token -> "WRONGREFRESH01"))
    if (failed == failures.size()) setsSeen(5) += 1

    // Where the chain holds it under the credential's name alone, as 5.1.0
    // asked for it, the exchange still finds it.
    failed = failures.size()
    eqs("sets.refresh.credname", "OLDREFRESH01", refreshed("sets.refresh.credname", token -> "OLDREFRESH01"))
    if (failed == failures.size()) setsSeen(6) += 1
  }

  // The values reach the wire through what the chain resolved, which the
  // transport places; prepare shows the options as given.
  private def testSetGivenByOwnName(): Unit = {
    val set = SdkTestSupport.sets().find(s => keys(s) && envNames(s) < SdkTestSupport.setIds(s).length).orNull
    if (null == set) {
      return println("SKIP secrets: no set of this SDK sends two keys whose records meet as environment names")
    }
    val ids = SdkTestSupport.setIds(set)
    val failed = failures.size()
    val w = new Wire()
    val opts = holding(ids.zipWithIndex.map { case (id, i) => id -> ("GIVEN0" + i) }*)
    opts.putAll(jmap("auth" -> jmap("scheme" -> set.get("name")), "allow" -> allow(),
      "feature" -> secretsOpts(jlist())))

    val res = setClient(w, opts).direct(jmap("path" -> "/thing"))

    okOf("sets.given", res)
    check("sets.given.sent", w.api().nonEmpty, "no request reached the transport")
    if (w.api().nonEmpty) for (scheme <- OptionUtility.setSchemes(set)) {
      eqs("sets.given." + scheme.get("name"),
        formed(scheme, "GIVEN0" + ids.indexOf(SdkTestSupport.slotIds(scheme).head)), carried(w.api().head, scheme))
    }
    if (failed == failures.size()) setsSeen(7) += ids.length
  }

  private def testSetClientScope(): Unit = {
    val sets = SdkTestSupport.sets().filter(set => OptionUtility.setSchemes(set) match {
      case List(one) => "client" == one.get("kind") && exchangeOf(one) != null &&
        Option(text(exchangeOf(one).get("scope"))).exists(_.nonEmpty)
      case _ => false
    })
    if (sets.isEmpty) {
      return println("SKIP secrets: no set of this SDK sends a client scheme whose exchange declares a scope")
    }
    for (set <- sets) {
      val scheme = OptionUtility.setSchemes(set).head
      val label = "sets.scope." + set.get("name")
      val failed = failures.size()
      val w = new Wire()
      w.tokenpath = tokenPath(scheme)
      val opts = holding(slotOf(scheme, "id") -> "CLIENT01", slotOf(scheme, "secret") -> "SECRET01")
      opts.putAll(jmap("base" -> "http://grant.test/api", "auth" -> jmap("scheme" -> set.get("name")),
        "allow" -> allow(), "feature" -> secretsOpts(jlist(), "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))))

      val res = setClient(w, opts).direct(jmap("path" -> "/thing"))

      okOf(label, res)
      val refreshed = w.token()
      eqi(label + ".refreshed", 1, refreshed.length)
      if (refreshed.nonEmpty) eqs(label, text(exchangeOf(scheme).get("scope")),
        formField(Option(text(refreshed.head.get("body"))).getOrElse(""), "scope"))
      if (failed == failures.size()) setsSeen(8) += 1
    }
  }

  private def testSetPartAskedAgain(): Unit = {
    val sets = SdkTestSupport.sets().filter { set =>
      val schemes = OptionUtility.setSchemes(set)
      2 == schemes.length && schemes.exists(x => REFRESHING.contains(text(x.get("kind"))) && exchangeOf(x) != null) &&
        schemes.exists(x => RAWKINDS.contains(text(x.get("kind"))))
    }
    if (sets.isEmpty) {
      return println("SKIP secrets: no set of this SDK sends a key beside a scheme that refreshes its token")
    }
    for (set <- sets) {
      val schemes = OptionUtility.setSchemes(set)
      val refresher = schemes.find(x => REFRESHING.contains(text(x.get("kind")))).get
      val key = schemes.find(x => RAWKINDS.contains(text(x.get("kind")))).get
      val keyid = SdkTestSupport.slotIds(key).head
      val label = "sets.again." + set.get("name")
      // A JVM cannot set its own environment, so the chain's later answer is
      // a provider of the test's own.
      var late: Option[String] = None
      val failed = failures.size()
      val w = new Wire()
      w.tokenpath = tokenPath(refresher)
      val opts =
        if ("client" == refresher.get("kind"))
          holding(slotOf(refresher, "id") -> "CLIENT01", slotOf(refresher, "secret") -> "SECRET01")
        else holding(slotOf(refresher, "refresh") -> "REFRESH01")
      opts.putAll(jmap("base" -> "http://grant.test/api", "auth" -> jmap("scheme" -> set.get("name")),
        "allow" -> allow(), "feature" -> secretsOpts(jlist(new CodeProvider(name => if (keyid == name) late else None)),
          "exchange" -> jmap("active" -> java.lang.Boolean.TRUE))))
      val client = setClient(w, opts)

      val first = client.direct(jmap("path" -> "/one"))
      late = Some("LATEKEY01")
      val second = client.direct(jmap("path" -> "/two"))

      okOf(label + ".first", first)
      okOf(label + ".second", second)
      val api = w.api()
      eqi(label + ".calls", 2, api.length)
      if (2 <= api.length) {
        eqs(label + ".before", null, carried(api.head, key))
        eqs(label + ".key", formed(key, "LATEKEY01"), carried(api(1), key))
        eqs(label + ".refresher", formed(refresher, "ACCESS01"), carried(api(1), refresher))
      }
      if (failed == failures.size()) setsSeen(9) += 1
    }
  }

  def main(args: Array[String]): Unit = {
    // Read from the config, never from a probe: an SDK whose config declares
    // no auth places no credential, and these tests assert on the one it places.
    val declared = SdkTestSupport.atHome(
      SCALAPACKAGE.core.Config.sharedConfig().get("options").asInstanceOf[JMap[String, Object]]).containsKey("auth")
    if (!declared) {
      println("SKIP secrets: this SDK's config declares no auth, so it places no credential")
    }

    val placing: List[(String, () => Unit)] = List(
      "inactive" -> testInactive,
      "optionWins" -> testOptionWins,
      "omittedDefers" -> testOmittedDefers,
      "customProvider" -> testCustomProvider,
      "specFromMap" -> testSpecFromMap,
      "missLeavesHeaderOff" -> testMissLeavesHeaderOff,
      "authOffSuppresses" -> testAuthOffSuppresses,
      "failClosedEntity" -> testFailClosedEntity,
      "failClosedRaw" -> testFailClosedRaw,
      "failClosedUnbuildableChain" -> testFailClosedUnbuildableChain,
      "transientRecovery" -> testTransientRecovery,
      "interruptEndsLookup" -> testInterruptEndsLookup,
      "providerFindsClassLoader" -> testProviderFindsClassLoader,
      "lockOfTheCall" -> testLockOfTheCall,
      "uncachedMissRetracts" -> testUncachedMissRetracts,
      "cachedMissIsReasked" -> testCachedMissIsReasked,
      "cachedHitIsKept" -> testCachedHitIsKept,
      "secretNameConfigurable" -> testSecretNameConfigurable,
      "sekretoIsLive" -> testSekretoIsLive,
      "pluginVocabulary" -> testPluginVocabulary,
      "envBuiltin" -> testEnvBuiltin,
      "exchangeRefreshesAndRetries" -> testExchangeRefreshesAndRetries,
      "exchangeRefusedStream" -> testExchangeRefusedStream,
      "exchangeOneRefreshManyRequests" -> testExchangeOneRefreshManyRequests,
      "exchangeRenewsOnExpiry" -> testExchangeRenewsOnExpiry,
      "exchangeRotated" -> testExchangeRotated,
      "exchangeUrl" -> testExchangeUrl,
      "exchangeBodyIsJson" -> testExchangeBodyIsJson,
      "exchangeExplicitRefreshWins" -> testExchangeExplicitRefreshWins,
      "exchangeAuthOffNotRetried" -> testExchangeAuthOffNotRetried,
      "exchangeNoRefresh" -> testExchangeNoRefresh,
      "exchangeRedirectRefused" -> testExchangeRedirectRefused,
      "exchangeRedirectSameOrigin" -> testExchangeRedirectSameOrigin,
      "exchangeLetsGo" -> testExchangeLetsGo,
      "exchangeAnswerLetsGo" -> testExchangeAnswerLetsGo,
      "exchangeTestMode" -> testExchangeTestMode,
      "resolvedKeyPaired" -> testResolvedKeyPaired,
      "exchangeRetryPaired" -> testExchangeRetryPaired,
      "exchangeRefusalElsewhere" -> testExchangeRefusalElsewhere,
      "exchangeRePlacedAsPrepareAuth" -> testExchangeRePlacedAsPrepareAuth,
      "clientCredentialsGrant" -> testClientCredentialsGrant,
      "refusalReadsBare" -> testRefusalReadsBare,
      "callPasses" -> testCallPasses,
      "clientGivesWay" -> testClientGivesWay,
      "setRecordsByOwnId" -> testSetRecordsByOwnId,
      "setNameRefused" -> testSetNameRefused,
      "setBasicByIds" -> testSetBasicByIds,
      "setSignerByIds" -> testSetSignerByIds,
      "setCaller" -> testSetCaller,
      "setClientTokenFirst" -> testSetClientTokenFirst,
      "setRefreshByOwnId" -> testSetRefreshByOwnId,
      "setGivenByOwnName" -> testSetGivenByOwnName,
      "setClientScope" -> testSetClientScope,
      "setPartAskedAgain" -> testSetPartAskedAgain,
    )
    val cases: List[(String, () => Unit)] =
      (if (declared) placing else Nil) :+ ("authOff" -> (() => testAuthOff(declared)))

    // Where the API's scheme signs and none places a key, only auth off runs.
    val keyless = declared && null == SdkTestSupport.keyed(null)
    if (keyless) println("SKIP secrets: " + SdkTestSupport.UNKEYED)

    for ((name, body) <- cases if !keyless || "authOff" == name) {
      try body()
      catch {
        case skip: Skipped => println("SKIP secrets." + name + ": " + skip.getMessage)
        case err: Throwable => fail(name, "threw " + errtext(err))
      }
    }
    // As ts prints them, once the set cases ran, whether or not each skipped.
    if (declared && !keyless) setsSummary()

    println("SECRETS PASS " + npass + " FAIL " + failures.size())
    val it = failures.iterator()
    while (it.hasNext) println("  FAIL " + it.next())
    if (!failures.isEmpty) System.exit(1)
  }
}


// The GET-only case of the client-credentials grant, run in a child JVM whose
// environment sets the guard: a JVM cannot set its own.
object SecretsGrantProbe {
  def main(args: Array[String]): Unit = print(SecretsTestMain.getOnlyGrantProbe())
}
