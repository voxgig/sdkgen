package KOTLINPACKAGE.sdktest

// An upload session at a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, threads, and what a client keeps of an upload.

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.lang.ref.WeakReference
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import java.util.stream.Stream

import org.junit.jupiter.api.AfterAll
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.api.TestInstance

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.quoted
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text
import KOTLINPACKAGE.sdktest.CorpusSupport.Companion.featured
import KOTLINPACKAGE.sdktest.FarSite.Companion.bare
import KOTLINPACKAGE.sdktest.FarSite.Companion.hooked
import KOTLINPACKAGE.sdktest.FarSite.Companion.wrapped
import KOTLINPACKAGE.sdktest.FarSite.Let
import KOTLINPACKAGE.sdktest.LinkFar.Companion.HUGE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.LOSE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.WAIT
import KOTLINPACKAGE.sdktest.LinkFar.Companion.say
import KOTLINPACKAGE.sdktest.LinkFar.Companion.sum
import KOTLINPACKAGE.utility.Json

private const val UNLINKED = "this SDK declares no slot that such a session writes"
private const val PLAIN = "this SDK has the plugin of no session that a link opens"

// The sizes that a dialect takes appends in: whole numbers of these.
private val GRAIN = mapOf("graph" to 327680, "google" to 262144)

private const val WHOLE = 10 * LinkFar.SIZE
private const val STEP = 327680
private val STEPS = mapOf("session" to mapOf("chunk" to STEP))
private val ONCE = mapOf("session" to mapOf("chunk" to STEP, "attempts" to 1))

private val CARRIED = arrayOf("content-length", "content-range", "content-type", "tus-resumable",
  "upload-complete", "upload-draft-interop-version", "upload-offset")

private val TALLY = intArrayOf(0, 0)

/** A case, and what this SDK must have for it. */
private class Upload(val name: String, vararg val needs: String, val run: (LinkSite, SessionFar) -> Unit)

private val CASES = listOf(
  Upload("each thing that holds a file goes in appends of a stated length, and nothing of the client with it",
    run = ::sendEach),
  Upload("a file of 64 MB goes in constant memory, and no more at once than its dialect takes", run = ::sendHuge),
  Upload("a stream of no size goes by the one that the option, its token or the session states", "stream",
    run = ::sendUnsized),
  Upload("a source that breaks ends the upload by its own error, and another goes on from there", "stream",
    run = ::sendFailing),
  Upload("a stream is read once, so what an append loses of it another file has to bring", "stream",
    run = ::sendSpent),
  Upload("an append whose answer is lost or late, or that is cut in two, goes on from what the session has",
    run = ::sendBroken),
  Upload("a transport of the program that fails ends the upload by what it says", run = ::sendThrown),
  Upload("a session that does not answer in time is given up on, by the limit that it ran into", run = ::sendLate),
  Upload("a call given up on ends, and leaves what it has to another client", run = ::sendGivenUp),
  Upload("the answers and the file are let go, whatever a transport of the program leaves", run = ::sendLetGo),
  Upload("what an upload leaves on its call does not grow with its appends", run = ::leaves),
  Upload("abort() ends the session, and takes its token from every slot that holds it", run = ::aborted),
  Upload("a client holds nothing of an upload that is done, or whose entity is gone", run = ::forgotten),
  Upload("an upload is one run of the pipeline, and its progress is the file's", run = ::staged),
  Upload("an upload that goes on needs no route, and takes no session of another endpoint", run = ::unrouted),
  Upload("a token of a slot is none of an entity's own session", run = ::resumed),
  Upload("a token with something else in the place of a member is refused as a token", run = ::spoilt),
  Upload("a request without a body states that length, once", "session-google", run = ::sendNothing),
  Upload("uploads that one client sends at once do not mix", run = ::sendAtOnce),
  Upload("in test mode a file goes in a session of the mock, and one that is ended is gone", run = ::mocked),
  Upload("in test mode a session is one that the mock handed out, and takes each byte once", run = ::mockedOnce),
  Upload("a link of the caller's own opens a session, and its token names it", run = ::own))

