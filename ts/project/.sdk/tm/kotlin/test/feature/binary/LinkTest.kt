package KOTLINPACKAGE.sdktest

// A file that goes by a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, hooks, threads, and a wrapper of the program's own.

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.lang.ref.WeakReference
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.time.ZoneId
import java.util.Collections
import java.util.Date
import java.util.HexFormat
import java.util.Random
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.BiFunction
import java.util.function.Consumer
import java.util.function.Supplier
import java.util.stream.Stream
import java.util.zip.GZIPOutputStream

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
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.feature.binary.BinarySessions
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.quoted
import KOTLINPACKAGE.sdktest.CorpusCase.signature
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text
import KOTLINPACKAGE.sdktest.CorpusSupport.Companion.featured
import KOTLINPACKAGE.sdktest.FarSite.Companion.CANARY
import KOTLINPACKAGE.sdktest.FarSite.Companion.bare
import KOTLINPACKAGE.sdktest.FarSite.Companion.hooked
import KOTLINPACKAGE.sdktest.FarSite.Companion.wrapped
import KOTLINPACKAGE.sdktest.FarSite.Let
import KOTLINPACKAGE.sdktest.LinkFar.Companion.CUT
import KOTLINPACKAGE.sdktest.LinkFar.Companion.ETAG
import KOTLINPACKAGE.sdktest.LinkFar.Companion.HUGE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.HUGE_FILE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.LOSE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.SIZE
import KOTLINPACKAGE.sdktest.LinkFar.Companion.STALL
import KOTLINPACKAGE.sdktest.LinkFar.Companion.WAIT
import KOTLINPACKAGE.sdktest.LinkFar.Companion.after
import KOTLINPACKAGE.sdktest.LinkFar.Companion.bite
import KOTLINPACKAGE.sdktest.LinkFar.Companion.file
import KOTLINPACKAGE.sdktest.LinkFar.Companion.heldBy
import KOTLINPACKAGE.sdktest.LinkFar.Companion.read
import KOTLINPACKAGE.sdktest.LinkFar.Companion.say
import KOTLINPACKAGE.sdktest.LinkFar.Companion.says
import KOTLINPACKAGE.sdktest.LinkFar.Companion.sum
import KOTLINPACKAGE.utility.Json
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.struct.Struct

internal const val WITHOUT = "this SDK does not have the indirect plugin active"

private const val UNLINKED = "this SDK declares no slot that a link moves"

private val SENT = arrayOf("content-length", "content-type", "transfer-encoding")

// The most that a call may hold of a file of 64 MB.
private const val LITTLE = 16L shl 20

private val SLOTS = intArrayOf(0, 0)
private val OWN = intArrayOf(0, 0)

/** A case, and what its slot or this SDK must have for it. */
internal class Kase(val name: String, vararg val needs: String, val run: (LinkSite) -> Unit)

private const val BESIDE = "the link to another slot's file, beside this one's, is not taken for it"

private val READS = listOf(
  Kase("each way of reading gives the file, and nothing of the client goes with it", run = ::readEachWay),
  Kase("a file of 64 MB is read in constant memory", run = ::readHuge),
  Kase("a file cut short, one that stalls, and no answer at all", run = ::readBroken),
  Kase("a save that breaks goes on by its link, from the bytes it has", "fs", "resume", run = ::saveOn),
  Kase("one that breaks past the end of its link goes on by another", "fs", "resume", "again",
    run = ::saveByAnother),
  Kase("one whose next link is refused too keeps what it has", "fs", "resume", run = ::saveRefused),
  Kase("the token of a kept part holds no link, and goes on in another client", "fs", "resume",
    run = ::saveByToken),
  Kase("a stream left before its end lets its connection go", "stream", run = ::streamLeft),
  Kase("a redirect is followed with nothing of the client, where hosts let it", run = ::readRedirected),
  Kase("a call given up on ends, wherever it is", run = ::readGivenUp),
  Kase("a call that a hook gives up on sends no request for the file", "again", run = ::readHooked),
  Kase("a call is one run of the pipeline, done after its file", run = ::readStages),
  Kase("a hook that shows its whole call shows nothing that the link states for itself", "again",
    run = ::readShown),
  Kase("a wrapper that adds a header to each request fails every leg", run = ::readTraced),
  Kase("an answer that no file is read from is let go", run = ::readLetGo),
  Kase("an error shows no bytes of an answer, nor a place that it names", run = ::readQuoted),
  Kase("a refusal keeps its status, compressed or without an end", run = ::readCoded),
  Kase("a save is held to the digest that its link states", "fs", "resume", "digest", run = ::saveDigest),
  Kase("a link asked for again goes under another key of the feature", "idempotency", "again",
    run = ::readKeyed),
  Kase("an operation that goes without a key is asked again without one, and a key of the caller's goes " +
    "with one request", "again", run = ::readUnkeyed),
  Kase("a condition goes with the request for a link, and with none for the file", run = ::readConditioned),
  Kase("a link that is missing, or empty, is named by where it should have been", run = ::readMissing),
  Kase("a hook that answers the call itself hands out the link that is used", run = ::readAnswered),
  Kase("a file that went by a link is counted as such, in all and by its operation", "metrics",
    run = ::readCounted),
  Kase("an answer that is a list hands out the link of its first record", "again", run = ::readListed),
  Kase("an action is asked for its link, whatever its entity holds", "again", run = ::readAsked),
  Kase("each header that a link needs can have a place of its own in the answer", run = ::readNamed),
  Kase("a link is found in the answer to each request, in a header too", "again", run = ::readFromHeader),
  Kase("a link relative to a redirected answer is at the place it came from", "again", run = ::readRelative),
  Kase("at the API a link replaces what the client states, and no hosts hold it", run = ::readAtApi),
  Kase("a link states a credential of its own, whose refusal refreshes no token", "secrets",
    run = ::readCredential),
  Kase("a wrapper that builds each request anew leaves the file outside the deadline", "timeout",
    run = ::readAnew),
  Kase("what a wrapper sends once its call is over is as bare", run = ::readLate),
  Kase("of the endpoints of an operation, the one that states the link is asked", "again",
    run = ::readRouted),
  Kase(BESIDE, run = ::beside),
  Kase("files that one client reads at once each go by their own link", "again", run = ::readAtOnce),
  Kase("in test mode a file cut short goes on by its link", "fs", "resume", run = ::mockedCut),
  Kase("in test mode the slot is read by a link to no real host, signed for it", run = ::mockedLink),
  Kase("in test mode a plain call answers the link, its end as the model names it", "again",
    run = ::mockedPlain))

private val WRITES = listOf(
  Kase("each thing that holds a file is sent as it is, with its length", run = ::sendEach),
  Kase("the answer to each request is let go", run = ::sendLetGo),
  Kase("a file of 64 MB is sent in constant memory", run = ::sendHuge),
  Kase("a file that went is held by nothing of its call", run = ::sendForgotten),
  Kase("what is no file, or cannot be sent, is refused before a link is asked for", run = ::sendNone),
  Kase("a link that is refused is asked for again, with what can be sent again", run = ::sendAgain),
  Kase("a source that fails, or is not as long as it says, ends the call", "stream", run = ::sendFailing),
  Kase("a stream that is not read to its end is let go at each end of its call", "stream",
    run = ::sendReleased),
  Kase("a stream given as it is goes from memory, and nothing goes of one given up on", run = ::sendBare),
  Kase("a far end that does not answer, and an answer that is lost, have no status", run = ::sendUnanswered),
  Kase("at the API a file goes with what the client states, and asks for no type", run = ::sendAtApi),
  Kase("the request for a file is tried again only where that stores it once", "retry", run = ::sendRetried),
  Kase("a redirect is followed with the file at the origin of the link alone", run = ::sendRedirected),
  Kase("a link that states form fields takes the file after them, in a form", "form", run = ::sendForm),
  Kase("a call given up on ends, as its file goes and between two reads of it", run = ::sendGivenUp),
  Kase("the operation that ends a write is a call of its own, once the file is there", "end", run = ::sendEnd),
  Kase(BESIDE, run = ::beside),
  Kase("in test mode what is put at a link is kept, and is none to read by", run = ::mockedPut),
  Kase("in test mode a file in a form is kept without the form", "form", run = ::mockedForm))

