// An upload session at a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, threads, and what a client keeps of an upload.
// Run: scala-cli run . --main-class SdkLinkSessionTestMain

import java.io.{ByteArrayInputStream, IOException, InputStream}
import java.lang.ref.WeakReference
import java.util.{Map => JMap}
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

import scala.collection.mutable.ArrayBuffer
import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, ProjectNameSDK}
import SCALAPACKAGE.utility.Json

// A case, and the plugins that this SDK must have for it.
final class Upload(val name: String, needs: String*)(val run: (LinkSite, SessionFar) => Unit) {

  def fits(dialect: String): Boolean = needs.forall(need =>
    if (SdkLinkCorpusTestMain.PLUGIN.exists(need == _._2)) SdkLinkCorpusTestMain.PLUGIN.get(dialect).contains(need)
    else SdkBinaryTestMain.has(need))
}

// An upload that was given up on halfway, and its token.
final class Half(val h: Moves, val token: JMap[String, Object])

object SdkLinkSessionTestMain {

  import CorpusCase.{list, mapOf, member, merged, quoted, sub, text}
  import CorpusSupport.featured
  import FarSite.{Let, atOnce, bare, expect, hooked, little, num, onProgress, refused, sure, until, wrapped}
  import LinkFar.{HUGE, LOSE, SIZE, WAIT, file, pieces, say, sum}
  import SdkBinaryTestMain.has
  import SdkLinkCorpusTestMain.PLUGIN
  import SdkTestSupport.{B, I, jl, om}

  private val UNLINKED = "this SDK declares no slot that such a session writes"
  private val PLAIN = "this SDK has the plugin of no session that a link opens"

  // The sizes that a dialect takes appends in: whole numbers of these.
  private val GRAIN = Map("graph" -> 327680, "google" -> 262144)

  private val WHOLE = 10 * SIZE
  private val STEP = 327680
  private val STEPS = om("session" -> om("chunk" -> I(STEP)))
  private val ONCE = om("session" -> om("chunk" -> I(STEP), "attempts" -> I(1)))

  private val CARRIED = Seq("content-length", "content-range", "content-type", "tus-resumable", "upload-complete",
    "upload-draft-interop-version", "upload-offset")

  private val CASES = Seq(
    Upload("each thing that holds a file goes in appends of a stated length, and nothing of the client with it")(sendEach),
    Upload("a file of 64 MB goes in constant memory, and no more at once than its dialect takes")(sendHuge),
    Upload("a stream of no size goes by the one that the option, its token or the session states", "stream")(sendUnsized),
    Upload("a source that breaks ends the upload by its own error, and another goes on from there", "stream")(sendFailing),
    Upload("a stream is read once, so what an append loses of it another file has to bring", "stream")(sendSpent),
    Upload("an append whose answer is lost or late, or that is cut in two, goes on from what the session has")(sendBroken),
    Upload("a transport of the program that fails ends the upload by what it says")(sendThrown),
    Upload("a session that does not answer in time is given up on, by the limit that it ran into")(sendLate),
    Upload("a call given up on ends, and leaves what it has to another client")(sendGivenUp),
    Upload("the answers and the file are let go, whatever a transport of the program leaves")(sendLetGo),
    Upload("what an upload leaves on its call does not grow with its appends")(leaves),
    Upload("abort() ends the session, and takes its token from every slot that holds it")(aborted),
    Upload("a client holds nothing of an upload that is done, or whose entity is gone")(forgotten),
    Upload("an upload is one run of the pipeline, and its progress is the file's")(staged),
    Upload("an upload that goes on needs no route, and takes no session of another endpoint")(unrouted),
    Upload("a token of a slot is none of an entity's own session")(resumed),
    Upload("a token with something else in the place of a member is refused as a token")(spoilt),
    Upload("a request without a body states that length, once", "session-google")(sendNothing),
    Upload("uploads that one client sends at once do not mix")(sendAtOnce),
    Upload("in test mode a file goes in a session of the mock, and one that is ended is gone")(mocked),
    Upload("in test mode a session is one that the mock handed out, and takes each byte once")(mockedOnce),
    Upload("a link of the caller's own opens a session, and its token names it")(own))