private fun dialects(): List<String> =
  if (suite.has("indirect")) SESSION_PLUGIN.keys.filter { suite.has(SESSION_PLUGIN[it]!!) }.sorted() else listOf()

// The slots that a link writes, those without an operation of their own first.
private fun slots(): List<LinkSlot> = LinkSupport.linkSlots(dialects()).filter { "write" == it.way }
  .sortedBy { LinkSupport.directOps(it).size }

private fun lacking(): String? = lackingPlugin()
  ?: if (slots().isEmpty()) UNLINKED else if (dialects().isEmpty()) PLAIN else null

private fun of(ref: LinkSlot, dialect: String, name: String, more: Map<String, Any?>?,
  run: (LinkSite, SessionFar) -> Unit) =
  BinaryTest.Case("$ref $dialect: $name") { LinkSite.on(ref, more) { s -> run(s, SessionFar(s, dialect)) } }

// The first slot takes every case in each dialect, a slot of each other kind the first
// case, and each slot goes by the session that its own model states.
private fun cases(): List<BinaryTest.Case> {
  val out = mutableListOf<BinaryTest.Case>()
  val ran = mutableSetOf<String>()
  for (ref in slots()) {
    val own = list(ref.point["links"]).firstOrNull {
      ref.slot == member(it, "slot") && "write" == member(it, "dir") && member(it, "session") != null
    }?.let { member(it, "session").toString() }
    if (LinkSupport.directOps(ref).isEmpty() && own != null && own in dialects()) {
      out.add(of(ref, own, "its file goes in the session that the model states", null, ::byTheModel))
    }
    for (dialect in if (ref.kind in ran) listOf() else dialects()) {
      for (one in if (ran.isEmpty()) CASES else CASES.take(1)) {
        if (one.needs.all { if (it in SESSION_PLUGIN.values) it == SESSION_PLUGIN[dialect] else suite.has(it) }) {
          out.add(of(ref, dialect, one.name, mapOf("session" to dialect), one.run))
        }
      }
    }
    ran.add(ref.kind)
  }
  return out
}

@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class LinkSessionTest {

  @TestFactory
  fun aFileGoesInAnUploadSessionAtItsLink(): Stream<DynamicTest> {
    val lacking = lacking()
    assumeTrue(lacking == null, lacking)
    return suite.harden.counted(cases(), TALLY)
  }

  @TestFactory
  fun aDialectThatThisSdkCannotUse(): List<DynamicTest> {
    assumeTrue(suite.has("indirect"), WITHOUT)
    return (SESSION_PLUGIN - dialects().toSet()).map { (name, plugin) ->
      DynamicTest.dynamicTest(name) {
        LinkSite.on(null) { s ->
          val by = s.own(s.client(), "session" to name)
          val err = refused("binary_feature_inactive") { by.put(data()) }
          assertTrue(plugin in err.message, err.message)
          assertEquals(listOf(0, 0), s.counts())
        }
      }
    }
  }

  @AfterAll
  fun report() {
    told("linked sessions", TALLY, lacking())
    suite.removeTmpdirs()
  }
}

private fun num(said: Any?): Int = (said as Number).toInt()

private fun data(): ByteArray = LinkFar.file(WHOLE)

// The slot's handle on an entity of its own, which opens a session of the dialect.
private fun opened(at: SessionFar, client: ProjectNameSDK): Moves {
  val h = at.site.on(client)
  return Moves(h.ent, LinkSupport.handle(client, h.ent, at.site.ref, listOf("write"), at.dialect, null))
}

private fun arrived(at: SessionFar, what: String = "") = assertEquals(sum(data()), at.session(1).sum(), what)

// A token as text holds it.
@Suppress("UNCHECKED_CAST")
internal fun dumped(token: Any?): Map<String, Any?> = Json.parseOrNull(text(token)) as Map<String, Any?>

/** An upload that was given up on halfway, and its token. */
private class Half(val h: Moves, val token: Map<String, Any?>)

private fun halved(at: SessionFar, client: ProjectNameSDK): Half {
  val s = at.site
  val h = opened(at, client)
  at.plan().breaks(2, s.signalled(WAIT))
  refused("request_aborted") { h.put(data(), null, s.ctrl()) }
  at.plan()
  val token = dumped(h.token())
  assertEquals(WHOLE, num(token["size"]))
  assertTrue(num(token["offset"]) in 1 until WHOLE, text(token))
  return Half(h, token)
}

