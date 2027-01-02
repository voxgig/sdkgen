// A file that goes by a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, hooks, threads, and a wrapper of the program's own.
// Run: scala-cli run . --main-class SdkLinkTestMain

import java.io.{ByteArrayInputStream, ByteArrayOutputStream, IOException, InputStream}
import java.lang.ref.WeakReference
import java.nio.charset.StandardCharsets
import java.nio.file.{Files, Path}
import java.time.{Instant, ZoneId}
import java.util.{Date, HexFormat, Locale, Map => JMap, Random}
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.{BiFunction, Consumer, Supplier}
import java.util.zip.GZIPOutputStream

import scala.collection.immutable.ListMap
import scala.collection.mutable.ArrayBuffer
import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, ProjectNameSDK, Response, Result, SdkError}
import SCALAPACKAGE.feature.binary.BinarySessions
import SCALAPACKAGE.utility.{Fetcher, Json}
import SCALAPACKAGE.utility.struct.Struct

// A case, and what its slot or this SDK must have for it.
final class Kase(val name: String, needs: String*)(val run: LinkSite => Unit) {

  def needs(what: String): Boolean = needs.contains(what)

  // Whether it is there: a plugin, a feature, a form, an operation that ends the write, or
  // a link that can be asked for again.
  def fits(ref: LinkSlot): Boolean = needs.forall {
    case "form" => SdkBinaryTestMain.codec("multipart")
    case "end" => ref.complete != null
    case "again" => "record" != ref.kind
    case need => SdkBinaryTestMain.has(need) || CorpusSupport.featured(need)
  }
}

object SdkLinkTestMain {

  import CorpusCase.{list, mapOf, member, merged, quoted, signature, sub, text}
  import CorpusSupport.featured
  import FarSite.{Fetch, Let, Skipped, atOnce, bare, expect, hooked, little, mock, num, onProgress, refused, sumAt, sure,
    until, whole, wrapped}
  import LinkFar.{Answer, CUT, ETAG, HUGE, HUGE_FILE, LOSE, Req, SIZE, STALL, WAIT, after, bite, file, read, say, says, sum}
  import LinkSite.CANARY
  import SdkBinaryTestMain.{entityPoints, has, params, slotName}
  import SdkTestSupport.{B, I, jl, om}

  val WITHOUT = "this SDK does not have the indirect plugin active"

  private val UNLINKED = "this SDK declares no slot that a link moves"

  private val SENT = Seq("content-length", "content-type", "transfer-encoding")

  private val BESIDE = "the link to another slot's file, beside this one's, is not taken for it"

  private val READS = Seq(
    Kase("each way of reading gives the file, and nothing of the client goes with it")(readEachWay),
    Kase("a file of 64 MB is read in constant memory")(readHuge),
    Kase("a file cut short, one that stalls, and no answer at all")(readBroken),
    Kase("a save that breaks goes on by its link, from the bytes it has", "fs", "resume")(saveOn),
    Kase("one that breaks past the end of its link goes on by another", "fs", "resume", "again")(saveByAnother),
    Kase("one whose next link is refused too keeps what it has", "fs", "resume")(saveRefused),
    Kase("the token of a kept part holds no link, and goes on in another client", "fs", "resume")(saveByToken),
    Kase("a stream left before its end lets its connection go", "stream")(streamLeft),
    Kase("a redirect is followed with nothing of the client, where hosts let it")(readRedirected),
    Kase("a call given up on ends, wherever it is")(readGivenUp),
    Kase("a call that a hook gives up on sends no request for the file", "again")(readHooked),
    Kase("a call is one run of the pipeline, done after its file")(readStages),
    Kase("a hook that shows its whole call shows nothing that the link states for itself", "again")(readShown),
    Kase("a wrapper that adds a header to each request fails every leg")(readTraced),
    Kase("an answer that no file is read from is let go")(readLetGo),
    Kase("an error shows no bytes of an answer, nor a place that it names")(readQuoted),
    Kase("a refusal keeps its status, compressed or without an end")(readCoded),
    Kase("a save is held to the digest that its link states", "fs", "resume", "digest")(saveDigest),
    Kase("a link asked for again goes under another key of the feature", "idempotency", "again")(readKeyed),
    Kase("an operation that goes without a key is asked again without one, and a key of the caller's goes with one request",
      "again")(readUnkeyed),
    Kase("a condition goes with the request for a link, and with none for the file")(readConditioned),
    Kase("a link that is missing, or empty, is named by where it should have been")(readMissing),
    Kase("a hook that answers the call itself hands out the link that is used")(readAnswered),
    Kase("a file that went by a link is counted as such, in all and by its operation", "metrics")(readCounted),
    Kase("an answer that is a list hands out the link of its first record", "again")(readListed),
    Kase("an action is asked for its link, whatever its entity holds", "again")(readAsked),
    Kase("each header that a link needs can have a place of its own in the answer")(readNamed),
    Kase("a link is found in the answer to each request, in a header too", "again")(readFromHeader),
    Kase("a link relative to a redirected answer is at the place it came from", "again")(readRelative),
    Kase("at the API a link replaces what the client states, and no hosts hold it")(readAtApi),
    Kase("a link states a credential of its own, whose refusal refreshes no token", "secrets")(readCredential),
    Kase("a wrapper that builds each request anew leaves the file outside the deadline", "timeout")(readAnew),
    Kase("what a wrapper sends once its call is over is as bare")(readLate),
    Kase("of the endpoints of an operation, the one that states the link is asked", "again")(readRouted),
    Kase(BESIDE)(beside),
    Kase("files that one client reads at once each go by their own link", "again")(readAtOnce),
    Kase("in test mode a file cut short goes on by its link", "fs", "resume")(mockedCut),
    Kase("in test mode the slot is read by a link to no real host, signed for it")(mockedLink),
    Kase("in test mode a plain call answers the link, its end as the model names it", "again")(mockedPlain))

  private val WRITES = Seq(
    Kase("each thing that holds a file is sent as it is, with its length")(sendEach),
    Kase("the answer to each request is let go")(sendLetGo),
    Kase("a file of 64 MB is sent in constant memory")(sendHuge),
    Kase("a file that went is held by nothing of its call")(sendForgotten),
    Kase("what is no file, or cannot be sent, is refused before a link is asked for")(sendNone),
    Kase("a link that is refused is asked for again, with what can be sent again")(sendAgain),
    Kase("a source that fails, or is not as long as it says, ends the call", "stream")(sendFailing),
    Kase("a stream that is not read to its end is let go at each end of its call", "stream")(sendReleased),
    Kase("a stream given as it is goes from memory, and nothing goes of one given up on")(sendBare),
    Kase("a far end that does not answer, and an answer that is lost, have no status")(sendUnanswered),
    Kase("at the API a file goes with what the client states, and asks for no type")(sendAtApi),
    Kase("the request for a file is tried again only where that stores it once", "retry")(sendRetried),
    Kase("a redirect is followed with the file at the origin of the link alone")(sendRedirected),
    Kase("a link that states form fields takes the file after them, in a form", "form")(sendForm),
    Kase("a call given up on ends, as its file goes and between two reads of it")(sendGivenUp),
    Kase("the operation that ends a write is a call of its own, once the file is there", "end")(sendEnd),
    Kase(BESIDE)(beside),
    Kase("in test mode what is put at a link is kept, and is none to read by")(mockedPut),
    Kase("in test mode a file in a form is kept without the form", "form")(mockedForm))

  private val OWNS = Seq(
    Kase("each way of reading gives the file, and a printed link shows nothing")(ownEachWay),
    Kase("each thing that holds a file is sent as the link says, and it answers the link")(ownSent),
    Kase("an empty type or method counts as none")(ownEmpty),
    Kase("its end is a time, or counts from when the link was made")(ownEnd),
    Kase("its URL is the one that a browser reads in the same text")(ownText),
    Kase("its first refusal is final, and its error shows none of it")(ownRefused),
    Kase("a save by it that breaks goes on by the same URL, from the bytes it has", "fs", "resume")(ownSaveOn),
    Kase("one at a host that Java's client does not reach is refused, and not shown")(ownUnreached),
    Kase("what the client allows holds it as it holds direct()")(ownAllowed),
    Kase("what the program's own fetch threw is the cause of its error, but for a link")(ownThrown),
    Kase("at the API it carries what direct() sends, the credential of a provider too", "secrets")(ownProvided),
    Kase("in test mode what is put at a URL is read there, and is in no slot")(ownMocked),
    Kase("the token of a kept part names the link, and goes on by one signed anew", "fs", "resume")(ownToken),
    Kase("the token that its error carries goes on in another client", "fs", "resume")(ownErrorToken))