  private def dialects(): Seq[String] =
    if (has("indirect")) PLUGIN.toSeq.filter(one => has(one._2)).map(_._1).sorted else Nil

  // The slots that a link writes, those without an operation of their own first.
  private def slots(): Seq[LinkSlot] =
    LinkSupport.linkSlots(dialects().toSet).filter("write" == _.way).sortBy(LinkSupport.directOps(_).size)

  private def lacking(): String = {
    val plugin = SdkLinkTestMain.lackingPlugin()
    if (plugin != null) plugin else if (slots().isEmpty) UNLINKED else if (dialects().isEmpty) PLAIN else null
  }

  private def of(ref: LinkSlot, dialect: String, name: String, more: JMap[String, Object])
      (run: (LinkSite, SessionFar) => Unit): (String, () => Unit) =
    (ref.toString + " " + dialect + ": " + name, () => LinkSite.on(ref, more)(s => run(s, new SessionFar(s, dialect))))

  // The first slot takes every case in each dialect, a slot of each other kind the first
  // case, and each slot goes by the session that its own model states.
  private def cases(): Seq[(String, () => Unit)] = {
    val all = slots()
    val first = all.distinctBy(_.kind)
    all.flatMap { ref =>
      val stated = list(ref.point.get("links")).filter(one => ref.slot == member(one, "slot") &&
        "write" == member(one, "dir")).map(member(_, "session")).find(_ != null).map(String.valueOf)
      val byModel = stated.filter(own => dialects().contains(own) && LinkSupport.directOps(ref).isEmpty)
        .map(of(ref, _, "its file goes in the session that the model states", null)(byTheModel))
      byModel.toSeq ++ (if (!first.contains(ref)) Nil else for {
        dialect <- dialects()
        one <- if (ref eq first.head) CASES else CASES.take(1)
        if one.fits(dialect)
      } yield of(ref, dialect, one.name, om("session" -> dialect))(one.run))
    }
  }

  // The dialects that this SDK cannot use.
  private def unusable(): Seq[(String, () => Unit)] =
    PLUGIN.toSeq.filterNot(one => dialects().contains(one._1)).map { case (name, plugin) =>
      (name, () => LinkSite.on(null) { s =>
        val err = refused("binary_feature_inactive")(s.own(s.client(), "session" -> name).put(data()))
        sure(err.getMessage.contains(plugin), err.getMessage)
        expect((0, 0), s.counts())
      })
    }

  def main(args: Array[String]): Unit = {
    val sound =
      try Seq(FarSite.runBlock("linked sessions", lacking(), cases()),
        FarSite.runBlock("unusable sessions", SdkLinkTestMain.lackingPlugin(), unusable()))
      finally SdkBinaryTestMain.removeAll()
    if (sound.contains(false)) System.exit(1)
  }

  private def data(): Array[Byte] = file(WHOLE)

  // The slot's handle on an entity of its own, which opens a session of the dialect.
  private def opened(at: SessionFar, client: ProjectNameSDK): Moves = {
    val h = at.site.on(client)
    new Moves(h.ent, LinkSupport.handle(client, h.ent, at.site.ref, Seq("write"), at.dialect, null))
  }

  private def arrived(at: SessionFar, what: String = ""): Unit = expect(sum(data()), at.session(1).sum(), what)

  private def appends(fetchdef: JMap[String, Object]): Boolean =
    java.lang.Boolean.TRUE == member(fetchdef.get("transfer"), "append")

  // A token as text holds it.
  def dumped(token: Object): JMap[String, Object] = mapOf(Json.parseOrNull(text(token)))

  private def halved(at: SessionFar, client: ProjectNameSDK): Half = {
    val s = at.site
    val h = opened(at, client)
    at.plan().breaks(2, s.signalled(WAIT))
    refused("request_aborted")(h.put(data(), ctrl = s.ctrl()))
    at.plan()
    val token = dumped(h.token())
    expect(WHOLE, num(token.get("size")))
    sure(0 < num(token.get("offset")) && num(token.get("offset")) < WHOLE, text(token))
    new Half(h, token)
  }