private fun byTheModel(s: LinkSite, at: SessionFar) {
  s.on(s.client(STEPS)).put(data())
  arrived(at)
}

private fun sendEach(s: LinkSite, at: SessionFar) {
  val client = s.client(STEPS)
  for (one in s.sources(client, data())) {
    val h = opened(at, client)
    at.afresh()
    if (!one.sized) {
      refused("binary_source_refused") { h.put(one.make()) }
      // Two dialects have a session say how long its file is.
      assertEquals(if (at.dialect in listOf("ietf", "tus")) listOf(s.asks(), 1) else listOf(0, 0), s.counts(),
        one.name)
      continue
    }
    assertSame(h.ent, h.put(one.make()), one.name)
    arrived(at, one.name)
    val sizes = s.took().map { (it.headers["content-length"] ?: "0").toInt() }.filter { 0 < it }
    assertEquals("3 $WHOLE", "${sizes.size} ${sizes.sum()}", one.name)
    s.took().forEach { bare(it, *CARRIED) }
    assertEquals(WHOLE, num(h.info()!!["size"]), one.name)
    assertNull(h.token(), one.name)
  }
}

private fun sendHuge(s: LinkSite, at: SessionFar) {
  val client = s.client(mapOf("session" to mapOf("chunk" to 2L * HUGE)))
  val made = mutableListOf<Any>()
  if (suite.has("fs")) made.add(client.binary.path(s.huge()))
  if (suite.has("stream")) made.add(client.binary.stream(LinkFar.pieces(HUGE.toLong()), mapOf("size" to HUGE)))
  for (source in made) {
    val h = opened(at, client)
    at.afresh()
    assertLittle(at.dialect) { h.put(source) }
    assertEquals(sum(LinkFar.pieces(HUGE.toLong())), at.session(1).sum())
    assertEquals(if ("graph" == at.dialect) listOf(62586880L, HUGE - 62586880L) else listOf(HUGE.toLong()),
      at.session(1).took)
  }
}

private fun sendUnsized(s: LinkSite, at: SessionFar) {
  val client = s.client(STEPS)
  val stream = { client.binary.stream(ByteArrayInputStream(data())) }
  opened(at, client).put(stream(), mapOf("size" to WHOLE))
  arrived(at, "by the option")
  at.afresh()
  val half = halved(at, client)
  half.h.put(stream(), mapOf("resume" to half.token))
  arrived(at, "by its token")
  if (at.dialect in listOf("ietf", "tus")) {
    val h = opened(at, client)
    at.afresh()
    at.length = WHOLE
    h.put(stream())
    arrived(at, "by the session")
    assertNotNull(h.info()!!["status"])
    assertFalse("answer" in h.info()!!)
    // One that holds some bytes, and does not say of how many.
    at.length = null
    at.afresh()
    halved(at, client)
    val other = opened(at, client)
    refused("binary_source_refused") { other.put(stream()) }
  }
}

private fun sendFailing(s: LinkSite, at: SessionFar) {
  val client = s.client(ONCE)
  val broken = Let(data().copyOf(400000), IOException("take-x9Kd2Lm5"))
  val h = opened(at, client)
  val err = refused("binary_source_refused") { h.put(client.binary.stream(broken, mapOf("size" to WHOLE))) }
  assertTrue("failed while it was sent" in err.message, err.message)
  assertFalse("take-x9Kd2Lm5" in quoted(err), quoted(err))
  val token = dumped(h.token())
  val grain = GRAIN[at.dialect] ?: 1
  assertEquals(STEP / grain * grain, num(token["offset"]))
  FarSite.until { num(token["offset"]) <= at.session(1).at }
  at.plan()
  opened(at, s.client(STEPS)).put(data(), mapOf("resume" to token))
  arrived(at)
}

