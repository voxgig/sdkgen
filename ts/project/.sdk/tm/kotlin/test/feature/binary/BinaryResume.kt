package KOTLINPACKAGE.sdktest

// A broken save() resumed: against a raw listener that cuts its answers,
// ignores ranges, changes the file between attempts or answers a resume with
// another version; and against the test feature's store and its simulated
// body faults. Run by BinaryTest, which prints the block's counted line.

import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.IntConsumer

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.opentest4j.TestAbortedException

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.BinaryFeature
import KOTLINPACKAGE.utility.struct.Struct

private const val SIZE = 70000

private const val RSIZE = 20000

private val FULL = ByteArray(RSIZE) { i -> ((i * 11 + 17) and 255).toByte() }

@Suppress("UNCHECKED_CAST")
internal class BinaryResume(private val t: BinaryTest, private val harden: BinaryHardening) {

  // Cases run and failed.
  val tally = IntArray(2)

  // What a case plans for the listener's requests.
  private class Plan {
    val cuts = mutableListOf<Int>()
    var version = 1
    var weak = false
    var norange = false
    var lie = false
    var retagAfter = -1
    // A 200 with no length; a 206 whose range and body end that many bytes
    // early; a 206 of total * whose body is that many bytes short, once; no
    // digest of the whole file.
    var unsized = false
    var shortRange = 0
    var starShort = -1
    var nodigest = false
    val gets = mutableListOf<Map<String, String>>()
  }

  private val plan = Plan()

  private var server: ServerSocket? = null
  private var base = ""
  private var media = "application/octet-stream"

  private fun version(v: Int): ByteArray = ByteArray(SIZE) { i -> ((i * 7 + v * 31) and 255).toByte() }

  private fun gets(): List<Map<String, String>> = synchronized(plan) { plan.gets.toList() }

  private fun reset() {
    synchronized(plan) {
      plan.cuts.clear()
      plan.gets.clear()
      plan.version = 1
      plan.weak = false
      plan.norange = false
      plan.lie = false
      plan.retagAfter = -1
      plan.unsized = false
      plan.shortRange = 0
      plan.starShort = -1
      plan.nodigest = false
    }
  }

  private fun planned(change: Plan.() -> Unit) = synchronized(plan) { plan.change() }

  @Synchronized
  private fun listen(): String {
    if (server != null) return base
    val srv = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    server = srv
    val accept = Thread {
      while (!srv.isClosed) {
        try {
          val socket = srv.accept()
          val one = Thread { serve(socket) }
          one.isDaemon = true
          one.start()
        } catch (e: IOException) {
          return@Thread
        }
      }
    }
    accept.isDaemon = true
    accept.start()
    base = "http://127.0.0.1:" + srv.localPort
    return base
  }

  fun close() {
    try {
      server?.close()
    } catch (e: IOException) {
      // Closed as far as it can be.
    }
  }

  private fun serve(socket: Socket) {
    try {
      socket.use { one ->
        val input = one.getInputStream()
        val head = StringBuilder()
        while (!head.endsWith("\r\n\r\n")) {
          val b = input.read()
          if (b < 0) return
          head.append(b.toChar())
        }
        val headers = linkedMapOf<String, String>()
        for (line in head.split("\r\n")) {
          val colon = line.indexOf(':')
          if (0 < colon) headers[line.substring(0, colon).trim().lowercase()] = line.substring(colon + 1).trim()
        }
        // Everything the case planned for this request, read as it arrives:
        // once the client has the headers, the next case may set its own.
        val v: Int
        val weak: Boolean
        val norange: Boolean
        val lie: Boolean
        val cut: Int?
        val unsized: Boolean
        val shortRange: Int
        val nodigest: Boolean
        val starShort: Int
        synchronized(plan) {
          plan.gets.add(headers)
          if (0 <= plan.retagAfter && plan.retagAfter < plan.gets.size) plan.version = 2
          v = plan.version
          weak = plan.weak
          norange = plan.norange
          lie = plan.lie
          cut = if (plan.cuts.isEmpty()) null else plan.cuts.removeAt(0)
          unsized = plan.unsized
          shortRange = plan.shortRange
          nodigest = plan.nodigest
          starShort = plan.starShort
        }
        val tag = (if (weak) "W/" else "") + "\"r" + v + "\""
        val body = version(v)
        val lines = mutableListOf("content-type: $media", "etag: $tag", "accept-ranges: bytes")
        if (!nodigest) lines.add("repr-digest: " + t.sha("sha-256", body))
        val range = Regex("^bytes=(\\d+)-(\\d*)$").matchEntire(headers["range"] ?: "")
        val ifRange = headers["if-range"]
        val honour = range != null && !norange && (ifRange == null || ifRange == tag)
        var status = "200 OK"
        var part = body
        var star = false
        if (range != null && (honour || lie)) {
          val start = range.groupValues[1].toInt()
          val end = (if (range.groupValues[2].isEmpty()) SIZE - 1 else range.groupValues[2].toInt()) -
            shortRange
          part = body.copyOfRange(start, end + 1)
          status = "206 Partial Content"
          star = 0 <= starShort
          lines.add("content-range: bytes $start-$end/" + (if (star) "*" else SIZE.toString()))
          if (star) {
            part = part.copyOf(part.size - starShort)
            synchronized(plan) { plan.starShort = -1 }
          }
        }
        // Without a length the body is chunked, so a cut is not a clean end.
        val chunked = star || (unsized && status.startsWith("200"))
        lines.add(if (chunked) "transfer-encoding: chunked" else "content-length: " + part.size)
        lines.add("connection: close")
        val out = one.getOutputStream()
        out.write(("HTTP/1.1 $status\r\n" + lines.joinToString("\r\n") + "\r\n\r\n")
          .toByteArray(Charsets.ISO_8859_1))
        val sent = if (cut == null) part.size else minOf(cut, part.size)
        if (chunked) {
          out.write((Integer.toHexString(sent) + "\r\n").toByteArray(Charsets.ISO_8859_1))
          out.write(part, 0, sent)
          out.write((if (cut == null) "\r\n0\r\n\r\n" else "\r\n").toByteArray(Charsets.ISO_8859_1))
        } else {
          out.write(part, 0, sent)
        }
        out.flush()
        if (cut != null) Thread.sleep(20)
      }
    } catch (e: Exception) {
      // The client went first.
    }
  }

