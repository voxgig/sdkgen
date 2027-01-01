package KOTLINPACKAGE.sdktest

// A file that an entity sends in numbered parts, beyond its shared cases: what data cannot
// say. Streams and files on a disk, real sockets, a call that is given up on, threads,
// memory, and what a program runs by hand in test mode.

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.lang.reflect.Modifier
import java.nio.file.Files
import java.util.Base64
import java.util.Collections
import java.util.IdentityHashMap
import java.util.TreeMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.stream.Stream

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeFalse
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.BinarySourceBase
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.quoted
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusSupport.Companion.featured
import KOTLINPACKAGE.sdktest.FarSite.Companion.bare
import KOTLINPACKAGE.sdktest.FarSite.Companion.hooked
import KOTLINPACKAGE.sdktest.FarSite.Companion.mock
import KOTLINPACKAGE.sdktest.FarSite.Companion.wrapped
import KOTLINPACKAGE.sdktest.FarSite.Let
import KOTLINPACKAGE.sdktest.LinkFar.Companion.HUGE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.after
import KOTLINPACKAGE.sdktest.LinkFar.Companion.heldBy
import KOTLINPACKAGE.sdktest.LinkFar.Companion.say
import KOTLINPACKAGE.sdktest.LinkFar.Companion.sum
import KOTLINPACKAGE.sdktest.PartsFar.Companion.LATE
import KOTLINPACKAGE.sdktest.PartsFar.Companion.LOST
import KOTLINPACKAGE.sdktest.PartsFar.Companion.SHORT
import KOTLINPACKAGE.sdktest.PartsFar.Companion.SIZE
import KOTLINPACKAGE.sdktest.PartsFar.Companion.ending
import KOTLINPACKAGE.sdktest.PartsFar.Companion.tape
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.first
import KOTLINPACKAGE.sdktest.PartsUploads.Companion.keyOf

private const val NONE = "this SDK declares no upload in parts"

private const val PART = 1000
private val SIZES = listOf(1000L, 1000L, 600L)
private val ONCE = mapOf("session" to mapOf("attempts" to 1))

// The size of the parts alone is the case's, so the one that the record states is its own.
private val SIZE_IN = mapOf("size" to mapOf("part" to PART, "total" to "bytes"))

private val TALLY = intArrayOf(0, 0)

/** A case, what it states of its upload beside the file, and what an upload needs for it. */
private class Sending(val name: String, vararg val needs: String, val states: Map<String, Any?> = mapOf(),
  val run: (PartsSite) -> Unit)

