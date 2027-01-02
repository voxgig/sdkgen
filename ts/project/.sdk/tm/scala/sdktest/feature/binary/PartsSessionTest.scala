// A file that an entity sends in numbered parts, beyond its shared cases: what data cannot
// say. Streams and files on a disk, real sockets, a call that is given up on, threads,
// memory, and what a program runs by hand in test mode.
// Run: scala-cli run . --main-class SdkPartsSessionTestMain

import java.io.{ByteArrayInputStream, IOException, InputStream}
import java.lang.reflect.Modifier
import java.nio.file.{Files, Path}
import java.util.{Base64, Collections, IdentityHashMap, LinkedHashMap, Map => JMap}
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

import scala.collection.mutable.ArrayBuffer
import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{BinarySourceBase, Context, ProjectNameSDK, SdkError}

// A case, what it states of its upload beside the file, and what an upload needs for it.
final class Sending(val name: String, needs: Seq[String] = Nil,
    val states: JMap[String, Object] = SdkTestSupport.om())(val run: PartsSite => Unit) {

  def fits(kind: JMap[String, Object]): Boolean = needs.forall {
    case "formless" => "form" != kind.get("bytes")
    case need if Seq("form", "link").contains(need) => need == kind.get("bytes")
    case need => java.lang.Boolean.TRUE == kind.get(need) || SdkBinaryTestMain.has(need) || CorpusSupport.featured(need)
  }
}

// A file that counts where it is opened.
final class Opens extends BinarySourceBase("counted", null) {
  val at = new CopyOnWriteArrayList[Long]()

  def kind: String = "counted"

  def size: Long = PartsFar.SIZE

  def replayable: Boolean = true

  def open(ctx: Context): InputStream = openAt(ctx, 0)

  override def openAt(ctx: Context, offset: Long): InputStream = {
    at.add(offset)
    new ByteArrayInputStream(PartsFar.tape().drop(offset.toInt))
  }
}

object SdkPartsSessionTestMain {

  import CorpusCase.{list, member, merged, quoted, sub}
  import FarSite.{Let, atOnce, bare, expect, hooked, mock, num, onProgress, refused, sure, until, wrapped}
  import LinkFar.{HUGE, Answer, after, heldBy, say, sum}
  import PartsFar.{LATE, LOST, Own, SHORT, SIZE, ending, tape}
  import PartsUploads.{first, keyOf, kindOf}
  import SdkBinaryTestMain.has
  import SdkLinkSessionTestMain.dumped
  import SdkTestSupport.{B, I, om}

  private val NONE = "this SDK declares no upload in parts"

  private val PART = 1000
  private val SIZES = Seq(1000L, 1000L, 600L)
  private val ONCE = om("session" -> om("attempts" -> I(1)))

  // The size of the parts alone is the case's, so the one that the record states is its own.
  private val SIZE_IN = om("size" -> om("part" -> I(PART), "total" -> "bytes"))