  private def byTheModel(s: LinkSite, at: SessionFar): Unit = {
    s.on(s.client(STEPS)).put(data())
    arrived(at)
  }

  private def sendEach(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(STEPS)
    for (one <- s.sources(client, data())) {
      val h = opened(at, client)
      at.afresh()
      if (!one.sized) {
        refused("binary_source_refused")(h.put(one.make()))
        // Two dialects have a session say how long its file is.
        expect(if (Seq("ietf", "tus").contains(at.dialect)) (s.asks(), 1) else (0, 0), s.counts(), one.name)
      }
      else {
        sure(h.ent eq h.put(one.make()), one.name)
        arrived(at, one.name)
        val sizes = s.took().map(_.headers.getOrElse("content-length", "0").toInt).filter(0 < _)
        expect((3, WHOLE), (sizes.size, sizes.sum), one.name)
        s.took().foreach(bare(_, CARRIED*))
        expect(WHOLE, num(h.info().get("size")), one.name)
        sure(h.token() == null, one.name)
      }
    }
  }

  private def sendHuge(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(om("session" -> om("chunk" -> java.lang.Long.valueOf(2L * HUGE))))
    val onDisk = if (has("fs")) Seq(client.binary.path(s.huge())) else Nil
    val streams = if (has("stream")) Seq(client.binary.stream(pieces(HUGE.toLong), size = HUGE.toLong)) else Nil
    for (source <- onDisk ++ streams) {
      val h = opened(at, client)
      at.afresh()
      little(at.dialect)(h.put(source))
      expect(sum(pieces(HUGE.toLong)), at.session(1).sum())
      expect(if ("graph" == at.dialect) Seq(62586880L, HUGE - 62586880L) else Seq(HUGE.toLong), at.session(1).took)
    }
  }

  private def sendUnsized(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(STEPS)
    def stream(): Object = client.binary.stream(new ByteArrayInputStream(data()))
    opened(at, client).put(stream(), om("size" -> I(WHOLE)))
    arrived(at, "by the option")
    at.afresh()
    val half = halved(at, client)
    half.h.put(stream(), om("resume" -> half.token))
    arrived(at, "by its token")
    if (Seq("ietf", "tus").contains(at.dialect)) {
      val h = opened(at, client)
      at.afresh()
      at.length = Some(WHOLE)
      h.put(stream())
      arrived(at, "by the session")
      sure(0 < num(h.info().get("status")) && !h.info().containsKey("answer"), text(h.info()))
      // One that holds some bytes, and does not say of how many.
      at.length = None
      at.afresh()
      halved(at, client)
      val other = opened(at, client)
      refused("binary_source_refused")(other.put(stream()))
    }
  }

  private def sendFailing(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(ONCE)
    val broken = new Let(data().take(400000), new IOException("take-x9Kd2Lm5"))
    val h = opened(at, client)
    val err = refused("binary_source_refused")(h.put(client.binary.stream(broken, size = WHOLE)))
    sure(err.getMessage.contains("failed while it was sent"), err.getMessage)
    sure(!quoted(err).contains("take-x9Kd2Lm5"), quoted(err))
    val token = dumped(h.token())
    val grain = GRAIN.getOrElse(at.dialect, 1)
    expect(STEP / grain * grain, num(token.get("offset")))
    until(num(token.get("offset")) <= at.session(1).at)
    at.plan()
    opened(at, s.client(STEPS)).put(data(), om("resume" -> token))
    arrived(at)
  }

  private def sendSpent(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(STEPS)
    val h = opened(at, client)
    at.keeps(1, 1000).breaks(1, LOSE)
    refused("binary_source_spent") {
      h.put(client.binary.stream(new ByteArrayInputStream(data()), size = WHOLE))
    }
    val token = dumped(h.token())
    at.plan()
    opened(at, s.client(STEPS)).put(data(), om("resume" -> token))
    arrived(at)
  }