  def lackingPlugin(): String = if (has("indirect")) null else WITHOUT

  private def lackingSlot(): String =
    if (lackingPlugin() != null) lackingPlugin() else if (LinkSupport.linkSlots(Set()).isEmpty) UNLINKED else null

  private def of(ref: LinkSlot, name: String, more: JMap[String, Object])(run: LinkSite => Unit): (String, () => Unit) =
    (ref.toString + " " + ref.way + ": " + name, () => LinkSite.on(ref, more)(run))

  // The first slot of each kind takes every case, and each other the link of its own model.
  private def slotCases(): Seq[(String, () => Unit)] = {
    val slots = LinkSupport.linkSlots(Set())
    val firsts = slots.filter(LinkSupport.directOps(_).isEmpty).distinctBy(ref => (ref.way, ref.kind))
    slots.flatMap { ref =>
      if (LinkSupport.directOps(ref).nonEmpty) {
        if ("read" == ref.way) Nil
        else Seq(
          of(ref, "a file without a type has that of its own operation", om("media" -> "audio/other"))(ownType),
          of(ref, "its own operation takes a file up to the limit of the slot", om())(byLimit))
      }
      else of(ref, "its file goes by the link that the model states", null)(byTheModel) +:
        (if (!firsts.contains(ref)) Nil else (if ("read" == ref.way) READS else WRITES).filter(_.fits(ref)).map { one =>
          of(ref, one.name, merged(if (one.needs("form")) om("fields" -> "link.fields") else om(),
            if (one.needs("end")) om("complete" -> ref.complete) else om()))(one.run)
        })
    }
  }

  // The methods of a slot that a link moves, where this SDK cannot use one.
  private def unusableCases(): Seq[(String, () => Unit)] =
    ("the feature off", () => unusable(false)) +:
      (if (has("indirect")) Nil else Seq(("the feature on, without its plugin", () => unusable(true))))

  def main(args: Array[String]): Unit = {
    val sound =
      try Seq(FarSite.runBlock("indirect", lackingSlot(), slotCases()),
        FarSite.runBlock("link", lackingPlugin(), OWNS.filter(_.fits(null)).map(one =>
          (one.name, () => LinkSite.on(null)(one.run)))),
        FarSite.runBlock("unusable links", null, unusableCases()))
      finally SdkBinaryTestMain.removeAll()
    if (sound.contains(false)) System.exit(1)
  }

  // The file by each way of reading that this SDK has.
  private def byEach(h: Moves, dir: Path): Seq[String] = {
    val got = ArrayBuffer(sum(h.bytes()))
    if (has("stream")) {
      val into = new ByteArrayOutputStream()
      h.pipe(into)
      got ++= Seq(sum(into.toByteArray), sum(h.stream()), sum(h.open()))
    }
    if (has("fs")) {
      h.save(dir.resolve("own.bin"))
      h.saveInto(dir)
      got ++= Seq(sumAt(dir.resolve("own.bin")), sumAt(dir.resolve("take.bin")))
    }
    got.toSeq
  }

  private def reads(h: Moves): Unit = expect(whole(), sum(h.bytes()))

  private def readEachWay(s: LinkSite): Unit = {
    val h = s.on(s.client())
    val record = text(h.ent.data())
    val got = byEach(h, s.dir)
    expect(s.took().map(_ => whole()), got)
    for (req <- s.took()) {
      bare(req)
      expect("identity", req.headers("accept-encoding"))
    }
    // The answer to a plain load is the entity's record.
    expect("load" == s.ref.kind, record != text(h.ent.data()))
    expect(SIZE, num(h.info().get("size")))
    expect("take.bin", h.info().get("name"))
    reads(s.plan().on(s.client(om("identity" -> B(false)))))
    expect(None, s.took()(0).headers.get("accept-encoding"))
  }

  private def huge(): String = sum(LinkFar.pieces(HUGE.toLong))

  private def readHuge(s: LinkSite): Unit = {
    s.stores(0)(HUGE_FILE)
    val h = s.on(s.client())
    if (has("stream")) {
      var got = ""
      little("stream()") { got = sum(h.stream()) }
      expect(huge(), got)
    }
    if (has("fs")) {
      val path = s.dir.resolve("huge.bin")
      little("save()")(h.save(path))
      expect(huge(), sumAt(path))
      Files.delete(path)
    }
  }

  private def readBroken(s: LinkSite): Unit = {
    val client = s.client(om("connect" -> I(500), "idle" -> I(500)))
    s.stores(0)(CUT)
    val h = s.on(client)
    refused("binary_truncated")(h.bytes())
    for (kind <- Seq("idle", "connect")) {
      s.plan().stores(0)(if ("idle" == kind) STALL else WAIT)
      val err = refused("timeout")(h.bytes())
      expect(kind, member(err.timeout, "kind"))
      expect(if ("idle" == kind) 200 else -1, err.status)
      expect((s.asks(), 1), s.counts())
      sure(s.far.letGo(1), kind)
    }
    s.states = Map("url" -> "http://127.0.0.1:1/files/take")
    val none = s.plan().on(client)
    expect(-1, SdkBinaryTestMain.refused(none.bytes()).status)
  }

  // Saves the slot's file by a client of its own, and gives what its progress said last.
  private def save(s: LinkSite, binary: JMap[String, Object] = om(), opts: JMap[String, Object] = null):
      JMap[String, Object] = {
    var last: JMap[String, Object] = null
    s.on(s.client(binary)).save(s.dir.resolve("own.bin"), opts, onProgress(one => last = one))
    last
  }

  // What a save that is cut short asks for, the links that it uses in their order, and the
  // attempt that its last progress names.
  private def saves(s: LinkSite, asked: Int, sigs: String, attempt: Int): Unit = {
    val last = save(s)
    val path = s.dir.resolve("own.bin")
    expect(whole(), sumAt(path))
    Files.delete(path)
    expect((asked, sigs), (s.asked().size, s.sigs()))
    expect((attempt, SIZE), (num(last.get("attempt")), num(last.get("count"))))
    sure(!last.containsKey("part"), "it names a part")
  }

  // What a save did that went on from a kept part of 1,000 bytes.
  private def wentOn(s: LinkSite): Unit = {
    expect(whole(), sumAt(s.dir.resolve("own.bin")))
    expect(Seq("bytes=1000-69999"), s.took().map(_.headers.getOrElse("range", null)))
  }

  private def saveOn(s: LinkSite): Unit = {
    saves(s, s.asks(), "1", 1)
    s.plan().stores(1)(CUT)
    saves(s, s.asks(), "1,1", 2)
    goesOn(s.took()(1))
    if (0 == s.asks()) {
      // What may not be asked for twice is not, however near the end of its link is.
      s.states = Map("expires" -> I(1))
      s.plan().stores(1)(CUT)
      saves(s, 0, "1,1", 2)
    }
  }

  private def goesOn(next: Req): Unit = {
    bare(next, "if-range", "range")
    expect("bytes=1000-69999", next.headers("range"))
    expect(ETAG, next.headers("if-range"))
  }

  private def saveByAnother(s: LinkSite): Unit = {
    // A lifetime counts from the answer: the first is over once it is used.
    s.states = Map("expires" -> I(1))
    s.stores(1)(CUT)
    saves(s, 2, "1,2", 2)
    s.states = Map.empty
    s.plan().stores(1)(CUT).stores(2)(say(403))
    saves(s, 2, "1,1,2", 3)
  }

  private def saveRefused(s: LinkSite): Unit = {
    s.stores(0)(say(403)).stores(1)(CUT)
    val err = refused("binary_link_expired")(save(s, opts = om("keepPartial" -> B(true))))
    expect(403, err.status)
    expect((2 * s.asks(), 2 + s.asks()), s.counts())
    expect(1000, num(member(err.resume, "offset")))
    expect(1, SdkBinaryTestMain.listing(s.dir).count(_.endsWith(".part")))
  }

  private def saveByToken(s: LinkSite): Unit = {
    s.stores(0)(CUT)
    val err = refused("binary_truncated")(save(s, om("attempts" -> I(1)), om("keepPartial" -> B(true))))
    val shown = text(err.resume)
    sure(!shown.contains("sig") && !shown.contains("http"), shown)
    val token = mapOf(Json.parseOrNull(shown))
    sure(!token.containsValue(null), shown)
    val path = s.dir.resolve("own.bin")
    val h = s.plan().on(s.client())
    refused("binary_resume_invalid")(h.save(path, om("resume" -> merged(token, om("url" -> s.url)))))
    expect((0, 0), s.counts())
    h.save(path, om("resume" -> token))
    wentOn(s)
    FarSite.spoils(token)(one => h.save(path, om("resume" -> one)))
  }

