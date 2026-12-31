package KOTLINPACKAGE.sdktest

// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity.

import java.io.ByteArrayOutputStream
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.net.InetSocketAddress
import java.util.stream.Stream

import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.BinaryDelegate
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError

@Suppress("UNCHECKED_CAST")
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class CodecTest {

  private val handleClass = "KOTLINPACKAGE.utility.codec.HandleCodec"

  private val writes = listOf("create", "update", "patch")

  private class Answer(val status: Int, val type: String, val body: ByteArray)

  private class Arrived(val type: String, val body: ByteArray)

  /** One expected item: a text value, or a file part. */
  private data class Expect(
    val name: String,
    val value: String? = null,
    val file: String? = null,
    val filename: String? = null,
    val type: String? = null,
  )

  private class Case(val name: String, val run: (ProjectNameSDK) -> Unit)

  private var server: HttpServer? = null
  private var base = ""
  @Volatile private var answer = Answer(200, "application/json", ByteArray(0))
  private val arrivals = mutableListOf<Arrived>()
  private var ran = 0
  private var failed = 0

  private val probe = ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to "http://127.0.0.1:1", "auth" to mapOf("active" to false))))

  private fun config(): MutableMap<String, Any?> = probe.getRootCtx().config!!

  // Entity name to the client method that builds one.
  private fun accessors(): Map<String, Method> {
    val out = sortedMapOf<String, Method>()
    val entities = config()["entity"] as? Map<String, Any?> ?: return out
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
      if (entities.containsKey(ent.name)) {
        out[ent.name] = m
      }
    }
    return out
  }

  // An upload session's append is its driver's, not a slot.
  private fun session(accessor: Method): Boolean =
    accessor.invoke(probe, *arrayOf<Any?>(null)) is BinaryDelegate.SessionEntity

  // Headers that state a transfer's length, range or condition. A value of a
  // test's own there would spoil it, so a point that requires one goes without.
  private val transferHeaders =
    listOf("accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range")

  // The match and data a call on the point needs: its path parameters and the
  // fields its selector requires.
  private fun params(point: Map<String, Any?>): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (part in point["parts"] as? List<*> ?: listOf<Any?>()) {
      val m = Regex("^\\{(.+)\\}$").matchEntire(part.toString())
      if (m != null) {
        out[m.groupValues[1]] = "p1"
      }
    }
    for (key in (point["select"] as? Map<String, Any?>)?.get("exist") as? List<*> ?: listOf<Any?>()) {
      out.putIfAbsent(key.toString(), "p1")
    }
    for (arg in (point["args"] as? Map<String, Any?>)?.get("header") as? List<Map<String, Any?>> ?: listOf()) {
      if ((arg["orig"] ?: arg["name"]).toString().lowercase() in transferHeaders) out.remove(arg["name"].toString())
    }
    return out
  }

  private fun rawBinary(part: Any?): Boolean =
    "raw" == (part as? Map<String, Any?>)?.get("kind") && true == (part as? Map<String, Any?>)?.get("binary")

  // The label of each endpoint left out, by the line that names it.
  private val left = sortedMapOf<String, String>()

  private fun labelOf(ename: String, opname: String, point: Map<String, Any?>): String =
    "$ename.$opname" + (action(point)?.let { ":$it" } ?: "")

  private fun isCoded(side: Any?): Boolean =
    (side as? Map<String, Any?>)?.get("kind") in listOf("form", "multipart", "raw")

  // Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
  // sends the body of a write and reads the answer of a load.
  private fun coded(): List<Pair<String, Boolean>> {
    val out = mutableListOf<Pair<String, Boolean>>()
    for ((ename, entity) in (config()["entity"] as? Map<String, Any?> ?: mapOf()).toSortedMap()) {
      val ops = (entity as Map<String, Any?>)["op"] as? Map<String, Any?> ?: mapOf()
      for ((opname, op) in ops.toSortedMap()) {
        for (point in (op as Map<String, Any?>)["points"] as? List<Map<String, Any?>> ?: listOf()) {
          val sends = isCoded(point["body"])
          val answers = isCoded(point["response"])
          if (sends || answers) {
            out.add(labelOf(ename, opname, point) to
              ((sends && writes.contains(opname)) || (answers && "load" == opname)))
          }
        }
      }
    }
    return out
  }

  // An operation's endpoints that a call reaches without a transfer header, for which the
  // suite has no value: another one is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  private fun reachable(ename: String, ops: Map<String, Any?>, opname: String): List<Map<String, Any?>> {
    val points = (ops[opname] as? Map<String, Any?>)?.get("points") as? List<Map<String, Any?>> ?: listOf()
    return points.filter { point ->
      val rivals = points.count { action(point) != null || action(it) == null }
      val header = if (1 < rivals) transferHeader(point) else null
      if (header != null && (isCoded(point["body"]) || isCoded(point["response"]))) {
        val label = labelOf(ename, opname, point)
        left["codec: $label left out, its endpoint requires $header"] = label
      }
      header == null
    }
  }

  // The first transfer header the point's selector requires.
  private fun transferHeader(point: Map<String, Any?>): String? {
    val exist = (point["select"] as? Map<String, Any?>)?.get("exist") as? List<*> ?: listOf<Any?>()
    val headers = (point["args"] as? Map<String, Any?>)?.get("header") as? List<Map<String, Any?>> ?: listOf()
    return headers.filter { it["name"] in exist }.map { (it["orig"] ?: it["name"]).toString() }
      .firstOrNull { it.lowercase() in transferHeaders }
  }

  // An entity's slots as the generator defines them, each to the op that reads
  // it and the op that writes it: a raw binary load reads one, a raw binary
  // update, patch or create writes one, and an unnamed write is a slot only
  // beside an unnamed read.
  private fun slots(ops: Map<String, Any?>): Map<String, Array<String?>> {
    val out = sortedMapOf<String, Array<String?>>()
    for (p in (ops["load"] as? Map<String, Any?>)?.get("points") as? List<*> ?: listOf<Any?>()) {
      val point = p as Map<String, Any?>
      if (rawBinary(point["response"])) {
        out.getOrPut(action(point) ?: "") { arrayOf(null, null) }[0] = "load"
      }
    }
    for (opname in listOf("update", "patch", "create")) {
      for (p in (ops[opname] as? Map<String, Any?>)?.get("points") as? List<*> ?: listOf<Any?>()) {
        val point = p as Map<String, Any?>
        val name = action(point) ?: ""
        if (!rawBinary(point["body"]) || ("" == name && !out.containsKey(""))) continue
        val slot = out.getOrPut(name) { arrayOf(null, null) }
        if (slot[1] == null) slot[1] = opname
      }
    }
    return out
  }

  private fun writesSlot(ops: Map<String, Any?>, opname: String, point: Map<String, Any?>): Boolean =
    rawBinary(point["body"]) && opname == slots(ops)[action(point) ?: ""]?.get(1)

  private fun action(point: Map<String, Any?>): String? =
    (point["select"] as? Map<String, Any?>)?.get("\$action") as? String

  private fun select(point: Map<String, Any?>): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    action(point)?.let { out["\$action"] = it }
    return out
  }

  private fun content(name: String): ByteArray =
    ("file:" + name + "\u0000ÿ\r\n--").toByteArray(Charsets.ISO_8859_1)

  private fun latin1(bytes: ByteArray): String = String(bytes, Charsets.ISO_8859_1)

  private fun call(target: Any, method: String, types: Array<Class<*>>, vararg args: Any?): Any? =
    try {
      target.javaClass.getMethod(method, *types).invoke(target, *args)
    } catch (e: InvocationTargetException) {
      throw e.cause ?: e
    }

  private fun handle(ent: Any, slot: String?): Any =
    (if (slot == null) call(ent, "binary", arrayOf()) else
      call(ent, "binary", arrayOf(String::class.java), slot))!!

  // The data a form or multipart point is sent, and the items it must arrive as.
  private fun plan(client: ProjectNameSDK, body: Map<String, Any?>,
    data: MutableMap<String, Any?>): List<Expect> {
    val form = "form" == body["kind"]
    val expect = mutableListOf<Expect>()
    for (f in body["fields"] as? List<*> ?: listOf<Any?>()) {
      val field = f as Map<String, Any?>
      val name = field["name"].toString()
      if (true == field["binary"]) {
        val type = if (form) null else field["media"] as? String ?: "application/octet-stream"
        data[name] = client.binary.bytes(content(name), "/local/dir/$name.bin", type)
        expect.add(if (form) Expect(name, value = latin1(content(name)))
        else Expect(name, file = latin1(content(name)),
          filename = name.substring(name.lastIndexOfAny(charArrayOf('/', '\\')) + 1) + ".bin", type = type))
      } else if ("deepObject" == field["style"]) {
        val list = true == field["list"]
        data[name] = if (list) listOf("a", "b c")
          else linkedMapOf("a" to "b c", "d" to listOf(linkedMapOf("e" to listOf("f"))))
        expect.add(Expect(name + (if (list) "[]" else "[a]"), value = if (list) "a" else "b c"))
        expect.add(Expect(name + (if (list) "[]" else "[d][0][e][]"), value = if (list) "b c" else "f"))
      } else if (true == field["list"]) {
        data[name] = listOf("a", "b c")
        expect.add(Expect(name, value = "a"))
        expect.add(Expect(name, value = "b c"))
      } else if (field["join"] is String) {
        data[name] = listOf("a", "b")
        expect.add(Expect(name, value = "a" + field["join"] + "b"))
      } else {
        data[name] = "v\"" + name + "\r\n"
        expect.add(Expect(name, value = latin1(("v\"" + name + "\r\n").toByteArray(Charsets.UTF_8))))
      }
    }
    return expect
  }

  private fun multipart(arrived: Arrived): List<Expect> {
    val bm = Regex("boundary=([^;]+)").find(arrived.type)
    assertNotNull(bm, "no boundary in " + arrived.type)
    val boundary = bm!!.groupValues[1]
    val text = latin1(arrived.body)
    assertTrue(text.endsWith("--$boundary--\r\n"), "the body does not close")
    val chunks = text.split("--$boundary")
    val disp = Regex("^Content-Disposition: form-data; name=\"([^\"]*)\"(?:; filename=\"([^\"]*)\")?$",
      RegexOption.MULTILINE)
    val ctype = Regex("^Content-Type: (.*)$", RegexOption.MULTILINE)
    val parts = mutableListOf<Expect>()
    for (chunk in chunks.subList(1, chunks.size - 1)) {
      val at = chunk.indexOf("\r\n\r\n")
      val head = chunk.substring(2, at)
      val body = chunk.substring(at + 4, chunk.length - 2)
      val dm = disp.find(head)
      assertNotNull(dm, "a part without a disposition: $head")
      val type = ctype.find(head)?.groupValues?.get(1)
      val filename = dm!!.groups[2]?.value
      parts.add(if (filename == null) Expect(dm.groupValues[1], value = body)
      else Expect(dm.groupValues[1], file = body, filename = filename, type = type))
    }
    return parts
  }

  // Form pairs, each value its bytes as latin1.
  private fun form(arrived: Arrived): List<Expect> {
    val text = latin1(arrived.body)
    if (text.isEmpty()) return listOf()
    return text.split("&").map {
      val kv = it.split("=", limit = 2)
      Expect(unescape(kv[0]), value = unescape(if (kv.size < 2) "" else kv[1]))
    }
  }

  private fun unescape(text: String): String {
    val out = ByteArrayOutputStream()
    var i = 0
    while (i < text.length) {
      val c = text[i]
      when (c) {
        '+' -> out.write(' '.code)
        '%' -> {
          out.write(text.substring(i + 1, i + 3).toInt(16))
          i += 2
        }
        else -> out.write(c.code)
      }
      i++
    }
    return latin1(out.toByteArray())
  }

  private fun only(got: List<Expect>, expect: List<Expect>): List<Expect> =
    got.filter { g -> expect.any { it.name == g.name } }

  private fun arrived(): Arrived = synchronized(arrivals) {
    assertFalse(arrivals.isEmpty(), "nothing arrived")
    arrivals.last()
  }

  private fun json(): ByteArray = "{\"id\":\"p1\"}".toByteArray(Charsets.UTF_8)

  private fun cases(): List<Case> {
    val out = mutableListOf<Case>()
    val entities = config()["entity"] as Map<String, Any?>

    for ((ename, accessor) in accessors()) {
      val ops = ((entities[ename] as Map<String, Any?>)["op"] as? Map<String, Any?> ?: mapOf())
        .toSortedMap()
      for (opname in ops.keys) {
        for (point in reachable(ename, ops, opname)) {
          val label = labelOf(ename, opname, point)
          val rb = point["body"] as? Map<String, Any?> ?: mapOf()
          val rs = point["response"] as? Map<String, Any?> ?: mapOf()
          val rbkind = rb["kind"]
          val entity = { client: ProjectNameSDK -> accessor.invoke(client, *arrayOf<Any?>(null)) as SdkEntity }

          if (("form" == rbkind || "multipart" == rbkind) && writes.contains(opname)) {
            out.add(Case("$label sends a $rbkind body") { client ->
              val data = linkedMapOf<String, Any?>()
              data.putAll(params(point))
              data.putAll(select(point))
              val expect = plan(client, rb, data)
              answer = Answer(200, "application/json", json())
              call(entity(client), opname, arrayOf(MutableMap::class.java, MutableMap::class.java),
                data, null)
              val got = arrived()
              if ("form" == rbkind) {
                assertEquals(rb["media"], got.type)
                assertEquals(expect, only(form(got), expect))
              } else {
                assertEquals(expect, only(multipart(got), expect))
              }
            })
          }

          if ("raw" == rbkind && writes.contains(opname)) {
            out.add(Case("$label refuses a bare stream past limit.buffer, read no further") { _ ->
              val small = ProjectNameSDK(RunnerSupport.atPath(
                linkedMapOf<String, Any?>("base" to base, "auth" to mapOf("active" to false), "limit" to mapOf("buffer" to 1024))))
              var pulled = 0
              val stream = object : java.io.InputStream() {
                override fun read(): Int = -1

                override fun read(buf: ByteArray, off: Int, len: Int): Int {
                  if (64 <= pulled) return -1
                  pulled++
                  val n = minOf(512, len)
                  java.util.Arrays.fill(buf, off, off + n, 0.toByte())
                  return n
                }
              }
              val ent = entity(small)
              ent.data(params(point))
              ent.match(params(point))
              val data = params(point)
              data.putAll(select(point))
              data["\$body"] = stream
              val refused = try {
                call(ent, opname, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null)
                null
              } catch (err: SdkError) {
                err
              }
              assertNotNull(refused, "a bare stream past limit.buffer was sent")
              assertEquals("binary_too_large", refused!!.code)
              assertTrue(refused.message.contains("client.binary.stream("), refused.message)
              assertTrue(pulled <= 4, "the stream was read on to chunk $pulled")
              synchronized(arrivals) {
                assertTrue(arrivals.isEmpty(), "the body was sent")
              }
              answer = Answer(200, "application/json", json())
              data["\$body"] = java.io.ByteArrayInputStream(ByteArray(1024))
              call(ent, opname, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null)
              assertEquals(1024, arrived().body.size)
            })
            val bin = true == rb["binary"]
            val slot = writesSlot(ops, opname, point)
            if (!session(accessor)) out.add(Case("$label sends a raw " + (if (bin) "binary" else "text") + " body") { client ->
              answer = Answer(200, "application/json", json())
              val ent = entity(client)
              ent.data(params(point))
              ent.match(params(point))
              if (slot) {
                val got = call(handle(ent, action(point)), "put",
                  arrayOf(Any::class.java, Map::class.java, Map::class.java),
                  client.binary.bytes(content(label), null, rb["media"] as? String), null, null)
                assertSame(ent, got)
                assertArrayEquals(content(label), arrived().body)
              } else if (bin) {
                val data = params(point)
                data.putAll(select(point))
                data["\$body"] = client.binary.bytes(content(label), null, rb["media"] as? String)
                assertSame(ent, call(ent, opname, arrayOf(MutableMap::class.java, MutableMap::class.java),
                  data, null))
                assertArrayEquals(content(label), arrived().body)
              } else {
                val data = params(point)
                data.putAll(select(point))
                data["\$body"] = "text \"$label\"\n"
                call(ent, opname, arrayOf(MutableMap::class.java, MutableMap::class.java), data, null)
                assertEquals("text \"$label\"\n", String(arrived().body, Charsets.UTF_8))
              }
              assertEquals(rb["media"], arrived().type)
            })
          }

          if ("raw" == rs["kind"] && "load" == opname) {
            val bin = true == rs["binary"]
            out.add(Case("$label reads a raw " + (if (bin) "binary" else "text") + " body") { client ->
              val ent = entity(client)
              ent.data(params(point))
              ent.match(params(point))
              val req = params(point)
              req.putAll(select(point))
              if (bin) {
                answer = Answer(200, rs["media"] as String, content(label))
                val bytes = call(handle(ent, action(point)), "bytes",
                  arrayOf(Map::class.java, Map::class.java), null, null) as ByteArray
                assertArrayEquals(content(label), bytes)
                val refused = try {
                  ent.load(req, null)
                  null
                } catch (err: SdkError) {
                  err
                }
                assertNotNull(refused, "a plain load of bytes was not refused")
                assertEquals("binary_sink_required", refused!!.code)
              } else {
                answer = Answer(200, rs["media"] as String,
                  "café $label".toByteArray(Charsets.UTF_8))
                val explain = mutableMapOf<String, Any?>()
                assertSame(ent, ent.load(req, mutableMapOf("explain" to explain)))
                assertEquals("café $label", (ent.data() as Map<String, Any?>)["\$body"])
                assertEquals("café $label", (explain["result"] as Map<String, Any?>)["text"])
              }
            })
          }
        }
      }
    }
    out.addAll(storeCases())
    return out
  }

  private fun offline(entity: Map<String, Any?>, binary: Map<String, Any?>?): ProjectNameSDK {
    val testopts = linkedMapOf<String, Any?>("entity" to entity)
    if (binary != null) {
      testopts["binary"] = binary
    }
    return ProjectNameSDK.testSDK(testopts, null)
  }

  private fun nest(vararg pairs: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    for (i in pairs.indices step 2) {
      out[pairs[i] as String] = pairs[i + 1]
    }
    return out
  }

  private fun store(client: ProjectNameSDK): Map<String, Any?> =
    client.features.first { "test" == it.name }
      .let { call(it, "slots", arrayOf()) as Map<String, Any?> }

  // The test feature's byte store, offline: a slot never written, a seeded
  // one, a round trip outside the record, and a multipart field's slot.
  private fun storeCases(): List<Case> {
    val out = mutableListOf<Case>()
    val entities = config()["entity"] as Map<String, Any?>
    for ((ename, accessor) in accessors()) {
      val ops = (entities[ename] as Map<String, Any?>)["op"] as? Map<String, Any?> ?: mapOf()
      val entity = { client: ProjectNameSDK -> accessor.invoke(client, *arrayOf<Any?>(null)) as SdkEntity }
      val reads = sortedMapOf<String, Map<String, Any?>>()
      for (point in reachable(ename, ops, "load")) {
        if (rawBinary(point["response"])) reads[action(point) ?: ""] = point
      }

      if (reads.isNotEmpty()) {
        out.add(Case("$ename: data() refuses a binary source, and keeps the record it had") { client ->
          val ent = entity(client)
          ent.data(nest("title", "kept"))
          val refused = try {
            ent.data(nest("title", "lost", "meta", nest("file", client.binary.bytes("x"))))
            null
          } catch (err: SdkError) {
            err
          }
          assertNotNull(refused, "data() took a source")
          assertEquals("binary_source_refused", refused!!.code)
          assertTrue(refused.message.contains("meta.file"), refused.message)
          assertEquals(nest("title", "kept"), ent.data())
        })
      }

      for ((slot, point) in reads) {
        out.add(Case("$ename: slot \"$slot\" never written answers 404, and a seeded one its bytes") { _ ->
          val ent = entity(offline(nest(ename, nest("p1", params(point))), null))
          ent.data(params(point))
          ent.match(params(point))
          val missing = try {
            call(handle(ent, slot.ifEmpty { null }), "bytes", arrayOf(Map::class.java, Map::class.java), null, null)
            null
          } catch (err: SdkError) {
            err
          }
          assertNotNull(missing, "a slot never written answered")
          assertEquals(404, missing!!.status)

          val rs = point["response"] as Map<String, Any?>
          val seeded = entity(offline(nest(ename, nest("p1", params(point))),
            nest(ename, nest("p1", nest(slot.ifEmpty { "\$body" },
              nest("data", "seed\u0000$slot", "type", rs["media"]))))))
          seeded.data(params(point))
          seeded.match(params(point))
          assertArrayEquals("seed\u0000$slot".toByteArray(Charsets.UTF_8),
            call(handle(seeded, slot.ifEmpty { null }), "bytes", arrayOf(Map::class.java, Map::class.java), null, null) as ByteArray)
        })
      }

      for (opname in writes) {
        for (point in reachable(ename, ops, opname)) {
          val rb = point["body"] as? Map<String, Any?> ?: mapOf()
          val slot = action(point) ?: ""
          if ("raw" == rb["kind"] && true == rb["binary"] && reads.containsKey(slot)) {
            out.add(Case("$ename.$opname: slot \"$slot\" round-trips offline, outside the record") { _ ->
              val sdk = offline(nest(ename, nest("p1", params(point))), null)
              val ent = entity(sdk)
              ent.data(params(point))
              ent.match(params(reads[slot]!!) + params(point))
              val bytes = content("offline $slot")
              val h = handle(ent, slot.ifEmpty { null })
              assertSame(ent, call(h, "put", arrayOf(Any::class.java, Map::class.java, Map::class.java),
                sdk.binary.bytes(bytes, null, rb["media"] as? String), null, null))
              assertArrayEquals(bytes, call(h, "bytes", arrayOf(Map::class.java, Map::class.java), null, null) as ByteArray)
              assertFalse(ent.data().toString().contains("offline"), "the bytes reached the record")
              val one = ((store(sdk)[ename] as Map<String, Any?>)["p1"] as Map<String, Any?>)[slot]
                as Map<String, Any?>
              assertEquals(listOf("etag", "size", "type"), one.keys.sorted())
              assertEquals(bytes.size, (one["size"] as Number).toInt())
            })
          }
          // A raw binary body that is no slot is the operation's own: in test
          // mode it answers as declared, a record or text, and no bytes are kept.
          if (rawBinary(rb) && slot !in slots(ops) && !session(accessor)) {
            out.add(Case("$ename.$opname: a plain raw binary body answers a record offline") { _ ->
              val sdk = offline(nest(ename, nest("p1", params(point))), null)
              val ent = entity(sdk)
              if ("create" != opname) {
                ent.data(params(point))
                ent.match(params(point))
              }
              val data = params(point)
              data.putAll(select(point))
              data["\$body"] = sdk.binary.bytes(content("plain $opname"), null, rb["media"] as? String)
              assertSame(ent, call(ent, opname, arrayOf(MutableMap::class.java, MutableMap::class.java),
                data, null))
              val record = ent.data() as? Map<String, Any?>
              assertNotNull(record, "no record was answered")
              if ("raw" != (point["response"] as? Map<*, *>)?.get("kind")) {
                assertNotNull(record!!["id"], "the record has no id: $record")
              }
              assertFalse(record.toString().contains("plain "), "the bytes reached the record")
              val kept = store(sdk)[ename] as? Map<*, *>
              assertTrue(kept == null || kept.isEmpty(), "bytes were kept: $kept")
            })
          }
          if ("multipart" == rb["kind"] && "create" == opname) {
            for (f in rb["fields"] as? List<*> ?: listOf<Any?>()) {
              val field = f as Map<String, Any?>
              val name = field["name"].toString()
              if (true != field["binary"] || !reads.containsKey(name)) continue
              out.add(Case("$ename.create: multipart field \"$name\" fills its slot offline") { _ ->
                val sdk = offline(nest(ename, linkedMapOf<String, Any?>()), null)
                val bytes = content("part $name")
                val ent = entity(sdk)
                val data = params(point)
                data.putAll(select(point))
                data[name] = sdk.binary.bytes(bytes, null, field["media"] as? String)
                ent.create(data, null)
                assertFalse(ent.data().toString().contains("part "), "the bytes reached the record")
                val made = ent.data() as Map<String, Any?>
                val match = linkedMapOf<String, Any?>()
                for (key in params(reads[name]!!).keys) {
                  match[key] = if (made.containsKey(key)) made[key] else made["id"]
                }
                ent.match(match)
                assertArrayEquals(bytes, call(handle(ent, name), "bytes", arrayOf(Map::class.java, Map::class.java), null, null) as ByteArray)
              })
            }
          }
        }
      }
    }
    return out
  }

  @BeforeAll
  fun listen() {
    val srv = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    srv.createContext("/") { exchange ->
      val body = exchange.requestBody.readAllBytes()
      val type = exchange.requestHeaders.getFirst("content-type") ?: ""
      synchronized(arrivals) {
        arrivals.add(Arrived(type, body))
      }
      val a = answer
      exchange.responseHeaders.set("content-type", a.type)
      exchange.sendResponseHeaders(a.status, if (a.body.isEmpty()) -1L else a.body.size.toLong())
      exchange.responseBody.use { it.write(a.body) }
    }
    srv.start()
    server = srv
    base = "http://127.0.0.1:" + srv.address.port
  }

  @AfterAll
  fun report() {
    left.keys.forEach { println(it) }
    println("codec: ran $ran case(s), $failed failed")
    if (originsRan) {
      val lack = listOfNotNull(if (originRead) null else "no read slot to follow",
        if (originWrite) null else "no write slot to refuse")
      if (lack.isNotEmpty()) println("binary: origins has " + lack.joinToString(" and "))
      println("binary: origins refused $refusedHops redirect(s), followed $followedHops, " +
        "leaked $leaked credential(s)")
    } else {
      println("binary: origins skipped, this SDK declares no binary slot")
      println("binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)")
    }
    for (one in listOf(server, api, other)) {
      one?.stop(0)
    }
  }

  // A slot's transfer and other origins, through the client's own handle: the
  // API redirects, a second origin records what reaches it. A download follows
  // bare of every credential, an upload is refused, and the Location's query
  // never reaches a diagnostic.

  private val secret = "ORIGIN-SECRET-w2e3r4t5"

  private val capability = "CAPSIG-q1w2e3r4t5"

  private class Hop(val where: String, val method: String, val url: String,
    val headers: Map<String, List<String>>)

  private val hops = mutableListOf<Hop>()
  private var api: HttpServer? = null
  private var other: HttpServer? = null
  private var originsRan = false
  private var originRead = false
  private var originWrite = false
  private var refusedHops = 0
  private var followedHops = 0
  private var leaked = 0

  private fun origin(where: String): HttpServer {
    val one = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    one.createContext("/") { exchange ->
      exchange.requestBody.readAllBytes()
      val method = exchange.requestMethod
      synchronized(hops) {
        hops.add(Hop(where, method, exchange.requestURI.toString(),
          java.util.TreeMap(exchange.requestHeaders)))
      }
      if ("other" == where) {
        val want = exchange.requestHeaders.getFirst("x-want")
        val body = (if ("GET" == method) "FAR-BYTES" else "{}").toByteArray(Charsets.UTF_8)
        exchange.responseHeaders.set("content-type", want ?: "application/octet-stream")
        exchange.sendResponseHeaders(200, body.size.toLong())
        exchange.responseBody.use { it.write(body) }
        return@createContext
      }
      exchange.responseHeaders.set("location", "http://localhost:" + other!!.address.port +
        "/far?sig=" + capability)
      exchange.sendResponseHeaders(if ("GET" == method) 302 else 307, -1)
      exchange.close()
    }
    one.start()
    return one
  }

  private fun wheres(): List<String> = synchronized(hops) { hops.map { it.where } }

  // The credential where a listener may see it: where this API's own auth
  // puts it (a header, a Basic pair, a cookie, the query), or in the header
  // these cases set, which is all an API declaring no auth carries.
  private fun carries(h: Hop): Boolean =
    h.headers.toString().contains(secret) || h.url.contains(secret) ||
      h.headers.entries.filter { "authorization".equals(it.key, ignoreCase = true) }
        .flatMap { it.value }
        .mapNotNull { Regex("^basic\\s+(\\S+)", RegexOption.IGNORE_CASE).find(it) }
        .any { String(java.util.Base64.getDecoder().decode(it.groupValues[1]), Charsets.UTF_8)
          .contains(secret) }

  private fun bare() {
    synchronized(hops) {
      assertTrue(hops.any { "api" == it.where && carries(it) },
        "the API itself was not sent the credential")
      for (h in hops) {
        if ("other" == h.where && carries(h)) {
          leaked++
        }
      }
    }
    assertEquals(0, leaked, "a credential reached another origin")
  }

  @TestFactory
  fun origins(): Stream<DynamicTest> {
    val entities = config()["entity"] as Map<String, Any?>
    val out = mutableListOf<DynamicTest>()
    for ((ename, accessor) in accessors()) {
      if (session(accessor)) continue
      val ops = (entities[ename] as Map<String, Any?>)["op"] as? Map<String, Any?> ?: mapOf()
      for (opname in listOf("load", "update", "patch", "create")) {
        for (point in reachable(ename, ops, opname)) {
          val rs = point["response"] as? Map<String, Any?> ?: mapOf()
          val rb = point["body"] as? Map<String, Any?> ?: mapOf()
          val read = "load" == opname && "raw" == rs["kind"] && true == rs["binary"]
          val write = "load" != opname && writesSlot(ops, opname, point)
          if (!read && !write) continue
          originRead = originRead || read
          originWrite = originWrite || write
          val slot = action(point)
          out.add(DynamicTest.dynamicTest("$ename slot \"" + (slot ?: "") + "\": " +
            (if (read) "a download follows to another origin, bare"
            else "an upload never follows to another origin")) {
            synchronized(hops) { hops.clear() }
            val opts = RunnerSupport.credential(secret, secret)
            opts.putAll(linkedMapOf<String, Any?>(
              "base" to "http://127.0.0.1:" + api!!.address.port,
              "clean" to mapOf("values" to listOf(secret)),
              "headers" to linkedMapOf<String, Any?>("authorization" to "Bearer $secret",
                "x-want" to (if (read) rs["media"] else "application/json"))))
            val client = ProjectNameSDK(RunnerSupport.atPath(RunnerSupport.signed(opts)))
            val utility = client.getRootCtx().utility!!
            val sent = utility.fetcher
            var callctx: Context? = null
            utility.fetcher = { ctx, url, fetchdef ->
              callctx = ctx
              sent(ctx, url, fetchdef)
            }
            val ent = accessor.invoke(client, *arrayOf<Any?>(null)) as SdkEntity
            ent.data(params(point))
            ent.match(params(point))
            val h = handle(ent, slot)
            val explain = linkedMapOf<String, Any?>()
            val ctrl = linkedMapOf<String, Any?>("explain" to explain)
            if (read) {
              val got = call(h, "bytes", arrayOf(Map::class.java, Map::class.java), null, ctrl)
                as ByteArray
              assertEquals("FAR-BYTES", String(got, Charsets.UTF_8))
              assertEquals(listOf("api", "other"), wheres())
              val masked = client.getUtility().clean(callctx!!, "at $capability")
              assertFalse(masked.toString().contains(capability), "the call did not mask the link")
              bare()
              followedHops++
            } else {
              val refused = try {
                call(h, "put", arrayOf(Any::class.java, Map::class.java, Map::class.java),
                  client.binary.bytes("UP", null, rb["media"] as? String), null, ctrl)
                null
              } catch (err: SdkError) {
                err
              }
              assertNotNull(refused, "the upload followed the redirect")
              assertEquals("binary_redirect_refused", refused!!.code)
              assertEquals(listOf("api"), wheres())
              assertNotNull(explain["fetchdef"], "the explain record has no fetchdef")
              assertNotNull(explain["err"], "the explain record has no err")
              assertFalse((refused.message + refused + explain).contains(capability),
                "the Location reached a diagnostic")
              refusedHops++
            }
          })
        }
      }
    }
    // An SDK that declares no binary slot has no transfer to redirect.
    Assumptions.assumeFalse(out.isEmpty(), "this SDK declares no binary slot")
    originsRan = true
    if (api == null) {
      api = origin("api")
      other = origin("other")
    }
    return out.stream()
  }

  // A limit.buffer that is not a whole number of bytes is no limit: a raw body
  // is read within the default.
  @Test
  fun aFractionalBufferLimitReadsARawBodyWithinTheDefault() {
    val utility = probe.getRootCtx().utility!!
    Assumptions.assumeTrue(utility.codec["raw"] != null, "this SDK was generated without a raw codec")
    val ctx = OmniResolver.omniCtx(nest(
      "options", RunnerSupport.atPath(nest("limit", nest("buffer", 2.5))),
      "point", nest("response", nest("kind", "raw", "media", "text/plain")),
      "response", nest("status", 200, "body", "01234567",
        "headers", nest("content-length", "8", "content-type", "text/plain")),
      "result", nest("status", 200, "headers", nest())), probe, utility)
    utility.resultBody(ctx)
    assertEquals(nest("\$body", "01234567"), ctx.result!!.body, ctx.result!!.err.toString())
  }

  @Test
  fun thisSdkHasAPointToDrive() {
    val cases = cases()
    val coded = coded()
    assertFalse(coded.isEmpty(), "no form, multipart or raw point was found")
    val missed = coded.filter { (label, driven) ->
      driven && !left.containsValue(label) && cases.none { it.name.startsWith("$label ") }
    }
    assertEquals(listOf<String>(), missed.map { it.first }, "no case drives these")
    Assumptions.assumeTrue(coded.any { it.second }, "the suite sends what a write sends and reads " +
      "what a load reads, so it drives none of " + coded.joinToString(", ") { it.first })
  }

  @TestFactory
  fun codec(): Stream<DynamicTest> = cases().stream().map { kase ->
    DynamicTest.dynamicTest(kase.name) {
      ran++
      synchronized(arrivals) { arrivals.clear() }
      answer = Answer(200, "application/json", ByteArray(0))
      try {
        kase.run(ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to base, "auth" to mapOf("active" to false)))))
      } catch (err: Throwable) {
        failed++
        throw err
      }
    }
  }

  // The handle over a recording entity, with the slots of every kind.
  private fun stubHandle(calls: MutableList<Array<Any?>>, slot: String): Any {
    val handle: Class<*>
    val def: Class<*>
    try {
      handle = Class.forName("$handleClass\$BinaryHandle")
      def = Class.forName("$handleClass\$SlotDef")
    } catch (e: ClassNotFoundException) {
      Assumptions.abort<Unit>("this SDK was generated without a binary handle")
      throw e
    }
    val mk = def.getConstructor(String::class.java, String::class.java, String::class.java)
    val slots = linkedMapOf<String, Any?>(
      "" to mk.newInstance("", "load", null),
      "audio" to mk.newInstance("audio", "load", "update"),
      "cover" to mk.newInstance("cover", null, "create"),
    )
    lateinit var self: SdkEntity
    self = Proxy.newProxyInstance(SdkEntity::class.java.classLoader,
      arrayOf(SdkEntity::class.java)) { _, method, args ->
      if ("getName" == method.name) {
        return@newProxyInstance "episode"
      }
      calls.add(arrayOf(method.name, args[0], args[1]))
      val transfer = (args[1] as Map<String, Any?>)["transfer"] as MutableMap<String, Any?>
      if ("read" == transfer["direction"]) {
        transfer["bytes"] = content("handle")
      }
      self
    } as SdkEntity
    return handle.constructors[0].newInstance(self, null, slots, slot)
  }

  private fun code(err: Throwable?): String? = if (err is SdkError) err.code else err?.toString()

  private fun failure(run: () -> Unit): Throwable? = try {
    run()
    null
  } catch (err: Throwable) {
    err
  }

  @Test
  fun aHandleReadIsOneLoadOfTheSlotsAction() {
    val calls = mutableListOf<Array<Any?>>()
    val explain = linkedMapOf<String, Any?>()
    val got = call(stubHandle(calls, "audio"), "bytes", arrayOf(Map::class.java, Map::class.java),
      null, linkedMapOf<String, Any?>("explain" to explain))
    assertArrayEquals(content("handle"), got as ByteArray)
    assertEquals(1, calls.size)
    assertEquals("load", calls[0][0])
    assertEquals(mapOf("\$action" to "audio"), calls[0][1])
    val sent = calls[0][2] as Map<String, Any?>
    assertSame(explain, sent["explain"])
    val transfer = sent["transfer"] as Map<String, Any?>
    assertEquals("audio", transfer["slot"])
    assertEquals("read", transfer["direction"])

    calls.clear()
    call(stubHandle(calls, ""), "bytes", arrayOf(Map::class.java, Map::class.java), null, null)
    assertEquals("load", calls[0][0])
    assertEquals(mapOf<String, Any?>(), calls[0][1])
  }

  @Test
  fun aHandleWriteSendsTheSourceAndResolvesToTheEntity() {
    val calls = mutableListOf<Array<Any?>>()
    val src = probe.binary.bytes(content("put"), null, "audio/wav")
    val got = call(stubHandle(calls, "audio"), "put",
      arrayOf(Any::class.java, Map::class.java, Map::class.java), src, null, null)
    assertEquals("update", calls[0][0])
    assertEquals(mapOf("\$action" to "audio", "\$body" to src), calls[0][1])
    assertEquals("write",
      ((calls[0][2] as Map<String, Any?>)["transfer"] as Map<String, Any?>)["direction"])
    assertTrue(got is SdkEntity)

    calls.clear()
    call(stubHandle(calls, "cover"), "put",
      arrayOf(Any::class.java, Map::class.java, Map::class.java), src, null, null)
    assertEquals("create", calls[0][0])
    assertEquals(1, calls.size)
  }

  @Test
  fun aHandleRefusesWhatCoreCannotDo() {
    val calls = mutableListOf<Array<Any?>>()
    val h = stubHandle(calls, "audio")
    for (what in listOf("save", "stream", "open")) {
      val err = failure {
        if ("save" == what) {
          call(h, what, arrayOf(Any::class.java, Map::class.java, Map::class.java), "x", null, null)
        } else {
          call(h, what, arrayOf(Map::class.java, Map::class.java), null, null)
        }
      }
      assertEquals("binary_feature_inactive", code(err), what)
    }
    assertEquals("binary_feature_inactive", code(failure {
      call(h, "bytes", arrayOf(Map::class.java, Map::class.java), mapOf("range" to "0-1"), null)
    }))

    for ((slot, way, expected) in listOf(
      Triple("nope", "bytes", "binary_slot_unknown"),
      Triple("cover", "bytes", "binary_slot_direction"),
      Triple("", "put", "binary_slot_direction"))) {
      val err = failure {
        val hh = stubHandle(calls, slot)
        if ("bytes" == way) {
          call(hh, "bytes", arrayOf(Map::class.java, Map::class.java), null, null)
        } else {
          call(hh, "put", arrayOf(Any::class.java, Map::class.java, Map::class.java), "x", null, null)
        }
      }
      assertEquals(expected, code(err), "$slot $way")
    }
    assertTrue(calls.isEmpty(), "a refused call ran an operation")
  }

  // The core read, without the binary feature, holds a file to the feature's
  // rules: the bytes as stored, a declared type, the whole declared length.
  private fun coreHandle(sent: MutableList<Map<String, Any?>>, status: Int,
    headers: Map<String, Any?>, body: Any?): Any {
    var read: Map<String, Any?>? = null
    var accessor: String? = null
    val entities = config()["entity"] as Map<String, Any?>
    for ((name, method) in accessors()) {
      if (session(method)) continue
      val ops = (entities[name] as Map<String, Any?>)["op"] as? Map<String, Any?> ?: mapOf()
      for (point in reachable(name, ops, "load")) {
        if (read == null && rawBinary(point["response"])) {
          read = point
          accessor = name
        }
      }
    }
    Assumptions.assumeTrue(read != null, "this SDK has no binary read")
    val fetch = java.util.function.BiFunction<String, MutableMap<String, Any?>, Any?> { _, def ->
      sent.add(def["headers"] as Map<String, Any?>)
      linkedMapOf<String, Any?>("status" to status, "statusText" to "OK", "headers" to headers,
        "body" to body)
    }
    val client = ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to "http://api.test", "auth" to mapOf("active" to false),
      "system" to linkedMapOf<String, Any?>("fetch" to fetch))))
    val ent = accessors()[accessor]!!.invoke(client, *arrayOf<Any?>(null)) as SdkEntity
    ent.data(params(read!!))
    ent.match(params(read!!))
    return handle(ent, action(read!!))
  }

  private fun coreBytes(handle: Any): ByteArray =
    call(handle, "bytes", arrayOf(Map::class.java, Map::class.java), null, null) as ByteArray

  private fun coreRefusal(handle: Any): SdkError {
    try {
      coreBytes(handle)
    } catch (err: SdkError) {
      return err
    }
    throw AssertionError("expected a refusal")
  }

  @Test
  fun coreReadRefusesACodedAnswerAnotherTypeAndAShortBody() {
    val file = ("CORE-" + "c".repeat(95)).toByteArray(Charsets.UTF_8)
    assertNotNull(coreHandle(mutableListOf(), 200, mapOf(), file))
    var media: String? = null
    for ((name, e) in config()["entity"] as Map<String, Any?>) {
      val ops = (e as Map<String, Any?>)["op"] as? Map<String, Any?> ?: mapOf()
      for (point in reachable(name, ops, "load")) {
        val rs = point["response"] as? Map<String, Any?>
        if (media == null && rawBinary(rs)) media = rs!!["media"].toString()
      }
    }
    val type = media
    val length = file.size.toString()

    val sent = mutableListOf<Map<String, Any?>>()
    val whole = coreHandle(sent, 200, linkedMapOf("content-type" to type, "content-length" to length,
      "content-encoding" to "identity, IDENTITY"), java.io.ByteArrayInputStream(file))
    assertArrayEquals(file, coreBytes(whole))
    assertEquals(listOf<Any?>("identity"),
      sent[0].filterKeys { "accept-encoding".equals(it, ignoreCase = true) }.values.toList())

    val coded = coreRefusal(coreHandle(mutableListOf(), 200, linkedMapOf("content-type" to type,
      "content-length" to length, "content-encoding" to "gzip"), java.io.ByteArrayInputStream(file)))
    assertEquals("binary_type_unexpected", coded.code, coded.message)
    assertTrue(coded.message.contains("content-encoding gzip"), coded.message)

    val other = coreRefusal(coreHandle(mutableListOf(), 200, linkedMapOf("content-type" to "text/html"),
      java.io.ByteArrayInputStream("<b>x".toByteArray())))
    assertEquals("binary_type_unexpected", other.code, other.message)

    val shortOf = coreRefusal(coreHandle(mutableListOf(), 200, linkedMapOf("content-type" to type,
      "content-length" to "200"), java.io.ByteArrayInputStream(file)))
    assertEquals("binary_truncated", shortOf.code, shortOf.message)
    assertTrue(shortOf.message.contains("100 of the 200 bytes"), shortOf.message)

    val broken = object : java.io.InputStream() {
      private var count = 0

      override fun read(): Int {
        if (40 <= count) throw java.io.IOException("socket hang up")
        count++
        return 'c'.code
      }
    }
    val failed = coreRefusal(coreHandle(mutableListOf(), 200, linkedMapOf("content-type" to type), broken))
    assertEquals("binary_truncated", failed.code, failed.message)
    assertFalse(failed.message.contains("socket hang up"), failed.message)
  }
}