private val CASES = listOf(
  Sending("each thing that holds a file goes as it is, in requests that state their length", run = ::sendEach),
  Sending("a stream of no size goes by the one that the upload's record states", "stream", states = SIZE_IN,
    run = ::sendUnsized),
  Sending("a file of 64 MB goes in the memory of its parts, and in less where that holds none", "formless",
    states = mapOf("file" to mapOf("size" to HUGE, "part" to (4 shl 20))), run = ::sendHuge),
  Sending("a part that memory holds is read once, and a larger one each time it goes", run = ::readOnce),
  Sending("a stream goes where its whole alone is over limit.buffer, and where its one part is not", "stream",
    run = ::sendWithin),
  Sending("each part in a form has the name of the file and its type", "form", run = ::sendNamed),
  Sending("a part goes again, alone, where its answer is lost, late or cut, as does a completion",
    run = ::sendBroken),
  Sending("a stream is read once, and a part of it that failed goes again", "stream", run = ::sendStream),
  Sending("of a stream, the last part alone goes again once the API has lost it", "stream", "held",
    run = ::sendLast),
  Sending("a stream whose parts are all there is asked for its size alone, also where the completion failed",
    "stream", "complete", run = ::sendUnread),
  Sending("a part that the API's list gives without what is null is not missing", "held", "list",
    run = ::listNulls),
  Sending("a stream is let go at each end of its upload, and where that is complete before", "stream",
    run = ::sendLetGo),
  Sending("a source that breaks ends the upload by its own error, and another goes on from there", "stream",
    run = ::sendFailing),
  Sending("progress names the part under way and counts whole parts, and a token fits it", run = ::progress),
  Sending("a token names its upload, also where no operation takes the key", run = ::named),
  Sending("a token with something else in the place of a member is refused as a token", run = ::spoilt),
  Sending("a call that fails leaves the upload as it was", run = ::failed),
  Sending("an upload that another entity loads goes on with what the path of that load has", "loads",
    run = ::loaded),
  Sending("a size that the upload's record alone states is loaded once, before a part goes", "stream", "loads",
    states = SIZE_IN, run = ::loadSize),
  Sending("a link is asked for with each part, whatever the upload's own record holds", "link", "reads",
    "loads", run = ::askEach),
  Sending("a call given up on ends with the request under way, and leaves a token to go on by",
    run = ::sendGivenUp),
  Sending("the retry feature sends a part again by itself, which the upload does not count", "retry",
    run = ::retried),
  Sending("explain has what ended an upload", run = ::explained),
  Sending("what an upload leaves on its client and its calls does not grow with its parts",
    states = mapOf("file" to mapOf("size" to SIZE, "part" to 100)), run = ::leaves),
  Sending("a plugin that an upload needs is named before any request, and no other is needed", run = ::needs),
  Sending("a hash that the completion alone states needs its plugin before anything is loaded", "digest",
    "complete", "loads", states = mapOf("size" to mapOf("part" to "limits.part"),
      "session" to mapOf("complete" to mapOf("fields" to mapOf("x-sum" to "{sha256}")))), run = ::needsFirst),
  Sending("uploads of one client, each begun in the midst of another or all at once, do not mix",
    run = ::nested),
  Sending("in test mode a stream goes in parts to the slot that its upload is for, beside another", "stream",
    run = ::mocked),
  Sending("in test mode a call of the same operations by hand is answered as any, and changes no upload",
    run = ::mockedByHand),
  Sending("in test mode an upload that is given up as the bytes of a part come is no file", "abort",
    run = ::mockedGivenUp),
  Sending("in test mode a part that the mock has lost goes again, and no other", "held", run = ::mockedLost),
  Sending("in test mode an upload is its entity's, and another's with its key changes nothing of it",
    run = ::mockedApart))

private fun fits(kind: Map<String, Any?>, need: String): Boolean = when (need) {
  "form", "link" -> need == kind["bytes"]
  "formless" -> "form" != kind["bytes"]
  else -> true == kind[need] || suite.has(need) || featured(need)
}

// Every case on each upload, or the one of a plugin that the upload lacks here.
private fun cases(): List<BinaryTest.Case> = PartsSite.uploads().flatMap { entity ->
  val kind = PartsUploads.kindOf(entity)
  val lacking = Sending("an upload is refused for the plugin that this SDK lacks", run = ::lacking)
  (if (PartsSite.lacks(entity).isEmpty()) CASES.filter { one -> one.needs.all { fits(kind, it) } }
  else listOf(lacking)).map { one ->
    BinaryTest.Case(entity + ": " + one.name) {
      PartsSite.on(entity, mapOf("file" to mapOf("size" to SIZE, "part" to PART)) + one.states, one.run)
    }
  }
}

@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class PartsSessionTest {

  @TestFactory
  fun aFileGoesInParts(): Stream<DynamicTest> {
    assumeFalse(PartsSite.uploads().isEmpty(), NONE)
    return suite.harden.counted(cases(), TALLY)
  }

  @AfterAll
  fun report() {
    told("uploads in parts", TALLY, if (PartsSite.uploads().isEmpty()) NONE else null)
    suite.removeTmpdirs()
  }
}

private fun num(said: Any?): Long = (said as Number).toLong()

private fun digest(data: ByteArray): String = Base64.getEncoder().encodeToString(LinkFar.sha256().digest(data))

private fun stream(client: ProjectNameSDK, file: ByteArray): Any =
  client.binary.stream(ByteArrayInputStream(file), mapOf("size" to file.size))

