package KOTLINPACKAGE.sdktest

// The upload sessions this SDK has, in both dialects: against a raw listener
// that serves both by path and misbehaves when a case asks it to, and against
// a scripted system.fetch for what a server, a token or the caller's own code
// may not do to a send(). Run by BinaryTest, which prints the block's counted
// line.

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.nio.file.Files
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.function.BiFunction
import java.util.function.Supplier

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.struct.Struct

private const val SESSION_SIZE = 5000

private const val SESSION_SIGNED = "q8Zt4LmW2xYb"

private fun sessionContent(seed: Int): ByteArray =
  ByteArray(SESSION_SIZE) { i -> ((i * 13 + seed) and 255).toByte() }

private fun sha256Of(bytes: ByteArray): String =
  Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes))

// A file whose first reader waits for the second, as the reader of a transport
// that goes on with a request after its answer may.
private class Overlapped(val content: ByteArray) : BinarySourceBase("bytes", null, null) {
  val inside = CountDownLatch(1)
  val second = CountDownLatch(1)
  @Volatile var late: Thread? = null
  private var opened = 0

  override val size = content.size.toLong()

  override val replayable = true

  @Synchronized
  override fun openAt(ctx: Context?, offset: Long): InputStream {
    val nth = ++this.opened
    return object : ByteArrayInputStream(this.content, offset.toInt(), this.content.size - offset.toInt()) {
      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        if (1 == nth) {
          inside.countDown()
          second.await(10, TimeUnit.SECONDS)
        } else if (2 == nth) {
          second.countDown()
          late!!.join(200)
        }
        return super.read(buf, off, len)
      }
    }
  }
}

@Suppress("UNCHECKED_CAST")
internal class BinarySessionCases(private val t: BinaryTest, private val arguer: BinaryArguments) {

  // Cases run and failed.
  val tally = IntArray(2)

  class Ref(val entity: String, val accessor: java.lang.reflect.Method, val path: String,
    val dialect: String)

  private class Kept(val size: Int, val dialect: String, val location: String) {
    val bytes = ByteArrayOutputStream()
  }

  private class Patch(val headers: Map<String, String>, val length: Int)

  // What a case plans for the listener, read as each request arrives.
  private class Plan {
    var fault: String? = null
    val kept = linkedMapOf<String, Kept>()
    val patches = mutableListOf<Patch>()
    val reads = mutableListOf<String>()
  }

  private val plan = Plan()
  private var server: ServerSocket? = null
  private var elsewhere: ServerSocket? = null
  private var base = ""
  private var other = ""
  private var found: List<Ref>? = null

  private fun at(base: String, opts: Map<String, Any?> = mapOf(), sdkopts: Map<String, Any?> = mapOf()):
    ProjectNameSDK {
    val binary = LinkedHashMap(opts)
    binary["active"] = true
    val options = linkedMapOf<String, Any?>("auth" to mapOf("active" to false))
    options.putAll(sdkopts)
    options["base"] = base
    options["feature"] = linkedMapOf<String, Any?>("binary" to binary)
    return ProjectNameSDK(RunnerSupport.atPath(options))
  }

  private fun entity(sdk: ProjectNameSDK, ref: Ref): BinaryDelegate.SessionEntity =
    ref.accessor.invoke(sdk, *arrayOf<Any?>(null)) as BinaryDelegate.SessionEntity

  // The session entities, found by their type, with their dialect. An upload in
  // parts has a suite of its own.
  fun found(): List<Ref> {
    found?.let { return it }
    val out = mutableListOf<Ref>()
    val probe = at("http://127.0.0.1:1")
    val entities = t.config()["entity"] as Map<String, Any?>
    for ((ename, accessor) in t.accessors()) {
      val ent = accessor.invoke(probe, *arrayOf<Any?>(null)) as? BinaryDelegate.SessionEntity ?: continue
      val dialect = ent.token()["dialect"]?.toString()
      if (dialect == null || "parts" == dialect) continue
      val create = (t.sub(t.sub(entities[ename], "op"), "create")["points"] as? List<*>)
        ?.firstOrNull() as? Map<String, Any?> ?: continue
      val parts = create["parts"] as? List<*> ?: continue
      out.add(Ref(ename, accessor, "/" + parts.joinToString("/"), dialect))
    }
    found = out
    return out
  }

  private fun plugin(ref: Ref): String = if ("tus" == ref.dialect) "session-tus" else "session-rufh"

  // The arguments outside their path that both endpoints send() calls declare.
  private fun arguments(ref: Ref): List<SlotArg> {
    val read = t.points(ref.entity, "load").firstOrNull()
    val append = listOf("update", "patch", "create").flatMap { t.points(ref.entity, it) }
      .firstOrNull { t.rawBinary(t.sub(it, "body")) }
    if (read == null || append == null) return listOf()
    val others = arguer.slotArgs(append)
    return arguer.slotArgs(read).filter { arg -> others.any { arg.same(it) } }
  }

  private fun planned(change: Plan.() -> Unit) = synchronized(plan) { plan.change() }

  private fun stored(ent: BinaryDelegate.SessionEntity): ByteArray? = synchronized(plan) {
    plan.kept[(ent.data() as Map<String, Any?>)["id"]]?.bytes?.toByteArray()
  }

  private fun patches(): List<Patch> = synchronized(plan) { plan.patches.toList() }

  private fun reads(): Int = synchronized(plan) { plan.reads.size }

  @Synchronized
  private fun listen() {
    if (server != null) return
    val srv = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    server = srv
    accept(srv) { serve(it) }
    base = "http://127.0.0.1:" + srv.localPort
    val far = ServerSocket(0, 50, InetAddress.getByName("localhost"))
    elsewhere = far
    accept(far) { socket ->
      socket.use {
        head(it.getInputStream())
        respond(it, 500, mapOf(), null)
      }
    }
    other = "http://localhost:" + far.localPort
  }

  private fun accept(srv: ServerSocket, serve: (Socket) -> Unit) {
    val thread = Thread {
      while (!srv.isClosed) {
        try {
          val socket = srv.accept()
          val one = Thread {
            try {
              serve(socket)
            } catch (e: IOException) {
              // The client went away.
            }
          }
          one.isDaemon = true
          one.start()
        } catch (e: IOException) {
          return@Thread
        }
      }
    }
    thread.isDaemon = true
    thread.start()
  }

  fun close() {
    for (srv in listOf(server, elsewhere)) {
      try {
        srv?.close()
      } catch (e: IOException) {
        // Closed as far as it can be.
      }
    }
  }