private val OWNS = listOf(
  Kase("each way of reading gives the file, and a printed link shows nothing", run = ::ownEachWay),
  Kase("each thing that holds a file is sent as the link says, and it answers the link", run = ::ownSent),
  Kase("an empty type or method counts as none", run = ::ownEmpty),
  Kase("its end is a time, or counts from when the link was made", run = ::ownEnd),
  Kase("its URL is the one that a browser reads in the same text", run = ::ownText),
  Kase("its first refusal is final, and its error shows none of it", run = ::ownRefused),
  Kase("a save by it that breaks goes on by the same URL, from the bytes it has", "fs", "resume",
    run = ::ownSaveOn),
  Kase("one at a host that Java's client does not reach is refused, and not shown", run = ::ownUnreached),
  Kase("what the client allows holds it as it holds direct()", run = ::ownAllowed),
  Kase("what the program's own fetch threw is the cause of its error, but for a link", run = ::ownThrown),
  Kase("at the API it carries what direct() sends, the credential of a provider too", "secrets",
    run = ::ownProvided),
  Kase("in test mode what is put at a URL is read there, and is in no slot", run = ::ownMocked),
  Kase("the token of a kept part names the link, and goes on by one signed anew", "fs", "resume",
    run = ::ownToken),
  Kase("the token that its error carries goes on in another client", "fs", "resume", run = ::ownErrorToken))

internal fun lackingPlugin(): String? = if (suite.has("indirect")) null else WITHOUT

private fun lackingSlot(): String? = lackingPlugin()
  ?: if (LinkSupport.linkSlots(listOf()).isEmpty()) UNLINKED else null

// Whether this SDK, or a slot, has what a case needs: a plugin, a feature, a form, an
// operation that ends the write, or a link that can be asked for again.
internal fun fits(ref: LinkSlot?, kase: Kase): Boolean = kase.needs.all { need ->
  when (need) {
    "form" -> suite.utility().codec["multipart"] != null
    "end" -> ref!!.complete != null
    "again" -> "record" != ref!!.kind
    else -> suite.has(need) || featured(need)
  }
}

private fun of(ref: LinkSlot, name: String, more: Map<String, Any?>?, run: (LinkSite) -> Unit) =
  BinaryTest.Case("$ref ${ref.way}: $name") { LinkSite.on(ref, more, run) }

// The first slot of each kind takes every case, and each other the link of its own model.
private fun slotCases(): List<BinaryTest.Case> {
  val out = mutableListOf<BinaryTest.Case>()
  val ran = mutableSetOf<String>()
  for (ref in LinkSupport.linkSlots(listOf())) {
    val reads = "read" == ref.way
    if (LinkSupport.directOps(ref).isNotEmpty()) {
      if (!reads) {
        out.add(of(ref, "a file without a type has that of its own operation", mapOf("media" to "audio/other"),
          ::ownType))
        out.add(of(ref, "its own operation takes a file up to the limit of the slot", mapOf(), ::byLimit))
      }
      continue
    }
    out.add(of(ref, "its file goes by the link that the model states", null, ::byTheModel))
    if (!ran.add(ref.way + ref.kind)) continue
    for (one in if (reads) READS else WRITES) {
      if (fits(ref, one)) {
        out.add(of(ref, one.name, (if ("form" in one.needs) mapOf("fields" to "link.fields") else mapOf()) +
          (if ("end" in one.needs) mapOf("complete" to ref.complete) else mapOf()), one.run))
      }
    }
  }
  return out
}

// What a block ran, or why it was left out.
internal fun told(block: String, tally: IntArray, why: String?) {
  if (why != null) println("binary: $block skipped, $why")
  println("binary: $block ran ${tally[0]} case(s), ${tally[1]} failed")
}

@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class LinkTest {

  @TestFactory
  fun aFileGoesByTheLinkOfItsSlot(): Stream<DynamicTest> {
    val lacking = lackingSlot()
    assumeTrue(lacking == null, lacking)
    return suite.harden.counted(slotCases(), SLOTS)
  }

  @TestFactory
  fun aFileGoesByALinkThatNoOperationHandedOut(): Stream<DynamicTest> {
    val lacking = lackingPlugin()
    assumeTrue(lacking == null, lacking)
    return suite.harden.counted(OWNS.filter { fits(null, it) }.map { one ->
      BinaryTest.Case(one.name) { LinkSite.on(null, null, one.run) }
    }, OWN)
  }

  // The methods of a slot that a link moves, where this SDK cannot use one.
  @TestFactory
  fun aLinkThatThisSdkCannotUse(): List<DynamicTest> = listOf(DynamicTest.dynamicTest("the feature off") {
    unusable(false)
  }) + (if (suite.has("indirect")) listOf() else listOf(
    DynamicTest.dynamicTest("the feature on, without its plugin") { unusable(true) }))

  @AfterAll
  fun report() {
    told("indirect", SLOTS, lackingSlot())
    told("link", OWN, lackingPlugin())
    suite.removeTmpdirs()
  }
}

internal fun refused(code: String, run: () -> Unit): SdkError {
  val err = suite.refused(run)
  assertEquals(code, err.code, err.message)
  return err
}

private fun num(said: Any?): Int = (said as Number).toInt()

internal fun whole(): String = sum(file())

private fun huge(): String = sum(LinkFar.pieces(HUGE.toLong()))

internal fun sumAt(path: Path): String = sum(Files.newInputStream(path))

// What holds the whole of a file of 64 MB fails here.
internal fun assertLittle(what: String, run: () -> Unit) {
  val held = heldBy(run)
  assertTrue(held < LITTLE, "$what held $held")
}

internal fun onProgress(seen: (Map<String, Any?>) -> Unit): Map<String, Any?> = mapOf("progress" to seen)

// The file by each way of reading that this SDK has.
private fun byEach(h: Moves, dir: Path): List<String> {
  val got = mutableListOf(sum(h.bytes()))
  if (suite.has("stream")) {
    val into = ByteArrayOutputStream()
    h.pipe(into)
    got.add(sum(into.toByteArray()))
    got.add(sum(h.stream()))
    got.add(sum(h.call("open") as InputStream))
  }
  if (suite.has("fs")) {
    h.save(dir.resolve("own.bin"))
    h.saveInto(dir)
    got.add(sumAt(dir.resolve("own.bin")))
    got.add(sumAt(dir.resolve("take.bin")))
  }
  return got
}

private fun reads(h: Moves) = assertEquals(whole(), sum(h.bytes()))

private fun readEachWay(s: LinkSite) {
  val h = s.on(s.client())
  val record = text(h.ent.data())
  val got = byEach(h, s.dir)
  assertEquals(List(s.took().size) { whole() }, got)
  for (req in s.took()) {
    bare(req)
    assertEquals("identity", req.headers["accept-encoding"])
  }
  // The answer to a plain load is the entity's record.
  assertEquals("load" == s.ref.kind, record != text(h.ent.data()))
  assertEquals(SIZE, num(h.info()!!["size"]))
  assertEquals("take.bin", h.info()!!["name"])
  reads(s.plan().on(s.client(mapOf("identity" to false))))
  assertNull(s.took()[0].headers["accept-encoding"])
}

private fun readHuge(s: LinkSite) {
  s.far(0, HUGE_FILE)
  val h = s.on(s.client())
  val got = mutableListOf<String>()
  if (suite.has("stream")) assertLittle("stream()") { got.add(sum(h.stream())) }
  if (suite.has("fs")) {
    val path = s.dir.resolve("huge.bin")
    assertLittle("save()") { h.save(path) }
    got.add(sumAt(path))
    Files.delete(path)
  }
  assertEquals(List(got.size) { huge() }, got)
}

private fun readBroken(s: LinkSite) {
  val client = s.client(mapOf("connect" to 500, "idle" to 500))
  s.far(0, CUT)
  val h = s.on(client)
  refused("binary_truncated") { h.bytes() }
  for (kind in listOf("idle", "connect")) {
    s.plan().far(0, if ("idle" == kind) STALL else WAIT)
    val err = refused("timeout") { h.bytes() }
    assertEquals(kind, member(err.timeout, "kind"))
    assertEquals(if ("idle" == kind) 200 else -1, err.status)
    assertEquals(listOf(s.asks(), 1), s.counts())
    assertTrue(s.far.letGo(1), kind)
  }
  s.states = mapOf("url" to "http://127.0.0.1:1/files/take")
  val none = s.plan().on(client)
  assertEquals(-1, suite.refused { none.bytes() }.status)
}

// Saves the slot's file by a client of its own, and gives what its progress said last.
private fun save(s: LinkSite, binary: Map<String, Any?> = mapOf(), opts: Map<String, Any?>? = null):
  Map<String, Any?> {
  val seen = mutableListOf<Map<String, Any?>>()
  s.on(s.client(binary)).save(s.dir.resolve("own.bin"), opts, onProgress { seen.add(it) })
  return seen.last()
}

// What a save that is cut short asks for, the links that it uses in their order, and the
// attempt that its last progress names.
private fun saves(s: LinkSite, asked: Int, sigs: String, attempt: Int) {
  val last = save(s)
  val path = s.dir.resolve("own.bin")
  assertEquals(whole(), sumAt(path))
  Files.delete(path)
  assertEquals("$asked $sigs", "${s.asked().size} ${s.sigs()}")
  assertEquals(attempt, num(last["attempt"]))
  assertEquals(SIZE, num(last["count"]))
  assertFalse("part" in last)
}