private fun buffered(size: Int) = mapOf("limit" to mapOf("buffer" to size))

// Sends a file whose requests are to be these, after which the API has it whole.
private fun assertSends(s: PartsSite, up: Up, source: Any?, want: List<String>, ctrl: Map<String, Any?>? = null) {
  up.send(source, ctrl)
  assertEquals(want, s.roles())
  assertArrayEquals(tape(s.size), s.parts.last().file())
}

// Holds a refusal to its code, to what it names, and to the requests before it.
private fun assertRefuses(s: PartsSite, code: String, naming: String, want: List<String>, call: () -> Unit):
  SdkError {
  val err = refused(code, call)
  assertTrue(naming in err.message, err.message)
  assertEquals(want, s.roles())
  return err
}

private fun assertStatus(status: Int, call: () -> Unit): SdkError {
  val err = suite.refused(call)
  assertEquals(status, err.status, err.message)
  return err
}

// Holds a token to how far its upload came.
private fun assertToken(token: Map<String, Any?>, offset: Int) {
  assertEquals(offset.toLong(), num(token["offset"]))
  assertEquals(digest(tape(offset)), token["sha256"])
}

// Holds the file in the slot that an upload is for, of the record beside where it names one.
private fun assertInSlot(s: PartsSite, client: ProjectNameSDK, up: Up, beside: String, file: ByteArray) {
  val slot = suite.sub(s.facts(), "slot")
  val of = (slot["entity"] ?: s.entity).toString()
  val id = if (of == s.entity) up.data()[keyOf(of).field].toString() else beside
  val held = member(member(member(mock(client).slots(), of), id), slot["action"].toString())
  assertEquals(file.size.toLong(), num(member(held, "size")))
  assertEquals('"' + sum(file).substringAfter(' ').take(32) + '"', member(held, "etag"))
}

// Runs what a case does as the nth request with a part's bytes comes, whose answer it can
// give, and counts those requests.
private fun meeting(client: ProjectNameSDK, nth: Int, does: () -> Any?): AtomicInteger {
  val met = AtomicInteger()
  wrapped(client) { fetch, ctx, url, def ->
    val part = def["body"] != null && "write" == member(def["transfer"], "direction")
    (if (part && nth == met.incrementAndGet()) does() else null) ?: fetch(ctx, url, def)
  }
  return met
}

@Suppress("UNCHECKED_CAST")
private fun plugins(client: ProjectNameSDK): MutableMap<String, Any?> = client.binaryFeature!!.let { feature ->
  feature.javaClass.getDeclaredField("plugins").apply { isAccessible = true }.get(feature) as MutableMap<String, Any?>
}

// How many members the maps, the lists and the objects of the SDK have that are reached
// from a value, by the way to each. A map's keys can be its own, as those of a call are.
private fun sizes(value: Any?): Map<String, Int> = TreeMap<String, Int>().also {
  sizes(value, "", Collections.newSetFromMap(IdentityHashMap()), it)
}

private fun sizes(value: Any?, at: String, seen: MutableSet<Any>, out: MutableMap<String, Int>) {
  if (value == null) return
  val own = { type: Class<*> -> type.name.startsWith("KOTLINPACKAGE.") && !type.isSynthetic && !type.isEnum }
  val members: List<Any?> = when (value) {
    is Map<*, *> -> ArrayList(value.values)
    is Collection<*> -> ArrayList(value)
    else -> listOf()
  }
  if (members.isEmpty() && !own(value.javaClass) || !seen.add(value)) return
  out.merge(at, members.size, Int::plus)
  members.forEach { sizes(it, "$at.*", seen, out) }
  for (type in generateSequence<Class<*>>(value.javaClass) { it.superclass }.takeWhile(own)) {
    for (field in type.declaredFields.filter { !Modifier.isStatic(it.modifiers) }) {
      sizes(field.apply { isAccessible = true }.get(value), at + "." + field.name, seen, out)
    }
  }
}

