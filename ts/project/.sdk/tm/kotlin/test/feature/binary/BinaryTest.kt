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
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.stream.Stream
import java.util.zip.GZIPOutputStream

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.AfterAll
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

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.struct.Struct

private const val ETAG = "\"v1\""
private const val SIZE = 70000

@Suppress("UNCHECKED_CAST")
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class BinaryTest {

  private class Arrived(val method: String, val url: String, val headers: Map<String, String>,
    val body: ByteArray)

  private class Slot(val entity: String, val accessor: Method, val slot: String, val op: String,
    val point: Map<String, Any?>)

  private class Case(val name: String, val run: () -> Unit)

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

  private fun config(): Map<String, Any?> = probe.getRootCtx().config!!

  // The plugins this SDK was generated with, as the active feature holds them.
  private val plugins: List<String> = (probe.binaryFeature as BinaryFeature).plugins()

  private fun has(plugin: String) = plugins.contains(plugin)

  private fun client(opts: Map<String, Any?> = mapOf(), sdkopts: Map<String, Any?> = mapOf()):
    ProjectNameSDK {
    val binary = LinkedHashMap(opts)
    binary["active"] = true
    val options = LinkedHashMap(sdkopts)
    options["base"] = if ("" == base) "http://127.0.0.1:1" else base
    options["feature"] = linkedMapOf<String, Any?>("binary" to binary)
    return ProjectNameSDK(options)
  }

  private fun accessors(): Map<String, Method> {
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

  private fun params(point: Map<String, Any?>): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (part in point["parts"] as? List<*> ?: listOf<Any?>()) {
      Regex("^\\{(.+)\\}$").matchEntire(part.toString())?.let { out[it.groupValues[1]] = "p1" }
    }
    return out
  }

  private fun urlOf(point: Map<String, Any?>): String =
    (point["parts"] as? List<*> ?: listOf<Any?>())
      .joinToString("") { "/" + if (it.toString().startsWith("{")) "p1" else it.toString() }

  private fun sub(node: Any?, key: String): Map<String, Any?> =
    (node as? Map<String, Any?>)?.get(key) as? Map<String, Any?> ?: emptyMap()

  // The slots: an action's (or the entity's own) raw binary load, its raw
  // binary upload by update, patch or create, and multipart bodies with a file.
  private fun slots(): Map<String, List<Slot>> {
    val read = mutableListOf<Slot>()
    val write = mutableListOf<Slot>()
    val multipart = mutableListOf<Slot>()
    val entities = config()["entity"] as Map<String, Any?>
    for ((ename, accessor) in accessors()) {
      for ((opname, opdef) in sub(entities[ename], "op").toSortedMap()) {
        for (p in (opdef as Map<String, Any?>)["points"] as? List<*> ?: listOf<Any?>()) {
          val point = p as Map<String, Any?>
          val slot = sub(point, "select")["\$action"]?.toString() ?: ""
          val one = Slot(ename, accessor, slot, opname, point)
          val rs = sub(point, "response")
          val rb = sub(point, "body")
          if ("load" == opname && "raw" == rs["kind"] && true == rs["binary"]) read.add(one)
          val writes = opname in listOf("update", "patch", "create")
          if (writes && "raw" == rb["kind"] && true == rb["binary"] &&
            write.none { it.entity == ename && it.slot == slot }) {
            write.add(one)
          }
          if (writes && "multipart" == rb["kind"] &&
            (rb["fields"] as? List<*>)?.any { true == (it as? Map<*, *>)?.get("binary") } == true) {
            multipart.add(one)
          }
        }
      }
    }
    return linkedMapOf("read" to read, "write" to write, "multipart" to multipart)
  }

  // A handle, by reflection: an SDK whose model has no slot ships no handle.
  private inner class H(sdk: ProjectNameSDK, slot: Slot) {
    val ent: SdkEntity = slot.accessor.invoke(sdk, *arrayOf<Any?>(null)) as SdkEntity
    val handle: Any

    init {
      ent.data(params(slot.point))
      ent.match(params(slot.point))
      handle = if ("" == slot.slot) call(ent, "binary", arrayOf())!!
      else call(ent, "binary", arrayOf(String::class.java), slot.slot)!!
    }

    fun bytes(opts: Map<String, Any?>? = null, ctrl: Map<String, Any?>? = null): ByteArray =
      call(handle, "bytes", arrayOf(Map::class.java, Map::class.java), opts, ctrl) as ByteArray

    fun stream(): InputStream =
      call(handle, "stream", arrayOf(Map::class.java, Map::class.java), null, null) as InputStream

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
  }

  private fun call(target: Any, method: String, types: Array<Class<*>>, vararg args: Any?): Any? =
    try {
      target.javaClass.getMethod(method, *types).invoke(target, *args)
    } catch (e: InvocationTargetException) {
      throw e.cause ?: e
    }

  private fun refused(run: () -> Unit): SdkError {
    try {
      run()
    } catch (err: SdkError) {
      return err
    }
    fail<Unit>("expected a refusal")
    throw IllegalStateException()
  }

  private fun num(v: Any?): Long = (v as Number).toLong()

  private fun sha(alg: String, body: ByteArray): String = alg + "=:" +
    Base64.getEncoder().encodeToString(MessageDigest.getInstance(alg.uppercase()).digest(body)) + ":"

  private fun file(url: String): ByteArray = synchronized(files) {
    files.getOrPut(url) { ByteArray(SIZE) { i -> ((i * 7 + url.length) and 255).toByte() } }
  }

  private fun arrived(): List<Arrived> = synchronized(arrivals) { arrivals.toList() }

  private fun tmpdir(): Path = Files.createTempDirectory("binary-test-")

  private fun listing(dir: Path): List<String> =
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

    add("past maxBuffer is refused in memory") {
      val h = H(client(mapOf(), linkedMapOf("maxBuffer" to 100)), slot)
      assertEquals("binary_too_large", refused { h.bytes() }.code)
    }

    add("past maxBuffer with no declared length is refused as it arrives") {
      fault = "chunked"
      val h = H(client(mapOf(), linkedMapOf("maxBuffer" to 100)), slot)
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

    add("requireDigest refuses a file with no digest") {
      fault = "nodigest"
      val h = H(client(linkedMapOf("requireDigest" to true)), slot)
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

      add("an undeclared length past maxBytes fails, and leaves no partial file") {
        fault = "chunked"
        val dir = tmpdir()
        val h = H(client(linkedMapOf("maxBytes" to 100)), slot)
        assertEquals("binary_too_large", refused { h.save(dir.resolve("x.bin")) }.code)
        assertEquals(listOf<String>(), listing(dir))
      }

      add("a cancelled save leaves no partial file") {
        fault = "stall"
        val dir = tmpdir()
        val cancelled = AtomicBoolean(false)
        val h = H(client(), slot)
        val signal: () -> Boolean = { cancelled.get() }
        val progress: (Map<String, Any?>) -> Unit = { cancelled.set(true) }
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
    if (!has("fs") && !has("stream")) return listOf()
    val label = slot.entity + "." + slot.op + (if ("" == slot.slot) "" else ":" + slot.slot)
    val field = (sub(slot.point, "body")["fields"] as List<*>)
      .map { it as Map<String, Any?> }.first { true == it["binary"] }
    val content = ("part\u0000\u00ff$label").toByteArray(Charsets.ISO_8859_1)

    return listOf(Case("$label: a multipart body streams its file part") {
      val sdk = client()
      val src = if (has("fs")) {
        val part = tmpdir().resolve("part.bin")
        Files.write(part, content)
        sdk.binary.path(part, linkedMapOf("type" to "application/octet-stream"))
      } else {
        sdk.binary.stream(ByteArrayInputStream(content), linkedMapOf("name" to "part.bin"))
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

  @AfterAll
  fun report() {
    println("binary: ran $ran case(s), $failed failed")
    stalled.countDown()
    server?.stop(0)
  }

  @Test
  fun thisSdkHasABinarySlotToDrive() {
    assertFalse(cases().isEmpty(), "no binary slot was found")
  }

  @TestFactory
  fun binary(): Stream<DynamicTest> = cases().stream().map { kase ->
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
      } catch (err: Throwable) {
        failed++
        throw err
      } finally {
        stalled.countDown()
      }
    }
  }
}