// What a save did that went on from a kept part of 1,000 bytes.
private fun wentOn(s: LinkSite) {
  assertEquals(whole(), sumAt(s.dir.resolve("own.bin")))
  assertEquals(listOf("bytes=1000-69999"), s.took().map { it.headers["range"] })
}

private fun saveOn(s: LinkSite) {
  saves(s, s.asks(), "1", 1)
  s.plan().far(1, CUT)
  saves(s, s.asks(), "1,1", 2)
  goesOn(s.took()[1])
  if (0 == s.asks()) {
    // What may not be asked for twice is not, however near the end of its link is.
    s.states = mapOf("expires" to 1)
    s.plan().far(1, CUT)
    saves(s, 0, "1,1", 2)
  }
}

private fun goesOn(next: LinkFar.Req) {
  bare(next, "if-range", "range")
  assertEquals("bytes=1000-69999", next.headers["range"])
  assertEquals(ETAG, next.headers["if-range"])
}

private fun saveByAnother(s: LinkSite) {
  // A lifetime counts from the answer: the first is over once it is used.
  s.states = mapOf("expires" to 1)
  s.far(1, CUT)
  saves(s, 2, "1,2", 2)
  s.states = mapOf()
  s.plan().far(1, CUT).far(2, say(403))
  saves(s, 2, "1,1,2", 3)
}

private fun saveRefused(s: LinkSite) {
  s.far(0, say(403)).far(1, CUT)
  val err = refused("binary_link_expired") { save(s, mapOf(), mapOf("keepPartial" to true)) }
  assertEquals(403, err.status)
  assertEquals(listOf(2 * s.asks(), 2 + s.asks()), s.counts())
  assertEquals(1000, num(member(err.resume, "offset")))
  assertEquals(1, suite.listing(s.dir).count { it.endsWith(".part") })
}

private fun saveByToken(s: LinkSite) {
  s.far(0, CUT)
  val err = refused("binary_truncated") { save(s, mapOf("attempts" to 1), mapOf("keepPartial" to true)) }
  val shown = text(err.resume)
  assertFalse("sig" in shown || "http" in shown, shown)
  val token = merged(Json.parseOrNull(shown))
  assertFalse(null in token.values, shown)
  val path = s.dir.resolve("own.bin")
  val h = s.plan().on(s.client())
  refused("binary_resume_invalid") { h.save(path, mapOf("resume" to token + ("url" to s.url))) }
  assertEquals(listOf(0, 0), s.counts())
  h.save(path, mapOf("resume" to token))
  wentOn(s)
  FarSite.spoils(token) { h.save(path, mapOf("resume" to it)) }
}

private fun streamLeft(s: LinkSite) {
  s.far(0, STALL)
  val h = s.on(s.client())
  suite.call(h.stream(), "cancel", arrayOf())
  h.stream().use { assertEquals(file()[0], it.read().toByte()) }
  assertTrue(s.far.letGo(2), "a connection is held")
}

private fun readRedirected(s: LinkSite) {
  s.states = mapOf("headers" to mapOf("Authorization" to "Link b5Xq2Rt9Lm4w"))
  s.far(1, say(302, "location" to s.far.api + "/files/back"))
  val h = s.on(s.client())
  reads(h)
  bare(s.took()[0], "authorization")
  assertEquals("/files/back", s.took()[1].url)
  bare(s.took()[1])
  val other = s.far.far.replace("127.0.0.1", "0.0.0.0")
  s.plan().far(0, say(302, "location" to "$other/files/next"))
  refused("binary_redirect_refused") { h.bytes() }
  assertEquals(1, s.took().size)
  // A host can be listed with its port.
  val named = s.far.far.replace("127.0.0.1", "localhost")
  s.plan().far(1, say(302, "location" to "$named/files/next"))
  reads(s.on(s.client(mapOf("hosts" to listOf(s.far.far.drop(7), named.drop(7))))))
}

private fun readGivenUp(s: LinkSite) {
  val h = s.on(s.client())
  s.plan().far(0, s.soon(STALL))
  refused("request_aborted") { h.bytes(s.ctrl()) }
  assertTrue(s.far.letGo(1), "a file's connection is held")
  for (by in listOf(h, s.on(s.client(mapOf("idle" to 0))))) {
    s.plan().far(0, s.soon(say(202, "retry-after" to "15")))
    refused("request_aborted") { by.bytes(s.ctrl()) }
    assertEquals(1, s.took().size)
  }
  if (0 < s.asks()) {
    s.plan().api(0, s.signalled(WAIT))
    refused("request_aborted") { h.bytes(s.ctrl()) }
    assertEquals(listOf(1, 0), s.counts())
    assertTrue(s.far.letGo(1), "the API's connection is held")
  }
}

private fun readHooked(s: LinkSite) {
  val h = s.on(hooked(s.client()) { stage, _ -> if ("PreResponse" == stage) s.giveUp() })
  refused("request_aborted") { h.bytes(s.ctrl()) }
  assertEquals(listOf(1, 0), s.counts())
}

private fun readStages(s: LinkSite) {
  val stages = mutableListOf<String>()
  val h = s.on(hooked(s.client()) { stage, _ -> stages.add(stage + " " + s.took().size) })
  stages.clear()
  h.bytes()
  assertEquals(listOf("PrePoint 0", "PreSpec 0", "PreRequest 0", "PreResponse 0", "PreResult 1", "PreDone 1"),
    stages)
}

private fun readShown(s: LinkSite) {
  val shown = mutableListOf<String>()
  s.states = mapOf("headers" to mapOf("X-Ref" to "ref-k3Vt8QpL", "x-none" to null))
  val h = s.on(hooked(s.client()) { stage, ctx -> shown.add(stage + text(ctx.utility!!.clean(ctx, ctx))) })
  shown.clear()
  reads(h)
  assertEquals(6, shown.size)
  assertEquals(listOf<String>(), shown.filter { "k3Vt8QpL" in it })
  bare(s.took()[0], "x-ref")
}

private fun readTraced(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  wrapped(client) { fetch, ctx, url, def ->
    fetch(ctx, url, merged(def, mapOf("headers" to merged(def["headers"], mapOf("x-trace" to "t1")))))
  }
  refused("binary_link_refused") { h.bytes() }

  // Nor does one reach what is no URL, built anew without its mark.
  val other = s.client()
  val by = s.on(other)
  wrapped(other) { fetch, ctx, url, def ->
    val anew = merged(def)
    val far = anew.remove("bare") != null
    fetch(ctx, if (far) "nowhere" else url, anew)
  }
  refused("binary_link_refused") { by.bytes() }
  assertEquals(0, s.took().size)
}

private fun readLetGo(s: LinkSite) {
  val client = s.client()
  s.far(1, say(202, "retry-after" to "0")).far(2, say(403))
  val h = s.on(client)
  val bodies = s.bodies(client)
  if (0 == s.asks()) refused("binary_link_expired") { h.bytes() } else reads(h)
  assertTrue(bodies[0].closed && bodies[1].closed)

  // So is one that comes all the same once the call is given up on.
  val late = s.client()
  val by = s.plan().on(late)
  val left = s.bodies(late)
  givenUpAsItAnswers(s, late)
  refused("request_aborted") { by.bytes(s.ctrl()) }
  assertTrue(left[0].closed)
}

// A transport that knows of no signal, and answers a call that is given up on meanwhile.
private fun givenUpAsItAnswers(s: LinkSite, client: ProjectNameSDK) = wrapped(client) { fetch, ctx, url, def ->
  fetch(ctx, url, def).also { if (url.startsWith(s.far.far)) s.giveUp() }
}

private fun readQuoted(s: LinkSite) {
  s.far(0, says(500, mapOf("content-type" to "application/octet-stream",
    "location" to s.far.far + "/files/other?sig=" + signature(7)), "BYTES of a take"))
  val h = s.on(s.client())
  val err = suite.refused { h.bytes() }
  assertEquals(500, err.status)
  assertFalse("BYTES" in quoted(err) || signature(7) in quoted(err), quoted(err))
}