  private fun client(opts: Map<String, Any?>): ProjectNameSDK {
    val binary = LinkedHashMap(opts)
    binary["active"] = true
    return ProjectNameSDK(RunnerSupport.atPath(linkedMapOf("base" to listen(), "auth" to mapOf("active" to false),
      "feature" to linkedMapOf("binary" to binary))))
  }

  // A handle whose entity's match also holds a map that holds itself.
  private fun ringed(opts: Map<String, Any?>, read: BinaryTest.Slot): BinaryTest.H {
    val ring = LinkedHashMap<String, Any?>()
    ring["self"] = ring
    val h = t.H(client(opts), read)
    h.ent.match((h.ent.match() as Map<*, *>) + ("ring" to ring))
    return h
  }

  private fun partials(dir: Path): List<String> = t.listing(dir).filter { it.endsWith(".part") }

  private fun with(base: Map<String, Any?>, vararg pairs: Any?): MutableMap<String, Any?> {
    val out = LinkedHashMap(base)
    out.putAll(BinaryHardening.map(*pairs))
    return out
  }

  private fun map(vararg pairs: Any?) = BinaryHardening.map(*pairs)

  fun cases(): List<BinaryTest.Case> {
    val read = t.slots()["read"]!!.firstOrNull()
    val out = mutableListOf<BinaryTest.Case>()
    val add = { name: String, run: () -> Unit ->
      out.add(BinaryTest.Case(name) {
        reset()
        run()
      })
    }
    if (read == null || !t.has("fs")) return out
    media = t.sub(read.point, "response")["media"]?.toString() ?: "application/octet-stream"

    if (!t.has("resume")) {
      add("without the resume plugin a cut save fails once, and a token is refused") {
        planned { cuts.add(1000) }
        val h = t.H(client(mapOf()), read)
        val dir = t.tmpdir()
        t.refused { h.save(dir.resolve("r.bin"), map("keepPartial", true)) }
        assertEquals(1, gets().size)
        assertEquals(listOf<String>(), t.listing(dir))
        val err = t.refused { h.save(dir.resolve("r.bin"), map("resume", map("binary$", "resume"))) }
        assertEquals("binary_feature_inactive", err.code)
        assertTrue(err.message.contains("resume plugin"), err.message)
      }
      return out
    }

    add("a cut body is asked again from where it stopped, If-Range on its validator") {
      planned { cuts.add(1000) }
      val h = t.H(client(mapOf()), read)
      val file = t.tmpdir().resolve("r.bin")
      val seen = java.util.Collections.synchronizedList(mutableListOf<Map<String, Any?>>())
      h.save(file, null, map("progress", { p: Map<String, Any?> -> seen.add(p) }))
      assertArrayEquals(version(1), Files.readAllBytes(file))
      val g = gets()
      assertEquals(2, g.size)
      assertEquals("bytes=1000-" + (SIZE - 1), g[1]["range"])
      assertEquals("\"r1\"", g[1]["if-range"])
      val last = seen.last()
      assertEquals(SIZE.toLong(), t.num(last["count"]))
      assertEquals(2L, t.num(last["attempt"]))
      assertEquals(false, last["restarted"])
      assertEquals(listOf<String>(), partials(file.parent))
    }

    add("three cuts at different offsets still make one whole file") {
      planned { cuts.addAll(listOf(500, 20000, 9000)) }
      val h = t.H(client(mapOf()), read)
      val file = t.tmpdir().resolve("r.bin")
      h.save(file)
      assertArrayEquals(version(1), Files.readAllBytes(file))
      val g = gets()
      assertEquals(4, g.size)
      assertEquals(listOf("bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999"),
        g.subList(1, 4).map { it["range"] })
    }

    add("a server that ignores the range restarts the file from zero, and says so") {
      planned {
        cuts.add(4000)
        norange = true
      }
      val h = t.H(client(mapOf()), read)
      val file = t.tmpdir().resolve("r.bin")
      val seen = java.util.Collections.synchronizedList(mutableListOf<Map<String, Any?>>())
      h.save(file, null, map("progress", { p: Map<String, Any?> -> seen.add(p) }))
      assertArrayEquals(version(1), Files.readAllBytes(file))
      assertEquals(true, seen.last()["restarted"])
    }

    add("a file that changes between attempts is never joined: it restarts whole") {
      planned {
        cuts.add(30000)
        retagAfter = 1
      }
      val h = t.H(client(mapOf()), read)
      val file = t.tmpdir().resolve("r.bin")
      h.save(file)
      assertArrayEquals(version(2), Files.readAllBytes(file))
      assertEquals("\"r1\"", gets()[1]["if-range"])
    }

    add("with restart: false a changed file fails binary_changed, and leaves nothing") {
      planned {
        cuts.add(30000)
        retagAfter = 1
      }
      val h = t.H(client(map("restart", false)), read)
      val dir = t.tmpdir()
      assertEquals("binary_changed", t.refused { h.save(dir.resolve("r.bin")) }.code)
      assertEquals(listOf<String>(), t.listing(dir))
    }

    add("a server that answers a resume with another version is refused") {
      planned {
        cuts.add(30000)
        retagAfter = 1
        lie = true
      }
      val h = t.H(client(mapOf()), read)
      val dir = t.tmpdir()
      assertEquals("binary_truncated", t.refused { h.save(dir.resolve("r.bin")) }.code)
      assertEquals(listOf<String>(), t.listing(dir))
    }

    add("a cut body of no declared length takes its length from the resume") {
      planned {
        cuts.add(1000)
        unsized = true
      }
      val h = t.H(client(mapOf()), read)
      val file = t.tmpdir().resolve("r.bin")
      val seen = java.util.Collections.synchronizedList(mutableListOf<Map<String, Any?>>())
      h.save(file, null, map("progress", { p: Map<String, Any?> -> seen.add(p) }))
      assertArrayEquals(version(1), Files.readAllBytes(file))
      assertEquals("bytes=1000-", gets()[1]["range"])
      assertEquals(SIZE.toLong(), t.num(seen.last()["total"]))
    }

    add("a resume of no declared length that stops short of the file is refused") {
      planned {
        cuts.add(1000)
        unsized = true
        shortRange = 100
        nodigest = true
      }
      val h = t.H(client(mapOf()), read)
      val dir = t.tmpdir()
      assertEquals("binary_truncated", t.refused { h.save(dir.resolve("r.bin")) }.code)
      assertEquals(listOf<String>(), t.listing(dir))
    }

    add("a resume of unknown total is held to its own range, and asked again") {
      planned {
        cuts.add(1000)
        unsized = true
        starShort = 2000
        nodigest = true
      }
      val h = t.H(client(mapOf()), read)
      val file = t.tmpdir().resolve("r.bin")
      h.save(file)
      assertArrayEquals(version(1), Files.readAllBytes(file))
      val g = gets()
      assertEquals(listOf("bytes=1000-", "bytes=" + (SIZE - 2000) + "-" + (SIZE - 1)),
        g.subList(1, g.size).map { it["range"] })
    }

    add("a weak validator means no resume: one request, and the failure is final") {
      planned {
        cuts.add(1000)
        weak = true
      }
      val h = t.H(client(mapOf()), read)
      val dir = t.tmpdir()
      t.refused { h.save(dir.resolve("r.bin"), map("keepPartial", true)) }
      assertEquals(1, gets().size)
      assertEquals(listOf<String>(), t.listing(dir))
      assertNull(h.token())
    }

    add("the attempts option bounds the loop") {
      planned { cuts.addAll(listOf(100, 100, 100, 100)) }
      val h = t.H(client(map("attempts", 3)), read)
      val dir = t.tmpdir()
      t.refused { h.save(dir.resolve("r.bin")) }
      assertEquals(3, gets().size)
      assertEquals(listOf<String>(), t.listing(dir))
    }

    if (t.has("digest")) {
      add("the digest is verified over the whole resumed file") {
        planned { cuts.add(33333) }
        val h = t.H(client(mapOf()), read)
        h.save(t.tmpdir().resolve("r.bin"))
        assertEquals(mapOf("algorithm" to "sha-256", "verified" to true), h.info()["digest"])
      }
    }

    add("a kept partial resumes in another client from its token") {
      planned { cuts.add(5000) }
      val dir = t.tmpdir()
      val file = dir.resolve("r.bin")
      val first = t.H(client(map("attempts", 1)), read)
      t.refused { first.save(file, map("keepPartial", true)) }
      val token = first.token()!!
      assertEquals(5000L, t.num(token["offset"]))
      assertEquals(SIZE.toLong(), t.num(token["size"]))
      assertEquals("\"r1\"", token["etag"])
      assertFalse(Struct.jsonify(token).contains(dir.toString()), "the token names a path")
      assertEquals(1, partials(dir).size)

      val other = t.H(client(mapOf()), read)
      for (bad in listOf(with(token, "slot", "other"), with(token, "offset", 4000),
        with(token, "etag", "W/\"r1\""), with(token, "part", "../x.part"))) {
        assertEquals("binary_resume_invalid", t.refused { other.save(file, map("resume", bad)) }.code)
      }
      assertEquals(1, gets().size)
      other.save(file, map("resume", token))
      assertArrayEquals(version(1), Files.readAllBytes(file))
      val g = gets()
      assertEquals("bytes=5000-69999", g[1]["range"])
      assertEquals("\"r1\"", g[1]["if-range"])
      assertEquals(listOf<String>(), partials(dir))
    }

    add("a token leaves out what of the match holds itself") {
      planned { cuts.add(5000) }
      val file = t.tmpdir().resolve("r.bin")
      val first = ringed(map("attempts", 1), read)
      t.refused { first.save(file, map("keepPartial", true)) }
      val token = first.token()!!
      assertFalse((token["match"] as Map<*, *>).containsKey("ring"))
      ringed(mapOf(), read).save(file, map("resume", token))
      assertArrayEquals(version(1), Files.readAllBytes(file))
    }

    if (t.has("stream")) {
      add("stream() is not resumed: a cut stream fails once") {
        planned { cuts.add(1000) }
        val h = t.H(client(mapOf()), read)
        val reader = h.stream()
        assertThrows(Exception::class.java) { reader.use { it.readAllBytes() } }
        assertEquals(1, gets().size)
      }
    }

    // The same loop against the store and its simulated faults: no socket.
    val seed = version(3)
    val offline = { net: Map<String, Any?> ->
      ProjectNameSDK.testSDK(
        linkedMapOf("entity" to linkedMapOf(read.entity to linkedMapOf("p1" to t.params(read.point))),
          "binary" to linkedMapOf(read.entity to linkedMapOf("p1" to linkedMapOf(
            (if ("" == read.slot) "\$body" else read.slot) to
              linkedMapOf("data" to seed.clone(), "type" to media)))),
          "net" to net),
        RunnerSupport.atPath(linkedMapOf("feature" to linkedMapOf("binary" to linkedMapOf("active" to true)))))
    }

    add("offline: a cut in the store's answer is resumed to the whole file") {
      val h = t.H(offline(map("body", map("cut", map("after", 12345, "times", 2)))), read)
      val file = t.tmpdir().resolve("r.bin")
      h.save(file)
      assertArrayEquals(seed, Files.readAllBytes(file))
      if (t.has("digest")) {
        assertEquals(true, (h.info()["digest"] as Map<String, Any?>)["verified"])
      }
    }

    if (t.has("digest")) {
      add("offline: a corrupt byte fails the digest, and nothing is kept") {
        val h = t.H(offline(map("body", map("corrupt", map("at", 777)))), read)
        val dir = t.tmpdir()
        assertEquals("binary_digest_mismatch",
          t.refused { h.save(dir.resolve("r.bin"), map("keepPartial", true)) }.code)
        assertEquals(listOf<String>(), t.listing(dir))
      }
    }

    add("offline: a stall shorter than the idle limit is waited through") {
      val slept = java.util.Collections.synchronizedList(mutableListOf<Int>())
      val h = t.H(offline(map("sleep", IntConsumer { slept.add(it) },
        "body", map("stall", map("after", 100, "ms", 5)))), read)
      val file = t.tmpdir().resolve("r.bin")
      h.save(file)
      assertArrayEquals(seed, Files.readAllBytes(file))
      assertEquals(listOf(5), slept.toList())
    }

    return out
  }