private fun lacking(s: PartsSite) {
  val up = s.opened(s.client())
  assertRefuses(s, "binary_feature_inactive", PartsSite.lacks(s.entity)[0], listOf()) { up.send(tape()) }
}

private fun sendEach(s: PartsSite) {
  val client = s.client()
  for (one in s.sources(client, tape())) {
    val up = s.opened(client)
    if (!one.sized) {
      assertRefuses(s, "binary_source_refused", "size", listOf()) { up.send(one.make()) }
      continue
    }
    assertSends(s, up, one.make(), s.flow(3))
    assertEquals(SIZES, s.parts.last().sizes(), one.name)
    val lengths = s.parts.requests().take(3).map { (it.headers["content-length"] ?: "-1").toLong() }
    assertTrue(if ("form" == s.kind()["bytes"]) -1L !in lengths else SIZES == lengths, one.name + lengths)
    s.took().forEach { bare(it, "content-length", "content-type") }
  }
}

private fun sendUnsized(s: PartsSite) {
  val client = s.client()
  val up = s.opened(client)
  // An API can write a whole number with a point.
  up.ent.data(up.data() + ("bytes" to SIZE.toDouble()))
  assertSends(s, up, client.binary.stream(ByteArrayInputStream(tape())), s.flow(3))
}

private fun sendHuge(s: PartsSite) {
  val whole = sum(LinkFar.pieces(HUGE.toLong()))
  val path = s.huge()
  for (buffer in listOf(16 shl 20, 1 shl 20)) {
    for (from in listOf("fs", "stream")) {
      // What a stream sends has to fit the memory for it, since it cannot be read again.
      if (!suite.has(from) || "stream" == from && buffer < s.part) continue
      val client = s.client(options = buffered(buffer))
      val up = s.opened(client)
      val source = if ("fs" == from) client.binary.path(path)
        else client.binary.stream(LinkFar.pieces(HUGE.toLong()), mapOf("size" to HUGE))
      val held = heldBy { up.send(source) }
      assertEquals(s.flow(16), s.roles())
      assertEquals(whole, s.parts.last().sum(), from)
      assertTrue(held < (if (buffer < s.part) 8 shl 20 else 24 shl 20), "$from held $held")
    }
  }
  Files.delete(path)
}

/** A file that counts where it is opened. */
private class Opens : BinarySourceBase("counted", null, null) {
  val at: MutableList<Long> = Collections.synchronizedList(mutableListOf())

  override val size = SIZE.toLong()

  override val replayable = true

  override fun openAt(ctx: Context?, offset: Long): InputStream {
    this.at.add(offset)
    return ByteArrayInputStream(tape(), offset.toInt(), SIZE - offset.toInt())
  }
}

private fun readOnce(s: PartsSite) {
  for (buffer in listOf(PART, PART - 1)) {
    val client = s.client(options = buffered(buffer))
    val source = Opens()
    val up = s.opened(client)
    s.refusing(500, "part", 2)
    assertSends(s, up, source, s.flow(4))
    val opens = source.at.count { PART.toLong() == it }
    assertTrue(if (PART == buffer) 1 == opens else 1 < opens, buffer.toString() + ": " + source.at)
    if (PART != buffer && suite.has("stream")) {
      val other = s.opened(client)
      assertRefuses(s, "binary_source_refused", "raise it", listOf()) { other.send(stream(client, tape())) }
    }
  }
}

private fun sendWithin(s: PartsSite) {
  for ((buffer, size) in listOf(PART to SIZE, PART - 1 to 600)) {
    val client = s.client(options = buffered(buffer))
    s.size = size.toLong()
    assertSends(s, s.opened(client), stream(client, tape(size)), s.flow(1 + size / PART))
  }
}

