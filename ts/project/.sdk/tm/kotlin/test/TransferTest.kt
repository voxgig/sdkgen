package KOTLINPACKAGE.sdktest

// A file transfer at the transport: the test feature's byte store answering
// at the mock, the rule for a redirect to another origin, and the connect and
// idle limits, against listeners of their own.

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.URI
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.Supplier

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.BodyPlan
import KOTLINPACKAGE.utility.Transfer

@Suppress("UNCHECKED_CAST")
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class TransferTest {

  private val secret = "TRANSFER-SECRET-e4r5t6y7"
  private val capability = "CAPSIG-z9x8c7v6"

  private class Hop(val where: String, val method: String, val url: String,
    val headers: Map<String, List<String>>, val body: ByteArray)

  private val hops = mutableListOf<Hop>()
  private val release = CountDownLatch(1)

  private var api: HttpServer? = null
  private var other: HttpServer? = null
  private var limits: HttpServer? = null
  private var apibase = ""
  private var otherbase = ""
  private var limitbase = ""

  private fun map(vararg pairs: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (i in pairs.indices step 2) {
      out[pairs[i] as String] = pairs[i + 1]
    }
    return out
  }

  private fun send(ex: HttpExchange, status: Int, type: String?, body: ByteArray) {
    if (type != null) {
      ex.responseHeaders.set("content-type", type)
    }
    ex.sendResponseHeaders(status, if (body.isEmpty()) -1L else body.size.toLong())
    ex.responseBody.use { it.write(body) }
  }

  private fun hold() {
    release.await(30, TimeUnit.SECONDS)
  }

  private fun origin(where: String): HttpServer {
    val one = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    one.executor = Executors.newCachedThreadPool()
    one.createContext("/") { ex ->
      val body = ex.requestBody.readAllBytes()
      val path = ex.requestURI.path
      synchronized(hops) {
        hops.add(Hop(where, ex.requestMethod, ex.requestURI.toString(), LinkedHashMap(ex.requestHeaders), body))
      }
      if ("other" == where) {
        send(ex, 200, "application/octet-stream", "BYTES".toByteArray(Charsets.UTF_8))
        return@createContext
      }
      val location = when (path) {
        "/dl-out" -> "$otherbase/file?sig=$capability&x=1"
        "/dl-in" -> "/file"
        "/dl-odd" -> "https://my_bucket.example.test/file?sig=$capability"
        "/up-out" -> "$otherbase/up"
        "/up-in" -> "/up-landed"
        else -> null
      }
      if (location == null) {
        send(ex, 200, "application/octet-stream", "BYTES".toByteArray(Charsets.UTF_8))
        return@createContext
      }
      ex.responseHeaders.set("location", location)
      send(ex, if (path.startsWith("/dl")) 302 else 307, null, ByteArray(0))
    }
    one.start()
    return one
  }

  private fun stalls(): HttpServer {
    val one = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    one.executor = Executors.newCachedThreadPool()
    one.createContext("/") { ex ->
      when (val path = ex.requestURI.path) {
        "/silent", "/stall-upload" -> hold()
        "/late" -> {
          Thread.sleep(200)
          ex.responseHeaders.set("content-type", "application/octet-stream")
          ex.sendResponseHeaders(200, 8)
          ex.responseBody.use { it.write("xxxxxxxx".toByteArray(Charsets.UTF_8)) }
        }
        "/stall-headers", "/stall-body" -> {
          ex.responseHeaders.set("content-type", "application/octet-stream")
          ex.sendResponseHeaders(200, 0)
          val os = ex.responseBody
          if ("/stall-body" == path) {
            os.write("abc".toByteArray(Charsets.UTF_8))
          }
          os.flush()
          hold()
        }
        else -> {
          ex.responseHeaders.set("content-type", "application/octet-stream")
          ex.sendResponseHeaders(200, 0)
          ex.responseBody.use { os ->
            repeat(8) {
              os.write('x'.code)
              os.flush()
              Thread.sleep(80)
            }
          }
        }
      }
      ex.close()
    }
    one.start()
    return one
  }

  @BeforeAll
  fun listen() {
    api = origin("api")
    other = origin("other")
    limits = stalls()
    apibase = "http://127.0.0.1:" + api!!.address.port
    otherbase = "http://localhost:" + other!!.address.port
    limitbase = "http://127.0.0.1:" + limits!!.address.port
  }

  @AfterAll
  fun close() {
    release.countDown()
    for (one in listOf(api, other, limits)) {
      one?.stop(0)
    }
  }

  private fun wheres(): List<String> = synchronized(hops) {
    hops.map { it.where + " " + it.url.replace(Regex("\\?.*"), "") }
  }

  private fun clear() {
    synchronized(hops) { hops.clear() }
  }

  private fun client(binary: Map<String, Any?>?): ProjectNameSDK =
    clientWith(if (binary == null) map() else map("binary", binary))

  private fun clientWith(feature: Map<String, Any?>): ProjectNameSDK =
    ProjectNameSDK(RunnerSupport.atPath(map("base", apibase, "auth", mapOf("active" to false),
      "clean", map("values", listOf(secret)), "feature", feature)))

  // A call context: a raw response read as a stream, the caller's signal.
  private fun ctx(client: ProjectNameSDK, raw: Boolean, signal: Future<*>? = null): Context {
    val ctxmap = map("opname", "load", "ctrl", if (signal == null) map() else map("signal", signal))
    if (raw) {
      ctxmap["point"] = map("response", map("kind", "raw", "binary", true))
    }
    return client.getUtility().makeContext(ctxmap, client.getRootCtx())
  }

  private fun fetchdef(method: String, body: Any?, direction: String?): MutableMap<String, Any?> {
    val def = map("method", method, "headers", map("authorization", "Bearer $secret"))
    if (body != null) {
      def["body"] = body
    }
    if (direction != null) {
      def["transfer"] = map("direction", direction, "slot", "file")
    }
    return def
  }

  private fun fetch(ctx: Context, url: String, def: MutableMap<String, Any?>): Map<String, Any?> =
    ctx.utility!!.fetcher(ctx, url, def) as Map<String, Any?>

  private fun refused(run: () -> Unit): SdkError {
    try {
      run()
    } catch (err: SdkError) {
      return err
    }
    fail<Unit>("expected a refusal")
    throw IllegalStateException()
  }

  private fun read(body: Any?): ByteArray =
    if (body is InputStream) body.readAllBytes() else body.toString().toByteArray(Charsets.UTF_8)

  private fun bare() {
    synchronized(hops) {
      for (h in hops) {
        if ("other" == h.where) {
          assertFalse(h.headers.toString().contains(secret), "a credential reached another origin")
        }
      }
    }
  }

  private fun endless(pulled: AtomicInteger): InputStream = object : InputStream() {
    override fun read(): Int {
      pulled.incrementAndGet()
      return 'z'.code
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      pulled.incrementAndGet()
      java.util.Arrays.fill(buf, off, off + len, 'z'.code.toByte())
      return len
    }
  }

  // --- the byte store, at the mock transport ---------------------------------

  private val readPoint = map("parts", listOf("doc", "{id}", "file"), "select", map("\$action", "file"),
    "response", map("kind", "raw", "binary", true, "media", "text/plain"))
  private val writePoint = map("parts", listOf("doc", "{id}", "file"), "select", map("\$action", "file"),
    "body", map("kind", "raw", "binary", true))

  private inner class Store {
    val sdk = ProjectNameSDK.testSDK(map(
      "entity", map("doc", map("d1", map("id", "d1"))),
      "binary", map("doc", map("d1", map("file", map("data", "0123456789", "type", "text/plain"))))), null)

    fun call(opname: String, point: Map<String, Any?>, id: String, headers: MutableMap<String, Any?>,
      body: Any?): Map<String, Any?> {
      val ctx = sdk.getUtility().makeContext(map("opname", opname, "reqmatch", map("id", id),
        "point", point), sdk.getRootCtx())
      ctx.op = Operation(map("entity", "doc", "name", opname))
      val def = map("method", if ("load" == opname) "GET" else "PUT", "headers", headers)
      if (body != null) {
        def["body"] = body
      }
      return ctx.utility!!.fetcher(ctx, "http://mock/doc/$id/file", def) as Map<String, Any?>
    }

    fun get(vararg headers: Any?): Map<String, Any?> = call("load", readPoint, "d1", map(*headers), null)

    fun put(body: Any?, vararg headers: Any?): Map<String, Any?> =
      call("update", writePoint, "d1", map(*headers), body)
  }

  private fun status(res: Map<String, Any?>): Int = (res["status"] as Number).toInt()

  private fun header(res: Map<String, Any?>, name: String): Any? = (res["headers"] as Map<String, Any?>)[name]

  private fun text(res: Map<String, Any?>): String = String(read(res["body"]), Charsets.ISO_8859_1)

  private fun digest(bytes: ByteArray): String = "sha-256=:" +
    Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes)) + ":"

  @Test
  fun theStoreAnswersReadsByRangeAndValidator() {
    val store = Store()
    val whole = store.get()
    assertEquals(200, status(whole))
    assertEquals("0123456789", text(whole))
    assertEquals("10", header(whole, "content-length"))
    assertEquals("bytes", header(whole, "accept-ranges"))
    assertEquals("text/plain", header(whole, "content-type"))
    val etag = header(whole, "etag") as String
    assertTrue(Regex("^\"[0-9a-f]{32}\"$").matches(etag), etag)
    assertEquals(digest("0123456789".toByteArray(Charsets.UTF_8)), header(whole, "repr-digest"))

    val ranges = listOf(
      listOf("bytes=2-4", "234", "bytes 2-4/10"), listOf("bytes=7-", "789", "bytes 7-9/10"),
      listOf("bytes=-3", "789", "bytes 7-9/10"), listOf("bytes=8-20", "89", "bytes 8-9/10"),
      listOf("bytes=-20", "0123456789", "bytes 0-9/10"))
    for ((asked, body, range) in ranges) {
      val res = store.get("range", asked)
      assertEquals(206, status(res), asked)
      assertEquals(body, text(res), asked)
      assertEquals(range, header(res, "content-range"), asked)
      assertEquals(body.length.toString(), header(res, "content-length"), asked)
    }
    for (unsatisfiable in listOf("bytes=10-", "bytes=-0")) {
      val res = store.get("range", unsatisfiable)
      assertEquals(416, status(res), unsatisfiable)
      assertEquals("bytes */10", header(res, "content-range"))
    }
    for (ignored in listOf("bytes=4-2", "bytes=0-1,4-5")) {
      val res = store.get("range", ignored)
      assertEquals(200, status(res), ignored)
      assertEquals("0123456789", text(res))
    }

    for (match in listOf(etag, "\"other\", W/$etag")) {
      val res = store.get("if-none-match", match)
      assertEquals(304, status(res), match)
      assertEquals(etag, header(res, "etag"))
    }
    assertEquals(200, status(store.get("if-none-match", "\"other\"")))
    assertEquals(412, status(store.get("if-match", "\"other\"")))
    assertEquals(200, status(store.get("if-match", etag)))
    assertEquals(412, status(store.get("if-match", "W/$etag")))
    assertEquals("0123456789", text(store.get("range", "bytes=0-0", "if-range", "\"other\"")))
    assertEquals(206, status(store.get("range", "bytes=0-0", "if-range", etag)))
  }

  @Test
  fun theStoreChecksWritesAndKeepsWhatTheyCarry() {
    val store = Store()
    val etag = header(store.get(), "etag") as String
    assertEquals(412, status(store.put(byteArrayOf(1), "if-match", "\"other\"")))
    assertEquals(412, status(store.put(byteArrayOf(1), "if-none-match", "*")))
    assertEquals(400, status(store.put(byteArrayOf(1), "repr-digest", "sha-256=:AAAA:")))

    val written = store.put(byteArrayOf(0, 0xff.toByte(), 1), "content-type", "image/png", "if-match", etag)
    assertEquals(200, status(written))
    val got = store.get()
    assertArrayEquals(byteArrayOf(0, 0xff.toByte(), 1), read(got["body"]))
    assertEquals("image/png", header(got, "content-type"))
    assertFalse(etag == header(got, "etag"), "the version did not change")

    val abc = "abc".toByteArray(Charsets.UTF_8)
    assertEquals(200, status(store.put(ByteArrayInputStream(abc), "repr-digest", digest(abc))))
    assertEquals("abc", text(store.get()))

    val slots = callSlots(store.sdk)
    val one = ((slots["doc"] as Map<String, Any?>)["d1"] as Map<String, Any?>)["file"] as Map<String, Any?>
    assertEquals(listOf("etag", "size", "type"), one.keys.sorted())
    assertFalse(slots.toString().contains("abc"), "the debug view copied")
  }

  @Test
  fun theStoreAnswersMissingSlotsAndRecordsWith404() {
    val store = Store()
    assertEquals(200, status(store.put("x".toByteArray(Charsets.UTF_8))))
    val art = map("parts", listOf("doc", "{id}", "art"), "select", map("\$action", "art"),
      "response", map("kind", "raw", "binary", true))
    assertEquals(404, status(store.call("load", art, "d1", map(), null)))
    assertEquals(404, status(store.call("load", art, "d1", map("if-match", "*"), null)))
    assertEquals(404, status(store.call("update", writePoint, "missing", map(), byteArrayOf(1))))
  }

  @Test
  fun aRecordCreatedWhereNothingWasSeededIsKept() {
    val sdk = ProjectNameSDK.testSDK(null, null)
    val made = sdk.getUtility().makeContext(map("opname", "create", "reqdata", map("title", "kept")),
      sdk.getRootCtx())
    made.op = Operation(map("entity", "note", "name", "create"))
    val res = made.utility!!.fetcher(made, "http://mock/note", map("method", "POST", "headers", map()))
      as Map<String, Any?>
    assertEquals(200, status(res))
    val idm = Regex("\"id\"\\s*:\\s*\"([^\"]+)\"").find(json(res))
    assertNotNull(idm, "the created record has no id: " + json(res))
    val id = idm!!.groupValues[1]

    val load = sdk.getUtility().makeContext(map("opname", "load", "reqmatch", map("id", id)),
      sdk.getRootCtx())
    load.op = Operation(map("entity", "note", "name", "load"))
    val got = load.utility!!.fetcher(load, "http://mock/note/$id", map("method", "GET", "headers", map()))
      as Map<String, Any?>
    assertEquals(200, status(got))
    assertTrue(Regex("(?s).*\"title\"\\s*:\\s*\"kept\".*").matches(json(got)), json(got))
  }

  private fun json(res: Map<String, Any?>): String =
    KOTLINPACKAGE.utility.struct.Struct.jsonify((res["json"] as Supplier<Any?>).get())

  private fun callSlots(sdk: ProjectNameSDK): Map<String, Any?> {
    val f = sdk.features.first { "test" == it.name }
    return f.javaClass.getMethod("slots").invoke(f) as Map<String, Any?>
  }

  // --- other origins ---------------------------------------------------------

  @Test
  fun aDownloadFollowsToAnotherOriginBareAndItsLocationIsASecret() {
    clear()
    val client = client(null)
    val ctx = ctx(client, true)
    val res = fetch(ctx, "$apibase/dl-out", fetchdef("GET", null, "read"))
    assertEquals(200, status(res))
    assertEquals("BYTES", String(read(res["body"]), Charsets.UTF_8))
    assertEquals(listOf("api /dl-out", "other /file"), wheres())
    bare()
    val masked = client.getUtility().clean(ctx, "at $otherbase/file?sig=$capability&x=1")
    assertFalse(masked.toString().contains(capability), masked.toString())
  }

  // java.net.URI reads no host of such a name, and its client takes no such URI.
  @Test
  fun aHostThatTheClientDoesNotReachIsRefusedWithoutItsUrl() {
    for (binary in listOf(map(), map("hosts", listOf("my_bucket.example.test")), map("hosts", listOf("null")))) {
      clear()
      val client = client(binary)
      val ctx = ctx(client, true)
      val err = refused { fetch(ctx, "$apibase/dl-odd", fetchdef("GET", null, "read")) }
      assertEquals("binary_redirect_refused", err.code)
      assertTrue(err.message.contains("its host is one that Java's HTTP client does not reach"), err.message)
      assertEquals(listOf("api /dl-odd"), wheres())
      val masked = client.getUtility().clean(ctx, "at sig=$capability")
      assertFalse(masked.toString().contains(capability), "its URL is no secret of the call")
    }
  }

  @Test
  fun aRequestThatIsNoTransferIsFollowedAsBeforeAndRegistersNothing() {
    clear()
    val client = client(null)
    val ctx = ctx(client, true)
    assertEquals(200, status(fetch(ctx, "$apibase/dl-out", fetchdef("GET", null, null))))
    val plain = client.getUtility().clean(ctx, "at $capability")
    assertTrue(plain.toString().contains(capability), "a plain request registered it")
    assertEquals(307, status(fetch(ctx(client, false), "$apibase/up-out",
      fetchdef("PUT", "UP".toByteArray(Charsets.UTF_8), null))))
  }

  // With retry on, where this SDK carries it: it repeats no refusal.
  @Test
  fun anUploadNeverFollowsToAnotherOrigin() {
    val carried = Config.sharedConfig()["feature"] as? Map<*, *>
    val client = clientWith(if (null == carried?.get("retry")) map()
      else map("retry", map("active", true, "delay", map("min", 1))))
    val defs = listOf(
      fetchdef("PUT", "UP".toByteArray(Charsets.UTF_8), "write"),
      fetchdef("PUT", ByteArrayInputStream(byteArrayOf(1, 2)), "write"),
      fetchdef("PUT", "UP".toByteArray(Charsets.UTF_8), "read"))
    for (def in defs) {
      clear()
      val err = refused { fetch(ctx(client, false), "$apibase/up-out", def) }
      assertEquals("binary_redirect_refused", err.code)
      assertTrue(err.message.contains("an upload never follows"), err.message)
      assertEquals(listOf("api /up-out"), wheres())
    }
  }

  @Test
  fun anUploadFollowsToAHostTheOptionNames() {
    clear()
    val client = client(map("hosts", listOf("localhost")))
    val res = fetch(ctx(client, false), "$apibase/up-out", fetchdef("PUT", "UP".toByteArray(Charsets.UTF_8), "write"))
    assertEquals(200, status(res))
    assertEquals(listOf("api /up-out", "other /up"), wheres())
    synchronized(hops) {
      assertEquals("UP", String(hops[1].body, Charsets.UTF_8))
    }
    bare()
  }

  @Test
  fun aStreamIsSentAgainOnlyFromItsReopen() {
    clear()
    val client = client(null)
    val err = refused {
      fetch(ctx(client, false), "$apibase/up-in",
        fetchdef("PUT", ByteArrayInputStream("ONE".toByteArray(Charsets.UTF_8)), "write"))
    }
    assertEquals("binary_redirect_refused", err.code)
    assertTrue(err.message.contains("cannot be sent again"), err.message)
    assertEquals(1, wheres().size)

    clear()
    val reopened = AtomicInteger()
    val def = fetchdef("PUT", ByteArrayInputStream("ONE".toByteArray(Charsets.UTF_8)), "write")
    def["reopen"] = {
      reopened.incrementAndGet()
      ByteArrayInputStream("ONE".toByteArray(Charsets.UTF_8))
    }
    assertEquals(200, status(fetch(ctx(client, false), "$apibase/up-in", def)))
    assertEquals(1, reopened.get())
    assertEquals(listOf("api /up-in", "api /up-landed"), wheres())
    synchronized(hops) {
      for (h in hops) {
        assertEquals("ONE", String(h.body, Charsets.UTF_8))
        assertTrue(h.headers.toString().contains(secret), "the same origin lost it")
      }
    }
  }

  @Test
  fun aDownloadToAHostTheOptionDoesNotNameIsRefused() {
    clear()
    val client = client(map("hosts", listOf("cdn.example.com")))
    val err = refused { fetch(ctx(client, true), "$apibase/dl-out", fetchdef("GET", null, "read")) }
    assertEquals("binary_redirect_refused", err.code)
    assertFalse(err.message.contains(capability), err.message)
    assertEquals(listOf("api /dl-out"), wheres())
  }

  private fun hop(hosts: List<String>?, from: String, to: String, upload: Boolean): String? {
    val client = client(if (hosts == null) null else map("hosts", hosts))
    return Transfer.hopRefusal(client.getRootCtx(), map("direction", if (upload) "write" else "read"),
      map(), URI.create(from), URI.create(to))
  }

  @Test
  fun theHopRule() {
    assertNull(hop(null, "https://a.example/f", "https://b.example/f", false))
    assertNotNull(hop(null, "https://a.example/f", "http://b.example/f", false))
    assertNotNull(hop(null, "https://a.example/f", "http://a.example/f", false))
    assertNotNull(hop(null, "https://127.0.0.1/f", "http://localhost/f", false))
    assertNotNull(hop(null, "http://a.example/f", "http://b.example/f", false))
    assertNotNull(hop(null, "https://a.example/f", "ftp://b.example/f", false))
    assertNull(hop(null, "http://127.0.0.1:1/f", "http://localhost:2/f", false))
    assertNull(hop(listOf("b.example"), "http://a.example/f", "http://b.example/f", false))
    assertNotNull(hop(listOf("b.example"), "https://a.example/f", "http://b.example/f", false))
    assertNotNull(hop(null, "https://a.example/f", "https://b.example/f", true))
  }

  // An empty idempotency header names the default, as the idempotency feature reads it.
  @Test
  fun aKeyedWriteIsKnownByTheDefaultHeaderWhereTheOptionIsEmpty() {
    val client = ProjectNameSDK(RunnerSupport.atPath(map("base", apibase,
      "auth", mapOf("active" to false), "feature", map("idempotency", map("header", "")))))
    assertTrue(Transfer.idempotent(client.getRootCtx(),
      map("method", "POST", "headers", map("Idempotency-Key", "k1"))))
    assertFalse(Transfer.idempotent(client.getRootCtx(), map("method", "POST", "headers", map())))
  }

  // --- connect and idle limits -----------------------------------------------

  private fun timesOut(kind: String, ms: Long, run: () -> Unit) {
    val start = System.nanoTime()
    val err = refused(run)
    assertEquals("timeout", err.code, err.message)
    assertEquals(map("kind", kind, "ms", ms), err.timeout)
    assertTrue(System.nanoTime() - start < 5_000_000_000L, "the limit was not prompt")
  }

  @Test
  fun aDownloadThatNeverStartsFailsItsConnectLimit() {
    val client = clientWith(map("binary", map("connect", 60), "retry", map("active", false)))
    timesOut("connect", 60) { fetch(ctx(client, true), "$limitbase/silent", fetchdef("GET", null, "read")) }
  }

  // The runs at once, each on a thread of its own; the first failure is the case's.
  private fun together(runs: List<() -> Unit>) {
    val pool = Executors.newFixedThreadPool(runs.size)
    try {
      val all = runs.map { run -> pool.submit(java.util.concurrent.Callable { run() }) }
      for (one in all) {
        try {
          one.get()
        } catch (err: java.util.concurrent.ExecutionException) {
          throw err.cause ?: err
        }
      }
    } finally {
      pool.shutdownNow()
    }
  }

  @Test
  fun aBodyThatStallsFailsItsIdleLimit() {
    together(listOf("/stall-headers", "/stall-body").map { path ->
      {
        val client = client(map("idle", 1000))
        val res = fetch(ctx(client, true), limitbase + path, fetchdef("GET", null, "read"))
        assertEquals(200, status(res), path)
        timesOut("idle", 1000) { read(res["body"]) }
      }
    })
  }

  // With retry off: another attempt would find the stream spent.
  @Test
  fun anUploadTheServerDoesNotReadFailsItsIdleLimit() {
    val client = clientWith(map("binary", map("idle", 100), "retry", map("active", false)))
    val pulled = AtomicInteger()
    timesOut("idle", 100) {
      fetch(ctx(client, false), "$limitbase/stall-upload", fetchdef("PUT", endless(pulled), "write"))
    }
  }

  @Test
  fun aCancelledUploadStopsItsBodyPromptly() {
    val client = client(map("idle", 5000, "connect", 5000))
    val cancelled = CompletableFuture<Any?>()
    val pulled = AtomicInteger()
    Executors.newSingleThreadScheduledExecutor().schedule({ cancelled.cancel(true) }, 150,
      TimeUnit.MILLISECONDS)
    val start = System.nanoTime()
    val err = refused {
      fetch(ctx(client, false, cancelled), "$limitbase/stall-upload", fetchdef("PUT", endless(pulled), "write"))
    }
    assertEquals("request_aborted", err.code, err.message)
    assertTrue(System.nanoTime() - start < 2_000_000_000L, "the cancellation was not prompt")
    val seen = pulled.get()
    Thread.sleep(100)
    assertEquals(seen, pulled.get(), "the body was read on after the cancellation")
  }

  @Test
  fun aTrickleThatKeepsMovingPasses() {
    val client = client(map("idle", 1500))
    val res = fetch(ctx(client, true), "$limitbase/trickle", fetchdef("GET", null, "read"))
    assertEquals("xxxxxxxx", String(read(res["body"]), Charsets.UTF_8))
  }

  @Test
  fun aByteThatGoesAfterTheAnswerBeginsNoLimit() {
    var sent: InputStream? = null
    val res = Transfer.timed(ctx(client(map("idle", 100)), true),
      fetchdef("PUT", ByteArrayInputStream(ByteArray(9)), "write")) { def ->
      sent = def["body"] as InputStream
      map("status", 200, "body", ByteArrayInputStream(ByteArray(4)))
    } as Map<*, *>
    assertEquals(0, sent!!.read())
    Thread.sleep(400)
    assertEquals(4, read(res["body"]).size)
  }

  // The timeout feature's deadline is replaced by the limits on a transfer,
  // and still bounds a record request.
  @Test
  fun theTimeoutFeatureLeavesATransferToItsLimits() {
    // The constructor refuses a feature the SDK was generated without.
    val generated = Config.sharedConfig()["feature"] as? Map<*, *>
    Assumptions.assumeTrue(generated?.containsKey("timeout") == true,
      "the timeout feature is not in this SDK")
    val client = ProjectNameSDK(RunnerSupport.atPath(map("base", apibase, "auth", mapOf("active" to false), "feature", map(
      "timeout", map("active", true, "ms", 50), "binary", map("idle", 1500)))))
    val res = fetch(ctx(client, true), "$limitbase/trickle", fetchdef("GET", null, "read"))
    assertEquals("xxxxxxxx", String(read(res["body"]), Charsets.UTF_8))

    val late = fetch(ctx(client, true), "$limitbase/late", fetchdef("GET", null, "read"))
    assertEquals("xxxxxxxx", String(read(late["body"]), Charsets.UTF_8))

    val stalled = fetch(ctx(client, true), "$limitbase/stall-body", fetchdef("GET", null, "read"))
    timesOut("idle", 1500) { read(stalled["body"]) }

    val plain = try {
      fetch(ctx(client, false), "$limitbase/silent", fetchdef("GET", null, null))
      null
    } catch (err: RuntimeException) {
      err
    }
    assertNotNull(plain, "a record request outlived the deadline")
    assertTrue(plain is SdkError && "timeout" == plain.code, plain.toString())
    assertNull((plain as SdkError).timeout, "the feature's own timeout carries no kind")
  }

  @Test
  fun aRecordRequestIsNotATransfer() {
    val client = client(map("connect", 1, "idle", 1))
    val res = fetch(ctx(client, false), "$limitbase/trickle", fetchdef("GET", null, null))
    assertEquals("xxxxxxxx", String(read(res["body"]), Charsets.UTF_8))
  }

  // --- faults inside a body: the one shape netsim and the test feature share ---

  private fun bodied(status: Int, chunk: Int): MutableMap<String, Any?> {
    val all = "abcdefghij".toByteArray(Charsets.UTF_8)
    val two = object : InputStream() {
      private var at = 0

      override fun read(): Int = if (at < all.size) all[at++].toInt() and 0xff else -1

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        if (all.size <= at) return -1
        val n = minOf(minOf(len, chunk), all.size - at)
        System.arraycopy(all, at, buf, off, n)
        at += n
        return n
      }
    }
    return map("status", status, "statusText", "OK", "headers", map(), "body", two)
  }

  // What a faulted body reads, and the code it fails with, if any.
  private fun drained(answer: Any?): Pair<String, String?> {
    val input = (answer as Map<String, Any?>)["body"] as InputStream
    val got = java.io.ByteArrayOutputStream()
    val buf = ByteArray(64)
    try {
      var n = input.read(buf)
      while (0 <= n) {
        got.write(buf, 0, n)
        n = input.read(buf)
      }
    } catch (e: SdkError) {
      return got.toString(Charsets.ISO_8859_1) to e.code
    } catch (e: IOException) {
      return got.toString(Charsets.ISO_8859_1) to "io"
    }
    return got.toString(Charsets.ISO_8859_1) to null
  }

  private fun faulted(faults: Transfer.Faults, ctx: Context, answer: Any?): Any? =
    faults.apply(ctx, answer, fetchdef("GET", null, "read"))

  @Test
  fun aBodyWhoseRequestHasEndedOpensItsSourceNoMore() {
    val opened = AtomicInteger()
    val source = object : BinarySourceBase("bytes", null, null) {
      override val size = 4L

      override val replayable = true

      override fun openAt(ctx: Context?, offset: Long): InputStream {
        opened.incrementAndGet()
        return ByteArrayInputStream(ByteArray(4))
      }
    }
    val plan = BodyPlan(listOf(source), null)
    val body = plan.open(null)
    plan.release()
    assertThrows(IOException::class.java) { body.read(ByteArray(4), 0, 4) }
    assertEquals(0, opened.get())
  }

  @Test
  fun aBodyCutFailsAfterItsBytesOnce() {
    val ctx = ctx(client(null), true)
    val faults = Transfer.bodyFaults(map("cut", map("after", 4, "times", 1))) { }
    assertEquals("abcd" to "netsim_cut", drained(faulted(faults, ctx, bodied(200, 5))))
    assertEquals("abcdefghij" to null, drained(faulted(faults, ctx, bodied(200, 5))))
  }

  @Test
  fun aCorruptByteIsFlippedForItsTimes() {
    val ctx = ctx(client(null), true)
    val faults = Transfer.bodyFaults(map("corrupt", map("at", 6, "times", 2))) { }
    val flipped = "abcdef" + ('g'.code xor 0xff).toChar() + "hij"
    assertEquals(flipped, drained(faulted(faults, ctx, bodied(200, 5))).first)
    assertEquals(flipped, drained(faulted(faults, ctx, bodied(200, 5))).first)
    assertEquals("abcdefghij", drained(faulted(faults, ctx, bodied(200, 5))).first)
  }

  @Test
  fun aStallWaitsThroughTheInjectedSleep() {
    val ctx = ctx(client(null), true)
    val slept = mutableListOf<Int>()
    val faults = Transfer.bodyFaults(map("stall", map("after", 3, "ms", 250))) { slept.add(it) }
    assertEquals("abcdefghij" to null, drained(faulted(faults, ctx, bodied(200, 5))))
    assertEquals(listOf(250), slept)
  }

  @Test
  fun aBodyFaultLeavesAnErrorAnswerAndABodilessOneAlone() {
    val ctx = ctx(client(null), true)
    val faults = Transfer.bodyFaults(map("cut", map("after", 1, "times", -1))) { }
    assertEquals("abcdefghij" to null, drained(faulted(faults, ctx, bodied(404, 5))))
    val bare = map("status", 200, "statusText", "OK", "headers", map())
    assertEquals(bare, faulted(faults, ctx, bare))
    val plain = bodied(200, 5)
    assertSame(plain, faults.apply(ctx, plain, map("method", "GET", "headers", map())),
      "a body fault reached a request that is not a transfer")
    assertEquals("a" to "netsim_cut", drained(faulted(faults, ctx, bodied(200, 5))))
  }
}
