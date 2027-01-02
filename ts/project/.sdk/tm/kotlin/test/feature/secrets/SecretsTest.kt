package KOTLINPACKAGE.sdktest

// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the kotlin port of tm/ts/test/feature/secrets/Secrets.test.ts.
//
// The contract under test: the credential OPTION the client's scheme binds
// keeps its exact meaning and always wins, because SecretsFeature places it
// FIRST in the provider chain (a provider named `options`) -
// explicit-beats-lookup falls out of sekreto's first-hit rule rather than
// from special-case logic.
// With the feature inactive nothing changes at all. With it active and the
// option unset, the chain (a memory store, a custom provider, a vault)
// supplies the credential instead.
//
// This file lives in the test `feature/` container on purpose: `target add`
// trims it, along with the feature source and the vendored library, for a
// project whose model does not select `secrets`.
//
// THE CLIENT IS LIVE AND THE TRANSPORT IS THE THING COUNTED. Every wire
// assertion here runs against a real client whose `system.fetch` is the
// recorder - never `testSDK`, whose test feature REPLACES the fetcher with
// its own in-memory mock and would leave a `system.fetch` counter at zero
// for a healthy SDK carrying no secrets feature at all. An assertion that
// cannot fail pins no rule, so each fail-closed case additionally carries a
// CONTROL leg: the same construction with a WORKING provider must reach the
// same recorder exactly once, carrying the credential. Only then does a
// zero from the broken provider mean REFUSED rather than UNWIRED. And the
// refusal is matched on the PROVIDER'S OWN message, so an unrelated failure
// (a missing route, a blocked op) cannot stand in for fail-closed.
//
// The feature is CONSTRUCTED DIRECTLY and adopted through the `extend`
// option ONLY when the generated Config did not already install it, so
// these tests hold in any generated tree - and never double the feature
// (two transport wraps, two refreshes) in one that did.
//
// NO ENVIRONMENT VARIABLES. The JVM has no supported way to set one for the
// current process, so the ts/go/js suites' `env` chains become `memory`
// chains and custom Provider objects here. The rule under test - the chain
// answers when the option does not - is identical either way.

import java.io.InputStream
import java.net.URI
import java.net.URLDecoder
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ForkJoinPool
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock
import java.util.function.BiFunction
import java.util.function.Supplier

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestInfo

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.SecretsFeature
import KOTLINPACKAGE.feature.secrets.sekreto.Provider
import KOTLINPACKAGE.feature.secrets.sekreto.ProviderSpec
import KOTLINPACKAGE.feature.secrets.sekreto.envkey
import KOTLINPACKAGE.sdktest.FeatureHarness.FhLetGo
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.bareRequest

@Suppress("UNCHECKED_CAST")
class SecretsTest {

  // -------------------------------------------------------------------
  // The recording transport: system.fetch for a LIVE client, scripting one
  // status per API call (the last repeating) and a token endpoint for the
  // exchange tests.

  class Call(
    val url: String,
    val auth: String,
    val hasAuth: Boolean,
    val body: String,
    val redirect: Any? = null,
    val values: String = "",
    val ctype: String = "",
    val authz: String = "",
    // The headers as sent, as spelled.
    val headers: Map<String, String> = mapOf(),
  )

  class Wire {
    private val lock = Object()
    private val recorded = mutableListOf<Call>()

    var apistatus: List<Int> = listOf(200)
    var tokens: List<String> = listOf("ACCESS01", "ACCESS02", "ACCESS03")
    var tokenpath: String = "auth/token"
    var respfield: String = "access_token"

    // A token endpoint that starts refusing after `tokenok` successful
    // refreshes (0 refuses the first).
    var tokenok: Int = Int.MAX_VALUE

    // The expires_in each token answer states, when set.
    var expires: Int? = null

    private var issued = 0
    private var apicalls = 0

    // A java.util.function.BiFunction, not a bare kotlin lambda: that is the
    // shape utility/Fetcher.kt dispatches on, and a Function2 would be
    // silently ignored.
    val fetch: BiFunction<String, MutableMap<String, Any?>, Any?> =
      BiFunction { url, fetchdef -> serve(url, fetchdef) }

    private fun serve(url: String, fetchdef: MutableMap<String, Any?>): Any? {
      synchronized(lock) {
        // The credential is SNAPSHOT here, not referenced: the retry path
        // rewrites the same headers map in place, so a stored reference
        // would make every earlier record show the newest token.
        val values = mutableListOf<String>()
        val headers = fetchdef["headers"]
        if (headers is Map<*, *>) {
          for (e in headers.entries) {
            values.add(e.value?.toString() ?: "")
          }
        }
        val body = fetchdef["body"]
        val named = headers as? Map<*, *>
        val auth = placed(url, named)
        recorded.add(Call(url, auth ?: "", null != auth, if (body is String) body else "", fetchdef["redirect"],
          values.joinToString("\n"), named?.get("content-type") as? String ?: "",
          named?.get("authorization") as? String ?: "",
          named?.entries?.associate { it.key.toString() to (it.value?.toString() ?: "") } ?: mapOf()))

        if (url.endsWith("/$tokenpath")) {
          if (issued >= tokenok) {
            issued++
            return response(500, linkedMapOf<String, Any?>("error" to "nope"))
          }
          val token = tokens[minOf(issued, tokens.size - 1)]
          issued++
          val answer = linkedMapOf<String, Any?>(respfield to token)
          if (null != expires) {
            answer["expires_in"] = expires
          }
          return response(200, answer)
        }

        val status = apistatus[minOf(apicalls, apistatus.size - 1)]
        apicalls++
        return response(status, linkedMapOf<String, Any?>("ok" to (status < 400)))
      }
    }

    private fun response(status: Int, payload: Any?): MutableMap<String, Any?> =
      linkedMapOf(
        "status" to status,
        "statusText" to if (status < 400) "OK" else "ERR",
        "headers" to linkedMapOf<String, Any?>(),
        "json" to Supplier<Any?> { payload },
      )

    fun calls(): List<Call> = synchronized(lock) { recorded.toList() }

    /** The recorded calls that did NOT go to the token endpoint. */
    fun api(): List<Call> = calls().filter { !it.url.endsWith("/$tokenpath") }

    fun token(): List<Call> = calls().filter { it.url.endsWith("/$tokenpath") }

    /** What went out, for a message that names the leak rather than counting it. */
    fun wire(): String = calls().joinToString(", ") { it.url + " auth=" + it.auth }
  }

  // -------------------------------------------------------------------
  // Support.

