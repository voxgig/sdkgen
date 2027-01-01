package KOTLINPACKAGE.sdktest

// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import java.io.ByteArrayInputStream
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.net.InetSocketAddress
import java.net.URLEncoder
import java.util.Collections
import java.util.TreeMap
import java.util.concurrent.Callable
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.Executors
import java.util.function.BiFunction
import java.util.function.Supplier

import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Point
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.utility.CleanConfig
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.ServerUrl
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.bareOf
import KOTLINPACKAGE.utility.bareRequest
import KOTLINPACKAGE.utility.fetcher
import KOTLINPACKAGE.utility.makePoint
import KOTLINPACKAGE.utility.markBare
import KOTLINPACKAGE.utility.serverUrl
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.trustHolds

@Suppress("UNCHECKED_CAST")
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class OriginTest {

  private val KEY = "APIKEY-canary-k4f8w2"
  private val BEARER = "BEARER-canary-b7d2x5"
  private val OPT = "OPTION-canary-o5h3j7"
  private val COOKIE = "COOKIE-canary-c2m8l6"
  private val STATED = "STATED-canary-l1k5m3"
  private val SECRET = "SECRET-canary-s9p4v1"
  private val CAPSIG = "CAPSIG-p9o8i7u6y5"
  private val CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
  private val CAPTOKEN = "captok-7"
  // As a store signs a download, plain values beside the secret ones.
  private val SIGNED = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=" +
    URLEncoder.encode(CAPKEY, Charsets.UTF_8) +
    "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" + CAPTOKEN +
    "&X-Amz-Signature=" + CAPSIG + "&response-content-type=application%2Foctet-stream" +
    "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"
  // Under a name no scheme places its credential in.
  private val CRUMB = "origin-probe=$COOKIE"

  private data class Arrival(val where: String, val host: String?, val method: String, val path: String,
    val headers: Map<String, String>, val body: String)

  private val arrivals = mutableListOf<Arrival>()

  private var api: HttpServer? = null
  private var other: HttpServer? = null
  private var apibase = ""
  // One listener, reached by two names: a declared server, and another host.
  private var declared = ""
  private var otherhost = ""

  private fun map(vararg pairs: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (i in pairs.indices step 2) {
      out[pairs[i] as String] = pairs[i + 1]
    }
    return out
  }

  private fun listener(where: String): HttpServer {
    val one = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    one.executor = Executors.newCachedThreadPool()
    one.createContext("/") { ex ->
      val body = String(ex.requestBody.readAllBytes(), Charsets.UTF_8)
      val headers = TreeMap<String, String>()
      for ((name, values) in ex.requestHeaders) {
        headers[name.lowercase()] = values.joinToString(", ")
      }
      val path = ex.requestURI.path
      synchronized(arrivals) {
        arrivals.add(Arrival(where, headers["host"], ex.requestMethod, path, headers, body))
      }
      // An operation's path is the SDK's own, so a call names its redirect in a header.
      val route = headers["x-origin-route"] ?: ""
      val location = if ("api" == where) {
        if ("/up" == path || "declared" == route) "$declared/landed"
        else if ("/up-other" == path || "elsewhere" == route) "$otherhost/landed"
        else if ("/signed" == path) otherhost + SIGNED
        else null
      } else {
        when (path) { "/hop" -> "$otherhost/landed"; "/hop-same" -> "/landed"; else -> null }
      }
      if (null != location) {
        ex.responseHeaders.set("location", location)
        ex.sendResponseHeaders(if ("api" == where) 307 else 302, -1)
        ex.close()
        return@createContext
      }
      val out = "{}".toByteArray(Charsets.UTF_8)
      ex.responseHeaders.set("content-type", "application/json")
      val head = "HEAD" == ex.requestMethod
      val created = "/created" == path
      if (created) {
        ex.responseHeaders.set("location", otherhost + SIGNED)
      }
      ex.sendResponseHeaders(if ("/denied" == path) 403 else if (created) 201 else 200,
        if (head) -1L else out.size.toLong())
      if (!head) {
        ex.responseBody.use { it.write(out) }
      }
      ex.close()
    }
    one.start()
    return one
  }

  @BeforeAll
  fun listen() {
    api = listener("api")
    other = listener("other")
    apibase = "http://127.0.0.1:" + api!!.address.port
    declared = "http://127.0.0.1:" + other!!.address.port
    otherhost = "http://localhost:" + other!!.address.port
  }

  @AfterAll
  fun close() {
    api?.stop(0)
    other?.stop(0)
  }

  private fun at(where: String): List<Arrival> = synchronized(arrivals) {
    arrivals.filter { where == it.where }
  }

  private fun all(): List<Arrival> = synchronized(arrivals) { arrivals.toList() }

  private fun clear() = synchronized(arrivals) { arrivals.clear() }

  private fun sdk(opts: MutableMap<String, Any?>): ProjectNameSDK =
    ProjectNameSDK(RunnerSupport.atPath(RunnerSupport.keyed(opts) ?: RunnerSupport.signed(opts)))

  // Whether this SDK's credential is itself a header named Cookie, which the
  // API is then sent in place of the options'.
  private fun replaced(): Boolean {
    val scheme = RunnerSupport.keyed(RunnerSupport.credential(KEY, SECRET))?.let { RunnerSupport.schemeOf(it) }
    val auth = scheme?.get("auth") as? Map<*, *>
    return auth?.get("in") !in listOf("query", "cookie") &&
      "cookie".equals(auth?.get("name") as? String, ignoreCase = true)
  }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  private fun client(extra: Map<String, Any?>?): ProjectNameSDK {
    val opts = RunnerSupport.credential(KEY, SECRET)
    opts["base"] = apibase
    opts["headers"] = map("x-opt", OPT, "cookie", CRUMB)
    if (null != extra) {
      opts.putAll(extra)
    }
    return sdk(opts)
  }

  private fun ctx(client: ProjectNameSDK, point: MutableMap<String, Any?>?): Context {
    val ctxmap = map("opname", "load")
    if (null != point) {
      ctxmap["point"] = point
    }
    return client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

  // What the client masks in every call.
  private fun kept(client: ProjectNameSDK): List<String> =
    (client.getRootCtx().cleancfg as CleanConfig).values

  private fun status(res: Any?): Int = (Struct.getprop(res, "status", null) as? Number)?.toInt() ?: -1

  private fun stated(): MutableMap<String, Any?> =
    map("Content-Type", "application/octet-stream", "Range", "bytes=0-9")

  private fun refused(run: () -> Unit): SdkError {
    try {
      run()
    } catch (err: SdkError) {
      return err
    }
    fail<Unit>("expected a refusal")
    throw IllegalStateException()
  }

  // --- apiOrigin -------------------------------------------------------------

  @Test
  fun apiOrigin_theBaseAServerThePointDeclaresAndALinksOriginAreTheApis() {
    val client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map("base", "https://api.example.test/v1")))
    val none = ctx(client, null)
    for (url in listOf("https://api.example.test/v2/x", "https://API.example.test",
      "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d")) {
      assertTrue(apiOrigin(none, url), url)
    }

    val point = map("servers", listOf(map("url", "https://upload.example.test/api/2.0"),
      map("url", "https://{region}.example.test")))
    assertTrue(apiOrigin(ctx(client, point), "https://upload.example.test/v1/x"))

    val link = map("origins", listOf("https://files.example.test"))
    assertTrue(apiOrigin(none, "https://files.example.test/a/b", link))
  }

  @Test
  fun apiOrigin_anotherPointsServerAnotherHostAndAnUnreadableUrlAreNot() {
    val client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map("base", "https://api.example.test/v1")))
    val none = ctx(client, null)
    for (url in listOf<Any?>("http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
      "https://upload.example.test/v1/x", "https://example.test/v1", "https://api.example.test.evil.test/v1",
      "https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "",
      "not a url", "file:///etc/passwd", 42, null)) {
      assertFalse(apiOrigin(none, url), url.toString())
    }

    val point = map("servers", listOf(map("url", "https://upload.example.test/api/2.0"),
      map("url", "https://{region}.example.test")))
    val pointed = ctx(client, point)
    assertFalse(apiOrigin(ctx(client, map("servers", listOf<Any?>())), "https://upload.example.test/v1/x"),
      "another point's server")
    assertFalse(apiOrigin(pointed, "http://upload.example.test/v1/x"))
    assertFalse(apiOrigin(pointed, "https://eu.example.test/x"), "a server still naming a variable")

    assertFalse(apiOrigin(none, "https://files.example.test/a", map("origins", listOf<Any?>())))
    assertFalse(apiOrigin(none, "https://files.example.test:444/a",
      map("origins", listOf("https://files.example.test"))))

    val local = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map("base", declared)))
    assertTrue(apiOrigin(ctx(local, null), "$declared/x"))
    assertFalse(apiOrigin(ctx(local, null), "$otherhost/x"), "127.0.0.1 and localhost are two origins")
  }

  // --- the bare request -------------------------------------------------------

  @Test
  fun bareRequest_anotherOriginIsSentNothingOfTheClients() {
    clear()
    val client = client(null)
    val ctx = ctx(client, null)

    // The control: the API is sent the options' header and cookie, and the
    // credential where this SDK places one.
    val prepared = client.prepare(map("path", "/ok"))
    val canaries = mutableListOf(KEY, OPT, COOKIE)
    for (value in (prepared["headers"] as Map<String, Any?>).values) {
      if (value is String && ctx.utility!!.cleanSecret(ctx, "x-probe", value)) {
        canaries.add(value)
      }
    }
    assertEquals(200, status(ctx.utility!!.fetcher(ctx, prepared["url"] as String, prepared)))
    val control = at("api")[0]
    assertEquals(OPT, control.headers["x-opt"])
    assertTrue(replaced() || control.headers["cookie"].toString().contains(CRUMB))
    for (canary in canaries.drop(3)) {
      assertTrue(control.headers.containsValue(canary), "the API was not sent $canary")
    }

    for (method in listOf("GET", "HEAD", "PUT")) {
      val spec = map("method", method, "headers", stated())
      if ("PUT" == method) {
        spec["body"] = "BYTES"
      }
      assertEquals(403, status(bareRequest(ctx, "$declared/denied", spec)), method)
    }

    val away = at("other")
    assertEquals(3, away.size)
    for (a in away) {
      assertEquals("application/octet-stream", a.headers["content-type"], a.method)
      assertEquals("bytes=0-9", a.headers["range"], a.method)
      assertNotEquals("PROJECTUSERAGENT", a.headers["user-agent"], a.method)
      for (name in listOf("authorization", "cookie", "x-opt", "x-api-key")) {
        assertNull(a.headers[name], a.method + " " + name)
      }
      for (canary in canaries) {
        assertFalse(a.headers.toString().contains(canary) || a.path.contains(canary),
          a.method + " carries " + canary)
      }
    }
  }

  @Test
  fun bareRequest_aCredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn() {
    clear()
    val ctx = ctx(client(map("auth", map("active", false))), null)
    val utility = ctx.utility!!
    assertFalse(utility.cleanSecret(ctx, "x-note", "Token $STATED"))

    assertEquals(200, status(bareRequest(ctx, "$declared/landed", map("method", "GET",
      "headers", map("authorization", "Token $STATED", "x-amz-meta-note", "kept")))))
    val a = at("other")[0]
    assertEquals("Token $STATED", a.headers["authorization"])
    assertEquals("kept", a.headers["x-amz-meta-note"])

    assertTrue(utility.cleanSecret(ctx, "x-note", "Token $STATED"))
    assertFalse(utility.clean(ctx, map("note", "the token is $STATED")).toString().contains(STATED))
  }

  @Test
  fun bareRequest_aCredentialTheLinkStatesEndsWithItsCall() {
    val client = client(map("auth", map("active", false)))
    val kept = kept(client)
    val ctx = ctx(client, null)
    assertEquals(200, status(bareRequest(ctx, "$declared/landed",
      map("method", "GET", "headers", map("authorization", "Token $STATED")))))
    assertTrue(ctx.utility!!.cleanSecret(ctx, "x-note", "Token $STATED"))
    assertFalse(ctx.utility!!.cleanSecret(ctx(client, null), "x-note", "Token $STATED"), "a later call masks it")
    assertEquals(kept, kept(client), "the client keeps it")
  }

  @Test
  fun bareRequest_aRedirectedOneKeepsItsCredentialOnItsOwnOrigin() {
    clear()
    val ctx = ctx(client(map("auth", map("active", false))), null)
    for (path in listOf("/hop-same", "/hop")) {
      assertEquals(200, status(bareRequest(ctx, declared + path,
        map("method", "GET", "headers", map("authorization", "Token $STATED")))))
    }
    val seen = mutableListOf<String>()
    for (a in at("other")) {
      seen.add(a.host + a.path + " " + (a.headers["authorization"] ?: "-"))
      assertNotEquals("PROJECTUSERAGENT", a.headers["user-agent"], a.path)
    }
    val one = declared.substring(7)
    val two = otherhost.substring(7)
    assertEquals(listOf("$one/hop-same Token $STATED", "$one/landed Token $STATED",
      "$one/hop Token $STATED", "$two/landed -"), seen)
  }

  @Test
  fun bareRequest_aStreamBodyReachesAnotherOriginWithItsBytes() {
    clear()
    val ctx = ctx(client(map("auth", map("active", false))), null)
    assertEquals(200, status(bareRequest(ctx, "$declared/landed", map("method", "PUT",
      "headers", map("content-type", "application/octet-stream"),
      "body", ByteArrayInputStream("STREAMED-BYTES".toByteArray(Charsets.UTF_8))))))
    assertEquals(1, at("other").size)
    assertNotEquals("PROJECTUSERAGENT", at("other")[0].headers["user-agent"])
    assertEquals("STREAMED-BYTES", at("other")[0].body)
  }

  // A test-only wrapper beneath every feature, through options.utility: it
  // changes what reaches the base transport, which a recording system.fetch
  // stands in for the network beneath.
  private fun wrapped(change: (MutableMap<String, Any?>) -> MutableMap<String, Any?>,
    sent: MutableList<String>): ProjectNameSDK {
    val recorder = BiFunction<String, MutableMap<String, Any?>, Any?> { url, _ ->
      sent.add(url)
      val out = map("status", 200, "statusText", "OK", "headers", map("content-type", "application/json"))
      out["json"] = Supplier<Any?> { map() }
      out
    }
    val wrapper: FetcherFn = { ctx, url, def -> fetcher(ctx, url, change(def)) }
    val opts = RunnerSupport.credential(KEY, SECRET)
    opts.putAll(map("base", apibase, "auth", map("active", false), "system", map("fetch", recorder),
      "utility", map("fetcher", wrapper)))
    return ProjectNameSDK(RunnerSupport.atPath(opts))
  }

  private fun headed(def: MutableMap<String, Any?>, headers: Any?): MutableMap<String, Any?> {
    val out = LinkedHashMap(def)
    out["headers"] = headers
    return out
  }

  private fun plus(def: MutableMap<String, Any?>, name: String, value: Any?): MutableMap<String, Any?> {
    val headers = LinkedHashMap(def["headers"] as Map<String, Any?>)
    headers[name] = value
    return headed(def, headers)
  }

  @Test
  fun bareRequest_aWrapperThatAddsChangesOrRespellsAHeaderFailsIt() {
    val changes = linkedMapOf<String, (MutableMap<String, Any?>) -> MutableMap<String, Any?>>(
      "x-added" to { def -> plus(def, "x-added", "added-value") },
      "x-added " to { def -> (def["headers"] as MutableMap<String, Any?>)["X-Added"] = "added-value"; def },
      "range" to { def -> plus(def, "range", "bytes=0-99999") },
      "range " to { def -> plus(def, "range", null) },
      "authorization" to { def -> plus(def, "Authorization", "Bearer $BEARER") },
    )

    for ((key, change) in changes) {
      val name = key.trim()
      val sent = Collections.synchronizedList(mutableListOf<String>())
      val client = wrapped(change, sent)
      val ctx = ctx(client, null)
      for (method in listOf("GET", "HEAD", "PUT")) {
        val headers = stated()
        headers["authorization"] = "Token $STATED"
        val spec = map("method", method, "headers", headers)
        if ("PUT" == method) {
          spec["body"] = "BYTES"
        }
        val err = refused { bareRequest(ctx, "$declared/landed", spec) }
        assertEquals("binary_link_refused", err.code, key + method)
        assertTrue(err.message.contains(name), err.message)
        for (value in listOf("added-value", "99999", BEARER, STATED)) {
          assertFalse(err.message.contains(value), err.message)
        }
      }
      assertEquals(listOf<String>(), sent.toList(), "$key: a refused request was sent")

      ctx.utility!!.fetcher(ctx, "$apibase/ok", map("method", "GET", "headers", map("x-opt", OPT)))
      assertEquals(listOf("$apibase/ok"), sent.toList(), "$key: the API request")
    }
  }

  @Test
  fun bareRequest_headersHandedOnInAnotherCarrierAreReadOrRefused() {
    val carriers = linkedMapOf<String, (Map<String, Any?>) -> Any?>(
      "a hash map" to { headers -> HashMap(headers).also { it["authorization"] = "Bearer $BEARER" } },
      "a map without case" to { headers ->
        TreeMap<String, Any?>(String.CASE_INSENSITIVE_ORDER).also {
          it.putAll(headers)
          it["Authorization"] = "Bearer $BEARER"
        }
      },
      "an immutable map" to { headers ->
        Collections.unmodifiableMap(LinkedHashMap(headers).also { it["authorization"] = "Bearer $BEARER" })
      },
      "a list of pairs" to { _ -> listOf(listOf("authorization", "Bearer $BEARER")) },
      "text" to { _ -> "authorization: Bearer $BEARER" },
      "a value that is not text" to { headers ->
        LinkedHashMap(headers).also { it["authorization"] = listOf("Bearer $BEARER") }
      },
    )

    for ((what, carrier) in carriers) {
      val sent = Collections.synchronizedList(mutableListOf<String>())
      val client = wrapped({ def -> headed(def, carrier(def["headers"] as Map<String, Any?>)) }, sent)
      val err = refused {
        bareRequest(ctx(client, null), "$declared/landed", map("method", "GET", "headers", stated()))
      }
      assertEquals("binary_link_refused", err.code, what)
      assertFalse(err.message.contains(BEARER), err.message)
      assertTrue(err.message.contains("authorization") || err.message.contains("cannot be read"),
        what + ": " + err.message)
      assertEquals(listOf<String>(), sent.toList(), "$what: a refused request was sent")
    }
  }

  // --- the redirect loop ------------------------------------------------------

  private fun apiHeaders(): MutableMap<String, Any?> =
    map("authorization", "Bearer $BEARER", "x-api-key", KEY, "cookie", CRUMB, "x-opt", OPT)

  @Test
  fun redirect_aHopToTheServerThePointDeclaresKeepsTheCredential() {
    clear()
    val ctx = ctx(client(map("auth", map("active", false))), map("servers", listOf(map("url", "$declared/api/2.0"))))
    assertEquals(200, status(ctx.utility!!.fetcher(ctx, "$apibase/up",
      map("method", "GET", "headers", apiHeaders()))))
    val landed = at("other")
    assertEquals(1, landed.size)
    assertEquals(declared.substring(7), landed[0].host)
    assertEquals("Bearer $BEARER", landed[0].headers["authorization"])
    assertEquals(KEY, landed[0].headers["x-api-key"])
    assertEquals(CRUMB, landed[0].headers["cookie"])
    assertEquals(OPT, landed[0].headers["x-opt"])
  }

  @Test
  fun redirect_theSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone() {
    val point = map("servers", listOf(map("url", "$declared/api/2.0")))
    for ((path, given) in listOf("/up-other" to point, "/up" to map(), "/up" to null)) {
      clear()
      val ctx = ctx(client(map("auth", map("active", false))), given)
      assertEquals(200, status(ctx.utility!!.fetcher(ctx, apibase + path,
        map("method", "GET", "headers", apiHeaders()))))
      val landed = at("other")
      assertEquals(1, landed.size, path)
      for (name in listOf("authorization", "x-api-key", "cookie")) {
        assertNull(landed[0].headers[name], "$path: $name")
      }
      assertEquals(OPT, landed[0].headers["x-opt"], path)
    }
  }

  @Test
  fun redirect_whatOneNamesIsMaskedForItsCallAndTheClientKeepsNone() {
    clear()
    val client = client(null)
    val kept = kept(client)
    val seen = listOf("CAPSIG", CAPSIG, CAPKEY, CAPTOKEN, otherhost + SIGNED).joinToString(" ")
    val plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    val download = ctx(client, null)
    assertEquals(200, status(download.utility!!.fetcher(download, "$apibase/signed",
      map("method", "GET", "headers", apiHeaders(), "transfer", map("slot", "file", "direction", "read")))))
    assertEquals(1, at("other").size)

    // An answer that names a resource there, as the create of an upload session does.
    val create = ctx(client, map())
    create.spec = Spec(map("base", apibase, "path", "created", "method", "POST"))
    assertEquals(201, create.utility!!.makeRequest(create).status)

    for (call in listOf(download, create)) {
      assertEquals("CAPSIG" + " [redacted]".repeat(4), call.utility!!.clean(call, seen))
      assertEquals(plain, call.utility!!.clean(call, plain))
    }
    val later = ctx(client, null)
    assertEquals(seen, later.utility!!.clean(later, seen), "a later call masks it")
    assertEquals(kept, kept(client), "the client keeps it")
  }

  @Test
  fun redirect_theAnswerNamesTheUrlItCameFrom() {
    val ctx = ctx(client(map("auth", map("active", false))), map("servers", listOf(map("url", "$declared/api/2.0"))))
    val res = ctx.utility!!.fetcher(ctx, "$apibase/up", map("method", "GET", "headers", apiHeaders()))
    assertEquals("$declared/landed", Struct.getprop(res, "url", null))
    val direct = ctx.utility!!.fetcher(ctx, "$apibase/ok", map("method", "GET", "headers", map()))
    assertEquals("$apibase/ok", Struct.getprop(direct, "url", null))
  }

  // --- a point carries its servers --------------------------------------------

  @Test
  fun point_carriesTheServersItDeclares() {
    val servers = listOf(map("url", "https://upload.example.test/api/2.0"),
      map("url", "https://eu.upload.example.test",
        "template", "https://{region}.upload.example.test", "variables", map("region", "eu")))
    assertEquals(servers, Point(map("servers", servers)).servers)
    assertNull(Point(map()).servers)
  }

  // --- apiOrigin without a base -------------------------------------------------

  // A live client of no credential, which a project may require, and of a base
  // where none is given, since the API's own may name a variable.
  private fun open(opts: Map<String, Any?>): ProjectNameSDK {
    val out = map("base", apibase, "auth", map("active", false))
    out.putAll(opts)
    return ProjectNameSDK(RunnerSupport.atPath(out))
  }

  private fun live(opts: Map<String, Any?>?): Context = ctx(open(opts ?: map()), null)

  @Test
  fun apiOrigin_withoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin() {
    val client = open(map("base", ""))
    assertFalse(apiOrigin(ctx(client, null), "$apibase/x"))
    assertFalse(apiOrigin(ctx(client, map("servers", listOf(map("url", "/relative")))), "$apibase/x"))
  }

  @Test
  fun apiOrigin_withoutABaseTheUrlADirectCallWasGivenNamesOne() {
    val unbased = live(map("base", ""))
    unbased.out["direct"] = map("path", "$otherhost/direct", "query", map())
    assertTrue(apiOrigin(unbased, "$otherhost/elsewhere"))
    assertFalse(apiOrigin(unbased, "$apibase/elsewhere"))
    val based = live(map("base", apibase))
    based.out["direct"] = map("path", "$otherhost/direct", "query", map())
    assertFalse(apiOrigin(based, "$otherhost/elsewhere"))
  }

  @Test
  fun trustHolds_atTheApisOriginsAndWhereARequestThatIsNotBareBegan() {
    val client = open(map("base", "https://api.example.test"))
    val api = "https://api.example.test/x"
    val files = "https://files.example.test/f"
    val moved = "https://eu.example.test/x"
    val bare = markBare(files, map("headers", map()))
    val declared = map("servers", listOf(map("url", "https://files.example.test")))
    val holds = { url: String, first: String, def: Any?, point: MutableMap<String, Any?>? ->
      trustHolds(ctx(client, point), url, first, def)
    }
    assertEquals(
      listOf(true, false, false, true, true, true, false, false, true),
      listOf(
        holds(api, api, map(), null), holds(files, api, map(), null),
        holds("http://api.example.test/x", api, map(), null),
        // A chain that comes back, and a server that the operation declares.
        holds(api, files, map(), null), holds(files, api, map(), declared),
        // A request that a feature sent elsewhere, credentials and all.
        holds(moved, moved, map(), null), holds(files, moved, map(), null),
        holds(files, files, bare, null), holds(api, files, bare, null),
      ),
    )
  }

  // --- a server a point declares, as the client reaches it --------------------

  private val SERVER = map("url", "https://eu.files.example.test/v1",
    "template", "https://{region}.files.example.test/{version}",
    "variables", map("region", "eu", "version", "v1"))

  private fun reached(url: String, vararg missing: String): ServerUrl = ServerUrl(url, missing.toList())

  private fun variables(vararg kv: Any?): MutableMap<String, Any?> = map("server", map("variable", map(*kv)))

  @Test
  fun serverUrl_eachVariableTakesTheServerOptionsValueByItsNameElseItsDefault() {
    assertEquals(reached("https://eu.files.example.test/v1"), serverUrl(live(null), SERVER))
    val given = live(variables("region", "us", "other", "x"))
    assertEquals(reached("https://us.files.example.test/v1"), serverUrl(given, SERVER))
    // Without the template, only a variable the URL still names can be given.
    assertEquals(reached("https://eu.files.example.test/v1"), serverUrl(given,
      map("url", SERVER["url"], "variables", SERVER["variables"])))
  }

  // A kotlin map has no inherited entries, so the ts case of a variable on the
  // option's prototype has no counterpart here.
  @Test
  fun serverUrl_aVariableWithNeitherIsMissingAndAStandInInTestMode() {
    val open = map("url", "https://{tenant}.example.test", "variables", map())
    assertEquals(reached("https://{tenant}.example.test", "tenant"), serverUrl(live(null), open))
    val mock = ctx(ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map())), null)
    assertEquals(reached("https://test-tenant.example.test"), serverUrl(mock, open))
  }

  @Test
  fun serverUrl_aRelativeServerResolvesAgainstTheBase() {
    val based = live(map("base", "https://api.example.test/v2/"))
    assertEquals("https://api.example.test/upload", serverUrl(based, map("url", "/upload")).url)
    assertEquals("https://api.example.test/v2/upload", serverUrl(based, map("url", "upload")).url)
    assertEquals("https://api.example.test/open?next=https://files.example.test/a",
      serverUrl(based, map("url", "/open?next=https://files.example.test/a")).url)
    assertEquals("https://api.example.test/v2?version=2",
      serverUrl(live(map("base", "https://api.example.test/v2")), map("url", "?version=2")).url)
  }

  @Test
  fun serverUrl_aVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme() {
    val lead = map("url", "https://files.example.test/files", "template", "{origin}/files",
      "variables", map("origin", "files.example.test"))
    assertEquals(reached("https://files.example.test/files"), serverUrl(live(null), lead))
    assertEquals("http://localhost:9000/files",
      serverUrl(live(variables("origin", "http://localhost:9000")), lead).url)
    val host = variables("host", "eu.example.test:8443")
    host["base"] = "https://api.example.test/v2/"
    assertEquals("https://eu.example.test:8443/v1", serverUrl(live(host), map("url", "{host}/v1")).url)
    val path = variables("host", "/up")
    path["base"] = "https://api.example.test/v2/"
    assertEquals("https://api.example.test/up/v1", serverUrl(live(path), map("url", "{host}/v1")).url)
    assertEquals(reached("{host}/v1", "host"), serverUrl(live(null), map("url", "{host}/v1")))
  }

  @Test
  fun serverUrl_aVariableWhoseNameHasAHyphenIsFilledToo() {
    val box = map("url", "https://upload.box.test/api/2.0",
      "template", "https://{box-upload-server}/api/2.0",
      "variables", map("box-upload-server", "upload.box.test"))
    assertEquals(reached("https://upload.box.test/api/2.0"), serverUrl(live(null), box))
    assertEquals("https://eu.box.test/api/2.0",
      serverUrl(live(variables("box-upload-server", "eu.box.test")), box).url)
    assertEquals(listOf("tenant-id"),
      serverUrl(live(null), map("url", "https://{tenant-id}.example.test")).missing)
  }

  @Test
  fun serverUrl_aServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing() {
    val opts = variables("region", "us")
    opts["base"] = "https://api.example.test"
    val given = open(opts)
    val point = map("servers", listOf(SERVER))
    assertTrue(apiOrigin(ctx(given, point), "https://us.files.example.test/f"))
    assertFalse(apiOrigin(ctx(given, point), "https://eu.files.example.test/f"))
    val unset = open(map("base", "https://api.example.test"))
    assertFalse(apiOrigin(ctx(unset, map("servers",
      listOf(map("url", "https://{tenant}.example.test")))), "https://acme.example.test/f"))
  }

  @Test
  fun bareRequest_thoseThatOneCallSendsAtOnceAreAllKept() {
    val client = wrapping { { _, _, _ -> map("status", 200) } }
    val pool = Executors.newFixedThreadPool(8)
    try {
      repeat(100) {
        val ctx = ctx(client, null)
        val start = CyclicBarrier(8)
        val urls = (0 until 8).map { "$otherhost/$it" }
        pool.invokeAll(urls.map { url ->
          Callable {
            start.await()
            bareRequest(ctx, url, map("method", "GET"))
          }
        }).forEach { it.get() }
        for (url in urls) assertEquals(url, bareOf(ctx, url, map())!!["url"])
      }
    } finally {
      pool.shutdown()
    }
  }

  // --- a wrapper that moves or rebuilds a bare request ------------------------

  // A client whose transport, beneath every feature, is the given wrapper of
  // the client's own.
  private fun wrapping(wrap: (FetcherFn) -> FetcherFn): ProjectNameSDK {
    val opts = RunnerSupport.credential(KEY, SECRET)
    opts.putAll(map("base", apibase, "auth", map("active", false), "utility", map("fetcher", wrap(::fetcher))))
    return ProjectNameSDK(RunnerSupport.atPath(opts))
  }

  @Test
  fun bareRequest_aWrapperThatMovesItToAnotherUrlOrMethodFailsIt() {
    val wraps = linkedMapOf<String, (FetcherFn) -> FetcherFn>(
      "URL" to { inner -> { ctx, _, def -> inner(ctx, "$otherhost/moved", def) } },
      "method" to { inner -> { ctx, url, def -> inner(ctx, url, LinkedHashMap(def).also { it["method"] = "POST" }) } },
    )
    for ((name, wrap) in wraps) {
      clear()
      val ctx = ctx(wrapping(wrap), null)
      val err = refused { bareRequest(ctx, "$declared/landed", map("method", "GET")) }
      assertEquals("binary_link_refused", err.code, name)
      assertTrue(err.message.contains(name), err.message)
      assertEquals(listOf<Arrival>(), all(), "$name: a refused request was sent")
    }
  }

  @Test
  fun bareRequest_aWrapperThatRebuildsItWithoutItsMarkLeavesItBare() {
    clear()
    val ctx = ctx(wrapping { inner ->
      { c, url, def ->
        inner(c, url, map("method", def["method"], "headers", LinkedHashMap(def["headers"] as Map<String, Any?>)))
      }
    }, null)
    assertEquals(403, status(bareRequest(ctx, "$declared/denied",
      map("method", "GET", "headers", map("range", "bytes=0-9")))))
    val away = at("other")
    assertEquals(1, away.size)
    assertEquals("bytes=0-9", away[0].headers["range"])
    for (name in listOf("authorization", "cookie", "x-api-key")) {
      assertNull(away[0].headers[name], name)
    }
    assertNotEquals("PROJECTUSERAGENT", away[0].headers["user-agent"])
    assertEquals(listOf<Any?>(), ctx.out["bare"], "the call still holds the record of a finished request")

    clear()
    val added = ctx(wrapping { inner ->
      { c, url, def ->
        val headers = LinkedHashMap(def["headers"] as Map<String, Any?>)
        headers["authorization"] = "Bearer $BEARER"
        inner(c, url, map("method", def["method"], "headers", headers))
      }
    }, null)
    val err = refused { bareRequest(added, "$declared/landed", map("method", "GET")) }
    assertEquals("binary_link_refused", err.code)
    assertTrue(err.message.contains("authorization") && !err.message.contains(BEARER), err.message)
    assertEquals(listOf<Arrival>(), all(), "a refused request was sent")
  }

  // A signer as the hmac feature is one, which not every SDK carries: it
  // leaves a bare request alone.
  private fun signing(inner: FetcherFn, signed: MutableList<String>): FetcherFn = { ctx, url, def ->
    if (null != bareOf(ctx, url, def)) {
      inner(ctx, url, def)
    } else {
      signed.add(url)
      inner(ctx, url, plus(def, "x-hmac", "signed"))
    }
  }

  @Test
  fun bareRequest_aWrapperThatRebuildsItAndMovesItFailsIt() {
    val moves = linkedMapOf<String, (String) -> String>(
      "adds a query" to { url -> "$url?added=1" },
      "another host" to { _ -> "$otherhost/moved" },
    )
    for ((label, move) in moves) {
      for (added in listOf(map(), map("authorization", "Bearer $BEARER"))) {
        clear()
        val signed = mutableListOf<String>()
        val ctx = ctx(wrapping { inner ->
          { c, url, def ->
            signing(inner, signed)(c, move(url), map("method", def["method"],
              "headers", LinkedHashMap(def["headers"] as Map<String, Any?>).also { it.putAll(added) }))
          }
        }, null)
        val err = refused { bareRequest(ctx, "$declared/landed", map("method", "GET")) }
        assertEquals("binary_link_refused", err.code, label)
        assertTrue(err.message.contains("URL") && !err.message.contains(BEARER), err.message)
        assertEquals(listOf<String>(), signed, "$label: a request to another origin was signed")
        assertEquals(listOf<Arrival>(), all(), "$label: a refused request was sent")
      }
    }
  }

  @Test
  fun bareRequest_aRequestToTheApiBesideOneOfTheSameCallIsTheApis() {
    clear()
    val signed = mutableListOf<String>()
    val ctx = ctx(wrapping { inner ->
      val signer = signing(inner, signed);
      { c, url, def ->
        assertEquals(200, status(signer(c, "$apibase/ok", map("method", "GET", "headers", map()))))
        signer(c, url, def)
      }
    }, null)
    assertEquals(200, status(bareRequest(ctx, "$declared/landed", map("method", "GET"))))
    assertEquals(listOf("api /ok signed", "other /landed"),
      all().map { it.where + " " + it.path + if (it.headers.containsKey("x-hmac")) " signed" else "" })
  }

  // --- what a client sends to another origin, through its operations ----------

  private class Op(val accessor: Method, val call: Method)

  private val OPS = listOf("load", "list", "create", "update", "patch", "remove")

  private fun answer(): MutableMap<String, Any?> {
    val out = map("status", 200, "statusText", "OK", "headers", map("content-type", "application/json"))
    out["json"] = Supplier<Any?> { map() }
    return out
  }

  private fun call(client: ProjectNameSDK, op: Op): Any? {
    try {
      val ent = op.accessor.invoke(client, null)
      return op.call.invoke(ent, linkedMapOf<String, Any?>(), null)
    } catch (ite: InvocationTargetException) {
      val cause = ite.cause
      if (cause is RuntimeException) {
        throw cause
      }
      throw IllegalStateException(cause)
    }
  }

  private val found = mutableMapOf<Boolean, Op?>()

  // An operation of this SDK that the API answers with no arguments, or one
  // that also sends no body, found by driving each in turn, since no case
  // names an entity.
  @Synchronized
  private fun usable(bodiless: Boolean): Op? {
    if (bodiless in found) {
      return found[bodiless]
    }
    val ops = mutableListOf<Op>()
    val probe = client(null)
    val accessors = TreeMap<String, Method>()
    for (m in probe.javaClass.methods) {
      if (1 == m.parameterCount && Map::class.java.isAssignableFrom(m.parameterTypes[0]) &&
        Entity::class.java.isAssignableFrom(m.returnType)) {
        accessors[m.name] = m
      }
    }
    for (opname in OPS) {
      for (accessor in accessors.values) {
        try {
          val ent = accessor.invoke(probe, null)
          ops.add(Op(accessor, ent.javaClass.getMethod(opname, Map::class.java, Map::class.java)))
        } catch (e: ReflectiveOperationException) {
          continue
        } catch (e: RuntimeException) {
          continue
        }
      }
    }
    for (op in ops) {
      clear()
      try {
        call(client(null), op)
      } catch (e: RuntimeException) {
        continue
      }
      if (1 == all().size && (!bodiless || all()[0].body.isEmpty())) {
        found[bodiless] = op
        return op
      }
    }
    found[bodiless] = null
    return null
  }

  private fun op(): Op {
    val op = usable(false)
    Assumptions.assumeTrue(null != op, "no operation of this SDK completes with no arguments")
    return op!!
  }

  // A redirect to another origin is not followed with a body, which every
  // operation of a GraphQL API sends.
  private fun hopping(): Op {
    val op = usable(true)
    Assumptions.assumeTrue(null != op, "no operation of this SDK completes with no arguments and sends no body")
    return op!!
  }

  // The path an operation adds to its server's own: none for a GraphQL one.
  private fun route(op: Op): String {
    clear()
    call(bearing("$apibase/control", null, null, null), op)
    val path = at("api")[0].path
    assertTrue(path.startsWith("/control"), path)
    return path.substring("/control".length)
  }

  // The point each call selects, with the server added, as a model that
  // declares it for the operation would give.
  private fun serving(server: Map<String, Any?>): (Context) -> Map<String, Any?> = { ctx ->
    val point = LinkedHashMap(makePoint(ctx))
    point["servers"] = listOf(server)
    ctx.point = point
    point
  }

  private fun headers(route: String?): MutableMap<String, Any?> {
    val out = map("x-opt", OPT, "cookie", CRUMB)
    if (null != route) {
      out["x-origin-route"] = route
    }
    return out
  }

  // A live client, its credential placed where this SDK places one, beside a
  // header and a cookie set as options. Without a base it has none, whatever
  // the model's default.
  private fun bearing(base: String?, route: String?, server: Map<String, Any?>?,
    extra: Map<String, Any?>?): ProjectNameSDK {
    val opts = RunnerSupport.credential(BEARER, SECRET)
    opts["headers"] = headers(route)
    opts["base"] = base ?: ""
    if (null != server) {
      opts["utility"] = map("makePoint", serving(server))
    }
    if (null != extra) {
      opts.putAll(extra)
    }
    return sdk(opts)
  }

  // The headers this client sends the API that carry a credential, and its
  // cookie, which a scheme may place one beside.
  private fun credentials(client: ProjectNameSDK): Map<String, Any?> {
    val ctx = ctx(client, null)
    val out = TreeMap<String, Any?>()
    val prepared = client.prepare(map("path", "/ok", "method", "GET"))
    for ((name, value) in prepared["headers"] as Map<String, Any?>) {
      if (value is String && ("cookie".equals(name, ignoreCase = true) ||
          ctx.utility!!.cleanSecret(ctx, "x-probe", value))) {
        out[name.lowercase()] = value
      }
    }
    assertTrue(replaced() || out["cookie"].toString().contains(CRUMB), out["cookie"].toString())
    return out
  }

  private fun carries(got: Arrival, credentials: Map<String, Any?>) {
    for ((name, value) in credentials) {
      assertEquals(value, got.headers[name], name)
    }
    assertEquals(OPT, got.headers["x-opt"])
  }

  @Test
  fun client_directWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin() {
    clear()
    val client = bearing(null, null, null, null)
    val res = client.direct(map("path", "$otherhost/direct", "method", "GET"))
    assertEquals(true, res["ok"], res.toString())
    assertEquals(0, at("api").size)
    assertEquals(1, at("other").size)
    assertEquals(otherhost.substring(7), at("other")[0].host)
    carries(at("other")[0], credentials(client))
  }

  @Test
  fun client_directWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin() {
    clear()
    bearing(apibase, null, null, null).direct(map("path", "$otherhost/direct", "method", "GET"))
    assertEquals(0, at("other").size)
    assertEquals(1, at("api").size)
    assertTrue(at("api")[0].path.endsWith("/direct"), at("api")[0].path)
  }

  @Test
  fun client_anOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential() {
    val op = hopping()
    clear()
    val client = bearing(apibase, "declared", map("url", declared), null)
    call(client, op)
    val got = at("other")
    assertEquals(listOf(declared.substring(7) + "/landed"), got.map { it.host + it.path })
    carries(got[0], credentials(client))
  }

  @Test
  fun client_anOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase() {
    val op = op()
    clear()
    val served = bearing(null, null, map("url", declared), null)
    call(served, op)
    val got = at("other")
    assertEquals(1, got.size)
    assertEquals(declared.substring(7), got[0].host)
    assertEquals(0, at("api").size)
    carries(got[0], credentials(served))

    clear()
    call(bearing(apibase, null, map("url", declared), null), op)
    assertEquals(1, at("api").size)
    assertEquals(0, at("other").size)
  }

  @Test
  fun client_aServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue() {
    val op = op()
    val route = route(op)
    clear()
    call(bearing(null, null, map("url", "$declared/{ver}"), variables("ver", "v9")), op)
    val got = at("other")
    assertEquals(1, got.size)
    assertEquals("/v9$route", got[0].path)

    clear()
    val unset = bearing(null, null, map("url", "$declared/{ver}"), null)
    val err = refused { call(unset, op) }
    assertEquals("server_var_required", err.code)
    assertTrue(err.message.contains("'ver'") && err.message.contains(Option.path("server.variable")), err.message)
    assertEquals(listOf<Arrival>(), all())
  }

  @Test
  fun client_theServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption() {
    val dflt = Option.OPTION["server.variable"]?.default
    Assumptions.assumeTrue(dflt is Map<*, *> && dflt.isNotEmpty(),
      "the server.variable option has no default in this SDK's model")
    val first = (dflt as Map<String, Any?>).entries.first()
    val server = map("url", "$declared/{" + first.key + "}")
    val op = op()
    val route = route(op)

    clear()
    call(bearing(null, null, server, null), op)
    assertEquals(1, at("other").size)
    assertEquals("/" + first.value + route, at("other")[0].path)

    clear()
    call(bearing(null, null, server, variables(first.key, "given-value")), op)
    assertEquals(1, at("other").size)
    assertEquals("/given-value$route", at("other")[0].path)

    clear()
    val other = bearing(null, null, server, variables("not-" + first.key, "v9"))
    val err = refused { call(other, op) }
    assertEquals("server_var_required", err.code)
    assertTrue(err.message.contains("'" + first.key + "'"), err.message)
    assertEquals(listOf<Arrival>(), all())
  }

  @Test
  fun client_theCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock() {
    val sent = Collections.synchronizedList(mutableListOf<String>())
    val mine: FetcherFn = { _, url, def ->
      sent.add(url + " " + def["headers"])
      answer()
    }
    val built = {
      val def = map("method", "GET", "headers", map("range", "bytes=0-9"))
      def["bare"] = mapOf("url" to "$declared/file", "method" to "GET", "headers" to mapOf("range" to "bytes=0-9"))
      def
    }
    val clients = listOf(
      bearing(apibase, null, null, map("utility", map("fetcher", mine))),
      ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map())))
    for (client in clients) {
      val ctx = client.getUtility().makeContext(map("opname", "direct"), client.getRootCtx())
      val added = built()
      (added["headers"] as MutableMap<String, Any?>)["authorization"] = "Bearer $BEARER"
      for ((url, def) in listOf("$declared/file" to added, "$otherhost/file" to built())) {
        val err = refused { client.getUtility().fetcher(ctx, url, def) }
        assertEquals("binary_link_refused", err.code, url)
      }
    }
    assertEquals(listOf<String>(), sent.toList())
    val ctx = clients[0].getUtility().makeContext(map("opname", "direct"), clients[0].getRootCtx())
    assertEquals(200, status(clients[0].getUtility().fetcher(ctx, "$declared/file", built())))
    assertEquals(listOf("$declared/file {range=bytes=0-9}"), sent.toList())
  }

  @Test
  fun client_redirectedElsewhereOrFromAPointThatDeclaresNoServerItCarriesNoneButTheHeadersOption() {
    val op = hopping()
    val clients = listOf(
      bearing(apibase, "elsewhere", map("url", declared), null),
      bearing(apibase, "declared", null, null))
    for (client in clients) {
      clear()
      val credentials = credentials(client)
      call(client, op)
      val got = at("other")
      assertEquals(1, got.size)
      for (name in credentials.keys) {
        assertNull(got[0].headers[name], name)
      }
      assertNull(got[0].headers["cookie"])
      assertEquals(OPT, got[0].headers["x-opt"])
    }
  }
}