private fun sendNamed(s: PartsSite) {
  val path = Files.write(s.dir.resolve("tape.wav"), tape())
  for (buffer in listOf(PART, PART - 1)) {
    val client = s.client(options = buffered(buffer))
    val files = listOfNotNull(client.binary.bytes(tape(), mapOf("name" to "tape.wav", "type" to "audio/wav")),
      if (suite.has("fs")) client.binary.path(path, mapOf("type" to "audio/wav")) else null)
    for (file in files) {
      assertSends(s, s.opened(client), file, s.flow(3))
      assertEquals(List(3) { listOf("tape.wav", "audio/wav") }, s.parts.names())
    }
  }
}

private fun sendBroken(s: PartsSite) {
  val client = s.client(mapOf("connect" to 500, "idle" to 500))
  // What a storage says beside its headers is not read, nor is a late completion waited for
  // any longer than a part.
  val ends = listOfNotNull("part" to LOST, "part" to LATE,
    if ("link" == s.kind()["bytes"]) null else "part" to SHORT, "complete" to LOST, "complete" to SHORT)
  for ((role, how) in ends.filter { (role, _) -> "part" == role || s.does(role) }) {
    val up = s.opened(client)
    s.rule(role, if ("part" == role) 2 else 1, ending(how))
    assertSends(s, up, tape(), if ("part" == role) s.flow(4) else s.flow(3) + role)
    assertEquals(SIZES, s.parts.last().sizes())
    assertToken(up.token(), SIZE)
  }
}

private fun sendStream(s: PartsSite) {
  val client = s.client()
  val up = s.opened(client)
  s.refusing(503, "part", 2, 4)
  assertSends(s, up, stream(client, tape()), s.flow(5))
  assertToken(up.token(), SIZE)
}

// The API loses a part before its nth answer to a completion, those before which fail for now.
private fun losing(s: PartsSite, index: Int, nth: Int) {
  s.plan()
  for (i in 1 until nth) s.rule("complete", i) { say(500) }
  s.rule("complete", nth, s.parts.dropping(index))
}

private fun sendLast(s: PartsSite) {
  val client = s.client()
  for (nth in 1..2) {
    val up = s.opened(client)
    losing(s, 2, nth)
    assertSends(s, up, stream(client, tape()),
      s.flow(3) + List(nth - 1) { "complete" } + listOf("held", "part", "complete"))
  }
  val up = s.opened(client)
  losing(s, 1, 1)
  val err = assertRefuses(s, "binary_parts_incomplete", "stream", s.flow(3) + "held") {
    up.send(stream(client, tape()))
  }
  assertEquals(400, err.status)
  val cause = err.cause as SdkError
  assertEquals("request_status", cause.code)
  assertEquals(400, cause.status)
}

private fun sendUnread(s: PartsSite) {
  val up = s.opened(s.client(ONCE))
  s.refusing(500, "complete", 1)
  assertRefuses(s, "request_status", "500", s.flow(3)) { up.send(tape()) }
  assertToken(up.token(), SIZE)
  val client = s.client()
  val by = s.fresh(client).resume(dumped(up.token()))
  s.refusing(500, "complete", 1)
  // A hash of the whole file takes the bytes as well.
  val hashed = suite.sub(suite.sub(s.facts(), "complete"), "fields").values
    .any { Regex("\\{(md5|sha\\d+)").containsMatchIn(it.toString()) }
  val unread = client.binary.stream(Let(IOException("it is read")), mapOf("size" to SIZE))
  assertSends(s, by, if (hashed) stream(client, tape()) else unread, listOf("complete", "complete"))
}

private fun listNulls(s: PartsSite) {
  s.more = mapOf("kind" to "part", "until" to null)
  val up = s.opened(s.client())
  s.rule("complete", 1, s.parts.dropping(1))
  assertSends(s, up, tape(), s.flow(3) + listOf("held", "part", "complete"))
}

private fun sendLetGo(s: PartsSite) {
  val client = s.client()
  val up = s.opened(client)
  for (time in 1..2) {
    val file = Let(tape())
    assertSends(s, up, client.binary.stream(file, mapOf("size" to SIZE)), s.flow(3))
    assertTrue(file.closed, "time $time")
  }
  val other = s.opened(client)
  val file = Let(tape())
  s.refusing(422, "part", 1, 2)
  assertStatus(422) { other.send(client.binary.stream(file, mapOf("size" to SIZE))) }
  assertTrue(file.closed)
}