  private val CASES = Seq(
    Sending("each thing that holds a file goes as it is, in requests that state their length")(sendEach),
    Sending("a stream of no size goes by the one that the upload's record states", Seq("stream"), SIZE_IN)(sendUnsized),
    Sending("a file of 64 MB goes in the memory of its parts, and in less where that holds none", Seq("formless"),
      om("file" -> om("size" -> I(HUGE), "part" -> I(4 << 20))))(sendHuge),
    Sending("a part that memory holds is read once, and a larger one each time it goes")(readOnce),
    Sending("a stream goes where its whole alone is over limit.buffer, and where its one part is not",
      Seq("stream"))(sendWithin),
    Sending("each part in a form has the name of the file and its type", Seq("form"))(sendNamed),
    Sending("a part goes again, alone, where its answer is lost, late or cut, as does a completion")(sendBroken),
    Sending("a stream is read once, and a part of it that failed goes again", Seq("stream"))(sendStream),
    Sending("of a stream, the last part alone goes again once the API has lost it", Seq("stream", "held"))(sendLast),
    Sending("a stream whose parts are all there is asked for its size alone, also where the completion failed",
      Seq("stream", "complete"))(sendUnread),
    Sending("a part that the API's list gives without what is null is not missing", Seq("held", "list"))(listNulls),
    Sending("a stream is let go at each end of its upload, and where that is complete before", Seq("stream"))(sendLetGo),
    Sending("a source that breaks ends the upload by its own error, and another goes on from there",
      Seq("stream"))(sendFailing),
    Sending("progress names the part under way and counts whole parts, and a token fits it")(progress),
    Sending("a token names its upload, also where no operation takes the key")(named),
    Sending("a token with something else in the place of a member is refused as a token")(spoilt),
    Sending("a call that fails leaves the upload as it was")(failed),
    Sending("an upload that another entity loads goes on with what the path of that load has", Seq("loads"))(loaded),
    Sending("a size that the upload's record alone states is loaded once, before a part goes", Seq("stream", "loads"),
      SIZE_IN)(loadSize),
    Sending("a link is asked for with each part, whatever the upload's own record holds",
      Seq("link", "reads", "loads"))(askEach),
    Sending("a call given up on ends with the request under way, and leaves a token to go on by")(sendGivenUp),
    Sending("the retry feature sends a part again by itself, which the upload does not count", Seq("retry"))(retried),
    Sending("explain has what ended an upload")(explained),
    Sending("what an upload leaves on its client and its calls does not grow with its parts", Nil,
      om("file" -> om("size" -> I(SIZE), "part" -> I(100))))(leaves),
    Sending("a plugin that an upload needs is named before any request, and no other is needed")(needed),
    Sending("a hash that the completion alone states needs its plugin before anything is loaded",
      Seq("digest", "complete", "loads"), om("size" -> om("part" -> "limits.part"),
        "session" -> om("complete" -> om("fields" -> om("x-sum" -> "{sha256}")))))(neededFirst),
    Sending("uploads of one client, each begun in the midst of another or all at once, do not mix")(nested),
    Sending("in test mode a stream goes in parts to the slot that its upload is for, beside another",
      Seq("stream"))(mocked),
    Sending("in test mode a call of the same operations by hand is answered as any, and changes no upload")(mockedByHand),
    Sending("in test mode an upload that is given up as the bytes of a part come is no file", Seq("abort"))(mockedGivenUp),
    Sending("in test mode a part that the mock has lost goes again, and no other", Seq("held"))(mockedLost),
    Sending("in test mode an upload is its entity's, and another's with its key changes nothing of it")(mockedApart))

  private val LACKING = Sending("an upload is refused for the plugin that this SDK lacks")(lacking)

  // Every case on each upload, or the one of a plugin that the upload lacks here.
  private def cases(): Seq[(String, () => Unit)] = PartsSite.uploads().flatMap { entity =>
    val ones = if (PartsSite.lacks(entity).isEmpty) CASES.filter(_.fits(kindOf(entity))) else Seq(LACKING)
    ones.map { one =>
      val kase = merged(om("file" -> om("size" -> I(SIZE), "part" -> I(PART))), one.states)
      (entity + ": " + one.name, () => PartsSite.on(entity, kase)(one.run))
    }
  }

  def main(args: Array[String]): Unit = {
    val sound =
      try FarSite.runBlock("uploads in parts", if (PartsSite.uploads().isEmpty) NONE else null, cases())
      finally SdkBinaryTestMain.removeAll()
    if (!sound) System.exit(1)
  }

  private def digest(data: Array[Byte]): String =
    Base64.getEncoder.encodeToString(LinkFar.sha256().digest(data))

  private def stream(client: ProjectNameSDK, file: Array[Byte]): Object =
    client.binary.stream(new ByteArrayInputStream(file), size = file.length.toLong)

  private def buffered(size: Int): JMap[String, Object] = om("limit" -> om("buffer" -> I(size)))