  private def streamLeft(s: LinkSite): Unit = {
    s.stores(0)(STALL)
    val h = s.on(s.client())
    SdkBinaryTestMain.call(h.stream(), "cancel")
    val in = h.stream()
    try expect(file()(0), in.read().toByte) finally in.close()
    sure(s.far.letGo(2), "a connection is held")
  }

  private def readRedirected(s: LinkSite): Unit = {
    s.states = Map("headers" -> om("Authorization" -> "Link b5Xq2Rt9Lm4w"))
    s.stores(1)(say(302, "location" -> (s.far.api + "/files/back")))
    val h = s.on(s.client())
    reads(h)
    bare(s.took()(0), "authorization")
    expect("/files/back", s.took()(1).url)
    bare(s.took()(1))
    val other = s.far.far.replace("127.0.0.1", "0.0.0.0")
    s.plan().stores(0)(say(302, "location" -> (other + "/files/next")))
    refused("binary_redirect_refused")(h.bytes())
    expect(1, s.took().size)
    // A host can be listed with its port.
    val named = s.far.far.replace("127.0.0.1", "localhost")
    s.plan().stores(1)(say(302, "location" -> (named + "/files/next")))
    reads(s.on(s.client(om("hosts" -> jl(s.far.far.drop(7), named.drop(7))))))
  }

  private def readGivenUp(s: LinkSite): Unit = {
    val h = s.on(s.client())
    s.plan().stores(0)(s.soon(STALL))
    refused("request_aborted")(h.bytes(s.ctrl()))
    sure(s.far.letGo(1), "a file's connection is held")
    for (by <- Seq(h, s.on(s.client(om("idle" -> I(0)))))) {
      s.plan().stores(0)(s.soon(say(202, "retry-after" -> "15")))
      refused("request_aborted")(by.bytes(s.ctrl()))
      expect(1, s.took().size)
    }
    if (0 < s.asks()) {
      s.plan().api(0)(s.signalled(WAIT))
      refused("request_aborted")(h.bytes(s.ctrl()))
      expect((1, 0), s.counts())
      sure(s.far.letGo(1), "the API's connection is held")
    }
  }

  private def readHooked(s: LinkSite): Unit = {
    val h = s.on(hooked(s.client())((stage, _) => if ("PreResponse" == stage) s.giveUp()))
    refused("request_aborted")(h.bytes(s.ctrl()))
    expect((1, 0), s.counts())
  }

  private def readStages(s: LinkSite): Unit = {
    val stages = ArrayBuffer[String]()
    val h = s.on(hooked(s.client())((stage, _) => stages += stage + " " + s.took().size))
    stages.clear()
    h.bytes()
    expect("PrePoint 0,PreSpec 0,PreRequest 0,PreResponse 0,PreResult 1,PreDone 1", stages.mkString(","))
  }

  private def readShown(s: LinkSite): Unit = {
    val shown = ArrayBuffer[String]()
    s.states = Map("headers" -> om("X-Ref" -> "ref-k3Vt8QpL", "x-none" -> null))
    val h = s.on(hooked(s.client())((stage, ctx) => shown += stage + text(ctx.utility.clean(ctx, ctx))))
    shown.clear()
    reads(h)
    expect(6, shown.size)
    expect(Nil, shown.filter(_.contains("k3Vt8QpL")).toList)
    bare(s.took()(0), "x-ref")
  }

  private def readTraced(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    wrapped(client) { (fetch, ctx, url, fetchdef) =>
      fetch(ctx, url, merged(fetchdef, om("headers" -> merged(fetchdef.get("headers"), om("x-trace" -> "t1")))))
    }
    refused("binary_link_refused")(h.bytes())

    // Nor does one reach what is no URL, built anew without its mark.
    val other = s.client()
    val by = s.on(other)
    wrapped(other) { (fetch, ctx, url, fetchdef) =>
      val anew = merged(fetchdef)
      val far = anew.remove("bare") != null
      fetch(ctx, if (far) "nowhere" else url, anew)
    }
    refused("binary_link_refused")(by.bytes())
    expect(0, s.took().size)
  }

  private def readLetGo(s: LinkSite): Unit = {
    val client = s.client()
    s.stores(1)(say(202, "retry-after" -> "0")).stores(2)(say(403))
    val h = s.on(client)
    val bodies = s.bodies(client)
    if (0 == s.asks()) refused("binary_link_expired")(h.bytes()) else reads(h)
    sure(bodies.get(0).closed && bodies.get(1).closed, "an answer is held")

    // So is one that comes all the same once the call is given up on.
    val late = s.client()
    val by = s.plan().on(late)
    val left = s.bodies(late)
    givenUpAsItAnswers(s, late)
    refused("request_aborted")(by.bytes(s.ctrl()))
    sure(left.get(0).closed, "a late answer is held")
  }

  // A transport that knows of no signal, and answers a call that is given up on meanwhile.
  private def givenUpAsItAnswers(s: LinkSite, client: ProjectNameSDK): Unit =
    wrapped(client) { (fetch, ctx, url, fetchdef) =>
      val answer = fetch(ctx, url, fetchdef)
      if (url.startsWith(s.far.far)) s.giveUp()
      answer
    }

  private def readQuoted(s: LinkSite): Unit = {
    s.stores(0)(says(500, Map("content-type" -> "application/octet-stream",
      "location" -> (s.far.far + "/files/other?sig=" + signature(7))), "BYTES of a take"))
    val h = s.on(s.client())
    val err = SdkBinaryTestMain.refused(h.bytes())
    expect(500, err.status)
    sure(!quoted(err).contains("BYTES") && !quoted(err).contains(signature(7)), quoted(err))
  }

  private def readCoded(s: LinkSite): Unit = {
    val noise = new Array[Byte](100000)
    new Random(7).nextBytes(noise)
    val page = HexFormat.of().formatHex(noise)
    val coded = new ByteArrayOutputStream()
    val gzip = new GZIPOutputStream(coded)
    gzip.write(page.getBytes(StandardCharsets.US_ASCII))
    gzip.close()
    val headers = Map("content-type" -> "text/plain", "content-encoding" -> "gzip")
    val h = s.on(s.client(om("idle" -> I(2000))))
    for (answer <- Seq[Answer](_.reply(503, headers, coded.toByteArray), says(503, headers, page), req => {
      req.begin(503, Map("content-type" -> "text/plain"))
      req.send(page.take(1 << 16).getBytes(StandardCharsets.US_ASCII))
      req.hold()
    })) {
      s.plan().stores(0)(answer)
      expect(503, SdkBinaryTestMain.refused(h.bytes()).status)
    }

    // What ends the reading of such a text ends the text alone.
    val late = s.on(s.client(om("idle" -> I(1000))))
    s.plan().stores(1) { req =>
      req.begin(403, Map("content-type" -> "application/json"))
      req.send("{\"error\":\"refused\"".getBytes(StandardCharsets.US_ASCII))
      req.hold()
    }
    if (0 == s.asks()) expect(403, refused("binary_link_expired")(late.bytes()).status)
    else {
      reads(late)
      expect((2, 2), s.counts())
    }
  }

  private def saveDigest(s: LinkSite): Unit = {
    for ((stated, fits) <- Seq((file(), true), (file().drop(1), false))) {
      LinkSite.on(s.ref, om("digest" -> "link.digest")) { by =>
        by.states = Map("digest" -> SdkBinaryTestMain.sha("sha-256", stated))
        val path = by.dir.resolve("own.bin")
        by.stores(1)(CUT)
        holds(path, fits)(save(by))
        expect(2, by.took().size)

        // A part that an earlier call kept counts as well.
        by.plan().stores(0)(CUT)
        val token = refused("binary_truncated")(save(by, om("attempts" -> I(1)), om("keepPartial" -> B(true)))).resume
        val h = by.plan().on(by.client())
        holds(path, fits)(h.save(path, om("resume" -> token)))
      }
    }
    // What is no digest counts as none, though it is as long as one.
    for (none <- Seq("z".repeat(64), "_".repeat(43))) {
      LinkSite.on(s.ref, om("digest" -> "link.digest")) { by =>
        by.states = Map("digest" -> none)
        save(by)
      }
    }
  }