  private class Head(val method: String, val url: String, val headers: Map<String, String>)

  private fun head(input: InputStream): Head? {
    val text = StringBuilder()
    while (!text.endsWith("\r\n\r\n")) {
      val b = input.read()
      if (b < 0) return null
      text.append(b.toChar())
    }
    val lines = text.split("\r\n")
    val first = lines[0].split(" ")
    val headers = linkedMapOf<String, String>()
    for (line in lines.drop(1)) {
      val colon = line.indexOf(':')
      if (0 < colon) headers[line.substring(0, colon).trim().lowercase()] = line.substring(colon + 1).trim()
    }
    return Head(first[0], first.getOrElse(1) { "/" }.substringBefore('?'), headers)
  }

  private fun line(input: InputStream): String {
    val out = StringBuilder()
    while (!out.endsWith("\r\n")) {
      val b = input.read()
      if (b < 0) break
      out.append(b.toChar())
    }
    return out.toString().trim()
  }

  // The body, by its length or its chunks; `cut` is told each count as bytes
  // arrive, and stops the read when it answers true.
  private fun body(input: InputStream, headers: Map<String, String>, cut: (ByteArray) -> Boolean):
    ByteArray? {
    val out = ByteArrayOutputStream()
    val buf = ByteArray(8192)
    var stopped = false
    // False when the body ends or the case cuts it.
    fun take(left: Long): Boolean {
      var rest = left
      while (0 < rest) {
        val n = input.read(buf, 0, minOf(rest, buf.size.toLong()).toInt())
        if (n < 0) return false
        out.write(buf, 0, n)
        rest -= n
        if (cut(out.toByteArray())) {
          stopped = true
          return false
        }
      }
      return true
    }
    if ("chunked" == headers["transfer-encoding"]?.lowercase()) {
      while (true) {
        val size = line(input).substringBefore(';').ifEmpty { "0" }.toLong(16)
        if (0L == size) {
          line(input)
          break
        }
        if (!take(size)) break
        line(input)
      }
    } else {
      take(headers["content-length"]?.toLongOrNull() ?: 0L)
    }
    if (stopped) return null
    return out.toByteArray()
  }

  private fun respond(socket: Socket, status: Int, headers: Map<String, String>, body: String?) {
    val bytes = (body ?: "").toByteArray(Charsets.UTF_8)
    val out = StringBuilder("HTTP/1.1 $status X\r\n")
    for ((k, v) in headers) out.append("$k: $v\r\n")
    out.append("content-length: ${bytes.size}\r\nconnection: close\r\n\r\n")
    socket.getOutputStream().write(out.toString().toByteArray(Charsets.ISO_8859_1))
    socket.getOutputStream().write(bytes)
    socket.getOutputStream().flush()
  }

  private fun dialectOf(url: String): String? =
    found().firstOrNull { url == it.path || url.startsWith(it.path + "/") }?.dialect

  // Each connection serves one request and closes.
  private fun serve(socket: Socket) {
    socket.use { one ->
      val input = one.getInputStream()
      val req = head(input) ?: return
      val url = req.url
      val dialect = dialectOf(url)
      val own = if ("tus" == dialect) mapOf("tus-resumable" to "1.0.0") else mapOf()
      val json = mapOf("content-type" to "application/json")
      val id = url.substringAfterLast('/')
      // Everything the case planned for this request, read as it arrives:
      // once the client has an answer, the next case may set its own.
      val fault: String?
      synchronized(plan) {
        fault = plan.fault
        if ("PATCH" == req.method && ("drop" == fault || "advance" == fault)) plan.fault = null
        if ("GET" == req.method) plan.reads.add(id)
      }
      val body = body(input, req.headers) { got ->
        if ("drop" == fault && "PATCH" == req.method && 1000 <= got.size) {
          synchronized(plan) { plan.kept[id]?.bytes?.write(got, 0, 600) }
          true
        } else {
          false
        }
      } ?: return

      if ("POST" == req.method) {
        val size = Regex("\"size\"\\s*:\\s*(\\d+)").find(String(body, Charsets.UTF_8))
          ?.groupValues?.get(1)?.toInt() ?: 0
        val made: String
        val location: String
        synchronized(plan) {
          made = "s" + plan.kept.size
          location = if ("elsewhere" == fault) "$other$url/$made?signature=$SESSION_SIGNED" else "$url/$made"
          plan.kept[made] = Kept(size, dialect ?: "", location)
        }
        respond(one, 201, json + own + mapOf("location" to location),
          "{\"id\":\"$made\",\"size\":$size,\"offset\":0}")
        return
      }
      val k = synchronized(plan) { plan.kept[id] }
      if (k == null || "expire" == fault || ("lapse" == fault && "PATCH" == req.method)) {
        respond(one, 404, json, "{\"error\":\"gone\"}")
        return
      }
      val held = synchronized(plan) { k.bytes.size() }
      if ("GET" == req.method) {
        val extra = linkedMapOf<String, String>()
        if ("ietf" == k.dialect) extra["upload-offset"] = held.toString()
        if ("limit" == fault) extra["upload-limit"] = "max-append-size=1024"
        respond(one, 200, json + own + extra, "{\"id\":\"$id\",\"size\":${k.size},\"offset\":$held}")
        return
      }
      if ("DELETE" == req.method) {
        synchronized(plan) { plan.kept.remove(id) }
        respond(one, 204, own, null)
        return
      }
      synchronized(plan) { plan.patches.add(Patch(req.headers, body.size)) }
      val type = req.headers["content-type"] ?: ""
      if ("tus" == k.dialect && ("1.0.0" != req.headers["tus-resumable"] ||
          "application/offset+octet-stream" != type)) {
        respond(one, 412, own, null)
        return
      }
      if ("ietf" == k.dialect && ("11" != req.headers["upload-draft-interop-version"] ||
          "application/partial-upload" != type)) {
        respond(one, 400, mapOf(), null)
        return
      }
      val ietf = { done: Boolean ->
        if ("ietf" == k.dialect) mapOf("upload-complete" to (if (done) "?1" else "?0")) else mapOf()
      }
      val now: Int
      synchronized(plan) {
        if ("advance" == fault) k.bytes.write(body, 0, minOf(100, body.size))
        now = k.bytes.size()
      }
      if (req.headers["upload-offset"]?.toIntOrNull() != now) {
        respond(one, 409, own + mapOf("upload-offset" to now.toString()) + ietf(false), null)
        return
      }
      val total = synchronized(plan) {
        k.bytes.write(body)
        k.bytes.size()
      }
      val complete = total == k.size
      if ("ietf" == k.dialect && complete != ("?1" == req.headers["upload-complete"])) {
        respond(one, 400, mapOf(), null)
        return
      }
      respond(one, 204, own + mapOf("upload-offset" to total.toString()) + ietf(complete), null)
    }
  }