  // Sends a file whose requests are to be these, after which the API has it whole.
  private def sends(s: PartsSite, up: Up, source: Object, want: Seq[String], ctrl: JMap[String, Object] = null): Unit = {
    up.send(source, ctrl)
    expect(want, s.roles())
    expect(sum(tape(s.size)), sum(s.parts.last().file()))
  }

  // Holds a refusal to its code, to what it names, and to the requests before it.
  private def refuses(s: PartsSite, code: String, naming: String, want: Seq[String])(call: => Any): SdkError = {
    val err = refused(code)(call)
    sure(err.getMessage.contains(naming), err.getMessage)
    expect(want, s.roles())
    err
  }

  private def ends(status: Int)(call: => Any): SdkError = {
    val err = SdkBinaryTestMain.refused(call)
    expect(status, err.status, err.getMessage)
    err
  }

  // Holds a token to how far its upload came.
  private def cameTo(token: JMap[String, Object], offset: Int): Unit = {
    expect(offset, num(token.get("offset")))
    expect(digest(tape(offset)), token.get("sha256"))
  }

  // Holds the file in the slot that an upload is for, of the record beside where it names one.
  private def inSlot(s: PartsSite, client: ProjectNameSDK, up: Up, beside: String, file: Array[Byte]): Unit = {
    val slot = sub(s.facts(), "slot")
    val of = String.valueOf(slot.getOrDefault("entity", s.entity))
    val id = if (of == s.entity) String.valueOf(up.data().get(keyOf(of).field)) else beside
    val held = member(member(member(mock(client).slots(), of), id), String.valueOf(slot.get("action")))
    expect(file.length, num(member(held, "size")))
    expect("\"" + sum(file).split(" ")(1).take(32) + "\"", member(held, "etag"))
  }

  // Runs what a case does as the nth request with a part's bytes comes, and counts those.
  private def meeting(client: ProjectNameSDK, nth: Int)(does: => Unit): AtomicInteger = {
    val met = new AtomicInteger()
    wrapped(client) { (fetch, ctx, url, fetchdef) =>
      val part = fetchdef.get("body") != null && "write" == member(fetchdef.get("transfer"), "direction")
      if (part && nth == met.incrementAndGet()) does
      fetch(ctx, url, fetchdef)
    }
    met
  }

  private def plugins(client: ProjectNameSDK): JMap[String, Object] = {
    val field = client.binaryFeature.getClass.getDeclaredField("plugins")
    field.setAccessible(true)
    field.get(client.binaryFeature).asInstanceOf[JMap[String, Object]]
  }

  // How many members the maps, the lists and the objects of the SDK have that are reached
  // from a value, by the way to each. A map's keys can be its own, as those of a call are.
  private def sizes(value: Any): Map[String, Int] = {
    val seen = Collections.newSetFromMap(new IdentityHashMap[Any, java.lang.Boolean]())
    val out = new LinkedHashMap[String, Int]()
    def own(kind: Class[?]): Boolean =
      kind != null && kind.getName.startsWith("SCALAPACKAGE.") && !kind.isSynthetic && !kind.isEnum
    def visit(value: Any, at: String): Unit = {
      val members: Seq[Any] = value match {
        case map: JMap[_, _] => new java.util.ArrayList[Any](map.values).asScala.toSeq
        case some: java.util.Collection[_] => new java.util.ArrayList[Any](some).asScala.toSeq
        case map: collection.Map[_, _] => map.values.toSeq
        case some: collection.Iterable[_] => some.toSeq
        case _ => Nil
      }
      if (value != null && (members.nonEmpty || own(value.getClass)) && seen.add(value)) {
        out.merge(at, members.size, _ + _)
        members.foreach(visit(_, at + ".*"))
        for (kind <- Iterator.iterate[Class[?]](value.getClass)(_.getSuperclass).takeWhile(own);
          field <- kind.getDeclaredFields if !Modifier.isStatic(field.getModifiers)) {
          field.setAccessible(true)
          visit(field.get(value), at + "." + field.getName)
        }
      }
    }
    visit(value, "")
    out.asScala.toMap
  }