  private def holds(path: Path, fits: Boolean)(save: => Any): Unit =
    if (!fits) refused("binary_digest_mismatch")(save)
    else {
      save
      expect(whole(), sumAt(path))
      Files.delete(path)
    }

  private def readKeyed(s: LinkSite): Unit = {
    val made = new AtomicInteger()
    val keygen: Supplier[String] = () => "key" + made.incrementAndGet()
    s.stores(1)(say(403))
    reads(s.on(s.client(feature = om("idempotency" -> om("active" -> B(true), "header" -> "X-Once",
      "methods" -> jl(s.ref.point.get("method")), "keygen" -> keygen)))))
    expect(Seq("key1", "key2"), s.asked().map(_.headers.getOrElse("x-once", null)))
  }

  private def readUnkeyed(s: LinkSite): Unit = {
    s.stores(1)(say(403))
    reads(s.on(s.client()))
    expect(s.asked()(0).names, s.asked()(1).names)

    val client = s.client()
    val name = BinarySessions.keyHeader(client.getRootCtx())
    val twice = Seq.fill(2)(s.on(client))
    s.plan().stores(1)(say(403)).stores(3)(say(403))
    twice.foreach(_.bytes(om("headers" -> om(name -> "mine"))))
    val keys = s.asked().map(_.headers.getOrElse(name.toLowerCase(Locale.ROOT), null))
    expect((4, "mine", "mine"), (keys.size, keys(0), keys(2)))
    expect(3, keys.distinct.size, keys)
  }

  private def readConditioned(s: LinkSite): Unit = {
    val h = s.on(s.client())
    for ((name, header) <- Seq("ifMatch" -> "if-match", "ifNoneMatch" -> "if-none-match")) {
      def read(): Any = h.bytes(opts = om(name -> "\"r1\""))
      s.plan()
      if (0 == s.asks()) {
        refused("binary_link_refused")(read())
        expect((0, 0), s.counts())
      }
      else {
        read()
        expect("\"r1\"", s.asked()(0).headers.getOrElse(header, null))
        bare(s.took()(0))
      }
    }
  }

  private def readMissing(s: LinkSite): Unit =
    for (none <- Seq(null, "")) {
      s.states = Map("url" -> none)
      val h = s.plan().on(s.client())
      val err = refused("binary_link_missing")(h.bytes())
      val where = if (0 == s.asks()) "the record that the entity has from " else "the answer to "
      sure(err.getMessage.contains(where), err.getMessage)
      expect((s.asks(), 0), s.counts())
    }

  private def readAnswered(s: LinkSite): Unit = {
    var answers = false
    val record = merged(om("id" -> "p1"), params(s.ref.point))
    SdkTestSupport.place(record, "link.href", s.far.far + "/files/other", true)
    val out = CorpusCase.recorded(s.ref.point, record, om())
    val json: Supplier[Object] = () => member(out.get("body"), "json")
    val h = s.on(hooked(s.client()) { (stage, ctx) =>
      if (answers && "PreRequest" == stage) {
        ctx.spec.url = s.far.api + "/"
        ctx.result = new Result(om())
        ctx.response = new Response(om("status" -> I(200), "statusText" -> "OK", "headers" -> out.get("headers"),
          "body" -> text(json.get()), "json" -> json))
        ctx.out.put("request", ctx.response)
      }
    })
    h.ent.data(merged(h.ent.data(), om("link" -> om("href" -> s.url, "until" -> "2999-01-01T00:00:00Z"))))
    answers = true
    reads(h)
    expect(Seq("/files/other"), s.took().map(_.url))
    expect(0, s.asked().size)
  }

  private def readCounted(s: LinkSite): Unit = {
    val seen = ArrayBuffer[Object]()
    val sink: Consumer[Object] = one => seen += one
    val h = s.on(s.client(feature = om("metrics" -> om("active" -> B(true), "sink" -> sink))))
    for (i <- Seq(1L, 2L)) {
      h.bytes()
      val went = om("link" -> java.lang.Long.valueOf(i))
      expect(went, member(member(seen.last, "total"), "via"))
      expect(Seq(went), merged(member(seen.last, "ops")).values.asScala.toSeq.map(member(_, "via")).filter(_ != null))
    }
  }

  private def readListed(s: LinkSite): Unit = {
    val client = s.client()
    var many = 1
    val utility = client.getRootCtx().utility
    val transform = utility.transformResponse
    utility.transformResponse = ctx => {
      val one = transform(ctx)
      ctx.result.resdata = jl(Seq.fill(many)(one)*)
      ctx.result.resdata
    }
    val h = s.on(client)
    reads(h)
    many = 0
    refused("binary_link_missing")(h.bytes())
  }

  private def readAsked(s: LinkSite): Unit = {
    val h = s.on(s.client())
    h.ent.data(merged(h.ent.data(), om("link" -> om("href" -> (s.far.far + "/files/take?sig=" + signature(9)),
      "until" -> "2999-01-01T00:00:00Z"))))
    reads(h)
    sure("load" == s.ref.kind || 1 == s.asked().size, "its entity's own link is used")
  }

  private def readNamed(s: LinkSite): Unit =
    LinkSite.on(s.ref, om("headers" -> om("X-Way" -> "link.method"))) { by =>
      by.states = Map("method" -> "GET")
      reads(by.on(by.client()))
      expect("GET", by.took()(0).headers.getOrElse("x-way", null))
    }

  private def readFromHeader(s: LinkSite): Unit = LinkSite.on(s.ref, om("url" -> "header:x-link")) { by =>
    by.stores(1)(say(403))
    reads(by.on(by.client()))
    expect("1,2", by.sigs())
  }

  private def readRelative(s: LinkSite): Unit = {
    s.states = Map("url" -> "take?sig=#SIG")
    s.api(1)(say(307, "location" -> "/moved/to/it")).api(3)(s.gives)
    reads(s.on(s.client()))
    expect("/moved/to/take?sig=" + signature(1), s.asked()(2).url)
  }

  private def readAtApi(s: LinkSite): Unit = {
    s.states = Map("url" -> (s.far.api + "/files/take?sig=#SIG"),
      "headers" -> om("X-Canary" -> "mine", "x-stage" -> "mine"))
    reads(s.on(s.client(om("hosts" -> jl("files.example.test")), options = om("headers" -> om("X-Canary" -> CANARY,
      "Cookie" -> ("sid=" + CANARY), "X-Stage" -> "client", "Accept" -> "audio/x-own")))))
    val sent = s.took()(0)
    expect(("sid=" + CANARY, "audio/x-own"), (sent.headers("cookie"), sent.headers("accept")))
    for (name <- Seq("x-canary", "x-stage")) {
      expect(("mine", 1), (sent.headers(name), sent.names.count(name == _)))
    }
  }

  def authed(): Boolean = SdkTestSupport.atHome(sub(Config.sharedConfig(), "options")).get("auth") != null

  private def assume(holds: Boolean, why: String): Unit = if (!holds) throw new Skipped(why)

  private def readCredential(s: LinkSite): Unit = {
    assume(authed(), "this SDK declares no credential")
    val feature = om("binary" -> om("active" -> B(true)), "secrets" -> om("active" -> B(true), "exchange" ->
      om("active" -> B(true), "refresh" -> "cred-w8Vz4Cs6", "url" -> (s.far.api + "/token"),
        "statuses" -> jl(I(401), I(403)))))
    if (featured("retry")) feature.put("retry", om("active" -> B(false)))
    val options = merged(om("base" -> s.far.api, "path" -> om("prefix" -> "", "suffix" -> ""), "feature" -> feature),
      SdkTestSupport.credential(CorpusWire.KEY, CorpusWire.SECRET))
    SdkTestSupport.place(options, "auth.active", B(true))
    val keyed = SdkTestSupport.keyed(SdkTestSupport.filled(SdkTestSupport.translated(options)))
    assume(keyed != null, SdkTestSupport.UNKEYED)
    val client = new ProjectNameSDK(keyed)
    val secrets = CorpusWire.OWN
    def theirs(text: String): String =
      Seq(secrets(2), secrets(0), secrets(1)).foldLeft(text)((out, secret) => out.replace(secret, "cred-x9Kd2Lm5"))
    // Where the client's own credential goes, a link's can as well.
    client.direct(om("path" -> "/files/take"))
    val sent = s.took()(0)
    val url = theirs(sent.url)
    val headers = sent.headers.map { case (name, value) => name -> theirs(value) }
      .filter { case (name, value) => value != sent.headers(name) }
    sure(url != sent.url || headers.nonEmpty, "no credential is sent")
    s.states = Map("url" -> (s.far.api + url), "headers" -> om(headers.toSeq*))
    val h = s.plan().stores(0)(say(401)).on(client)
    refused("binary_link_expired")(h.bytes())
    expect((2 * s.asks(), 1 + s.asks()), s.counts())
    for (req <- s.took()) {
      expect(url, req.url)
      headers.foreach { case (name, value) => expect(value, req.headers.getOrElse(name, null)) }
      secrets.foreach(secret => sure(!req.headers.toString.contains(secret), "its own credential"))
    }
  }