  private def sendBroken(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(merged(STEPS, om("connect" -> I(500), "idle" -> I(500))))
    for (one <- s.sources(client, data()).filter(_.again); how <- Seq("lost", "late", "cut")) {
      val h = opened(at, client)
      at.afresh()
      if ("cut" == how) at.keeps(1, 100000) else at.breaks(1, if ("lost" == how) LOSE else WAIT)
      h.put(one.make())
      arrived(at, one.name + " " + how)
      sure(h.token() == null, one.name + " " + how)
    }
    if ("tus" == at.dialect) {
      // An answer to the last of them that does not say how far it got says nothing.
      val h = opened(at, client)
      at.afresh().breaks((WHOLE + STEP - 1) / STEP, say(204))
      refused("binary_session_conflict")(h.put(data()))
    }
  }

  private def sendThrown(s: LinkSite, at: SessionFar): Unit = {
    val client = wrapped(s.client(ONCE)) { (fetch, ctx, url, fetchdef) =>
      if (appends(fetchdef)) throw new IllegalStateException("take-lost")
      fetch(ctx, url, fetchdef)
    }
    val h = opened(at, client)
    val err = SdkBinaryTestMain.refused(h.put(data()))
    sure(err.getMessage.contains("take-lost"), err.getMessage)
    sure(h.token() != null, "no token")
  }

  private def sendLate(s: LinkSite, at: SessionFar): Unit =
    for (limit <- Seq("connect", "idle")) {
      val h = opened(at, s.client(merged(ONCE, om(limit -> I(500)))))
      at.afresh()
      if ("connect" == limit) s.stores(1)(WAIT) else at.breaks(1, WAIT)
      val err = refused("timeout")(h.put(data()))
      expect(limit, member(err.timeout, "kind"))
      expect(if ("connect" == limit) null else "0", Option(h.token()).map(one => String.valueOf(one.get("offset"))).orNull,
        limit)
      sure(s.far.letGo(1), limit)
    }

  private def sendGivenUp(s: LinkSite, at: SessionFar): Unit = {
    val token = halved(at, s.client(STEPS)).token
    expect(s.url, token.get("url"))
    val other = opened(at, s.client(STEPS))
    at.plan()
    other.put(data(), om("resume" -> token))
    arrived(at)
    expect(0, s.asked().size)
    sure(other.token() == null, "an upload that is done has a token")

    // As it waits for a session that is busy, and before it begins.
    val client = s.client(STEPS)
    val h = opened(at, client)
    at.afresh().breaks(2, s.signalled(say(503, "retry-after" -> "20")))
    val began = System.nanoTime()
    refused("request_aborted")(h.put(data(), ctrl = s.ctrl()))
    sure(System.nanoTime() - began < 10000000000L, "it waited")
    sure(h.token() != null, "no token")
    at.plan()
    s.giveUp()
    refused("request_aborted")(h.put(data(), ctrl = s.ctrl()))
    expect((0, 0), s.counts())
    if (has("stream")) {
      // A source that fails because it is given up on is no failure of its own.
      at.afresh()
      def gives(): Object = {
        s.giveUp()
        new IOException("take")
      }
      val broken = client.binary.stream(new Let(data().take(1000), () => gives()), size = WHOLE)
      refused("request_aborted")(h.put(broken, ctrl = s.ctrl()))
    }
  }

  private def sendLetGo(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(ONCE)
    val bodies = s.bodies(client)
    val tokens = new CopyOnWriteArrayList[JMap[String, Object]]()
    for (one <- s.sources(client, data()).filter(_.sized)) {
      val h = opened(at, client)
      at.afresh()
      h.put(one.make(), ctrl = onProgress(_ => Option(h.token()).foreach(tokens.add)))
    }
    client.binary.abort(tokens.get(0))
    sure(!bodies.isEmpty && bodies.asScala.forall(_.closed), "an answer is held")
    for (leaves <- if (has("stream")) Seq(false, true) else Nil) {
      val own = s.client(ONCE)
      val h = opened(at, own)
      at.afresh()
      wrapped(own) { (fetch, ctx, url, fetchdef) =>
        if (!leaves || !appends(fetchdef)) fetch(ctx, url, fetchdef)
        else {
          fetchdef.get("body").asInstanceOf[InputStream].readNBytes(1000)
          om("status" -> I(400), "statusText" -> "Bad Request", "headers" -> om(), "body" -> "")
        }
      }
      val stream = new Let(data())
      def put(): Object = h.put(own.binary.stream(stream, size = WHOLE))
      if (leaves) refused("binary_source_spent")(put()) else put()
      sure(stream.closed, "the file is held")
    }
  }