  private def lacking(s: PartsSite): Unit = {
    val up = s.opened(s.client())
    refuses(s, "binary_feature_inactive", PartsSite.lacks(s.entity).head, Nil)(up.send(tape()))
  }

  private def sendEach(s: PartsSite): Unit = {
    val client = s.client()
    for (one <- s.sources(client, tape())) {
      val up = s.opened(client)
      if (!one.sized) refuses(s, "binary_source_refused", "size", Nil)(up.send(one.make()))
      else {
        sends(s, up, one.make(), s.flow(3))
        expect(SIZES, s.parts.last().sizes(), one.name)
        val lengths = s.parts.requests().take(3).map(_.headers.getOrElse("content-length", "-1").toLong)
        sure(if ("form" == s.kind().get("bytes")) !lengths.contains(-1L) else SIZES == lengths, one.name + lengths)
        s.took().foreach(bare(_, "content-length", "content-type"))
      }
    }
  }

  private def sendUnsized(s: PartsSite): Unit = {
    val client = s.client()
    val up = s.opened(client)
    // An API can write a whole number with a point.
    up.ent.data(merged(up.data(), om("bytes" -> java.lang.Double.valueOf(SIZE.toDouble))))
    sends(s, up, client.binary.stream(new ByteArrayInputStream(tape())), s.flow(3))
  }

  private def sendHuge(s: PartsSite): Unit = {
    val whole = sum(LinkFar.pieces(HUGE.toLong))
    val path = s.huge()
    for (buffer <- Seq(16 << 20, 1 << 20); from <- Seq("fs", "stream")) {
      // What a stream sends has to fit the memory for it, since it cannot be read again.
      if (has(from) && ("fs" == from || s.part <= buffer)) {
        val client = s.client(options = buffered(buffer))
        val up = s.opened(client)
        val source = if ("fs" == from) client.binary.path(path)
          else client.binary.stream(LinkFar.pieces(HUGE.toLong), size = HUGE.toLong)
        val held = heldBy { up.send(source) }
        expect(s.flow(16), s.roles())
        expect(whole, s.parts.last().sum(), from)
        sure(held < (if (buffer < s.part) 8 << 20 else 24 << 20), from + " held " + held)
      }
    }
    Files.delete(Path.of(path))
  }

  private def readOnce(s: PartsSite): Unit =
    for (buffer <- Seq(PART, PART - 1)) {
      val client = s.client(options = buffered(buffer))
      val source = new Opens
      val up = s.opened(client)
      s.refusing(500, "part", 2)
      sends(s, up, source, s.flow(4))
      val opens = source.at.asScala.count(PART == _)
      sure(if (PART == buffer) 1 == opens else 1 < opens, buffer.toString + ": " + source.at)
      if (PART != buffer && has("stream")) {
        val other = s.opened(client)
        refuses(s, "binary_source_refused", "raise it", Nil)(other.send(stream(client, tape())))
      }
    }

  private def sendWithin(s: PartsSite): Unit =
    for ((buffer, size) <- Seq((PART, SIZE), (PART - 1, 600))) {
      val client = s.client(options = buffered(buffer))
      s.size = size
      sends(s, s.opened(client), stream(client, tape(size)), s.flow(1 + size / PART))
    }

  private def sendNamed(s: PartsSite): Unit = {
    val path = Files.write(s.dir.resolve("tape.wav"), tape()).toString
    for (buffer <- Seq(PART, PART - 1)) {
      val client = s.client(options = buffered(buffer))
      val onDisk = if (has("fs")) Seq(client.binary.path(path, mediaType = "audio/wav")) else Nil
      for (file <- client.binary.bytes(tape(), "tape.wav", "audio/wav") +: onDisk) {
        sends(s, s.opened(client), file, s.flow(3))
        expect(Seq.fill(3)(("tape.wav", "audio/wav")), s.parts.names())
      }
    }
  }