  private def readAnew(s: LinkSite): Unit = {
    val client = wrapped(s.client(feature = om("timeout" -> om("active" -> B(true), "ms" -> I(600))))) {
      (fetch, ctx, url, fetchdef) =>
        val anew = merged(fetchdef)
        anew.remove("transfer")
        fetch(ctx, url, anew)
    }
    for (at <- Seq(s.far.far, s.far.api)) {
      s.states = Map("url" -> (at + "/files/take?sig=#SIG"))
      reads(s.plan().stores(0)(after(1000, s.gives)).on(client))
    }
  }

  private def readLate(s: LinkSite): Unit = {
    val late = ArrayBuffer[() => Object]()
    val client = wrapped(s.client()) { (fetch, ctx, url, fetchdef) =>
      if (!url.startsWith(s.far.far)) fetch(ctx, url, fetchdef)
      else {
        late += (() => fetch(ctx, url, fetchdef))
        throw new IllegalStateException("given up")
      }
    }
    val h = s.on(client)
    SdkBinaryTestMain.refused(h.bytes())
    member(late.head(), "body") match {
      case in: InputStream => in.close()
      case _ =>
    }
    expect(1, s.took().size)
    bare(s.took()(0))
  }

  private def beside(s: LinkSite): Unit = {
    val own = s.fact()
    s.ref.point.put("links", jl(merged(own, om("slot" -> "another", "url" -> "id")), own))
    val h = s.on(s.client())
    if ("read" == s.ref.way) h.bytes() else h.put(file())
    expect(1, s.took().size)
  }

  private def readRouted(s: LinkSite): Unit = {
    val op = mapOf(member(member(sub(Config.sharedConfig(), "entity").get(s.ref.entity), "op"), s.ref.op))
    val without = merged(s.ref.point)
    without.remove("links")
    val points = op.put("points", jl(without, s.ref.point))
    try reads(s.on(s.client()))
    finally op.put("points", points)
  }

  private def readAtOnce(s: LinkSite): Unit = {
    val client = s.client()
    val calls = Seq.fill(8)(s.on(client)).map(h => () => sum(h.bytes()))
    expect(Seq.fill(8)(whole()), atOnce(calls))
    expect(8, s.took().distinctBy(_.url).size)
    s.took().foreach(bare(_))
  }

  private def mockedCut(s: LinkSite): Unit = {
    val path = s.dir.resolve("own.bin")
    s.on(s.offline(om("body" -> om("cut" -> om("after" -> I(1000)))))).save(path)
    expect(whole(), sumAt(path))
  }

  private def mockedLink(s: LinkSite): Unit = {
    val client = s.offline()
    val h = s.on(client)
    reads(h)
    val link = h.link("read")
    val url = String.valueOf(link.get("url"))
    sure(url.contains(".invalid/"), url)
    expect("GET", link.get("method"))
    sure(Instant.now().isBefore(Instant.parse(String.valueOf(link.get("expires")))), "its end is past")
    reads(new Moves(null, client.binary.link(url)))
    for (other <- Seq(url.replace("/p1/", "/p2/"), url.replace("expires=", "expires=9"))) {
      expect(403, refused("binary_link_expired")(client.binary.link(other).bytes()).status)
    }
    expect((0, 0), s.counts())
  }

  private def mockedPlain(s: LinkSite): Unit = {
    val now = System.currentTimeMillis() / 1000
    val numbers = list(member(sub(Config.sharedConfig(), "entity").get(s.ref.entity), "fields"))
      .filter(field => Seq("`$INTEGER`", "`$NUMBER`").contains(member(field, "type")))
      .map(field => String.valueOf(member(field, "name")) -> ((end: Object) => now < num(end) && num(end) < now + 86400))
    val forms = ListMap[String, Object => Boolean]("link.expires_in" -> (end => 1 <= num(end) && num(end) <= 86400),
      "link.until" -> (end => now < Instant.parse(String.valueOf(end)).getEpochSecond)) ++ numbers
    for ((expires, fits) <- forms) LinkSite.on(s.ref, om("url" -> "header:x-link", "expires" -> expires)) { by =>
      val client = by.offline()
      val end = expires.split("\\.").foldLeft(LinkSite.record(by.ref, client).data())(member)
      sure(fits(end), expires + " is " + end)
      reads(by.on(client))
    }
  }

  private def sendEach(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    var body: Object = null
    var last: JMap[String, Object] = null
    wrapped(client) { (fetch, ctx, url, fetchdef) =>
      body = fetchdef.get("body")
      fetch(ctx, url, fetchdef)
    }
    for (one <- s.sources(client, file())) {
      s.plan()
      sure(h.ent eq h.put(one.make(), ctrl = onProgress(seen => last = seen)), one.name)
      val req = s.took()(0)
      expect(("PUT", if (one.sized) SIZE.toString else null, whole()),
        (req.method, req.headers.getOrElse("content-length", null), req.sum), one.name)
      bare(req, SENT*)
      expect((SIZE, ETAG, 200), (num(h.info().get("size")), h.info().get("etag"), num(h.info().get("status"))), one.name)
      expect(String.valueOf(if (one.sized) SIZE else null), String.valueOf(last.get("total")), one.name)
      // What is in memory goes to the transport as it is.
      expect(one.name.endsWith("bytes"), body.isInstanceOf[Array[Byte]], one.name)
    }
    val empty = if (!has("stream")) Nil
      else Seq(client.binary.stream(InputStream.nullInputStream(), size = 0L) -> "")
    for ((source, sent) <- Seq[(Object, String)]("h\u00e9llo" -> "h\u00e9llo", "" -> "") ++ empty) {
      val want = sent.getBytes(StandardCharsets.UTF_8)
      s.plan()
      h.put(source)
      expect(sum(want), s.took()(0).sum)
      expect(Seq(want.length.toString), s.took().map(_.headers.getOrElse("content-length", null)))
    }
  }

  private def sendLetGo(s: LinkSite): Unit = {
    val client = s.client()
    s.stores(1)(say(403))
    val h = s.on(client)
    val bodies = s.bodies(client)
    if (0 == s.asks()) refused("binary_link_expired")(h.put(file())) else h.put(file())
    expect(Seq.fill(1 + s.asks())(true), bodies.asScala.toSeq.map(_.closed))
  }

  private def sendHuge(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    val onDisk = if (!has("fs")) Nil else {
      val path = s.huge()
      Seq("a path" -> (() => client.binary.path(path)))
    }
    val streams = if (!has("stream")) Nil else Seq(
      "a stream of its size" -> (() => client.binary.stream(LinkFar.pieces(HUGE.toLong), size = HUGE.toLong)),
      "a stream" -> (() => client.binary.stream(LinkFar.pieces(HUGE.toLong))))
    for ((name, make) <- onDisk ++ streams) {
      val source = make()
      s.plan()
      little(name)(h.put(source))
      expect(huge(), s.took()(0).sum, name)
    }
  }

  // In a function of its own, whose frame holds the source no longer than it runs.
  private def sent(client: ProjectNameSDK, h: Moves): WeakReference[Object] = {
    val source = client.binary.bytes(file())
    h.put(source)
    new WeakReference[Object](source)
  }

  private def sendForgotten(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    val held = sent(client, h)
    until {
      System.gc()
      held.get() == null
    }
    sure(held.get() == null, "its source is held")
  }

  private def sendNone(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    for (none <- Seq[Object](null, I(7), om())) refused("binary_source_refused")(h.put(none))
    refused("binary_link_refused")(h.put(file(), om("digest" -> "sha-256")))
    if (has("stream")) {
      val spent = client.binary.stream(new ByteArrayInputStream(file()))
      spent.open(client.getRootCtx()).readAllBytes()
      refused("binary_source_spent")(h.put(spent))
    }
    expect((0, 0), s.counts())
  }