  // How many members each list and map has that is reached from a value.
  def sizes(node: Object, at: String): Map[String, Int] = node match {
    case map: JMap[_, _] => map.asScala.foldLeft(Map(at -> map.size)) { case (out, (name, one)) =>
      out ++ sizes(one.asInstanceOf[Object], at + "." + name)
    }
    case some: java.util.Collection[_] => Map(at -> some.size)
    case _ => Map.empty
  }

  private def leaves(s: LinkSite, at: SessionFar): Unit = {
    val on = om(Seq("audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "ratelimit", "retry",
      "telemetry", "timeout").filter(featured).map(_ -> om("active" -> B(true)))*)
    val left = Seq(2, 8).map { steps =>
      val seen = ArrayBuffer[Map[String, Int]]()
      val client = s.client(STEPS, on)
      val h = opened(at, hooked(client)((stage, ctx) => if ("PreDone" == stage) seen += sizes(ctx.out, "out")))
      at.afresh()
      seen.clear()
      h.put(new Array[Byte](steps * STEP))
      seen(0)
    }
    expect(left(0), left(1))
  }

  private def aborted(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(STEPS)
    s.states = Map("expires" -> I(3600))
    val half = halved(at, client)
    sure(half.token.get("expires") != null, text(half.token))
    val other = opened(at, client)
    at.plan().breaks(1, s.signalled(WAIT))
    refused("request_aborted")(other.put(data(), om("resume" -> half.token), s.ctrl()))
    val later = dumped(other.token())
    expect(merged(half.token, om("offset" -> later.get("offset"), "sha256" -> later.get("sha256"))), later)
    sure(half.h.token() != null, "no token")
    at.plan()
    client.binary.abort(half.token)
    expect(Seq("DELETE"), s.took().map(_.method))
    sure(at.session(1).gone, "the session is there")
    bare(s.took()(0), CARRIED*)
    sure(other.token() == null && half.h.token() == null, "a token is left")
    for (none <- Seq(om("entity" -> "link", "slot" -> "none"), om("entity" -> "none", "slot" -> ""),
      om("entity" -> "link", "slot" -> "", "dialect" -> "take"))) {
      refused("binary_resume_invalid")(client.binary.abort(merged(half.token, none)))
    }

    // One of no slot is ended as direct() asks, where the client allows that.
    val held = s.client(options = om("allow" -> om("op" -> jl("load"))))
    val raw = held.direct(om("path" -> "/thing")).get("err").asInstanceOf[Throwable]
    val err = SdkBinaryTestMain.refused(held.binary.abort(merged(half.token, om("entity" -> "link", "slot" -> ""))))
    expect(raw.getMessage, err.getMessage)
  }

  private def openOf(client: ProjectNameSDK): JMap[_, _] = {
    val feature = client.binaryFeature
    val field = feature.getClass.getDeclaredField("open")
    field.setAccessible(true)
    field.get(feature).asInstanceOf[JMap[_, _]]
  }

  // In a function of its own, whose frame holds the entity no longer than it runs.
  private def left(at: SessionFar, client: ProjectNameSDK, n: Int, done: Boolean): WeakReference[Object] = {
    at.site.before = n
    at.afresh()
    val h = if (done) opened(at, client) else halved(at, client).h
    if (done) h.put(data())
    new WeakReference[Object](h.ent)
  }

  private def forgotten(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(STEPS)
    def half(i: Int): Moves = {
      s.before = i
      at.afresh()
      halved(at, client).h
    }
    val first = Seq(half(0), half(1))
    val done = left(at, client, 2, true)
    expect(2, openOf(client).size)
    val gone = left(at, client, 3, false)
    until {
      System.gc()
      done.get() == null && gone.get() == null
    }
    sure(done.get() == null && gone.get() == null, "an entity is held")
    // One that is gone goes from the list as others come: its entity first, then its state.
    val next = Seq(4, 5).map { i =>
      val h = half(i)
      System.gc()
      h
    }
    expect(4, openOf(client).size)
    for (one <- first ++ next) sure(one.token() != null, "no token")
  }

