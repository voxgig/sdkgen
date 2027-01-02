package KOTLINPACKAGE.sdktest

// What two reviews found a server, a path or a caller could do to a file
// transfer, each as a case: the hardening block on a scripted system.fetch
// and the file plugins, the transport block on listeners of its own. Run by
// BinaryTest, which prints each block's counted line.

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.SequenceInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLEncoder
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributes
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.BiFunction
import java.util.stream.Stream
import java.util.zip.GZIPOutputStream

import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.opentest4j.TestAbortedException

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.ResultBody
import KOTLINPACKAGE.utility.struct.Struct

private val FILE = ("FILE-" + "x".repeat(995)).toByteArray(Charsets.UTF_8)
private val WHY = "{\"why\":\"held\"}".toByteArray(Charsets.UTF_8)

private const val BIG = 1048576
private const val CUT = 200000

private val WHOLE = ByteArray(BIG) { i -> ((i * 13 + 5) and 255).toByte() }

internal typealias Reply = (String, MutableMap<String, Any?>, Int) -> Any?

@Suppress("UNCHECKED_CAST")
internal class BinaryHardening(private val t: BinaryTest) {

  // Cases run and failed, per block.
  val hard = IntArray(2)
  val wire = IntArray(2)

  private val open = java.util.Collections.synchronizedList(mutableListOf<AutoCloseable>())

  // The first byte each request to the early listener asked for, "" for none.
  private val asked = java.util.Collections.synchronizedList(mutableListOf<String>())

  fun counted(cases: List<BinaryTest.Case>, tally: IntArray): Stream<DynamicTest> =
    cases.stream().map { kase ->
      DynamicTest.dynamicTest(kase.name) {
        tally[0]++
        try {
          kase.run()
        } catch (skip: TestAbortedException) {
          tally[0]--
          throw skip
        } catch (err: Throwable) {
          tally[1]++
          throw err
        }
      }
    }

  fun close() {
    synchronized(open) {
      for (one in open) {
        try {
          one.close()
        } catch (e: Exception) {
          // Closed as far as it can be.
        }
      }
      open.clear()
    }
  }