  private def sendAgain(s: LinkSite): Unit = {
    val client = s.client()
    for (one <- s.sources(client, file())) {
      var last: JMap[String, Object] = null
      val h = s.plan().stores(1)(say(403)).on(client)
      def put(): Object = h.put(one.make(), ctrl = onProgress(seen => last = seen))
      if (!one.again || 0 == s.asks()) {
        expect(403, refused("binary_link_expired")(put()).status, one.name)
        expect(1, s.took().size, one.name)
      }
      else {
        put()
        expect("1,2", s.sigs(), one.name)
        expect(Seq(whole(), whole()), s.took().map(_.sum))
        expect((2, SIZE, "write"), (num(last.get("attempt")), num(last.get("count")), last.get("direction")), one.name)
      }
    }
  }

  private final class Fault(val why: String, val size: Long, val pieces: Any*)

  private def sendFailing(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    val lost = new IOException("take-x9Kd2Lm5")
    for (one <- Seq(new Fault("failed while it was sent", -1, file(), file(), lost),
      new Fault("gave 70000 of the 70009", SIZE + 9, file()),
      new Fault("gave more than the 70000", SIZE, file(), "more"),
      new Fault("gave more than the 0", 0, "more"),
      new Fault("failed while it was sent", 0, lost))) {
      s.plan()
      val err = refused("binary_source_refused")(h.put(client.binary.stream(new Let(one.pieces*), size = one.size)))
      sure(err.getMessage.contains(one.why), err.getMessage)
      expect(-1, err.status, one.why)
      sure(!quoted(err).contains(lost.getMessage), one.why)
      // A request that the far end took for a whole one would store a cut file.
      until(s.took().forall(0 <= _.size))
      sure(!s.took().exists(req => req.whole || req.headers.get("content-length").contains("0")), one.why)
    }
  }

  private def sendReleased(s: LinkSite): Unit = {
    val piece = new Array[Byte](1 << 20)
    val ends = Seq[(String, () => Any)]("binary_link_refused" -> (() => s.states = Map("method" -> "GET")),
      "" -> (() => s.stores(0)(LOSE)), "request_aborted" -> (() => s.stores(0)(bite(s.signalled(WAIT))))) ++
      (if (0 < s.asks()) Seq("request_status" -> (() => s.api(0)(say(500)))) else Nil)
    for ((code, plan) <- ends) {
      s.states = Map.empty
      s.plan()
      plan()
      val client = s.client()
      val h = s.on(client)
      val stream = new Let(Seq.fill(64)(piece)*)
      val err = SdkBinaryTestMain.refused(h.put(client.binary.stream(stream), ctrl = s.ctrl()))
      sure(code.isEmpty || code == err.code, err.getMessage)
      until(stream.closed)
      sure(stream.closed, code)
    }
  }

  private def sendBare(s: LinkSite): Unit = {
    val h = s.on(s.client())
    h.put(new Let(file()), ctrl = s.ctrl())
    expect((SIZE.toString, whole()), (s.took()(0).headers.getOrElse("content-length", null), s.took()(0).sum))
    val small = s.on(s.client(options = om("limit" -> om("buffer" -> I(SIZE - 1)))))
    val large = new Let(file())
    s.plan()
    refused("binary_too_large")(small.put(large))
    expect((0, 0), s.counts())
    sure(large.closed, "a file that is too large is held")
    lazy val half: Let = new Let("take", () => {
      s.giveUp()
      until(half.closed)
      "take"
    })
    s.plan()
    refused("request_aborted")(h.put(half, ctrl = s.ctrl()))
    expect((0, 0), s.counts())
    until(half.closed)
    sure(half.closed, "the file is held")
  }

  private def sendAtApi(s: LinkSite): Unit = {
    s.states = Map("url" -> (s.far.api + "/files/take?sig=#SIG"))
    s.on(s.client()).put(file())
    val sent = s.took()(0)
    expect((whole(), "sid=" + CANARY, None), (sent.sum, sent.headers("cookie"), sent.headers.get("accept")))
  }

  private def sendUnanswered(s: LinkSite): Unit = {
    val client = s.client(om("connect" -> I(500), "idle" -> I(500)))
    for (one <- s.sources(client, file()); answer <- Seq(WAIT, LOSE)) {
      val h = s.on(client)
      s.plan().stores(0)(read(answer))
      val err = SdkBinaryTestMain.refused(h.put(one.make()))
      sure((answer eq LOSE) || "timeout" == err.code, err.getMessage)
      expect((-1, 1), (err.status, s.took().size), one.name)
    }
  }

  private def sendRetried(s: LinkSite): Unit = {
    val client = s.client(feature = om("retry" -> om("active" -> B(true), "delay" -> om("min" -> I(1), "max" -> I(2)))))
    for (method <- Seq("PUT", "POST", "PATCH")) {
      s.states = Map("method" -> method)
      for (one <- s.sources(client, file())) {
        val h = s.plan().on(client)
        s.plan().stores(1)(say(503))
        val twice = "PUT" == method && one.again
        if (twice) h.put(one.make()) else SdkBinaryTestMain.refused(h.put(one.make()))
        expect(Seq.fill(if (twice) 2 else 1)(whole()), s.took().map(_.sum), method + " " + one.name)
      }
    }
  }

  private def sendRedirected(s: LinkSite): Unit = {
    val client = s.client()
    for ((status, to, method, followed) <- Seq((307, "/files/next", "PUT", true), (308, "/files/next", "POST", true),
      (302, "/files/next", "POST", false), (301, "/files/next", "POST", false),
      (307, s.far.api + "/files/back", "PUT", false))) {
      s.states = Map("method" -> method)
      val h = s.plan().on(client)
      s.plan().stores(1)(say(status, "location" -> to))
      if (!followed) {
        refused("binary_redirect_refused")(h.put(file()))
        expect(1, s.took().size, status + " " + to)
      }
      else {
        h.put(file())
        expect(Seq.fill(2)((method, whole())), s.took().map(req => (req.method, req.sum)))
        bare(s.took()(1), SENT*)
      }
    }
  }

  // The name, the content and the type of each part of a form.
  private def form(req: Req): Seq[(String, String, String)] = {
    val mark = "--" + req.headers("content-type").split("boundary=", 2)(1).replace("\"", "")
    req.text().split(java.util.regex.Pattern.quote(mark), -1).toSeq.drop(1).dropRight(1).map { part =>
      val halves = part.split("\r\n\r\n", 2)
      (halves(0).split(" name=\"", 2)(1).takeWhile(_ != '"'), halves(1).dropRight(2),
        halves(0).split("Content-Type: ", 2).drop(1).mkString)
    }
  }

  private def sendForm(s: LinkSite): Unit = {
    val client = s.client()
    s.states = Map("fields" -> om("key" -> "take/1", "none" -> null, "policy" -> "cG9saWN5", "size" -> I(7)))
    for (one <- s.sources(client, file())) {
      var last: JMap[String, Object] = null
      val h = s.plan().on(client)
      h.put(one.make(), ctrl = onProgress(seen => last = seen))
      val req = s.took()(0)
      bare(req, SENT*)
      expect(("POST", if (one.sized) req.size.toString else null),
        (req.method, req.headers.getOrElse("content-length", null)), one.name)
      val parts = form(req)
      expect(Seq("key=take/1", "policy=cG9saWN5", "size=7"), parts.take(3).map(part => part._1 + "=" + part._2))
      expect("file", parts(3)._1)
      expect(whole(), sum(parts(3)._2.getBytes(StandardCharsets.ISO_8859_1)))
      expect((SIZE, SIZE), (num(last.get("count")), num(h.info().get("size"))), one.name)
    }
    LinkSite.on(s.ref, om("fields" -> "link.fields", "media" -> "audio/x-slot")) { by =>
      by.states = Map("fields" -> om("key" -> "take/1"))
      val typed = by.client()
      val h = by.on(typed)
      h.put(file())
      h.put(typed.binary.bytes(file(), mediaType = "audio/x-take"))
      expect(Seq("audio/x-slot", "audio/x-take"), by.took().map(form(_)(1)._3))
      typed.getRootCtx().utility.codec = om()
      refused("body_codec_missing")(h.put(file()))
      expect(2, by.took().size)

      // Fields of which none has a value make no form.
      by.states = Map("fields" -> om("none" -> null))
      by.on(by.client()).put(file())
      expect(Seq(("PUT", whole())), by.took().map(req => (req.method, req.sum)))
    }
  }