private fun sendSpent(s: LinkSite, at: SessionFar) {
  val client = s.client(STEPS)
  val h = opened(at, client)
  at.keeps(1, 1000).breaks(1, LOSE)
  refused("binary_source_spent") {
    h.put(client.binary.stream(ByteArrayInputStream(data()), mapOf("size" to WHOLE)))
  }
  val token = dumped(h.token())
  at.plan()
  opened(at, s.client(STEPS)).put(data(), mapOf("resume" to token))
  arrived(at)
}

private fun sendBroken(s: LinkSite, at: SessionFar) {
  val client = s.client(STEPS + mapOf("connect" to 500, "idle" to 500))
  for (one in s.sources(client, data()).filter { it.again }) {
    for (how in listOf("lost", "late", "cut")) {
      val h = opened(at, client)
      at.afresh()
      if ("cut" == how) at.keeps(1, 100000) else at.breaks(1, if ("lost" == how) LOSE else WAIT)
      h.put(one.make())
      arrived(at, "${one.name} $how")
      assertNull(h.token(), "${one.name} $how")
    }
  }
  if ("tus" == at.dialect) {
    // An answer to the last of them that does not say how far it got says nothing.
    val h = opened(at, client)
    at.afresh().breaks((WHOLE + STEP - 1) / STEP, say(204))
    refused("binary_session_conflict") { h.put(data()) }
  }
}

private fun sendThrown(s: LinkSite, at: SessionFar) {
  val client = wrapped(s.client(ONCE)) { fetch, ctx, url, def ->
    if (true == member(def["transfer"], "append")) throw IllegalStateException("take-lost")
    fetch(ctx, url, def)
  }
  val h = opened(at, client)
  val err = suite.refused { h.put(data()) }
  assertTrue("take-lost" in err.message, err.message)
  assertNotNull(h.token())
}

private fun sendLate(s: LinkSite, at: SessionFar) {
  for (limit in listOf("connect", "idle")) {
    val h = opened(at, s.client(ONCE + mapOf(limit to 500)))
    at.afresh()
    if ("connect" == limit) s.far(1, WAIT) else at.breaks(1, WAIT)
    val err = refused("timeout") { h.put(data()) }
    assertEquals(limit, member(err.timeout, "kind"))
    assertEquals(if ("connect" == limit) "null" else "0", h.token()?.get("offset").toString(), limit)
    assertTrue(s.far.letGo(1), limit)
  }
}

private fun sendGivenUp(s: LinkSite, at: SessionFar) {
  val token = halved(at, s.client(STEPS)).token
  assertEquals(s.url, token["url"])
  val other = opened(at, s.client(STEPS))
  at.plan()
  other.put(data(), mapOf("resume" to token))
  arrived(at)
  assertEquals(0, s.asked().size)
  assertNull(other.token())

  // As it waits for a session that is busy, and before it begins.
  val client = s.client(STEPS)
  val h = opened(at, client)
  at.afresh().breaks(2, s.signalled(say(503, "retry-after" to "20")))
  val began = System.nanoTime()
  refused("request_aborted") { h.put(data(), null, s.ctrl()) }
  assertTrue(System.nanoTime() - began < 10_000_000_000L)
  assertNotNull(h.token())
  at.plan()
  s.giveUp()
  refused("request_aborted") { h.put(data(), null, s.ctrl()) }
  assertEquals(listOf(0, 0), s.counts())
  if (suite.has("stream")) {
    // A source that fails because it is given up on is no failure of its own.
    at.afresh()
    val gives = {
      s.giveUp()
      IOException("take")
    }
    val broken = client.binary.stream(Let(data().copyOf(1000), gives), mapOf("size" to WHOLE))
    refused("request_aborted") { h.put(broken, null, s.ctrl()) }
  }
}