  private def sendBroken(s: PartsSite): Unit = {
    val client = s.client(om("connect" -> I(500), "idle" -> I(500)))
    // What a storage says beside its headers is not read, nor is a late completion waited for
    // any longer than a part.
    val cut = if ("link" == s.kind().get("bytes")) Nil else Seq("part" -> SHORT)
    val whole = if (s.does("complete")) Seq("complete" -> LOST, "complete" -> SHORT) else Nil
    for ((role, how) <- Seq("part" -> LOST, "part" -> LATE) ++ cut ++ whole) {
      val up = s.opened(client)
      s.rule(role, if ("part" == role) 2 else 1)(ending(how))
      sends(s, up, tape(), if ("part" == role) s.flow(4) else s.flow(3) :+ role)
      expect(SIZES, s.parts.last().sizes())
      cameTo(up.token(), SIZE)
    }
  }

  private def sendStream(s: PartsSite): Unit = {
    val client = s.client()
    val up = s.opened(client)
    s.refusing(503, "part", 2, 4)
    sends(s, up, stream(client, tape()), s.flow(5))
    cameTo(up.token(), SIZE)
  }

  // The API loses a part before its nth answer to a completion, those before which fail for now.
  private def losing(s: PartsSite, index: Int, nth: Int): Unit = {
    s.plan()
    for (i <- 1 until nth) s.rule("complete", i)(_ => say(500))
    s.rule("complete", nth)(s.parts.dropping(index))
  }

  private def sendLast(s: PartsSite): Unit = {
    val client = s.client()
    for (nth <- 1 to 2) {
      val up = s.opened(client)
      losing(s, 2, nth)
      sends(s, up, stream(client, tape()),
        s.flow(3) ++ Seq.fill(nth - 1)("complete") ++ Seq("held", "part", "complete"))
    }
    val up = s.opened(client)
    losing(s, 1, 1)
    val err = refuses(s, "binary_parts_incomplete", "stream", s.flow(3) :+ "held") {
      up.send(stream(client, tape()))
    }
    expect(400, err.status)
    val cause = err.getCause.asInstanceOf[SdkError]
    expect(("request_status", 400), (cause.code, cause.status))
  }

  private def sendUnread(s: PartsSite): Unit = {
    val up = s.opened(s.client(ONCE))
    s.refusing(500, "complete", 1)
    refuses(s, "request_status", "500", s.flow(3))(up.send(tape()))
    cameTo(up.token(), SIZE)
    val client = s.client()
    val by = s.fresh(client).resume(dumped(up.token()))
    s.refusing(500, "complete", 1)
    // A hash of the whole file takes the bytes as well.
    val hashed = sub(sub(s.facts(), "complete"), "fields").values.asScala
      .exists(one => "\\{(md5|sha\\d+)".r.findFirstIn(String.valueOf(one)).isDefined)
    val unread = client.binary.stream(new Let(new IOException("it is read")), size = SIZE)
    sends(s, by, if (hashed) stream(client, tape()) else unread, Seq("complete", "complete"))
  }

  private def listNulls(s: PartsSite): Unit = {
    s.more = om("kind" -> "part", "until" -> null)
    val up = s.opened(s.client())
    s.rule("complete", 1)(s.parts.dropping(1))
    sends(s, up, tape(), s.flow(3) ++ Seq("held", "part", "complete"))
  }

  private def sendLetGo(s: PartsSite): Unit = {
    val client = s.client()
    val up = s.opened(client)
    for (time <- 1 to 2) {
      val file = new Let(tape())
      sends(s, up, client.binary.stream(file, size = SIZE), s.flow(3))
      sure(file.closed, "time " + time)
    }
    val other = s.opened(client)
    val file = new Let(tape())
    s.refusing(422, "part", 1, 2)
    ends(422)(other.send(client.binary.stream(file, size = SIZE)))
    sure(file.closed, "the file is held")
  }