  private def sendGivenUp(s: LinkSite): Unit = {
    val client = s.client()
    val h = s.on(client)
    s.plan().stores(0)(s.signalled(WAIT))
    refused("request_aborted")(h.put(file(), ctrl = s.ctrl()))
    expect((s.asks(), 1), s.counts())
    sure(s.far.letGo(1), "its connection is held")
    s.plan().giveUp()
    refused("request_aborted")(h.put(file(), ctrl = s.ctrl()))
    expect((0, 0), s.counts())
    if (has("stream")) {
      // A source that fails because it is given up on is no failure of its own. Java's client
      // can hold a request back until its source has given a second piece, so it may be counted
      // with the next one.
      var sent = 0
      for (last <- Seq[Any]("take", new IOException("take"))) {
        s.plan()
        def gives(): Any = {
          s.giveUp()
          last
        }
        refused("request_aborted")(h.put(client.binary.stream(new Let("take", () => gives(), "take")), ctrl = s.ctrl()))
        sent += s.took().size
      }
      sure(sent < 3, "one of them was sent again")
    }
    val late = s.client()
    val by = s.plan().on(late)
    givenUpAsItAnswers(s, late)
    refused("request_aborted")(by.put(file(), ctrl = s.ctrl()))
    // A request of the streams above can be this late.
    expect(1, s.took().count(req => whole() == req.sum))
  }

  private def sendEnd(s: LinkSite): Unit = {
    val stages = ArrayBuffer[String]()
    val client = hooked(s.client()) { (stage, _) =>
      if (Seq("PrePoint", "PreDone").contains(stage)) stages += stage + " " + s.took().size
    }
    val h = s.on(client)
    stages.clear()
    sure(h.ent eq h.put(file(), ctrl = om("headers" -> om("x-call" -> "c1"))), "it answers another entity")
    expect("PrePoint 0,PreDone 1,PrePoint 1,PreDone 1", stages.mkString(","))
    expect("c1", s.asked()(s.asks()).headers.getOrElse("x-call", null))

    // Given up on as it is asked for, the file is there and the call is not done.
    val late = s.on(client)
    s.plan().api(1 + s.asks())(s.signalled(WAIT))
    refused("request_aborted")(late.put(file(), ctrl = s.ctrl()))
    expect(1, s.took().size)
  }

  private def mockedPut(s: LinkSite): Unit = {
    val client = s.offline()
    val h = s.on(client)
    h.put("another take")
    expect(12, num(s.slot(client).get("size")))
    val by = new Moves(null, client.binary.link(h.link("write").get("url")))
    sure(by.handle eq by.put("one more"), "it answers another link")
    expect(8, num(s.slot(client).get("size")))
    refused("binary_link_expired")(by.bytes())
  }

  private def mockedForm(s: LinkSite): Unit = {
    val client = s.offline()
    val h = s.on(client)
    val link = h.link("write")
    expect("POST", link.get("method"))
    sure(member(link.get("fields"), "key") != null, text(link.get("fields")))
    h.put(client.binary.bytes("another take", mediaType = "audio/x-take"))
    expect((12, "audio/x-take"), (num(s.slot(client).get("size")), s.slot(client).get("type")))
    val by = new Moves(null, client.binary.link(link.get("url"),
      om("headers" -> om("content-type" -> "multipart/form-data; boundary=x"))))
    expect(400, SdkBinaryTestMain.refused(by.put("--x--")).status)
  }

  // Each slot by the links that the model itself states.
  private def byTheModel(s: LinkSite): Unit = {
    val h = s.on(s.client())
    if ("read" == s.ref.way) reads(h)
    else {
      h.put(file())
      sure(s.took()(0).text().contains(new String(file(), StandardCharsets.ISO_8859_1)), "its file is not sent")
    }
    expect((s.asks() + (if (s.ref.complete == null) 0 else 1), 1), s.counts())
    val stated = Seq(member(s.fact(), "headers"), member(member(s.fact(), "send"), "headers"))
      .flatMap(merged(_).keySet.asScala).map(_.toLowerCase(Locale.ROOT))
    bare(s.took()(0), SENT ++ stated*)
  }

  private def ownType(s: LinkSite): Unit = {
    val client = s.client()
    val media = entityPoints(s.ref.entity, LinkSupport.directOps(s.ref).head).find(s.ref.slot == slotName(_))
      .map(point => String.valueOf(sub(point, "body").get("media"))).filter(one => "null" != one && !one.contains("*"))
    new Moves(null, LinkSupport.handle(client, s.on(client).ent, s.ref, Seq("write"), null, I(1))).put(file())
    expect(media.getOrElse("audio/other"), s.took()(0).headers("content-type"))
  }

  // The operation that a write goes by: the slot's own up to its limit, where it has one.
  private def byLimit(s: LinkSite): Unit = {
    val client = s.client()
    val whole = new String(file(), StandardCharsets.ISO_8859_1)
    for (most <- Seq[Object]("any", I(SIZE), I(SIZE - 1)); one <- s.sources(client, file())) {
      val h = s.on(client)
      val by = new Moves(null, LinkSupport.handle(client, h.ent, s.ref, Seq("write"), "tus", most))
      s.plan()
      by.put(one.make(), om("size" -> I(SIZE)))
      expect(I(SIZE - 1) != most, s.asked()(0).text().contains(whole), one.name + " of at most " + most)
    }
  }

  private def ownEachWay(s: LinkSite): Unit = {
    val by = s.own(s.client(), "headers" -> om("X-Ref" -> "r1"))
    expect((null, null), (by.info(), by.token()))
    val got = byEach(by, s.dir)
    expect(s.took().map(_ => whole()), got)
    s.took().foreach(bare(_, "x-ref"))
    val shown = by.handle.toString + Struct.jsonify(om("link" -> by.handle), null)
    sure(!shown.contains(CorpusWire.STEM) && !shown.contains("127.0.0.1"), shown)
    expect((SIZE, "take.bin"), (num(by.info().get("size")), by.info().get("name")))
  }

  private def ownSent(s: LinkSite): Unit = {
    val client = s.client()
    for (one <- s.sources(client, file())) {
      s.plan()
      val by = s.own(client, "method" -> "post", "type" -> "audio/wav")
      sure(by.handle eq by.put(one.make()), one.name)
      val req = s.took()(0)
      expect(("POST", if (one.sized) SIZE.toString else null, whole()),
        (req.method, req.headers.getOrElse("content-length", null), req.sum), one.name)
      expect(if ("typed bytes" == one.name) "audio/x-take" else "audio/wav", req.headers("content-type"))
      bare(req, SENT*)
      expect((SIZE, ETAG), (num(by.info().get("size")), by.info().get("etag")), one.name)
    }
  }

  private def ownEmpty(s: LinkSite): Unit = {
    val by = s.own(s.client(), "type" -> "", "method" -> "")
    reads(by)
    by.put(file())
    val put = s.took()(1)
    expect(("PUT", "application/octet-stream"), (put.method, put.headers("content-type")))
  }

  private def ownEnd(s: LinkSite): Unit = {
    val hour = 3600L
    // A date alone says no more than its day.
    val forms = Seq[(Long, Instant => Object)](hour -> (at => at), hour -> (at => Date.from(at)),
      hour -> (_.atZone(ZoneId.of("Asia/Tokyo"))), hour -> (at => PartsFar.L(at.getEpochSecond)),
      hour -> (at => java.lang.Double.valueOf(at.getEpochSecond.toDouble)), hour -> (at => PartsFar.L(at.toEpochMilli)),
      hour -> (_.toString), 200000L -> (_.toString.take(10)))
    val now = Instant.now()
    for ((far, form) <- forms) {
      reads(s.own(s.client(), "expires" -> form(now.plusSeconds(far))))
      refused("binary_link_expired")(s.own(s.client(), "expires" -> form(now.minusSeconds(far))).bytes())
    }
    reads(s.own(s.client(), "expires" -> I(3600)))
    expect(1 + forms.size, s.took().size)
  }

  private def ownText(s: LinkSite): Unit = {
    val client = s.offline()
    for ((text, url) <- Seq("HTTPS://Files.example.test:443/a b/\u00e9\\take?sig='\"\u00e9" ->
      "https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9",
      "https://files.example.test?sig=1" -> "https://files.example.test/?sig=1",
      "https://files.example.test/a/./b/../c/.." -> "https://files.example.test/a/",
      "https://files.example.test/%4z%z4%" -> "https://files.example.test/%254z%25z4%25")) {
      client.binary.link(text).put("take")
      expect("take", new String(client.binary.link(url).bytes(), StandardCharsets.UTF_8), text)
    }
    expect(404, SdkBinaryTestMain.refused(client.binary.link("https://files.example.test:80/?sig=1").bytes()).status)
    val err = refused("binary_link_refused")(client.binary.link("https://files.example.test:65536/?sig=1").bytes())
    sure(err.getMessage.contains("it is not a URL"), err.getMessage)
  }