  companion object {
    // What the set tests found, printed once every one has run, skipped or
    // not, in an SDK where they run at all: one that declares auth and places a key.
    private val setsSeen = IntArray(13)

    @AfterAll
    @JvmStatic
    fun setsSummary() {
      val declared = RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig()["options"]) ?: linkedMapOf())
        .containsKey("auth")
      if (!declared || null == RunnerSupport.keyed(null)) {
        return
      }
      val n = setsSeen
      println("secrets: sets asked the chain for ${n[0]} record(s) of ${n[1]} set(s) of several " +
        "schemes, ${n[2]} Basic set(s) and ${n[3]} signing set(s), and spent the caller's token first " +
        "in ${n[4]} client set(s)")
      println("secrets: refresh sets asked the chain for the refresh token by its own id in ${n[5]} " +
        "set(s), and by the credential's name where that held none in ${n[6]}")
      println("secrets: ${n[7]} value(s) given in code reached their own scheme, ${n[8]} token request(s) " +
        "carried their scheme's scope, and ${n[9]} set(s) resolved in part were asked again")
      println("secrets: the caller's credential went out beside ${n[10]} set(s) resolved in part, gave way to " +
        "${n[11]} other set(s), and went out for ${n[12]} that resolved none")
    }

    const val BASE = "http://secrets.test/api"

    // The scheme a default client places its credential with. Its credential
    // slot names the option, and the secret the chain is asked for.
    val SCHEME: Map<String, Any?>? by lazy {
      RunnerSupport.schemeOf(keyed(null)) as Map<String, Any?>?
    }

    val KEY: String by lazy { Option.slotId(SCHEME) ?: "apikey" }

    // The options giving the scheme its credential, and Basic its password.
    fun cred(value: Any?, pass: Any? = null): MutableMap<String, Any?> =
      RunnerSupport.credential(value, pass, SCHEME)

    // Where the credential travels, as the scheme places it, and under the
    // DEFAULT client's auth.name, a header's lower-cased. Read from a default
    // client because a test switching auth off leaves no name to read.
    val CREDIN: String by lazy {
      (SCHEME?.get("auth") as? Map<*, *>)?.get("in") as? String ?: "header"
    }

    val CREDNAME: String by lazy {
      val auth = RunnerSupport.atHome(
        ProjectNameSDK.testSDK(null, RunnerSupport.atPath(keyed(null))).options())["auth"]
      val name = if (auth is Map<*, *>) auth["name"] else null
      if (name !is String || "" == name) "authorization"
      else if ("header" == CREDIN) name.lowercase() else name
    }

    // The credential a request carries where the scheme places it. A request
    // carrying it more than once reads as every copy, joined, so one still
    // holding the refused credential fails.
    fun placed(url: String?, headers: Map<*, *>?): String? {
      val found = mutableListOf<String>()
      if ("query" == CREDIN) {
        val at = url?.indexOf('?') ?: -1
        for (pair in if (null == url || at < 0) listOf<String>() else url.substring(at + 1).split("&")) {
          if (CREDNAME == URLDecoder.decode(pair.substringBefore("="), Charsets.UTF_8)) {
            found.add(URLDecoder.decode(pair.substringAfter("=", ""), Charsets.UTF_8))
          }
        }
      } else if ("cookie" == CREDIN) {
        for (piece in (headers?.get("cookie")?.toString() ?: "").split(";")) {
          val cookie = piece.trim()
          if (CREDNAME == cookie.substringBefore("=")) {
            found.add(cookie.substringAfter("=", ""))
          }
        }
      } else {
        for (e in headers?.entries.orEmpty()) {
          if (CREDNAME.equals(e.key.toString(), ignoreCase = true)) {
            found.add(e.value?.toString() ?: "")
          }
        }
      }
      return if (found.isEmpty()) null else found.joinToString(", ")
    }

    fun credentialOf(fetchdef: Map<String, Any?>): String? =
      placed(fetchdef["url"] as? String, fetchdef["headers"] as? Map<*, *>)

    // The form prepareAuth writes, from the DEFAULT client's auth: under
    // Basic the token is the user half of the encoded pair, and a prefix is
    // space-joined. The query and the cookie take the key as it is.
    val CREDFORM: Pair<String, Boolean> by lazy {
      val auth = if ("header" == CREDIN)
        RunnerSupport.atHome(
          ProjectNameSDK.testSDK(null, RunnerSupport.atPath(keyed(null))).options())["auth"] as? Map<*, *>
      else null
      Pair(auth?.get("prefix") as? String ?: "", "basic" == SCHEME?.get("kind"))
    }

    // Where the API's scheme signs, each client is pinned to one placing a key.
    fun keyed(opts: Map<String, Any?>?): MutableMap<String, Any?> =
      RunnerSupport.keyed(opts) ?: LinkedHashMap(opts ?: mapOf())

    const val CLIENTID = "CLIENT01"

    // Each half is form-encoded before the pair is joined: the colon, the
    // slash and the space must not reach the Basic value as they are.
    const val CLIENTSECRET = "S3CR:ET/01 x"
    const val CLIENTPAIR = "CLIENT01:S3CR%3AET%2F01+x"
    const val GRANTFORM = "grant_type=client_credentials"

    // A store of its own, so the options the caller set do not carry the pair.
    fun clientStore(): Provider = TestProvider({ name ->
      when (name) {
        "client.id" -> CLIENTID
        "client.secret" -> CLIENTSECRET
        else -> null
      }
    }, "client:test")

    fun grantOpts(xextra: Map<String, Any?>, store: Any?): MutableMap<String, Any?> {
      val x = linkedMapOf<String, Any?>("active" to true, "grant" to "client_credentials")
      x.putAll(xextra)
      return linkedMapOf(
        "secrets" to linkedMapOf<String, Any?>(
          "active" to true,
          "providers" to mutableListOf(store),
          "exchange" to x,
        ),
      )
    }

    // A JVM cannot set its own environment, so the GET-only case runs this
    // in a child JVM.
    @JvmStatic
    fun main(args: Array<String>) {
      print(getOnlyGrantProbe())
    }

    // A grant client with no system.fetch, asked once: the refusal it gets.
    fun getOnlyGrantProbe(): String {
      val opts = keyed(linkedMapOf<String, Any?>(
        "base" to "http://127.0.0.1:9/api",
        "allow" to linkedMapOf<String, Any?>("op" to listOf("direct", "graphql")),
        "feature" to grantOpts(linkedMapOf(), clientStore()),
      ))
      var client = ProjectNameSDK(RunnerSupport.atPath(opts))
      if (client.features.none { it is SecretsFeature }) {
        opts["extend"] = mutableListOf<Any?>(SecretsFeature())
        client = RunnerSupport.extendedClient(opts)
      }
      val err = client.direct(linkedMapOf<String, Any?>("path" to "/thing"))["err"] as? Throwable
      return err?.message ?: "sent"
    }
  }

  // A sekreto Provider built in code.
  class TestProvider(
    private val onlookup: (String) -> String?,
    private val label: String = "custom:test",
  ) : Provider {
    override fun lookup(name: String): String? = onlookup(name)
    override fun describe(): String = label
  }

  // The header value prepareAuth writes for a token.
  private fun credential(token: String, secret: String = ""): String {
    val value = if (CREDFORM.second)
      Base64.getEncoder().encodeToString("$token:$secret".toByteArray(Charsets.UTF_8))
    else token
    return if ("" == CREDFORM.first) value else CREDFORM.first + " " + value
  }

  private fun credentialIs(header: String?, token: String, secret: String = "") {
    assertEquals(credential(token, secret), header,
      "expected the $CREDIN $CREDNAME to carry $token")
  }

  private fun map(vararg pairs: Pair<String, Any?>): MutableMap<String, Any?> =
    linkedMapOf(*pairs)

  // Options with the feature off, whatever the project's model says.
  private fun inactive(opts: Map<String, Any?> = map()): MutableMap<String, Any?> =
    LinkedHashMap(opts).apply { put("feature", map("secrets" to map("active" to false))) }

  private fun secretsFeatureOf(client: ProjectNameSDK): SecretsFeature? =
    client.features.firstOrNull { it is SecretsFeature } as? SecretsFeature

  // Build the client, and ADOPT the feature via `extend` ONLY when the
  // generated Config did not already install it: when this SDK was generated
  // with `secrets` model-active, the ordinary factory path builds the
  // instance, and adding a second via extend would DOUBLE the feature - two
  // transport wraps, two resolutions, and a token refresh the assertions
  // cannot account for.
  private fun withSecrets(build: (Boolean) -> ProjectNameSDK): ProjectNameSDK {
    val client = build(false)
    if (null != secretsFeatureOf(client)) {
      return client
    }
    return build(true)
  }

  // A LIVE client carrying the secrets feature, wired to the recorder, and
  // pinned to a scheme placing a key unless it names its own set.
  private fun secretsClient(w: Wire, sdkopts: MutableMap<String, Any?>, keyed: Boolean = true): ProjectNameSDK {
    val opts = map(
      "base" to BASE,
      "system" to map("fetch" to w.fetch),
    )
    opts.putAll(sdkopts)
    val pinned = if (keyed) keyed(opts) else opts

    return withSecrets { extend ->
      val use = LinkedHashMap(pinned)
      if (extend) {
        use["extend"] = mutableListOf<Any?>(SecretsFeature())
      }
      RunnerSupport.extendedClient(use)
    }
  }

  // The feature options block: one provider (a live Provider object, or a
  // declarative spec / plain map), plus any extra feature options.
  private fun chainOpts(
    provider: Any?,
    extra: MutableMap<String, Any?>? = null,
  ): MutableMap<String, Any?> {
    val fopts = map(
      "active" to true,
      "providers" to mutableListOf<Any?>(provider),
    )
    if (extra != null) {
      fopts.putAll(extra)
    }
    return map("secrets" to fopts)
  }

  private val BROKEN = TestProvider(
    { throw RuntimeException("vault unreachable") }, "broken:test")

  private fun working(value: String) =
    TestProvider({ name -> if (KEY == name) value else null }, "working:test")

  // -------------------------------------------------------------------
  // Driving real entity operations - which is what runs the whole pipeline
  // and reaches the transport. The calls are read off the SDK's config,
  // because this file is a TEMPLATE and no project's entity names are known
  // here.

  // Drives ops until `stop` reports the observable state a test waits for,
  // and returns the last error an op raised (the operation's own outcome is
  // otherwise irrelevant: no seeded data, a scripted response). An op may
  // fail BEFORE the transport, which is why several may need driving. `stop`
  // is handed that last error too, so a fail-closed case can stop on EITHER
  // outcome - the refusal it wants, or a request going out, which is the
  // failure it exists to catch; stopping only on the refusal would report
  // "nothing to assert on" for the leak.
  private fun driveEntityOpUntil(
    client: ProjectNameSDK,
    what: String,
    stop: (Throwable?) -> Boolean,
  ): Throwable? {
    val calls = RunnerSupport.calls(client)
    Assumptions.assumeFalse(calls.isEmpty(), RunnerSupport.UNCALLED)
    var last: Throwable? = null

    for (call in calls) {
      try {
        call()
      } catch (err: Throwable) {
        last = err
      }
      if (stop(last)) {
        return last
      }
    }

    fail<Unit>("no entity operation $what - nothing to assert on")
    return last
  }

  private fun driveEntityOp(client: ProjectNameSDK, w: Wire): Throwable? {
    val before = w.api().size
    return driveEntityOpUntil(client, "reached the transport") { before < w.api().size }
  }

  private fun messageOf(err: Throwable?): String {
    var e = err
    val parts = mutableListOf<String>()
    while (null != e) {
      parts.add(e.message ?: e.toString())
      e = e.cause
    }
    return parts.joinToString(" <- ")
  }

  // Read from the config, never from a probe: an SDK whose config declares no
  // auth places no credential, and these tests assert on the one it places.
  // The auth-off test asserts it places none.
  @BeforeEach
  fun placesCredential(test: TestInfo) {
    if (true == test.testMethod.map { it.name.startsWith("authOff") }.orElse(false)) {
      return
    }
    Assumptions.assumeTrue(
      RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig()["options"]) ?: linkedMapOf())
        .containsKey("auth"),
      "this SDK's config declares no auth, so it places no credential",
    )
    Assumptions.assumeTrue(null != RunnerSupport.keyed(null), RunnerSupport.UNKEYED)
  }

  // ===================================================================
  // The feature-inactive baseline: bit-identical behaviour.

  @Test
  fun inactiveCredentialOptionBehavesExactlyAsBefore() {
    val client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(keyed(inactive(cred("OPTKEY01")))))
    val fetchdef = client.prepare(map("path" to "/"))
    credentialIs(credentialOf(fetchdef), "OPTKEY01")

    assertNull(secretsFeatureOf(client),
      "the feature is switched off: it must not be installed")
  }

  @Test
  fun inactiveNoCredentialMeansNoCredentialHeader() {
    val client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(keyed(inactive())))
    val fetchdef = client.prepare(map("path" to "/"))
    val found = credentialOf(fetchdef)
    assertNull(found, "unexpected $CREDIN $CREDNAME: $found")
  }

  // ===================================================================
  // Active: the provider chain, driven through real entity operations.

  @Test
  fun theCredentialOptionStillWinsOverTheChain() {
    val w = Wire()
    val client = secretsClient(w, cred("OPTKEY01").apply {
      put("feature", chainOpts(working("CHAINKEY01")))
    })

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "OPTKEY01")

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    val sf = secretsFeatureOf(client)
    assertNotNull(sf, "the extend seam did not install the feature")
    assertEquals("OPTKEY01", sf!!.sekreto()!!.getfrom("options", KEY))
  }

  @Test
  fun anOmittedCredentialDefersToTheChainAtTheTransportSeam() {
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(working("CHAINKEY02")),
    ))

    // Before any op, nothing has been resolved.
    assertEquals("", secretsFeatureOf(client)!!.credential(),
      "the chain was consulted before any operation")

    driveEntityOp(client, w)

    // Resolution happens AT THE TRANSPORT - the one seam every wire path
    // crosses - so the credential is ON THE WIRE, not merely resolved.
    credentialIs(w.api()[0].auth, "CHAINKEY02")
    assertEquals("CHAINKEY02", secretsFeatureOf(client)!!.credential())

    // And the shared options map stays FROZEN: prepareAuth clones it on
    // every request, so a feature writing to it would race every concurrent
    // operation.
    assertEquals("", Option.walk(RunnerSupport.atHome(client.options()), KEY),
      "the options map must stay unwritten after construction")
  }

  @Test
  fun anExplicitlyEmptyCredentialAlsoDefersToTheChain() {
    val w = Wire()
    val client = secretsClient(w, cred("").apply {
      put("feature", chainOpts(working("CHAINKEY03")))
    })

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "CHAINKEY03")
  }

  @Test
  fun aResolvedKeyIsPlacedAsPrepareAuthPlacesItThePasswordKept() {
    val w = Wire()
    val client = secretsClient(w, cred(null, "PASS01").apply {
      put("feature", chainOpts(working("CHAINKEY05")))
    })

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "CHAINKEY05", "PASS01")
  }

  @Test
  fun customProviderObjectsAreAcceptedVerbatim() {
    val asked = mutableListOf<String>()
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(TestProvider({ name ->
        synchronized(asked) { asked.add(name) }
        if (KEY == name) "CUSTOM01" else null
      })),
    ))

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "CUSTOM01")
    assertEquals(RunnerSupport.slotIds(SCHEME), synchronized(asked) { asked.toList() })
  }

  @Test
  fun typedProviderSpecsAreAcceptedVerbatim() {
    // The typed arm of the providers list: a ProviderSpec built in code
    // joins the chain without going through `specof`.
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(ProviderSpec(
        kind = "memory",
        values = mapOf(envkey(KEY) to "SPECKEY01"),
      )),
    ))

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "SPECKEY01")
  }

  @Test
  fun declarativeMemorySpecsAreAcceptedAsMaps() {
    // A chain given as plain maps (the shape a config file produces) is
    // turned into ProviderSpecs by sekreto's own `specof`.
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(map(
        "kind" to "memory",
        "values" to map(envkey(KEY) to "MAPKEY01"),
      )),
    ))

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "MAPKEY01")
  }

  @Test
  fun aMissEverywhereLeavesTheHeaderOff() {
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(TestProvider({ null }, "empty:test")),
    ))

    driveEntityOp(client, w)

    // A MISS falls through to an unauthenticated request - and leaves the
    // header ABSENT rather than empty, which is what prepareAuth does.
    assertFalse(w.api()[0].hasAuth,
      "a chain MISS must leave the header off, got \"" + w.api()[0].auth + "\"")
  }

  // A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
  // feature used to override from the layer above.
  //
  // DEFAULT caching here, which is the whole point: `cache: true` is about
  // holding a HIT, and keeping the settled resolution after a miss meant
  // the chain was never asked again for the life of the client. A secret
  // provisioned after startup (a mounted file, a vault policy granted a
  // minute late) was invisible forever, and the only workaround was giving
  // up hit caching entirely.
  @Test
  fun aCachedMissIsReasked() {
    var present = false
    var calls = 0
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(TestProvider({ name ->
        if (KEY != name) null else synchronized(this) {
          calls++
          if (present) "LATEKEY01" else null
        }
      }, "late:test")),
    ))

    driveEntityOp(client, w)
    val first = w.api()[0]
    assertFalse(first.hasAuth && "" != first.auth,
      "the chain has nothing yet, so no credential should go out")

    val asked = synchronized(this) { calls }
    assertTrue(0 < asked)

    // The secret is provisioned while the client is live.
    synchronized(this) { present = true }

    driveEntityOp(client, w)
    credentialIs(w.api().last().auth, "LATEKEY01")

    assertTrue(asked < synchronized(this) { calls },
      "the MISS was cached: a secret that appears later can never be picked up")
  }

  // The other half of the same rule: a HIT is still cached by default, so
  // the fix above must not turn every request into a chain walk.
  @Test
  fun aCachedHitIsKept() {
    var calls = 0
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(TestProvider({ name ->
        if (KEY != name) null else {
          synchronized(this) { calls++ }
          "STABLEKEY01"
        }
      }, "counting:test")),
    ))

    driveEntityOp(client, w)
    driveEntityOp(client, w)

    assertEquals(1, synchronized(this) { calls },
      "a hit must be cached under the default cache: true")
  }

  @Test
  fun authSwitchedOffSuppressesTheCredentialChainOrNoChain() {
    val w = Wire()
    val client = secretsClient(w, cred("OPTKEY01").apply {
      put("auth", mapOf("active" to false))
      put("feature", chainOpts(working("CHAINKEY04")))
    })

    driveEntityOp(client, w)

    // Nothing on the wire, even though the chain would have resolved AND an
    // explicit credential was given.
    assertFalse(w.api()[0].hasAuth,
      "auth switched off must suppress the credential, got \"" + w.api()[0].auth + "\"")

    // The switch survives option validation rather than being replaced by
    // the spec's default.
    assertEquals(false, Option.walk(RunnerSupport.atHome(client.options()), "auth.active"),
      "options auth.active must stay false")
  }

  @Test
  fun secretNameIsConfigurable() {
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(
        map("kind" to "memory", "values" to map("API_TOKEN" to "TOKKEY01")),
        map("name" to "api.token")),
    ))

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "TOKKEY01")
  }

  @Test
  fun sekretoIsLiveForArbitrarySecretsAndRedaction() {
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(map(
        "kind" to "memory",
        "values" to map("DB_PASSWORD" to "dbpass01"),
      )),
    ))

    val secrets = secretsFeatureOf(client)!!.sekreto()!!
    assertEquals("dbpass01", secrets.get("db.password"))
    assertEquals("the password is [redacted], keep it safe",
      secrets.redact("the password is dbpass01, keep it safe"))
  }

  // THE PROVIDER VOCABULARY IS NON-EMPTY.
  //
  // The model's choice of plugin groups IS the SDK's provider vocabulary:
  // Config emits the selected definitions and the feature hands them to
  // Sekreto, which refuses at CONSTRUCTION any kind it was not given. A
  // feature that dropped them on the floor would carry every selected plugin
  // FILE and refuse every one of their kinds at runtime, while every test
  // using only built-in kinds stayed green.
  //
  // Conditional on this project selecting a group at all.
  @Test
  fun aSelectedPluginKindIsInTheSdkVocabulary() {
    val plugins = Config.featurePlugins("secrets")
    if (plugins.isEmpty()) {
      return
    }

    // The memory store holds every record the set asks for, so the chain
    // answers from it and the vault is never asked.
    val ids = listOf(KEY) + RunnerSupport.slotIds(SCHEME).drop(1)
    val held = map()
    ids.forEachIndexed { i, id -> held[envkey(id)] = "VOCAB0" + (i + 1) }
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(map("kind" to "memory", "values" to held)),
    ))

    val catalog = secretsFeatureOf(client)!!.sekreto()!!.catalog
    for (d in plugins) {
      val kind = (d as? Map<String, Any?>)?.get("name") as? String
      assertNotNull(kind, "a selected plugin definition has no kind: $d")
      assertTrue(catalog.has(kind!!),
        "the model selected plugin kind '$kind' but the feature's Sekreto " +
          "does not know it - the definitions never reached the chain")
    }

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "VOCAB01", if (1 < ids.size) "VOCAB02" else "")
  }

  // ===================================================================
  // FAIL CLOSED. sekreto's miss-vs-error invariant: a MISS falls through, an
  // ERROR does not. A broken vault must never degrade into an
  // unauthenticated request.

  @Test
  fun aProviderErrorFailsTheEntityOpAndNothingReachesTheWire() {
    // THE RULE, asserted first so a regression reports the leak itself.
    val w = Wire()
    val client = secretsClient(w, map("feature" to chainOpts(BROKEN)))

    // Stop on EITHER outcome - the refusal, or a request going out. Stopping
    // on the first op driven would report one that fails BEFORE the
    // transport as the provider's refusal.
    val err = driveEntityOpUntil(client, "refused the operation or sent one") {
      last -> 0 < w.api().size || messageOf(last).contains("vault unreachable")
    }

    assertEquals(0, w.api().size,
      "a request must not go out unauthenticated because a provider broke," +
        " but one reached the transport: " + w.wire())
    assertNotNull(err, "the operation must fail rather than proceed")
    assertTrue(messageOf(err).contains("vault unreachable"),
      "the failure must carry the PROVIDER'S own message, got: " + messageOf(err))

    // CONTROL, which makes that zero mean REFUSED rather than UNWIRED: the
    // same construction with a WORKING provider must reach the same
    // transport, once, carrying the credential.
    val control = Wire()
    val ok = secretsClient(control, map("feature" to chainOpts(working("RAWKEY01"))))
    driveEntityOp(ok, control)

    assertEquals(1, control.api().size,
      "the control operation did not reach system.fetch exactly once, so " +
        "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "RAWKEY01")
  }

  // THE RAW PATHS, which run NO feature hooks at all. If resolution lived in
  // the PreSpec hook these would send an unauthenticated request and never
  // notice; they are covered because the TRANSPORT is where resolution
  // happens.
  //
  // `allow.op` is named explicitly: a project that narrows the default set
  // would otherwise turn these into a false RED (the control leg refused
  // before it reached the transport).

  @Test
  fun directCarriesTheChainCredentialAndFailsClosed() {
    val w = Wire()
    val client = secretsClient(w, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(working("DIRECTKEY01")),
    ))

    val res = client.direct(map("path" to "/direct-probe"))
    assertEquals(true, res["ok"], "direct refused: " + res["err"])
    assertEquals(1, w.api().size, "expected one direct call on the wire: " + w.wire())
    credentialIs(w.api()[0].auth, "DIRECTKEY01")

    // And fail-closed holds for raw access too: a broken chain refuses the
    // direct call before anything reaches the wire, IN BAND.
    val broken = Wire()
    val bclient = secretsClient(broken, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(BROKEN),
    ))

    val bres = bclient.direct(map("path" to "/direct-probe"))
    assertEquals(0, broken.api().size,
      "a broken chain must not yield a raw request: " + broken.wire())
    assertEquals(false, bres["ok"], "a broken chain must refuse the raw path")
    assertTrue(messageOf(bres["err"] as? Throwable).contains("vault unreachable"),
      "direct must report the PROVIDER'S own refusal, got: " +
        messageOf(bres["err"] as? Throwable))
  }

  @Test
  fun graphqlCarriesTheChainCredentialAndFailsClosed() {
    val w = Wire()
    val client = secretsClient(w, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(working("GQLKEY01")),
    ))

    val res = client.graphql("{ thing }", null, null)
    assertEquals(true, res["ok"], "graphql refused: " + res["err"])
    assertEquals(1, w.api().size, "expected one graphql call on the wire: " + w.wire())
    credentialIs(w.api()[0].auth, "GQLKEY01")

    val broken = Wire()
    val bclient = secretsClient(broken, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(BROKEN),
    ))

    val bres = bclient.graphql("{ thing }", null, null)
    assertEquals(0, broken.api().size,
      "a broken chain must not yield a graphql request: " + broken.wire())
    assertEquals(false, bres["ok"], "a broken chain must refuse graphql")
    assertTrue(messageOf(bres["err"] as? Throwable).contains("vault unreachable"),
      "graphql must report the PROVIDER'S own refusal, got: " +
        messageOf(bres["err"] as? Throwable))
  }

  // ===================================================================
  // FAIL CLOSED ON A CONSTRUCTION FAILURE. The chain a project configures
  // can be wrong before a single lookup happens, and init() cannot fail the
  // client construction the way ts's throwing init does - so it HOLDS the
  // error (`initerr`) and the transport gate refuses to send.
  //
  // The entry pinned here is one the constructor refuses but init used to
  // never SHOW it: a bare kind name where a spec belongs. init's `when`
  // over the providers list had arms for a Provider, a ProviderSpec and a
  // Map, and no `else` - so the entry was silently DROPPED, the chain got
  // SHORTER rather than broken, and every request went out unauthenticated
  // while the gate had nothing to refuse. That is fail-open by omission,
  // and it survived every other case in this file because each of them
  // configures the chain correctly.
  //
  // Three cases for the three wire paths - the entity pipeline, direct()
  // and graphql() - each with its own CONTROL leg through the SAME live
  // transport, so a zero means REFUSED and not UNWIRED. The refusal is
  // matched on sekreto's OWN message, so an unrelated failure cannot
  // stand in for it.

  // A kind NAME where a provider or spec belongs - the natural slip for a
  // reader of the ts docs. sekreto's constructor refuses exactly this.
  private val MALFORMED: Any? = "hashicorp"
  private val NOTAPROVIDER = "not a provider or a provider spec"

  private fun saysNotAProvider(err: Any?): Boolean =
    (if (err is Throwable) messageOf(err) else err?.toString() ?: "")
      .contains(NOTAPROVIDER)

  @Test
  fun aMalformedProviderEntryFailsTheEntityOpAndNothingReachesTheWire() {
    // CONTROL FIRST, so the zero below is known to be observable at all.
    val control = Wire()
    val ok = secretsClient(control, map("feature" to chainOpts(working("INITKEY01"))))
    driveEntityOp(ok, control)
    assertEquals(1, control.api().size,
      "the control operation did not reach system.fetch exactly once, so " +
        "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "INITKEY01")

    // THE RULE.
    val w = Wire()
    val client = secretsClient(w, map("feature" to chainOpts(MALFORMED)))

    // The feature must still be INSTALLED: a construction failure that
    // silently uninstalled it would be the same fail-open by another route,
    // with nothing downstream gating anything.
    assertNotNull(secretsFeatureOf(client),
      "the secrets feature must stay installed on a construction failure")

    val err = driveEntityOpUntil(client, "refused the operation or sent one") {
      last -> 0 < w.api().size || saysNotAProvider(last)
    }

    assertEquals(0, w.api().size,
      "a malformed providers entry was DROPPED and the shortened chain sent " +
        "an UNAUTHENTICATED request: " + w.wire())
    assertNotNull(err, "the entity op must fail when the chain cannot be built")
    assertTrue(saysNotAProvider(err),
      "the refusal must carry sekreto's own message ($NOTAPROVIDER), got: " +
        messageOf(err))
  }

  @Test
  fun aMalformedProviderEntryFailsDirectRatherThanSending() {
    // CONTROL FIRST.
    val control = Wire()
    val res = secretsClient(control, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(working("INITKEY01")),
    )).direct(map("path" to "/thing"))
    assertEquals(true, res["ok"], "the control request failed: " + res["err"])
    assertEquals(1, control.api().size,
      "the control request did not reach system.fetch exactly once, so " +
        "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "INITKEY01")

    // THE RULE. direct() runs no feature hook at all, so the ONLY thing
    // that can refuse it is the transport gate.
    val w = Wire()
    val out = secretsClient(w, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(MALFORMED),
    )).direct(map("path" to "/thing"))

    assertEquals(0, w.api().size,
      "a malformed providers entry was DROPPED and the shortened chain sent " +
        "an UNAUTHENTICATED direct request: " + w.wire())
    assertEquals(false, out["ok"],
      "a chain that could not be built must refuse the raw path fail-closed")
    assertTrue(saysNotAProvider(out["err"]),
      "the refusal must carry sekreto's own message ($NOTAPROVIDER), got: " +
        messageOf(out["err"] as? Throwable))
  }

  @Test
  fun aMalformedProviderEntryFailsGraphqlRatherThanSending() {
    // CONTROL FIRST.
    val control = Wire()
    val res = secretsClient(control, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(working("INITKEY01")),
    )).graphql("{ thing }", null, null)
    assertEquals(true, res["ok"], "the control request failed: " + res["err"])
    assertEquals(1, control.api().size,
      "the control request did not reach system.fetch exactly once, so " +
        "this test cannot observe a request going out at all: " + control.wire())
    credentialIs(control.api()[0].auth, "INITKEY01")

    // THE RULE.
    val w = Wire()
    val out = secretsClient(w, map(
      "allow" to map("op" to listOf("direct", "graphql")),
      "feature" to chainOpts(MALFORMED),
    )).graphql("{ thing }", null, null)

    assertEquals(0, w.api().size,
      "a malformed providers entry was DROPPED and the shortened chain sent " +
        "an UNAUTHENTICATED graphql request: " + w.wire())
    assertEquals(false, out["ok"],
      "a chain that could not be built must refuse graphql fail-closed")
    assertTrue(saysNotAProvider(out["err"]),
      "the refusal must carry sekreto's own message ($NOTAPROVIDER), got: " +
        messageOf(out["err"] as? Throwable))
  }

  @Test
  fun aProviderRecoversAfterATransientFailure() {
    var calls = 0
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(TestProvider({ name ->
        val n = synchronized(this) { ++calls }
        if (1 == n) {
          throw RuntimeException("vault unreachable")
        }
        if (KEY == name) "RECOVERED01" else null
      }, "flaky:test")),
    ))

    // A failed resolution is never cached, so the second op asks the chain
    // again and succeeds. Holding the failure would mean a transient vault
    // outage poisoned the client permanently.
    driveEntityOpUntil(client, "consulted the chain") { 0 < calls }
    assertEquals(0, w.api().size, "the first op must not reach the wire")

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "RECOVERED01")
  }

  // Makes a call on a thread of its own, or on a worker of a pool, as a
  // parallel stream does. A lookup of the chain leaves only the second.
  private fun calling(pooled: Boolean, call: () -> Unit): Thread {
    if (!pooled) {
      return Thread(call).also { it.start() }
    }
    val pool = ForkJoinPool(1)
    val worker = AtomicReference<Thread>()
    val begun = CountDownLatch(1)
    pool.execute {
      worker.set(Thread.currentThread())
      begun.countDown()
      try {
        call()
      } finally {
        pool.shutdown()
      }
    }
    assertTrue(begun.await(10, TimeUnit.SECONDS), "the pool never ran the call")
    return worker.get()
  }

  // A provider that hangs, as a child process can, ends with the call that
  // asked it once that call's thread is interrupted. The next call asks again.
  @Test
  fun anInterruptEndsTheLookupOfItsCall() {
    for (pooled in listOf(false, true)) {
      val asked = CountDownLatch(1)
      val ended = AtomicBoolean()
      val w = Wire()
      val client = secretsClient(w, map(
        "allow" to map("op" to listOf("direct")),
        "feature" to chainOpts(TestProvider({ name ->
          if (0L < asked.count) {
            asked.countDown()
            try {
              Thread.sleep(20000)
            } catch (e: InterruptedException) {
              ended.set(true)
              throw RuntimeException("vault unreachable")
            }
          }
          if (KEY == name) "RECOVERED01" else null
        }, "hanging:test")),
      ))

      val call = calling(pooled) { client.direct(map("path" to "/one")) }
      assertTrue(asked.await(10, TimeUnit.SECONDS), "the chain was not asked")
      call.interrupt()
      call.join(10000)
      assertTrue(ended.get(), "the lookup outlived its call, on a worker of a pool: $pooled")
      assertEquals(0, w.api().size, "the interrupted call must not reach the wire")

      client.direct(map("path" to "/two"))
      credentialIs(w.api()[0].auth, "RECOVERED01")
    }
  }

  // A provider finds the class loader that a server set for the call, and its
  // inheritable locals, on whatever thread it is asked.
  @Test
  fun aProviderFindsTheClassLoaderOfItsCall() {
    val local = InheritableThreadLocal<String>()
    val loader = object : ClassLoader(javaClass.classLoader) {}
    for (pooled in listOf(false, true)) {
      val found = AtomicBoolean()
      val w = Wire()
      val client = secretsClient(w, map(
        "allow" to map("op" to listOf("direct")),
        "feature" to chainOpts(TestProvider({ name ->
          found.set(loader === Thread.currentThread().contextClassLoader)
          if (KEY == name) "KEY-" + local.get() else null
        }, "loading:test")),
      ))

      calling(pooled) {
        Thread.currentThread().contextClassLoader = loader
        local.set("LOCAL01")
        client.direct(map("path" to "/one"))
      }.join(10000)
      assertTrue(found.get(), "another class loader, on a worker of a pool: $pooled")
      credentialIs(w.api()[0].auth, "KEY-LOCAL01")
    }
  }

  // A program may hold a lock while it calls that its provider takes, or its
  // own fetch during a refresh: both run on the call's thread.
  @Test
  fun aLookupAndARefreshMayTakeALockOfTheirCall() {
    val held = ReentrantLock()
    val took = java.util.Collections.synchronizedList(mutableListOf<String>())
    fun take(who: String) {
      if (held.tryLock(5, TimeUnit.SECONDS)) {
        took.add(who)
        held.unlock()
      }
    }
    val w = Wire()
    val fetch: BiFunction<String, MutableMap<String, Any?>, Any?> = BiFunction { url, fetchdef ->
      take(if (url.endsWith("/" + w.tokenpath)) "the refresh" else "the request")
      w.fetch.apply(url, fetchdef)
    }
    val client = secretsClient(w, map(
      "allow" to map("op" to listOf("direct")),
      "system" to map("fetch" to fetch),
      "feature" to chainOpts(TestProvider({ name ->
        take("the lookup")
        if ("refresh_token" == name) "REFRESH01" else null
      }, "locking:test"), map("name" to "refresh_token", "exchange" to map("active" to true))),
    ))

    calling(false) {
      held.lock()
      try {
        client.direct(map("path" to "/one"))
      } finally {
        held.unlock()
      }
    }.join(20000)
    assertTrue(took.containsAll(listOf("the lookup", "the refresh", "the request")),
      "only these got the lock that their call holds: $took")
    credentialIs(w.api()[0].auth, "ACCESS01")
  }

  @Test
  fun uncachedMissRetractsTheCredential() {
    var have = true
    val w = Wire()
    val client = secretsClient(w, map(
      "feature" to chainOpts(
        TestProvider({ name -> if (KEY == name && synchronized(this) { have }) "REVOCABLE01" else null },
          "revocable:test"),
        map("cache" to false)),
    ))

    driveEntityOp(client, w)
    credentialIs(w.api()[0].auth, "REVOCABLE01")

    synchronized(this) { have = false }

    driveEntityOp(client, w)
    val last = w.api().last()
    assertFalse(last.hasAuth && "" != last.auth,
      "after the chain reports a miss the retracted credential must not go " +
        "out; the wire saw \"" + last.auth + "\"")
  }

  // A provider failure closes the transport gate; a later retry that
  // SUCCEEDS reopens it and every waiting operation goes out with the FRESH
  // credential - never the stale pre-failure header, and never nothing.
  @Test
  fun gateRecoveryLetsWaitingOperationsOutWithTheFreshCredential() {
    var mode = "fail"
    val release = CountDownLatch(1)
    val w = Wire()

    val client = secretsClient(w, map(
      "feature" to chainOpts(
        TestProvider({ name ->
          val m = synchronized(this) { mode }
          if ("fail" == m) {
            throw RuntimeException("vault unreachable")
          }
          if ("slow" == m) {
            release.await(5, TimeUnit.SECONDS)
          }
          if (KEY == name) "FRESH01" else null
        }, "gate:test"),
        map("cache" to false)),
    ))

    // 1. The failure closes the gate: nothing reaches the wire. Stop on
    // EITHER outcome, so an op that fails before the transport is not
    // mistaken for the gate's refusal.
    driveEntityOpUntil(client, "was refused by the gate or sent one") {
      last -> 0 < w.api().size || messageOf(last).contains("vault unreachable")
    }
    assertEquals(0, w.api().size,
      "a failed resolution must keep the wire silent, saw: " + w.wire())

    // 2. Recovery under concurrency: two operations race the slow retry;
    // both must come out carrying the fresh credential.
    synchronized(this) { mode = "slow" }

    // Each thread drives until SOMETHING reached the wire - its own op or
    // the other thread's - which is the state the assertion reads.
    val threads = (1..2).map {
      Thread { driveEntityOpUntil(client, "recovered") { 0 < w.api().size } }
    }
    threads.forEach { it.start() }
    Thread.sleep(50)
    release.countDown()
    threads.forEach { it.join(10000) }

    assertTrue(0 < w.api().size, "recovery must let the operations out")
    for (call in w.api()) {
      credentialIs(call.auth, "FRESH01")
    }
  }

  // ===================================================================
  // ACCESS-TOKEN EXCHANGE.
  //
  // What the chain resolves is a REFRESH token, which is POSTed to a token
  // endpoint for a short-lived ACCESS token; the access token is what the
  // credential header carries; and when the API answers 401 the client
  // refreshes it and tries the same request again, once.

  private fun exchangeClient(
    w: Wire,
    refresh: String,
    exchange: MutableMap<String, Any?>?,
    extra: MutableMap<String, Any?>?,
  ): ProjectNameSDK {
    val x = map("active" to true)
    if (exchange != null) {
      x.putAll(exchange)
    }

    val fopts = map(
      "active" to true,
      "name" to "refresh_token",
      "providers" to mutableListOf<Any?>(
        if ("" == refresh) TestProvider({ null }, "norefresh:test")
        else TestProvider(
          { name -> if ("refresh_token" == name) refresh else null }, "refresh:test")),
      "exchange" to x,
    )

    val opts = map("allow" to map("op" to listOf("direct", "graphql")), "feature" to map("secrets" to fopts))
    if (extra != null) {
      opts.putAll(extra)
    }
    return secretsClient(w, opts)
  }

  private fun bodyField(body: String, field: String): String? {
    val parsed = KOTLINPACKAGE.utility.Json.parse(body)
    return (parsed as? Map<String, Any?>)?.get(field) as? String
  }

  @Test
  fun theRefreshTokenRefreshesAnAccessTokenAndTheRequestCarriesIt() {
    val w = Wire()
    val client = exchangeClient(w, "REFRESH01", null, null)

    client.direct(map("path" to "/thing"))

    assertEquals(1, w.token().size, "expected exactly one token refresh")
    assertEquals("REFRESH01", bodyField(w.token()[0].body, "refresh_token"),
      "the refresh token is sent in the request field")
    assertEquals("manual", w.token()[0].redirect,
      "the exchange must ask its transport to follow no redirect")
    assertEquals(1, w.api().size)
    credentialIs(w.api()[0].auth, "ACCESS01")
  }

  @Test
  fun theRefreshTokenIsMarshalledNotConcatenated() {
    // A refresh token carrying a quote, backslash or newline must arrive as
    // that literal value, not as malformed JSON.
    val tricky = "re\"fresh\\to\nken"
    val w = Wire()
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    val client = exchangeClient(w, "", map("url" to "$BASE/auth/token"), map("refresh" to tricky))

    client.direct(map("path" to "/thing"))

    assertEquals(1, w.token().size)
    assertEquals(tricky, bodyField(w.token()[0].body, "refresh_token"),
      "the refresh token must arrive as its literal value: " + w.token()[0].body)
  }

  @Test
  fun anExplicitRefreshWinsOverTheChain() {
    val w = Wire()
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    val client = exchangeClient(w, "FROMCHAIN", map("url" to "$BASE/auth/token"), map("refresh" to "EXPLICIT01"))

    client.direct(map("path" to "/thing"))
    assertEquals("EXPLICIT01", bodyField(w.token()[0].body, "refresh_token"))
  }

  @Test
  fun oneRefreshServesManyRequests() {
    val w = Wire()
    val client = exchangeClient(w, "REFRESH01", null, null)

    client.direct(map("path" to "/one"))
    client.direct(map("path" to "/two"))
    client.direct(map("path" to "/three"))

    assertEquals(1, w.token().size, "a token still working must not be refreshed")
    assertEquals(3, w.api().size)
  }

  @Test
  fun concurrentFirstRequestsShareOneRefresh() {
    val w = Wire()
    val client = exchangeClient(w, "REFRESH01", null, null)

    val threads = listOf("/a", "/b", "/c", "/d").map { p ->
      Thread { client.direct(map("path" to p)) }
    }
    threads.forEach { it.start() }
    threads.forEach { it.join(10000) }

    assertEquals(1, w.token().size,
      "four operations at once must not open four token requests")
    assertEquals(4, w.api().size)
  }

  @Test
  fun anExpiryRefreshesAnotherTokenAndRetriesTheSameRequest() {
    val w = Wire()
    w.apistatus = listOf(401, 200)
    val client = exchangeClient(w, "REFRESH01", null, null)

    val res = client.direct(map("path" to "/thing"))

    assertEquals(2, w.token().size, "expected a second token refresh")
    assertEquals(2, w.api().size, "expected the request to be retried")
    credentialIs(w.api()[0].auth, "ACCESS01")
    // The retry must carry the NEW token, not the spent one.
    credentialIs(w.api()[1].auth, "ACCESS02")
    assertEquals(true, res["ok"], "the caller sees the successful retry")
  }

  private class Sent(val client: ProjectNameSDK, val wire: Wire, val bodies: List<String>, val status: Any?,
    val err: SdkError?)

  // A PUT with the keys given, refused once.
  private fun sentAgain(vararg given: Pair<String, Any?>): Sent {
    val w = Wire()
    w.apistatus = listOf(401, 200)
    val bodies = mutableListOf<String>()
    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
      if (!url.endsWith("/" + w.tokenpath)) {
        val body = if (fetchdef.containsKey("body")) fetchdef["body"] else "none"
        bodies.add(if (body is InputStream) String(body.readBytes()) else body.toString())
      }
      w.fetch.apply(url, fetchdef)
    }
    val client = exchangeClient(w, "REFRESH01", null, map("system" to map("fetch" to fetch)))
    val utility = client.getUtility()
    val ctx = utility.makeContext(map("opname" to "direct"), client.getRootCtx())
    val fetchdef = client.prepare(map("path" to "/thing"))
    fetchdef.remove("body")
    fetchdef["method"] = "PUT"
    fetchdef.putAll(given)
    return try {
      val res = utility.fetcher(ctx, fetchdef["url"] as String, fetchdef) as Map<*, *>
      Sent(client, w, bodies, res["status"], null)
    } catch (err: SdkError) {
      Sent(client, w, bodies, null, err)
    }
  }

  // A body that is read once goes out again only from a fresh copy; the calls
  // after it carry the renewed token either way.
  @Test
  fun aRefusedStreamGoesOutAgainFromAFreshCopyOrNotAtAll() {
    val stream = { "FILE".byteInputStream() }

    val whole = sentAgain("body" to stream(), "reopen" to stream)
    assertEquals(listOf(200, listOf("FILE", "FILE"), 2), listOf(whole.status, whole.bodies, whole.wire.token().size))
    credentialIs(whole.wire.api()[1].auth, "ACCESS02")

    val once = sentAgain("body" to stream())
    assertEquals(listOf("binary_source_spent", listOf("FILE"), 2),
      listOf(once.err?.code, once.bodies, once.wire.token().size))
    assertTrue(once.err!!.message!!.contains("(status 401)"), once.err.message)
    once.client.direct(map("path" to "/thing"))
    assertEquals(2, once.wire.token().size)
    credentialIs(once.wire.api()[1].auth, "ACCESS02")

    val none = sentAgain()
    assertEquals(listOf(200, listOf("none", "none")), listOf(none.status, none.bodies))
  }

  @Test
  fun aTokenRefreshedOnARefusalIsPlacedAsPrepareAuthPlacesIt() {
    val w = Wire()
    w.apistatus = listOf(401, 200)
    val client = exchangeClient(w, "REFRESH01", null, cred(null, "PASS01"))

    client.direct(map("path" to "/thing"))

    assertEquals(2, w.api().size, "expected the request to be retried")
    credentialIs(w.api()[0].auth, "ACCESS01", "PASS01")
    credentialIs(w.api()[1].auth, "ACCESS02", "PASS01")
  }

  // Whichever scheme the client chose, the re-placed token is what
  // prepareAuth places with it as the credential.
  @Test
  fun aTokenRefreshedOnARefusalIsRePlacedAsPrepareAuthPlacesItForTheSameOptions() {
    val where = { s: Map<*, *>? -> ((s?.get("auth") as? Map<*, *>)?.get("in") as? String) ?: "header" }
    val schemes = (Config.sharedConfig()["schemes"] as? List<*>).orEmpty()
      .mapNotNull { it as? Map<String, Any?> }
    val auths = mutableListOf<MutableMap<String, Any?>>(map())
    for (s in schemes) {
      if ("" != s["name"] && SCHEME?.get("name") != s["name"] &&
          (s["kind"] as? String) in RunnerSupport.PLACING && where(s) == where(schemes.firstOrNull())) {
        auths.add(map("scheme" to s["name"]))
      }
    }
    for (auth in auths) {
      val chosen = schemes.firstOrNull { auth["scheme"] == it["name"] } ?: SCHEME
      val sdkopts = RunnerSupport.credential(null, "PASS01", chosen)
      sdkopts["auth"] = auth
      val w = Wire()
      w.apistatus = listOf(401, 200)
      exchangeClient(w, "REFRESH01", null, LinkedHashMap(sdkopts)).direct(map("path" to "/thing"))

      val held = LinkedHashMap(sdkopts)
      held.putAll(RunnerSupport.credential("ACCESS02", "PASS01", chosen))
      val fetchdef = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(keyed(held)))
        .prepare(map("path" to "/"))

      // The wire records a request that carries no credential as "".
      assertEquals(2, w.api().size, "auth $auth: expected the request to be retried once")
      assertEquals(credentialOf(fetchdef) ?: "", w.api()[1].auth,
        "auth $auth: the re-placed token differs from prepareAuth's")
    }
    println("secrets: re-placed " + auths.size + " refreshed token(s) in the " + CREDIN +
      " as prepareAuth places one")
  }

  // The refresh grant renews a token past its expires_in before it is sent,
  // as the client grant does, and keeps one still in its life.
  @Test
  fun aTokenPastItsExpiresInIsRenewedBeforeItIsSent() {
    var w = Wire()
    w.expires = 3600
    var client = exchangeClient(w, "REFRESH01", null, null)
    client.direct(map("path" to "/one"))
    client.direct(map("path" to "/two"))
    assertEquals(1, w.token().size, "a token still in its life was refreshed")

    w = Wire()
    w.expires = 1
    client = exchangeClient(w, "REFRESH01", null, null)
    client.direct(map("path" to "/one"))
    val before = w.token().size
    Thread.sleep(1100)
    client.direct(map("path" to "/two"))
    val renewed = w.token().size - before
    assertTrue(renewed > 0, "an expired token went out instead of a new one")
    for (call in w.token()) {
      assertEquals("REFRESH01", bodyField(call.body, "refresh_token"),
        "the renewal sends the refresh token")
    }
    assertEquals(2, w.api().size, "the renewal waited for a refusal")
    credentialIs(w.api()[1].auth, "ACCESS0" + w.token().size)
    println("secrets: refresh grant renewed " + renewed + " token(s) on expiry")
  }

  // The wire's transport, its token answers holding what `more` gives for the
  // body of the request too, or refusing it where that is null.
  private fun answering(w: Wire, more: (String) -> Map<String, Any?>?) =
    BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
      val res = w.fetch.apply(url, fetchdef) as MutableMap<String, Any?>
      if (url.endsWith("/auth/token")) {
        val extra = more(fetchdef["body"] as String)
        val body = (res["json"] as Supplier<Any?>).get() as Map<String, Any?>
        if (null == extra) res["status"] = 401 else res["json"] = Supplier<Any?> { body + extra }
      }
      res
    }

  @Test
  fun aNewRefreshTokenAnAnswerGivesIsTheOneSentNextUntilTheStoreChangesItsOwn() {
    var held = 0
    var uncached = 0
    var changed = 0
    var kept = 0

    for (cache in listOf(true, false)) {
      // An endpoint that takes each refresh token once, and answers with the next.
      var store = "REFRESH01"
      var takes = store
      val sent = mutableListOf<String?>()
      val w = Wire()
      w.apistatus = listOf(401, 200, 401, 200, 401, 200)
      val fetch = answering(w) { body ->
        val token = bodyField(body, "refresh_token")
        sent.add(token)
        if (takes != token) null
        else {
          takes = "ROTATED0" + sent.size
          map("refresh_token" to takes)
        }
      }
      val client = secretsClient(w, map(
        "allow" to map("op" to listOf("direct")),
        "system" to map("fetch" to fetch),
        "feature" to chainOpts(
          TestProvider({ name -> if ("refresh_token" == name) store else null }),
          map("name" to "refresh_token", "cache" to cache, "exchange" to map("active" to true))),
      ))

      for (path in listOf("/one", "/two")) {
        assertEquals(true, client.direct(map("path" to path))["ok"], "$path, cache $cache: sent $sent")
      }
      assertEquals(listOf<String?>("REFRESH01", "ROTATED01", "ROTATED02"), sent, "cache $cache")
      if (cache) held += 2 else uncached += 2

      val said = client.getUtility().clean(client.getRootCtx(), "sent ROTATED01, then ROTATED02")
      assertFalse(said.toString().contains("ROTATED0"),
        "the clean registry lacks a new refresh token: $said")

      if (!cache) {
        store = "REFRESH02"
        takes = store
        assertEquals(true, client.direct(map("path" to "/three"))["ok"], "a changed store: sent $sent")
        assertEquals("REFRESH02", sent[3])
        changed++
      }
    }

    // What each kind of request sends next, by what the answer holds.
    val kinds = listOf(
      Triple("refresh", map("refresh" to "NEXT01"), "NEXT01"),
      Triple("refreshToken", map("refreshToken" to "NEXT01", "refresh_token" to "OTHER01"), "NEXT01"),
      Triple("refreshToken", map("refresh_token" to "NEXT01"), "NEXT01"),
      Triple("refresh_token", map("refresh_token" to ""), "REFRESH01"),
      Triple("api_key", map("api_key" to "OTHER01", "refresh_token" to "OTHER01"), "REFRESH01"),
    )
    for ((request, answer, next) in kinds) {
      val w = Wire()
      w.apistatus = listOf(401, 200)
      exchangeClient(w, "REFRESH01", map("request" to request),
        map("system" to map("fetch" to answering(w) { answer }))).direct(map("path" to "/thing"))
      assertEquals(listOf("""{"$request":"REFRESH01"}""", """{"$request":"$next"}"""),
        w.token().map { it.body }, "$request answered $answer")
      kept += if ("REFRESH01" == next) 1 else 0
    }

    println("secrets: rotated refresh tokens: sent next $held of 2, with cache off $uncached of 2, " +
      "a changed store's $changed of 1, another kind's kept $kept of 2")
  }

  // exchange.url is the token endpoint and path is not read, and a client
  // cannot be built with a url that is not absolute http(s).
  @Test
  fun theExchangeUrlIsTheTokenEndpointAndOneNotAbsoluteHttpIsRefused() {
    val url = "https://auth.example.com/auth/token"
    val w = Wire()
    val client = exchangeClient(w, "REFRESH01", map("url" to url, "path" to "not/here"), null)
    client.direct(map("path" to "/thing"))

    assertEquals(listOf(url), w.token().map { it.url }, "the refresh did not go to exchange.url")
    assertEquals(1, w.api().size, "expected one API call")
    assertTrue(w.api()[0].url.startsWith("$BASE/"), "the API left the base: " + w.api()[0].url)
    credentialIs(w.api()[0].auth, "ACCESS01")

    var refused = 0
    for (bad in listOf("auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
        "auth.example.com/token", "http://?x")) {
      val message = try {
        exchangeClient(Wire(), "REFRESH01", map("url" to bad), null)
        ""
      } catch (err: Exception) {
        err.message ?: err.toString()
      }
      assertTrue(message.contains("feature.secrets") && message.contains("url:$bad"),
        "exchange.url $bad was not refused at construction: $message")
      refused++
    }
    println("secrets: exchange.url refreshed " + w.token().size +
      " token(s) at its endpoint, and construction refused " + refused + " url(s)")
  }

  @Test
  fun theRetryHappensOnceNotInALoop() {
    val w = Wire()
    w.apistatus = listOf(401)
    val client = exchangeClient(w, "REFRESH01", null, null)

    client.direct(map("path" to "/thing"))

    assertEquals(2, w.api().size, "exactly one retry")
    assertEquals(2, w.token().size)
  }

  @Test
  fun aStatusOutsideExchangeStatusesIsNotAnExpiry() {
    val w = Wire()
    w.apistatus = listOf(403)
    val client = exchangeClient(w, "REFRESH01", null, null)

    client.direct(map("path" to "/thing"))

    assertEquals(1, w.api().size, "403 is not in the default statuses")
    assertEquals(1, w.token().size)
  }

  @Test
  fun exchangeStatusesIsConfigurable() {
    val w = Wire()
    w.apistatus = listOf(403, 200)
    val client = exchangeClient(w, "REFRESH01",
      map("statuses" to mutableListOf<Any?>(403)), null)

    client.direct(map("path" to "/thing"))
    assertEquals(2, w.api().size, "403 was declared an expiry")
  }

  // A bare request to another origin carries nothing the feature resolves or
  // refreshes, and a refusal from there refreshes nothing.
  @Test
  fun aRefusalFromAnotherOriginRefreshesNoTokenAndCarriesNone() {
    val w = Wire()
    w.apistatus = listOf(403, 200, 403)
    val client = exchangeClient(w, "REFRESH01", map("statuses" to mutableListOf<Any?>(401, 403)), null)

    client.direct(map("path" to "/thing"))
    assertEquals(2, w.token().size, "the API's own refusal refreshes a token")
    credentialIs(w.api()[1].auth, "ACCESS02")

    val ctx = client.getUtility().makeContext(map("opname" to "load"), client.getRootCtx())
    val res = bareRequest(ctx, "http://elsewhere.test/denied",
      map("headers" to map("Range" to "bytes=0-9")))

    assertEquals(403, (res as Map<*, *>)["status"])
    assertEquals(2, w.token().size, "another origin's refusal refreshed a token")
    assertEquals(3, w.api().size, "another origin's refusal was sent again")
    val bare = w.api()[2]
    assertFalse(bare.hasAuth, "a credential went to another origin: " + w.wire())
    assertEquals("bytes=0-9", bare.values, "another origin was sent more than was stated")
    for (secret in listOf("REFRESH01", "ACCESS01", "ACCESS02")) {
      assertFalse(bare.url.contains(secret), "$secret went to another origin")
    }
  }

  @Test
  fun theRequestAndResponseFieldNamesAndPathAreConfigurable() {
    val w = Wire()
    w.tokenpath = "oauth/grant"
    w.respfield = "token"
    val client = exchangeClient(w, "REFRESH01", map(
      "path" to "oauth/grant",
      "request" to "grant",
      "response" to "token",
    ), null)

    client.direct(map("path" to "/thing"))

    assertEquals(1, w.token().size)
    assertTrue(w.token()[0].url.endsWith("/oauth/grant"),
      "the token endpoint is relative to base: " + w.token()[0].url)
    assertEquals("REFRESH01", bodyField(w.token()[0].body, "grant"))
    credentialIs(w.api()[0].auth, "ACCESS01")
  }

  @Test
  fun anExplicitCredentialIsSpentBeforeAnythingIsRefreshed() {
    val w = Wire()
    val client = exchangeClient(w, "REFRESH01", null, cred("HELDTOKEN01"))

    client.direct(map("path" to "/thing"))

    assertEquals(0, w.token().size, "nothing needed refreshing")
    credentialIs(w.api()[0].auth, "HELDTOKEN01")
  }

  @Test
  fun aHeldCredentialThatHasExpiredFallsThroughToTheExchange() {
    val w = Wire()
    w.apistatus = listOf(401, 200)
    val client = exchangeClient(w, "REFRESH01", null, cred("STALETOKEN01"))

    client.direct(map("path" to "/thing"))

    credentialIs(w.api()[0].auth, "STALETOKEN01")
    credentialIs(w.api()[1].auth, "ACCESS01")
  }

  @Test
  fun noRefreshTokenAnywhereIsAnErrorNotAnUnauthenticatedCall() {
    val w = Wire()
    val client = exchangeClient(w, "", null, null)

    val res = client.direct(map("path" to "/thing"))

    assertEquals(false, res["ok"], "expected a failure, got: $res")
    assertEquals(0, w.api().size,
      "a request must not go out unauthenticated because the chain was " +
        "empty: " + w.wire())
    assertTrue(messageOf(res["err"] as? Throwable).contains("no refresh token"),
      "expected the no-refresh-token refusal, got: " +
        messageOf(res["err"] as? Throwable))
  }

  @Test
  fun aFailingTokenEndpointSurfacesTheApiRefusalNotASpin() {
    val w = Wire()
    w.apistatus = listOf(401)
    // The first refresh succeeds; the second (after the 401) does not.
    w.tokenok = 1
    val client = exchangeClient(w, "REFRESH01", null, null)

    val res = client.direct(map("path" to "/thing"))

    assertNotNull(res, "the caller got an answer rather than a hang")
    assertEquals(1, w.api().size, "no retry after a failed refresh")
    assertEquals(false, res["ok"], "the API's own 401 is what the caller sees")
  }

  @Test
  fun authSwitchedOffSuppressesTheCredentialRefusalOrNot() {
    val w = Wire()
    w.apistatus = listOf(401)
    val client = exchangeClient(w, "REFRESH01", null, map("auth" to mapOf("active" to false)))

    client.direct(map("path" to "/thing"))

    assertEquals(1, w.api().size, "a suppressed request must not be retried")
    assertFalse(w.api()[0].hasAuth,
      "no credential may be sent when auth is suppressed, got \"" +
        w.api()[0].auth + "\"")

    // AND NO REFRESH. resolve() runs before withrefresh's suppression
    // check, so the refresh token used to go to the token endpoint in a
    // request body even here. Stopping the retry does not unsend it, and
    // only the token endpoint can see this.
    assertEquals(0, w.token().size,
      "auth switched off suppressed the credential but the refresh token was " +
        "still POSTed to the exchange endpoint")
  }

  // The client-credentials grant: a form body, the client's own Basic
  // credentials, and the token renewed on a refusal or once its life is spent.
  @Test
  fun theClientCredentialsGrant() {
    val probe = map("path" to "/thing")
    var refreshed = 0

    fun grant(w: Wire, client: Map<String, Any?> = mapOf(), store: Any? = clientStore()): ProjectNameSDK {
      val opts = map("allow" to map("op" to listOf("direct", "graphql")), "feature" to grantOpts(mapOf(), store))
      if (client.isNotEmpty()) opts["client"] = client
      return secretsClient(w, opts)
    }

    // Every refresh was the grant: this form body, and the client's own
    // Basic credentials.
    fun granted(w: Wire, body: String, pair: String, what: String) {
      for (t in w.token()) {
        assertEquals("application/x-www-form-urlencoded", t.ctype, "$what: form-encoded")
        assertEquals("Basic " + Base64.getEncoder().encodeToString(pair.toByteArray(Charsets.UTF_8)), t.authz,
          "$what: the client's Basic credentials")
        assertEquals(body, t.body, "$what: the form body")
        assertEquals("manual", t.redirect, "$what: no redirect followed")
      }
      refreshed += w.token().size
    }

    var w = Wire()
    var res = grant(w, mapOf("scope" to "payments:read accounts")).direct(probe)
    assertEquals(true, res["ok"], messageOf(res["err"] as? Throwable))
    assertEquals(1, w.token().size)
    granted(w, "$GRANTFORM&scope=payments%3Aread+accounts", CLIENTPAIR, "with a scope")
    credentialIs(w.api()[0].auth, "ACCESS01")

    w = Wire()
    w.expires = 3600
    var client = grant(w)
    client.direct(probe)
    client.direct(map("path" to "/next"))
    assertEquals(1, w.token().size, "a token still in its life is not refreshed")
    granted(w, GRANTFORM, CLIENTPAIR, "without a scope")
    credentialIs(w.api()[1].auth, "ACCESS01")

    val explicit = mapOf("id" to "EXPLICITID01", "secret" to "EXPLICITSECRET01")
    // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
    val exchanging = Option.setSchemes(RunnerSupport.setOf(RunnerSupport.atPath(map("client" to explicit, "base" to BASE))))
      .firstOrNull { null != it["exchange"] }
    val exchange = exchanging?.get("exchange") as? Map<*, *>
    w = Wire()
    if (null != exchanging) w.tokenpath = tokenPath(exchanging)
    client = grant(w, explicit)
    res = client.direct(probe)
    assertEquals(true, res["ok"], messageOf(res["err"] as? Throwable))
    assertEquals(1, w.token().size, "explicit options: one refresh")
    (exchange?.get("url") as? String)?.let { assertEquals(it, w.token()[0].url, "explicit options: the declared url") }
    val scope = (exchange?.get("scope") as? String)?.let { "&scope=" + java.net.URLEncoder.encode(it, Charsets.UTF_8) }
    granted(w, GRANTFORM + (scope ?: ""), "EXPLICITID01:EXPLICITSECRET01", "explicit options")
    assertEquals("EXPLICITID01", secretsFeatureOf(client)!!.sekreto()!!.getfrom("options", "client.id"))

    w = Wire()
    w.apistatus = listOf(401, 200)
    res = grant(w).direct(probe)
    assertEquals(true, res["ok"], messageOf(res["err"] as? Throwable))
    assertEquals(2, w.token().size, "a refusal refreshes the token")
    assertEquals(2, w.api().size, "the request is retried")
    credentialIs(w.api()[1].auth, "ACCESS02")
    granted(w, GRANTFORM, CLIENTPAIR, "on a refusal")
    val refusal = w.token().size - 1

    w = Wire()
    w.expires = 1
    client = grant(w)
    client.direct(probe)
    Thread.sleep(1100)
    client.direct(probe)
    assertEquals(2, w.token().size, "an expired token is renewed before it is sent")
    assertEquals(2, w.api().size, "the renewal waits for no refusal")
    credentialIs(w.api()[1].auth, "ACCESS02")
    granted(w, GRANTFORM, CLIENTPAIR, "on expiry")
    val expiry = w.token().size - 1

    w = Wire()
    res = grant(w, mapOf(), TestProvider({ null }, "empty:test")).direct(probe)
    assertEquals(false, res["ok"])
    assertTrue(messageOf(res["err"] as? Throwable).contains("no client credentials: the provider chain has no " +
      "'client.id', and " + Option.path("client.id") + " is unset"), messageOf(res["err"] as? Throwable))
    assertEquals(0, w.calls().size)

    // No system.fetch: a supplied one is the caller's, and is not guarded.
    // Nothing listens on port 9, so a refresh the guard let through fails
    // there. The probe runs in a child JVM, with this JVM's heap ceiling.
    val out = if ("TRUE" == System.getenv("VOXGIG_GETONLY_GUARD")) {
      getOnlyGrantProbe()
    } else {
      val pb = ProcessBuilder(
        ProcessHandle.current().info().command().orElse("java"),
        "-Xmx${Runtime.getRuntime().maxMemory() / 1048576}m", "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
        "-cp", System.getProperty("java.class.path"), SecretsTest::class.java.name,
      )
      pb.environment()["VOXGIG_GETONLY_GUARD"] = "TRUE"
      pb.redirectError(ProcessBuilder.Redirect.INHERIT)
      val proc = pb.start()
      val text = proc.inputStream.readAllBytes().toString(Charsets.UTF_8)
      assertEquals(0, proc.waitFor(), text)
      text
    }
    assertTrue(out.contains("[GET-ONLY GUARD] blocked POST /api/auth/token"), out)
    val getonly = 1

    // Refreshed, refused, and the second refresh fails: the refusal is the
    // answer. Then the first refresh fails.
    w = Wire()
    w.apistatus = listOf(401)
    w.tokenok = 1
    client = grant(w)
    val failed = client.direct(probe)
    assertEquals(2, w.token().size)
    assertEquals(false, failed["ok"])
    val wb = Wire()
    wb.tokenok = 0
    val broken = grant(wb).direct(probe)
    assertTrue(messageOf(broken["err"] as? Throwable).contains("token exchange failed: 500"),
      messageOf(broken["err"] as? Throwable))

    val basic = Base64.getEncoder().encodeToString(CLIENTPAIR.toByteArray(Charsets.UTF_8))
    val rootctx = client.getRootCtx()
    val cleaned = rootctx.utility!!.clean.invoke(rootctx,
      "id $CLIENTID, secret $CLIENTSECRET, basic $basic")
    val surfaces = listOf(
      client.options().toString(),
      messageOf(failed["err"] as? Throwable),
      messageOf(broken["err"] as? Throwable),
      cleaned.toString(),
    )
    val leaks = surfaces.count { text -> listOf(CLIENTID, CLIENTSECRET, basic).any { text.contains(it) } }
    assertEquals(0, leaks, "a client credential was carried out: $surfaces")

    println("secrets: client credentials grant refreshed " + refreshed + " token(s), renewed " + refusal +
      " on a refusal and " + expiry + " on expiry, refused " + getonly + " under GET-only, " +
      leaks + " leak(s)")
  }

  @Test
  fun testModeRefreshesNothingAndNeedsNoTokenEndpoint() {
    val w = Wire()

    val client = withSecrets { extend ->
      val opts = map(
        "base" to BASE,
        "allow" to map("op" to listOf("direct", "graphql")),
        "system" to map("fetch" to w.fetch),
        "feature" to map("secrets" to map(
          "active" to true,
          "name" to "refresh_token",
          "providers" to mutableListOf<Any?>(TestProvider(
            { name -> if ("refresh_token" == name) "REFRESH01" else null })),
          "exchange" to map("active" to true),
        )),
      )
      if (extend) {
        opts["extend"] = mutableListOf<Any?>(SecretsFeature())
      }
      RunnerSupport.extendedClient(keyed(opts)) { ProjectNameSDK.testSDK(null, it) }
    }

    client.direct(map("path" to "/thing"))

    assertEquals(0, w.calls().size, "test mode must not do IO: " + w.wire())
    // A deterministic placeholder, so offline suites need no configuration.
    assertEquals("test-access_token", secretsFeatureOf(client)!!.credential())
  }

  // Two real listeners and the SDK's raw HTTP path: a stub follows nothing.
  // The origin answers the exchange as `answer` says and records what else
  // it gets.
  private class Origins {
    val elsewhere: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf<String>())
    val followed: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf<String>())
    val exchanged = java.util.concurrent.atomic.AtomicInteger()
    @Volatile var answer: Pair<Int, String> = 307 to ""
    var origin = ""
    var base = ""
    var away = ""
  }

  private fun withOrigins(run: (Origins) -> Unit) {
    val o = Origins()

    val other = com.sun.net.httpserver.HttpServer.create(
      java.net.InetSocketAddress("127.0.0.1", 0), 0)
    other.createContext("/") { ex ->
      val body = String(ex.requestBody.readAllBytes(), Charsets.UTF_8)
      o.elsewhere.add(ex.requestMethod + " " + ex.requestURI.rawPath + " " + body)
      val out = "{\"access_token\":\"ELSEWHERE01\"}".toByteArray()
      ex.responseHeaders.set("Content-Type", "application/json")
      ex.sendResponseHeaders(200, out.size.toLong())
      ex.responseBody.write(out)
      ex.close()
    }
    val origin = com.sun.net.httpserver.HttpServer.create(
      java.net.InetSocketAddress("127.0.0.1", 0), 0)
    origin.createContext("/") { ex ->
      val body = String(ex.requestBody.readAllBytes(), Charsets.UTF_8)
      val query = ex.requestURI.rawQuery
      val path = ex.requestURI.rawPath + (if (query == null) "" else "?" + query)
      if ("/api/auth/token" == path) {
        o.exchanged.incrementAndGet()
        val answer = o.answer
        ex.responseHeaders.set("Location", answer.second)
        ex.sendResponseHeaders(answer.first, -1)
        ex.close()
      } else {
        o.followed.add((ex.requestMethod + " " + path + " " + body).trim())
        val out = "{\"access_token\":\"MOVED01\"}".toByteArray()
        ex.responseHeaders.set("Content-Type", "application/json")
        ex.sendResponseHeaders(200, out.size.toLong())
        ex.responseBody.write(out)
        ex.close()
      }
    }
    other.start()
    origin.start()

    o.origin = "http://127.0.0.1:" + origin.address.port
    o.base = o.origin + "/api"
    o.away = "http://127.0.0.1:" + other.address.port + "/api/auth/token"

    try {
      run(o)
    } finally {
      origin.stop(0)
      other.stop(0)
    }
  }

  private fun redirectClient(o: Origins, exchange: Map<String, Any?> = mapOf()): ProjectNameSDK =
    withSecrets { extend ->
      // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
      val x = map("active" to true, "url" to o.base + "/auth/token")
      x.putAll(exchange)
      val opts = map(
        "base" to o.base,
        "refresh" to "REFRESH01",
        "allow" to map("op" to listOf("direct", "graphql")),
        "feature" to map("secrets" to map(
          "active" to true,
          "name" to "refresh_token",
          "exchange" to x,
        )),
      )
      if (extend) {
        opts["extend"] = mutableListOf<Any?>(SecretsFeature())
      }
      RunnerSupport.extendedClient(keyed(opts))
    }

  // The direct call's result, and its error message (the result when none).
  private fun directOutcome(client: ProjectNameSDK): Pair<Map<String, Any?>?, String> =
    try {
      val res = client.direct(map("path" to "/thing"))
      val err = res["err"] as? Throwable
      res to (if (null != err) messageOf(err) else res.toString())
    } catch (e: RuntimeException) {
      null to messageOf(e)
    }

  @Test
  fun aRedirectAnsweringTheExchangeIsAFailureAndNothingFollowsIt() {
    withOrigins { o ->
      val answers = listOf(307 to o.away, 308 to o.away, 302 to o.away, 307 to "/api/moved/token")
      val allowed = mutableListOf<String>()
      var refused = 0

      for (a in answers) {
        o.answer = a
        val message = directOutcome(redirectClient(o)).second

        if (message.contains("token exchange failed: " + a.first + " from " + o.base + "/auth/token")) {
          refused++
        } else {
          allowed.add("" + a.first + " to " + a.second + ": " + message)
        }
      }

      println("secrets: exchange refused " + refused + " redirect(s), " +
        (o.elsewhere.size + o.followed.size) + " followed")

      assertEquals(listOf<String>(), o.elsewhere.toList(), "the exchange reached another origin")
      assertEquals(listOf<String>(), o.followed.toList(), "a request followed a refused exchange")
      assertEquals(listOf<String>(), allowed, "a redirect was not a failed exchange")
      assertEquals(answers.size, refused)
    }
  }

  @Test
  fun withTheOptionARedirectOnTheExchangesOwnOriginIsFollowedAndNoOther() {
    withOrigins { o ->
      val sent = " {\"refresh_token\":\"REFRESH01\"}"
      // Each case: the status, the Location, and the path the exchange is
      // asked again at, or null where the redirect is refused.
      val cases = listOf<Triple<Int, String, String?>>(
        Triple(307, "/api/moved/token", "/api/moved/token"),
        Triple(308, o.origin + "/api/moved/token", "/api/moved/token"),
        // A Location of a query alone keeps the path that answered.
        Triple(307, "?step=2", "/api/auth/token?step=2"),
        Triple(307, o.away, null),
        Triple(302, "/api/moved/token", null),
        Triple(307, "/api/auth/token", null),
      )

      val wrong = mutableListOf<String>()
      var followed = 0
      var refused = 0
      var looped = 0

      for ((status, location, path) in cases) {
        o.answer = status to location
        o.followed.clear()
        o.exchanged.set(0)

        val (res, message) = directOutcome(redirectClient(o, mapOf("redirect" to "same-origin")))
        val seen = "" + status + " to " + location + ": " + message + " " + o.followed.toList()

        if (path != null) {
          if (true == res?.get("ok") && 2 == o.followed.size && "POST " + path + sent == o.followed[0]) {
            followed++
          } else {
            wrong.add(seen)
          }
        } else if (o.followed.isEmpty() && message.contains(
            "token exchange failed: " + status + " from " + o.base + "/auth/token")) {
          refused++
        } else {
          wrong.add(seen)
        }

        if ("/api/auth/token" == location) {
          looped = o.exchanged.get()
        }
      }

      println("secrets: exchange opt-in followed " + followed +
        " redirect(s) on its own origin, refused " + refused + ", " +
        o.elsewhere.size + " elsewhere")

      assertEquals(listOf<String>(), o.elsewhere.toList(), "the exchange reached another origin")
      assertEquals(listOf<String>(), wrong)
      assertEquals(3, followed)
      assertEquals(3, refused)
      // A redirect to itself stops at the hop limit.
      assertEquals(6, looped)
    }
  }

  // An answer the exchange or its retry does not hand on is let go once: a
  // refusal retried, a refresh refused, a hop followed. One read for its
  // token is not. direct() hands on no reader, so it lets go of the answer
  // the call ends with.
  @Test
  fun anAnswerTheExchangeOrItsRetryDoesNotHandOnIsLetGoOnce() {
    val retried = Wire()
    retried.apistatus = listOf(401, 200)
    val refused = Wire()
    refused.apistatus = listOf(401)
    refused.tokenok = 1
    val moved = Wire()
    val movedfetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
      if (url.endsWith("/auth/token")) {
        map("status" to 307, "statusText" to "Temporary Redirect",
          "headers" to map("location" to "/api/moved/token"))
      } else {
        moved.fetch.apply(url.replace("/moved/token", "/auth/token"), fetchdef)
      }
    }

    val got = map(
      "retried" to heldBy(retried.fetch, map()),
      "refused" to heldBy(refused.fetch, map()),
      "moved" to heldBy(movedfetch, map("redirect" to "same-origin")))
    assertEquals(map(
      "retried" to listOf("200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0",
        "200 /thing: 1"),
      "refused" to listOf("200 /auth/token: 0", "401 /thing: 1", "500 /auth/token: 1"),
      "moved" to listOf("307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 1")),
      got, "the answers were let go $got time(s)")
  }

  // Each answer a direct call came by, with the times it was let go. It is
  // named by its path alone, since a query may carry the credential.
  private fun heldBy(fetch: BiFunction<String, MutableMap<String, Any?>, Any?>,
    exchange: Map<String, Any?>): List<String> {
    val names = mutableListOf<String>()
    val bodies = mutableListOf<FhLetGo>()
    val counting = BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
      val res = fetch.apply(url, fetchdef)
      if (res is MutableMap<*, *>) {
        val body = FhLetGo()
        (res as MutableMap<String, Any?>)["body"] = body
        names.add("${res["status"]} ${url.substring(BASE.length).substringBefore('?')}")
        bodies.add(body)
      }
      res
    }
    exchangeClient(counting, exchange).direct(map("path" to "/thing"))
    return names.indices.map { "${names[it]}: ${bodies[it].count()}" }
  }

  // A client that refreshes its token with a refresh token, through `fetch`.
  private fun exchangeClient(fetch: BiFunction<String, MutableMap<String, Any?>, Any?>,
    exchange: Map<String, Any?>): ProjectNameSDK {
    val x = map("active" to true)
    x.putAll(exchange)
    val opts = keyed(map(
      "base" to BASE,
      "allow" to map("op" to listOf("direct", "graphql")),
      // The project may give every client a prefix, which the paths a test names leave out.
      "path" to map("prefix" to ""),
      "system" to map("fetch" to fetch),
      "feature" to map("secrets" to map(
        "active" to true,
        "name" to "refresh_token",
        "providers" to mutableListOf<Any?>(TestProvider(
          { name -> if ("refresh_token" == name) "REFRESH01" else null }, "refresh:test")),
        "exchange" to x,
      )),
    ))
    return withSecrets { extend ->
      val use = LinkedHashMap(opts)
      if (extend) {
        use["extend"] = mutableListOf<Any?>(SecretsFeature())
      }
      RunnerSupport.extendedClient(use)
    }
  }

  // A token answer's body that is already data, counting the times it is let go.
  class HeldData : LinkedHashMap<String, Any?>(), java.io.Closeable {
    var released = 0

    override fun close() {
      released++
    }
  }

  // An exchange answer without json() is let go once its token is taken or
  // found missing; one read by its json is not.
  @Test
  fun anExchangeAnswerItsJsonDoesNotReadIsLetGoOnceItsTokenTakenOrNot() {
    val got = map()
    var data: Wire? = null
    for (shape in listOf("a reader", "data", "read by its json")) {
      val wire = Wire()
      val bodies = mutableListOf<Any>()
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
        val res = wire.fetch.apply(url, fetchdef) as MutableMap<String, Any?>
        if (url.endsWith("/auth/token")) {
          var body: Any = FhLetGo()
          if ("data" == shape) {
            val held = HeldData()
            held.putAll((res["json"] as Supplier<Any?>).get() as Map<String, Any?>)
            body = held
          }
          if ("read by its json" != shape) {
            res.remove("json")
          }
          res["body"] = body
          bodies.add(body)
        }
        res
      }
      exchangeClient(fetch, map()).direct(map("path" to "/thing"))
      got[shape] = bodies.map { if (it is HeldData) it.released else (it as FhLetGo).count() }
      if ("data" == shape) {
        data = wire
      }
    }
    credentialIs(data!!.api()[0].auth, "ACCESS01")
    assertEquals(map("a reader" to listOf(1), "data" to listOf(1), "read by its json" to listOf(0)),
      got, "the exchange answers were let go $got time(s)")
  }

  // -------------------------------------------------------------------
  // Off by the config where it declares no auth, else by `auth.active: false`:
  // either way the feature places no credential, refreshes no token and retries
  // nothing.

  @Test
  fun authOffPlacesNoCredentialAndRefreshesNoToken() {
    val declared = true ==
      Helpers.toMapAny(Config.sharedConfig()["options"])?.let { RunnerSupport.atHome(it) }?.containsKey("auth")
    val secrets = listOf("OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01")
    val carries = { call: Call ->
      call.hasAuth || secrets.any { call.values.contains(it) || call.url.contains(it) }
    }
    val sent = mutableListOf<Call>()
    var refreshed = 0
    var unnamed = 0

    // An unnamed exchange names its secret as with auth on, by the scheme's
    // credential option, or not at all where the API declares no scheme.
    val refresh = TestProvider({ name -> if ("refresh_token" == name) "OFFREFRESH01" else null })
    val scenarios = listOf(
      Triple("a key the chain resolves", map("feature" to chainOpts(working("OFFKEY01"))), listOf(200)),
      Triple("an explicit credential", cred("OFFKEY02").apply {
        put("feature", map("secrets" to map("active" to true)))
      }, listOf(200)),
      Triple("a refusal", map("feature" to chainOpts(refresh, map(
        "name" to "refresh_token", "exchange" to map("active" to true)))), listOf(401)),
      Triple("an unnamed refresh exchange", map("refresh" to "OFFREFRESH01",
        "feature" to chainOpts(refresh, map("exchange" to map("active" to true)))), listOf(401)),
      Triple("an unnamed client credentials exchange",
        map("client" to map("id" to "OFFKEY01", "secret" to "OFFKEY02"),
          "feature" to chainOpts(refresh, map("exchange" to map("active" to true,
            "grant" to "client_credentials")))), listOf(401)),
    )

    for ((what, sdkopts, statuses) in scenarios) {
      val w = Wire()
      w.apistatus = statuses
      val opts = map("allow" to map("op" to listOf("direct", "graphql")))
      opts.putAll(sdkopts)
      if (declared) {
        opts["auth"] = map("active" to false)
      }
      val client = secretsClient(w, opts)

      client.direct(map("path" to "/thing"))

      assertEquals(1, w.api().size, "$what: a request was retried with auth off")
      assertEquals(0, w.token().size, "$what: a token was refreshed with auth off")
      assertFalse(carries(w.api()[0]), "$what: a credential was sent with auth off: " + w.wire())
      assertEquals("", secretsFeatureOf(client)?.credential(),
        "$what: the feature resolved a credential with auth off")

      sent.addAll(w.api())
      refreshed += w.token().size
      if (what.startsWith("an unnamed")) unnamed++
    }

    println("secrets: auth off by " + (if (declared) "option" else "config") + ": " +
      sent.size + " request(s), " + sent.count(carries) + " credential(s), " +
      refreshed + " token(s)")
    println("secrets: auth off with an unnamed exchange: $unnamed client(s) built")
  }

  // With the feature active the auth step leaves no mark, since the
  // credential is placed later, at the transport: a refusal reads as the
  // server sent it.
  @Test
  fun aRefusalReadsBareWithTheFeatureActive() {
    val bare = Regex("request: 401: [^:]*$")
    fun refused(w: Wire, feature: MutableMap<String, Any?>) {
      val err = driveEntityOp(secretsClient(w, map("feature" to feature)), w)
      assertNotNull(err, "a 401 did not fail the operation")
      assertTrue(bare.containsMatchIn(err?.message ?: ""),
        "expected a bare message, got: " + err?.message)
    }
    val seen = IntArray(3)

    var w = Wire()
    w.apistatus = listOf(401)
    refused(w, chainOpts(working("BAREKEY01")))
    credentialIs(w.api()[0].auth, "BAREKEY01")
    seen[0]++

    w = Wire()
    w.apistatus = listOf(401, 401)
    refused(w, chainOpts(
      TestProvider({ name -> if ("refresh_token" == name) "BAREREFRESH01" else null }, "refresh:test"),
      map("name" to "refresh_token", "exchange" to map("active" to true))))
    assertEquals(2, w.token().size, "expected the first refresh and one on the refusal")
    assertEquals(2, w.api().size, "expected the request to be retried once")
    credentialIs(w.api()[1].auth, "ACCESS02")
    seen[1]++

    w = Wire()
    w.apistatus = listOf(401)
    refused(w, chainOpts(TestProvider({ null }, "empty:test")))
    assertFalse(w.api()[0].hasAuth, "nothing resolved, yet a credential went out")
    seen[2]++

    println("secrets: 401 bare with a resolved credential: " + seen[0] +
      ", after a refresh: " + seen[1] + ", with none: " + seen[2])
  }

  // -------------------------------------------------------------------
  // Beside a credential the caller set.

  // A header name in lower case, and with its first letter upper case.
  private fun spellings(name: String): List<String> =
    listOf(name.lowercase(), name.substring(0, 1).uppercase() + name.substring(1).lowercase())

  // The values a request carries under a header name, however it is spelled.
  private fun valuesOf(headers: Map<String, String>, name: String): List<String> =
    headers.filterKeys { it.equals(name, ignoreCase = true) }.values.toList()

  private fun whereOf(scheme: Map<String, Any?>): String =
    (scheme["auth"] as? Map<*, *>)?.get("in") as? String ?: "header"

  private fun nameOf(scheme: Map<String, Any?>): String =
    ((scheme["auth"] as? Map<*, *>)?.get("name") as? String)?.takeIf { "" != it } ?: "Authorization"

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  private fun ways(scheme: Map<String, Any?>, value: String): List<Map<String, Any?>> {
    val name = nameOf(scheme)
    val (header, text) = when (whereOf(scheme)) {
      "query" -> return listOf(map("params" to map(name to value)))
      "cookie" -> "cookie" to "theme=dark; $name=$value"
      else -> name to value
    }
    return spellings(header).map { map("headers" to map(it to text)) }
  }

  // Whether a value that went out as a credential is one the cleaned copies mask.
  private fun registered(client: ProjectNameSDK, value: String): Boolean =
    value !in client.getUtility().clean(client.getRootCtx(), map("probe" to value)).toString()

  // An operation that declares the scheme's name as an argument, which its match
  // gives or not, through the steps it takes to its response.
  private fun operate(client: ProjectNameSDK, scheme: Map<String, Any?>, vararg match: Pair<String, Any?>) {
    val utility = client.getUtility()
    val arg = map("name" to nameOf(scheme), "orig" to nameOf(scheme), "kind" to whereOf(scheme))
    val ctx = utility.makeContext(map("opname" to "load",
      "point" to map("parts" to mutableListOf("thing"),
        "args" to map("params" to mutableListOf<Any?>(), whereOf(scheme) to mutableListOf(arg)),
        "params" to mutableListOf<Any?>(), "alias" to map(), "transform" to map()),
      "reqmatch" to map(*match)), client.getRootCtx())
    utility.makeSpec(ctx)
    utility.makeRequest(ctx)
  }

  private val states = listOf("option", "empty", "key", "token")

  private val owned: Map<String, Any?> = map("auth" to map("in" to CREDIN, "name" to CREDNAME))

  // The options of a client: the key as its option with the feature off, or the
  // feature on with a chain that resolves nothing, the key, or a refresh token
  // that gets one.
  private fun chained(state: String): MutableMap<String, Any?> {
    val opts = if ("option" == state) cred("HELDKEY01", "PASS01") else map()
    opts["allow"] = allow()
    opts["feature"] = when (state) {
      "option" -> map("secrets" to map("active" to false))
      "key" -> chainOpts(working("HELDKEY01"))
      "token" -> chainOpts(
        TestProvider({ name -> if ("refresh_token" == name) "REFRESH01" else null }, "refresh:test"),
        map("name" to "refresh_token", "exchange" to map("active" to true)))
      else -> chainOpts(TestProvider({ null }, "empty:test"))
    }
    return opts
  }

  private fun refusing(): Wire = Wire().apply { apistatus = listOf(401) }

  @Test
  fun whatACallPassesItselfGoesOutAsPassedAndItsRefusalRefreshesNothing() {
    var own = 0
    var kept = 0
    for (state in states) {
      for (way in ways(owned, "OWN01")) {
        val w = refusing()
        val client = secretsClient(w, chained(state))
        val calls = if ("query" != CREDIN) listOf(map("ctrl" to way), way)
          else listOf(map("query" to map(CREDNAME to "OWN01")), map("path" to "/thing?$CREDNAME=OWN01"))
        for (call in calls) client.direct(LinkedHashMap(map("path" to "/thing") + call))
        // A query argument is not the call's own.
        if ("query" != CREDIN) operate(client, owned, CREDNAME to "OWN01")

        assertEquals(0, w.token().size, "$state: a token was refreshed")
        assertEquals(if ("query" == CREDIN) 2 else 3, w.api().size, "$state: a refusal was retried")
        own += w.api().size
        for (call in w.api()) {
          assertEquals("OWN01", carried(call, owned), "$state: $way: ${call.url} ${call.headers}")
          kept++
        }
      }
    }
    println("secrets: the call's own $CREDIN kept on $kept of $own request(s)")
  }

  @Test
  fun whatTheClientSetsGivesWayToACredentialTheClientHoldsAndToNothingElse() {
    var sent = 0
    var replaced = 0
    val given = ways(owned, "OWN01").map { it to arrayOf<Pair<String, Any?>>() }.toMutableList()
    // A query argument does as the client's own parameter.
    if ("query" == CREDIN) given.add(map() to arrayOf<Pair<String, Any?>>(CREDNAME to "OWN01"))
    for (on in listOf(true, false)) {
      for (state in states) {
        for ((way, match) in given) {
          val w = refusing()
          val opts = chained(state)
          opts.putAll(way)
          if (!on) opts["auth"] = map("active" to false)
          val client = secretsClient(w, opts)
          operate(client, owned, *match)

          val held = on && "empty" != state
          val refreshed = held && "token" == state
          val which = (if (on) "" else "auth off, ") + "$state: $way ${match.toList()}"
          assertEquals(if (refreshed) 2 else 0, w.token().size, which)
          assertEquals(if (refreshed) 2 else 1, w.api().size, which)
          w.api().forEachIndexed { i, call ->
            val value = carried(call, owned)
            if (held) {
              credentialIs(value ?: "", if (refreshed) "ACCESS0${1 + i}" else "HELDKEY01",
                if ("option" == state) "PASS01" else "")
              replaced++
            } else {
              assertEquals("OWN01", value, "$which: ${call.url} ${call.headers}")
              sent++
            }
          }
          if (match.isNotEmpty()) assertEquals(!held, registered(client, "OWN01"), which)
        }
      }
    }
    println("secrets: the client's $CREDIN sent on $sent request(s), replaced on $replaced")
  }

  // -------------------------------------------------------------------
  // The sets of schemes this SDK chooses between: the chain is asked for each
  // record of the chosen set by the record's id.

  // What a request carries under one scheme of a set, where that scheme places it.
  private fun carried(call: Call, scheme: Map<String, Any?>): String? {
    val where = whereOf(scheme)
    val name = nameOf(scheme)
    val found = mutableListOf<String>()
    if ("query" == where) {
      val at = call.url.indexOf('?')
      for (pair in if (at < 0) listOf() else call.url.substring(at + 1).split("&")) {
        if (name == URLDecoder.decode(pair.substringBefore("="), Charsets.UTF_8)) {
          found.add(URLDecoder.decode(pair.substringAfter("=", ""), Charsets.UTF_8))
        }
      }
    } else if ("cookie" == where) {
      for (piece in valuesOf(call.headers, "cookie").joinToString("; ").split(";")) {
        val cookie = piece.trim()
        if (name == cookie.substringBefore("=")) found.add(cookie.substringAfter("=", ""))
      }
    } else {
      found.addAll(valuesOf(call.headers, name))
    }
    return if (found.isEmpty()) null else found.joinToString(", ")
  }

  private fun formed(scheme: Map<String, Any?>, value: String): String {
    val auth = scheme["auth"] as? Map<*, *>
    val prefix = if ("header" == (auth?.get("in") ?: "header")) auth?.get("prefix") as? String ?: "" else ""
    return if ("" == prefix) value else "$prefix $value"
  }

  // A store holding each of these records, under the name the chain asks for it by.
  private fun memory(entries: List<Pair<String, String>>): MutableMap<String, Any?> =
    map("kind" to "memory", "values" to entries.associate { envkey(it.first) to it.second })

  // Options holding each of these records, at its option's path.
  private fun holding(entries: List<Pair<String, String>>): MutableMap<String, Any?> {
    val opts = map()
    for ((id, value) in entries) RunnerSupport.place(opts, Option.OPTION.getValue(id).path, value)
    return opts
  }

  private fun slotOf(scheme: Map<String, Any?>, key: String): String =
    (scheme["slot"] as? Map<*, *>)?.get(key) as String

  // The path of the endpoint a scheme's declared exchange refreshes at.
  private fun tokenPath(scheme: Map<String, Any?>): String =
    ((scheme["exchange"] as? Map<*, *>)?.get("url") as? String)?.let { URI(it).path.trimStart('/') } ?: "auth/token"

  private fun allow(): MutableMap<String, Any?> = map("op" to listOf("direct", "graphql"))

  // A set of one scheme of this kind, where there is one.
  private fun alone(kind: String): Map<String, Any?>? =
    RunnerSupport.sets().firstOrNull { kind == Option.setSchemes(it).singleOrNull()?.get("kind") }

  // The kinds of scheme that send a key as given, and those that refresh a token.
  private val rawkinds = listOf("apikey", "bearer")
  private val refreshing = listOf("client", "refresh")

  // A set of several schemes that each send a key as given.
  private fun keys(set: Map<String, Any?>): Boolean =
    Option.setSchemes(set).let { 1 < it.size && it.all { x -> x["kind"] in rawkinds } }

  // How many environment names a set's records take.
  private fun envNames(set: Map<String, Any?>): Int = RunnerSupport.setIds(set).map { envkey(it) }.toSet().size

  // A field of a form-encoded body.
  private fun formField(body: String, field: String): String? = body.split("&")
    .firstOrNull { field == URLDecoder.decode(it.substringBefore("="), Charsets.UTF_8) }
    ?.let { URLDecoder.decode(it.substringAfter("=", ""), Charsets.UTF_8) }

  @Test
  fun eachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId() {
    // Records that meet as environment names are one variable there.
    val set = RunnerSupport.sets().firstOrNull { s -> keys(s) && envNames(s) == RunnerSupport.setIds(s).size }
    Assumptions.assumeTrue(null != set, "no set of this SDK sends several schemes that each place a key")
    val ids = RunnerSupport.setIds(set)
    val w = Wire()
    val client = secretsClient(w, map("auth" to map("scheme" to set!!["name"]), "allow" to allow(),
      "feature" to chainOpts(memory(ids.mapIndexed { i, id -> id to "CHAINED0$i" }))), false)

    val res = client.direct(map("path" to "/thing"))

    assertEquals(true, res["ok"], "direct refused: " + res["err"])
    for (scheme in Option.setSchemes(set)) {
      val id = RunnerSupport.slotIds(scheme)[0]
      assertEquals(formed(scheme, "CHAINED0" + ids.indexOf(id)), carried(w.api()[0], scheme),
        scheme["name"].toString())
    }
    setsSeen[0] += ids.size
    setsSeen[1]++
  }

  @Test
  fun featureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords() {
    val set = RunnerSupport.sets().firstOrNull { 1 < Option.setSchemes(it).size }
    Assumptions.assumeTrue(null != set, "every set of this SDK holds one scheme")
    val err = assertThrows(SdkError::class.java) {
      ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map("auth" to map("scheme" to set!!["name"]),
        "feature" to chainOpts(memory(listOf()), map("name" to "zzname")))))
    }
    assertEquals("secrets_name", err.code, err.msg)
    assertTrue(err.msg.contains("'" + set!!["name"] + "'"), err.msg)
  }

  @Test
  fun aBasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds() {
    val set = alone("basic")
    Assumptions.assumeTrue(null != set, "no set of this SDK sends HTTP Basic alone")
    val scheme = Option.setSchemes(set)[0]
    val (user, pass) = RunnerSupport.slotIds(scheme)
    val w = Wire()
    val client = secretsClient(w, map("auth" to map("scheme" to set!!["name"]), "allow" to allow(),
      "feature" to chainOpts(memory(listOf(user to "CHAINUSER01", pass to "CHAINPASS01")))), false)

    val res = client.direct(map("path" to "/thing"))

    assertEquals(true, res["ok"], "direct refused: " + res["err"])
    assertEquals(formed(scheme, Base64.getEncoder().encodeToString("CHAINUSER01:CHAINPASS01".toByteArray())),
      carried(w.api()[0], scheme))
    setsSeen[0] += 2
    setsSeen[2]++
  }

  @Test
  fun theSignerAsksTheChainForItsKeyByEachRecordsId() {
    val set = alone("hmac")
    Assumptions.assumeTrue(null != set && null != Helpers.toMapAny(Config.sharedConfig()["feature"])?.get("hmac"),
      "no set of this SDK signs alone with the hmac feature generated")
    val scheme = Option.setSchemes(set)[0]
    val (id, secret) = RunnerSupport.slotIds(scheme)
    val header = ((scheme["hmac"] as? Map<*, *>)?.get("header") as? String ?: "authorization").lowercase()
    val signed = mutableListOf<Map<String, String>>()
    val signedBy = { opts: MutableMap<String, Any?> ->
      val sent = mutableListOf<Map<String, String>>()
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, fetchdef ->
        synchronized(sent) {
          sent.add((fetchdef["headers"] as? Map<*, *>)?.entries
            ?.associate { it.key.toString().lowercase() to it.value.toString() } ?: mapOf())
        }
        map("status" to 200, "statusText" to "OK",
          "headers" to map("content-type" to "application/json"), "json" to Supplier<Any?> { map() })
      }
      val feature = LinkedHashMap(Helpers.toMapAny(opts["feature"]) ?: mapOf())
      feature["hmac"] = map("active" to true)
      if (null != Helpers.toMapAny(Config.sharedConfig()["feature"])?.get("test")) {
        feature["test"] = map("active" to false)
      }
      val all = LinkedHashMap(opts)
      all.putAll(map("test" to map("active" to true), "base" to "http://sign.test",
        "path" to map("prefix" to "", "suffix" to ""), "auth" to map("scheme" to set!!["name"]),
        "allow" to allow(), "system" to map("fetch" to fetch, "now" to 1664932648L, "nonce" to "n0"),
        "feature" to feature))
      ProjectNameSDK(RunnerSupport.atPath(all)).direct(map("method" to "GET", "path" to "/thing"))
      synchronized(sent) {
        signed.addAll(sent)
        sent.firstOrNull()?.get(header)
      }
    }

    val given = signedBy(holding(listOf(id to "SIGNID01", secret to "SIGNSECRET01")))
    val chained = signedBy(map("feature" to chainOpts(memory(listOf(id to "SIGNID01", secret to "SIGNSECRET01")))))
    // With the exchange on, the set has no scheme to place a refreshed token:
    // it refreshes none, and its request goes out signed as before.
    val exchanging = holding(listOf(id to "SIGNID01", secret to "SIGNSECRET01"))
    exchanging["refresh"] = "REFRESH01"
    exchanging["feature"] = map("secrets" to map("active" to true, "exchange" to map("active" to true)))
    val exchanged = signedBy(exchanging)
    assertTrue(null != given && "" != given, "the signer signed nothing with its key given")
    assertEquals(given, chained)
    assertEquals(given, exchanged, "with the exchange on, the signing set did not sign as without it")
    val beside = signed.flatMap { it.entries }.filter { (name, value) ->
      header != name && ("authorization" == name ||
        listOf("SIGNID01", "SIGNSECRET01", "ACCESS").any { value.contains(it) })
    }
    assertEquals(3, signed.size, "expected one request of each client")
    assertTrue(beside.isEmpty(), "a header beside the signature carried a credential: $beside")
    println("secrets: signed ${signed.size} request(s) in $header, ${beside.size} credential header(s) beside it")
    setsSeen[0] += 2
    setsSeen[3]++
  }

  // Where a scheme sends, and under what name, whatever a header's case.
  private fun sentAt(scheme: Map<String, Any?>): String =
    whereOf(scheme) + " " + nameOf(scheme).let { if ("header" == whereOf(scheme)) it.lowercase() else it }

  // The one request of a client of a set, with what the caller set and a chain
  // that holds these options.
  private fun calledWith(set: Map<String, Any?>, scheme: Map<String, Any?>, way: Map<String, Any?>,
    ids: List<String>): Call {
    val w = Wire()
    val opts = map("auth" to map("scheme" to set["name"]), "allow" to allow(),
      "feature" to chainOpts(memory(ids.map { it to "CHAINED01" })))
    opts.putAll(way)
    operate(secretsClient(w, opts, false), scheme)
    assertEquals(1, w.api().size, set["name"].toString())
    return w.api()[0]
  }

  // As the auth step has it for the options' own credentials: what the caller
  // sets stands in for the scheme it names, and under the first set's name
  // gives way to another set the chain resolves.
  @Test
  fun whatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother() {
    val firsts = Option.setSchemes(RunnerSupport.sets().firstOrNull()).filter { "hmac" != it["kind"] }
    val raw = RunnerSupport.sets().filter { set ->
      Option.setSchemes(set).all { it["kind"] in rawkinds } && envNames(set) == RunnerSupport.setIds(set).size
    }
    val several = raw.filter { 1 < Option.setSchemes(it).size }
    val others = raw.filter { set ->
      set["name"] != RunnerSupport.sets()[0]["name"] && firsts.isNotEmpty() && Option.setSchemes(set).none { scheme ->
        firsts.any { sentAt(it) == sentAt(scheme) }
      }
    }
    Assumptions.assumeTrue(several.isNotEmpty() || others.isNotEmpty(),
      "no set of this SDK leaves a name for the caller to set")

    for (set in several) {
      for (scheme in Option.setSchemes(set)) {
        val rest = Option.setSchemes(set).filter { it !== scheme }
        for (way in ways(scheme, "CALLER01")) {
          val call = calledWith(set, scheme, way, rest.flatMap { RunnerSupport.slotIds(it) })
          assertEquals("CALLER01", carried(call, scheme), "${set["name"]}: ${call.url} ${call.headers}")
          for (other in rest) {
            assertEquals(formed(other, "CHAINED01"), carried(call, other), "${set["name"]}: $way")
          }
          setsSeen[10]++
        }
      }
    }
    for (set in others) {
      for (scheme in firsts) {
        for (way in ways(scheme, "CALLER01")) {
          val gave = calledWith(set, scheme, way, RunnerSupport.setIds(set))
          assertEquals(null, carried(gave, scheme), "${set["name"]}: beside the set: ${gave.url} ${gave.headers}")
          setsSeen[11]++
          val call = calledWith(set, scheme, way, listOf())
          assertEquals("CALLER01", carried(call, scheme), "${set["name"]}: ${call.url} ${call.headers}")
          setsSeen[12]++
        }
      }
    }
  }

  @Test
  fun aClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange() {
    val set = RunnerSupport.sets().firstOrNull { s ->
      Option.setSchemes(s).singleOrNull()?.let { "client" == it["kind"] && null != it["exchange"] } == true
    }
    Assumptions.assumeTrue(null != set,
      "no set of this SDK sends a client credentials scheme with a declared exchange")
    val scheme = Option.setSchemes(set)[0]
    val url = (scheme["exchange"] as Map<*, *>)["url"] as? String
    val w = Wire()
    w.apistatus = listOf(401, 200)
    w.tokenpath = tokenPath(scheme)
    val opts = holding(listOf(slotOf(scheme, "token") to "CALLER01", slotOf(scheme, "id") to "CLIENT01",
      slotOf(scheme, "secret") to "SECRET01"))
    opts.putAll(map("auth" to map("scheme" to set!!["name"]), "allow" to allow(),
      "feature" to map("secrets" to map("active" to true, "providers" to mutableListOf<Any?>(),
        "exchange" to map("active" to true)))))
    val client = secretsClient(w, opts, false)

    val res = client.direct(map("path" to "/thing"))

    assertEquals(true, res["ok"], "direct refused: " + res["err"])
    val api = w.api()
    assertEquals(2, api.size, "expected the refused request and its retry: " + w.wire())
    assertEquals(formed(scheme, "CALLER01"), carried(api[0], scheme))
    assertEquals(formed(scheme, "ACCESS01"), carried(api[1], scheme))
    val refreshed = w.token()
    assertEquals(1, refreshed.size, "expected one refresh, on the refusal")
    if (null != url) assertEquals(url, refreshed[0].url)
    assertTrue(refreshed[0].body.startsWith("grant_type=client_credentials"), refreshed[0].body)
    assertEquals("Basic " + Base64.getEncoder().encodeToString("CLIENT01:SECRET01".toByteArray()),
      refreshed[0].authz)
    setsSeen[4]++
  }

  @Test
  fun aRefreshSchemeAsksTheChainForItsRefreshTokenByThatRecordsId() {
    val set = RunnerSupport.sets().firstOrNull { s ->
      Option.setSchemes(s).singleOrNull()?.let {
        "refresh" == it["kind"] && null != it["exchange"] && (it["slot"] as? Map<*, *>)?.get("refresh") is String
      } == true
    }
    Assumptions.assumeTrue(null != set, "no set of this SDK sends a refresh scheme with a declared exchange")
    val scheme = Option.setSchemes(set)[0]
    val field = (scheme["exchange"] as Map<*, *>)["request"] as? String ?: "refresh_token"
    val token = slotOf(scheme, "token")
    val renew = slotOf(scheme, "refresh")
    val refreshed = { chain: List<Pair<String, String>> ->
      val w = Wire()
      w.apistatus = listOf(401, 200)
      w.tokenpath = tokenPath(scheme)
      val opts = holding(listOf(token to "CALLER01"))
      opts.putAll(map("auth" to map("scheme" to set!!["name"]), "allow" to allow(),
        "feature" to chainOpts(memory(chain), map("exchange" to map("active" to true)))))
      val res = secretsClient(w, opts, false).direct(map("path" to "/thing"))
      assertEquals(true, res["ok"], "direct refused: " + res["err"])
      val api = w.api()
      assertEquals(2, api.size, "expected the refused request and its retry: " + w.wire())
      assertEquals(formed(scheme, "CALLER01"), carried(api[0], scheme))
      assertEquals(formed(scheme, "ACCESS01"), carried(api[1], scheme))
      assertEquals(1, w.token().size, "expected one refresh, on the refusal")
      bodyField(w.token()[0].body, field)
    }

    assertEquals("CHAINREFRESH01", refreshed(listOf(renew to "CHAINREFRESH01", token to "WRONGREFRESH01")))
    setsSeen[5]++

    // Where the chain holds it under the credential's name alone, as 5.1.0
    // asked for it, the exchange still finds it.
    assertEquals("OLDREFRESH01", refreshed(listOf(token to "OLDREFRESH01")))
    setsSeen[6]++
  }

  // The values reach the wire through what the chain resolved, which the
  // transport places; prepare shows the options as given.
  @Test
  fun eachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames() {
    val set = RunnerSupport.sets().firstOrNull { s -> keys(s) && envNames(s) < RunnerSupport.setIds(s).size }
    Assumptions.assumeTrue(null != set, "no set of this SDK sends two keys whose records meet as environment names")
    val ids = RunnerSupport.setIds(set)
    val w = Wire()
    val opts = holding(ids.mapIndexed { i, id -> id to "GIVEN0$i" })
    opts.putAll(map("auth" to map("scheme" to set!!["name"]), "allow" to allow(),
      "feature" to map("secrets" to map("active" to true, "providers" to mutableListOf<Any?>()))))

    val res = secretsClient(w, opts, false).direct(map("path" to "/thing"))

    assertEquals(true, res["ok"], "direct refused: " + res["err"])
    for (scheme in Option.setSchemes(set)) {
      assertEquals(formed(scheme, "GIVEN0" + ids.indexOf(RunnerSupport.slotIds(scheme)[0])),
        carried(w.api()[0], scheme), scheme["name"].toString())
    }
    setsSeen[7] += ids.size
  }

  @Test
  fun eachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares() {
    val sets = RunnerSupport.sets().filter { s ->
      Option.setSchemes(s).singleOrNull()?.let {
        "client" == it["kind"] && "" != ((it["exchange"] as? Map<*, *>)?.get("scope") as? String ?: "")
      } == true
    }
    Assumptions.assumeTrue(sets.isNotEmpty(),
      "no set of this SDK sends a client scheme whose exchange declares a scope")
    for (set in sets) {
      val scheme = Option.setSchemes(set)[0]
      val w = Wire()
      w.tokenpath = tokenPath(scheme)
      val opts = holding(listOf(slotOf(scheme, "id") to "CLIENT01", slotOf(scheme, "secret") to "SECRET01"))
      opts.putAll(map("base" to "http://grant.test/api", "auth" to map("scheme" to set["name"]),
        "allow" to allow(), "feature" to map("secrets" to map("active" to true,
          "providers" to mutableListOf<Any?>(), "exchange" to map("active" to true)))))

      val res = secretsClient(w, opts, false).direct(map("path" to "/thing"))

      assertEquals(true, res["ok"], set["name"].toString() + ": direct refused: " + res["err"])
      val refreshed = w.token()
      assertEquals(1, refreshed.size, set["name"].toString() + ": expected one refresh: " + w.wire())
      assertEquals((scheme["exchange"] as Map<*, *>)["scope"], formField(refreshed[0].body, "scope"),
        set["name"].toString() + ": " + refreshed[0].body)
      setsSeen[8]++
    }
  }

  @Test
  fun aSetTheChainResolvesInPartIsAskedAgainOnTheNextRequest() {
    val sets = RunnerSupport.sets().filter { s ->
      Option.setSchemes(s).let { schemes ->
        2 == schemes.size && schemes.any { it["kind"] in refreshing && null != it["exchange"] } &&
          schemes.any { it["kind"] in rawkinds }
      }
    }
    Assumptions.assumeTrue(sets.isNotEmpty(), "no set of this SDK sends a key beside a scheme that refreshes its token")
    for (set in sets) {
      val refresher = Option.setSchemes(set).first { it["kind"] in refreshing }
      val key = Option.setSchemes(set).first { it["kind"] in rawkinds }
      val keyid = RunnerSupport.slotIds(key)[0]
      // The JVM cannot set an environment variable of its own process, so
      // the chain's later answer is a provider of the test's own.
      var late: String? = null
      val w = Wire()
      w.tokenpath = tokenPath(refresher)
      val opts = holding(if ("client" == refresher["kind"])
        listOf(slotOf(refresher, "id") to "CLIENT01", slotOf(refresher, "secret") to "SECRET01")
        else listOf(slotOf(refresher, "refresh") to "REFRESH01"))
      opts.putAll(map("base" to "http://grant.test/api", "auth" to map("scheme" to set["name"]),
        "allow" to allow(), "feature" to chainOpts(TestProvider({ name -> if (keyid == name) late else null }),
          map("exchange" to map("active" to true)))))
      val client = secretsClient(w, opts, false)

      val first = client.direct(map("path" to "/one"))
      late = "LATEKEY01"
      val second = client.direct(map("path" to "/two"))

      assertEquals(true, first["ok"], set["name"].toString() + ": direct refused: " + first["err"])
      assertEquals(true, second["ok"], set["name"].toString() + ": direct refused: " + second["err"])
      val api = w.api()
      assertEquals(2, api.size, set["name"].toString() + ": expected two requests: " + w.wire())
      assertNull(carried(api[0], key), set["name"].toString() + ": " + w.wire())
      assertEquals(formed(key, "LATEKEY01"), carried(api[1], key),
        set["name"].toString() + ": the second request")
      assertEquals(formed(refresher, "ACCESS01"), carried(api[1], refresher), set["name"].toString())
      setsSeen[9]++
    }
  }
}
