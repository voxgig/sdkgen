package KOTLINPACKAGE.sdktest

import java.io.ByteArrayInputStream
import java.lang.reflect.Method
import java.lang.reflect.Modifier
import java.net.InetSocketAddress
import java.net.URI
import java.security.MessageDigest
import java.util.Base64
import java.util.function.BiFunction
import java.util.function.Supplier
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.HmacFeature
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.bareRequest
import KOTLINPACKAGE.utility.struct.Struct

// The kotlin port of tm/ts/test/feature/hmac/Hmac.test.ts.
@Suppress("UNCHECKED_CAST")
class HmacTest {

  class Sent(val url: String, val method: String, val headers: Map<String, Any?>, val body: Any?)

  class Target(val accessor: Method, val op: String, val match: Map<String, Any?>)

  companion object {
    val OPS = listOf("create", "list", "load", "patch", "remove", "update")

    // The vendor's published example request, and the same request as a POST.
    const val APIKEY = "api_0c169931aa624727a6d7202ab1e9d320"
    const val SECRET = "6bf6b48e1794489598bbef89aab69948"
    const val NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
    const val NOW = 1664932648L
    const val BASE = "https://api.payconex.net"
    const val PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
    const val HEADER = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " +
      "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " +
      "timestamp=\"1664932648\", " +
      "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""

    const val POSTED_BODY = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}"
    const val POSTED_HEADER = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " +
      "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " +
      "timestamp=\"1664932648\", " +
      "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""

    // The vendor's format as the generator compiles it.
    val VENDOR_FORMAT: Map<String, Any?> = mapOf(
      "header" to "authorization",
      "value" to listOf("Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"", "timestamp",
        "\", response=\"", "signature", "\""),
      "sign" to listOf("", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""),
      "digest" to "sha256", "decode" to "utf8", "output" to "hex",
      "body" to mapOf("digest" to "sha256", "output" to "hex"),
      "nonce" to mapOf("bytes" to 32, "output" to "hex"),
      "time" to "unix", "path" to "path",
    )

    const val RFC4231_KEY = "Jefe"
    const val RFC4231_DATA = "what do ya want for nothing?"
    val RFC4231_2 = mapOf(
      "sha256" to "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
      "sha512" to "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" +
        "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
    )

    val SCHEME: Map<String, Any?>? = (Config.sharedConfig()["schemes"] as? List<*>)
      ?.mapNotNull { it as? Map<String, Any?> }?.firstOrNull { "hmac" == it["kind"] }

    val FORMAT: Map<String, Any?> = (SCHEME?.get("hmac") as? Map<String, Any?>) ?: mapOf()

    val SIGNHEADER: String = FORMAT["header"]?.toString() ?: "authorization"

    // Numbers parse from the config as whichever type the JSON reader picks.
    fun plain(v: Any?): Any? = when (v) {
      is Number -> v.toLong()
      is Map<*, *> -> v.entries.associate { it.key.toString() to plain(it.value) }
      is List<*> -> v.map { plain(it) }
      else -> v
    }

    val VENDOR: Boolean = null != SCHEME && plain(FORMAT) == plain(VENDOR_FORMAT)

    val HASHES: Boolean = ((FORMAT["sign"] as? List<*> ?: listOf<Any?>()) +
      (FORMAT["value"] as? List<*> ?: listOf<Any?>())).contains("bodyhash")

    // Whether the project requires the credential of the set the scheme is sent alone in.
    val REQUIRED: Boolean = null != SCHEME && RunnerSupport.sets()
      .firstOrNull { set -> Option.setSchemes(set).singleOrNull()?.get("name") == SCHEME?.get("name") }
      ?.let { (it["credential"] as? List<*>)?.isNotEmpty() } ?: false

    fun hasFeature(name: String): Boolean =
      null != Helpers.toMapAny(Config.sharedConfig()["feature"])?.get(name)