private fun sendLetGo(s: LinkSite, at: SessionFar) {
  val client = s.client(ONCE)
  val bodies = s.bodies(client)
  val tokens = Collections.synchronizedList(mutableListOf<Map<String, Any?>?>())
  for (one in s.sources(client, data()).filter { it.sized }) {
    val h = opened(at, client)
    at.afresh()
    h.put(one.make(), null, onProgress { tokens.add(h.token()) })
  }
  client.binary.abort(tokens.firstNotNullOf { it })
  assertFalse(bodies.isEmpty())
  assertTrue(bodies.all { it.closed })
  for (leaves in if (suite.has("stream")) listOf(false, true) else listOf()) {
    val own = s.client(ONCE)
    val h = opened(at, own)
    at.afresh()
    wrapped(own) { fetch, ctx, url, def ->
      if (leaves && true == member(def["transfer"], "append")) {
        (def["body"] as InputStream).readNBytes(1000)
        linkedMapOf("status" to 400, "statusText" to "Bad Request", "headers" to linkedMapOf<String, Any?>(),
          "body" to "")
      } else fetch(ctx, url, def)
    }
    val stream = Let(data())
    val put = { h.put(own.binary.stream(stream, mapOf("size" to WHOLE))) }
    if (leaves) refused("binary_source_spent") { put() } else put()
    assertTrue(stream.closed)
  }
}

// How many members each list and map has that is reached from a value.
internal fun sizes(node: Any?, at: String): Map<String, Int> = when (node) {
  is Map<*, *> -> node.entries.fold(mapOf(at to node.size)) { out, (name, one) -> out + sizes(one, "$at.$name") }
  is Collection<*> -> mapOf(at to node.size)
  else -> mapOf()
}

private fun leaves(s: LinkSite, at: SessionFar) {
  val on = listOf("audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "ratelimit",
    "retry", "telemetry", "timeout").filter { featured(it) }.associateWith { mapOf("active" to true) }
  val left = listOf(2, 8).map { steps ->
    val seen = mutableListOf<Map<String, Int>>()
    val client = s.client(STEPS, on)
    val h = opened(at, hooked(client) { stage, ctx -> if ("PreDone" == stage) seen.add(sizes(ctx.out, "out")) })
    at.afresh()
    seen.clear()
    h.put(ByteArray(steps * STEP))
    seen[0]
  }
  assertEquals(left[0], left[1])
}

private fun aborted(s: LinkSite, at: SessionFar) {
  val client = s.client(STEPS)
  s.states = mapOf("expires" to 3600)
  val half = halved(at, client)
  assertNotNull(half.token["expires"])
  val other = opened(at, client)
  at.plan().breaks(1, s.signalled(WAIT))
  refused("request_aborted") { other.put(data(), mapOf("resume" to half.token), s.ctrl()) }
  val later = dumped(other.token())
  assertEquals(half.token + mapOf("offset" to later["offset"], "sha256" to later["sha256"]), later)
  assertNotNull(half.h.token())
  at.plan()
  client.binary.abort(half.token)
  assertEquals(listOf("DELETE"), s.took().map { it.method })
  assertTrue(at.session(1).gone)
  bare(s.took()[0], *CARRIED)
  assertNull(other.token())
  assertNull(half.h.token())
  for (none in listOf(mapOf("entity" to "link", "slot" to "none"), mapOf("entity" to "none", "slot" to ""),
    mapOf("entity" to "link", "slot" to "", "dialect" to "take"))) {
    refused("binary_resume_invalid") { client.binary.abort(half.token + none) }
  }

  // One of no slot is ended as direct() asks, where the client allows that.
  val held = s.client(mapOf(), mapOf(), mapOf("allow" to mapOf("op" to listOf("load"))))
  val raw = held.direct(linkedMapOf("path" to "/thing"))["err"] as Throwable
  val err = suite.refused { held.binary.abort(half.token + mapOf("entity" to "link", "slot" to "")) }
  assertEquals(raw.message, err.message)
}

private fun open(client: ProjectNameSDK): Map<*, *> = client.binaryFeature!!.let { feature ->
  feature.javaClass.getDeclaredField("open").apply { isAccessible = true }.get(feature) as Map<*, *>
}

// In a function of its own, whose frame holds the entity no longer than it runs.
private fun left(at: SessionFar, client: ProjectNameSDK, n: Int, done: Boolean): WeakReference<Any> {
  at.site.before = n
  at.afresh()
  val h = if (done) opened(at, client) else halved(at, client).h
  if (done) h.put(data())
  return WeakReference(h.ent)
}