  private def sendFailing(s: PartsSite): Unit = {
    val client = s.client()
    val broken = new Let(tape(700), tape().slice(700, 1400), new IOException("tape-x9Kd2Lm5"))
    val up = s.opened(client)
    val err = refuses(s, "binary_source_refused", "", Seq("part")) {
      up.send(client.binary.stream(broken, size = SIZE))
    }
    sure(!quoted(err).contains("tape-x9Kd2Lm5"), quoted(err))
    val token = dumped(up.token())
    cameTo(token, PART)
    val by = s.fresh(client).resume(token)
    s.plan()
    sends(s, by, stream(client, tape()), s.flow(2))
    val other = s.opened(client)
    refuses(s, "binary_source_refused", "", Seq("part")) {
      other.send(client.binary.stream(new ByteArrayInputStream(tape(1500)), size = SIZE))
    }
  }

  private def progress(s: PartsSite): Unit = {
    val up = s.opened(s.client())
    val seen = ArrayBuffer[Seq[Option[Long]]]()
    val ctrl = onProgress { at =>
      val token = up.token()
      seen += Seq(at.get("part"), at.get("attempt"), at.get("count"), at.get("total"), token.get("offset"))
        .map(Option(_).map(num)) :+ Some(list(token.get("parts")).size.toLong)
    }
    s.refusing(500, "part", 2)
    sends(s, up, tape(), s.flow(4), ctrl)
    val want = Seq((0L, 1L), (1L, 1L), (1L, 2L), (2L, 2L)).map { case (n, attempt) =>
      Seq(first(s.entity) + n, attempt, n * PART, SIZE.toLong, n * PART, if (s.does("list")) n else 0L).map(Option(_))
    }
    expect(want, seen.filter(_.head.isDefined).toSeq)
    expect(Seq(None, Some(SIZE), Some(SIZE), Some(SIZE)), Seq(0, 2, 3, 4).map(seen.last))
  }

  private def named(s: PartsSite): Unit = s.restated { facts =>
    val part = merged(facts.get("part"))
    Seq("args", "fields").foreach(part.remove)
    facts.put("part", part)
    Seq("complete", "abort", "held", "loads").foreach(facts.remove)
  } {
    val client = s.client()
    val token = s.opened(client).token()
    val name = keyOf(s.entity).name
    expect(s.parts.last().id, member(token.get("match"), name))
    expect(s.parts.last().id, s.fresh(client).resume(token).found().get(name))
  }

  private def spoilt(s: PartsSite): Unit = {
    val client = s.client(ONCE)
    val up = s.opened(client)
    s.refusing(422, "part", 2, 3)
    ends(422)(up.send(tape()))
    s.plan()
    FarSite.spoils(dumped(up.token()))(given0 => s.fresh(client).resume(given0).send(tape()))
  }

  private def failed(s: PartsSite): Unit = {
    val up = s.opened(s.client())
    s.refusing(422, "part", 2, 3)
    ends(422)(up.send(tape()))
    val token = up.token()
    cameTo(token, PART)
    s.refusing(422, "open", 1)
    refuses(s, "request_status", "422", Seq("open"))(up.run("create", s.opening))
    expect(token, up.token())
    s.plan()
    // Its parts keep their size, whatever chunk says from here on.
    up.send(tape(), opts = om("chunk" -> I(300)))
    expect(s.flow(2), s.roles())
    expect(sum(tape()), sum(s.parts.last().file()))
  }

  private def loaded(s: PartsSite): Unit = {
    // The record says nothing of what it was loaded by.
    s.tells = om("load" -> om(s.loadedBy().keySet.asScala.toSeq.map(_ -> null)*))
    val client = s.client()
    s.opened(client)
    val up = s.loaded(client)
    val found = up.found()
    expect(found, s.fresh(client).resume(up.token()).found())
    sends(s, up, tape(), s.flow(3))
    expect(found, up.found())
  }