  private def ownRefused(s: LinkSite): Unit = {
    s.stores(0)(says(403, Map("content-type" -> "text/plain"), "gone: " + s.url))
    val client = s.client()
    val err = refused("binary_link_expired")(s.own(client).bytes())
    expect(1, s.took().size)
    sure(err.getMessage.contains("gone: "), err.getMessage)
    val shown = quoted(err) + client.features.asScala.map(text(_)).mkString("\n")
    sure(!shown.contains(CorpusWire.STEM), shown)
  }

  private def ownSaveOn(s: LinkSite): Unit = {
    val path = s.dir.resolve("own.bin")
    s.stores(1)(CUT)
    s.own(s.client()).save(path)
    expect(whole(), sumAt(path))
    expect(s.took()(0).url, s.took()(1).url)
    goesOn(s.took()(1))
  }

  private def ownUnreached(s: LinkSite): Unit = {
    val client = s.client()
    for (host <- Seq("my_bucket.storage.example", "b%C3%BCcher.example", "b\u00fccher.example"); reads <- Seq(true, false)) {
      val err = refused("binary_link_refused") {
        val by = new Moves(null, client.binary.link("https://" + host + "/take?sig=" + signature(1)))
        if (reads) by.bytes() else by.put("take")
      }
      sure(err.getMessage.contains("Java's HTTP client does not reach"), err.getMessage)
      sure(!quoted(err).contains(host) && !quoted(err).contains(CorpusWire.STEM), quoted(err))
    }
  }

  private def ownAllowed(s: LinkSite): Unit = {
    for (allow <- Seq(om("op" -> jl("load")), om("method" -> jl("PUT")))) {
      val client = s.client(options = om("allow" -> allow))
      val raw = client.direct(om("path" -> "/thing")).get("err").asInstanceOf[SdkError]
      val err = SdkBinaryTestMain.refused(s.own(client).bytes())
      // A method that it does not allow is refused before direct() has a call to name.
      expect(raw.code, err.code)
      sure(err.getMessage.endsWith(raw.getMessage), err.getMessage)
    }
    expect((0, 0), s.counts())
  }

  // One that shows nothing that is to be masked: a cause is printed with its error.
  private def ownThrown(s: LinkSite): Unit = {
    for (shows <- Seq(false, true)) {
      val mine = new IllegalStateException(if (shows) "lost " + s.url else "lost")
      val fetch: Fetch = (_, _, _) => throw mine
      val client = s.client(options = om("utility" -> om("fetcher" -> fetch)))
      val aborts = SdkLinkCorpusTestMain.PLUGIN.toSeq.filter(one => has(one._2)).map { case (dialect, _) =>
        () => client.binary.abort(om("binary$" -> "session", "entity" -> "link", "slot" -> "", "match" -> om(),
          "dialect" -> dialect, "url" -> s.url, "size" -> I(SIZE), "offset" -> I(0)))
      }
      for (call <- Seq[() => Any](() => s.own(client).bytes(), () => s.own(client).put(file())) ++ aborts) {
        val err = SdkBinaryTestMain.refused(call())
        sure((if (shows) null else mine) eq err.getCause, quoted(err))
        sure(!quoted(err).contains(CorpusWire.STEM), quoted(err))
      }
    }
  }

  private def ownProvided(s: LinkSite): Unit = {
    assume(authed(), "this SDK declares no credential")
    val ids = SdkTestSupport.sets().flatMap(SdkTestSupport.setIds).map(_.replace('.', '_').toUpperCase(Locale.ROOT))
    val client = s.client(feature = om("secrets" -> om("active" -> B(true), "providers" -> jl(om("kind" -> "memory",
      "name" -> "case", "values" -> om((ids :+ "APIKEY").distinct.map(_ -> CorpusWire.KEY)*))))),
      options = om("auth" -> om("active" -> B(true))))
    client.direct(om("path" -> "/files/take"))
    reads(new Moves(null, client.binary.link(s.far.api + "/files/take")))
    // A signature is of its one request.
    val first = list(Config.sharedConfig().get("schemes")).headOption.orNull
    val signer = String.valueOf(member(member(first, "hmac"), "header")).toLowerCase(Locale.ROOT)
    val sent = s.took().map(req => (req.url, req.headers.contains(signer), req.headers -- Seq(signer, "accept", "accept-encoding")))
    expect(sent(0), sent(1))
  }

  private def ownMocked(s: LinkSite): Unit = {
    val client = s.offline()
    val url = "https://files.example.test/take?sig=" + signature(1)
    expect(404, SdkBinaryTestMain.refused(client.binary.link(url).bytes()).status)
    client.binary.link(url).put(file())
    reads(new Moves(null, client.binary.link(url)))
    expect((0, 0), s.counts())
    sure(!mock(client).slots().toString.contains(url), "the mock shows it")
  }

  private def ownToken(s: LinkSite): Unit = {
    val client = s.client(om("attempts" -> I(1)))
    val path = s.dir.resolve("own.bin")
    s.stores(0)(CUT)
    val by = s.own(client)
    val err = refused("binary_truncated")(by.save(path, om("keepPartial" -> B(true))))
    val token = Json.parseOrNull(text(by.token()))
    expect(s.url, member(token, "url"))
    // A token is kept for later, so its URL is a secret from then on.
    val shown = quoted(err) + client.getUtility().clean(client.getRootCtx(), s.url)
    sure(!shown.contains(CorpusWire.STEM), shown)
    s.plan()
    val other = s.client()
    refused("binary_resume_invalid") {
      other.binary.link(s.url.replace("take", "other")).save(path.toString, om("resume" -> token))
    }
    other.binary.link(s.url.replace(signature(1), signature(2))).save(path.toString, om("resume" -> token))
    wentOn(s)
  }

  // Its URL is masked there, and only the client that made it has masked it before.
  private def ownErrorToken(s: LinkSite): Unit = {
    s.stores(0)(CUT)
    val path = s.dir.resolve("own.bin")
    val by = s.own(s.client(om("attempts" -> I(1))))
    val err = refused("binary_truncated")(by.save(path, om("keepPartial" -> B(true))))
    val token = Json.parseOrNull(text(err.resume))
    val url = member(token, "url")
    sure(url != null && !String.valueOf(url).contains(CorpusWire.STEM), url)
    s.plan()
    s.own(s.client()).save(path, om("resume" -> token))
    wentOn(s)
  }

  private def unusable(active: Boolean): Unit = {
    val url = "http://localhost:1/files/take"
    val answer = om("id" -> "p1", "url" -> url)
    val json: Supplier[Object] = () => merged(answer)
    val fetch: BiFunction[String, JMap[String, Object], Object] = (_, _) => om("status" -> I(200), "statusText" -> "OK",
      "headers" -> om("content-type" -> "application/json"), "body" -> text(answer), "json" -> json)
    val client = new ProjectNameSDK(SdkTestSupport.atPath(om("base" -> "http://api.test", "auth" -> om("active" -> B(false)),
      "path" -> om("prefix" -> "", "suffix" -> ""), "system" -> om("fetch" -> fetch),
      "feature" -> om("binary" -> om("active" -> B(active))))))
    val dir = SdkBinaryTestMain.tmpdir()
    val moves = LinkSupport.linkSlots(Set()).flatMap { ref =>
      val h = LinkSite.moves(ref, client)
      val byLink = () => h.link(ref.way)
      if (LinkSupport.directOps(ref).nonEmpty) Seq(byLink)
      else if ("write" == ref.way) Seq(byLink, () => h.put(file()))
      else {
        // The operation that hands the link out is one as any other.
        sure(text(LinkSite.record(ref, client).data()).contains(url), "its record has no link")
        Seq[() => Any](byLink, () => h.bytes(), () => h.stream(), () => h.open(), () => h.pipe(new ByteArrayOutputStream()),
          () => h.save(dir.resolve("x")), () => h.saveInto(dir))
      }
    }
    for (move <- moves :+ (() => client.binary.link(url))) {
      val err = refused("binary_feature_inactive")(move())
      sure(err.getMessage.contains("indirect plugin"), err.getMessage)
    }
  }
}
