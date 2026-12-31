package KOTLINPACKAGE.sdktest

// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them. Run by BinaryTest,
// which prints the block's counted line.

import java.net.URLDecoder
import java.nio.file.Files
import java.nio.file.Path

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.Response

// Headers that state a transfer's length, coding, range or condition.
private val TRANSFER_HEADERS = listOf("accept-encoding", "content-length", "if-match", "if-none-match",
  "if-range", "range", "transfer-encoding")

// Headers that a transfer, or a feature that is on, sends by itself.
private val SENT_HEADERS = TRANSFER_HEADERS + listOf("accept", "content-digest", "content-type", "cookie",
  "idempotency-key", "repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id",
  "x-span-id", "x-trace-id")

private val KINDS = listOf("query", "header", "cookie")

private val SENT = ("FILE-" + "z".repeat(995)).toByteArray(Charsets.UTF_8)

internal data class SlotArg(val kind: String, val name: String, val wire: String, val value: Any,
  val needed: Boolean) {

  fun changed(): SlotArg = copy(value = when (value) {
    is Int -> value + 100
    is String -> value + "x"
    else -> value
  })

  fun same(other: SlotArg): Boolean =
    listOf(kind, name, wire) == listOf(other.kind, other.name, other.wire)
}

@Suppress("UNCHECKED_CAST")
internal class BinaryArguments(private val t: BinaryTest, private val harden: BinaryHardening) {

  // Cases run and failed.
  val tally = IntArray(2)

  // Those, and the ones that the client sends with every request.
  private val setHeaders = SENT_HEADERS +
    t.sub(t.sub(t.config(), "options"), "headers").keys.map { it.lowercase() }

  private fun declared(point: Map<String, Any?>, kind: String): List<Map<String, Any?>> =
    (t.sub(point, "args")[kind] as? List<*> ?: listOf<Any?>()).map { it as Map<String, Any?> }

  private fun exist(point: Map<String, Any?>): List<*> =
    t.sub(point, "select")["exist"] as? List<*> ?: listOf<Any?>()

  private fun everyArg(point: Map<String, Any?>): List<Map<String, Any?>> =
    (listOf("params") + KINDS).flatMap { declared(point, it) }

  private fun nameOf(arg: Map<String, Any?>): String = arg["name"].toString()

  private fun wireOf(arg: Map<String, Any?>): String =
    arg["orig"]?.toString()?.ifEmpty { null } ?: nameOf(arg)

  // The endpoints left out, each named by one line.
  val left = sortedSetOf<String>()

  // Whether a call reaches a slot's endpoint without a transfer header, for which the
  // suite has no value: else it is left out, by name. A call reaches its operation's
  // only endpoint, and the only one without an action, whatever it lacks.
  fun reached(slot: BinaryTest.Slot): Boolean {
    val rivals = t.points(slot.entity, slot.op).count { "" != slot.slot || "" == t.slotName(it) }
    val header = declared(slot.point, "header").firstOrNull {
      1 < rivals && nameOf(it) in exist(slot.point) && wireOf(it).lowercase() in TRANSFER_HEADERS
    } ?: return true
    left.add("binary: ${slot.entity}.${slot.op}" + (if ("" == slot.slot) "" else ":" + slot.slot) +
      " left out, its endpoint requires " + wireOf(header))
    return false
  }

  // What a slot's entity holds: what the endpoint requires, less each transfer header, and
  // less any other header sent by itself where the endpoint is its operation's only one.
  fun held(slot: BinaryTest.Slot): Map<String, Any?> {
    val sent = if (1 == t.points(slot.entity, slot.op).size) setHeaders else TRANSFER_HEADERS
    return t.params(slot.point) - declared(slot.point, "header")
      .filter { wireOf(it).lowercase() in sent }.map { nameOf(it) }.toSet()
  }

  // A value of its own for the nth argument, where its type is a plain one.
  private fun plainValue(arg: Map<String, Any?>, n: Int): Any? =
    when (arg["type"].toString().replace(Regex("[`$]"), "")) {
      "STRING", "ANY" -> "a$n"
      "INTEGER", "NUMBER" -> 10 + n
      "BOOLEAN" -> true
      else -> null
    }

  // The arguments an endpoint takes outside its path that hold one plain value,
  // each by a name no other one has.
  fun slotArgs(point: Map<String, Any?>): List<SlotArg> {
    val out = mutableListOf<SlotArg>()
    val names = everyArg(point).map { nameOf(it) }
    for (kind in KINDS) {
      for (arg in declared(point, kind)) {
        val name = nameOf(arg)
        val wire = wireOf(arg)
        val value = plainValue(arg, out.size)
        if (value != null && 1 == names.count { it == name } &&
          !("header" == kind && wire.lowercase() in setHeaders)) {
          out.add(SlotArg(kind, name, wire, value, exist(point).contains(name)))
        }
      }
    }
    return out
  }