private fun sendFailing(s: PartsSite) {
  val client = s.client()
  val broken = Let(tape(700), tape().copyOfRange(700, 1400), IOException("tape-x9Kd2Lm5"))
  val up = s.opened(client)
  val err = assertRefuses(s, "binary_source_refused", "", listOf("part")) {
    up.send(client.binary.stream(broken, mapOf("size" to SIZE)))
  }
  assertFalse("tape-x9Kd2Lm5" in quoted(err), quoted(err))
  val token = dumped(up.token())
  assertToken(token, PART)
  val by = s.fresh(client).resume(token)
  s.plan()
  assertSends(s, by, stream(client, tape()), s.flow(2))
  val other = s.opened(client)
  assertRefuses(s, "binary_source_refused", "", listOf("part")) {
    other.send(client.binary.stream(ByteArrayInputStream(tape(1500)), mapOf("size" to SIZE)))
  }
}

private fun progress(s: PartsSite) {
  val up = s.opened(s.client())
  val seen = mutableListOf<List<Long?>>()
  val ctrl = onProgress { at ->
    val token = up.token()
    seen.add(listOf(at["part"], at["attempt"], at["count"], at["total"], token["offset"],
      list(token["parts"]).size).map { it?.let(::num) })
  }
  s.refusing(500, "part", 2)
  assertSends(s, up, tape(), s.flow(4), ctrl)
  val size = SIZE.toLong()
  val want = listOf(0L to 1L, 1L to 1L, 1L to 2L, 2L to 2L).map { (n, attempt) ->
    listOf(first(s.entity) + n, attempt, n * PART, size, n * PART, if (s.does("list")) n else 0L)
  }
  assertEquals(want, seen.filter { it[0] != null })
  assertEquals(listOf(null, size, size, size), seen.last().let { listOf(it[0], it[2], it[3], it[4]) })
}

private fun named(s: PartsSite) = s.restated({ facts ->
  facts["part"] = suite.sub(facts, "part") - listOf("args", "fields")
  facts.keys.removeAll(setOf("complete", "abort", "held", "loads"))
}) {
  val client = s.client()
  val token = s.opened(client).token()
  val name = keyOf(s.entity).name
  assertEquals(s.parts.last().id, member(token["match"], name))
  assertEquals(s.parts.last().id, s.fresh(client).resume(token).match()[name])
}

private fun spoilt(s: PartsSite) {
  val client = s.client(ONCE)
  val up = s.opened(client)
  s.refusing(422, "part", 2, 3)
  assertStatus(422) { up.send(tape()) }
  s.plan()
  FarSite.spoils(dumped(up.token())) { s.fresh(client).resume(it).send(tape()) }
}

private fun failed(s: PartsSite) {
  val up = s.opened(s.client())
  s.refusing(422, "part", 2, 3)
  assertStatus(422) { up.send(tape()) }
  val token = up.token()
  assertToken(token, PART)
  s.refusing(422, "open", 1)
  assertRefuses(s, "request_status", "422", listOf("open")) { up.run("create", s.opening) }
  assertEquals(token, up.token())
  s.plan()
  // Its parts keep their size, whatever chunk says from here on.
  up.send(tape(), opts = mapOf("chunk" to 300))
  assertEquals(s.flow(2), s.roles())
  assertArrayEquals(tape(), s.parts.last().file())
}

private fun loaded(s: PartsSite) {
  // The record says nothing of what it was loaded by.
  s.tells = mapOf("load" to s.loadedBy().mapValues { null })
  val client = s.client()
  s.opened(client)
  val up = s.loaded(client)
  val match = up.match()
  assertEquals(match, s.fresh(client).resume(up.token()).match())
  assertSends(s, up, tape(), s.flow(3))
  assertEquals(match, up.match())
}

