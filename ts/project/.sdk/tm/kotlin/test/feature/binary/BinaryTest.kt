package KOTLINPACKAGE.sdktest

// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity.

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.PrintWriter
import java.io.StringWriter
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.net.InetSocketAddress
import java.net.URI
import java.net.URLEncoder
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.stream.Stream
import java.util.zip.GZIPOutputStream

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.feature.TestFeature
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.struct.Struct

private const val ETAG = "\"v1\""
private const val SIZE = 70000
private const val STORE = 1000
private const val NO_SLOT = "this SDK declares no binary slot"

private const val NO_READ = "this SDK declares no binary slot to read"

private const val NO_ARGUMENT = "this SDK declares no binary slot that takes an argument outside its path"

private const val NO_SESSION = "this SDK declares no upload session"

private const val ONLY_SESSIONS = "this SDK declares no binary slot, only upload sessions"

@Suppress("UNCHECKED_CAST")
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class BinaryTest {

  private class Arrived(val method: String, val url: String, val headers: Map<String, String>,
    val body: ByteArray)

  internal class Slot(val entity: String, val accessor: Method, val slot: String, val op: String,
    val point: Map<String, Any?>)

  internal class Case(val name: String, val run: () -> Unit)

  private var server: HttpServer? = null
  private var base = ""
  @Volatile private var fault: String? = null
  @Volatile private var fileName = "take.bin"
  @Volatile private var stalled = CountDownLatch(1)
  private val files = linkedMapOf<String, ByteArray>()
  private val arrivals = mutableListOf<Arrived>()
  // Requests whose headers arrived, counted before their bodies are read.
  private val started = AtomicInteger()
  private var ran = 0
  private var failed = 0

  private val probe = client()

  internal fun config(): Map<String, Any?> = probe.getRootCtx().config!!

  // The plugins this SDK was generated with, as the active feature holds them.
  private val plugins: List<String> = (probe.binaryFeature as BinaryFeature).plugins()

  internal fun has(plugin: String) = plugins.contains(plugin)

  // The listener finds a file by its route, to which a project may add a prefix.
  internal fun client(opts: Map<String, Any?> = mapOf(), sdkopts: Map<String, Any?> = mapOf()):
    ProjectNameSDK {
    val binary = LinkedHashMap(opts)
    binary["active"] = true
    val options = linkedMapOf<String, Any?>("auth" to mapOf("active" to false),
      "path" to mapOf("prefix" to "", "suffix" to ""))
    options.putAll(sdkopts)
    options["base"] = if ("" == base) "http://127.0.0.1:1" else base
    options["feature"] = linkedMapOf<String, Any?>("binary" to binary)
    return ProjectNameSDK(RunnerSupport.atPath(options))
  }

  internal fun accessors(): Map<String, Method> {
    val out = sortedMapOf<String, Method>()
    val entities = config()["entity"] as Map<String, Any?>
    for (m in ProjectNameSDK::class.java.methods) {
      if (1 != m.parameterCount || !Map::class.java.isAssignableFrom(m.parameterTypes[0]) ||
        !SdkEntity::class.java.isAssignableFrom(m.returnType)) {
        continue
      }
      val ent = try {
        m.invoke(probe, *arrayOf<Any?>(null)) as? SdkEntity
      } catch (e: Exception) {
        null
      } ?: continue
      if (entities.containsKey(ent.name)) out[ent.name] = m
    }
    return out
  }

  // The match and data a call on the point needs: its path parameters and the
  // fields its selector requires.
  internal fun params(point: Map<String, Any?>): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (part in point["parts"] as? List<*> ?: listOf<Any?>()) {
      for (m in Regex("\\{([^{}/]+)\\}").findAll(part.toString())) out[m.groupValues[1]] = "p1"
    }
    for (key in sub(point, "select")["exist"] as? List<*> ?: listOf<Any?>()) {
      out.putIfAbsent(key.toString(), "p1")
    }
    return out
  }

  private fun urlOf(point: Map<String, Any?>): String =
    (point["parts"] as? List<*> ?: listOf<Any?>())
      .joinToString("") { "/" + it.toString().replace(Regex("\\{[^{}/]+\\}"), "p1") }.split('?', '#').first()

  internal fun sub(node: Any?, key: String): Map<String, Any?> =
    (node as? Map<String, Any?>)?.get(key) as? Map<String, Any?> ?: emptyMap()

  internal fun points(entity: String, opname: String): List<Map<String, Any?>> =
    points(sub(sub(config(), "entity")[entity], "op"), opname)

  private fun points(ops: Map<String, Any?>, opname: String): List<Map<String, Any?>> =
    (sub(ops, opname)["points"] as? List<*> ?: listOf<Any?>()).map { it as Map<String, Any?> }

  internal fun rawBinary(part: Map<String, Any?>): Boolean =
    "raw" == part["kind"] && true == part["binary"]

  internal fun slotName(point: Map<String, Any?>): String =
    sub(point, "select")["\$action"]?.toString() ?: ""

  // The slots as the generator defines them: a raw binary load reads one, a
  // raw binary update, patch or create writes one, and an unnamed write is a
  // slot only beside an unnamed read. Beside them, multipart bodies with a file.
  internal fun slots(): Map<String, List<Slot>> {
    val read = mutableListOf<Slot>()
    val write = mutableListOf<Slot>()
    val multipart = mutableListOf<Slot>()
    val entities = config()["entity"] as Map<String, Any?>
    for ((ename, accessor) in accessors()) {
      val ops = sub(entities[ename], "op")
      val reads = mutableListOf<String>()
      for (point in points(ops, "load")) {
        if (rawBinary(sub(point, "response"))) {
          reads.add(slotName(point))
          read.add(Slot(ename, accessor, slotName(point), "load", point))
        }
      }
      val written = mutableListOf<String>()
      for (opname in listOf("update", "patch", "create")) {
        for (point in points(ops, opname)) {
          val slot = slotName(point)
          if (rawBinary(sub(point, "body")) && slot !in written && ("" != slot || "" in reads)) {
            written.add(slot)
            write.add(Slot(ename, accessor, slot, opname, point))
          }
        }
      }
      for (opname in listOf("create", "patch", "update")) {
        for (point in points(ops, opname)) {
          val rb = sub(point, "body")
          if ("multipart" == rb["kind"] &&
            (rb["fields"] as? List<*>)?.any { true == (it as? Map<*, *>)?.get("binary") } == true) {
            multipart.add(Slot(ename, accessor, slotName(point), opname, point))
          }
        }
      }
    }
    return linkedMapOf("read" to read, "write" to write, "multipart" to multipart)
      .mapValues { (_, found) -> found.filter { arguer.reached(it) } }
  }

  // A handle, by reflection: an SDK whose model has no slot ships no handle.
  internal inner class H(sdk: ProjectNameSDK, slot: Slot, match: Map<String, Any?>? = null) {
    val ent: SdkEntity = slot.accessor.invoke(sdk, *arrayOf<Any?>(null)) as SdkEntity
    val handle: Any

    init {
      if (match == null) ent.data(arguer.held(slot))
      ent.match(match ?: arguer.held(slot))
      handle = if ("" == slot.slot) call(ent, "binary", arrayOf())!!
      else call(ent, "binary", arrayOf(String::class.java), slot.slot)!!
    }

    fun bytes(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): ByteArray =
      call(handle, "bytes", arrayOf(Map::class.java, Map::class.java), opts, ctrl) as ByteArray

    fun stream(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): InputStream =
      call(handle, "stream", arrayOf(Map::class.java, Map::class.java), opts, ctrl) as InputStream

    fun pipe(sink: Any?): Any? = call(handle, "pipe",
      arrayOf(Any::class.java, Map::class.java, Map::class.java), sink, null, null)

    fun save(path: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): Any? =
      call(handle, "save", arrayOf(Any::class.java, Map::class.java, Map::class.java), path, opts,
        ctrl)

    fun saveInto(dir: Any?, opts: Map<String, Any?>? = null): Any? = call(handle, "saveInto",
      arrayOf(Any::class.java, Map::class.java, Map::class.java), dir, opts, null)

    fun put(source: Any?, opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): Any? =
      call(handle, "put", arrayOf(Any::class.java, Map::class.java, Map::class.java), source, opts,
        ctrl)

    fun info(): Map<String, Any?> = call(handle, "info", arrayOf()) as Map<String, Any?>

    fun token(): Map<String, Any?>? = call(handle, "token", arrayOf()) as Map<String, Any?>?
  }

  internal fun call(target: Any, method: String, types: Array<Class<*>>, vararg args: Any?): Any? =
    try {
      target.javaClass.getMethod(method, *types).invoke(target, *args)
    } catch (e: InvocationTargetException) {
      throw e.cause ?: e
    }

  internal fun refused(run: () -> Unit): SdkError {
    try {
      run()
    } catch (err: SdkError) {
      return err
    }
    fail<Unit>("expected a refusal")
    throw IllegalStateException()
  }

  internal fun num(v: Any?): Long = (v as Number).toLong()

  internal fun sha(alg: String, body: ByteArray): String = alg + "=:" +
    Base64.getEncoder().encodeToString(MessageDigest.getInstance(alg.uppercase()).digest(body)) + ":"

  private fun file(url: String): ByteArray = synchronized(files) {
    files.getOrPut(url) { ByteArray(SIZE) { i -> ((i * 7 + url.length) and 255).toByte() } }
  }

  private fun arrived(): List<Arrived> = synchronized(arrivals) { arrivals.toList() }

  // Every temporary directory a case makes, removed when the suite ends.
  private val tmpdirs = java.util.Collections.synchronizedList(mutableListOf<Path>())

  internal fun tmpdir(): Path = Files.createTempDirectory("binary-test-").also { tmpdirs.add(it) }

  private fun removeTmpdirs() {
    synchronized(tmpdirs) {
      for (dir in tmpdirs) {
        try {
          Files.walk(dir).use { walk ->
            for (p in walk.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(p)
          }
        } catch (e: Exception) {
          // Left for the system's own cleanup.
        }
      }
      tmpdirs.clear()
    }
  }

  internal fun listing(dir: Path): List<String> =
    Files.list(dir).use { s -> s.map { it.fileName.toString() }.sorted().toList() }

  // A transport that answers with the listener's headers and fewer bytes than
  // they declare, as a reader: the response `stream` of the transport contract.
  private fun shortFetch(): Map<String, Any?> {
    val fetch = java.util.function.BiFunction<String, MutableMap<String, Any?>, Any?> { url, _ ->
      val res = HttpClient.newHttpClient().send(HttpRequest.newBuilder(URI.create(url)).GET().build(),
        HttpResponse.BodyHandlers.ofByteArray())
      val headers = linkedMapOf<String, Any?>()
      res.headers().map().forEach { (k, v) -> headers[k.lowercase()] = v[0] }
      val all = res.body()
      linkedMapOf<String, Any?>("status" to res.statusCode(), "statusText" to "OK",
        "headers" to headers, "stream" to ByteArrayInputStream(all.copyOf(all.size - 1)))
    }
    return linkedMapOf("system" to linkedMapOf<String, Any?>("fetch" to fetch))
  }

  // A transport that keeps each fetch definition it is handed, then sends it.
  private fun recording(defs: MutableList<MutableMap<String, Any?>>): Map<String, Any?> {
    val fetch = java.util.function.BiFunction<String, MutableMap<String, Any?>, Any?> { url, def ->
      defs.add(def)
      val body = def["body"]
      val bytes = when (body) {
        is ByteArray -> body
        is InputStream -> body.readAllBytes()
        null -> ByteArray(0)
        else -> body.toString().toByteArray(Charsets.UTF_8)
      }
      val req = HttpRequest.newBuilder(URI.create(url)).method((def["method"] ?: "GET").toString(),
        HttpRequest.BodyPublishers.ofByteArray(bytes))
      for ((k, v) in sub(def, "headers")) {
        if (v is String && k.lowercase() !in listOf("content-length", "host", "connection")) {
          req.setHeader(k, v)
        }
      }
      val res = HttpClient.newHttpClient().send(req.build(), HttpResponse.BodyHandlers.ofByteArray())
      val headers = linkedMapOf<String, Any?>()
      res.headers().map().forEach { (k, v) -> headers[k.lowercase()] = v[0] }
      linkedMapOf<String, Any?>("status" to res.statusCode(), "statusText" to "OK",
        "headers" to headers, "body" to String(res.body(), Charsets.UTF_8))
    }
    return linkedMapOf("system" to linkedMapOf<String, Any?>("fetch" to fetch))
  }

  private fun readCases(slot: Slot): List<Case> {
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val url = urlOf(slot.point)
    val out = mutableListOf<Case>()
    val add = { name: String, run: () -> Unit -> out.add(Case("$label: $name", run)) }

    add("bytes() reads the whole file, verified") {
      val h = H(client(), slot)
      assertArrayEquals(file(url), h.bytes())
      val info = h.info()
      assertEquals(SIZE.toLong(), num(info["size"]))
      assertEquals(ETAG, info["etag"])
      assertEquals("take.bin", info["name"])
      assertEquals(has("digest"), sub(info, "digest")["verified"])
      assertEquals("identity", arrived()[0].headers["accept-encoding"])
    }

    add("bytes() reads a range { start, length }") {
      val h = H(client(), slot)
      val got = h.bytes(linkedMapOf("range" to linkedMapOf("start" to 10, "length" to 5)))
      assertArrayEquals(file(url).copyOfRange(10, 15), got)
      assertEquals("bytes=10-14", arrived()[0].headers["range"])
      val range = sub(h.info(), "range")
      assertEquals(listOf(10L, 14L, SIZE.toLong()),
        listOf(num(range["start"]), num(range["end"]), num(range["total"])))
    }

    add("bytes() reads a range { last }") {
      val h = H(client(), slot)
      assertArrayEquals(file(url).copyOfRange(SIZE - 4, SIZE),
        h.bytes(linkedMapOf("range" to linkedMapOf("last" to 4))))
    }

    add("a range the server ignores is refused, unless taken whole") {
      fault = "norange"
      val h = H(client(), slot)
      assertEquals("binary_range_ignored", refused {
        h.bytes(linkedMapOf("range" to linkedMapOf("start" to 0, "length" to 4)))
      }.code)
      assertEquals(SIZE, h.bytes(linkedMapOf("range" to linkedMapOf("start" to 0, "length" to 4),
        "acceptWhole" to true)).size)
    }

    add("a 206 for another range is refused") {
      fault = "badrange"
      val h = H(client(), slot)
      assertEquals("binary_truncated", refused {
        h.bytes(linkedMapOf("range" to linkedMapOf("start" to 0, "length" to 4)))
      }.code)
    }

    add("an invalid range is refused before any request") {
      val h = H(client(), slot)
      assertEquals("binary_range_invalid", refused {
        h.bytes(linkedMapOf("range" to linkedMapOf("start" to -1, "length" to 4)))
      }.code)
      assertEquals(0, arrived().size)
    }

    add("an undeclared media type is refused") {
      fault = "wrongtype"
      val h = H(client(), slot)
      assertEquals("binary_type_unexpected", refused { h.bytes() }.code)
    }

    add("a compressed answer is refused") {
      fault = "gzip"
      val h = H(client(), slot)
      assertEquals("binary_type_unexpected", refused { h.bytes() }.code)
    }

    add("fewer bytes than declared is a failed transfer") {
      val h = H(client(mapOf(), shortFetch()), slot)
      assertEquals("binary_truncated", refused { h.bytes() }.code)
    }

    add("past limit.buffer is refused in memory") {
      val h = H(client(mapOf(), linkedMapOf("limit" to mapOf("buffer" to 100))), slot)
      assertEquals("binary_too_large", refused { h.bytes() }.code)
    }

    add("past limit.buffer with no declared length is refused as it arrives") {
      fault = "chunked"
      val h = H(client(mapOf(), linkedMapOf("limit" to mapOf("buffer" to 100))), slot)
      assertEquals("binary_too_large", refused { h.bytes() }.code)
    }

    add("a digest that does not match fails closed") {
      fault = "corrupt"
      val h = H(client(), slot)
      if (has("digest")) {
        assertEquals("binary_digest_mismatch", refused { h.bytes() }.code)
      } else {
        h.bytes()
        assertEquals(false, sub(h.info(), "digest")["verified"])
      }
    }

    add("a SHA-512 Content-Digest is verified") {
      fault = "sha512"
      val h = H(client(), slot)
      h.bytes()
      assertEquals(mapOf("algorithm" to "sha-512", "verified" to has("digest")),
        sub(h.info(), "digest"))
    }

    add("digest.required refuses a file with no digest") {
      fault = "nodigest"
      val h = H(client(linkedMapOf("digest" to mapOf("required" to true))), slot)
      assertEquals("binary_digest_required", refused { h.bytes() }.code)
    }

    add("read: false refuses before any request") {
      val h = H(client(linkedMapOf("read" to false)), slot)
      assertEquals("binary_denied", refused { h.bytes() }.code)
      if (has("fs")) {
        val dir = tmpdir()
        Files.writeString(dir.resolve("kept.bin"), "mine")
        assertEquals("binary_denied", refused { h.save(dir.resolve("kept.bin")) }.code)
      }
      assertEquals(0, arrived().size)
    }

    add("progress reports the count, and once at the end") {
      val seen = mutableListOf<Map<String, Any?>>()
      val h = H(client(), slot)
      h.bytes(null, linkedMapOf("progress" to { p: Map<String, Any?> -> seen.add(p); Unit }))
      assertFalse(seen.isEmpty())
      val p = seen.last()
      assertEquals(slot.slot, p["slot"])
      assertEquals("read", p["direction"])
      assertEquals(SIZE.toLong(), num(p["count"]))
      assertEquals(SIZE.toLong(), num(p["total"]))
      assertEquals(1L, num(p["attempt"]))
      assertEquals(false, p["restarted"])
    }

    add("a progress callback that throws changes nothing") {
      val h = H(client(), slot)
      assertArrayEquals(file(url), h.bytes(null, linkedMapOf("progress" to { _: Map<String, Any?> ->
        throw IllegalStateException("the caller's progress broke")
      })))
      assertEquals(1, arrived().size)
    }

    if (has("stream")) {
      add("stream() yields the file a chunk at a time") {
        val h = H(client(), slot)
        val reader = h.stream()
        assertArrayEquals(file(url), reader.readAllBytes())
        val info = call(reader, "getInfo", arrayOf()) as Map<String, Any?>
        assertEquals(SIZE.toLong(), num(info["size"]))
      }

      add("stream() fails on its last read when bytes are missing") {
        val h = H(client(mapOf(), shortFetch()), slot)
        val reader = h.stream()
        assertEquals("binary_truncated", refused { reader.readAllBytes() }.code)
      }

      add("pipe() writes into a callback and an OutputStream") {
        val h = H(client(), slot)
        val got = ByteArrayOutputStream()
        assertSame(h.ent, h.pipe({ c: ByteArray -> got.writeBytes(c) }))
        assertArrayEquals(file(url), got.toByteArray())
        val written = ByteArrayOutputStream()
        h.pipe(written)
        assertArrayEquals(file(url), written.toByteArray())
      }
    } else {
      add("stream() and pipe() name the stream plugin") {
        val h = H(client(), slot)
        for (err in listOf(refused { h.stream() }, refused { h.pipe({ _: ByteArray -> }) })) {
          assertEquals("binary_feature_inactive", err.code)
          assertTrue(err.message!!.contains("stream plugin"), err.message)
        }
      }
    }

    val posix = !System.getProperty("os.name").lowercase().contains("win")

    if (has("fs")) {
      for ((kind, unit) in listOf("ASCII" to "a", "multi-byte" to "\u20ac")) {
        add("save() to a 255-byte $kind name completes and leaves no partial") {
          val dir = tmpdir()
          val name = unit.repeat(255 / unit.toByteArray(Charsets.UTF_8).size)
          try {
            Files.delete(Files.createFile(dir.resolve(name)))
          } catch (e: Exception) {
            org.junit.jupiter.api.Assumptions.abort<Unit>("this file system cannot hold a 255-byte name")
          }
          val h = H(client(), slot)
          h.save(dir.resolve(name).toString())
          assertArrayEquals(file(url), Files.readAllBytes(dir.resolve(name)))
          assertEquals(listOf(name), listing(dir))
        }
      }

      add("save() writes the file whole, owner-only, and never over one") {
        val dir = tmpdir()
        val target = dir.resolve("out.bin")
        val h = H(client(), slot)
        assertSame(h.ent, h.save(target))
        assertArrayEquals(file(url), Files.readAllBytes(target))
        if (posix) {
          assertEquals("rw-------",
            PosixFilePermissions.toString(Files.getPosixFilePermissions(target)))
        }
        Files.writeString(target, "mine")
        synchronized(arrivals) { arrivals.clear() }
        assertEquals("binary_exists", refused { h.save(target.toString()) }.code)
        assertEquals("mine", Files.readString(target))
        assertEquals(0, arrived().size, "an existing file is refused before any request")
        h.save(target, linkedMapOf("overwrite" to true))
        assertArrayEquals(file(url), Files.readAllBytes(target))
        assertEquals(listOf("out.bin"), listing(dir))
      }

      add("save() never writes through a link") {
        val dir = tmpdir()
        val aim = dir.resolve("aim.txt")
        Files.writeString(aim, "kept")
        val link = dir.resolve("link.bin")
        val linked = try {
          Files.createSymbolicLink(link, aim)
          true
        } catch (e: Exception) {
          false
        }
        if (linked) {
          val h = H(client(), slot)
          assertEquals("binary_path_refused",
            refused { h.save(link, linkedMapOf("overwrite" to true)) }.code)
          assertEquals("kept", Files.readString(aim))
          assertEquals(0, arrived().size, "a link is refused before any request")
        }
      }

      add("a failed save leaves no partial file") {
        val dir = tmpdir()
        val h = H(client(mapOf(), shortFetch()), slot)
        assertEquals("binary_truncated", refused { h.save(dir.resolve("x.bin")) }.code)
        assertEquals(listOf<String>(), listing(dir))
      }

      add("an undeclared length past size.max fails, and leaves no partial file") {
        fault = "chunked"
        val dir = tmpdir()
        val h = H(client(linkedMapOf("size" to mapOf("max" to 100))), slot)
        assertEquals("binary_too_large", refused { h.save(dir.resolve("x.bin")) }.code)
        assertEquals(listOf<String>(), listing(dir))
      }

      add("a cancelled save leaves no partial file") {
        fault = "stall"
        val dir = tmpdir()
        val signal = java.util.concurrent.CompletableFuture<Any?>()
        val h = H(client(), slot)
        val progress: (Map<String, Any?>) -> Unit = { signal.cancel(true) }
        val err = refused {
          h.save(dir.resolve("x.bin"), null, linkedMapOf("signal" to signal, "progress" to progress))
        }
        assertEquals("request_aborted", err.code)
        assertEquals(listOf<String>(), listing(dir))
      }

      for ((given, expected) in listOf("../../etc/passwd" to "passwd", "/abs/x.wav" to "x.wav",
        "C:\\dir\\y.wav" to "y.wav", "CON.wav" to "_CON.wav", "a\u0001b\r\n.wav" to "ab.wav",
        ".." to null)) {
        add("saveInto() makes the name " + given.replace(Regex("[\\r\\n\\x01]"), "?") + " safe") {
          fileName = given
          val dir = tmpdir()
          val h = H(client(), slot)
          if (expected == null) {
            assertEquals("binary_path_refused", refused { h.saveInto(dir) }.code)
            h.saveInto(dir.toString(), linkedMapOf("name" to "mine.bin"))
            assertEquals(listOf("mine.bin"), listing(dir))
          } else {
            h.saveInto(dir)
            assertEquals(listOf(expected), listing(dir))
            assertArrayEquals(file(url), Files.readAllBytes(dir.resolve(expected)))
          }
        }
      }
    } else {
      add("save() and saveInto() name the fs plugin") {
        val h = H(client(), slot)
        for (err in listOf(refused { h.save("x") }, refused { h.saveInto(".") })) {
          assertEquals("binary_feature_inactive", err.code)
          assertTrue(err.message!!.contains("fs plugin"), err.message)
        }
      }
    }
    return out
  }

  private fun writeCases(slot: Slot): List<Case> {
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val out = mutableListOf<Case>()
    val add = { name: String, run: () -> Unit -> out.add(Case("$label: $name", run)) }
    val content = ("RIFF\u0000\u00ff$label\r\n--").toByteArray(Charsets.ISO_8859_1)

    add("put() sends bytes and resolves to the entity") {
      val sdk = client()
      val h = H(sdk, slot)
      assertSame(h.ent, h.put(sdk.binary.bytes(content)))
      assertArrayEquals(content, arrived()[0].body)
      assertEquals("\"v2\"", h.info()["etag"])
    }

    add("a progress callback that throws changes nothing, uploading") {
      val sdk = client()
      val h = H(sdk, slot)
      assertSame(h.ent, h.put(sdk.binary.bytes(content), null, linkedMapOf("progress" to
        { _: Map<String, Any?> -> throw IllegalStateException("the caller's progress broke") })))
      assertEquals(1, arrived().size)
      assertArrayEquals(content, arrived()[0].body)
    }

    add("a string is content, never a path") {
      val h = H(client(), slot)
      h.put("/etc/passwd")
      assertEquals("/etc/passwd", String(arrived()[0].body, Charsets.UTF_8))
    }

    add("put() is conditional") {
      val sdk = client()
      val h = H(sdk, slot)
      assertEquals(412, refused {
        h.put(sdk.binary.bytes(content), linkedMapOf("ifMatch" to "\"other\""))
      }.status)
      h.put(sdk.binary.bytes(content), linkedMapOf("ifMatch" to ETAG))
      assertEquals(ETAG, arrived()[1].headers["if-match"])
      assertEquals(412, refused {
        h.put(sdk.binary.bytes(content), linkedMapOf("ifNoneMatch" to "*"))
      }.status)
    }

    add("write: false refuses before any request, by handle and by operation") {
      val sdk = client(linkedMapOf("write" to false))
      val h = H(sdk, slot)
      assertEquals("binary_denied", refused { h.put(sdk.binary.bytes(content)) }.code)
      val data = params(slot.point)
      if ("" != slot.slot) data["\$action"] = slot.slot
      data["\$body"] = sdk.binary.bytes(content)
      assertEquals("binary_denied", refused {
        call(h.ent, slot.op, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null)
      }.code)
      assertEquals(0, arrived().size)
    }

    if (has("digest")) {
      add("put() sends a digest of the content") {
        val sdk = client()
        val h = H(sdk, slot)
        h.put(sdk.binary.bytes(content), linkedMapOf("digest" to "sha-256"))
        assertEquals(sha("sha-256", content), arrived()[0].headers["repr-digest"])
      }
    }

    if (has("fs")) {
      add("a file upload is marked a transfer, with a reopen for another attempt") {
        val up = tmpdir().resolve("again.bin")
        Files.write(up, content)
        val defs = mutableListOf<MutableMap<String, Any?>>()
        val sdk = client(mapOf(), recording(defs))
        val h = H(sdk, slot)
        h.put(sdk.binary.path(up))
        assertEquals("write", sub(defs[0], "transfer")["direction"])
        val reopen = defs[0]["reopen"]
        assertTrue(reopen is Function0<*>, reopen.toString())
        ((reopen as Function0<*>)() as InputStream).use { assertArrayEquals(content, it.readAllBytes()) }
      }

      add("put() streams a file named in code") {
        val up = tmpdir().resolve("up.bin")
        Files.write(up, content)
        val sdk = client()
        val h = H(sdk, slot)
        val seen = mutableListOf<Map<String, Any?>>()
        h.put(sdk.binary.path(up), null,
          linkedMapOf("progress" to { p: Map<String, Any?> -> seen.add(p); Unit }))
        assertArrayEquals(content, arrived()[0].body)
        assertEquals(content.size.toString(), arrived()[0].headers["content-length"])
        assertEquals(content.size.toLong(), num(seen.last()["count"]))
      }

      add("a failed upload of a file carries neither its bytes nor its path") {
        val up = tmpdir().resolve("secret-name.bin")
        Files.write(up, content)
        val sdk = client()
        val h = H(sdk, slot)
        val err = refused {
          h.put(sdk.binary.path(up.toString()), linkedMapOf("ifMatch" to "\"other\""))
        }
        val trace = StringWriter()
        err.printStackTrace(PrintWriter(trace))
        val text = err.toString() + err.message + Struct.jsonify(err.toMap()) + trace
        assertFalse(text.contains(label), text)
        assertFalse(text.contains("secret-name"), text)
      }
    } else {
      add("binary.path() names the fs plugin") {
        val err = refused { client().binary.path("x") }
        assertEquals("binary_feature_inactive", err.code)
        assertTrue(err.message!!.contains("fs plugin"), err.message)
      }
    }

    if (has("stream")) {
      add("put() streams a source once, and refuses it spent") {
        val sdk = client()
        val h = H(sdk, slot)
        val src = sdk.binary.stream(listOf(content.copyOfRange(0, 3),
          content.copyOfRange(3, content.size)))
        h.put(src)
        assertArrayEquals(content, arrived()[0].body)
        assertEquals("binary_source_spent", refused { h.put(src) }.code)
        assertEquals(1, started.get(), "a spent source is refused before any request")
      }

      add("a streamed upload is marked a transfer, with no reopen") {
        val defs = mutableListOf<MutableMap<String, Any?>>()
        val sdk = client(mapOf(), recording(defs))
        val h = H(sdk, slot)
        h.put(sdk.binary.stream(ByteArrayInputStream(content)))
        assertEquals("write", sub(defs[0], "transfer")["direction"])
        assertEquals(slot.slot, sub(defs[0], "transfer")["slot"])
        assertFalse(defs[0].containsKey("reopen"), "a stream was given a reopen")
      }

      add("a stream source past limit.buffer still moves, unbuffered") {
        val sdk = client(mapOf(), linkedMapOf("limit" to mapOf("buffer" to 1024)))
        val h = H(sdk, slot)
        h.put(sdk.binary.stream((0 until 64).map { i -> ByteArray(512) { i.toByte() } }))
        val body = arrived()[0].body
        assertEquals(64 * 512, body.size)
        assertEquals(63, body[64 * 512 - 1].toInt())
      }

      add("a source that fails mid-send under its transfer limits reports its own error") {
        val sdk = client(linkedMapOf("idle" to 5000, "connect" to 5000))
        val h = H(sdk, slot)
        val broken = object : InputStream() {
          private var sent = 0

          override fun read(): Int {
            val one = ByteArray(1)
            return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xff
          }

          override fun read(buf: ByteArray, off: Int, len: Int): Int {
            if (65536 <= this.sent) {
              throw java.io.IOException("the source broke mid-send")
            }
            val n = minOf(len, 65536 - this.sent)
            java.util.Arrays.fill(buf, off, off + n, 0.toByte())
            this.sent += n
            return n
          }
        }
        val err = refused { h.put(sdk.binary.stream(broken)) }
        assertEquals("binary_source_refused", err.code, err.message)
        assertFalse((err.message + Struct.jsonify(err.toMap())).contains("the source broke mid-send"),
          err.message)
        assertFalse(err.message.contains("fetch:"), "the transport's report won: " + err.message)
      }
    } else {
      add("binary.stream() names the stream plugin") {
        val err = refused { client().binary.stream(listOf<ByteArray>()) }
        assertEquals("binary_feature_inactive", err.code)
        assertTrue(err.message!!.contains("stream plugin"), err.message)
      }
    }
    return out
  }

  private fun multipartCases(slot: Slot): List<Case> {
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val field = (sub(slot.point, "body")["fields"] as List<*>)
      .map { it as Map<String, Any?> }.first { true == it["binary"] }
    val content = ("part\u0000\u00ff$label").toByteArray(Charsets.ISO_8859_1)

    return listOf(Case("$label: a multipart body carries its file part") {
      val sdk = client()
      val src = if (has("fs")) {
        val part = tmpdir().resolve("part.bin")
        Files.write(part, content)
        sdk.binary.path(part, linkedMapOf("type" to "application/octet-stream"))
      } else if (has("stream")) {
        sdk.binary.stream(ByteArrayInputStream(content), linkedMapOf("name" to "part.bin"))
      } else {
        sdk.binary.bytes(content, linkedMapOf("name" to "part.bin"))
      }
      val data = params(slot.point)
      if ("" != slot.slot) data["\$action"] = slot.slot
      data[field["name"] as String] = src
      val ent = slot.accessor.invoke(sdk, *arrayOf<Any?>(null)) as SdkEntity
      call(ent, slot.op, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null)
      val body = String(arrived()[0].body, Charsets.ISO_8859_1)
      assertTrue(body.contains("filename=\"part.bin\""), body)
      assertTrue(body.contains(String(content, Charsets.ISO_8859_1)), body)
    })
  }

  private fun cases(): List<Case> {
    val found = slots()
    return found["read"]!!.flatMap { readCases(it) } + found["write"]!!.flatMap { writeCases(it) } +
      found["multipart"]!!.flatMap { multipartCases(it) }
  }

  private fun pointOf(url: String): Map<String, Any?> {
    val found = slots()
    return (found["read"]!! + found["write"]!!).firstOrNull { urlOf(it.point) == url }?.point
      ?: emptyMap()
  }

  private fun disposition(name: String): String =
    if (Regex("[\\x20-\\x7e]*").matches(name)) {
      "attachment; filename=\"" + name.replace(Regex("([\"\\\\])"), "\\\\$1") + "\""
    } else {
      "attachment; filename*=UTF-8''" + URLEncoder.encode(name, Charsets.UTF_8).replace("+", "%20")
    }

  private fun answer(ex: HttpExchange) {
    val url = ex.requestURI.path
    started.incrementAndGet()
    val got = ex.requestBody.readAllBytes()
    val headers = linkedMapOf<String, String>()
    ex.requestHeaders.forEach { (k, v) -> headers[k.lowercase()] = v[0] }
    synchronized(arrivals) { arrivals.add(Arrived(ex.requestMethod, url, headers, got)) }
    val out = ex.responseHeaders

    if ("GET" != ex.requestMethod) {
      val ifMatch = headers["if-match"]
      val failedMatch = (ifMatch != null && ETAG != ifMatch) || "*" == headers["if-none-match"]
      val body = (if (failedMatch) "{\"error\":\"precondition\"}" else "{\"id\":\"p1\"}")
        .toByteArray(Charsets.UTF_8)
      out.set("content-type", "application/json")
      if (!failedMatch) out.set("etag", "\"v2\"")
      ex.sendResponseHeaders(if (failedMatch) 412 else 200, body.size.toLong())
      ex.responseBody.write(body)
      ex.close()
      return
    }

    val body = file(url)
    val media = sub(pointOf(url), "response")["media"]
    out.set("content-type", if ("wrongtype" == fault) "text/html"
    else media?.toString() ?: "application/octet-stream")
    out.set("etag", ETAG)
    out.set("accept-ranges", "bytes")
    out.set("content-disposition", disposition(fileName))
    if ("nodigest" != fault && "sha512" != fault) {
      out.set("repr-digest", sha("sha-256", if ("corrupt" == fault) byteArrayOf('x'.code.toByte())
      else body))
    }
    if ("sha512" == fault) out.set("content-digest", sha("sha-512", body))

    val range = Regex("^bytes=(\\d*)-(\\d*)$").matchEntire(headers["range"] ?: "")
    if (range != null && "norange" != fault) {
      val (a, b) = range.destructured
      var start = if (a.isEmpty()) SIZE - b.toInt() else a.toInt()
      var end = if (a.isEmpty()) SIZE - 1 else minOf(b.toInt(), SIZE - 1)
      if ("badrange" == fault) {
        start += 1
        end += 1
      }
      val part = body.copyOfRange(start, end + 1)
      out.set("content-range", "bytes $start-$end/$SIZE")
      ex.sendResponseHeaders(206, part.size.toLong())
      ex.responseBody.write(part)
      ex.close()
      return
    }

    when (fault) {
      "gzip" -> {
        val zipped = ByteArrayOutputStream()
        GZIPOutputStream(zipped).use { it.write(body) }
        out.set("content-encoding", "gzip")
        ex.sendResponseHeaders(200, zipped.size().toLong())
        ex.responseBody.write(zipped.toByteArray())
        ex.close()
      }
      "chunked" -> {
        ex.sendResponseHeaders(200, 0)
        ex.responseBody.write(body, 0, 1000)
        ex.responseBody.flush()
        ex.responseBody.write(body, 1000, SIZE - 1000)
        ex.close()
      }
      "stall" -> {
        ex.sendResponseHeaders(200, body.size.toLong())
        ex.responseBody.write(body, 0, 1000)
        ex.responseBody.flush()
        stalled.await(30, TimeUnit.SECONDS)
        ex.close()
      }
      else -> {
        ex.sendResponseHeaders(200, body.size.toLong())
        ex.responseBody.write(body)
        ex.close()
      }
    }
  }

  @BeforeAll
  fun listen() {
    val srv = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    srv.executor = Executors.newCachedThreadPool()
    srv.createContext("/") { ex ->
      try {
        answer(ex)
      } catch (e: Exception) {
        ex.close()
      }
    }
    srv.start()
    server = srv
    base = "http://127.0.0.1:" + srv.address.port
  }

  // The same handle in test mode, against the test feature's byte store: no
  // listener, every slot seeded or written through the feature itself.

  private var storeRan = 0

  private var storeFailed = 0

  private fun seeded(slot: Slot): ByteArray = ByteArray(STORE) { i -> ((i * 13 + slot.slot.length) and 255).toByte() }

  private fun seeding(slot: Slot, seed: Any?): ProjectNameSDK = ProjectNameSDK.testSDK(
    linkedMapOf("entity" to linkedMapOf(slot.entity to linkedMapOf("p1" to params(slot.point))),
      "binary" to linkedMapOf(slot.entity to linkedMapOf("p1" to
        linkedMapOf((if ("" == slot.slot) "\$body" else slot.slot) to seed)))),
    RunnerSupport.atPath(linkedMapOf("feature" to linkedMapOf("binary" to linkedMapOf("active" to true)))))

  // A test client whose slot holds the seeded content, served as the point declares.
  private fun offline(slot: Slot, extra: Map<String, Any?> = mapOf()): ProjectNameSDK {
    val media = sub(slot.point, "response")["media"] ?: sub(slot.point, "body")["media"]
    val seed = linkedMapOf<String, Any?>("data" to seeded(slot), "type" to (media ?: "application/octet-stream"))
    seed.putAll(extra)
    return seeding(slot, seed)
  }

  // The types that a slot's read declares, each without its parameters.
  private fun declaredTypes(slot: Slot): List<String> {
    val res = sub(slot.point, "response")
    return (listOf(res) + ((res["alternatives"] as? List<*>) ?: listOf<Any?>()))
      .map { Transfer.essence((it as Map<*, *>)["media"]) }
  }

  // What a call answers on a thread of its own, within 20 seconds.
  private fun <T> apart(call: () -> T): T {
    val made = FutureTask { call() }
    Thread(made).apply { isDaemon = true }.start()
    return made.get(20, TimeUnit.SECONDS)
  }

  // A source whose bytes another thread makes, as a pipe's are: the lock a
  // request holds admits its own thread again.
  private fun asked(bytes: () -> ByteArray): InputStream = object : InputStream() {
    private var from: InputStream? = null

    override fun read(): Int {
      val one = ByteArray(1)
      return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 255
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      val src = from ?: ByteArrayInputStream(apart(bytes)).also { from = it }
      return src.read(buf, off, len)
    }
  }

  private fun storeCases(): List<Case> {
    val found = slots()
    val out = mutableListOf<Case>()
    val add = { slot: Slot, name: String, run: () -> Unit ->
      out.add(Case(slot.entity + ":" + (if ("" == slot.slot) "(unnamed)" else slot.slot) + ": " + name, run))
    }

    for (slot in found["read"]!!) {
      add(slot, "bytes() reads the seeded slot, verified where it can be") {
        val h = H(offline(slot), slot)
        assertArrayEquals(seeded(slot), h.bytes())
        val info = h.info()
        assertEquals(STORE.toLong(), num(info["size"]))
        assertTrue(Regex("^\"[0-9a-f]{32}\"$").matches(info["etag"].toString()), info["etag"].toString())
        assertEquals(has("digest"), sub(info, "digest")["verified"])
      }

      val declared = sub(slot.point, "response")["media"]
      if (declared is String) {
        add(slot, "a slot seeded with no type is answered as declared") {
          val h = H(seeding(slot, seeded(slot)), slot)
          assertArrayEquals(seeded(slot), h.bytes())
          assertEquals(declaredTypes(slot)[0], h.info()["type"])
        }

        add(slot, "a type that its read does not declare is answered as the one it does") {
          val types = declaredTypes(slot)
          val other = if ("*/*" in types) "x-other/x-other" else types[0]
          for ((type, answered) in listOf(null to types[0], "x-other/x-other" to other) + types.map { it to it }) {
            val h = H(offline(slot, mapOf("type" to type)), slot)
            assertArrayEquals(seeded(slot), h.bytes(), type.toString())
            assertEquals(answered, h.info()["type"], type.toString())
          }
        }
      }

      if ("{" in slot.point["parts"].toString()) {
        add(slot, "each record that the path names answers its own file") {
          val at = { key: String -> arguer.held(slot).mapValues { key } }
          val file = if ("" == slot.slot) "\$body" else slot.slot
          val sdk = ProjectNameSDK.testSDK(
            linkedMapOf("entity" to linkedMapOf(slot.entity to linkedMapOf("p1" to at("p1"), "p2" to at("p2"))),
              "binary" to linkedMapOf(slot.entity to
                linkedMapOf("p1" to linkedMapOf(file to "one"), "p2" to linkedMapOf(file to "two")))),
            RunnerSupport.atPath(linkedMapOf("feature" to linkedMapOf("binary" to linkedMapOf("active" to true)))))
          assertEquals(listOf("one", "two"), listOf("p1", "p2").map { String(H(sdk, slot, at(it)).bytes()) })
          assertEquals(404, refused { H(sdk, slot, at("p3")).bytes() }.status)
        }
      }

      add(slot, "bytes() reads a range of each form") {
        val h = H(offline(slot), slot)
        assertArrayEquals(seeded(slot).copyOfRange(10, 15),
          h.bytes(linkedMapOf("range" to linkedMapOf("start" to 10, "length" to 5))))
        val range = sub(h.info(), "range")
        assertEquals(listOf(10L, 14L, STORE.toLong()),
          listOf(num(range["start"]), num(range["end"]), num(range["total"])))
        assertArrayEquals(seeded(slot).copyOfRange(STORE - 4, STORE),
          h.bytes(linkedMapOf("range" to linkedMapOf("last" to 4))))
      }

      add(slot, "ifMatch reads the version named, and refuses another") {
        val h = H(offline(slot), slot)
        h.bytes()
        val etag = h.info()["etag"]
        assertArrayEquals(seeded(slot), h.bytes(linkedMapOf("ifMatch" to etag)))
        assertEquals(412, refused { h.bytes(linkedMapOf("ifMatch" to "\"other\"")) }.status)
      }

      add(slot, "a seeded digest that does not match fails closed") {
        val wrong = sha("sha-256", "not the content".toByteArray(Charsets.UTF_8))
        val h = H(offline(slot, mapOf("digest" to wrong)), slot)
        if (has("digest")) {
          assertEquals("binary_digest_mismatch", refused { h.bytes() }.code)
        } else {
          h.bytes()
          assertEquals(false, sub(h.info(), "digest")["verified"])
        }
      }

      if (has("stream")) {
        add(slot, "stream() and pipe() read the slot") {
          val h = H(offline(slot), slot)
          h.stream().use { assertArrayEquals(seeded(slot), it.readAllBytes()) }
          val piped = ByteArrayOutputStream()
          h.pipe(piped)
          assertArrayEquals(seeded(slot), piped.toByteArray())
        }
      }

      if (has("fs")) {
        add(slot, "save() writes the slot to a file") {
          val h = H(offline(slot), slot)
          val file = tmpdir().resolve("saved.bin")
          assertSame(h.ent, h.save(file.toString()))
          assertArrayEquals(seeded(slot), Files.readAllBytes(file))
        }
      }
    }

    for (slot in found["write"]!!) {
      val read = found["read"]!!.firstOrNull { it.entity == slot.entity && it.slot == slot.slot } ?: continue
      val content = ("stored\u0000\u00ff" + slot.slot).toByteArray(Charsets.ISO_8859_1)

      // An entity whose match serves the slot's read too.
      val both = arguer.held(read) + arguer.held(slot)

      add(slot, "put() stores what bytes() then reads, under its conditions") {
        val sdk = offline(read)
        val h = H(sdk, slot, both)
        h.bytes()
        val before = h.info()["etag"]
        assertEquals(412, refused {
          h.put(sdk.binary.bytes(content), linkedMapOf("ifMatch" to "\"other\""))
        }.status)
        assertEquals(412, refused { h.put(sdk.binary.bytes(content), linkedMapOf("ifNoneMatch" to "*")) }.status)
        h.put(sdk.binary.bytes(content), linkedMapOf("ifMatch" to before))
        assertFalse(before == h.info()["etag"], "the stored version did not change")
        assertArrayEquals(content, h.bytes())
      }

      if (has("digest")) {
        add(slot, "put() with a digest is checked by the store") {
          val sdk = offline(read)
          val h = H(sdk, slot, both)
          h.put(sdk.binary.bytes(content), linkedMapOf("digest" to "sha-256"))
          assertArrayEquals(content, h.bytes())
        }
      }

      if (has("stream")) {
        add(slot, "put() of a stream source stores it whole") {
          val sdk = offline(read)
          val h = H(sdk, slot, both)
          h.put(sdk.binary.stream(java.io.SequenceInputStream(ByteArrayInputStream(content, 0, 3),
            ByteArrayInputStream(content, 3, content.size - 3))))
          assertArrayEquals(content, h.bytes())
        }

        add(slot, "put() of a source that reads from the same client stores it whole") {
          val sdk = offline(read)
          val h = H(sdk, slot, both)
          val copied = java.io.SequenceInputStream(asked { H(sdk, slot, both).bytes() },
            ByteArrayInputStream(content))
          apart { h.put(sdk.binary.stream(copied)) }
          assertArrayEquals(seeded(read) + content, h.bytes())
        }
      }
    }

    for (slot in if (has("stream")) found["multipart"]!! else listOf()) {
      val field = (sub(slot.point, "body")["fields"] as List<*>)
        .map { it as Map<String, Any?> }.first { true == it["binary"] }["name"] as String
      add(slot, "a file part whose source writes with the same client is stored whole") {
        val sdk = ProjectNameSDK.testSDK(
          linkedMapOf("entity" to linkedMapOf(slot.entity to linkedMapOf("p1" to params(slot.point)))),
          RunnerSupport.atPath(linkedMapOf("feature" to linkedMapOf("binary" to linkedMapOf("active" to true)))))
        val write = { source: InputStream ->
          val data = params(slot.point)
          if ("" != slot.slot) data["\$action"] = slot.slot
          data[field] = sdk.binary.stream(source, linkedMapOf("name" to "part.bin"))
          val ent = slot.accessor.invoke(sdk, *arrayOf<Any?>(null)) as SdkEntity
          call(ent, slot.op, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null) as SdkEntity
        }
        val copied = java.io.SequenceInputStream("whole ".byteInputStream(), asked {
          write("other".byteInputStream())
          "part".toByteArray()
        })
        val id = (apart { write(copied) }.data() as Map<*, *>)["id"].toString()
        val test = sdk.features.first { "test" == it.name } as TestFeature
        assertEquals(10L, num(sub(sub(sub(test.slots(), slot.entity), id), field)["size"]))
      }
    }
    return out
  }

  // An SDK whose model declares no binary slot has nothing for this suite to
  // drive: every test skips, by name.
  private fun noSlot(): Boolean = slots().let {
    it["read"]!!.isEmpty() && it["write"]!!.isEmpty() && it["multipart"]!!.isEmpty()
  }

  private fun noRead(): Boolean = slots()["read"]!!.isEmpty()

  private fun skipWithoutSlot() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT)
  }

  private fun skipWithoutRead() {
    Assumptions.assumeFalse(noRead(), NO_READ)
  }

  @Test
  fun thisSdkHasASlotToStore() {
    skipWithoutRead()
    assertFalse(storeCases().isEmpty(), "no binary slot was found")
  }

  @TestFactory
  fun store(): Stream<DynamicTest> {
    skipWithoutRead()
    return storeCases().stream().map { kase ->
      DynamicTest.dynamicTest(kase.name) {
        storeRan++
        try {
          kase.run()
        } catch (skip: org.opentest4j.TestAbortedException) {
          storeRan--
          throw skip
        } catch (err: Throwable) {
          storeFailed++
          throw err
        }
      }
    }
  }

  private fun transferred(sdk: ProjectNameSDK, slot: Slot): java.lang.ref.WeakReference<Any> {
    val h = H(sdk, slot)
    h.bytes()
    assertTrue(h.info()["size"] != null)
    return java.lang.ref.WeakReference<Any>(h.ent)
  }

  // A slot's info lives exactly as long as its entity: a collection while the
  // entity is held keeps it, and the feature does not keep the entity alive.
  @Test
  fun aSlotsInfoLivesAsLongAsItsEntity() {
    skipWithoutRead()
    val slot = slots()["read"]!![0]
    val sdk = offline(slot)
    val h = H(sdk, slot)
    h.bytes()
    repeat(3) {
      System.gc()
      Thread.sleep(20)
    }
    assertEquals(STORE.toLong(), num(h.info()["size"]))

    val gone = transferred(sdk, slot)
    var tries = 0
    while (tries < 50 && gone.get() != null) {
      System.gc()
      Thread.sleep(20)
      tries++
    }
    assertTrue(gone.get() == null, "the feature kept an entity alive")
  }

  // A block this SDK lacks the means for says so, with its counted line at zero.
  private fun counted(ranLine: String, skipLine: String, ran: Int, failed: Int, lacking: String?) {
    if (lacking != null) println("$skipLine, $lacking")
    println("$ranLine $ran case(s), $failed failed")
  }

  @AfterAll
  fun report() {
    arguer.left.forEach { println(it) }
    if (noSlot() && sessioner.found().isEmpty()) {
      println("binary: skipped, $NO_SLOT")
      for (line in listOf("binary: ran", "binary: store ran", "binary: arguments ran",
        "binary: resume ran", "binary: session ran", "binary: hardening ran", "binary: transport ran")) {
        println("$line 0 case(s), 0 failed")
      }
    } else {
      val any = if (noSlot()) ONLY_SESSIONS else null
      val read = if (noRead()) NO_READ else null
      counted("binary: ran", "binary: skipped", ran, failed, any)
      counted("binary: store ran", "binary: store skipped", storeRan, storeFailed, read)
      counted("binary: arguments ran", "binary: arguments skipped", arguer.tally[0], arguer.tally[1],
        if (arguer.cases().isEmpty()) NO_ARGUMENT else null)
      counted("binary: hardening ran", "binary: hardening skipped", harden.hard[0], harden.hard[1], any)
      counted("binary: transport ran", "binary: transport skipped", harden.wire[0], harden.wire[1], any)
      counted("binary: resume ran", "binary: resume skipped", resumer.tally[0], resumer.tally[1], read)
      counted("binary: session ran", "binary: session skipped", sessioner.tally[0], sessioner.tally[1],
        if (sessioner.found().isEmpty()) NO_SESSION else null)
    }
    stalled.countDown()
    server?.stop(0)
    harden.close()
    resumer.close()
    sessioner.close()
    removeTmpdirs()
  }

  private val harden = BinaryHardening(this)

  internal val resumer = BinaryResume(this, harden)

  private val arguer = BinaryArguments(this, harden)

  private val sessioner = BinarySessionCases(this, arguer)

  @TestFactory
  fun session(): Stream<DynamicTest> = harden.counted(sessioner.cases(), sessioner.tally)

  @TestFactory
  fun arguments(): Stream<DynamicTest> {
    val argued = arguer.cases()
    Assumptions.assumeFalse(argued.isEmpty(), NO_ARGUMENT)
    return harden.counted(argued, arguer.tally)
  }

  @Test
  fun thisSdkHasASaveToResume() {
    skipWithoutSlot()
    assertTrue(resumer.cases().isNotEmpty() || slots()["read"]!!.isEmpty() || !has("fs"),
      "no resume case was built")
  }

  @TestFactory
  fun resume(): Stream<DynamicTest> {
    skipWithoutSlot()
    return harden.counted(resumer.cases(), resumer.tally)
  }

  @Test
  fun thisSdkHasASlotToHarden() {
    skipWithoutSlot()
    assertFalse(harden.hardening().isEmpty(), "no binary slot was found")
  }

  @TestFactory
  fun hardening(): Stream<DynamicTest> {
    skipWithoutSlot()
    return harden.counted(harden.hardening(), harden.hard)
  }

  @TestFactory
  fun transport(): Stream<DynamicTest> {
    skipWithoutSlot()
    return harden.counted(harden.transport(), harden.wire)
  }

  @Test
  fun thisSdkHasABinarySlotToDrive() {
    skipWithoutSlot()
    assertFalse(cases().isEmpty(), "no binary slot was found")
  }

  @TestFactory
  fun binary(): Stream<DynamicTest> {
    skipWithoutSlot()
    return binaryTests()
  }

  private fun binaryTests(): Stream<DynamicTest> = cases().stream().map { kase ->
    DynamicTest.dynamicTest(kase.name) {
      ran++
      synchronized(arrivals) { arrivals.clear() }
      started.set(0)
      fault = null
      fileName = "take.bin"
      stalled.countDown()
      stalled = CountDownLatch(1)
      try {
        kase.run()
      } catch (skip: org.opentest4j.TestAbortedException) {
        ran--
        throw skip
      } catch (err: Throwable) {
        failed++
        throw err
      } finally {
        stalled.countDown()
      }
    }
  }
}