private fun readCoded(s: LinkSite) {
  val page = HexFormat.of().formatHex(ByteArray(100000).also { Random(7).nextBytes(it) })
  val coded = ByteArrayOutputStream()
  GZIPOutputStream(coded).use { it.write(page.toByteArray()) }
  val headers = mapOf("content-type" to "text/plain", "content-encoding" to "gzip")
  val h = s.on(s.client(mapOf("idle" to 2000)))
  for (answer in listOf<Answer>({ it.reply(503, headers, coded.toByteArray()) }, says(503, headers, page), {
    it.begin(503, mapOf("content-type" to "text/plain"))
    it.send(page.take(1 shl 16).toByteArray())
    it.hold()
  })) {
    s.plan().far(0, answer)
    assertEquals(503, suite.refused { h.bytes() }.status)
  }

  // What ends the reading of such a text ends the text alone.
  val late = s.on(s.client(mapOf("idle" to 1000)))
  s.plan().far(1) {
    it.begin(403, mapOf("content-type" to "application/json"))
    it.send("{\"error\":\"refused\"".toByteArray())
    it.hold()
  }
  if (0 == s.asks()) {
    assertEquals(403, refused("binary_link_expired") { late.bytes() }.status)
  } else {
    reads(late)
    assertEquals(listOf(2, 2), s.counts())
  }
}

private fun saveDigest(s: LinkSite) {
  val file = file()
  for (stated in listOf(file, file.copyOfRange(1, SIZE))) {
    LinkSite.on(s.ref, mapOf("digest" to "link.digest")) { by ->
      by.states = mapOf("digest" to suite.sha("sha-256", stated))
      val path = by.dir.resolve("own.bin")
      by.far(1, CUT)
      holds(path, stated === file) { save(by) }
      assertEquals(2, by.took().size)

      // A part that an earlier call kept counts as well.
      by.plan().far(0, CUT)
      val token = refused("binary_truncated") {
        save(by, mapOf("attempts" to 1), mapOf("keepPartial" to true))
      }.resume
      val h = by.plan().on(by.client())
      holds(path, stated === file) { h.save(path, mapOf("resume" to token)) }
    }
  }
  // What is no digest counts as none, though it is as long as one.
  for (none in listOf("z".repeat(64), "_".repeat(43))) {
    LinkSite.on(s.ref, mapOf("digest" to "link.digest")) { by ->
      by.states = mapOf("digest" to none)
      save(by)
    }
  }
}

private fun holds(path: Path, fits: Boolean, save: () -> Unit) {
  if (!fits) {
    refused("binary_digest_mismatch", save)
    return
  }
  save()
  assertEquals(whole(), sumAt(path))
  Files.delete(path)
}

private fun readKeyed(s: LinkSite) {
  val made = AtomicInteger()
  val keygen = Supplier { "key" + made.incrementAndGet() }
  s.far(1, say(403))
  reads(s.on(s.client(mapOf(), mapOf("idempotency" to mapOf("active" to true, "header" to "X-Once",
    "methods" to listOf(s.ref.point["method"]), "keygen" to keygen)))))
  assertEquals(listOf("key1", "key2"), s.asked().map { it.headers["x-once"] })
}

private fun readUnkeyed(s: LinkSite) {
  s.far(1, say(403))
  reads(s.on(s.client()))
  assertEquals(s.asked()[0].names, s.asked()[1].names)

  val client = s.client()
  val name = BinarySessions.keyHeader(client.getRootCtx())
  val twice = List(2) { s.on(client) }
  s.plan().far(1, say(403)).far(3, say(403))
  for (h in twice) h.bytes(mapOf("headers" to mapOf(name to "mine")))
  val keys = s.asked().map { it.headers[name.lowercase()] }
  assertEquals(4, keys.size)
  assertEquals(listOf<String?>("mine", "mine"), listOf(keys[0], keys[2]))
  assertEquals(3, keys.distinct().size, keys.toString())
}

private fun readConditioned(s: LinkSite) {
  val h = s.on(s.client())
  for ((name, header) in mapOf("ifMatch" to "if-match", "ifNoneMatch" to "if-none-match")) {
    val read = { h.call("bytes", mapOf(name to "\"r1\"")) }
    s.plan()
    if (0 == s.asks()) {
      refused("binary_link_refused") { read() }
      assertEquals(listOf(0, 0), s.counts())
      continue
    }
    read()
    assertEquals("\"r1\"", s.asked()[0].headers[header])
    bare(s.took()[0])
  }
}

private fun readMissing(s: LinkSite) {
  for (none in listOf(null, "")) {
    s.states = mapOf("url" to none)
    val h = s.plan().on(s.client())
    val err = refused("binary_link_missing") { h.bytes() }
    assertTrue((if (0 == s.asks()) "the record that the entity has from " else "the answer to ") in err.message,
      err.message)
    assertEquals(listOf(s.asks(), 0), s.counts())
  }
}

private fun readAnswered(s: LinkSite) {
  var answers = false
  val record = merged(mapOf("id" to "p1"), suite.params(s.ref.point))
  RunnerSupport.place(record, "link.href", s.far.far + "/files/other", true)
  val given = CorpusCase.recorded(s.ref.point, record, mapOf())
  val json = member(given["body"], "json")
  val h = s.on(hooked(s.client()) { stage, ctx ->
    if (answers && "PreRequest" == stage) {
      ctx.spec!!.url = s.far.api + "/"
      ctx.result = Result(linkedMapOf())
      ctx.response = Response(linkedMapOf("status" to 200, "statusText" to "OK", "headers" to given["headers"],
        "body" to text(json), "json" to Supplier { json }))
      ctx.out["request"] = ctx.response
    }
  })
  h.ent.data(merged(h.ent.data(), mapOf("link" to mapOf("href" to s.url, "until" to "2999-01-01T00:00:00Z"))))
  answers = true
  reads(h)
  assertEquals(listOf("/files/other"), s.took().map { it.url })
  assertEquals(0, s.asked().size)
}

private fun readCounted(s: LinkSite) {
  val seen = mutableListOf<Any?>()
  val h = s.on(s.client(mapOf(), mapOf("metrics" to mapOf("active" to true, "sink" to
    Consumer<Any?> { seen.add(it) }))))
  for (i in 1L..2L) {
    h.bytes()
    val went = mapOf("link" to i)
    assertEquals(went, member(member(seen.last(), "total"), "via"))
    assertEquals(listOf(went), merged(member(seen.last(), "ops")).values.mapNotNull { member(it, "via") })
  }
}

private fun readListed(s: LinkSite) {
  val client = s.client()
  var many = 1
  val utility = client.getRootCtx().utility!!
  val transform = utility.transformResponse
  utility.transformResponse = { ctx ->
    val one = transform(ctx)
    ctx.result!!.resdata = MutableList(many) { one }
    ctx.result!!.resdata
  }
  val h = s.on(client)
  reads(h)
  many = 0
  refused("binary_link_missing") { h.bytes() }
}

private fun readAsked(s: LinkSite) {
  val h = s.on(s.client())
  h.ent.data(merged(h.ent.data(), mapOf("link" to mapOf("href" to s.far.far + "/files/take?sig=" + signature(9),
    "until" to "2999-01-01T00:00:00Z"))))
  reads(h)
  assertTrue("load" == s.ref.kind || 1 == s.asked().size)
}

private fun readNamed(s: LinkSite) =
  LinkSite.on(s.ref, mapOf("headers" to mapOf("X-Way" to "link.method"))) { by ->
    by.states = mapOf("method" to "GET")
    reads(by.on(by.client()))
    assertEquals("GET", by.took()[0].headers["x-way"])
  }

private fun readFromHeader(s: LinkSite) = LinkSite.on(s.ref, mapOf("url" to "header:x-link")) { by ->
  by.far(1, say(403))
  reads(by.on(by.client()))
  assertEquals("1,2", by.sigs())
}

private fun readRelative(s: LinkSite) {
  s.states = mapOf("url" to "take?sig=#SIG")
  s.api(1, say(307, "location" to "/moved/to/it")).api(3, s::gives)
  reads(s.on(s.client()))
  assertEquals("/moved/to/take?sig=" + signature(1), s.asked()[2].url)
}

private fun readAtApi(s: LinkSite) {
  s.states = mapOf("url" to s.far.api + "/files/take?sig=#SIG",
    "headers" to mapOf("X-Canary" to "mine", "x-stage" to "mine"))
  reads(s.on(s.client(mapOf("hosts" to listOf("files.example.test")), mapOf(), mapOf("headers" to mapOf(
    "X-Canary" to CANARY, "Cookie" to "sid=$CANARY", "X-Stage" to "client", "Accept" to "audio/x-own")))))
  val sent = s.took()[0]
  assertEquals("sid=$CANARY", sent.headers["cookie"])
  assertEquals("audio/x-own", sent.headers["accept"])
  for (name in listOf("x-canary", "x-stage")) {
    assertEquals("mine", sent.headers[name])
    assertEquals(1, sent.names.count { name == it })
  }
}

internal fun authed(): Boolean =
  RunnerSupport.atHome(suite.sub(suite.config(), "options"))["auth"] != null

