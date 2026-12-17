package KOTLINPACKAGE.sdktest

// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import java.io.ByteArrayInputStream
import java.net.InetSocketAddress
import java.util.TreeMap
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
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.bareRequest
import KOTLINPACKAGE.utility.fetcher
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class OriginTest {

  private val KEY = "APIKEY-canary-k4f8w2"
  private val BEARER = "BEARER-canary-b7d2x5"
  private val OPT = "OPTION-canary-o5h3j7"
  private val COOKIE = "COOKIE-canary-c2m8l6"
  private val STATED = "STATED-canary-l1k5m3"

  private class Arrival(val where: String, val host: String?, val method: String, val path: String,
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
      val location = if ("api" == where) {
        when (path) { "/up" -> "$declared/landed"; "/up-other" -> "$otherhost/landed"; else -> null }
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
      ex.sendResponseHeaders(if ("/denied" == path) 403 else 200, if (head) -1L else out.size.toLong())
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

  private fun clear() = synchronized(arrivals) { arrivals.clear() }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  private fun client(extra: Map<String, Any?>?): ProjectNameSDK {
    val opts = map("base", apibase, "apikey", KEY,
      "headers", map("x-opt", OPT, "cookie", "sid=$COOKIE"))
    if (null != extra) {
      opts.putAll(extra)
    }
    return ProjectNameSDK(RunnerSupport.atPath(RunnerSupport.keyed(opts) ?: RunnerSupport.signed(opts)))
  }

  private fun ctx(client: ProjectNameSDK, point: MutableMap<String, Any?>?): Context {
    val ctxmap = map("opname", "load")
    if (null != point) {
      ctxmap["point"] = point
    }
    return client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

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
    assertTrue(control.headers["cookie"].toString().contains(COOKIE))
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
    val ctx = ctx(client(map("auth", null)), null)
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
  fun bareRequest_aRedirectedOneKeepsItsCredentialOnItsOwnOrigin() {
    clear()
    val ctx = ctx(client(map("auth", null)), null)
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
    val ctx = ctx(client(map("auth", null)), null)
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
      synchronized(sent) { sent.add(url) }
      val out = map("status", 200, "statusText", "OK", "headers", map("content-type", "application/json"))
      out["json"] = Supplier<Any?> { map() }
      out
    }
    val wrapper: FetcherFn = { ctx, url, def -> fetcher(ctx, url, change(def)) }
    return ProjectNameSDK(RunnerSupport.atPath(map("base", apibase, "apikey", KEY, "auth", null,
      "system", map("fetch", recorder), "utility", map("fetcher", wrapper))))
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
      val sent = mutableListOf<String>()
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
      assertEquals(listOf<String>(), sent, "$key: a refused request was sent")

      ctx.utility!!.fetcher(ctx, "$apibase/ok", map("method", "GET", "headers", map("x-opt", OPT)))
      assertEquals(listOf("$apibase/ok"), sent, "$key: the API request")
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
      "a read-only map" to { headers -> headers + ("authorization" to "Bearer $BEARER") },
      "a list of pairs" to { _ -> listOf(listOf("authorization", "Bearer $BEARER")) },
      "text" to { _ -> "authorization: Bearer $BEARER" },
      "a value that is not text" to { headers ->
        LinkedHashMap(headers).also { it["authorization"] = listOf("Bearer $BEARER") }
      },
    )

    for ((what, carrier) in carriers) {
      val sent = mutableListOf<String>()
      val client = wrapped({ def -> headed(def, carrier(def["headers"] as Map<String, Any?>)) }, sent)
      val err = refused {
        bareRequest(ctx(client, null), "$declared/landed", map("method", "GET", "headers", stated()))
      }
      assertEquals("binary_link_refused", err.code, what)
      assertFalse(err.message.contains(BEARER), err.message)
      assertTrue(err.message.contains("authorization") || err.message.contains("cannot be read"),
        what + ": " + err.message)
      assertEquals(listOf<String>(), sent, "$what: a refused request was sent")
    }
  }

  // --- the redirect loop ------------------------------------------------------

  private fun apiHeaders(): MutableMap<String, Any?> =
    map("authorization", "Bearer $BEARER", "x-api-key", KEY, "cookie", "sid=$COOKIE", "x-opt", OPT)

  @Test
  fun redirect_aHopToTheServerThePointDeclaresKeepsTheCredential() {
    clear()
    val ctx = ctx(client(map("auth", null)), map("servers", listOf(map("url", "$declared/api/2.0"))))
    assertEquals(200, status(ctx.utility!!.fetcher(ctx, "$apibase/up",
      map("method", "GET", "headers", apiHeaders()))))
    val landed = at("other")
    assertEquals(1, landed.size)
    assertEquals(declared.substring(7), landed[0].host)
    assertEquals("Bearer $BEARER", landed[0].headers["authorization"])
    assertEquals(KEY, landed[0].headers["x-api-key"])
    assertEquals("sid=$COOKIE", landed[0].headers["cookie"])
    assertEquals(OPT, landed[0].headers["x-opt"])
  }

  @Test
  fun redirect_theSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone() {
    val point = map("servers", listOf(map("url", "$declared/api/2.0")))
    for ((path, given) in listOf("/up-other" to point, "/up" to map(), "/up" to null)) {
      clear()
      val ctx = ctx(client(map("auth", null)), given)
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
}