  // A system.fetch that answers each request from a script, reads the whole
  // body it is sent, and keeps each call.
  class Scripted(reply: Reply) {
    val urls: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf())
    val defs: MutableList<MutableMap<String, Any?>> =
      java.util.Collections.synchronizedList(mutableListOf())
    val sizes: MutableList<Int> = java.util.Collections.synchronizedList(mutableListOf())
    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, def ->
      val size = drain(def["body"])
      urls.add(url)
      defs.add(def)
      sizes.add(size)
      reply(url, def, urls.size)
    }

    fun calls(): Int = urls.size
  }

  // A body that counts what its reader pulls, and whether it was closed.
  class Counted(private val chunks: Int, private val size: Int) : InputStream() {
    val pulls = AtomicInteger()
    val closed = AtomicBoolean()
    val closes = AtomicInteger()

    override fun read(): Int {
      val one = ByteArray(1)
      val n = read(one, 0, 1)
      return if (n < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      if (closed.get()) throw IOException("closed")
      if (0 == len) return 0
      val pull = pulls.incrementAndGet()
      if (chunks < pull) return -1
      val n = minOf(len, size)
      buf.fill(pull.toByte(), off, off + n)
      return n
    }

    override fun close() {
      closed.set(true)
      closes.incrementAndGet()
    }
  }

  private fun media(slot: BinaryTest.Slot): String =
    t.sub(slot.point, "response")["media"]?.toString() ?: "application/octet-stream"

  internal fun typed(slot: BinaryTest.Slot, vararg extra: Any?): MutableMap<String, Any?> {
    val out = map("content-type", media(slot))
    out.putAll(map(*extra))
    return out
  }

  internal fun at(base: String, opts: Map<String, Any?>, sdkopts: Map<String, Any?>): ProjectNameSDK {
    val binary = LinkedHashMap(opts)
    binary["active"] = true
    val options = linkedMapOf<String, Any?>("auth" to mapOf("active" to false))
    options.putAll(sdkopts)
    options["base"] = base
    val features = linkedMapOf<String, Any?>()
    (sdkopts["feature"] as? Map<String, Any?>)?.let { features.putAll(it) }
    features["binary"] = binary
    options["feature"] = features
    return ProjectNameSDK(RunnerSupport.atPath(options))
  }

  internal fun via(s: Scripted, opts: Map<String, Any?> = mapOf()): ProjectNameSDK =
    at("http://api.test", opts, map("system", map("fetch", s.fetch)))

  // A supplied fetch that answers when the transfer timer interrupts it, or
  // 150 ms on, deaf to the interrupt.
  private fun hold(woken: Boolean) {
    val end = System.nanoTime() + (if (woken) 5000L else 150L) * 1_000_000L
    while (System.nanoTime() < end) {
      try {
        Thread.sleep(maxOf(1L, (end - System.nanoTime()) / 1_000_000L))
      } catch (e: InterruptedException) {
        if (woken) {
          return
        }
      }
    }
  }

  private fun settle(until: () -> Boolean) {
    var i = 0
    while (i < 200 && !until()) {
      Thread.sleep(5)
      i++
    }
  }

  private fun text(err: SdkError): String {
    val trace = java.io.StringWriter()
    err.printStackTrace(java.io.PrintWriter(trace))
    return err.message + Struct.jsonify(err.toMap()) + trace
  }

  private fun errname(err: SdkError): String = err.message + Struct.jsonify(err.toMap())

  private fun readAll(input: InputStream): ByteArray = input.use { it.readAllBytes() }

  // A FIFO, where the platform makes one it sees as one.
  private fun mkfifo(path: Path): Boolean = try {
    val made = ProcessBuilder("mkfifo", path.toString()).redirectErrorStream(true).start()
    made.waitFor(5, TimeUnit.SECONDS) && 0 == made.exitValue() &&
      Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS).isOther
  } catch (e: Exception) {
    false
  }

  // Whether this file system holds a name in this directory.
  private fun holds(dir: Path, name: String): Boolean = try {
    Files.delete(Files.createFile(dir.resolve(name)))
    true
  } catch (e: Exception) {
    false
  }

  private fun encoded(name: String): String =
    URLEncoder.encode(name, Charsets.UTF_8).replace("+", "%20")

  private fun entityCall(slot: BinaryTest.Slot, sdk: ProjectNameSDK, data: MutableMap<String, Any?>): Any? {
    val ent = slot.accessor.invoke(sdk, *arrayOf<Any?>(null)) as SdkEntity
    return t.call(ent, slot.op, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null)
  }

  private fun select(slot: BinaryTest.Slot): MutableMap<String, Any?> =
    t.sub(slot.point, "select")["\$action"]?.let { map("\$action", it) } ?: linkedMapOf()

  // A feature this SDK was generated with, as a client asked for it holds it.
  private fun featured(name: String): Boolean = try {
    at("http://api.test", mapOf(), map("feature", map(name, map("active", true))))
      .features.any { name == it.name }
  } catch (e: RuntimeException) {
    false
  }

  private fun prop(target: Any?, name: String): Any? =
    target!!.javaClass.getMethod("get" + name.replaceFirstChar { it.uppercase() }).invoke(target)

  // A local listener that sends a file's headers and part of it, then holds.
  private fun stallBase(media: String): String {
    val release = CountDownLatch(1)
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.executor = Executors.newCachedThreadPool()
    server.createContext("/") { ex ->
      ex.requestBody.readAllBytes()
      ex.responseHeaders.set("content-type", media)
      ex.sendResponseHeaders(200, 70000)
      val os = ex.responseBody
      os.write(ByteArray(1000))
      os.flush()
      try {
        release.await(30, TimeUnit.SECONDS)
      } catch (e: InterruptedException) {
        Thread.currentThread().interrupt()
      }
      ex.close()
    }
    server.start()
    open.add(AutoCloseable {
      release.countDown()
      server.stop(0)
    })
    return "http://127.0.0.1:" + server.address.port
  }

  private fun throwing(): (Map<String, Any?>) -> Unit = { throw IllegalStateException("CALLER-CALLBACK") }

  fun hardening(): List<BinaryTest.Case> {
    val found = t.slots()
    val read = found["read"]!!.firstOrNull()
    val write = found["write"]!!.firstOrNull { w ->
      found["read"]!!.any { r -> r.entity == w.entity && r.slot == w.slot }
    } ?: found["write"]!!.firstOrNull()
    val multi = found["multipart"]!!.firstOrNull()
    val out = mutableListOf<BinaryTest.Case>()
    val add = { name: String, run: () -> Unit -> out.add(BinaryTest.Case(name, run)) }

    if (read != null) {
      add("H1: a 204, a 300 and a redirect past the hop limit are their status errors") {
        for (row in listOf(204 to null, 300 to "CHOICES")) {
          val s = Scripted { _, _, _ -> answer(row.first, typed(read), row.second) }
          val err = t.refused { t.H(via(s), read).bytes() }
          assertEquals("request_status", err.code, row.first.toString())
          assertEquals(row.first, err.status)
        }
        val loop = Scripted { u, _, _ -> answer(302, typed(read, "location", u), "NOT-THE-FILE") }
        val err = t.refused { t.H(via(loop), read).bytes() }
        assertEquals("request_status", err.code, err.message)
        assertEquals(302, err.status)
        assertEquals(6, loop.calls())
      }

      add("H2: a Content-Range other than the range asked, or unparsable, is refused") {
        val table = listOf(
          map("last", 10) to "bytes 0-9/*",
          map("start", 0, "length", 10) to "bytes 0-9/5",
          map("start", 5, "length", 3) to "bytes 7-5/*",
          map("start", 0, "length", 10) to "bytes 0-9/99999999999999999999",
          map("start", 0, "length", 10) to "bytes +0-9/10",
          map("start", 0, "length", 10) to "bytes 0x0-9/10",
        )
        for ((range, header) in table) {
          val s = Scripted { _, _, _ ->
            answer(206, typed(read, "content-range", header, "content-length", "10"), FILE.copyOf(10))
          }
          assertEquals("binary_truncated",
            t.refused { t.H(via(s), read).bytes(map("range", range)) }.code, header)
        }
        val s = Scripted { _, _, _ ->
          answer(206, typed(read, "content-range", "bytes 0-9/1000", "content-length", "10"),
            FILE.copyOf(10))
        }
        assertArrayEquals(FILE.copyOf(10),
          t.H(via(s), read).bytes(map("range", map("start", 0, "length", 10))))
      }

      add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large") {
        val hex = Scripted { _, _, _ -> answer(200, typed(read, "content-length", "0x10"), FILE) }
        assertEquals(FILE.size, t.H(via(hex), read).bytes().size)
        val big = Scripted { _, _, _ ->
          answer(200, typed(read, "content-length", "99999999999999999999"), FILE)
        }
        assertEquals("binary_too_large", t.refused { t.H(via(big), read).bytes() }.code)
      }

      add("H4: a body that ends before its declared length is binary_truncated, its cause unseen") {
        val s = Scripted { _, _, _ ->
          answer(200, typed(read, "content-length", "10"), object : InputStream() {
            private var sent = 0

            override fun read(): Int {
              if (5 <= sent) throw IOException("terminated at /local/x")
              sent++
              return 0
            }
          })
        }
        val err = t.refused { t.H(via(s), read).bytes() }
        assertEquals("binary_truncated", err.code, err.message)
        assertFalse(errname(err).contains("/local/x"), errname(err))
      }

      add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid") {
        if (t.has("stream")) {
          for (bad in listOf<Any>(-1, Double.NaN, Double.POSITIVE_INFINITY, 1.5)) {
            val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
            val reader = t.H(via(s, map("size", map("max", bad))), read).stream()
            assertEquals(FILE.size, readAll(reader).size, "size.max $bad")
          }
        }
        val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
        assertEquals("binary_range_invalid", t.refused {
          t.H(via(s), read).bytes(map("range", map("start", 9007199254740991L, "length", 2)))
        }.code)
        assertEquals(0, s.calls())
      }

      add("H6: a digest that does not parse fails closed; of two, the last counts") {
        val bad = Scripted { _, _, _ -> answer(200, typed(read, "repr-digest", "sha-256=:not base64!:"), FILE) }
        assertEquals("binary_digest_mismatch", t.refused { t.H(via(bad), read).bytes() }.code)
        val twice = Scripted { _, _, _ ->
          answer(200, typed(read, "repr-digest", t.sha("sha-256", "x".toByteArray()) + ", " +
            t.sha("sha-256", FILE)), FILE)
        }
        val h = t.H(via(twice), read)
        assertArrayEquals(FILE, h.bytes())
        assertEquals(t.has("digest"), t.sub(h.info(), "digest")["verified"])
      }

      add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled") {
        val body = Counted(1024, 1024)
        val s = Scripted { _, _, _ -> answer(500, map("content-type", "application/json"), body) }
        val err = t.refused { t.H(via(s), read).bytes() }
        assertEquals(500, err.status)
        assertTrue(body.pulls.get() <= 64 + 3, "pulled ${body.pulls.get()} chunks")
      }

      add("H13: the explain record never holds the transfer record") {
        val canary = ("H13-CANARY-" + "z".repeat(40)).toByteArray()
        val s = Scripted { _, _, _ -> answer(200, typed(read), canary) }
        val explain = linkedMapOf<String, Any?>()
        t.H(via(s), read).bytes(null, map("explain", explain))
        val fetchdef = explain["fetchdef"] as? Map<String, Any?>
        assertNotNull(fetchdef, "no explain record")
        assertFalse(fetchdef!!.containsKey("transfer") || fetchdef.containsKey("reopen"))
        assertFalse(explain.toString().contains(String(canary)))
      }

      add("H16: a refused or abandoned download releases its body") {
        val wrong = Counted(10, 100)
        val s = Scripted { _, _, _ -> answer(200, map("content-type", "text/html"), wrong) }
        assertEquals("binary_type_unexpected", t.refused { t.H(via(s), read).bytes() }.code)
        assertTrue(wrong.closed.get(), "the refused body was not closed")
        if (t.has("stream")) {
          val left = Counted(10, 100)
          val u = Scripted { _, _, _ -> answer(200, typed(read), left) }
          val reader = t.H(via(u), read).stream()
          reader.read(ByteArray(100))
          reader.close()
          assertTrue(left.closed.get(), "an abandoned stream() did not close its body")
        }
      }

      // The feature marks its records by their tick's owner and keeps a
      // slot's info by its entity, weakly: a transferred entity is collected.
      add("H17: the feature knows its records weakly") {
        val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
        val gone = transferred(via(s), read)
        var i = 0
        while (i < 50 && gone.get() != null) {
          System.gc()
          Thread.sleep(20)
          i++
        }
        assertNull(gone.get(), "the feature kept an entity alive")
      }

      add("H47: an answer that comes once the transfer timer has lapsed is let go") {
        val shapes = linkedMapOf<String, Int>()
        for (shape in listOf("after the lapse", "at the lapse")) {
          val body = Counted(10, 100)
          val s = Scripted { _, _, _ ->
            hold("at the lapse" == shape)
            answer(200, typed(read), body)
          }
          // A project may start retry for every client: one body serves one attempt.
          val sdk = at("http://api.test", map("connect", 20),
            map("system", map("fetch", s.fetch), "feature", map("retry", map("active", false))))
          assertEquals("timeout", t.refused { t.H(sdk, read).bytes() }.code)
          settle { 0 < body.closes.get() }
          shapes[shape] = body.closes.get()
        }
        assertEquals(map("after the lapse", 1, "at the lapse", 1), shapes,
          "the answers were let go $shapes time(s)")
      }

      if (t.has("stream")) {
        add("H42: a stream() that was never read is let go by cancel()") {
          for (times in listOf(1, 2)) {
            val body = Counted(64, 1024)
            val s = Scripted { _, _, _ -> answer(200, typed(read), body) }
            val reader = t.H(via(s), read).stream()
            repeat(times) { t.call(reader, "cancel", arrayOf()) }
            assertTrue(body.closed.get(), "$times: the response of an unread stream was kept")
          }
        }

        add("H19: a slow reader holds the download back") {
          val body = Counted(64, 1024)
          val s = Scripted { _, _, _ -> answer(200, typed(read), body) }
          val reader = t.H(via(s), read).stream()
          val buf = ByteArray(1024)
          var taken = 0
          while (taken < 3 && 0 < reader.read(buf)) taken++
          assertTrue(body.pulls.get() <= taken + 3, "pulled ${body.pulls.get()} for $taken")
          reader.close()
        }
      }

      add("H20: a supplied fetch is asked not to follow, and its own redirect is refused") {
        val hop = Scripted { _, _, _ -> answer(302, typed(read, "location", "http://elsewhere.test/f"), "") }
        assertEquals("binary_redirect_refused", t.refused { t.H(via(hop), read).bytes() }.code)
        assertEquals("manual", hop.defs[0]["redirect"])
        val followed = Scripted { _, _, _ ->
          answer(200, typed(read), FILE).also {
            it["redirected"] = true
            it["url"] = "http://elsewhere.test/f"
          }
        }
        assertEquals("binary_redirect_refused", t.refused { t.H(via(followed), read).bytes() }.code)
      }

      add("H22: a progress callback that throws never changes a read") {
        val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
        assertArrayEquals(FILE, t.H(via(s), read).bytes(null, map("progress", throwing())))
        assertEquals(1, s.calls())
        if (t.has("stream")) {
          val u = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
          assertArrayEquals(FILE, readAll(t.H(via(u), read).stream(null, map("progress", throwing()))))
        }
      }

      add("H29: a coded answer is never digest-verified; identity listed twice is identity") {
        val zipped = ByteArrayOutputStream()
        GZIPOutputStream(zipped).use { it.write(FILE) }
        val coded = zipped.toByteArray()
        val digests = arrayOf<Any?>("content-digest", t.sha("sha-256", coded),
          "repr-digest", t.sha("sha-256", coded))
        val s = Scripted { _, _, _ -> answer(200, typed(read, "content-encoding", "gzip", *digests), FILE) }
        val h = t.H(via(s, map("identity", false)), read)
        assertArrayEquals(FILE, h.bytes())
        assertEquals(map("algorithm", "sha-256", "verified", false, "reason", "coded"), h.info()["digest"])
        val required = Scripted { _, _, _ ->
          answer(200, typed(read, "content-encoding", "gzip", *digests), FILE)
        }
        assertEquals("binary_digest_required", t.refused {
          t.H(via(required, map("identity", false, "digest", map("required", true))), read).bytes()
        }.code)
        for (listed in listOf("identity, identity", " IDENTITY ,identity")) {
          val u = Scripted { _, _, _ ->
            answer(200, typed(read, "content-encoding", listed, "repr-digest", t.sha("sha-256", FILE)), FILE)
          }
          val one = t.H(via(u), read)
          assertArrayEquals(FILE, one.bytes(), listed)
          assertEquals(t.has("digest"), t.sub(one.info(), "digest")["verified"], listed)
        }
      }

      // A kotlin map keeps any key as a key: a slot name cannot reach a
      // prototype. The rule's other half, a slot checked before info(), holds.
      add("A11: a slot name is never a key of a plain table, nor is a digest name") {
        val s = Scripted { _, _, _ ->
          answer(200, typed(read, "repr-digest",
            "__proto__=:AAAA:, constructor=x, " + t.sha("sha-256", FILE)), FILE)
        }
        val h = t.H(via(s), read)
        h.bytes()
        assertEquals(t.has("digest"), t.sub(h.info(), "digest")["verified"])
        val named = found["read"]!!.firstOrNull { "" != it.slot }
        if (named != null) {
          val ent = named.accessor.invoke(via(s), *arrayOf<Any?>(null)) as SdkEntity
          for (name in listOf("toString", "__proto__", "constructor", "hashCode")) {
            val handle = t.call(ent, "binary", arrayOf(String::class.java), name)!!
            assertEquals("binary_slot_unknown", t.refused { t.call(handle, "info", arrayOf()) }.code, name)
          }
        }
      }

      add("A11: an unread body is let go, whatever refused it") {
        for (status in listOf(304, 200)) {
          val body = Counted(10, 10)
          val s = Scripted { _, _, _ ->
            answer(status, map("content-type", if (304 == status) media(read) else "text/html"), null)
              .also { it["stream"] = body }
          }
          t.refused { t.H(via(s), read).bytes() }
          assertTrue(body.closed.get(), "the body of a $status was not closed")
        }
      }

      if (t.has("stream") && t.has("digest")) {
        add("A6: a stream() that fails while it is read is the SDK's error, with its prefix") {
          val s = Scripted { _, _, _ ->
            answer(200, typed(read, "repr-digest", t.sha("sha-256", "other".toByteArray())), FILE)
          }
          val reader = t.H(via(s), read).stream()
          val err = t.refused { readAll(reader) }
          assertEquals("binary_digest_mismatch", err.code)
          assertTrue(Regex("^\\w+SDK: \\w+: The file does not match.*").matches(err.message), err.message)
        }
      }

      if (t.has("stream") && featured("metrics") && featured("audit")) {
        add("A6: a stream() is recorded as handed over, with no byte count") {
          val s = Scripted { _, _, _ -> answer(200, typed(read, "content-length", FILE.size.toString()), FILE) }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", s.fetch),
            "feature", map("metrics", map("active", true), "audit", map("active", true))))
          val metrics = sdk.features.first { "metrics" == it.name }
          val audit = sdk.features.first { "audit" == it.name }
          val records = prop(audit, "records") as List<Map<String, Any?>>
          val h = t.H(sdk, read)
          assertEquals(FILE.size, readAll(h.stream()).size)
          assertNull(prop(prop(metrics, "total"), "bytes"))
          assertEquals(true, records.last()["streamed"])
          assertFalse(records.last().containsKey("bytes"))
          assertArrayEquals(FILE, h.bytes())
          assertEquals(map("read", FILE.size.toLong(), "written", 0L), prop(prop(metrics, "total"), "bytes"))
          assertEquals(FILE.size.toLong(), (records.last()["bytes"] as Number).toLong())
          assertFalse(records.last().containsKey("streamed"))
          assertFalse(records.last().containsKey("via"))
        }
      }
    }

    if (read != null && t.has("fs")) {
      add("H1: a 304 to a conditional save leaves the file and creates nothing") {
        val dir = t.tmpdir()
        val file = dir.resolve("keep.wav")
        Files.writeString(file, "PRECIOUS-LOCAL-COPY")
        val s = Scripted { _, _, _ -> answer(304, typed(read, "etag", "\"v1\""), null) }
        val err = t.refused {
          t.H(via(s), read).save(file.toString(), map("overwrite", true, "ifNoneMatch", "\"v1\""))
        }
        assertEquals("request_status", err.code, err.message)
        assertEquals(304, err.status)
        assertEquals("PRECIOUS-LOCAL-COPY", Files.readString(file))
        assertEquals(listOf("keep.wav"), t.listing(dir))
      }

      add("H8 H9: a missing directory and a long name are refused before any request, naming no path") {
        val dir = t.tmpdir()
        val table = listOf(dir.resolve("no-such-sub").resolve("x.wav").toString() to "no-such-sub",
          dir.resolve("n".repeat(300) + ".wav").toString() to "nnnnnnnnnn")
        for ((path, mark) in table) {
          val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
          val explain = linkedMapOf<String, Any?>()
          val err = t.refused { t.H(via(s), read).save(path, null, map("explain", explain)) }
          assertEquals("binary_path_refused", err.code, err.message)
          assertEquals(0, s.calls())
          val seen = text(err) + explain
          assertFalse(seen.contains(dir.toString()) || seen.contains(mark), seen)
        }
      }

      add("H9: a special file is never a destination, nor a source") {
        val dir = t.tmpdir()
        val fifo = dir.resolve("pipe")
        if (mkfifo(fifo)) {
          val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
          assertEquals("binary_path_refused",
            t.refused { t.H(via(s), read).save(fifo.toString(), map("overwrite", true)) }.code)
          assertEquals(0, s.calls())
        } else {
          println("binary: hardening: no FIFO on this platform, the FIFO half skipped")
        }
        if (Files.exists(Path.of("/dev/zero"))) {
          assertEquals("binary_source_refused", t.refused { t.client().binary.path("/dev/zero") }.code)
        }
      }

      add("H10: a server name of 250 bytes saves whole; of 300, cut at a character") {
        val longName = "a".repeat(246) + ".wav"
        val wide = "é".repeat(150) + ".wav"
        for (name in listOf(longName, wide)) {
          val dir = t.tmpdir()
          if (!holds(dir, "b".repeat(255)) ||
            (!Regex("\\p{ASCII}*").matches(name) && !holds(dir, "é"))) {
            println("binary: hardening: no 255-byte or UTF-8 names here, a part of H10 skipped")
            continue
          }
          val s = Scripted { _, _, _ ->
            answer(200, typed(read, "content-disposition", "attachment; filename*=UTF-8''" + encoded(name)), FILE)
          }
          t.H(via(s), read).saveInto(dir.toString())
          val saved = t.listing(dir)
          assertEquals(1, saved.size, saved.toString())
          val got = saved[0]
          assertTrue(got.toByteArray().size <= 255, got)
          assertTrue(name.startsWith(got.replace(Regex("\\.wav$"), "")) || got == name, got)
          assertEquals(got, String(got.toByteArray(), Charsets.UTF_8))
        }
      }

      add("H11: dotfiles, controls and bidi controls never reach a saved name") {
        saveIntoTable(read, listOf(
          "attachment; filename=\".bashrc\"" to "bashrc",
          "attachment; filename*=UTF-8''" + encoded("invoice‮txt.exe") to "invoicetxt.exe",
          "attachment; filename*=UTF-8''" + encoded("a\u0085b c.wav") to "abc.wav",
          "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav" to "plain.wav",
          "attachment; filename*=UTF-8''%E3%80%80" to null,
        ))
      }

      add("A11: format characters never reach a saved name; the header is read parameter by parameter") {
        saveIntoTable(read, listOf(
          "attachment; filename*=UTF-8''" + encoded("invoice؜txt.exe") to "invoicetxt.exe",
          "attachment; filename*=UTF-8''" + encoded("pay​pal.exe") to "paypal.exe",
          "attachment; filename*=UTF-8''" + encoded("﻿report.pdf") to "report.pdf",
          "attachment; filename*=UTF-8''" + encoded("​") to null,
          "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"" to "safe.txt; filename=UTF-8''evil.exe",
          "attachment; xfilename=\"chosen.exe\"" to null,
          "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav" to "a.wav",
        ))
      }

      add("H12: a progress callback that throws is ignored; a body that breaks leaves no partial") {
        val dir = t.tmpdir()
        val s = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
        t.H(via(s), read).save(dir.resolve("p.wav").toString(), null, map("progress", throwing()))
        assertEquals(listOf("p.wav"), t.listing(dir))
        val broken = t.tmpdir()
        val u = Scripted { _, _, _ ->
          answer(200, typed(read, "content-length", FILE.size.toString()), object : InputStream() {
            private var sent = 0

            override fun read(): Int {
              if (100 <= sent) throw IOException("cut")
              sent++
              return 1
            }
          })
        }
        t.refused { t.H(via(u), read).save(broken.resolve("p.wav").toString()) }
        assertEquals(listOf<String>(), t.listing(broken))
      }

      add("H14: a cancel from another task interrupts a stalled save, and leaves nothing") {
        val dir = t.tmpdir()
        val signal = CompletableFuture<Any?>()
        val sdk = at(stallBase(media(read)), mapOf(), mapOf())
        val began = System.nanoTime()
        val progress: (Map<String, Any?>) -> Unit = {
          CompletableFuture.runAsync({ signal.cancel(true) },
            CompletableFuture.delayedExecutor(50, TimeUnit.MILLISECONDS))
        }
        val err = t.refused {
          t.H(sdk, read).save(dir.resolve("s.wav").toString(), null,
            map("signal", signal, "progress", progress))
        }
        assertEquals("request_aborted", err.code, err.message)
        assertTrue(System.nanoTime() - began < 10_000_000_000L, "the stalled read went on")
        assertEquals(listOf<String>(), t.listing(dir))
      }

      add("H22: a progress callback that throws never changes a save") {
        val dir = t.tmpdir()
        val file = dir.resolve("g.bin")
        val s = Scripted { _, _, _ -> answer(200, typed(read, "etag", "\"k1\""), FILE) }
        val h = t.H(via(s), read)
        val seen = mutableListOf<Any?>()
        val progress: (Map<String, Any?>) -> Unit = {
          try {
            seen.add(h.info()["status"])
          } catch (e: Exception) {
            seen.add(e)
          }
          throw IllegalStateException("CALLER-CALLBACK")
        }
        h.save(file.toString(), null, map("progress", progress))
        assertArrayEquals(FILE, Files.readAllBytes(file))
        assertEquals(1, s.calls())
        assertEquals(200, h.info()["status"])
        assertEquals(200, seen.last(), "the final report came before the record")
        assertEquals(listOf("g.bin"), t.listing(dir))
      }

      add("H27: a name the server gives never replaces a file, whatever overwrite says") {
        val dir = t.tmpdir()
        Files.writeString(dir.resolve("keep-me.cfg"), "LOCAL")
        val s = Scripted { _, _, _ ->
          answer(200, typed(read, "content-disposition", "attachment; filename=\"keep-me.cfg\""), FILE)
        }
        val err = t.refused {
          t.H(via(s), read).saveInto(dir.toString(), map("overwrite", true, "name", "mine.bin"))
        }
        assertEquals("binary_exists", err.code)
        assertTrue(err.message.contains("keep-me.cfg") && err.message.contains("server"), err.message)
        assertFalse(err.message.contains(dir.toString()), err.message)
        assertEquals("LOCAL", Files.readString(dir.resolve("keep-me.cfg")))
        assertEquals(listOf("keep-me.cfg"), t.listing(dir))
        Files.writeString(dir.resolve("mine.bin"), "OLD")
        val u = Scripted { _, _, _ -> answer(200, typed(read), FILE) }
        t.H(via(u), read).saveInto(dir.toString(), map("overwrite", true, "name", "mine.bin"))
        assertArrayEquals(FILE, Files.readAllBytes(dir.resolve("mine.bin")))
      }
    }

    if (read != null && t.has("fs") && t.has("resume")) {
      out.addAll(t.resumer.hardening(read))
    }

    if (write != null) {
      val ok: Reply = { _, _, _ -> answer(200, map("content-type", "application/json"), "{}") }

      if (t.has("fs")) {
        add("H8: a path source removed after it was made fails naming no path") {
          val dir = t.tmpdir()
          val src = dir.resolve("secret-source-name.wav")
          Files.write(src, FILE)
          val sdk = via(Scripted(ok))
          val source = sdk.binary.path(src.toString())
          Files.delete(src)
          val err = t.refused { t.H(sdk, write).put(source) }
          assertEquals("binary_source_refused", err.code, err.message)
          assertFalse(text(err).contains(dir.toString()) || text(err).contains("secret-source-name"), text(err))
        }

        add("H37: a path source replaced by a FIFO or another file is refused, without blocking") {
          val dir = t.tmpdir()
          val src = dir.resolve("src.bin")
          val sdk = via(Scripted(ok))
          Files.write(src, FILE)
          val same = sdk.binary.path(src.toString())
          Thread.sleep(20)
          Files.write(dir.resolve("src.bin.new"), ByteArray(FILE.size) { 1 })
          Files.move(dir.resolve("src.bin.new"), src, StandardCopyOption.REPLACE_EXISTING)
          assertEquals("binary_source_refused", t.refused { t.H(sdk, write).put(same) }.code)
          val fifo = sdk.binary.path(src.toString())
          Files.delete(src)
          if (mkfifo(src)) {
            val began = System.nanoTime()
            assertEquals("binary_source_refused", t.refused { t.H(sdk, write).put(fifo) }.code)
            assertTrue(System.nanoTime() - began < 5_000_000_000L, "the open blocked")
          } else {
            println("binary: hardening: no FIFO on this platform, the FIFO half skipped")
          }
        }

        add("an empty file that has grown when it is sent again is refused") {
          val src = t.tmpdir().resolve("late.bin")
          Files.write(src, ByteArray(0))
          val asked = AtomicInteger()
          val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
            asked.incrementAndGet()
            Files.write(src, "late".toByteArray())
            answer(307, map("location", "/moved"), null)
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", fetch)))
          val source = sdk.binary.path(src.toString())
          assertEquals("binary_source_refused", t.refused { t.H(sdk, write).put(source) }.code)
          assertEquals(1, asked.get())
        }
      }

      if (t.has("stream")) {
        add("a stream source declaring more bytes than it yields, or fewer, is refused") {
          for (size in listOf(10, 3)) {
            val sdk = via(Scripted(ok))
            val source = sdk.binary.stream(ByteArrayInputStream(ByteArray(5)), map("size", size))
            assertEquals("binary_source_refused", t.refused { t.H(sdk, write).put(source) }.code, "size $size")
          }
        }

        add("a stream that declares no bytes and gives some sends nothing") {
          val asked = AtomicInteger()
          val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
            asked.incrementAndGet()
            answer(200, map("content-type", "application/json"), "{}")
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", fetch)))
          val source = sdk.binary.stream(ByteArrayInputStream(ByteArray(3)), map("size", 0))
          assertEquals("binary_source_refused", t.refused { t.H(sdk, write).put(source) }.code)
          assertEquals(0, asked.get())
        }

        add("a call given up on as its stream stalls ends at once") {
          val sdk = via(Scripted(ok))
          val never = CountDownLatch(1)
          val source = sdk.binary.stream(stalled(never), map("size", 0))
          endsAtOnce(t, never) { signal -> t.H(sdk, write).put(source, null, signal) }
          val bare = CountDownLatch(1)
          endsAtOnce(t, bare) { signal -> t.H(sdk, write).put(stalled(bare), null, signal) }
        }

        add("a stream longer than it declares gives no request the whole of that length") {
          val got = AtomicInteger()
          val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
            val buf = ByteArray(8)
            (def["body"] as InputStream).use { body ->
              generateSequence { body.read(buf) }.takeWhile { 0 <= it }.forEach { got.addAndGet(it) }
            }
            answer(200, map("content-type", "application/json"), "{}")
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", fetch)))
          val source = sdk.binary.stream(java.io.SequenceInputStream(ByteArrayInputStream(ByteArray(3)),
            ByteArrayInputStream(ByteArray(2))), map("size", 3))
          assertEquals("binary_source_refused", t.refused { t.H(sdk, write).put(source) }.code)
          assertTrue(got.get() < 3, "${got.get()} of the 3 bytes went")
        }

        add("a source that fills one buffer again for each piece has every piece sent as it was given") {
          val refill = sequence {
            val piece = ByteArray(1000)
            for (n in 1..3) {
              piece.fill(n.toByte())
              yield(piece)
            }
            piece.fill(0)
          }
          for (opts in listOf(map("size", 3000), map())) {
            val got = ByteArrayOutputStream()
            val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
              (def["body"] as InputStream).copyTo(got)
              answer(200, map("content-type", "application/json"), "{}")
            }
            val sdk = at("http://api.test", mapOf(), map("system", map("fetch", fetch)))
            t.H(sdk, write).put(sdk.binary.stream(refill, opts))
            assertArrayEquals(ByteArray(3000) { (1 + it / 1000).toByte() }, got.toByteArray())
          }
        }

        add("H15: an upload answered early releases its stream source") {
          val caller = Counted(Int.MAX_VALUE, 1024)
          // Answers without reading the body.
          val unread = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
            answer(413, map("content-type", "application/json"), "{}")
          }
          val quick = at("http://api.test", mapOf(), map("system", map("fetch", unread)))
          val source = quick.binary.stream(caller)
          assertEquals(413, t.refused { t.H(quick, write).put(source) }.status)
          assertTrue(caller.closed.get(), "the caller's stream was not closed")
        }

        add("a read that lands after its call has ended is not reported") {
          val asked = CountDownLatch(1)
          val land = CountDownLatch(1)
          val held = object : InputStream() {
            private var reads = 0

            override fun read() = throw UnsupportedOperationException()

            override fun read(buf: ByteArray, off: Int, len: Int): Int {
              if (2 == ++this.reads) {
                asked.countDown()
                land.await(30, TimeUnit.SECONDS)
              }
              return minOf(len, 1024)
            }
          }
          lateinit var reading: CompletableFuture<Void>
          val early = BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
            reading = CompletableFuture.runAsync {
              try {
                (def["body"] as InputStream).readNBytes(2048)
              } catch (err: IOException) {
                // The call was over.
              }
            }
            asked.await(30, TimeUnit.SECONDS)
            answer(413, map("content-type", "application/json"), "{}")
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", early)))
          val reports = AtomicInteger()
          val progress: (Map<String, Any?>) -> Unit = { reports.incrementAndGet() }
          assertEquals(413, t.refused {
            t.H(sdk, write).put(sdk.binary.stream(held), null, map("progress", progress))
          }.status)
          val during = reports.get()
          // Reports come at most ten a second.
          Thread.sleep(150)
          land.countDown()
          reading.get(30, TimeUnit.SECONDS)
          assertEquals("1, 1", "$during, ${reports.get()}")
        }

        add("H19: a slow transport holds the upload back") {
          val produced = AtomicInteger()
          var seen = -1
          val slow = BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
            (def["body"] as InputStream).use { body ->
              val buf = ByteArray(1024)
              body.readNBytes(buf, 0, 1024)
              body.readNBytes(buf, 0, 1024)
              seen = produced.get()
            }
            answer(413, map("content-type", "application/json"), "{}")
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", slow)))
          val endless = object : Iterator<ByteArray> {
            override fun hasNext() = true

            override fun next(): ByteArray {
              produced.incrementAndGet()
              return ByteArray(1024)
            }
          }
          t.refused { t.H(sdk, write).put(sdk.binary.stream(endless)) }
          assertTrue(seen in 0..(2 + 3), "produced $seen for 2 read")
        }
      }

      add("H22 B10: a progress callback that throws never changes a put; info() has the bytes sent") {
        val sdk = via(Scripted(ok))
        val h = t.H(sdk, write)
        h.put(ByteArray(300), null, map("progress", throwing()))
        assertEquals(300L, t.num(h.info()["size"]))
        if (t.has("stream")) {
          h.put(sdk.binary.stream(ByteArrayInputStream(ByteArray(400)), map("size", 400)), null,
            map("progress", throwing()))
          assertEquals(400L, t.num(h.info()["size"]))
        }
      }
    }

    if (multi != null) {
      add("H21: a multipart create answered 302 is refused; a 303 is followed") {
        val field = (t.sub(multi.point, "body")["fields"] as List<Map<String, Any?>>)
          .first { true == it["binary"] }
        for (status in listOf(302, 301)) {
          val s = Scripted { _, d, _ ->
            if ("GET" == d["method"]) answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
            else answer(status, map("location", "/elsewhere"), "")
          }
          val sdk = via(s)
          val data = LinkedHashMap(t.params(multi.point))
          data.putAll(select(multi))
          data[field["name"] as String] = sdk.binary.bytes(FILE)
          assertEquals("binary_redirect_refused", t.refused { entityCall(multi, sdk, data) }.code,
            status.toString())
        }
        val see = Scripted { _, d, _ ->
          if ("GET" == d["method"]) answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
          else answer(303, map("location", "/done"), "")
        }
        val sdk = via(see)
        val data = LinkedHashMap(t.params(multi.point))
        data.putAll(select(multi))
        data[field["name"] as String] = sdk.binary.bytes(FILE)
        entityCall(multi, sdk, data)
        assertEquals(listOf(see.defs[0]["method"].toString(), "GET"), see.defs.map { it["method"] })
      }
    }
    return out
  }

  private fun transferred(sdk: ProjectNameSDK, slot: BinaryTest.Slot): java.lang.ref.WeakReference<Any> {
    val h = t.H(sdk, slot)
    h.bytes()
    assertNotNull(h.info())
    return java.lang.ref.WeakReference<Any>(h.ent)
  }

  private fun saveIntoTable(read: BinaryTest.Slot, table: List<Pair<String, String?>>) {
    for ((header, name) in table) {
      val dir = t.tmpdir()
      val s = Scripted { _, _, _ -> answer(200, typed(read, "content-disposition", header), FILE) }
      if (name == null) {
        assertEquals("binary_path_refused", t.refused { t.H(via(s), read).saveInto(dir.toString()) }.code, header)
      } else {
        t.H(via(s), read).saveInto(dir.toString())
        assertEquals(listOf(name), t.listing(dir), header)
      }
    }
  }

  // --- the transport block ---------------------------------------------------

  // A raw listener, which answers each connection on a thread of its own.
  private fun rawBase(answer: (Socket) -> Unit): String {
    val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    open.add(server)
    val accept = Thread {
      while (!server.isClosed) {
        try {
          val socket = server.accept()
          Thread { answer(socket) }.start()
        } catch (e: IOException) {
          return@Thread
        }
      }
    }
    accept.isDaemon = true
    accept.start()
    return "http://127.0.0.1:" + server.localPort
  }

  private fun earlyBase(media: String): String = rawBase { early(it, media) }

  private fun headOf(socket: Socket): String {
    val input = socket.getInputStream()
    val head = StringBuilder()
    while (!head.endsWith("\r\n\r\n")) {
      val b = input.read()
      if (b < 0) throw IOException("the client went first")
      head.append(b.toChar())
    }
    return head.toString()
  }

  // Answers an upload without reading it, and closes: 200 below /done, else 413.
  private fun unread(socket: Socket) {
    try {
      socket.use { one ->
        val said = if (" /done/" in headOf(one)) "200 OK" else "413 Content Too Large"
        one.getOutputStream().write(("HTTP/1.1 " + said + "\r\ncontent-type: application/json" +
          "\r\ncontent-length: 2\r\n\r\n{}").toByteArray(Charsets.ISO_8859_1))
        one.shutdownOutput()
        Thread.sleep(300)
      }
    } catch (e: Exception) {
      // The client went first.
    }
  }

  // Takes each request whole, and answers those below /late/ after two seconds.
  private fun slow(socket: Socket, sent: MutableMap<String, String>) {
    try {
      socket.use { one ->
        val head = headOf(one)
        val length = Regex("\r\ncontent-length: *(\\d+)", RegexOption.IGNORE_CASE).find(head)
        val body = one.getInputStream().readNBytes(length?.groupValues?.get(1)?.toInt() ?: 0)
        val late = Regex(" /late/(\\w+)").find(head)?.groupValues?.get(1) ?: return mute(one)
        sent[late] = t.sha("sha-256", body)
        Thread.sleep(2000)
        one.getOutputStream().write(("HTTP/1.1 200 OK\r\ncontent-type: application/json" +
          "\r\nconnection: close\r\ncontent-length: 2\r\n\r\n{}").toByteArray(Charsets.ISO_8859_1))
      }
    } catch (e: Exception) {
      // The client went first.
    }
  }

  // Reads what comes, and never says a word.
  private fun mute(socket: Socket) {
    try {
      socket.use { it.getInputStream().transferTo(OutputStream.nullOutputStream()) }
    } catch (e: IOException) {
      // The client went first.
    }
  }

  // Runs a transfer that is to end by this limit of its own.
  private fun lapses(kind: String, ms: Long, run: () -> Unit) {
    val err = t.refused(run)
    assertEquals("timeout", err.code, err.message)
    assertEquals(map("kind", kind, "ms", ms), err.timeout)
  }

  // Declares a whole file, sends part of it, and closes; a range is answered whole, as
  // a 206.
  private fun early(socket: Socket, media: String) {
    try {
      socket.use { one ->
        val head = headOf(one)
        val range = Regex("\r\nrange: *bytes=(\\d+)-", RegexOption.IGNORE_CASE).find(head)
        asked.add(range?.groupValues?.get(1) ?: "")
        val start = range?.groupValues?.get(1)?.toInt() ?: 0
        val out = one.getOutputStream()
        out.write(((if (range != null) "HTTP/1.1 206 Partial Content" else "HTTP/1.1 200 OK") +
          "\r\ncontent-type: $media\r\ncontent-length: " + (BIG - start) +
          "\r\netag: \"e1\"\r\naccept-ranges: bytes\r\nrepr-digest: " + t.sha("sha-256", WHOLE) +
          (if (range != null) "\r\ncontent-range: bytes $start-" + (BIG - 1) + "/" + BIG else "") +
          "\r\nconnection: close\r\n\r\n").toByteArray(Charsets.ISO_8859_1))
        out.write(WHOLE, start, if (range != null) BIG - start else CUT)
        out.flush()
      }
    } catch (e: Exception) {
      // The client went first.
    }
  }

  private fun packed(data: ByteArray): ByteArray = ByteArrayOutputStream().also { out ->
    GZIPOutputStream(out).use { it.write(data) }
  }.toByteArray()

  private fun whole(status: String, headers: String, body: ByteArray): ByteArray =
    "HTTP/1.1 $status\r\nconnection: close\r\ncontent-type: $headers\r\n\r\n"
      .toByteArray(Charsets.ISO_8859_1) + body

  // Answers by the start of the path, each answer at once; what states no length has no
  // end either.
  private fun whyBase(media: String): String {
    val json = "application/json"
    val coded = { text: ByteArray ->
      whole("403 Forbidden", "$json\r\ncontent-encoding: gzip\r\ncontent-length: ${text.size}", text)
    }
    val says = mapOf(
      "open" to whole("403 Forbidden", json, WHY),
      "part" to whole("403 Forbidden", json, WHY.copyOf(9)),
      "cut" to whole("403 Forbidden", "$json\r\ncontent-length: 99", WHY),
      "coded" to coded(packed(WHY)),
      "false" to coded(WHY),
      "moved" to whole("302 Found", "$json\r\nlocation: /file", WHY),
      "file" to whole("200 OK", "$media\r\ncontent-length: 4", FILE.copyOf(4)))
    return rawBase { socket ->
      try {
        socket.use { one ->
          val kind = headOf(one).split(Regex("[ /]+"))[1]
          one.getOutputStream().write(says.getValue(kind))
          if ("cut" != kind) mute(one)
        }
      } catch (e: IOException) {
        // The client went first.
      }
    }
  }

  // Reads what is refused with 403, and gives the body that the error holds.
  private fun turned(sdk: ProjectNameSDK, read: BinaryTest.Slot, ctrl: Map<String, Any?>?): Any? {
    val err = t.refused { t.H(sdk, read).bytes(null, ctrl) }
    assertEquals("request_status", err.code, err.message)
    assertEquals(403, err.status)
    return (err.result as Map<String, Any?>)["body"]
  }

  // A listener that answers every request 503: `coded` names the body as gzip, and
  // any other body never ends.
  private fun refusalBase(body: ByteArray, coded: Boolean): String {
    val release = CountDownLatch(1)
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.executor = Executors.newCachedThreadPool()
    server.createContext("/") { ex ->
      ex.requestBody.readAllBytes()
      ex.responseHeaders.set("content-type", "text/plain")
      if (coded) ex.responseHeaders.set("content-encoding", "gzip")
      ex.sendResponseHeaders(503, if (coded) body.size.toLong() else 0)
      ex.responseBody.write(body)
      ex.responseBody.flush()
      if (!coded) release.await(30, TimeUnit.SECONDS)
      ex.close()
    }
    server.start()
    open.add(AutoCloseable {
      release.countDown()
      server.stop(0)
    })
    return "http://127.0.0.1:" + server.address.port
  }

  // A listener that sends a whole file at once.
  private fun floodBase(media: String): String {
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.executor = Executors.newCachedThreadPool()
    server.createContext("/") { ex ->
      ex.requestBody.readAllBytes()
      ex.responseHeaders.set("content-type", media)
      ex.sendResponseHeaders(200, CUT.toLong())
      ex.responseBody.use { it.write(ByteArray(CUT)) }
    }
    server.start()
    open.add(AutoCloseable { server.stop(0) })
    return "http://127.0.0.1:" + server.address.port
  }

  // The runs at once, each on a thread of its own; the first failure is the case's.
  private fun together(vararg runs: () -> Unit) {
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

  // An exception that reaches no caller fails the case.
  private fun contained(run: () -> Unit) {
    val seen = java.util.Collections.synchronizedList(mutableListOf<Throwable>())
    val before = Thread.getDefaultUncaughtExceptionHandler()
    Thread.setDefaultUncaughtExceptionHandler { _, e -> seen.add(e) }
    try {
      run()
      Thread.sleep(50)
    } finally {
      Thread.setDefaultUncaughtExceptionHandler(before)
    }
    assertEquals(listOf<Throwable>(), seen.toList(), "an exception reached no caller")
  }

  fun transport(): List<BinaryTest.Case> {
    val found = t.slots()
    val read = found["read"]!!.firstOrNull()
    val write = found["write"]!!.firstOrNull()
    // Takes a file of any size at its own endpoint, by no link.
    val own = found["write"]!!.firstOrNull { !LinkSupport.linked(it) }
    val multi = found["multipart"]!!.firstOrNull()
    val out = mutableListOf<BinaryTest.Case>()
    val add = { name: String, run: () -> Unit -> out.add(BinaryTest.Case(name, run)) }

    if (read != null) {
      if (t.has("stream")) {
        add("H23: a body closed early under a slow reader fails the call, not the process") {
          contained {
            val sdk = at(earlyBase(media(read)), mapOf(), mapOf())
            var took = 0L
            val err = t.refused {
              t.H(sdk, read).pipe({ chunk: ByteArray ->
                took += chunk.size
                Thread.sleep(15)
              })
            }
            assertEquals("binary_truncated", err.code, err.message)
            assertTrue(took < BIG, "took $took")
          }
        }
      }

      if (t.has("fs")) {
        add("H23: a body closed early fails a save and leaves nothing behind") {
          contained {
            val dir = t.tmpdir()
            val sdk = at(earlyBase(media(read)), map("attempts", 1), mapOf())
            val err = t.refused { t.H(sdk, read).save(dir.resolve("early.bin").toString()) }
            assertEquals("binary_truncated", err.code, err.message)
            assertEquals(listOf<String>(), t.listing(dir))
          }
        }
      }

      if (t.has("fs") && t.has("resume")) {
        add("H23: a body closed early is asked again from where it stopped, and completes") {
          contained {
            asked.clear()
            val file = t.tmpdir().resolve("resumed.bin")
            val sdk = at(earlyBase(media(read)), mapOf(), mapOf())
            t.H(sdk, read).save(file.toString())
            val seen = asked.toList()
            assertEquals(2, seen.size, seen.toString())
            assertEquals("", seen[0])
            assertTrue(0 < seen[1].toLong() && seen[1].toLong() <= CUT, seen.toString())
            assertEquals(t.sha("sha-256", WHOLE), t.sha("sha-256", Files.readAllBytes(file)))
          }
        }
      }

      if (featured("netsim")) {
        add("H38: a simulated body fault touches a transfer and nothing else") {
          val s = Scripted { u, _, _ ->
            if (u.endsWith("/json")) {
              // The transport contract's JSON arrives through its supplier.
              val json = answer(200, map("content-type", "application/json"), "{\"name\":\"whole\"}")
              val body = json["body"] as InputStream
              json["json"] = java.util.function.Supplier<Any?> {
                KOTLINPACKAGE.utility.Json.parse(String(body.readAllBytes(), Charsets.UTF_8))
              }
              json
            } else answer(200, typed(read), FILE)
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", s.fetch),
            "feature", map("netsim", map("active", true, "body", map(
              "cut", map("after", 10), "corrupt", map("at", 2))))))
          val res = sdk.direct(map("path", "json")) as Map<String, Any?>
          assertEquals(true, res["ok"], res.toString())
          assertEquals(map("name", "whole"), res["data"])
          val h = t.H(sdk, read)
          assertEquals("binary_truncated", t.refused { h.bytes() }.code)
          assertArrayEquals(FILE, h.bytes())
        }
      }

      add("H28: a suffix range is answered whole, or refused") {
        val shortOf = Scripted { _, _, _ ->
          answer(206, typed(read, "content-range", "bytes 998-999/1000", "content-length", "2"), FILE.copyOf(2))
        }
        assertEquals("binary_truncated",
          t.refused { t.H(via(shortOf), read).bytes(map("range", map("last", 100))) }.code)
        val whole = Scripted { _, _, _ ->
          answer(206, typed(read, "content-range", "bytes 0-69/70", "content-length", "70"), FILE.copyOf(70))
        }
        assertArrayEquals(FILE.copyOf(70), t.H(via(whole), read).bytes(map("range", map("last", 100))))
      }

      if (t.has("stream")) {
        // Each reader waits once, half as long again as the limit; the readers
        // run side by side.
        add("H30: the idle limit times the network, not a reader that waits") {
          val base = floodBase(media(read))
          val opts = map("idle", 1000)
          val wait = 1500L
          together({
            val reader = t.H(at(base, opts, mapOf()), read).stream()
            val buf = ByteArray(65536)
            var got = 0
            var n = reader.read(buf)
            while (0 <= n) {
              if (0 == got) Thread.sleep(wait)
              got += n
              n = reader.read(buf)
            }
            assertEquals(CUT, got)
          }, {
            var piped = 0L
            t.H(at(base, opts, mapOf()), read).pipe({ chunk: ByteArray ->
              if (0L == piped) Thread.sleep(wait)
              piped += chunk.size
            })
            assertEquals(CUT.toLong(), piped)
          }, {
            val unread = t.H(at(base, opts, mapOf()), read).stream()
            Thread.sleep(wait)
            assertEquals(CUT, readAll(unread).size)
          })
        }
      }

      add("a transfer past a limit of its own says which in its error's timeout") {
        val sdk = at(stallBase(media(read)), map("idle", 150), mapOf())
        val err = t.refused { t.H(sdk, read).bytes() }
        assertEquals("timeout", err.code, err.message)
        assertEquals(map("kind", "idle", "ms", 150L), err.timeout)
      }

      add("coded refusal: an error answer keeps its status, compressed or without an end") {
        val random = java.util.Random(7)
        val said = "refused: " + String(CharArray(150000) { 'a' + random.nextInt(26) })
        val whole = packed(said.toByteArray())
        assertTrue(65536 < whole.size, "packed to " + whole.size)
        val start = said.substring(0, 65536)
        for ((body, coded, seen) in listOf(Triple(whole, true, start),
          Triple("plain text".toByteArray(), true, ""), Triple(start.toByteArray(), false, start))) {
          val far = refusalBase(body, coded)
          val sdk = at(far, map("idle", 2000), mapOf())
          val err = t.refused { t.H(sdk, read).bytes() }
          assertEquals(503, err.status)
          assertEquals("request_status", err.code)

          val ctx = sdk.getUtility().makeContext(map("opname", "load"), sdk.getRootCtx())
          ctx.point = LinkedHashMap(read.point)
          val res = sdk.getUtility().fetcher(ctx, "$far/file", map("method", "GET")) as Map<String, Any?>
          assertEquals(seen, ResultBody.boundedText(Response(res), 65536))
        }
      }

      add("a refusal keeps its status and a redirect is followed, whatever becomes of their text") {
        val far = whyBase(media(read))
        val held = mapOf("why" to "held")
        for (kind in listOf("open", "cut", "coded", "part", "false")) {
          val sdk = at("$far/$kind", map("connect", 1000, "idle", 1000), mapOf())
          assertEquals(if (kind in listOf("part", "false")) null else held, turned(sdk, read, null), kind)
        }
        val broken = SequenceInputStream(ByteArrayInputStream(WHY), object : InputStream() {
          override fun read(): Int = throw IOException("cut")
        })
        val supplied = via(Scripted { _, _, _ -> answer(403, map("content-type", "application/json"), broken) })
        assertEquals(held, turned(supplied, read, null), "a supplied fetch")

        // The caller gives up once the status has come.
        val patient = map("connect", 20000, "idle", 20000)
        val signal = CompletableFuture<Void?>()
        turned(FarSite.hooked(at("$far/open", patient, mapOf())) { stage, _ ->
          if ("PreResponse" == stage) signal.complete(null)
        }, read, map("signal", signal))

        val began = System.nanoTime()
        assertArrayEquals(FILE.copyOf(4), t.H(at("$far/moved", patient, mapOf()), read).bytes())
        assertTrue(System.nanoTime() - began < 10_000_000_000L, "it waited for the redirect's text")
      }

      add("a file that is not ready is asked for again by the same request, and no cache keeps that answer") {
        for (on in listOf(listOf(), listOf("cache"))) {
          if (!on.all(::featured)) continue
          val asked = mutableListOf<Any?>()
          val s = Scripted { u, d, n ->
            asked.add(listOf(u, d["method"], LinkedHashMap(t.sub(d, "headers"))))
            if (n > 2) answer(200, typed(read), FILE)
            else answer(202, map("content-type", "application/json", "retry-after", "0"), "{}")
          }
          val sdk = at("http://api.test", mapOf(), map("system", map("fetch", s.fetch),
            "feature", on.associateWith { map("active", true) }))
          assertArrayEquals(FILE, t.H(sdk, read).bytes())
          assertEquals(listOf(3, 1), listOf(asked.size, asked.distinct().size))
        }
      }

      add("A11: a redirect's body is released, followed or refused") {
        val released = java.util.Collections.synchronizedList(mutableListOf<String>())
        val body = { name: String ->
          object : ByteArrayInputStream(ByteArray(1)) {
            override fun close() {
              released.add(name)
            }
          }
        }
        val hop = Scripted { u, _, _ ->
          if (u.endsWith("/g")) answer(200, typed(read), FILE)
          else answer(302, map("location", "/g"), body("hop"))
        }
        assertArrayEquals(FILE, t.H(via(hop), read).bytes())
        val away = Scripted { _, _, _ -> answer(302, map("location", "http://elsewhere.test/f"), body("away")) }
        assertEquals("binary_redirect_refused", t.refused { t.H(via(away), read).bytes() }.code)
        assertEquals(listOf("hop", "away"), released.toList())
      }
    }

    if (multi != null) {
      add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails") {
        val field = (t.sub(multi.point, "body")["fields"] as List<Map<String, Any?>>)
          .first { true == it["binary"] }
        redirected(multi) { _, source ->
          val data = LinkedHashMap(t.params(multi.point))
          data.putAll(select(multi))
          data[field["name"] as String] = source
          data
        }
      }
    }

    if (write != null) {
      add("H34: a plain operation sending a file as \$body follows a 307 or 308 by the upload rule, or fails") {
        redirected(write) { _, source ->
          val data = LinkedHashMap(t.params(write.point))
          data.putAll(select(write))
          data["\$body"] = source
          data
        }
      }
    }

    if (own != null) {
      add("an upload answered before it was read whole ends with that answer") {
        // More than the sockets take at once.
        val large = ByteArray(1 shl 24)
        val base = rawBase(::unread)
        for (status in listOf(413, 200)) {
          for (opts in if (t.has("stream")) listOf(null, map("size", large.size), map()) else listOf(null)) {
            val sdk = at(base + (if (200 == status) "/done" else ""), mapOf(), mapOf())
            val got = try {
              t.H(sdk, own).put(if (opts == null) large else
                sdk.binary.stream(ByteArrayInputStream(large), opts))
              200
            } catch (err: SdkError) {
              err.status
            }
            // Elsewhere than on Linux a reset can take the answer with it before it is read.
            assertTrue(status == got ||
              (-1 == got && !System.getProperty("os.name").startsWith("Linux")), "$opts $got")
          }
        }
      }

      add("an upload from memory runs on past the connect limit while it moves") {
        val sent = java.util.concurrent.ConcurrentHashMap<String, String>()
        val base = rawBase { slow(it, sent) }
        val text = "line\n".repeat(CUT / 5)
        together(*mapOf("bytes" to WHOLE.copyOf(CUT), "text" to text).map { (form, source) ->
          {
            t.H(at("$base/late/$form", map("connect", 1000, "idle", 20000), mapOf()), own).put(source)
            assertEquals(t.sha("sha-256", source as? ByteArray ?: text.toByteArray()), sent[form])
            val never = at("$base/never", map("connect", 20000, "idle", 300), mapOf())
            lapses("idle", 300) { t.H(never, own).put(source) }
          }
        }.toTypedArray())
      }

      add("an upload from memory ends with its caller's signal") {
        val large = ByteArray(1 shl 24)
        val signal = CompletableFuture<Void?>()
        val took = CompletableFuture<Int>()
        // Reads bit by bit, and has the call given up on by the first of them.
        val base = rawBase { socket ->
          var all = 0
          val buf = ByteArray(1 shl 16)
          try {
            socket.use { one ->
              var n = one.getInputStream().read(buf)
              while (0 < n) {
                all += n
                signal.complete(null)
                Thread.sleep(10)
                n = one.getInputStream().read(buf)
              }
            }
          } catch (e: IOException) {
            // The client went first.
          }
          took.complete(all)
        }
        val h = t.H(at(base, map("connect", 20000, "idle", 20000), mapOf()), own)
        val err = t.refused { h.put(large, null, map("signal", signal)) }
        assertEquals("request_aborted", err.code, err.message)
        val all = took.get(20, TimeUnit.SECONDS)
        assertTrue(all < large.size, "$all bytes arrived")
      }

      add("a connection that is never made ends at the connect limit") {
        val base = rawBase(::mute).replace("http:", "https:")
        for (on in listOf(listOf(), listOf("timeout"), listOf("retry", "timeout"))) {
          if (!on.all(::featured)) continue
          // A project can have retry on, which would send a stream again.
          val features = linkedMapOf<String, Any?>()
          if (featured("retry")) features["retry"] = map("active", false)
          on.associateWithTo(features) { map("active", true) }
          val sdk = at(base, map("connect", 300, "idle", 20000), map("feature", features))
          val forms = mutableListOf<Any>(FILE)
          if (t.has("stream")) forms.add(sdk.binary.stream(ByteArrayInputStream(FILE), map("size", FILE.size)))
          for (form in forms) lapses("connect", 300) { t.H(sdk, own).put(form) }
        }
      }

      add("a supplied fetch has the time that an upload from memory may take") {
        val late = Scripted { _, _, _ ->
          Thread.sleep(400)
          answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
        }
        for (idle in listOf(20000, 0)) t.H(via(late, map("connect", 100, "idle", idle)), own).put(FILE)
        val never = Scripted { _, _, _ -> Thread.sleep(20000) }
        lapses("idle", 200) { t.H(via(never, map("connect", 100, "idle", 200)), own).put(FILE) }
        if (read != null) {
          lapses("connect", 100) { t.H(via(never, map("connect", 100, "idle", 20000)), read).bytes() }
        }
      }

      add("a call that a limit ends lets its connection go, with a signal or without") {
        for (signal in listOf(null, java.util.concurrent.CompletableFuture<Any?>())) {
          val gone = CountDownLatch(1)
          val base = rawBase {
            mute(it)
            gone.countDown()
          }
          val sdk = at(base, map("connect", 300, "idle", 300), mapOf())
          lapses("idle", 300) { t.H(sdk, own).put(FILE, null, map("signal", signal)) }
          assertTrue(gone.await(20, TimeUnit.SECONDS), "its connection is held, signal $signal")
        }
      }
    }
    return out
  }

  // A request that carries a file follows a 307 or 308 by the upload rule,
  // or fails; the redirect is never its answer.
  private fun redirected(slot: BinaryTest.Slot,
    data: (ProjectNameSDK, Any?) -> MutableMap<String, Any?>) {
    for (status in listOf(307, 308)) {
      val near = Scripted { u, _, _ ->
        if (u.endsWith("/moved")) answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
        else answer(status, map("location", "/moved"), "")
      }
      val sdk = via(near)
      val source: Any = if (t.has("fs")) {
        val dir = t.tmpdir()
        Files.write(dir.resolve("up.bin"), FILE)
        sdk.binary.path(dir.resolve("up.bin").toString())
      } else {
        sdk.binary.bytes(FILE)
      }
      entityCall(slot, sdk, data(sdk, source))
      assertEquals(2, near.calls(), status.toString())
      assertTrue(near.urls[1].endsWith("/moved"), near.urls[1])
      assertEquals(near.sizes[0], near.sizes[1], status.toString())
      assertTrue(FILE.size <= near.sizes[1], status.toString())

      for (location in listOf("https://elsewhere.test/moved", null)) {
        val far = Scripted { _, _, _ ->
          answer(status, if (location == null) map() else map("location", location), "")
        }
        val other = via(far)
        val err = t.refused { entityCall(slot, other, data(other, other.binary.bytes(FILE))) }
        assertEquals("binary_redirect_refused", err.code, "$status $location")
        assertEquals(1, far.calls())
      }
    }
  }

  companion object {
    private fun drain(body: Any?): Int = when (body) {
      is InputStream -> try {
        body.use { it.readAllBytes().size }
      } catch (e: IOException) {
        throw RuntimeException(e)
      }
      is ByteArray -> body.size
      null -> 0
      else -> body.toString().toByteArray(Charsets.UTF_8).size
    }

    fun answer(status: Int, headers: Map<String, Any?>, body: Any?): MutableMap<String, Any?> {
      val out = linkedMapOf<String, Any?>("status" to status,
        "statusText" to (if (200 == status) "OK" else "Status $status"))
      out["headers"] = headers.entries.associateTo(linkedMapOf<String, Any?>()) { it.key.lowercase() to it.value }
      if (204 != status && 304 != status && body != null) {
        out["body"] = when (body) {
          is ByteArray -> ByteArrayInputStream(body)
          is String -> ByteArrayInputStream(body.toByteArray(Charsets.UTF_8))
          else -> body
        }
      }
      return out
    }

    fun map(vararg pairs: Any?): MutableMap<String, Any?> {
      val out = linkedMapOf<String, Any?>()
      var i = 0
      while (i < pairs.size) {
        out[pairs[i] as String] = pairs[i + 1]
        i += 2
      }
      return out
    }
  }
}

internal fun stalled(never: CountDownLatch) = object : InputStream() {
  override fun read(): Int {
    never.await(30, TimeUnit.SECONDS)
    return -1
  }
}

internal fun endsAtOnce(t: BinaryTest, never: CountDownLatch, call: (MutableMap<String, Any?>) -> Any?) {
  val signal = CompletableFuture<Void>().completeOnTimeout(null, 30, TimeUnit.MILLISECONDS)
  val began = System.nanoTime()
  val err = t.refused { call(linkedMapOf("signal" to signal)) }
  never.countDown()
  assertEquals("request_aborted", err.code)
  assertTrue(System.nanoTime() - began < 5_000_000_000L, "the call waited for its stream")
}