  private def staged(s: LinkSite, at: SessionFar): Unit = {
    val stages = ArrayBuffer[String]()
    val counts = new CopyOnWriteArrayList[Long]()
    val client = hooked(s.client(STEPS))((stage, _) => stages += stage)
    val h = opened(at, client)
    stages.clear()
    h.put(data(), ctrl = onProgress(one => counts.add(num(one.get("count")))))
    expect("PrePoint,PreSpec,PreRequest,PreResponse,PreResult,PreDone", stages.mkString(","))
    expect(counts.asScala.toSeq.sorted, counts.asScala.toSeq)
    expect(WHOLE, counts.get(counts.size - 1))
    // Its token can outlive the call, so the session's URL is a secret of the client's.
    val masked = String.valueOf(client.getUtility().clean(client.getRootCtx(), s.url))
    sure(!masked.contains(CorpusWire.STEM), masked)
  }

  // Runs where the operation that hands the link out has these endpoints.
  private def pointed(s: LinkSite, points: Object*)(run: => Unit): Unit = {
    val op = mapOf(member(member(sub(Config.sharedConfig(), "entity").get(s.ref.entity), "op"), s.ref.op))
    val held = op.put("points", jl(points*))
    try run
    finally op.put("points", held)
  }

  private def unrouted(s: LinkSite, at: SessionFar): Unit = {
    val point = s.ref.point
    val token = halved(at, s.client(STEPS)).token
    val select = sub(point, "select")
    def asking(name: String): Object =
      merged(point, om("select" -> merged(select, om("exist" -> jl((list(select.get("exist")) :+ name)*)))))
    val h = opened(at, s.client(STEPS))
    at.plan()
    pointed(s, asking("quality"), asking("bitrate")) {
      if (0 < s.asks()) refused("point_no_match")(h.put(data()))
      h.put(data(), om("resume" -> token))
    }
    expect(0, s.asked().size)
    arrived(at)
    val asked = s.took()(0)

    for (other <- dialects().find(at.dialect != _)) {
      // An endpoint that states two kinds of session goes on by that of the token.
      val another = merged(s.fact(), om("session" -> other))
      at.afresh()
      val half = halved(at, s.client(STEPS)).token
      pointed(s, merged(point, om("links" -> jl(another, s.fact()))))(h.put(data(), om("resume" -> half)))
      arrived(at)
      expect((asked.method, asked.names), (s.took()(0).method, s.took()(0).names))
      if ("action" == s.ref.kind) {
        // The session of another endpoint of the operation, which no field of the match names.
        val next = merged(point, om("links" -> jl(another), "select" -> merged(select, om("$action" -> "other"))))
        at.plan()
        pointed(s, point, next) {
          refused("binary_resume_invalid")(h.put(data(), om("resume" -> merged(token, om("dialect" -> other)))))
        }
        expect((0, 0), s.counts())
      }
    }
  }

  private def resumed(s: LinkSite, at: SessionFar): Unit = {
    val token = halved(at, s.client(STEPS)).token
    val client = s.client()
    at.plan()
    for (entity <- sub(Config.sharedConfig(), "entity").keySet.asScala.toSeq.sorted) {
      val ent = SdkBinaryTestMain.entity(client, entity)
      for (resume <- ent.getClass.getMethods.find("resume" == _.getName)) {
        val args = merged(token, om("entity" -> entity)) +: Seq.fill(resume.getParameterCount - 1)(null)
        refused("binary_resume_invalid")(SdkBinaryTestMain.call(ent, "resume", args*))
      }
    }
    expect((0, 0), s.counts())
  }