private fun forgotten(s: LinkSite, at: SessionFar) {
  val client = s.client(STEPS)
  val half = { i: Int ->
    s.before = i
    at.afresh()
    halved(at, client).h
  }
  val kept = MutableList(2) { half(it) }
  val done = left(at, client, 2, true)
  assertEquals(2, open(client).size)
  val gone = left(at, client, 3, false)
  FarSite.until {
    System.gc()
    done.get() == null && gone.get() == null
  }
  assertNull(done.get())
  assertNull(gone.get())
  // One that is gone goes from the list as others come: its entity first, then its state.
  for (i in 4 until 6) {
    kept.add(half(i))
    System.gc()
  }
  assertEquals(4, open(client).size)
  for (one in kept) assertNotNull(one.token())
}

private fun staged(s: LinkSite, at: SessionFar) {
  val stages = mutableListOf<String>()
  val counts = Collections.synchronizedList(mutableListOf<Int>())
  val client = hooked(s.client(STEPS)) { stage, _ -> stages.add(stage) }
  val h = opened(at, client)
  stages.clear()
  h.put(data(), null, onProgress { counts.add(num(it["count"])) })
  assertEquals(listOf("PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone"), stages)
  assertEquals(counts.sorted(), counts.toList())
  assertEquals(WHOLE, counts.last())
  // Its token can outlive the call, so the session's URL is a secret of the client's.
  val masked = client.getUtility().clean(client.getRootCtx(), s.url).toString()
  assertFalse(CorpusWire.STEM in masked, masked)
}

// Runs where the operation that hands the link out has these endpoints.
@Suppress("UNCHECKED_CAST")
private fun pointed(s: LinkSite, points: List<Any?>, run: () -> Unit) {
  val op = member(member(suite.sub(suite.config(), "entity")[s.ref.entity], "op"), s.ref.op)
    as MutableMap<String, Any?>
  val held = op.put("points", points)
  try {
    run()
  } finally {
    op["points"] = held
  }
}

private fun unrouted(s: LinkSite, at: SessionFar) {
  val point = s.ref.point
  val token = halved(at, s.client(STEPS)).token
  val select = suite.sub(point, "select")
  val asking = { name: String -> point + ("select" to select + ("exist" to list(select["exist"]) + name)) }
  val h = opened(at, s.client(STEPS))
  at.plan()
  pointed(s, listOf(asking("quality"), asking("bitrate"))) {
    if (0 < s.asks()) refused("point_no_match") { h.put(data()) }
    h.put(data(), mapOf("resume" to token))
  }
  assertEquals(0, s.asked().size)
  arrived(at)
  val asked = s.took()[0]

  val other = dialects().firstOrNull { it != at.dialect } ?: return
  // An endpoint that states two kinds of session goes on by that of the token.
  val another = merged(s.fact(), mapOf("session" to other))
  at.afresh()
  val half = halved(at, s.client(STEPS)).token
  pointed(s, listOf(point + ("links" to listOf(another, s.fact())))) { h.put(data(), mapOf("resume" to half)) }
  arrived(at)
  assertEquals(asked.method to asked.names, s.took()[0].let { it.method to it.names })
  if ("action" != s.ref.kind) return
  // The session of another endpoint of the operation, which no field of the match names.
  val next = point + mapOf("links" to listOf(another), "select" to select + ("\$action" to "other"))
  at.plan()
  pointed(s, listOf(point, next)) {
    refused("binary_resume_invalid") { h.put(data(), mapOf("resume" to token + ("dialect" to other))) }
  }
  assertEquals(listOf(0, 0), s.counts())
}

private fun resumed(s: LinkSite, at: SessionFar) {
  val token = halved(at, s.client(STEPS)).token
  val client = s.client()
  at.plan()
  for ((entity, accessor) in suite.accessors()) {
    val ent = accessor.invoke(client, *arrayOf<Any?>(null))
    val resume = ent.javaClass.methods.firstOrNull { "resume" == it.name } ?: continue
    refused("binary_resume_invalid") {
      suite.call(ent, "resume", resume.parameterTypes, token + ("entity" to entity))
    }
  }
  assertEquals(listOf(0, 0), s.counts())
}