private fun readCredential(s: LinkSite) {
  assumeTrue(authed(), "this SDK declares no credential")
  val options = linkedMapOf<String, Any?>("base" to s.far.api, "path" to mapOf("prefix" to "", "suffix" to ""),
    "feature" to (if (featured("retry")) mapOf("retry" to mapOf("active" to false)) else mapOf()) +
      mapOf("binary" to mapOf("active" to true), "secrets" to mapOf("active" to true, "exchange" to
        mapOf("active" to true, "refresh" to "cred-w8Vz4Cs6", "url" to s.far.api + "/token",
          "statuses" to listOf(401, 403)))))
  options.putAll(RunnerSupport.credential(CorpusWire.KEY, CorpusWire.SECRET))
  RunnerSupport.place(options, "auth.active", true)
  val keyed = RunnerSupport.keyed(RunnerSupport.filled(RunnerSupport.translated(options)))
  assumeTrue(keyed != null, RunnerSupport.UNKEYED)
  val client = ProjectNameSDK(keyed)
  val secrets = CorpusWire.OWN
  val theirs = { text: String ->
    listOf(secrets[2], secrets[0], secrets[1]).fold(text) { out, secret -> out.replace(secret, "cred-x9Kd2Lm5") }
  }
  // Where the client's own credential goes, a link's can as well.
  client.direct(linkedMapOf("path" to "/files/take"))
  val sent = s.took()[0]
  val url = theirs(sent.url)
  val headers = sent.headers.mapValues { theirs(it.value) }.filter { it.value != sent.headers[it.key] }
  assertTrue(url != sent.url || headers.isNotEmpty(), "no credential is sent")
  s.states = mapOf("url" to s.far.api + url, "headers" to headers)
  val h = s.plan().far(0, say(401)).on(client)
  refused("binary_link_expired") { h.bytes() }
  assertEquals(listOf(2 * s.asks(), 1 + s.asks()), s.counts())
  for (req in s.took()) {
    assertEquals(url, req.url)
    for ((name, value) in headers) assertEquals(value, req.headers[name])
    for (secret in secrets) assertFalse(secret in req.headers.toString(), "its own credential")
  }
}

private fun readAnew(s: LinkSite) {
  val client = wrapped(s.client(mapOf(), mapOf("timeout" to mapOf("active" to true, "ms" to 600)))) {
      fetch, ctx, url, def ->
    fetch(ctx, url, merged(def).also { it.remove("transfer") })
  }
  for (at in listOf(s.far.far, s.far.api)) {
    s.states = mapOf("url" to "$at/files/take?sig=#SIG")
    reads(s.plan().far(0, after(1000, s::gives)).on(client))
  }
}

private fun readLate(s: LinkSite) {
  val late = mutableListOf<() -> Any?>()
  val client = wrapped(s.client()) { fetch, ctx, url, def ->
    if (!url.startsWith(s.far.far)) fetch(ctx, url, def)
    else {
      late.add { fetch(ctx, url, def) }
      throw IllegalStateException("given up")
    }
  }
  val h = s.on(client)
  suite.refused { h.bytes() }
  release(late[0]())
  assertEquals(1, s.took().size)
  bare(s.took()[0])
}

@Suppress("UNCHECKED_CAST")
private fun beside(s: LinkSite) {
  val own = s.fact()
  (s.ref.point as MutableMap<String, Any?>)["links"] =
    listOf(merged(own, mapOf("slot" to "another", "url" to "id")), own)
  val h = s.on(s.client())
  if ("read" == s.ref.way) h.bytes() else h.put(file())
  assertEquals(1, s.took().size)
}

@Suppress("UNCHECKED_CAST")
private fun readRouted(s: LinkSite) {
  val op = member(member(suite.sub(suite.config(), "entity")[s.ref.entity], "op"), s.ref.op)
    as MutableMap<String, Any?>
  val points = op.put("points", listOf(s.ref.point - "links", s.ref.point))
  try {
    reads(s.on(s.client()))
  } finally {
    op["points"] = points
  }
}

private fun readAtOnce(s: LinkSite) {
  val client = s.client()
  val calls = List(8) { s.on(client) }.map { h -> { sum(h.bytes()) } }
  assertEquals(List(8) { whole() }, FarSite.atOnce(calls))
  assertEquals(8, s.took().distinctBy { it.url }.size)
  s.took().forEach { bare(it) }
}

private fun mockedCut(s: LinkSite) {
  val path = s.dir.resolve("own.bin")
  s.on(s.offline(mapOf("body" to mapOf("cut" to mapOf("after" to 1000))))).save(path)
  assertEquals(whole(), sumAt(path))
}

private fun mockedLink(s: LinkSite) {
  val client = s.offline()
  val h = s.on(client)
  reads(h)
  val link = h.link("read")
  val url = link["url"].toString()
  assertTrue(".invalid/" in url, url)
  assertEquals("GET", link["method"])
  assertTrue(Instant.now().isBefore(Instant.parse(link["expires"].toString())))
  reads(Moves(null, client.binary.link(url)))
  for (other in listOf(url.replace("/p1/", "/p2/"), url.replace("expires=", "expires=9"))) {
    assertEquals(403, refused("binary_link_expired") { client.binary.link(other).bytes() }.status)
  }
  assertEquals(listOf(0, 0), s.counts())
}

private fun mockedPlain(s: LinkSite) {
  val now = System.currentTimeMillis() / 1000
  val forms = linkedMapOf<String, (Any?) -> Boolean>("link.expires_in" to { num(it) in 1..86400 },
    "link.until" to { now < Instant.parse(it.toString()).epochSecond })
  for (field in list(member(suite.sub(suite.config(), "entity")[s.ref.entity], "fields"))) {
    if (member(field, "type") in listOf("`\$INTEGER`", "`\$NUMBER`")) {
      forms[member(field, "name").toString()] = { num(it) in now + 1 until now + 86400 }
    }
  }
  for ((expires, fits) in forms) {
    LinkSite.on(s.ref, mapOf("url" to "header:x-link", "expires" to expires)) { by ->
      val client = by.offline()
      val end = expires.split(".").fold(LinkSite.record(by.ref, client).data()) { at, name -> member(at, name) }
      assertTrue(fits(end), "$expires is $end")
      reads(by.on(client))
    }
  }
}

private fun sendEach(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  val bodies = mutableListOf<Any?>()
  val seen = mutableListOf<Map<String, Any?>>()
  wrapped(client) { fetch, ctx, url, def ->
    bodies.add(def["body"])
    fetch(ctx, url, def)
  }
  for (one in s.sources(client, file())) {
    s.plan()
    assertSame(h.ent, h.put(one.make(), null, onProgress { seen.add(it) }), one.name)
    val req = s.took()[0]
    assertEquals("PUT " + (if (one.sized) SIZE else null) + " " + whole(),
      req.method + " " + req.headers["content-length"] + " " + req.sum, one.name)
    bare(req, *SENT)
    assertEquals(SIZE, num(h.info()!!["size"]), one.name)
    assertEquals(ETAG, h.info()!!["etag"], one.name)
    assertEquals(200, num(h.info()!!["status"]), one.name)
    assertEquals((if (one.sized) SIZE else null).toString(), seen.last()["total"].toString(), one.name)
    // What is in memory goes to the transport as it is.
    assertEquals(one.name.endsWith("bytes"), bodies.last() is ByteArray, one.name)
  }
  val texts = mutableListOf<Pair<Any, String>>("h\u00e9llo" to "h\u00e9llo", "" to "")
  if (suite.has("stream")) {
    texts.add(client.binary.stream(InputStream.nullInputStream(), mapOf("size" to 0)) to "")
  }
  for ((source, sent) in texts) {
    val want = sent.toByteArray()
    s.plan()
    h.put(source)
    assertEquals(sum(want), s.took()[0].sum)
    assertEquals(listOf(want.size.toString()), s.took().map { it.headers["content-length"] })
  }
}

private fun sendLetGo(s: LinkSite) {
  val client = s.client()
  s.far(1, say(403))
  val h = s.on(client)
  val bodies = s.bodies(client)
  if (0 == s.asks()) refused("binary_link_expired") { h.put(file()) } else h.put(file())
  assertEquals(List(1 + s.asks()) { true }, bodies.map { it.closed })
}

private fun sendHuge(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  val made = linkedMapOf<String, () -> Any>()
  if (suite.has("fs")) {
    val path = s.huge()
    made["a path"] = { client.binary.path(path) }
  }
  if (suite.has("stream")) {
    made["a stream of its size"] = {
      client.binary.stream(LinkFar.pieces(HUGE.toLong()), mapOf("size" to HUGE))
    }
    made["a stream"] = { client.binary.stream(LinkFar.pieces(HUGE.toLong())) }
  }
  for ((name, make) in made) {
    val source = make()
    s.plan()
    assertLittle(name) { h.put(source) }
    assertEquals(huge(), s.took()[0].sum, name)
  }
}