  private def spoilt(s: LinkSite, at: SessionFar): Unit = {
    val half = halved(at, s.client(STEPS))
    val names = Set("binary$", "entity", "slot", "dialect", "match", "url", "size", "offset", "sha256")
    expect(names, half.h.token().keySet.asScala.toSet)
    val client = s.client(ONCE)
    val h = opened(at, client)
    // One of a session that was handed out with bytes in it has no digest of them.
    refused("binary_session_conflict")(h.put(data()))
    expect(names - "sha256", h.token().keySet.asScala.toSet)
    FarSite.spoils(half.token)(given0 => h.put(data(), om("resume" -> given0)))
    FarSite.spoils(half.token)(client.binary.abort(_))
  }

  private def sendNothing(s: LinkSite, at: SessionFar): Unit = {
    val client = s.client(ONCE)
    val h = opened(at, client)
    at.afresh().breaks(1, say(500))
    expect(500, SdkBinaryTestMain.refused(h.put(data())).status)
    client.binary.abort(h.token())
    expect(Seq("PUT 0", "PUT 262144", "DELETE 0"),
      s.took().map(req => req.method + " " + req.headers.getOrElse("content-length", null)))
    s.took().foreach(bare(_, CARRIED*))
  }

  private def sendAtOnce(s: LinkSite, at: SessionFar): Unit = if (0 < s.asks()) {
    val client = s.client(STEPS)
    atOnce(Seq.fill(4)(opened(at, client)).map(h => () => h.put(data())))
    for (i <- 1 to 4) expect(sum(data()), at.session(i).sum(), "the session of link " + i)
  }

  private def inSlot(s: LinkSite, client: ProjectNameSDK): Unit = {
    expect(WHOLE, num(s.slot(client).get("size")))
    expect("\"" + sum(data()).split(" ")(1).take(32) + "\"", s.slot(client).get("etag"))
  }

  private def mocked(s: LinkSite, at: SessionFar): Unit = {
    val client = s.offline()
    opened(at, client).put(data(), om("chunk" -> I(STEP)))
    inSlot(s, client)

    val came = new AtomicInteger()
    wrapped(client) { (fetch, ctx, url, fetchdef) =>
      if (appends(fetchdef) && 2 == came.incrementAndGet()) s.giveUp()
      fetch(ctx, url, fetchdef)
    }
    val h = opened(at, client)
    refused("request_aborted")(h.put(data(), om("chunk" -> I(STEP)), s.ctrl()))
    val token = dumped(h.token())
    client.binary.abort(token)
    expect(404, refused("binary_session_expired")(h.put(data(), om("resume" -> token))).status)
  }

  private def mockedOnce(s: LinkSite, at: SessionFar): Unit = {
    val client = s.offline()
    val h = opened(at, client)
    def put(url: String, dialect: String): Object =
      new Moves(null, client.binary.link(url, om("session" -> dialect))).put(data(), om("chunk" -> I(STEP)))
    val url = String.valueOf(h.link("write").get("url"))
    expect(1 == s.asks(), url != h.link("write").get("url"))
    for (other <- Seq("https://files.example.test/take", url.takeWhile(_ != '?'), url.replace("/p1/", "/p2/"),
      url.replace("expires=", "expires=9"), url.replace("upload=", "upload=9"))) {
      expect(404, refused("binary_session_expired")(put(other, at.dialect)).status, other)
    }
    for (other <- dialects() if at.dialect != other) refused("binary_session_expired")(put(url, other))
    put(url, at.dialect)
    inSlot(s, client)
    refused(if ("graph" == at.dialect) "binary_session_expired" else "binary_session_conflict")(put(url, at.dialect))
    expect((0, 0), s.counts())
  }

  private def own(s: LinkSite, at: SessionFar): Unit = {
    val by = s.own(s.client(STEPS), "session" -> at.dialect)
    at.breaks(2, s.signalled(WAIT))
    val err = refused("request_aborted")(by.put(data(), ctrl = s.ctrl()))
    val token = dumped(by.token())
    expect(s.url, token.get("url"))
    sure(!quoted(err).contains(CorpusWire.STEM), quoted(err))
    at.plan()
    val other = s.own(s.client(STEPS), "session" -> at.dialect)
    sure(other.handle eq other.put(data(), om("resume" -> token)), "it answers another link")
    arrived(at)
    expect(0, s.asked().size)
    expect(WHOLE, num(other.info().get("size")))
    refused("binary_link_refused")(other.bytes())
  }
}