  private fun opened(sdk: ProjectNameSDK, ref: Ref, size: Int = SESSION_SIZE): BinaryDelegate.SessionEntity {
    val ent = entity(sdk, ref)
    ent.create(linkedMapOf<String, Any?>("size" to size), null)
    return ent
  }

  // A stream source of the content, in chunks.
  private fun chunks(content: ByteArray): Iterator<ByteArray> =
    (0 until content.size step 500).map { content.copyOfRange(it, minOf(it + 500, content.size)) }.iterator()

  private fun refused(run: () -> Unit): SdkError = t.refused(run)

  private fun conflicted(why: String, run: () -> Unit): SdkError {
    val err = refused(run)
    assertEquals("binary_session_conflict", err.code, why + ": " + err.message)
    assertEquals(409, err.status, why)
    return err
  }

  private fun cleaned(sdk: ProjectNameSDK, value: Any?): String =
    Struct.jsonify(sdk.getUtility().clean(sdk.getRootCtx(), value))

  // What a scripted session server says.
  class Said(val status: Int, val headers: Map<String, String> = mapOf(), val body: Map<String, Any?>? = null)

  // A session server on system.fetch that keeps one upload and answers as
  // its dialect does, unless the case's script answers first.
  inner class Scripted(private val ref: Ref,
    private val read: ((Scripted) -> Said?)? = null,
    private val append: ((Scripted, Int, ByteArray, Boolean) -> Said?)? = null) {
    var size = 0
    var bytes = ByteArray(0)
    var patches = 0
    var reads = 0
    val puts = mutableListOf<String>()
    var complete = false
    var location: String? = null
    var asked = ""

    private fun header(headers: Any?, name: String): String =
      (headers as? Map<String, Any?>)?.entries?.firstOrNull { name.equals(it.key, true) }?.value?.toString() ?: ""

    fun done(done: Boolean): Map<String, String> =
      if ("ietf" == ref.dialect) mapOf("upload-complete" to (if (done) "?1" else "?0")) else mapOf()

    fun say(said: Said): MutableMap<String, Any?> {
      val headers = linkedMapOf("content-type" to "application/json")
      if ("tus" == ref.dialect) headers["tus-resumable"] = "1.0.0"
      for ((k, v) in said.headers) headers[k.lowercase()] = v
      val body = said.body
      return linkedMapOf("status" to said.status, "statusText" to "Status ${said.status}",
        "headers" to headers, "body" to (if (body == null) "" else Struct.jsonify(body)),
        "json" to Supplier<Any?> { body?.let { LinkedHashMap(it) } })
    }

    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, def ->
      val method = (def["method"] ?: "GET").toString().uppercase()
      val sent = try {
        when (val b = def["body"]) {
          is InputStream -> b.use { it.readAllBytes() }
          is ByteArray -> b
          null -> ByteArray(0)
          else -> b.toString().toByteArray(Charsets.UTF_8)
        }
      } catch (e: IOException) {
        throw RuntimeException(e)
      }
      if ("POST" == method) {
        size = Regex("\"size\"\\s*:\\s*(\\d+)").find(String(sent, Charsets.UTF_8))
          ?.groupValues?.get(1)?.toInt() ?: 0
        complete = "tus" == ref.dialect && 0 == size
        asked = url
        return@BiFunction say(Said(201, mapOf("location" to (location ?: (URI(url).path + "/s1"))),
          mapOf("id" to "s1", "size" to size, "offset" to 0)))
      }
      if ("GET" == method) {
        reads++
        return@BiFunction say(read?.invoke(this) ?: Said(200,
          mapOf("upload-offset" to bytes.size.toString()) + done(complete),
          mapOf("id" to "s1", "size" to size, "offset" to bytes.size)))
      }
      patches++
      puts.add(header(def["headers"], "upload-complete"))
      val offset = header(def["headers"], "upload-offset").toIntOrNull() ?: -1
      val last = "?1" == header(def["headers"], "upload-complete")
      append?.invoke(this, offset, sent, last)?.let { return@BiFunction say(it) }
      if (offset != bytes.size) {
        return@BiFunction say(Said(409, mapOf("upload-offset" to bytes.size.toString())))
      }
      bytes += sent
      complete = bytes.size == size && ("tus" == ref.dialect || last)
      say(Said(204, mapOf("upload-offset" to bytes.size.toString()) + done(complete)))
    }
  }

  private fun scriptedOpen(ref: Ref, s: Scripted, opts: Map<String, Any?> = mapOf(),
    size: Int = SESSION_SIZE): Pair<ProjectNameSDK, BinaryDelegate.SessionEntity> {
    val sdk = at("http://api.test", opts, mapOf("system" to mapOf("fetch" to s.fetch)))
    return sdk to opened(sdk, ref, size)
  }

  private val chunked = mapOf("session" to mapOf("chunk" to 1000))

  private fun chunk(n: Int, attempts: Int? = null): Map<String, Any?> =
    mapOf("session" to (mapOf("chunk" to n) + (attempts?.let { mapOf("attempts" to it) } ?: mapOf())))

  // A caller's stream that says whether it was let go.
  private class CallerStream(private val total: Int) : InputStream() {
    @Volatile var closed = false
    var given = 0

    override fun read(): Int {
      val one = ByteArray(1)
      val n = read(one, 0, 1)
      return if (n < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      if (closed) throw IOException("closed")
      if (0 == len) return 0
      if (total <= given) return -1
      val n = minOf(len, 500, total - given)
      buf.fill((given and 255).toByte(), off, off + n)
      given += n
      return n
    }

    override fun close() {
      closed = true
    }
  }

  // A session the server dropped after its first append, and its token.
  private fun dropped(ref: Ref, content: ByteArray): Pair<Scripted, Map<String, Any?>> {
    val s = Scripted(ref, append = { s, _, _, _ -> if (2 == s.patches) Said(500, body = mapOf()) else null })
    val (_, ent) = scriptedOpen(ref, s, chunk(1000, 1))
    refused { ent.send(content) }
    return s to (KOTLINPACKAGE.utility.Json.parse(Struct.jsonify(ent.token())) as Map<String, Any?>)
  }

  private fun all(ref: Ref): List<Pair<String, () -> Unit>> {
    val out = mutableListOf<Pair<String, () -> Unit>>()
    val add = { name: String, run: () -> Unit -> out.add(name to run) }

    add("send() moves the whole source in chunks, with the dialect's own headers") {
      val ent = opened(at(base, chunked), ref)
      val seen = mutableListOf<Map<String, Any?>>()
      assertSame(ent, ent.send(sessionContent(1), null,
        mapOf("progress" to { p: Map<String, Any?> -> seen.add(p) })))
      assertArrayEquals(sessionContent(1), stored(ent))
      val sent = patches()
      assertEquals(5, sent.size)
      val last = sent.last().headers
      if ("tus" == ref.dialect) {
        assertEquals("1.0.0", last["tus-resumable"])
      } else {
        assertEquals("?1", last["upload-complete"])
        assertEquals("?0", sent[0].headers["upload-complete"])
      }
      assertEquals(SESSION_SIZE.toLong(), (seen.last()["count"] as Number).toLong())
    }

    val args = arguments(ref)
    if (args.isNotEmpty()) {
      add("send() takes the arguments its entity's match holds") {
        val sent = java.util.Collections.synchronizedList(mutableListOf<List<String>>())
        val s = Scripted(ref)
        val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, def ->
          if ("POST" != def["method"]) sent.add(arguer.carried(url, def, args))
          s.fetch.apply(url, def)
        }
        val ent = opened(at("http://api.test", chunk(2000), mapOf("system" to mapOf("fetch" to fetch))), ref)
        ent.match(LinkedHashMap(ent.match() as Map<String, Any?> + arguer.named(args)))
        ent.send(sessionContent(16))
        assertArrayEquals(sessionContent(16), s.bytes)
        assertTrue(0 < s.patches && 0 < s.reads, "${s.patches} append(s), ${s.reads} read(s)")
        assertEquals(List(s.patches + s.reads) { arguer.expected(args) }, sent.toList())
      }
    }

    add("a dropped append resumes from the offset the server holds") {
      if (t.has("fs")) {
        val file = t.tmpdir().resolve("up.bin")
        Files.write(file, sessionContent(2))
        val sdk = at(base, chunk(2000))
        val ent = opened(sdk, ref)
        planned { fault = "drop" }
        ent.send(sdk.binary.path(file.toString()))
        assertArrayEquals(sessionContent(2), stored(ent))
      }
    }

    add("a stream source that failed after bytes left is spent, never buffered") {
      if (t.has("stream")) {
        val sdk = at(base, chunk(2000))
        val ent = opened(sdk, ref)
        planned { fault = "drop" }
        val src = sdk.binary.stream(chunks(sessionContent(3)), mapOf("size" to SESSION_SIZE))
        assertEquals("binary_source_spent", refused { ent.send(src) }.code)
        assertEquals(1, reads())
      }
    }

    add("a 409 moves the append to the offset read after it") {
      val ent = opened(at(base, chunked), ref)
      planned { fault = "advance" }
      ent.send(sessionContent(4))
      assertArrayEquals(sessionContent(4), stored(ent))
      assertEquals(2, reads())
    }

    add("an expired session is final, with its status") {
      for (lapse in listOf("expire", "lapse")) {
        val ent = opened(at(base), ref)
        planned { fault = lapse }
        val err = refused { ent.send(sessionContent(5)) }
        assertEquals("binary_session_expired", err.code, lapse)
        assertEquals(404, err.status, lapse)
        planned { fault = null }
      }
    }

    add("a token resumes the session in another client") {
      val ent = opened(at(base, chunk(2000, 1)), ref)
      planned { fault = "drop" }
      assertNotNull(refused { ent.send(sessionContent(6)) })
      val token = KOTLINPACKAGE.utility.Json.parse(Struct.jsonify(ent.token())) as Map<String, Any?>
      assertEquals("session", token["binary\$"])
      assertEquals(ref.entity, token["entity"])
      val again = entity(at(base, chunk(2000)), ref).resume(token) as BinaryDelegate.SessionEntity
      again.send(sessionContent(6))
      val id = (token["match"] as Map<String, Any?>)["id"]
      assertArrayEquals(sessionContent(6), synchronized(plan) { plan.kept[id]!!.bytes.toByteArray() })
    }

    add("a token on the server its operations declare resumes there") {
      val ops = t.sub((t.config()["entity"] as Map<String, Any?>)[ref.entity], "op").values
      val points = ops.flatMap { (it as Map<String, Any?>)["points"] as List<MutableMap<String, Any?>> }
      val held = points.map { it.put("servers", listOf(mapOf("url" to base))) }
      try {
        val own = { at("", chunk(2000, 1)) }
        val ent = opened(own(), ref)
        planned { fault = "drop" }
        assertNotNull(refused { ent.send(sessionContent(10)) })
        val token = KOTLINPACKAGE.utility.Json.parse(Struct.jsonify(ent.token())) as Map<String, Any?>
        assertTrue(token["url"].toString().startsWith(base), token.toString())
        val again = entity(own(), ref).resume(token) as BinaryDelegate.SessionEntity
        again.send(sessionContent(10))
        val id = (token["match"] as Map<String, Any?>)["id"]
        assertArrayEquals(sessionContent(10), synchronized(plan) { plan.kept[id]!!.bytes.toByteArray() })
        assertEquals("binary_resume_invalid",
          refused { entity(own(), ref).resume(token + ("url" to other + "/x")) }.code)
      } finally {
        points.forEachIndexed { i, point -> held[i]?.let { point["servers"] = it } ?: point.remove("servers") }
      }
    }

    add("a token for another entity, or none, is refused") {
      val ent = entity(at(base), ref)
      for (token in listOf(null,
        mapOf("binary\$" to "session", "entity" to "other", "dialect" to ref.dialect, "match" to mapOf<String, Any?>(), "offset" to 0),
        mapOf("binary\$" to "session", "entity" to ref.entity, "dialect" to ref.dialect,
          "match" to mapOf("id" to mapOf<String, Any?>()), "offset" to 0),
        mapOf("binary\$" to "session", "entity" to ref.entity, "dialect" to ref.dialect,
          "match" to mapOf<String, Any?>(), "offset" to -1))) {
        assertEquals("binary_resume_invalid", refused { ent.resume(token) }.code, token.toString())
      }
    }

    add("a session on another origin is refused, and its URL is a secret") {
      val sdk = at(base)
      planned { fault = "elsewhere" }
      val ent = opened(sdk, ref)
      planned { fault = null }
      val told = synchronized(plan) { plan.kept[(ent.data() as Map<String, Any?>)["id"]]!!.location }
      assertTrue(!cleaned(sdk, mapOf("told" to told)).contains(told), told)
      val forms = listOf(told, told.removePrefix("http://"), "signature=$SESSION_SIGNED", SESSION_SIGNED)
      val hidden = Struct.jsonify(forms.map { "[redacted]" })
      assertEquals(hidden, cleaned(sdk, forms))
      assertEquals("binary_redirect_refused", refused { ent.send(sessionContent(7)) }.code)
      val url = ent.token()["url"].toString()
      assertTrue(url.startsWith(other), url)
      assertTrue(!cleaned(sdk, mapOf("url" to url)).contains(url), url)
      val later = at(base, mapOf("hosts" to listOf("localhost")))
      entity(later, ref).resume(ent.token())
      assertEquals(hidden, cleaned(later, forms))
    }

    add("write: false refuses before any request") {
      val ent = opened(at(base, mapOf("write" to false)), ref)
      planned { patches.clear() }
      assertEquals("binary_denied", refused { ent.send(sessionContent(8)) }.code)
      assertEquals(0, patches().size)
    }

    add("a server's max-append-size bounds each append") {
      if ("ietf" == ref.dialect) {
        val ent = opened(at(base, chunk(4000)), ref)
        planned { fault = "limit" }
        ent.send(sessionContent(9))
        val sizes = patches().map { it.length }
        assertTrue(sizes.all { it <= 1024 }, sizes.toString())
        assertArrayEquals(sessionContent(9), stored(ent))
      }
    }

    add("send() names the dialect's plugin when the SDK lacks it") {
      if (!t.has(plugin(ref))) {
        val ent = opened(at(base), ref)
        val err = refused { ent.send(sessionContent(10)) }
        assertEquals("binary_feature_inactive", err.code)
        assertTrue(err.message.contains(plugin(ref) + " plugin"), err.message)
      }
    }

    add("H32: an append answered with an offset past what it sent is refused for good") {
      val s = Scripted(ref, append = { s, _, body, _ ->
        s.bytes += body
        Said(204, mapOf("upload-offset" to SESSION_SIZE.toString()))
      })
      val (_, ent) = scriptedOpen(ref, s, chunked)
      conflicted("offset past the bytes sent") { ent.send(sessionContent(11)) }
      assertEquals(1, s.patches)
      assertEquals(1000, s.bytes.size)
    }

    add("H32: an offset read past the size is refused before any append") {
      val s = Scripted(ref, read = { s -> Said(200, mapOf("upload-offset" to "999999"),
        mapOf("id" to "s1", "size" to s.size, "offset" to 999999)) })
      val (_, ent) = scriptedOpen(ref, s, chunked)
      conflicted("read past the size") { ent.send(sessionContent(12)) }
      assertEquals(0, s.patches)
    }

    add("H32: an offset that does not fit a safe integer is refused, read or answered") {
      val huge = "99999999999999999999"
      val read = Scripted(ref, read = { s -> Said(200, mapOf("upload-offset" to huge),
        mapOf("id" to "s1", "size" to s.size)) })
      val (_, first) = scriptedOpen(ref, read)
      conflicted("read") { first.send(sessionContent(13)) }
      assertEquals(0, read.patches)
      val answered = Scripted(ref, append = { _, _, _, _ -> Said(204, mapOf("upload-offset" to huge)) })
      val (_, second) = scriptedOpen(ref, answered, chunked)
      val err = conflicted("answered") { second.send(sessionContent(13)) }
      assertTrue(err.message.contains("safe integer"), err.message)
      assertEquals(1, answered.patches)
    }

    add("H32: a 409 is judged by the offset read after it, never by its own header") {
      val s = Scripted(ref, append = { _, _, _, _ -> Said(409, mapOf("upload-offset" to SESSION_SIZE.toString())) })
      val (_, ent) = scriptedOpen(ref, s, chunk(1000, 3))
      refused { ent.send(sessionContent(14)) }
      assertEquals(0, s.bytes.size)
      assertEquals(3, s.patches)
      assertEquals(3, s.reads)
    }

    add("H32: an append answered without the offset it reached is refused") {
      val s = Scripted(ref, append = { s, _, body, _ ->
        s.bytes += body
        Said(204)
      })
      val (_, ent) = scriptedOpen(ref, s, chunked)
      val err = conflicted("no offset") { ent.send(sessionContent(15)) }
      assertTrue(err.message.contains("without the offset"), err.message)
      assertEquals(1, s.patches)
    }

    add("H32: an offset short of what was sent is continued from") {
      val s = Scripted(ref, append = { s, offset, body, last ->
        if (offset != s.bytes.size) {
          null
        } else {
          s.bytes += if (body.size <= 100) body else body.copyOfRange(0, body.size - 100)
          s.complete = s.bytes.size == s.size && ("tus" == ref.dialect || last)
          Said(204, mapOf("upload-offset" to s.bytes.size.toString()) + s.done(s.complete))
        }
      })
      val (_, ent) = scriptedOpen(ref, s, chunked)
      ent.send(sessionContent(16))
      assertArrayEquals(sessionContent(16), s.bytes)
    }

    add("bytes that a transport reads after its answer leave the digest of the session as it is") {
      val s = Scripted(ref)
      val source = Overlapped(sessionContent(18))
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, def ->
        if ("PATCH" != def["method"].toString().uppercase() || source.late != null) {
          return@BiFunction s.fetch.apply(url, def)
        }
        val body = def["body"] as InputStream
        source.late = Thread { body.use { it.readAllBytes() } }.apply {
          setUncaughtExceptionHandler { _, _ -> }
          start()
        }
        assertTrue(source.inside.await(10, TimeUnit.SECONDS), "the body was not read")
        s.bytes = source.content.copyOf(300)
        s.say(Said(500))
      }
      val ent = opened(at("http://api.test", chunked, mapOf("system" to mapOf("fetch" to fetch))), ref,
        SESSION_SIZE)
      ent.send(source)
      assertArrayEquals(source.content, s.bytes)
      assertEquals(sha256Of(source.content), ent.token()["sha256"])
    }

    add("H32: an append the server takes no bytes of is a failure") {
      val s = Scripted(ref, append = { s, _, _, _ ->
        if (20 < s.patches) Said(410, body = mapOf())
        else Said(204, mapOf("upload-offset" to s.bytes.size.toString()) + s.done(false))
      })
      val (_, ent) = scriptedOpen(ref, s, chunk(1000, 3))
      conflicted("no advance") { ent.send(sessionContent(17)) }
      assertEquals(3, s.patches)
    }

    add("H32: an empty source completes the session the dialect's way") {
      for (streamed in if (t.has("stream")) listOf(false, true) else listOf(false)) {
        val s = Scripted(ref)
        val (sdk, ent) = scriptedOpen(ref, s, mapOf(), 0)
        val none = listOf<ByteArray>()
        assertSame(ent, ent.send(if (streamed) sdk.binary.stream(none, mapOf("size" to 0)) else ByteArray(0)))
        assertEquals(if ("ietf" == ref.dialect) listOf("?1") else listOf<String>(), s.puts)
        assertTrue(s.complete, "the server does not hold the upload complete")
      }
    }

    if (t.has("stream")) {
      add("a stream that declares no bytes and gives some is refused by send()") {
        val s = Scripted(ref)
        val (sdk, ent) = scriptedOpen(ref, s, mapOf(), 0)
        val source = sdk.binary.stream(listOf(ByteArray(3)), mapOf("size" to 0))
        assertEquals("binary_source_refused", t.refused { ent.send(source) }.code)
        assertEquals(0, s.patches)
      }

      add("a send given up on as its stream stalls ends at once") {
        val (sdk, ent) = scriptedOpen(ref, Scripted(ref), mapOf(), 0)
        val never = java.util.concurrent.CountDownLatch(1)
        val source = sdk.binary.stream(stalled(never), mapOf("size" to 0))
        endsAtOnce(t, never) { signal -> ent.send(source, null, signal) }
      }
    }

    add("H32: the IETF upload ends only when the server says it is complete") {
      if ("ietf" == ref.dialect) {
        val unconfirmed = Scripted(ref, append = { s, offset, body, last ->
          if (offset != s.bytes.size) {
            null
          } else {
            s.bytes += body
            Said(204, mapOf("upload-offset" to s.bytes.size.toString()) +
              (if (last) mapOf("upload-complete" to "?0") else mapOf()))
          }
        })
        val (_, first) = scriptedOpen(ref, unconfirmed, chunked)
        conflicted("unconfirmed") { first.send(sessionContent(18)) }
        assertEquals(2, unconfirmed.reads)

        val confirmed = Scripted(ref, append = { s, offset, body, last ->
          if (offset != s.bytes.size) {
            null
          } else {
            s.bytes += body
            s.complete = last
            if (last) Said(200, mapOf("upload-complete" to "?1"), mapOf("id" to "s1"))
            else Said(204, mapOf("upload-offset" to s.bytes.size.toString()))
          }
        })
        val (_, second) = scriptedOpen(ref, confirmed, chunked)
        assertSame(second, second.send(sessionContent(18)))
        assertArrayEquals(sessionContent(18), confirmed.bytes)
      }
    }

    add("H32: an IETF append answered with Upload-Complete alone took all it was sent") {
      if ("ietf" == ref.dialect) {
        val s = Scripted(ref, append = { s, offset, body, last ->
          if (offset != s.bytes.size) {
            null
          } else {
            s.bytes += body
            s.complete = last
            Said(204, s.done(last))
          }
        })
        val (_, ent) = scriptedOpen(ref, s, chunked)
        assertSame(ent, ent.send(sessionContent(18)))
        assertArrayEquals(sessionContent(18), s.bytes)
        assertEquals(listOf(5, 1), listOf(s.patches, s.reads))
      }
    }

    add("H32: an IETF upload whose target refuses it is over") {
      if ("ietf" == ref.dialect) {
        for ((status, nth) in listOf(403 to 1, 422 to 5)) {
          val s = Scripted(ref, append = { s, _, body, _ ->
            if (nth != s.patches) {
              null
            } else {
              s.bytes += body
              s.complete = true
              Said(status, s.done(true), mapOf("message" to "refused"))
            }
          })
          val (sdk, ent) = scriptedOpen(ref, s, chunked)
          assertEquals(status, refused { ent.send(sessionContent(18)) }.status)
          val again = conflicted("sent again") { ent.send(sessionContent(18)) }
          assertTrue(again.message.contains("ended with HTTP $status"), again.message)
          assertEquals(listOf(nth, 1), listOf(s.patches, s.reads))
          val token = KOTLINPACKAGE.utility.Json.parse(Struct.jsonify(ent.token())) as Map<String, Any?>
          assertEquals(status, (token["refused"] as Number).toInt())
          assertEquals("binary_resume_invalid", refused { entity(sdk, ref).resume(token) }.code)
        }
      }
    }

    add("H32: an IETF upload that is complete before its last byte is refused") {
      if ("ietf" == ref.dialect) {
        val early = { patches: Int, s: Scripted ->
          val (_, ent) = scriptedOpen(ref, s, chunked)
          val err = conflicted("complete early") { ent.send(sessionContent(18)) }
          assertTrue(err.message.contains("before its last byte"), err.message)
          assertEquals(listOf(patches, 1), listOf(s.patches, s.reads))
        }
        for (stated in listOf(mapOf("upload-offset" to "1000"), mapOf())) {
          early(1, Scripted(ref, append = { s, _, _, _ -> Said(204, stated + s.done(true)) }))
        }
        early(0, Scripted(ref, read = { s -> Said(200, mapOf("upload-offset" to "1000") + s.done(true),
          mapOf("id" to "s1", "size" to s.size, "offset" to 1000)) }))
      }
    }

    add("H32: a parameter on a header of the IETF dialect changes nothing") {
      if ("ietf" == ref.dialect) {
        val stated = { s: Scripted -> mapOf("upload-offset" to "${s.bytes.size};a=1",
          "upload-length" to "${s.size};a", "upload-complete" to (if (s.complete) "?1" else "?0") + ";a=\"b;c\"",
          "upload-limit" to "max-size=9000;a, max-append-size=2000;a=\"b\"") }
        val s = Scripted(ref,
          read = { s -> Said(200, stated(s), mapOf("id" to "s1", "offset" to s.bytes.size)) },
          append = { s, offset, body, last ->
            if (offset != s.bytes.size) {
              null
            } else {
              s.bytes += body
              s.complete = last
              Said(204, stated(s))
            }
          })
        val (_, ent) = scriptedOpen(ref, s)
        assertSame(ent, ent.send(sessionContent(18)))
        assertArrayEquals(sessionContent(18), s.bytes)
        assertEquals(listOf(3, 1), listOf(s.patches, s.reads))
      }
    }

    add("H33: a server that rewinds after every success fails within attempts") {
      val s = Scripted(ref, append = { s, offset, body, _ ->
        when {
          50 < s.patches -> null
          0 != offset -> {
            s.bytes = ByteArray(0)
            Said(409, mapOf("upload-offset" to "0"))
          }
          else -> {
            s.bytes = body.copyOf()
            Said(204, mapOf("upload-offset" to s.bytes.size.toString()) + s.done(false))
          }
        }
      })
      val (_, ent) = scriptedOpen(ref, s, chunk(1000, 3))
      conflicted("rewinds") { ent.send(sessionContent(19)) }
      assertTrue(s.patches <= 6, "appends sent: " + s.patches)
    }

    // No promise here: a callback fails by throwing, checked or not.
    add("H22: a progress callback that throws, or rejects, changes nothing in send()") {
      val sources = mutableListOf<Pair<String, (ProjectNameSDK) -> Any?>>("bytes" to { _ -> sessionContent(20) })
      if (t.has("stream")) {
        sources.add("stream" to { sdk -> sdk.binary.stream(chunks(sessionContent(20)), mapOf("size" to SESSION_SIZE)) })
      }
      val failing = listOf<() -> Unit>({ throw RuntimeException("caller bug") },
        { throw Exception("caller bug") })
      for ((kind, make) in sources) {
        for (fails in failing) {
          val s = Scripted(ref)
          val (sdk, ent) = scriptedOpen(ref, s, chunked)
          var calls = 0
          assertSame(ent, ent.send(make(sdk), null, mapOf("progress" to { _: Map<String, Any?> ->
            calls++
            fails()
          })), kind)
          assertArrayEquals(sessionContent(20), s.bytes, kind)
          assertEquals(1, s.reads, kind)
          assertTrue(0 < calls, kind)
        }
      }
    }

    add("H22: a progress callback that throws does not cut a put()'s body") {
      val write = t.slots()["write"]!!.firstOrNull()
      if (ref === found()[0] && write != null) {
        val content = ByteArray(70000) { 7 }
        val file = t.tmpdir().resolve("up.bin")
        Files.write(file, content)
        val sources = mutableListOf<Pair<String, (ProjectNameSDK) -> Any?>>()
        if (t.has("stream")) {
          sources.add("stream" to { sdk -> sdk.binary.stream(
            (0 until content.size step 7000).map { content.copyOfRange(it, it + 7000) }.iterator(),
            mapOf("size" to content.size)) })
        }
        if (t.has("fs")) sources.add("path" to { sdk -> sdk.binary.path(file.toString()) })
        for ((kind, make) in sources) {
          val arrived = mutableListOf<Int>()
          val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
            arrived.add(try {
              (def["body"] as? InputStream)?.use { it.readAllBytes().size } ?: 0
            } catch (e: IOException) {
              throw RuntimeException(e)
            })
            linkedMapOf("status" to 200, "statusText" to "OK",
              "headers" to mapOf("content-type" to "application/json"), "body" to "{}",
              "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
          }
          val sdk = at("http://api.test", mapOf(), mapOf("system" to mapOf("fetch" to fetch)))
          val h = t.H(sdk, write)
          assertSame(h.ent, h.put(make(sdk), null,
            mapOf("progress" to { _: Map<String, Any?> -> throw RuntimeException("caller bug") })), kind)
          assertEquals(listOf(content.size), arrived, kind)
        }
      }
    }

    add("H35: send() lets the caller's stream go, whatever the end") {
      if (t.has("stream")) {
        for (status in listOf(410, 413)) {
          val s = Scripted(ref, append = { _, _, _, _ -> Said(status, body = mapOf()) })
          val (sdk, ent) = scriptedOpen(ref, s, chunked)
          val stream = CallerStream(SESSION_SIZE)
          refused { ent.send(sdk.binary.stream(stream, mapOf("size" to SESSION_SIZE))) }
          assertTrue(stream.closed, "$status: the caller's stream was kept")
        }
        val unread = Scripted(ref, read = { _ -> Said(410, body = mapOf()) })
        val (early, ent) = scriptedOpen(ref, unread)
        val caller = CallerStream(SESSION_SIZE)
        assertEquals("binary_session_expired",
          refused { ent.send(early.binary.stream(caller, mapOf("size" to SESSION_SIZE))) }.code)
        assertTrue(caller.closed, "the unread stream was kept")

        val s = Scripted(ref)
        val (sdk, longer) = scriptedOpen(ref, s, chunked, 3000)
        val stream = CallerStream(SESSION_SIZE)
        assertSame(longer, longer.send(sdk.binary.stream(stream), mapOf("size" to 3000)))
        assertEquals(3000, s.bytes.size)
        assertTrue(stream.closed, "the longer stream was kept after the send")
      }
    }

    add("H36: a resumed session refuses a source of another size") {
      val (s, token) = dropped(ref, sessionContent(21))
      assertEquals(1000L, (token["offset"] as Number).toLong())
      val again = entity(at("http://api.test", mapOf(), mapOf("system" to mapOf("fetch" to s.fetch))), ref)
      val patches = s.patches
      val bigger = sessionContent(21) + sessionContent(21)
      assertEquals("binary_resume_invalid",
        refused { (again.resume(token) as BinaryDelegate.SessionEntity).send(bigger) }.code)
      assertEquals("binary_resume_invalid", refused {
        (again.resume(token) as BinaryDelegate.SessionEntity).send(sessionContent(21), mapOf("size" to 6000))
      }.code)
      assertEquals(patches, s.patches)

      val fresh = Scripted(ref)
      val (_, ent) = scriptedOpen(ref, fresh)
      assertEquals("binary_source_refused",
        refused { ent.send(sessionContent(21), mapOf("size" to 6000)) }.code)
      val told = Scripted(ref, read = { s -> Said(200, mapOf("upload-offset" to "0", "upload-length" to "6000"),
        mapOf("id" to "s1", "size" to s.size, "offset" to 0)) })
      val (_, opened) = scriptedOpen(ref, told)
      assertEquals("binary_source_refused", refused { opened.send(sessionContent(21)) }.code)
      assertEquals(0, fresh.patches + told.patches)
    }

    add("H36: a resumed session refuses a source of other content, and takes its own") {
      val (s, token) = dropped(ref, sessionContent(22))
      assertEquals(sha256Of(sessionContent(22).copyOfRange(0, 1000)), token["sha256"])
      val again = entity(at("http://api.test", chunked, mapOf("system" to mapOf("fetch" to s.fetch))), ref)
      val patches = s.patches
      assertEquals("binary_resume_invalid",
        refused { (again.resume(token) as BinaryDelegate.SessionEntity).send(sessionContent(23)) }.code)
      assertEquals(patches, s.patches)
      val resumed = again.resume(token) as BinaryDelegate.SessionEntity
      assertSame(resumed, resumed.send(sessionContent(22)))
      assertArrayEquals(sessionContent(22), s.bytes)
      assertEquals(sha256Of(sessionContent(22)), resumed.token()["sha256"])
    }

    add("H39: a token naming credentials, another scheme or an unlisted origin is refused") {
      val token = { extra: Map<String, Any?> ->
        mapOf("binary\$" to "session", "entity" to ref.entity, "dialect" to ref.dialect,
          "match" to mapOf("id" to "s1"), "offset" to 0, "size" to 10) + extra
      }
      val ent = entity(at("http://api.test", mapOf("hosts" to listOf("cdn.test"))), ref)
      for (extra in listOf(
        mapOf("url" to "http://user:pw@api.test/upload/s1"),
        mapOf("url" to "ftp://api.test/upload/s1"),
        mapOf("url" to "ftp://cdn.test/upload/s1"),
        mapOf("url" to "javascript:alert(1)"),
        mapOf("url" to "http://elsewhere.test/upload/s1"),
        mapOf("offset" to 11),
        mapOf("sha256" to "not a digest"),
      )) {
        assertEquals("binary_resume_invalid", refused { ent.resume(token(extra)) }.code, extra.toString())
      }
      for (url in listOf("http://api.test/upload/s1", "https://cdn.test/upload/s1")) {
        assertEquals(url, (ent.resume(token(mapOf("url" to url))) as BinaryDelegate.SessionEntity).token()["url"])
      }
    }

    add("H39: a session whose Location is a query alone keeps the path of its create") {
      val s = Scripted(ref)
      s.location = "?upload_id=s1"
      val (_, ent) = scriptedOpen(ref, s)
      assertEquals(s.asked.substringBefore('?') + s.location, ent.token()["url"])
    }

    add("H39: resume() makes the token's URL and record a secret of the client") {
      val sdk = at("http://api.test")
      val url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
      val id = "CAPID-o9i8u7y6t5"
      entity(sdk, ref).resume(mapOf("binary\$" to "session", "entity" to ref.entity,
        "dialect" to ref.dialect, "match" to mapOf("id" to id), "offset" to 0, "url" to url))
      val seen = cleaned(sdk, mapOf("url" to url, "id" to id))
      assertTrue(!seen.contains("CAPSIG") && !seen.contains(id), seen)
    }

    add("H39: an append limit below the floor is refused; a limit of zero is none") {
      if ("ietf" == ref.dialect) {
        for ((limit, count) in listOf("500" to 0, "0" to 5)) {
          val s = Scripted(ref, read = { s -> Said(200, mapOf("upload-offset" to s.bytes.size.toString(),
            "upload-limit" to "max-append-size=$limit") + s.done(s.complete),
            mapOf("id" to "s1", "size" to s.size, "offset" to s.bytes.size)) })
          val (_, ent) = scriptedOpen(ref, s, chunked)
          if ("500" == limit) {
            val err = conflicted("limit") { ent.send(sessionContent(24)) }
            assertTrue(err.message.contains("500"), err.message)
          } else {
            ent.send(sessionContent(24))
          }
          assertEquals(count, s.patches, "max-append-size=$limit")
        }
      }
    }

    add("a chunk option of 0 takes the default chunk") {
      val s = Scripted(ref)
      val (_, ent) = scriptedOpen(ref, s, chunk(0))
      ent.send(sessionContent(25))
      assertEquals(1, s.patches)
      assertArrayEquals(sessionContent(25), s.bytes)
    }

    add("a source in a field the operation does not declare binary is refused, unsent") {
      val s = Scripted(ref)
      val sdk = at("http://api.test", mapOf(), mapOf("system" to mapOf("fetch" to s.fetch)))
      val err = refused {
        entity(sdk, ref).create(linkedMapOf<String, Any?>("size" to 5, "note" to sdk.binary.bytes("x")), null)
      }
      assertEquals("binary_source_refused", err.code)
      assertEquals(0, s.size)
    }

    add("a source that changes, says more than it has, or is spent is refused") {
      val write = t.slots()["write"]!!.firstOrNull()
      if (ref === found()[0] && write != null) {
        val calls = java.util.Collections.synchronizedList(mutableListOf<Int>())
        val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
          calls.add(try {
            (def["body"] as? InputStream)?.use { it.readAllBytes().size } ?: 0
          } catch (e: IOException) {
            throw RuntimeException(e)
          })
          linkedMapOf("status" to 200, "statusText" to "OK",
            "headers" to mapOf("content-type" to "application/json"), "body" to "{}",
            "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
        }
        val sdk = at("http://api.test", mapOf(), mapOf("system" to mapOf("fetch" to fetch)))
        if (t.has("stream")) {
          val more = sdk.binary.stream(listOf(ByteArray(4000)), mapOf("size" to 3000))
          val err = refused { t.H(sdk, write).put(more) }
          assertEquals("binary_source_refused", err.code)
          assertTrue(err.message.contains("more than the 3000 bytes"), err.message)

          calls.clear()
          val once = sdk.binary.stream(listOf(ByteArray(100)), mapOf("size" to 100))
          t.H(sdk, write).put(once)
          assertEquals("binary_source_spent", refused { t.H(sdk, write).put(once) }.code)
          assertEquals(listOf(100), calls.toList())
        }
        if (t.has("fs")) {
          val file = t.tmpdir().resolve("grows.bin")
          Files.write(file, ByteArray(3000) { 1 })
          val named = sdk.binary.path(file.toString())
          Files.write(file, ByteArray(10) { 2 }, java.nio.file.StandardOpenOption.APPEND)
          val err = refused { t.H(sdk, write).put(named) }
          assertEquals("binary_source_refused", err.code)
          assertTrue(err.message.contains("changed size"), err.message)
        }
      }
    }

    return out
  }

  fun cases(): List<BinaryTest.Case> {
    val refs = found()
    if (refs.isEmpty()) return listOf()
    listen()
    val out = mutableListOf<BinaryTest.Case>()
    for (ref in refs) {
      for ((name, run) in all(ref)) {
        val named = name.startsWith("send() names")
        if (named == t.has(plugin(ref))) continue
        out.add(BinaryTest.Case(ref.entity + " (" + ref.dialect + "): " + name) {
          planned {
            fault = null
            patches.clear()
            reads.clear()
          }
          run()
        })
      }
    }
    return out
  }
}