  private def loadSize(s: PartsSite): Unit = {
    s.tells = om("load" -> om("bytes" -> I(SIZE)))
    val client = s.client()
    val up = s.opened(client)
    s.refusing(500, "part", 1)
    sends(s, up, client.binary.stream(new ByteArrayInputStream(tape())), "load" +: s.flow(4))
  }

  private def askEach(s: PartsSite): Unit = s.handingOut {
    sends(s, s.opened(s.client()), tape(), s.flow(3))
    expect(3, s.took().size)
  }

  private def sendGivenUp(s: PartsSite): Unit = {
    val client = s.client()
    val busy: Own = _ => s.soon(say(503, "retry-after" -> "20"))
    val accepted: Own = _ => s.soon(say(202, "retry-after" -> "20"))
    val under: Own = (usual: Answer) => s.signalled(after(500, usual))
    // Each is at the nth request of a kind, and has its upload come so far.
    val ofParts = Seq(("part", 2, PART, under), ("part", 2, PART, busy))
    val ofWhole = if (s.does("complete")) Seq(("complete", 1, SIZE, busy), ("complete", 1, SIZE, accepted)) else Nil
    for ((role, nth, offset, how) <- ofParts ++ ofWhole) {
      val up = s.opened(client)
      s.rule(role, nth)(how)
      val began = System.nanoTime()
      refused("request_aborted")(up.send(tape(), s.ctrl()))
      sure(System.nanoTime() - began < 10_000_000_000L, "it waits")
      cameTo(up.token(), offset)
      s.plan()
      sends(s, up, tape(), s.flow(if (PART == offset) 2 else 0))
    }
    val up = s.opened(client)
    s.giveUp()
    refuses(s, "request_aborted", "", Nil)(up.send(tape(), s.ctrl()))
  }

  private def retried(s: PartsSite): Unit = {
    val client = s.client(ONCE, om("retry" -> om("active" -> B(true), "delay" -> om("min" -> I(1), "max" -> I(2)))))
    for (one <- s.sources(client, tape()).filter(_.sized)) {
      val up = s.opened(client)
      s.refusing(503, "part", 2)
      sends(s, up, one.make(), s.flow(4))
    }
  }

  private def explained(s: PartsSite): Unit = {
    val up = s.opened(s.client())
    val explain = om("on" -> B(true))
    s.refusing(422, "part", 1, 2)
    val err = ends(422)(up.send(tape(), om("explain" -> explain)))
    expect(err.getMessage, member(explain.get("err"), "message"))
  }

  private def leaves(s: PartsSite): Unit = {
    val made = Seq(3, 12).map { many =>
      val left = new CopyOnWriteArrayList[Map[String, Int]]()
      val client = hooked(s.client()) { (stage, ctx) =>
        if ("PreDone" == stage) left.add(SdkLinkSessionTestMain.sizes(ctx.out, "out"))
      }
      s.size = s.part * many
      val up = s.opened(client)
      left.clear()
      sends(s, up, tape(s.size), s.flow(many))
      (client, left.get(many - 1))
    }
    expect(made(0)._2, made(1)._2)
    // What a call alone holds goes with the collector.
    until {
      System.gc()
      sizes(made(0)._1) == sizes(made(1)._1)
    }
    expect(sizes(made(0)._1), sizes(made(1)._1))
  }

  private def needed(s: PartsSite): Unit = {
    val token = s.opened(s.client()).token()
    for (name <- Seq("session-parts", "digest", "indirect")) {
      val client = s.client()
      val up = s.opened(client)
      plugins(client).remove(name)
      if ("session-parts" != name && !list(s.kind().get("plugins")).contains(name)) sends(s, up, tape(), s.flow(3))
      else {
        val more = if ("session-parts" != name) Nil
          else Seq[() => Any](() => up.token(), () => s.fresh(client).resume(token))
        for (call <- (() => up.send(tape())) +: more) refuses(s, "binary_feature_inactive", name, Nil)(call())
      }
    }
  }