private fun spoilt(s: LinkSite, at: SessionFar) {
  val half = halved(at, s.client(STEPS))
  val names = setOf("binary\$", "entity", "slot", "dialect", "match", "url", "size", "offset", "sha256")
  assertEquals(names, half.h.token()!!.keys)
  val client = s.client(ONCE)
  val h = opened(at, client)
  // One of a session that was handed out with bytes in it has no digest of them.
  refused("binary_session_conflict") { h.put(data()) }
  assertEquals(names - "sha256", h.token()!!.keys)
  FarSite.spoils(half.token) { h.put(data(), mapOf("resume" to it)) }
  FarSite.spoils(half.token) { client.binary.abort(it) }
}

private fun sendNothing(s: LinkSite, at: SessionFar) {
  val client = s.client(ONCE)
  val h = opened(at, client)
  at.afresh().breaks(1, say(500))
  assertEquals(500, suite.refused { h.put(data()) }.status)
  client.binary.abort(h.token())
  assertEquals(listOf("PUT 0", "PUT 262144", "DELETE 0"),
    s.took().map { it.method + " " + it.headers["content-length"] })
  s.took().forEach { bare(it, *CARRIED) }
}

private fun sendAtOnce(s: LinkSite, at: SessionFar) {
  if (0 == s.asks()) return
  val client = s.client(STEPS)
  FarSite.atOnce(List(4) { opened(at, client) }.map { h -> { h.put(data()) } })
  for (i in 1..4) assertEquals(sum(data()), at.session(i).sum(), "the session of link $i")
}

private fun inSlot(s: LinkSite, client: ProjectNameSDK) {
  assertEquals(WHOLE, num(s.slot(client)["size"]))
  assertEquals('"' + sum(data()).substringAfter(' ').take(32) + '"', s.slot(client)["etag"])
}

private fun mocked(s: LinkSite, at: SessionFar) {
  val client = s.offline()
  opened(at, client).put(data(), mapOf("chunk" to STEP))
  inSlot(s, client)

  val appends = AtomicInteger()
  wrapped(client) { fetch, ctx, url, def ->
    if (true == member(def["transfer"], "append") && 2 == appends.incrementAndGet()) s.giveUp()
    fetch(ctx, url, def)
  }
  val h = opened(at, client)
  refused("request_aborted") { h.put(data(), mapOf("chunk" to STEP), s.ctrl()) }
  val token = dumped(h.token())
  client.binary.abort(token)
  assertEquals(404, refused("binary_session_expired") { h.put(data(), mapOf("resume" to token)) }.status)
}

private fun mockedOnce(s: LinkSite, at: SessionFar) {
  val client = s.offline()
  val h = opened(at, client)
  val put = { url: String, dialect: String ->
    client.binary.link(url, mapOf("session" to dialect)).put(data(), mapOf("chunk" to STEP))
  }
  val url = h.link("write")["url"].toString()
  assertEquals(1 == s.asks(), url != h.link("write")["url"])
  for (other in listOf("https://files.example.test/take", url.substringBefore('?'), url.replace("/p1/", "/p2/"),
    url.replace("expires=", "expires=9"), url.replace("upload=", "upload=9"))) {
    assertEquals(404, refused("binary_session_expired") { put(other, at.dialect) }.status, other)
  }
  for (other in dialects() - at.dialect) refused("binary_session_expired") { put(url, other) }
  put(url, at.dialect)
  inSlot(s, client)
  refused(if ("graph" == at.dialect) "binary_session_expired" else "binary_session_conflict") {
    put(url, at.dialect)
  }
  assertEquals(listOf(0, 0), s.counts())
}

private fun own(s: LinkSite, at: SessionFar) {
  val by = s.own(s.client(STEPS), "session" to at.dialect)
  at.breaks(2, s.signalled(WAIT))
  val err = refused("request_aborted") { by.put(data(), null, s.ctrl()) }
  val token = dumped(by.token())
  assertEquals(s.url, token["url"])
  assertFalse(CorpusWire.STEM in quoted(err), quoted(err))
  at.plan()
  val other = s.own(s.client(STEPS), "session" to at.dialect)
  assertSame(other.handle, other.put(data(), mapOf("resume" to token)))
  arrived(at)
  assertEquals(0, s.asked().size)
  assertEquals(WHOLE, num(other.info()!!["size"]))
  refused("binary_link_refused") { other.bytes() }
}