private fun loadSize(s: PartsSite) {
  s.tells = mapOf("load" to mapOf("bytes" to SIZE))
  val client = s.client()
  val up = s.opened(client)
  s.refusing(500, "part", 1)
  assertSends(s, up, client.binary.stream(ByteArrayInputStream(tape())), listOf("load") + s.flow(4))
}

private fun askEach(s: PartsSite) = s.handingOut {
  assertSends(s, s.opened(s.client()), tape(), s.flow(3))
  assertEquals(3, s.took().size)
}

/** Where a call is given up on: at the nth request of a kind, and how far its upload is. */
private class Turn(val role: String, val nth: Int, val offset: Int, val how: Own)

private fun sendGivenUp(s: PartsSite) {
  val client = s.client()
  val busy: Own = { s.soon(say(503, "retry-after" to "20")) }
  val turns = mutableListOf(Turn("part", 2, PART) { s.signalled(after(500, it)) }, Turn("part", 2, PART, busy))
  if (s.does("complete")) {
    turns.add(Turn("complete", 1, SIZE, busy))
    turns.add(Turn("complete", 1, SIZE) { s.soon(say(202, "retry-after" to "20")) })
  }
  for (turn in turns) {
    val up = s.opened(client)
    s.rule(turn.role, turn.nth, turn.how)
    val began = System.nanoTime()
    refused("request_aborted") { up.send(tape(), s.ctrl()) }
    assertTrue(System.nanoTime() - began < 10_000_000_000L)
    assertToken(up.token(), turn.offset)
    s.plan()
    assertSends(s, up, tape(), s.flow(if (PART == turn.offset) 2 else 0))
  }
  val up = s.opened(client)
  s.giveUp()
  assertRefuses(s, "request_aborted", "", listOf()) { up.send(tape(), s.ctrl()) }
}

private fun retried(s: PartsSite) {
  val client = s.client(ONCE, mapOf("retry" to mapOf("active" to true, "delay" to mapOf("min" to 1, "max" to 2))))
  for (one in s.sources(client, tape()).filter { it.sized }) {
    val up = s.opened(client)
    s.refusing(503, "part", 2)
    assertSends(s, up, one.make(), s.flow(4))
  }
}

private fun explained(s: PartsSite) {
  val up = s.opened(s.client())
  val explain = linkedMapOf<String, Any?>("on" to true)
  s.refusing(422, "part", 1, 2)
  val err = assertStatus(422) { up.send(tape(), mapOf("explain" to explain)) }
  assertEquals(err.message, member(explain["err"], "message"))
}

private fun leaves(s: PartsSite) {
  val outs = mutableListOf<Map<String, Int>>()
  val clients = listOf(3, 12).map { parts ->
    val left = Collections.synchronizedList(mutableListOf<Map<String, Int>>())
    val client = hooked(s.client()) { stage, ctx -> if ("PreDone" == stage) left.add(sizes(ctx.out, "out")) }
    s.size = s.part * parts
    val up = s.opened(client)
    left.clear()
    assertSends(s, up, tape(s.size), s.flow(parts))
    outs.add(left[parts - 1])
    client
  }
  assertEquals(outs[0], outs[1])
  // What a call alone holds goes with the collector.
  FarSite.until {
    System.gc()
    sizes(clients[0]) == sizes(clients[1])
  }
  assertEquals(sizes(clients[0]), sizes(clients[1]))
}

private fun needs(s: PartsSite) {
  val token = s.opened(s.client()).token()
  for (name in listOf("session-parts", "digest", "indirect")) {
    val client = s.client()
    val up = s.opened(client)
    plugins(client).remove(name)
    if ("session-parts" != name && name !in list(s.kind()["plugins"])) {
      assertSends(s, up, tape(), s.flow(3))
      continue
    }
    val calls = mutableListOf<() -> Unit>({ up.send(tape()) })
    if ("session-parts" == name) calls.addAll(listOf({ up.token() }, { s.fresh(client).resume(token) }))
    for (call in calls) assertRefuses(s, "binary_feature_inactive", name, listOf(), call)
  }
}