// In a function of its own, whose frame holds the source no longer than it runs.
private fun sent(client: ProjectNameSDK, h: Moves): WeakReference<Any> {
  val source = client.binary.bytes(file())
  h.put(source)
  return WeakReference(source)
}

private fun sendForgotten(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  val held = sent(client, h)
  FarSite.until {
    System.gc()
    held.get() == null
  }
  assertNull(held.get())
}

private fun sendNone(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  for (none in listOf(null, 7, mapOf<String, Any?>())) refused("binary_source_refused") { h.put(none) }
  refused("binary_link_refused") { h.put(file(), mapOf("digest" to "sha-256")) }
  if (suite.has("stream")) {
    val spent = client.binary.stream(ByteArrayInputStream(file()))
    spent.open(client.getRootCtx()).readAllBytes()
    refused("binary_source_spent") { h.put(spent) }
  }
  assertEquals(listOf(0, 0), s.counts())
}

private fun sendAgain(s: LinkSite) {
  val client = s.client()
  for (one in s.sources(client, file())) {
    val seen = mutableListOf<Map<String, Any?>>()
    val h = s.plan().far(1, say(403)).on(client)
    val put = { h.put(one.make(), null, onProgress { seen.add(it) }) }
    if (!one.again || 0 == s.asks()) {
      assertEquals(403, refused("binary_link_expired") { put() }.status, one.name)
      assertEquals(1, s.took().size, one.name)
      continue
    }
    put()
    assertEquals("1,2", s.sigs(), one.name)
    assertEquals(listOf(whole(), whole()), s.took().map { it.sum })
    val last = seen.last()
    assertEquals("2 $SIZE write", "${last["attempt"]} ${last["count"]} ${last["direction"]}", one.name)
  }
}

private class Fault(val why: String, val size: Int?, vararg val pieces: Any)

private fun sendFailing(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  val lost = IOException("take-x9Kd2Lm5")
  for (one in listOf(Fault("failed while it was sent", null, file(), file(), lost),
    Fault("gave 70000 of the 70009", SIZE + 9, file()),
    Fault("gave more than the 70000", SIZE, file(), "more"),
    Fault("gave more than the 0", 0, "more"),
    Fault("failed while it was sent", 0, lost))) {
    s.plan()
    val source = client.binary.stream(Let(*one.pieces), if (one.size == null) mapOf() else mapOf("size" to one.size))
    val err = refused("binary_source_refused") { h.put(source) }
    assertTrue(one.why in err.message, err.message)
    assertEquals(-1, err.status, one.why)
    assertFalse(lost.message!! in quoted(err), one.why)
    // A request that the far end took for a whole one would store a cut file.
    FarSite.until { s.took().all { 0 <= it.size } }
    assertTrue(s.took().none { it.whole || "0" == it.headers["content-length"] }, one.why)
  }
}

private fun sendReleased(s: LinkSite) {
  val piece = ByteArray(1 shl 20)
  val ends = linkedMapOf<String, () -> Unit>("binary_link_refused" to { s.states = mapOf("method" to "GET") },
    "" to { s.far(0, LOSE) }, "request_aborted" to { s.far(0, bite(s.signalled(WAIT))) })
  if (0 < s.asks()) ends["request_status"] = { s.api(0, say(500)) }
  for ((code, plan) in ends) {
    s.states = mapOf()
    s.plan()
    plan()
    val client = s.client()
    val h = s.on(client)
    val stream = Let(*Array<Any>(64) { piece })
    val err = suite.refused { h.put(client.binary.stream(stream), null, s.ctrl()) }
    assertTrue(code.isEmpty() || code == err.code, err.message)
    FarSite.until { stream.closed }
    assertTrue(stream.closed, code)
  }
}

private fun sendBare(s: LinkSite) {
  val h = s.on(s.client())
  h.put(Let(file()), null, s.ctrl())
  assertEquals("$SIZE ${whole()}", s.took()[0].headers["content-length"] + " " + s.took()[0].sum)
  val small = s.on(s.client(mapOf(), mapOf(), mapOf("limit" to mapOf("buffer" to SIZE - 1))))
  val large = Let(file())
  s.plan()
  refused("binary_too_large") { small.put(large) }
  assertEquals(listOf(0, 0), s.counts())
  assertTrue(large.closed)
  var half: Let? = null
  half = Let("take", {
    s.giveUp()
    FarSite.until { half!!.closed }
    "take"
  })
  s.plan()
  refused("request_aborted") { h.put(half, null, s.ctrl()) }
  assertEquals(listOf(0, 0), s.counts())
  FarSite.until { half.closed }
  assertTrue(half.closed)
}

private fun sendAtApi(s: LinkSite) {
  s.states = mapOf("url" to s.far.api + "/files/take?sig=#SIG")
  s.on(s.client()).put(file())
  val sent = s.took()[0]
  assertEquals(whole(), sent.sum)
  assertEquals("sid=$CANARY", sent.headers["cookie"])
  assertNull(sent.headers["accept"])
}

private fun sendUnanswered(s: LinkSite) {
  val client = s.client(mapOf("connect" to 500, "idle" to 500))
  for (one in s.sources(client, file())) {
    for (answer in listOf(WAIT, LOSE)) {
      val h = s.on(client)
      s.plan().far(0, read(answer))
      val err = suite.refused { h.put(one.make()) }
      assertTrue(answer === LOSE || "timeout" == err.code, err.message)
      assertEquals("-1 1", "${err.status} ${s.took().size}", one.name)
    }
  }
}

private fun sendRetried(s: LinkSite) {
  val client = s.client(mapOf(), mapOf("retry" to mapOf("active" to true, "delay" to mapOf("min" to 1, "max" to 2))))
  for (method in listOf("PUT", "POST", "PATCH")) {
    s.states = mapOf("method" to method)
    for (one in s.sources(client, file())) {
      val h = s.plan().on(client)
      s.plan().far(1, say(503))
      val twice = "PUT" == method && one.again
      if (twice) h.put(one.make()) else suite.refused { h.put(one.make()) }
      assertEquals(List(if (twice) 2 else 1) { whole() }, s.took().map { it.sum }, "$method ${one.name}")
    }
  }
}

private class Hop(val status: Int, val to: String, val method: String, val followed: Boolean)

private fun sendRedirected(s: LinkSite) {
  val client = s.client()
  for (hop in listOf(Hop(307, "/files/next", "PUT", true), Hop(308, "/files/next", "POST", true),
    Hop(302, "/files/next", "POST", false), Hop(301, "/files/next", "POST", false),
    Hop(307, s.far.api + "/files/back", "PUT", false))) {
    s.states = mapOf("method" to hop.method)
    val h = s.plan().on(client)
    s.plan().far(1, say(hop.status, "location" to hop.to))
    if (!hop.followed) {
      refused("binary_redirect_refused") { h.put(file()) }
      assertEquals(1, s.took().size, "${hop.status} ${hop.to}")
      continue
    }
    h.put(file())
    assertEquals(List(2) { hop.method + " " + whole() }, s.took().map { it.method + " " + it.sum })
    bare(s.took()[1], *SENT)
  }
}

// The name, the content and the type of each part of a form.
private fun form(req: LinkFar.Req): List<Triple<String, String, String>> {
  val mark = "--" + req.headers["content-type"]!!.substringAfter("boundary=").replace("\"", "")
  return req.text().split(mark).drop(1).dropLast(1).map {
    Triple(it.substringAfter(" name=\"").substringBefore('"'), it.substringAfter("\r\n\r\n").dropLast(2),
      it.substringBefore("\r\n\r\n").substringAfter("Content-Type: ", ""))
  }
}

private fun sendForm(s: LinkSite) {
  val client = s.client()
  s.states = mapOf("fields" to mapOf("key" to "take/1", "none" to null, "policy" to "cG9saWN5", "size" to 7))
  for (one in s.sources(client, file())) {
    val seen = mutableListOf<Map<String, Any?>>()
    val h = s.plan().on(client)
    h.put(one.make(), null, onProgress { seen.add(it) })
    val req = s.took()[0]
    bare(req, *SENT)
    assertEquals("POST " + (if (one.sized) req.size else null), req.method + " " + req.headers["content-length"],
      one.name)
    val form = form(req)
    assertEquals(listOf("key" to "take/1", "policy" to "cG9saWN5", "size" to "7"),
      form.take(3).map { it.first to it.second })
    assertEquals("file", form[3].first)
    assertEquals(whole(), sum(form[3].second.toByteArray(Charsets.ISO_8859_1)))
    assertEquals(SIZE, num(seen.last()["count"]), one.name)
    assertEquals(SIZE, num(h.info()!!["size"]), one.name)
  }
  LinkSite.on(s.ref, mapOf("fields" to "link.fields", "media" to "audio/x-slot")) { by ->
    by.states = mapOf("fields" to mapOf("key" to "take/1"))
    val typed = by.client()
    val h = by.on(typed)
    h.put(file())
    h.put(typed.binary.bytes(file(), mapOf("type" to "audio/x-take")))
    assertEquals(listOf("audio/x-slot", "audio/x-take"), by.took().map { form(it)[1].third })
    typed.getRootCtx().utility!!.codec = linkedMapOf()
    refused("body_codec_missing") { h.put(file()) }
    assertEquals(2, by.took().size)

    // Fields of which none has a value make no form.
    by.states = mapOf("fields" to mapOf("none" to null))
    by.on(by.client()).put(file())
    assertEquals(listOf("PUT" to whole()), by.took().map { it.method to it.sum })
  }
}