  private def neededFirst(s: PartsSite): Unit = {
    val client = s.client()
    val up = s.opened(client)
    val record = merged(up.data())
    record.remove("limits")
    up.ent.data(record)
    val digest = plugins(client).remove("digest")
    refuses(s, "binary_feature_inactive", "digest", Nil)(up.send(tape()))
    plugins(client).put("digest", digest)
    sends(s, up, tape(), "load" +: s.flow(3))
  }

  // Each of these uploads begins the next once its first part is there.
  private def begun(ups: Seq[Up]): Unit = {
    val wrong = ArrayBuffer[Exception]()
    var more = 1 < ups.size
    ups.head.send(tape(), onProgress { at =>
      if (more && PART == num(at.get("count"))) {
        more = false
        try begun(ups.tail)
        catch { case err: Exception => wrong += err }
      }
    })
    expect(Nil, wrong.toList)
    sure(!more, "no upload was begun in its midst")
  }

  private def nested(s: PartsSite): Unit = {
    val client = s.client()
    for (how <- Seq("within", "at once")) {
      val from = s.parts.uploads().size
      val ups = Seq.fill(3)(s.opened(client))
      if ("within" == how) begun(ups) else atOnce(ups.map(up => () => up.send(tape())))
      for ((up, i) <- ups.zipWithIndex) {
        cameTo(up.token(), SIZE)
        expect(sum(tape()), sum(s.parts.uploads()(from + i).file()), how)
      }
    }
  }

  private def mocked(s: PartsSite): Unit = {
    val client = s.offline(om(), "p1", "p2")
    val one = s.opened(client, s.naming("p1"))
    val other = s.opened(client, s.naming("p2"))
    val backwards = tape().reverse
    def rest(): Array[Byte] = {
      other.send(stream(client, backwards))
      tape().drop(1200)
    }
    one.send(client.binary.stream(new Let(tape(1200), () => rest()), size = SIZE))
    inSlot(s, client, one, "p1", tape())
    inSlot(s, client, other, "p2", backwards)
  }

  private def mockedByHand(s: PartsSite): Unit = {
    val client = s.offline(om(), "p1")
    val up = s.opened(client, s.naming("p1"))
    for (role <- Seq("part", "complete")) {
      val op = sub(s.facts(), role)
      if ("create" == op.get("op")) {
        val other = PartsSite.fresh(client, String.valueOf(op.getOrDefault("entity", s.entity)))
        sure(other.ent eq other.run("create", s.byHand(op, up.data())), role)
      }
    }
    sure(mock(client).slots().isEmpty, mock(client).slots())
    up.send(tape())
    inSlot(s, client, up, "p1", tape())
  }

  private def mockedGivenUp(s: PartsSite): Unit = {
    val client = s.offline(om(), "p1")
    val abort = sub(s.facts(), "abort")
    val up = s.opened(client, s.naming("p1"))
    meeting(client, 2) {
      val other = s.fresh(client)
      other.ent.data(up.data())
      other.run(String.valueOf(abort.get("op")),
        if (abort.get("action") == null) om() else om("$action" -> abort.get("action")))
    }
    refused("binary_session_expired")(up.send(tape()))
    sure(mock(client).slots().isEmpty, mock(client).slots())
  }

  private def mockedLost(s: PartsSite): Unit = {
    val client = s.offline(om(), "p1")
    val up = s.opened(client, s.naming("p1"))
    val met = meeting(client, 3) {
      mock(client).parts.values.asScala.filter(_ != null).foreach(_.set(1, om()))
    }
    up.send(tape())
    expect(4, met.get)
    inSlot(s, client, up, "p1", tape())
  }

  private def mockedApart(s: PartsSite): Unit = {
    val client = s.offline(ONCE, "p1")
    val up = s.opened(client, s.naming("p1"))
    meeting(client, 2)(throw new RuntimeException("the connection was lost"))
    SdkBinaryTestMain.refused(up.send(tape()))
    s.openOthers(client, up.data().get(keyOf(s.entity).field))
    up.send(tape())
    inSlot(s, client, up, "p1", tape())
  }
}