private fun needsFirst(s: PartsSite) {
  val client = s.client()
  val up = s.opened(client)
  up.ent.data(up.data() - "limits")
  val digest = plugins(client).remove("digest")
  assertRefuses(s, "binary_feature_inactive", "digest", listOf()) { up.send(tape()) }
  plugins(client)["digest"] = digest
  assertSends(s, up, tape(), listOf("load") + s.flow(3))
}

// Each of these uploads begins the next once its first part is there.
private fun begun(ups: List<Up>, n: Int) {
  val wrong = mutableListOf<Exception>()
  var more = n + 1 < ups.size
  ups[n].send(tape(), onProgress { at ->
    if (more && PART.toLong() == num(at["count"])) {
      more = false
      try {
        begun(ups, n + 1)
      } catch (err: Exception) {
        wrong.add(err)
      }
    }
  })
  assertEquals(listOf<Exception>(), wrong)
  assertFalse(more)
}

private fun nested(s: PartsSite) {
  val client = s.client()
  for (how in listOf("within", "at once")) {
    val from = s.parts.uploads().size
    val ups = List(3) { s.opened(client) }
    if ("within" == how) begun(ups, 0) else FarSite.atOnce(ups.map { up -> { up.send(tape()) } })
    for ((i, up) in ups.withIndex()) {
      assertToken(up.token(), SIZE)
      assertArrayEquals(tape(), s.parts.uploads()[from + i].file(), how)
    }
  }
}

private fun mocked(s: PartsSite) {
  val client = s.offline(mapOf(), "p1", "p2")
  val first = s.opened(client, s.naming("p1"))
  val other = s.opened(client, s.naming("p2"))
  val backwards = tape().reversedArray()
  val rest = {
    other.send(stream(client, backwards))
    tape().copyOfRange(1200, SIZE)
  }
  first.send(client.binary.stream(Let(tape(1200), rest), mapOf("size" to SIZE)))
  assertInSlot(s, client, first, "p1", tape())
  assertInSlot(s, client, other, "p2", backwards)
}

private fun mockedByHand(s: PartsSite) {
  val client = s.offline(mapOf(), "p1")
  val up = s.opened(client, s.naming("p1"))
  for (role in listOf("part", "complete")) {
    val op = suite.sub(s.facts(), role)
    if ("create" != op["op"]) continue
    val other = PartsSite.fresh(client, (op["entity"] ?: s.entity).toString())
    assertSame(other.ent, other.run("create", s.byHand(op, up.data())))
  }
  assertEquals(mapOf<String, Any?>(), mock(client).slots())
  up.send(tape())
  assertInSlot(s, client, up, "p1", tape())
}

private fun mockedGivenUp(s: PartsSite) {
  val client = s.offline(mapOf(), "p1")
  val abort = suite.sub(s.facts(), "abort")
  val up = s.opened(client, s.naming("p1"))
  meeting(client, 2) {
    val other = s.fresh(client)
    other.ent.data(up.data())
    other.run(abort["op"].toString(), abort["action"]?.let { mapOf("\$action" to it) } ?: mapOf())
    null
  }
  refused("binary_session_expired") { up.send(tape()) }
  assertEquals(mapOf<String, Any?>(), mock(client).slots())
}

private fun mockedLost(s: PartsSite) {
  val client = s.offline(mapOf(), "p1")
  val up = s.opened(client, s.naming("p1"))
  val met = meeting(client, 3) {
    mock(client).parts.values.filterNotNull().forEach { it[1] = linkedMapOf() }
    null
  }
  up.send(tape())
  assertEquals(4, met.get())
  assertInSlot(s, client, up, "p1", tape())
}

private fun mockedApart(s: PartsSite) {
  val client = s.offline(ONCE, "p1")
  val up = s.opened(client, s.naming("p1"))
  meeting(client, 2) { throw RuntimeException("the connection was lost") }
  suite.refused { up.send(tape()) }
  s.openOthers(client, up.data()[keyOf(s.entity).field])
  up.send(tape())
  assertInSlot(s, client, up, "p1", tape())
}