    fun hex(bytes: ByteArray): String = bytes.joinToString("") { String.format("%02x", it.toInt() and 0xff) }
  }

  private fun scheme() = assumeTrue(null != SCHEME, "this SDK's API declares no hmac scheme")

  private fun vendor() {
    scheme()
    assumeTrue(VENDOR, "this SDK's hmac scheme does not sign as the vendor example does")
  }

  private fun need(name: String) =
    assumeTrue(hasFeature(name), "this SDK was generated without the $name feature")

  private fun hmacOn(): MutableMap<String, Any?> =
    linkedMapOf("hmac" to linkedMapOf<String, Any?>("active" to true))

  // A client of the hmac scheme, in test mode unless told otherwise, whose
  // transport records what it is sent and answers with the statuses given.
  private fun client(
    feature: Any? = hmacOn(),
    statuses: List<Int> = listOf(200),
    seam: Map<String, Any?> = mapOf("now" to NOW, "nonce" to NONCE),
    test: Boolean = true,
    apikey: String = APIKEY,
    secret: String = SECRET,
  ): Pair<ProjectNameSDK, MutableList<Sent>> {
    val sent = mutableListOf<Sent>()
    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
      synchronized(sent) {
        sent.add(Sent(url, fetchdef["method"].toString(),
          LinkedHashMap((fetchdef["headers"] as? Map<String, Any?>) ?: mapOf()), fetchdef["body"]))
        val status = statuses[minOf(sent.size, statuses.size) - 1]
        linkedMapOf<String, Any?>(
          "status" to status,
          "statusText" to if (status < 400) "OK" else "ERR",
          "headers" to linkedMapOf<String, Any?>("content-type" to "application/json"),
          "json" to Supplier<Any?> { linkedMapOf<String, Any?>("id" to "i1") },
        )
      }
    }
    val system = linkedMapOf<String, Any?>("fetch" to fetch)
    system.putAll(seam)
    val opts = RunnerSupport.credential(apikey, secret, SCHEME)
    opts.putAll(linkedMapOf(
      "test" to linkedMapOf<String, Any?>("active" to test),
      "base" to BASE, "path" to linkedMapOf<String, Any?>("prefix" to "", "suffix" to ""),
      "auth" to linkedMapOf<String, Any?>("scheme" to SCHEME?.get("name")),
      "system" to system,
      "feature" to unmocked(feature),
    ))
    val sdk = ProjectNameSDK(RunnerSupport.atPath(opts))
    return sdk to sent
  }

  // Test mode answers from the mock unless the test feature is switched off,
  // as these clients' own transport must answer.
  private fun unmocked(feature: Any?): Any? {
    if (!hasFeature("test")) {
      return feature
    }
    if (feature is List<*>) {
      return feature + listOf(linkedMapOf<String, Any?>("name" to "test", "active" to false))
    }
    val out = linkedMapOf<String, Any?>("test" to linkedMapOf<String, Any?>("active" to false))
    (feature as? Map<String, Any?>)?.let { out.putAll(it) }
    return out
  }

  private fun hmacOf(sdk: ProjectNameSDK): HmacFeature = sdk.features.first { it is HmacFeature } as HmacFeature

  private fun counts(sdk: ProjectNameSDK): Pair<Int, Int> = hmacOf(sdk).let { it.signed to it.refused }

  private fun direct(sdk: ProjectNameSDK, method: String, body: Any? = null): Map<String, Any?> {
    val args = linkedMapOf<String, Any?>("method" to method, "path" to PATH)
    if (null != body) {
      args["body"] = body
    }
    return sdk.direct(args)
  }

  // The client signing with the format given in place of its API's.
  private fun signingAs(sdk: ProjectNameSDK, format: Map<String, Any?>): ProjectNameSDK {
    hmacOf(sdk).format = format
    return sdk
  }

  // A local server recording each request, and a live client of it signing in
  // the vendor's format.
  private fun <T> serving(
    answer: (HttpExchange) -> Unit,
    body: (ProjectNameSDK, List<Sent>) -> T,
  ): T = listening(answer) { base, seen -> body(live(base), seen) }

  // A local server recording each request, answering through the handler given.
  private fun <T> listening(
    answer: (HttpExchange) -> Unit,
    body: (String, List<Sent>) -> T,
  ): T {
    val seen = java.util.Collections.synchronizedList(mutableListOf<Sent>())
    val http = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    val base = "http://127.0.0.1:" + http.address.port
    http.createContext("/") { ex ->
      val headers = linkedMapOf<String, Any?>()
      for (name in ex.requestHeaders.keys) {
        headers[name.lowercase()] = ex.requestHeaders.getFirst(name)
      }
      seen.add(Sent(base + ex.requestURI, ex.requestMethod, headers,
        String(ex.requestBody.readAllBytes(), Charsets.UTF_8)))
      answer(ex)
      ex.close()
    }
    http.start()
    try {
      return body(base, seen)
    } finally {
      http.stop(0)
    }
  }

  private fun live(base: String): ProjectNameSDK = signingAs(ProjectNameSDK(RunnerSupport.atPath(
    RunnerSupport.credential(APIKEY, SECRET, SCHEME).apply {
      putAll(linkedMapOf(
        "test" to linkedMapOf<String, Any?>("active" to false),
        "base" to base, "path" to linkedMapOf<String, Any?>("prefix" to "", "suffix" to ""),
        "auth" to linkedMapOf<String, Any?>("scheme" to SCHEME?.get("name")),
        "feature" to hmacOn(),
      ))
    })), VENDOR_FORMAT)

  private fun answerOk(ex: HttpExchange) {
    val out = "{\"id\":\"i1\"}".toByteArray(Charsets.UTF_8)
    ex.responseHeaders.set("content-type", "application/json")
    ex.sendResponseHeaders(200, out.size.toLong())
    ex.responseBody.use { it.write(out) }
  }

  // What javax.crypto signs for a request the transport received, in the vendor's format.
  private fun verify(req: Sent, secret: String = SECRET): String {
    val m = Regex("nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"")
      .find(req.headers["authorization"].toString())!!
    val (nonce, timestamp, response) = m.destructured
    val body = (req.body as? String ?: "").toByteArray(Charsets.UTF_8)
    val bodyhash = hex(MessageDigest.getInstance("SHA-256").digest(body))
    val signed = req.method + " " + URI(req.url).rawPath + "\n" + nonce + "\n" + timestamp + "\n\n" + bodyhash
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(SecretKeySpec(secret.toByteArray(Charsets.UTF_8), "HmacSHA256"))
    assertEquals(hex(mac.doFinal(signed.toByteArray(Charsets.UTF_8))), response)
    return nonce
  }

  private fun accessors(): List<Method> =
    ProjectNameSDK::class.java.methods
      .filter {
        SdkEntity::class.java.isAssignableFrom(it.returnType) &&
          it.parameterCount == 1 && Modifier.isPublic(it.modifiers)
      }
      .sortedBy { it.name }

  private fun entityOf(sdk: ProjectNameSDK, m: Method): SdkEntity? =
    try {
      m.invoke(sdk, *arrayOf<Any?>(null)) as? SdkEntity
    } catch (e: Throwable) {
      null
    }

  private fun call(sdk: ProjectNameSDK, target: Target): Any? {
    val ent = entityOf(sdk, target.accessor)!!
    val arg = LinkedHashMap<String, Any?>(target.match)
    return when (target.op) {
      "list" -> ent.list(arg, null)
      "load" -> ent.load(arg, null)
      "create" -> ent.create(arg, null)
      "update" -> ent.update(arg, null)
      "patch" -> ent.patch(arg, null)
      "remove" -> ent.remove(arg, null)
      else -> throw IllegalArgumentException("no such op: " + target.op)
    }
  }

  // The first operation, of those named, that completes against a plain 200:
  // with no arguments, else with every path parameter its points declare. Where
  // none does, an error not the SDK's own, or nothing tried, fails the search.
  private fun usableOp(only: List<String> = OPS): Target? {
    val failures = mutableListOf<Throwable>()
    val entities = Helpers.toMapAny(Config.sharedConfig()["entity"]) ?: linkedMapOf()
    for (m in accessors()) {
      val inst = entityOf(client(feature = linkedMapOf<String, Any?>()).first, m) ?: continue
      val opdefs = Helpers.toMapAny(Helpers.toMapAny(entities[inst.name])?.get("op")) ?: continue
      for (op in only.filter { null != opdefs[it] }) {
        val filled = linkedMapOf<String, Any?>()
        for (point in Struct.getprop(opdefs[op], "points", null) as? List<*> ?: listOf<Any?>()) {
          for (p in Struct.getpath(point, listOf("args", "params")) as? List<*> ?: listOf<Any?>()) {
            val name = Struct.getprop(p, "name", null)
            if (name is String) {
              filled[name] = "p1"
            }
          }
        }
        for (match in listOf(linkedMapOf<String, Any?>(), filled)) {
          val target = Target(m, op, match)
          try {
            call(client(feature = linkedMapOf<String, Any?>()).first, target)
            return target
          } catch (e: Throwable) {
            failures.add(e)
          }
        }
      }
    }
    failures.firstOrNull { it !is SdkError }?.let { throw it }
    assertTrue(failures.isNotEmpty() || entities.values.none { ent ->
      only.any { null != Struct.getprop(Struct.getprop(ent, "op", null), it, null) }
    }, "the search tried none of the operations this SDK declares")
    return null
  }

  @Test
  fun aGetIsSignedAsTheVendorExampleIs() {
    vendor()
    val (sdk, sent) = client()
    val res = direct(sdk, "GET")
    assertEquals(true, res["ok"], res["err"].toString())
    assertEquals(HEADER, sent[0].headers["authorization"])
    assertEquals(1 to 0, counts(sdk))
  }

  @Test
  fun aPostHashesItsBodyExactlyAsSent() {
    vendor()
    val (sdk, sent) = client()
    val res = direct(sdk, "POST", POSTED_BODY)
    assertEquals(true, res["ok"], res["err"].toString())
    assertEquals(POSTED_BODY, sent[0].body)
    assertEquals(POSTED_HEADER, sent[0].headers["authorization"])

    for (body in listOf<Any>(42, 2.5, true, false)) {
      val (each, seen) = client()
      val answer = direct(each, "POST", body)
      assertEquals(true, answer["ok"], answer["err"].toString())
      assertEquals(body.toString(), seen[0].body)
      verify(seen[0])
    }
  }

  @Test
  fun theSigningPrimitiveMeetsRfc4231TestCase2() {
    for ((digest, expected) in RFC4231_2) {
      val mac = HmacFeature.hmac(digest, RFC4231_KEY.toByteArray(Charsets.UTF_8),
        RFC4231_DATA.toByteArray(Charsets.UTF_8))
      assertEquals(expected, hex(mac), digest)
    }
  }

  @Test
  fun aRedirectOnTheSameOriginIsSignedAfreshForItsOwnPath() {
    scheme()
    serving({ ex ->
      if ("/first" == ex.requestURI.path) {
        ex.responseHeaders.set("location", "/second")
        ex.sendResponseHeaders(307, -1)
      } else {
        answerOk(ex)
      }
    }) { sdk, seen ->
      val res = sdk.direct(linkedMapOf("method" to "GET", "path" to "/first"))
      assertEquals(true, res["ok"], res["err"].toString())
      assertEquals(listOf("/first", "/second"), seen.map { URI(it.url).path })
      assertNotEquals(verify(seen[0]), verify(seen[1]))
      assertEquals(2 to 0, counts(sdk))
    }
  }

  @Test
  fun aRedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain() {
    scheme()
    val trail = java.util.Collections.synchronizedList(mutableListOf<String>())
    var back = ""
    listening({ ex ->
      trail.add("away " + ex.requestURI.path)
      ex.responseHeaders.set("location", if ("/second" == ex.requestURI.path) "/third" else back)
      ex.sendResponseHeaders(307, -1)
    }) { there, away ->
      listening({ ex ->
        trail.add("home " + ex.requestURI.path)
        if ("/first" == ex.requestURI.path) {
          ex.responseHeaders.set("location", "$there/second")
          ex.sendResponseHeaders(307, -1)
        } else {
          answerOk(ex)
        }
      }) { here, home ->
        back = "$here/fourth"
        val sdk = live(here)
        val res = sdk.direct(linkedMapOf("method" to "GET", "path" to "/first"))
        assertEquals(true, res["ok"], res["err"].toString())
        assertEquals(listOf("home /first", "away /second", "away /third", "home /fourth"), trail.toList())
        verify(home[0])
        for (req in listOf(away[0], away[1], home[1])) {
          assertFalse(req.headers.containsKey("authorization"), req.url + " carries a signature")
        }
        assertEquals(1 to 0, counts(sdk))
      }
    }
  }

  // A request to another origin goes bare: neither it nor a hop of it is
  // signed, and the credential it states goes as stated.
  @Test
  fun aBareRequestIsNeverSignedNorIsAHopOfIt() {
    scheme()
    listening({ ex ->
      if ("/hop" == ex.requestURI.path) {
        ex.responseHeaders.set("location", "/landed")
        ex.sendResponseHeaders(302, -1)
      } else {
        answerOk(ex)
      }
    }) { there, away ->
      serving({ answerOk(it) }) { sdk, home ->
        val ctx = sdk.getUtility().makeContext(linkedMapOf<String, Any?>("opname" to "load"),
          sdk.getRootCtx())
        val res = bareRequest(ctx, "$there/hop",
          linkedMapOf("headers" to linkedMapOf("Authorization" to "Token STATED")))
        assertEquals(200, (res as Map<*, *>)["status"])
        assertEquals(2, away.size)
        for (req in away) {
          assertEquals("Token STATED", req.headers["authorization"], req.url + " was signed")
        }
        assertEquals(0 to 0, counts(sdk))

        val own = sdk.direct(linkedMapOf("method" to "GET", "path" to "/own"))
        assertEquals(true, own["ok"], own["err"].toString())
        verify(home[0])
        assertEquals(1 to 0, counts(sdk))
      }
    }
  }

  // A hop to a server the request's point declares stays on the API's
  // origins, so it is signed again.
  @Test
  fun aHopToAServerThePointDeclaresIsSignedAgain() {
    scheme()
    listening({ answerOk(it) }) { there, away ->
      listening({ ex ->
        ex.responseHeaders.set("location", "$there/landed")
        ex.sendResponseHeaders(307, -1)
      }) { here, home ->
        val sdk = live(here)
        val point = linkedMapOf<String, Any?>("servers" to listOf(linkedMapOf("url" to "$there/api/2.0")))
        val ctx = sdk.getUtility().makeContext(linkedMapOf<String, Any?>("opname" to "load",
          "point" to point), sdk.getRootCtx())
        val res = ctx.utility!!.fetcher(ctx, "$here/up",
          linkedMapOf<String, Any?>("method" to "GET", "headers" to linkedMapOf<String, Any?>()))
        assertEquals(200, (res as Map<*, *>)["status"])
        assertEquals(1, away.size)
        val first = verify(home[0])
        val again = verify(away[0])
        assertNotEquals(first, again, "the hop to a declared server kept the first signature")
        assertEquals(2 to 0, counts(sdk))
      }
    }
  }

  // Once a chain leaves the API's origins no later hop is signed, one back on
  // the API included.
  @Test
  fun aHopAfterTheChainLeftTheApiIsNeverSigned() {
    scheme()
    var homebase = ""
    listening({ ex ->
      ex.responseHeaders.set("location", "$homebase/home")
      ex.sendResponseHeaders(307, -1)
    }) { there, away ->
      listening({ ex ->
        if ("/away-back" == ex.requestURI.path) {
          ex.responseHeaders.set("location", there.replace("127.0.0.1", "localhost") + "/back")
          ex.sendResponseHeaders(307, -1)
        } else {
          answerOk(ex)
        }
      }) { here, home ->
        homebase = here
        val sdk = live(here)
        val point = linkedMapOf<String, Any?>("servers" to listOf(linkedMapOf("url" to "$there/api/2.0")))
        val ctx = sdk.getUtility().makeContext(linkedMapOf<String, Any?>("opname" to "load",
          "point" to point), sdk.getRootCtx())
        val res = ctx.utility!!.fetcher(ctx, "$here/away-back",
          linkedMapOf<String, Any?>("method" to "GET", "headers" to linkedMapOf<String, Any?>()))
        assertEquals(200, (res as Map<*, *>)["status"])
        assertEquals(1 to 0, counts(sdk))
        val seen = home.map { "home " + URI(it.url).path + (if (null == it.headers["authorization"]) " -" else " signed") } +
          away.map { "away " + URI(it.url).path + (if (null == it.headers["authorization"]) " -" else " signed") }
        assertEquals(listOf("home /away-back signed", "home /home -", "away /back -"), seen)
      }
    }
  }

  // java.net.http adds no Content-Type of its own, so an untyped body is
  // signed and sent untyped.
  @Test
  fun anUntypedBodyIsSignedWithTheTypeItIsSentWith() {
    scheme()
    serving({ ex -> answerOk(ex) }) { sdk, seen ->
      signingAs(sdk, VENDOR_FORMAT + mapOf("sign" to
        listOf("", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", "")))
      // The request reaches the signer untyped, whatever this SDK's default headers say.
      val utility = sdk.getRootCtx().utility!!
      val signing: FetcherFn = utility.fetcher
      utility.fetcher = { ctx, url, fetchdef ->
        val def = LinkedHashMap(fetchdef)
        def["headers"] = LinkedHashMap((fetchdef["headers"] as Map<String, Any?>)
          .filterKeys { !"content-type".equals(it, ignoreCase = true) })
        signing(ctx, url, def)
      }
      val res = sdk.direct(linkedMapOf("method" to "POST", "path" to PATH, "body" to POSTED_BODY))
      assertEquals(true, res["ok"], res["err"].toString())
      assertEquals(POSTED_BODY, seen[0].body)
      assertNull(seen[0].headers["content-type"])
      val type = ""
      val (nonce, timestamp, response) = Regex("nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"")
        .find(seen[0].headers["authorization"].toString())!!.destructured
      val signed = "POST " + PATH + "\n" + type + "\n" + nonce + "\n" + timestamp
      assertEquals(hex(HmacFeature.hmac("sha256", SECRET.toByteArray(Charsets.UTF_8),
        signed.toByteArray(Charsets.UTF_8))), response)
    }
  }

  @Test
  fun aHexKeySignsAsTheBytesItSpells() {
    scheme()
    val headers = mutableListOf<Any?>()
    for ((secret, decode) in listOf(RFC4231_KEY to "utf8", "4a656665" to "hex")) {
      val (sdk, sent) = client(secret = secret)
      signingAs(sdk, VENDOR_FORMAT + mapOf("decode" to decode))
      val res = direct(sdk, "GET")
      assertEquals(true, res["ok"], res["err"].toString())
      assertEquals(1 to 0, counts(sdk), decode)
      verify(sent[0], RFC4231_KEY)
      headers.add(sent[0].headers["authorization"])
    }
    assertEquals(headers[0], headers[1])
  }

  @Test
  fun aRetryIsSignedAfreshWhereverHmacIsActivated() {
    scheme()
    need("retry")
    val retry = linkedMapOf<String, Any?>("name" to "retry", "active" to true,
      "delay" to linkedMapOf<String, Any?>("min" to 1), "jitter" to false)
    val hmac = linkedMapOf<String, Any?>("name" to "hmac", "active" to true)
    for (feature in listOf(mutableListOf<Any?>(hmac, retry), mutableListOf<Any?>(retry, hmac))) {
      val (sdk, sent) = client(feature = feature, statuses = listOf(503, 200), seam = mapOf("now" to NOW))
      val res = direct(sdk, "GET")
      assertEquals(true, res["ok"], res["err"].toString())
      assertEquals(2, sent.size)
      assertNotEquals(sent[0].headers[SIGNHEADER], sent[1].headers[SIGNHEADER], "one signature per attempt")
      if (VENDOR) {
        assertNotEquals(verify(sent[0]), verify(sent[1]))
      }
      assertEquals(2 to 0, counts(sdk))
    }
  }

  @Test
  fun aRetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh() {
    scheme()
    need("retry")
    need("idempotency")
    val write = usableOp(listOf("create", "update", "remove"))
    assumeTrue(null != write, "no write of this SDK completes against a plain 200")
    val (sdk, sent) = client(statuses = listOf(503, 200), seam = mapOf("now" to NOW), feature = mutableListOf<Any?>(
      linkedMapOf<String, Any?>("name" to "idempotency", "active" to true),
      linkedMapOf<String, Any?>("name" to "retry", "active" to true,
        "delay" to linkedMapOf<String, Any?>("min" to 1), "jitter" to false),
      linkedMapOf<String, Any?>("name" to "hmac", "active" to true),
    ))
    call(sdk, write!!)
    assertEquals(2, sent.size)
    val key = { req: Sent -> req.headers["Idempotency-Key"] }
    assertTrue(key(sent[0]) is String && key(sent[0]) == key(sent[1]), "one key for both")
    assertNotEquals(sent[0].headers[SIGNHEADER], sent[1].headers[SIGNHEADER], "one signature per attempt")
  }

  @Test
  fun aResponseServedFromTheCacheIsNeverSigned() {
    scheme()
    need("cache")
    val (sdk, sent) = client(feature = mutableListOf<Any?>(
      linkedMapOf<String, Any?>("name" to "cache", "active" to true, "ttl" to 10000),
      linkedMapOf<String, Any?>("name" to "hmac", "active" to true),
    ))
    direct(sdk, "GET")
    direct(sdk, "GET")
    assertEquals(1, sent.size)
    assertEquals(1 to 0, counts(sdk))
  }

  @Test
  fun aStreamBodyIsRefusedNamingItBeforeItIsSent() {
    scheme()
    assumeTrue(HASHES, "this SDK's hmac scheme does not hash the body")
    val (sdk, sent) = client()
    val res = direct(sdk, "POST", ByteArrayInputStream(byteArrayOf(1, 2, 3)))
    assertEquals(false, res["ok"])
    val err = res["err"] as SdkError
    assertEquals("hmac_body", err.code)
    assertTrue(err.message!!.contains("a stream body"), err.message)
    assertEquals(0, sent.size)
    assertEquals(0 to 1, counts(sdk))
  }

  @Test
  fun theTimeAndNonceOptionsAreReadInTestModeOnly() {
    scheme()
    val first = client()
    val second = client()
    direct(first.first, "GET")
    direct(second.first, "GET")
    assertEquals(first.second[0].headers[SIGNHEADER], second.second[0].headers[SIGNHEADER])

    val live = client(test = false)
    direct(live.first, "GET")
    assertNotEquals(first.second[0].headers[SIGNHEADER], live.second[0].headers[SIGNHEADER])
    assertFalse(live.second[0].headers[SIGNHEADER].toString().contains(NONCE))
  }

  @Test
  fun aTestClientWithoutItsCredentialsIsSentUnsigned() {
    scheme()
    val (sdk, sent) = client(apikey = "", secret = "")
    assertEquals(true, direct(sdk, "GET")["ok"])
    assertNull(sent[0].headers[SIGNHEADER])
    assertEquals(0 to 0, counts(sdk))
  }

  // Switched off by name: an empty map keeps a model default that turns it on.
  // Where the project requires the credential the client is refused; else it
  // sends the request unsigned, and the refusal names the feature.
  @Test
  fun aLiveClientOfTheSchemeWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired() {
    scheme()
    val off = linkedMapOf<String, Any?>("hmac" to linkedMapOf<String, Any?>("active" to false))
    if (REQUIRED) {
      val err = assertThrows(SdkError::class.java) { client(test = false, feature = off) }
      assertTrue(Regex("hmac_inactive|signs every request").containsMatchIn(err.code + " " + err.message),
        err.message)
      return
    }
    val (sdk, sent) = client(test = false, feature = off, statuses = listOf(401))
    val utility = sdk.getUtility()
    val point = linkedMapOf<String, Any?>("parts" to mutableListOf<Any?>(),
      "args" to linkedMapOf<String, Any?>("params" to mutableListOf<Any?>()), "params" to mutableListOf<Any?>(),
      "alias" to linkedMapOf<String, Any?>(), "transform" to linkedMapOf<String, Any?>())
    val ctx = utility.makeContext(linkedMapOf<String, Any?>("opname" to "list", "point" to point), sdk.getRootCtx())
    utility.makeSpec(ctx)
    utility.makeRequest(ctx)
    utility.makeResponse(ctx)
    assertEquals(1, sent.size)
    assertNull(sent[0].headers[SIGNHEADER])
    assertEquals(401, ctx.result?.status)
    val said = (ctx.result?.err as? SdkError)?.msg ?: ctx.result?.err?.toString() ?: ""
    assertTrue(Regex(": the hmac feature is not active$").containsMatchIn(said), said)
    println("hmac: a client without the feature constructed and its 401 named the feature")
  }

  @Test
  fun neitherACredentialNorASignatureReachesADiagnostic() {
    scheme()
    val canary = listOf("CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4")
    val forms = canary.flatMap { v ->
      listOf(v, Base64.getEncoder().encodeToString(v.toByteArray(Charsets.UTF_8)),
        java.net.URLEncoder.encode(v, "UTF-8"))
    }
    val records = mutableListOf<Any?>()
    val sink = java.util.function.Consumer<Any?> { rec -> synchronized(records) { records.add(rec) } }
    val feature = hmacOn()
    if (hasFeature("log")) {
      feature["log"] = linkedMapOf<String, Any?>("active" to true, "logger" to
        listOf("trace", "debug", "info", "warn", "error", "fatal").associateWith { sink }.toMutableMap())
    }
    if (hasFeature("debug")) {
      feature["debug"] = linkedMapOf<String, Any?>("active" to true, "trace" to true, "sink" to sink)
    }
    if (hasFeature("audit")) {
      feature["audit"] = linkedMapOf<String, Any?>("active" to true, "sink" to sink)
    }
    if (hasFeature("telemetry")) {
      feature["telemetry"] = linkedMapOf<String, Any?>("active" to true, "exporter" to sink)
    }

    // Each call is answered once with success and once with a failure.
    val op = usableOp()
    val (sdk, sent) = client(apikey = canary[0], secret = canary[1], feature = feature,
      statuses = listOf(200, 401, 200, 401))
    val results = mutableListOf<Any?>()
    for (target in if (null == op) listOf() else listOf(op, op)) {
      try {
        results.add(call(sdk, target))
      } catch (e: Throwable) {
        results.add(e)
      }
    }
    for (body in listOf(null, POSTED_BODY)) {
      val res = direct(sdk, if (null == body) "GET" else "POST", body)
      results.add(res)
      results.add(res["err"])
    }
    println("hmac: swept " + (if (null == op) 0 else 2) + " operation call(s), 2 direct call(s)")

    assertTrue(sent.isNotEmpty() && sent.all { it.headers[SIGNHEADER] is String })
    if (null != op && 1 < feature.size) {
      assertTrue(records.isNotEmpty(), "the diagnostics recorded the calls they are swept for")
    }
    // The context an error carries stays out of every serialiser, so it is not read here.
    fun text(v: Any?): String = when (v) {
      is SdkError -> v.toString() + " " + v.toJson() + " " + v.stackTraceToString()
      is Throwable -> v.toString() + " " + v.stackTraceToString()
      is Map<*, *> -> v.toString() + " " + v.values.joinToString(" ") { text(it) }
      else -> v.toString() + " " + (try { Struct.jsonify(v) } catch (e: RuntimeException) { "" })
    }
    val swept = (records + results + listOf(sdk)).joinToString("\n") { text(it) }
    for (value in forms + sent.map { it.headers[SIGNHEADER].toString() }) {
      assertFalse(swept.contains(value), "emitted: " + value)
    }
  }
}