  private fun changed(args: List<SlotArg>, kinds: List<String> = KINDS): List<SlotArg> =
    args.map { if (it.kind in kinds) it.changed() else it }

  fun named(args: List<SlotArg>): Map<String, Any?> = args.associate { it.name to it.value }

  private fun cased(kind: String, name: String): String =
    if ("header" == kind) name.lowercase() else name

  // What a request carries under any name of these arguments, and what it is to.
  fun carried(url: String, def: Map<String, Any?>, args: List<SlotArg>): List<String> {
    val out = mutableListOf<String>()
    val note = { kind: String, name: String, value: Any? ->
      if (!("header" == kind && cased(kind, name) in setHeaders) &&
        args.any { cased(kind, name) == cased(kind, it.name) || cased(kind, name) == cased(kind, it.wire) }) {
        out.add(kind + " " + cased(kind, name) + "=" + value)
      }
    }
    val headers = t.sub(def, "headers")
    for ((name, value) in headers) note("header", name, value)
    for ((kind, pairs) in listOf("query" to url.substringAfter('?', "").split("&"),
      "cookie" to Response.headerValue(headers, "cookie").split(";"))) {
      for (pair in pairs.map { it.trim() }.filter { "=" in it }) {
        note(kind, URLDecoder.decode(pair.substringBefore("="), Charsets.UTF_8),
          URLDecoder.decode(pair.substringAfter("="), Charsets.UTF_8))
      }
    }
    return out.sorted()
  }

  fun expected(args: List<SlotArg>): List<String> =
    args.map { it.kind + " " + cased(it.kind, it.wire) + "=" + it.value }.sorted()

  // The slot's handle on an entity that holds `match` alone, and the requests
  // it sent. A read is cut short at each of `cuts` in turn, or answered by a
  // `record`.
  private inner class Call(val slot: BinaryTest.Slot, val args: List<SlotArg>, match: Map<String, Any?>,
    opts: Map<String, Any?> = mapOf(), params: Map<String, Any?> = mapOf(),
    feature: Map<String, Any?> = mapOf(), cut: Int? = null, record: Boolean = false) {

    private val cuts = listOfNotNull(cut).toMutableList()

    val net = BinaryHardening.Scripted { _, def, _ ->
      if (record || "load" != slot.op) {
        BinaryHardening.answer(200, mapOf("content-type" to "application/json"), "{\"id\":\"p1\"}")
      } else {
        part(def)
      }
    }

    val sdk: ProjectNameSDK = harden.at("http://api.test", opts, mapOf("params" to params,
      "feature" to feature, "system" to mapOf("fetch" to net.fetch)))

    val h = t.H(sdk, slot, match)

    private fun part(def: Map<String, Any?>): Map<String, Any?> {
      val range = Regex("^bytes=(\\d+)-(\\d+)$").matchEntire(Response.headerValue(def["headers"], "range"))
      val start = range?.groupValues?.get(1)?.toInt() ?: 0
      val part = SENT.copyOfRange(start, range?.groupValues?.get(2)?.toInt()?.plus(1) ?: SENT.size)
      val headers = harden.typed(slot, "etag", "\"v1\"", "content-length", part.size.toString())
      if (range != null) {
        headers["content-range"] = "bytes $start-${range.groupValues[2]}/${SENT.size}"
      }
      return BinaryHardening.answer(if (range == null) 200 else 206, headers,
        if (cuts.isEmpty()) part else part.copyOf(cuts.removeAt(0)))
    }

    fun send(ctrl: Map<String, Any?>? = null) {
      if ("load" == slot.op) h.bytes(null, ctrl) else h.put(sdk.binary.bytes(SENT), null, ctrl)
    }

    fun carried(vararg want: List<String>) = assertEquals(want.toList(),
      net.urls.indices.map { this@BinaryArguments.carried(net.urls[it], net.defs[it], args) })

    fun saved(file: Path, opts: Map<String, Any?>? = null) {
      h.save(file, opts)
      assertArrayEquals(SENT, Files.readAllBytes(file))
      Files.delete(file)
    }
  }