  // --- the hardening cases of a resume ---------------------------------------

  // A body that sends its head and then breaks.
  private fun broken(head: ByteArray): InputStream = object : InputStream() {
    private var at = 0

    override fun read(): Int {
      val one = ByteArray(1)
      val n = read(one, 0, 1)
      return if (n < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(buf: ByteArray, off: Int, len: Int): Int {
      if (head.size <= at) throw IOException("cut")
      val n = minOf(len, head.size - at)
      System.arraycopy(head, at, buf, off, n)
      at += n
      return n
    }
  }

  private fun cut(read: BinaryTest.Slot, at: Int, vararg extra: Any?): MutableMap<String, Any?> {
    val headers = harden.typed(read, "etag", "\"k1\"", "content-length", RSIZE.toString())
    headers.putAll(map(*extra))
    return BinaryHardening.answer(200, headers, broken(FULL.copyOf(at)))
  }

  // A 206 for the rest of the file from `first`, each header overridable, or
  // left out when given as null.
  private fun rest(read: BinaryTest.Slot, first: Int, over: Map<String, Any?> = mapOf(),
    body: Any? = null): MutableMap<String, Any?> {
    val headers = harden.typed(read, "etag", "\"k1\"",
      "content-range", "bytes $first-" + (RSIZE - 1) + "/" + RSIZE,
      "content-length", (RSIZE - first).toString())
    for ((k, v) in over) {
      if (v == null) headers.remove(k) else headers[k] = v
    }
    return BinaryHardening.answer(206, headers, body ?: FULL.copyOfRange(first, RSIZE))
  }

  private fun pieces(vararg parts: ByteArray): (Int) -> ByteArray? = { n -> parts.getOrNull(n - 1) }

  private fun breaking(part: ByteArray): (Int) -> ByteArray? = { n ->
    if (1 < n) throw IOException("cut")
    part
  }

  // A body read from a script, one piece at a time, that counts its closes;
  // the script ends it with null.
  private fun held(released: AtomicInteger, script: (Int) -> ByteArray?): InputStream =
    object : InputStream() {
      private var n = 0
      private var piece: ByteArray? = ByteArray(0)
      private var at = 0

      override fun read(): Int {
        val one = ByteArray(1)
        val got = read(one, 0, 1)
        return if (got < 0) -1 else one[0].toInt() and 0xff
      }

      override fun read(buf: ByteArray, off: Int, len: Int): Int {
        var p = piece ?: return -1
        if (at == p.size) {
          piece = script(++n)
          at = 0
          p = piece ?: return -1
        }
        val k = minOf(len, p.size - at)
        System.arraycopy(p, at, buf, off, k)
        at += k
        return k
      }

      override fun close() {
        released.incrementAndGet()
      }
    }

  private fun opening(read: BinaryTest.Slot, released: AtomicInteger,
    script: (Int) -> ByteArray?): MutableMap<String, Any?> =
    BinaryHardening.answer(200, harden.typed(read, "etag", "\"k1\"",
      "content-length", RSIZE.toString()), held(released, script))

  private fun restOf(read: BinaryTest.Slot, first: Int, released: AtomicInteger,
    script: (Int) -> ByteArray?): MutableMap<String, Any?> =
    rest(read, first, mapOf(), held(released, script))

  private class Kept(val dir: Path, val file: Path, val err: SdkError, val token: Map<String, Any?>,
    val part: Path) {
    fun bytes(): ByteArray = Files.readAllBytes(part)
  }

  // A save broken at 5000 bytes that kept its partial.
  private fun kept(read: BinaryTest.Slot): Kept {
    val dir = t.tmpdir()
    val file = dir.resolve("k.bin")
    val h = t.H(harden.via(BinaryHardening.Scripted { _, _, _ -> cut(read, 5000) }, map("attempts", 1)),
      read)
    val err = t.refused { h.save(file, map("keepPartial", true)) }
    val token = h.token()!!
    return Kept(dir, file, err, token, dir.resolve(token["part"].toString()))
  }

  private fun via(reply: Reply, opts: Map<String, Any?>, read: BinaryTest.Slot,
    keep: Array<BinaryHardening.Scripted?>? = null): BinaryTest.H {
    val s = BinaryHardening.Scripted(reply)
    keep?.set(0, s)
    return t.H(harden.via(s, opts), read)
  }

  private fun code(err: Any?): String? = (err as? SdkError)?.code

  fun hardening(read: BinaryTest.Slot): List<BinaryTest.Case> {
    val out = mutableListOf<BinaryTest.Case>()
    val add = { name: String, run: () -> Unit -> out.add(BinaryTest.Case(name, run)) }
    val throwing: (Map<String, Any?>) -> Unit = { throw IllegalStateException("CALLER-CALLBACK") }

    // Every answer the loop leaves behind is let go once: a cut one before
    // the rest is asked for, a refused continuation as it fails, an aborted
    // one where the signal stopped it.
    add("every answer the loop leaves is let go once, a broken one before the rest is asked for") {
      val head = 5000
      val problems = mutableListOf<String>()
      fun expect(good: Boolean, what: String) {
        if (!good) problems.add(what)
      }

      val a = AtomicInteger()
      val b = AtomicInteger()
      val c = AtomicInteger()
      val seenAtAsk = mutableListOf<Int>()
      val file = t.tmpdir().resolve("r.bin")
      via({ _, _, n ->
        when (n) {
          1 -> opening(read, a, breaking(FULL.copyOf(head)))
          2 -> {
            seenAtAsk.add(a.get())
            restOf(read, head, b, breaking(FULL.copyOfRange(head, 2 * head)))
          }
          else -> {
            seenAtAsk.add(b.get())
            restOf(read, 2 * head, c, pieces(FULL.copyOfRange(2 * head, RSIZE)))
          }
        }
      }, mapOf(), read).save(file)
      assertArrayEquals(FULL, Files.readAllBytes(file), "the file is not the whole")
      expect(listOf(1, 1) == seenAtAsk, "cut: released before each ask $seenAtAsk")
      expect(1 == a.get() && 1 == b.get() && 1 == c.get(), "cut: released $a, $b, $c")

      val d = AtomicInteger()
      val e = AtomicInteger()
      val err = t.refused {
        via({ _, _, n ->
          if (1 == n) opening(read, d, breaking(FULL.copyOf(head)))
          else restOf(read, head + 1, e, pieces(FULL.copyOfRange(head + 1, RSIZE)))
        }, mapOf(), read).save(t.tmpdir().resolve("r.bin"))
      }
      assertEquals("binary_truncated", err.code, err.message)
      expect(1 == d.get() && 1 == e.get(), "refused: released $d, $e")

      val f = AtomicInteger()
      val signal = CompletableFuture<Any?>()
      val progress: (Map<String, Any?>) -> Unit = { signal.cancel(true) }
      val stop = t.refused {
        via({ _, _, _ -> opening(read, f, pieces(FULL.copyOf(head), FULL.copyOfRange(head, RSIZE))) },
          mapOf(), read).save(t.tmpdir().resolve("r.bin"), null,
          map("signal", signal, "progress", progress))
      }
      assertEquals("request_aborted", stop.code, stop.message)
      expect(1 == f.get(), "aborted: released $f")

      val g = AtomicInteger()
      val h2 = AtomicInteger()
      val stallSeen = mutableListOf<Int>()
      val saved = t.tmpdir().resolve("r.bin")
      via({ _, _, n ->
        if (1 == n) {
          opening(read, g) { k ->
            when (k) {
              1 -> FULL.copyOf(head)
              2 -> {
                try {
                  Thread.sleep(800)
                } catch (stalled: InterruptedException) {
                  throw InterruptedIOException("stalled")
                }
                FULL.copyOfRange(head, RSIZE)
              }
              else -> null
            }
          }
        } else {
          stallSeen.add(g.get())
          restOf(read, head, h2, pieces(FULL.copyOfRange(head, RSIZE)))
        }
      }, map("idle", 200), read).save(saved)
      assertArrayEquals(FULL, Files.readAllBytes(saved), "the stalled file is not the whole")
      expect(listOf(1) == stallSeen && 1 == g.get() && 1 == h2.get(),
        "stall: at ask $stallSeen, released $g, $h2")

      val s1 = AtomicInteger()
      val s2 = AtomicInteger()
      val shortSeen = mutableListOf<Int>()
      val ended = t.tmpdir().resolve("r.bin")
      via({ _, _, n ->
        if (1 == n) {
          opening(read, s1, pieces(FULL.copyOf(head)))
        } else {
          shortSeen.add(s1.get())
          restOf(read, head, s2, pieces(FULL.copyOfRange(head, RSIZE)))
        }
      }, mapOf(), read).save(ended)
      assertArrayEquals(FULL, Files.readAllBytes(ended), "the short file is not the whole")
      expect(listOf(1) == shortSeen && 1 == s1.get() && 1 == s2.get(),
        "short: at ask $shortSeen, released $s1, $s2")
      assertTrue(problems.isEmpty(), problems.joinToString("; "))
    }

    add("H22: a progress callback that throws is not a broken body to the resume loop") {
      val file = t.tmpdir().resolve("g.bin")
      val s = arrayOfNulls<BinaryHardening.Scripted>(1)
      via({ _, _, n -> if (1 == n) cut(read, 5000) else rest(read, 5000) }, mapOf(), read, s)
        .save(file, null, map("progress", throwing))
      assertArrayEquals(FULL, Files.readAllBytes(file))
      assertEquals(2, s[0]!!.calls())
    }

    add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was") {
      val k = kept(read)
      assertEquals("binary_truncated", k.err.code)
      val before = k.bytes()
      val others = listOf(
        "no etag" to rest(read, 5000, map("etag", null)),
        "a weak etag" to rest(read, 5000, map("etag", "W/\"k1\"")),
        "another etag" to rest(read, 5000, map("etag", "\"k2\"")),
        "another first byte" to rest(read, 4000),
        "another total" to rest(read, 5000, map("content-range", "bytes 5000-19999/30000")),
        "no total" to rest(read, 5000, map("content-range", "bytes 5000-19999/*")),
      )
      for ((name, reply) in others) {
        val err = t.refused { via({ _, _, _ -> reply }, mapOf(), read).save(k.file, map("resume", k.token)) }
        assertEquals("binary_resume_invalid", err.code, name)
        assertArrayEquals(before, k.bytes(), name)
        assertFalse(Files.exists(k.file), name)
      }
      assertEquals("binary_changed", t.refused {
        via({ _, _, _ ->
          BinaryHardening.answer(200, harden.typed(read, "etag", "\"k2\"",
            "content-length", RSIZE.toString()), FULL)
        }, map("restart", false), read).save(k.file, map("resume", k.token))
      }.code)
      assertArrayEquals(before, k.bytes())

      val elsewhere = with(k.token, "match", with(k.token["match"] as Map<String, Any?>, "other", "p2"))
      val s = arrayOfNulls<BinaryHardening.Scripted>(1)
      val none = via({ _, _, _ -> rest(read, 5000) }, mapOf(), read, s)
      assertEquals("binary_resume_invalid", t.refused { none.save(k.file, map("resume", elsewhere)) }.code)
      assertEquals(0, s[0]!!.calls())

      val h = via({ _, _, _ ->
        rest(read, 5000, map("content-digest", t.sha("sha-256", FULL.copyOfRange(5000, RSIZE))))
      }, mapOf(), read)
      h.save(k.file, map("resume", k.token))
      assertArrayEquals(FULL, Files.readAllBytes(k.file))
      assertFalse(true == (h.info()["digest"] as? Map<String, Any?>)?.get("verified"),
        "a digest of the part verified the file")
      assertEquals(listOf<String>(), partials(k.dir))
    }

    add("H24: a continuation that sends more than it declared, or starts elsewhere, is final") {
      val k = kept(read)
      val more = FULL.copyOfRange(5000, RSIZE).copyOf(RSIZE - 5000 + 100)
      val s = arrayOfNulls<BinaryHardening.Scripted>(1)
      val h = via({ _, _, _ -> rest(read, 5000, mapOf(), more) }, mapOf(), read, s)
      assertEquals("binary_truncated", t.refused { h.save(k.file, map("resume", k.token)) }.code)
      assertEquals(1, s[0]!!.calls())
      assertFalse(Files.exists(k.file))

      val dir = t.tmpdir()
      val u = arrayOfNulls<BinaryHardening.Scripted>(1)
      val g = via({ _, _, n -> if (1 == n) cut(read, 5000) else rest(read, 6000) }, mapOf(), read, u)
      assertEquals("binary_truncated", t.refused { g.save(dir.resolve("g.bin")) }.code)
      assertEquals(2, u[0]!!.calls())
      assertEquals(listOf<String>(), t.listing(dir))
    }

    add("H40: a continuation is checked as the first answer is: its media type and its coding") {
      val wrongs = listOf("another media type" to map("content-type", "text/html"),
        "a coded answer" to map("content-encoding", "gzip"))
      for ((name, over) in wrongs) {
        val dir = t.tmpdir()
        val file = dir.resolve("g.bin")
        val s = arrayOfNulls<BinaryHardening.Scripted>(1)
        val h = via({ _, _, n -> if (1 == n) cut(read, 5000) else rest(read, 5000, over) }, mapOf(), read, s)
        val err = t.refused { h.save(file, map("keepPartial", true)) }
        assertEquals("binary_type_unexpected", err.code, name)
        assertEquals(2, s[0]!!.calls(), name)
        assertFalse(Files.exists(file), name)
        val part = (err.resume as Map<String, Any?>)["part"]
        assertArrayEquals(FULL.copyOf(5000), Files.readAllBytes(dir.resolve(part.toString())),
          "$name: the continuation was written")

        val bare = t.tmpdir()
        val b = via({ _, _, n -> if (1 == n) cut(read, 5000) else rest(read, 5000, over) }, mapOf(), read)
        assertEquals("binary_type_unexpected", t.refused { b.save(bare.resolve("g.bin")) }.code, name)
        assertEquals(listOf<String>(), t.listing(bare), name)

        val k = kept(read)
        val before = k.bytes()
        val u = via({ _, _, _ -> rest(read, 5000, over) }, mapOf(), read)
        assertEquals("binary_type_unexpected", t.refused { u.save(k.file, map("resume", k.token)) }.code, name)
        assertArrayEquals(before, k.bytes(), name)
        assertFalse(Files.exists(k.file), name)
      }
    }

    if (t.has("digest")) {
      add("H41: a digest on a resumed download is verified, or it does not count") {
        val partBytes = FULL.copyOfRange(5000, RSIZE)
        val wrong = t.sha("sha-256", "another file".toByteArray(Charsets.UTF_8))
        class Resumed(val k: Kept, val h: BinaryTest.H, val err: SdkError?, val before: ByteArray)
        val resumed = { over: Map<String, Any?>, opts: Map<String, Any?> ->
          val k = kept(read)
          val before = k.bytes()
          val h = via({ _, _, _ -> rest(read, 5000, over) }, opts, read)
          val err = try {
            h.save(k.file, map("resume", k.token))
            null
          } catch (e: SdkError) {
            e
          }
          Resumed(k, h, err, before)
        }

        var r = resumed(map("content-digest", wrong), mapOf())
        assertEquals("binary_digest_mismatch", code(r.err), "a wrong digest of the part passed")
        assertFalse(Files.exists(r.k.file))

        r = resumed(map("content-digest", t.sha("sha-256", partBytes)), map("digest", map("required", true)))
        assertEquals("binary_digest_required", code(r.err), "a digest of the part stood for the file")
        assertFalse(Files.exists(r.k.file))
        assertArrayEquals(r.before, r.k.bytes())

        r = resumed(map("content-digest", t.sha("sha-256", partBytes)), mapOf())
        assertNull(r.err)
        assertFalse(true == (r.h.info()["digest"] as? Map<String, Any?>)?.get("verified"),
          "a digest of the part verified the file")

        for (alg in listOf("sha-256", "sha-512")) {
          r = resumed(map("repr-digest", t.sha(alg, FULL)), map("digest", map("required", true)))
          assertNull(r.err, alg)
          assertArrayEquals(FULL, Files.readAllBytes(r.k.file), alg)
          assertEquals(mapOf("algorithm" to alg, "verified" to true), r.h.info()["digest"], alg)
        }

        r = resumed(map("repr-digest", wrong), mapOf())
        assertEquals("binary_digest_mismatch", code(r.err))
        assertFalse(Files.exists(r.k.file))

        val dir = t.tmpdir()
        val h = via({ _, _, n -> if (1 == n) cut(read, 5000) else rest(read, 5000, map("content-digest", wrong)) },
          mapOf(), read)
        assertEquals("binary_digest_mismatch", t.refused { h.save(dir.resolve("g.bin")) }.code,
          "a continuation's wrong digest passed")
        assertEquals(listOf<String>(), t.listing(dir))
        val g = via({ _, _, n ->
          if (1 == n) cut(read, 5000, "repr-digest", t.sha("sha-256", FULL))
          else rest(read, 5000, map("content-digest", t.sha("sha-256", partBytes)))
        }, mapOf(), read)
        g.save(dir.resolve("g.bin"))
        assertArrayEquals(FULL, Files.readAllBytes(dir.resolve("g.bin")))
        assertEquals(true, (g.info()["digest"] as Map<String, Any?>)["verified"])
      }
    }

    add("H25: a kept partial that is a link, has another name, or other content is refused") {
      val k = kept(read)
      assertTrue(k.token["sha256"] is String, "the token binds no content")
      val before = k.bytes()
      val victim = t.tmpdir().resolve("victim.bin")
      val resume = { file: Path, token: Map<String, Any?> ->
        val s = arrayOfNulls<BinaryHardening.Scripted>(1)
        val h = via({ _, _, _ -> rest(read, 5000) }, mapOf(), read, s)
        val err = t.refused { h.save(file, map("resume", token)) }
        assertEquals(0, s[0]!!.calls())
        err.code
      }

      Files.write(victim, before)
      val away = k.part.resolveSibling(k.part.fileName.toString() + ".away")
      Files.move(k.part, away)
      val linked = try {
        Files.createSymbolicLink(k.part, victim)
        true
      } catch (e: Exception) {
        println("binary: H25 has no link here (" + e.javaClass.simpleName + "), so the link is not checked")
        false
      }
      if (linked) {
        assertEquals("binary_resume_invalid", resume(k.file, k.token), "a link")
        assertArrayEquals(before, Files.readAllBytes(victim))
        Files.delete(k.part)
      }
      Files.move(away, k.part)

      val hard = victim.resolveSibling("victim.hard")
      val twice = try {
        Files.getAttribute(k.part, "unix:nlink", LinkOption.NOFOLLOW_LINKS)
        Files.createLink(hard, k.part)
        true
      } catch (e: Exception) {
        println("binary: H25 has no hard link or link count here (" + e.javaClass.simpleName +
          "), so a second name is not checked")
        false
      }
      if (twice) {
        assertEquals("binary_resume_invalid", resume(k.file, k.token), "a second link")
        Files.delete(hard)
      }

      val other = before.clone()
      other[100] = (other[100].toInt() xor 0xff).toByte()
      Files.write(k.part, other)
      assertEquals("binary_resume_invalid", resume(k.file, k.token), "other content")
      assertArrayEquals(other, k.bytes())
      Files.write(k.part, before)

      assertEquals("binary_resume_invalid", resume(k.dir.resolve("z.bin"), k.token), "another destination")
      assertEquals("binary_resume_invalid", resume(k.dir.resolve("k"), k.token), "a destination it prefixes")
      val unbound = LinkedHashMap(k.token)
      unbound.remove("sha256")
      assertEquals("binary_resume_invalid", resume(k.file, unbound), "no hash")
      assertArrayEquals(before, k.bytes())
      assertFalse(Files.exists(k.file))
    }

    add("H25: a partial swapped for a link while it is written is never moved into place") {
      val j = kept(read)
      var replaced = false
      val replace: (Map<String, Any?>) -> Unit = {
        if (!replaced) {
          replaced = true
          val other = FULL.clone()
          other[0] = (other[0].toInt() xor 0xff).toByte()
          Files.move(j.part, j.part.resolveSibling(j.part.fileName.toString() + ".away"))
          Files.write(j.part, other)
        }
      }
      val g = via({ _, _, _ -> rest(read, 5000) }, mapOf(), read)
      val other = t.refused { g.save(j.file, map("resume", j.token), map("progress", replace)) }
      assertTrue(replaced, "no progress was reported")
      assertEquals("binary_resume_invalid", other.code, other.message)
      assertFalse(Files.exists(j.file), "another file was moved into place")

      val k = kept(read)
      val victim = t.tmpdir().resolve("victim.bin")
      Files.writeString(victim, "VICTIM")
      val probe = victim.resolveSibling("probe.link")
      try {
        Files.createSymbolicLink(probe, victim)
        Files.delete(probe)
      } catch (e: Exception) {
        println("binary: H25 has no link here, so a swap is not checked")
        throw TestAbortedException("no symbolic link on this platform")
      }
      var swapped = false
      val swap: (Map<String, Any?>) -> Unit = {
        if (!swapped) {
          swapped = true
          Files.move(k.part, k.part.resolveSibling(k.part.fileName.toString() + ".away"))
          Files.createSymbolicLink(k.part, victim)
        }
      }
      val h = via({ _, _, _ -> rest(read, 5000) }, mapOf(), read)
      val err = t.refused { h.save(k.file, map("resume", k.token), map("progress", swap)) }
      assertTrue(swapped, "no progress was reported")
      assertEquals("binary_resume_invalid", err.code, err.message)
      assertEquals("VICTIM", Files.readString(victim))
      assertFalse(Files.exists(k.file), "the destination was written")
    }

    add("H26: a failed save's token is on its error, and a later save of the slot keeps it") {
      val dir = t.tmpdir()
      val h = via({ _, d, n ->
        if (1 == n) cut(read, 7000)
        else if ((d["headers"] as? Map<String, Any?>)?.get("range") != null) rest(read, 7000)
        else BinaryHardening.answer(200, harden.typed(read, "etag", "\"k1\""), FULL)
      }, map("attempts", 1), read)
      val err = t.refused { h.save(dir.resolve("a.bin"), map("keepPartial", true)) }
      val resume = err.resume as Map<String, Any?>
      assertEquals(7000L, t.num(resume["offset"]))
      assertFalse(Struct.jsonify(err.toMap()).contains(dir.toString()), "the error names a path")
      // The error masks a credential that the token's match holds.
      val token = h.token()!!
      assertEquals(token, resume + ("match" to token["match"]))
      h.save(dir.resolve("b.bin"))
      assertEquals(token, h.token())
      h.save(dir.resolve("a.bin"), map("resume", resume))
      assertArrayEquals(FULL, Files.readAllBytes(dir.resolve("a.bin")))
      assertNull(h.token())
      assertEquals(listOf("a.bin", "b.bin"), t.listing(dir))
    }

    add("H44: a write that fails partway through a chunk keeps the partial its token resumes") {
      val dir = t.tmpdir()
      val file = dir.resolve("w.bin")
      val s = arrayOfNulls<BinaryHardening.Scripted>(1)
      val h = via({ _, _, _ -> quarters(read) }, mapOf(), read, s)
      val err = faulted("pwrite", filling()).use {
        t.refused { h.save(file, map("keepPartial", true)) }
      }
      assertEquals("binary_path_refused", err.code, err.message)
      assertEquals(1, s[0]!!.calls(), "a failed write was asked for again")
      val token = err.resume as Map<String, Any?>?
      assertTrue(token != null && 0 < t.num(token["offset"]), "the error carries no token")
      val offset = t.num(token!!["offset"])
      val part = dir.resolve(token["part"].toString())
      assertTrue(Files.exists(part), "the token's partial is gone")
      val held = Files.size(part)
      assertEquals(offset, held, "the partial holds $held bytes, its token $offset")
      via({ _, _, _ -> rest(read, offset.toInt()) }, mapOf(), read).save(file, map("resume", token))
      assertArrayEquals(FULL, Files.readAllBytes(file))
      assertEquals(listOf<String>(), partials(dir))
    }

    add("H44: a partial that cannot be rolled back is not kept") {
      val dir = t.tmpdir()
      val file = dir.resolve("w.bin")
      val h = via({ _, _, _ -> quarters(read) }, mapOf(), read)
      val truncations = AtomicInteger()
      val err = faulted("pwrite", filling()).use {
        faulted("ftruncate", stuck(truncations)).use {
          t.refused { h.save(file, map("keepPartial", true)) }
        }
      }
      assertEquals("binary_path_refused", err.code, err.message)
      val token = err.resume as Map<String, Any?>?
      assertNull(token, "the error carries a token from " + token?.get("offset"))
      assertNull(h.token(), "the client holds a token for the slot")
      assertEquals(listOf<String>(), partials(dir), "a partial is left beside the destination")
      assertFalse(Files.exists(file), "the destination was written")
      assertTrue(0 < truncations.get(), "the partial was never cut back")
    }

    add("H44: a restart whose truncation fails lets its answer go") {
      val dir = t.tmpdir()
      val released = AtomicInteger()
      val s = arrayOfNulls<BinaryHardening.Scripted>(1)
      val h = via({ _, _, n ->
        if (1 == n) cut(read, 5000)
        else BinaryHardening.answer(200, harden.typed(read, "etag", "\"k2\"",
          "content-length", RSIZE.toString()), held(released, pieces(FULL)))
      }, mapOf(), read, s)
      val err = faulted("ftruncate", stuck(AtomicInteger())).use {
        t.refused { h.save(dir.resolve("g.bin"), map("keepPartial", true)) }
      }
      assertEquals("binary_path_refused", err.code, err.message)
      assertEquals(2, s[0]!!.calls())
      assertEquals(1, released.get(), "the restart's answer was let go " + released.get() + " time(s)")
      assertEquals(listOf<String>(), partials(dir), "a partial is left beside the destination")
      assertNull(h.token(), "the client holds a token for the slot")
    }

    return out
  }

  // The fs plugin's write or truncate swapped for a fault until closed. The
  // plugin is found through the feature, since this file compiles without it.
  private fun faulted(seam: String, fault: Function<*>): Closeable {
    val feature = t.client().binaryFeature as BinaryFeature
    val plugins = BinaryFeature::class.java.getDeclaredField("plugins")
      .also { it.isAccessible = true }.get(feature) as Map<String, Any?>
    val fs = plugins.getValue("fs")!!
    val field = fs.javaClass.getDeclaredField(seam).also { it.isAccessible = true }
    val real = field.get(fs)
    field.set(fs, fault)
    return Closeable { field.set(fs, real) }
  }

  // A disk that fills: the first write passes, the second writes half of what
  // it is given, and every one after fails.
  private fun filling(): (FileChannel, ByteBuffer, Long) -> Int {
    var calls = 0
    return { channel, data, at ->
      calls++
      if (2 < calls) throw IOException("No space left on device")
      val some = data.duplicate()
      if (2 == calls) some.limit(some.position() + some.remaining() / 2)
      val wrote = channel.write(some, at)
      data.position(data.position() + wrote)
      wrote
    }
  }

  private fun stuck(calls: AtomicInteger): (FileChannel, Long) -> Unit = { _, _ ->
    calls.incrementAndGet()
    throw IOException("Input/output error")
  }

  // The whole file, with a strong validator, a quarter at a time.
  private fun quarters(read: BinaryTest.Slot): MutableMap<String, Any?> {
    val q = RSIZE / 4
    return opening(read, AtomicInteger(), pieces(FULL.copyOfRange(0, q), FULL.copyOfRange(q, 2 * q),
      FULL.copyOfRange(2 * q, 3 * q), FULL.copyOfRange(3 * q, RSIZE)))
  }
}