private fun sendGivenUp(s: LinkSite) {
  val client = s.client()
  val h = s.on(client)
  s.plan().far(0, s.signalled(WAIT))
  refused("request_aborted") { h.put(file(), null, s.ctrl()) }
  assertEquals(listOf(s.asks(), 1), s.counts())
  assertTrue(s.far.letGo(1), "its connection is held")
  s.plan().giveUp()
  refused("request_aborted") { h.put(file(), null, s.ctrl()) }
  assertEquals(listOf(0, 0), s.counts())
  if (suite.has("stream")) {
    // A source that fails because it is given up on is no failure of its own. Java's client
    // can hold a request back until its source has given a second piece, so it may be counted
    // with the next one.
    var sent = 0
    for (last in listOf<Any>("take", IOException("take"))) {
      s.plan()
      val gives = {
        s.giveUp()
        last
      }
      refused("request_aborted") { h.put(client.binary.stream(Let("take", gives, "take")), null, s.ctrl()) }
      sent += s.counts()[1]
    }
    assertTrue(sent < 3, "one of them was sent again")
  }
  val late = s.client()
  val by = s.plan().on(late)
  givenUpAsItAnswers(s, late)
  refused("request_aborted") { by.put(file(), null, s.ctrl()) }
  // A request of the streams above can be this late.
  assertEquals(1, s.took().count { whole() == it.sum })
}

private fun sendEnd(s: LinkSite) {
  val stages = mutableListOf<String>()
  val client = hooked(s.client()) { stage, _ ->
    if (stage in listOf("PrePoint", "PreDone")) stages.add(stage + " " + s.took().size)
  }
  val h = s.on(client)
  stages.clear()
  assertSame(h.ent, h.put(file(), null, mapOf("headers" to mapOf("x-call" to "c1"))))
  assertEquals(listOf("PrePoint 0", "PreDone 1", "PrePoint 1", "PreDone 1"), stages)
  assertEquals("c1", s.asked()[s.asks()].headers["x-call"])

  // Given up on as it is asked for, the file is there and the call is not done.
  val late = s.on(client)
  s.plan().api(1 + s.asks(), s.signalled(WAIT))
  refused("request_aborted") { late.put(file(), null, s.ctrl()) }
  assertEquals(1, s.took().size)
}

private fun mockedPut(s: LinkSite) {
  val client = s.offline()
  val h = s.on(client)
  h.put("another take")
  assertEquals(12, num(s.slot(client)["size"]))
  val by = Moves(null, client.binary.link(h.link("write")["url"]))
  assertSame(by.handle, by.put("one more"))
  assertEquals(8, num(s.slot(client)["size"]))
  refused("binary_link_expired") { by.bytes() }
}

private fun mockedForm(s: LinkSite) {
  val client = s.offline()
  val h = s.on(client)
  val link = h.link("write")
  assertEquals("POST", link["method"])
  assertNotNull(member(link["fields"], "key"))
  h.put(client.binary.bytes("another take", mapOf("type" to "audio/x-take")))
  assertEquals("12 audio/x-take", "${s.slot(client)["size"]} ${s.slot(client)["type"]}")
  val by = Moves(null, client.binary.link(link["url"],
    mapOf("headers" to mapOf("content-type" to "multipart/form-data; boundary=x"))))
  assertEquals(400, suite.refused { by.put("--x--") }.status)
}

// Each slot by the links that the model itself states.
private fun byTheModel(s: LinkSite) {
  val h = s.on(s.client())
  if ("read" == s.ref.way) reads(h)
  else {
    h.put(file())
    assertTrue(String(file(), Charsets.ISO_8859_1) in s.took()[0].text(), "its file is not sent")
  }
  assertEquals(listOf(s.asks() + (if (s.ref.complete == null) 0 else 1), 1), s.counts())
  val stated = listOf(member(s.fact(), "headers"), member(member(s.fact(), "send"), "headers"))
    .flatMap { merged(it).keys }.map { it.lowercase() }
  bare(s.took()[0], *SENT, *stated.toTypedArray())
}

private fun ownType(s: LinkSite) {
  val client = s.client()
  val media = suite.points(s.ref.entity, LinkSupport.directOps(s.ref)[0])
    .firstOrNull { s.ref.slot == suite.slotName(it) }?.let { suite.sub(it, "body")["media"]?.toString() }
  Moves(null, LinkSupport.handle(client, s.on(client).ent, s.ref, listOf("write"), null, 1)).put(file())
  assertEquals(if (media == null || "*" in media) "audio/other" else media, s.took()[0].headers["content-type"])
}

// The operation that a write goes by: the slot's own up to its limit, where it has one.
private fun byLimit(s: LinkSite) {
  val client = s.client()
  val whole = String(file(), Charsets.ISO_8859_1)
  for (most in listOf("any", SIZE, SIZE - 1)) {
    for (one in s.sources(client, file())) {
      val h = s.on(client)
      val by = Moves(null, LinkSupport.handle(client, h.ent, s.ref, listOf("write"), "tus", most))
      s.plan()
      by.put(one.make(), mapOf("size" to SIZE))
      assertEquals(SIZE - 1 != most, whole in s.asked()[0].text(), "${one.name} of at most $most")
    }
  }
}

private fun ownEachWay(s: LinkSite) {
  val by = s.own(s.client(), "headers" to mapOf("X-Ref" to "r1"))
  assertNull(by.info())
  assertNull(by.token())
  val got = byEach(by, s.dir)
  assertEquals(List(s.took().size) { whole() }, got)
  s.took().forEach { bare(it, "x-ref") }
  val shown = by.handle.toString() + Struct.jsonify(linkedMapOf("link" to by.handle), null)
  assertFalse(CorpusWire.STEM in shown || "127.0.0.1" in shown, shown)
  assertEquals(SIZE, num(by.info()!!["size"]))
  assertEquals("take.bin", by.info()!!["name"])
}

private fun ownSent(s: LinkSite) {
  val client = s.client()
  for (one in s.sources(client, file())) {
    s.plan()
    val by = s.own(client, "method" to "post", "type" to "audio/wav")
    assertSame(by.handle, by.put(one.make()), one.name)
    val req = s.took()[0]
    assertEquals("POST " + (if (one.sized) SIZE else null) + " " + whole(),
      req.method + " " + req.headers["content-length"] + " " + req.sum, one.name)
    assertEquals(if ("typed bytes" == one.name) "audio/x-take" else "audio/wav", req.headers["content-type"])
    bare(req, *SENT)
    assertEquals(SIZE, num(by.info()!!["size"]), one.name)
    assertEquals(ETAG, by.info()!!["etag"], one.name)
  }
}

private fun ownEmpty(s: LinkSite) {
  val by = s.own(s.client(), "type" to "", "method" to "")
  reads(by)
  by.put(file())
  val put = s.took()[1]
  assertEquals("PUT application/octet-stream", put.method + " " + put.headers["content-type"])
}

private fun ownEnd(s: LinkSite) {
  val day = { at: Instant -> at.toString().take(10) }
  val forms = listOf<(Instant) -> Any>({ it }, { Date.from(it) }, { it.atZone(ZoneId.of("Asia/Tokyo")) },
    { it.epochSecond }, { it.epochSecond.toDouble() }, { it.toEpochMilli() }, { it.toString() }, day)
  val now = Instant.now()
  for (form in forms) {
    // A date alone says no more than its day.
    val far = if (form === day) 200000L else 3600L
    reads(s.own(s.client(), "expires" to form(now.plusSeconds(far))))
    refused("binary_link_expired") { s.own(s.client(), "expires" to form(now.minusSeconds(far))).bytes() }
  }
  reads(s.own(s.client(), "expires" to 3600))
  assertEquals(1 + forms.size, s.took().size)
}