  private fun cases(slot: BinaryTest.Slot): List<BinaryTest.Case> {
    val point = slot.point
    val args = slotArgs(point)
    val points = t.points(slot.entity, slot.op)
    if (args.isEmpty() || 1 != points.count { t.slotName(it) == slot.slot }) return listOf()

    val out = mutableListOf<BinaryTest.Case>()
    val add = { name: String, run: () -> Unit ->
      out.add(BinaryTest.Case(slot.entity + "." + slot.op + ":" + slot.slot.ifEmpty { "(unnamed)" } +
        ": " + name, run))
    }
    val reads = "load" == slot.op
    val needed = args.filter { it.needed }
    // The client's params are strings and numbers.
    val query = args.filter { "query" == it.kind && true != it.value }
    val matching = { given: List<SlotArg> -> held(slot) + named(given) }

    add("each argument the match holds is sent once, by its own name") {
      val call = Call(slot, args, matching(args))
      val want = mutableListOf(expected(args))
      call.send()
      if (reads) {
        call.h.bytes(mapOf("range" to mapOf("start" to 0, "length" to 5)))
        want.add(expected(args))
        if (t.has("stream")) {
          call.h.stream().use { it.readAllBytes() }
          want.add(expected(args))
        }
      }
      call.carried(*want.toTypedArray())
    }

    add("an argument the match leaves out is not sent") {
      val call = Call(slot, args, matching(needed))
      call.send()
      call.carried(expected(needed))
    }

    val names = everyArg(point).map { nameOf(it) }
    val renamed = args.filter { it.wire !in names }
    if (renamed.isNotEmpty()) {
      add("the match may hold an argument by the name it is sent under") {
        val match = matching(args) - renamed.map { it.name }.toSet() +
          renamed.associate { it.wire to it.value }
        val call = Call(slot, args, match)
        call.send()
        call.carried(expected(args))
      }
    }

    add("a call leaves the match as it was, and the next one sends what it then holds") {
      val others = changed(args)
      val call = Call(slot, args, matching(args))
      call.send()
      call.send()
      assertEquals(matching(args), call.h.ent.match())
      call.h.ent.match(matching(others))
      call.send()
      call.carried(expected(args), expected(args), expected(others))
    }

    args.firstOrNull { "header" == it.kind }?.let { header ->
      add("a header the call passes itself is sent instead") {
        val call = Call(slot, args, matching(args))
        call.send(mapOf("headers" to mapOf(header.wire to "own")))
        call.carried(expected(args.map { if (it.same(header)) it.copy(value = "own") else it }))
      }
    }

    if (query.isNotEmpty()) {
      add("the match comes before the client's params, which give what it lacks") {
        val call = Call(slot, args, matching(args), params = named(changed(query)))
        call.send()
        call.h.ent.match(matching(args) - query.map { it.name }.toSet())
        call.send()
        call.carried(expected(args), expected(changed(args, listOf("query"))))
      }
    }

    // An operation's only endpoint is taken whatever the match lacks.
    if (needed.isNotEmpty() && "" != slot.slot && 1 < points.size) {
      add("a required argument the match lacks stops the call before a request") {
        val call = Call(slot, args, matching(args) - needed.last().name)
        assertEquals("point_no_match", t.refused { call.send() }.code)
        call.carried()
      }
    }

    val load = t.points(slot.entity, "load").firstOrNull {
      "" == t.slotName(it) && true != t.sub(it, "response")["binary"]
    } ?: mapOf()
    val shared = args.filter { arg ->
      arg.name !in exist(load) && declared(load, arg.kind).any { arg.name == it["name"] }
    }
    if (shared.isNotEmpty()) {
      add("the entity's own load takes them from its call alone") {
        val call = Call(slot, shared, matching(args), record = true)
        call.h.ent.load(t.params(load), null)
        call.h.ent.load(LinkedHashMap(t.params(load) + named(shared)), null)
        call.carried(listOf(), expected(shared))
      }
    }

    // What every call gives, each a value of its type where that is a plain one.
    val given = everyArg(point).filter { nameOf(it) in held(slot) }.associate { nameOf(it) to plainValue(it, 0) }
    if (t.sub(t.config(), "feature").containsKey("validate") && null !in given.values) {
      add("validate passes what the match holds, strict or not") {
        for (strict in listOf(false, true)) {
          val call = Call(slot, args, held(slot) + given + named(args),
            feature = mapOf("validate" to mapOf("active" to true, "strict" to strict)))
          call.send()
          call.carried(expected(args))
        }
      }
    }

    if (reads && t.has("fs") && t.has("resume")) {
      add("a save that is resumed sends them on each request, from a kept token too") {
        val file = t.tmpdir().resolve("args.bin")
        val whole = Call(slot, args, matching(args), cut = 400)
        whole.saved(file)
        whole.carried(expected(args), expected(args))

        val first = Call(slot, args, matching(args), opts = mapOf("attempts" to 1), cut = 400)
        val err = t.refused { first.h.save(file, mapOf("keepPartial" to true)) }
        assertNotNull(err.resume, err.message)
        val next = Call(slot, args, matching(args))
        next.saved(file, mapOf("resume" to err.resume))
        next.carried(expected(args))
      }
    }
    return out
  }

  fun cases(): List<BinaryTest.Case> =
    t.slots().let { it["read"]!! + it["write"]!! }.flatMap { cases(it) }
}