private fun ownText(s: LinkSite) {
  val client = s.offline()
  for ((text, url) in mapOf("HTTPS://Files.example.test:443/a b/\u00e9\\take?sig='\"\u00e9" to
    "https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9",
    "https://files.example.test?sig=1" to "https://files.example.test/?sig=1",
    "https://files.example.test/a/./b/../c/.." to "https://files.example.test/a/",
    "https://files.example.test/%4z%z4%" to "https://files.example.test/%254z%25z4%25")) {
    client.binary.link(text).put("take")
    assertEquals("take", String(client.binary.link(url).bytes()), text)
  }
  assertEquals(404,
    suite.refused { client.binary.link("https://files.example.test:80/?sig=1").bytes() }.status)
  val err = refused("binary_link_refused") { client.binary.link("https://files.example.test:65536/?sig=1").bytes() }
  assertTrue("it is not a URL" in err.message, err.message)
}

private fun ownRefused(s: LinkSite) {
  s.far(0, says(403, mapOf("content-type" to "text/plain"), "gone: " + s.url))
  val client = s.client()
  val err = refused("binary_link_expired") { s.own(client).bytes() }
  assertEquals(1, s.took().size)
  assertTrue("gone: " in err.message, err.message)
  val kept = client.features.joinToString("\n") { text(it) }
  assertFalse(CorpusWire.STEM in quoted(err) + kept, quoted(err) + kept)
}

private fun ownSaveOn(s: LinkSite) {
  val path = s.dir.resolve("own.bin")
  s.far(1, CUT)
  s.own(s.client()).save(path)
  assertEquals(whole(), sumAt(path))
  assertEquals(s.took()[0].url, s.took()[1].url)
  goesOn(s.took()[1])
}

private fun ownUnreached(s: LinkSite) {
  val client = s.client()
  for (host in listOf("my_bucket.storage.example", "b%C3%BCcher.example", "b\u00fccher.example")) {
    for (way in listOf("read", "write")) {
      val err = refused("binary_link_refused") {
        val by = Moves(null, client.binary.link("https://$host/take?sig=" + signature(1)))
        if ("read" == way) by.bytes() else by.put("take")
      }
      assertTrue("Java's HTTP client does not reach" in err.message, err.message)
      assertFalse(host in quoted(err) || CorpusWire.STEM in quoted(err), quoted(err))
    }
  }
}

private fun ownAllowed(s: LinkSite) {
  for (allow in listOf(mapOf("op" to listOf("load")), mapOf("method" to listOf("PUT")))) {
    val client = s.client(mapOf(), mapOf(), mapOf("allow" to allow))
    val raw = client.direct(linkedMapOf("path" to "/thing"))["err"] as SdkError
    val err = suite.refused { s.own(client).bytes() }
    // A method that it does not allow is refused before direct() has a call to name.
    assertEquals(raw.code, err.code)
    assertTrue(err.message.endsWith(raw.message), err.message)
  }
  assertEquals(listOf(0, 0), s.counts())
}

// One that shows nothing that is to be masked: a cause is printed with its error.
private fun ownThrown(s: LinkSite) {
  for (shows in listOf(false, true)) {
    val mine = IllegalStateException(if (shows) "lost " + s.url else "lost")
    val fetch: Fetch = { _, _, _ -> throw mine }
    val client = s.client(mapOf(), mapOf(), mapOf("utility" to mapOf("fetcher" to fetch)))
    val calls = mutableListOf<() -> Any?>({ s.own(client).bytes() }, { s.own(client).put(file()) })
    for ((dialect, plugin) in SESSION_PLUGIN) {
      if (suite.has(plugin)) {
        calls.add {
          client.binary.abort(mapOf("binary\$" to "session", "entity" to "link", "slot" to "", "match" to
            mapOf<String, Any?>(), "dialect" to dialect, "url" to s.url, "size" to SIZE, "offset" to 0))
        }
      }
    }
    for (call in calls) {
      val err = suite.refused { call() }
      assertSame(if (shows) null else mine, err.cause, quoted(err))
      assertFalse(CorpusWire.STEM in quoted(err), quoted(err))
    }
  }
}

private fun ownProvided(s: LinkSite) {
  assumeTrue(authed(), "this SDK declares no credential")
  val ids = RunnerSupport.sets().flatMap { RunnerSupport.setIds(it) }.map { it.replace('.', '_').uppercase() }
  val client = s.client(mapOf(), mapOf("secrets" to mapOf("active" to true, "providers" to listOf(mapOf(
    "kind" to "memory", "name" to "case", "values" to (ids + "APIKEY").associateWith { CorpusWire.KEY })))),
    mapOf("auth" to mapOf("active" to true)))
  client.direct(linkedMapOf("path" to "/files/take"))
  reads(Moves(null, client.binary.link(s.far.api + "/files/take")))
  // A signature is of its one request.
  val signer = member(member(list(suite.config()["schemes"]).firstOrNull(), "hmac"), "header").toString().lowercase()
  val sent = s.took().map { req ->
    val signed = signer in req.headers
    "${req.url} $signed " + (req.headers - listOf(signer, "accept", "accept-encoding")).toSortedMap()
  }
  assertEquals(sent[0], sent[1])
}

private fun ownMocked(s: LinkSite) {
  val client = s.offline()
  val url = "https://files.example.test/take?sig=" + signature(1)
  assertEquals(404, suite.refused { client.binary.link(url).bytes() }.status)
  client.binary.link(url).put(file())
  reads(Moves(null, client.binary.link(url)))
  assertEquals(listOf(0, 0), s.counts())
  assertFalse(url in FarSite.mock(client).slots().toString())
}

private fun ownToken(s: LinkSite) {
  val client = s.client(mapOf("attempts" to 1))
  val path = s.dir.resolve("own.bin")
  s.far(0, CUT)
  val by = s.own(client)
  val err = refused("binary_truncated") { by.save(path, mapOf("keepPartial" to true)) }
  val token = Json.parseOrNull(text(by.token()))
  assertEquals(s.url, member(token, "url"))
  // A token is kept for later, so its URL is a secret from then on.
  val masked = client.getUtility().clean(client.getRootCtx(), s.url)
  assertFalse(CorpusWire.STEM in quoted(err) + masked, quoted(err) + masked)
  s.plan()
  val other = s.client()
  refused("binary_resume_invalid") {
    other.binary.link(s.url.replace("take", "other")).save(path, mapOf("resume" to token))
  }
  other.binary.link(s.url.replace(signature(1), signature(2))).save(path, mapOf("resume" to token))
  wentOn(s)
}

// Its URL is masked there, and only the client that made it has masked it before.
private fun ownErrorToken(s: LinkSite) {
  s.far(0, CUT)
  val path = s.dir.resolve("own.bin")
  val by = s.own(s.client(mapOf("attempts" to 1)))
  val err = refused("binary_truncated") { by.save(path, mapOf("keepPartial" to true)) }
  val token = Json.parseOrNull(text(err.resume))
  val url = member(token, "url").toString()
  assertFalse("null" == url || CorpusWire.STEM in url, url)
  s.plan()
  s.own(s.client()).save(path, mapOf("resume" to token))
  wentOn(s)
}

private fun unusable(active: Boolean) {
  val url = "http://localhost:1/files/take"
  val answer = mapOf("id" to "p1", "url" to url)
  val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
    linkedMapOf("status" to 200, "statusText" to "OK",
      "headers" to linkedMapOf<String, Any?>("content-type" to "application/json"), "body" to text(answer),
      "json" to Supplier<Any?> { merged(answer) })
  }
  val client = ProjectNameSDK(RunnerSupport.atPath(mapOf("base" to "http://api.test",
    "auth" to mapOf("active" to false), "path" to mapOf("prefix" to "", "suffix" to ""),
    "system" to mapOf("fetch" to fetch), "feature" to mapOf("binary" to mapOf("active" to active)))))
  val dir = suite.tmpdir()
  val moves = mutableListOf<() -> Any?>({ client.binary.link(url) })
  for (ref in LinkSupport.linkSlots(listOf())) {
    val h = LinkSite.moves(ref, client)
    moves.add { h.link(ref.way) }
    if (LinkSupport.directOps(ref).isNotEmpty()) continue
    if ("write" == ref.way) {
      moves.add { h.put(file()) }
      continue
    }
    moves.addAll(listOf({ h.bytes() }, { h.stream() }, { h.call("open") }, { h.pipe(ByteArrayOutputStream()) },
      { h.save(dir.resolve("x")) }, { h.saveInto(dir) }))
    // The operation that hands the link out is one as any other.
    assertTrue(url in text(LinkSite.record(ref, client).data()))
  }
  for (move in moves) {
    val err = refused("binary_feature_inactive") { move() }
    assertTrue("indirect plugin" in err.message, err.message)
  }
}
