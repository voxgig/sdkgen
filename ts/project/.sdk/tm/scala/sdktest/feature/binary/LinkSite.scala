// What a case of a file that goes by a link has of its own: what the far ends answer, and
// the clients and handles that it makes.

import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.nio.file.Path
import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.{CompletableFuture, CopyOnWriteArrayList}
import java.util.concurrent.atomic.AtomicInteger

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{ProjectNameSDK, SdkEntity}

// An entity, and the handle of a slot or a link that moves its file.
final class Moves(val ent: SdkEntity, val handle: Object) {

  import SdkBinaryTestMain.call

  type Opts = JMap[String, Object]

  def bytes(ctrl: Opts = null, opts: Opts = null): Array[Byte] =
    call(handle, "bytes", opts, ctrl).asInstanceOf[Array[Byte]]

  def stream(): InputStream = call(handle, "stream", null, null).asInstanceOf[InputStream]

  def open(): InputStream = call(handle, "open", null, null).asInstanceOf[InputStream]

  def pipe(sink: Object): Object = call(handle, "pipe", sink, null, null)

  def save(path: Path, opts: Opts = null, ctrl: Opts = null): Object =
    call(handle, "save", path.toString, opts, ctrl)

  def saveInto(dir: Object): Object = call(handle, "saveInto", dir, null, null)

  def put(source: Object, opts: Opts = null, ctrl: Opts = null): Object = call(handle, "put", source, opts, ctrl)

  def link(way: String): Opts = call(handle, "link", way, null, null).asInstanceOf[Opts]

  def info(): Opts = call(handle, "info").asInstanceOf[Opts]

  def token(): Opts = call(handle, "token").asInstanceOf[Opts]
}

// With no slot there is the storage alone, and `url` is a link at it that no operation
// handed out.
final class LinkSite(val ref: LinkSlot) extends FarSite {

  import CorpusCase.{list, member, merged, signature, sub}
  import FarSite.{Let, mock, wrapped}
  import LinkFar.{Answer, ETAG, Req, file}
  import LinkSite.{CANARY, PART, moves, said}
  import SdkBinaryTestMain.{entityPoints, params, slotName}
  import SdkTestSupport.{B, jl, om}

  val url: String = far.far + "/files/take?sig=" + signature(1)

  // What each link states beside its URL, or in its place, with `#SIG` for its signature.
  @volatile var states: Map[String, Object] = Map.empty

  // How many links were handed out before those of a plan.
  @volatile var before = 0

  // The storage's answers, where a case has its own kind of them.
  @volatile var store: Answer = gives
  private val links = new AtomicInteger()

  override def keep(req: Req): Unit = store(req)

  def fact(): Object = list(ref.point.get("links")).find(link => ref.slot == member(link, "slot")).get

  // The usual answers from here on, and nothing has come yet.
  def plan(): LinkSite = {
    far.plan()
    signal = new CompletableFuture[Object]()
    links.set(before)
    this
  }

  // What the API does with its nth request of this plan, or with any for 0.
  def api(nth: Int)(answer: Answer): LinkSite = {
    far.rule(false, nth, answer)
    this
  }

  def stores(nth: Int)(answer: Answer): LinkSite = {
    far.rule(true, nth, answer)
    this
  }

  def asked(): Seq[Req] = far.asked()

  def took(): Seq[Req] = far.took()

  // How many requests came to the API, and to the storage.
  def counts(): (Int, Int) = (asked().size, took().size)

  // The links that the storage was asked by, as the number in each one's signature.
  def sigs(): String = took().map(_.url.split(CorpusWire.STEM, 2)(1)).mkString(",")

  // How often the API is asked for a link: never where the record has it already.
  def asks(): Int = if ("record" == ref.kind) 0 else 1

  // The API's usual answer: that of the operation that ends a write, or of the one that
  // hands a link out, with each part of the link where the model says that it stands.
  override def hand(req: Req): Unit = {
    val end = sub(fact(), "complete")
    val ends = entityPoints(ref.entity, String.valueOf(end.get("op"))).find(point =>
      end.getOrDefault("action", "") == slotName(point) && req.method == point.get("method") &&
        req.url.takeWhile(_ != '?') == path(point))
    if (ends.isDefined) return said(req, ends.get, merged(om("id" -> "p1"), params(ends.get)), om())
    val sig = signature(links.incrementAndGet())
    val record = merged(om("id" -> "p1"), params(ref.point))
    val headers = om()
    for ((name, value) <- Map[String, Object]("url" -> (far.far + "/files/take?sig=#SIG")) ++ states) {
      val stated = value match {
        case text: String => text.replace("#SIG", sig)
        case other => other
      }
      member(fact(), name) match {
        case at: String if at.startsWith("header:") => headers.put(at.substring(7), stated)
        case at: String => SdkTestSupport.place(record, at, stated, true)
        case _ =>
      }
    }
    said(req, ref.point, if ("list" == ref.op) jl(record) else record, headers)
  }

  private def path(point: JMap[String, Object]): String =
    list(point.get("parts")).map(part => "/" + (if (String.valueOf(part).startsWith("{")) "p1" else part)).mkString

  // The storage's usual answer: to a GET the file, or the part of it that is asked for.
  def gives(req: Req): Unit = {
    val media = if (ref == null) null else member(fact(), "media")
    val headers = Map[String, Any]("etag" -> ETAG, "content-type" -> (if (media == null) "*/*" else String.valueOf(media))
      .replace("*/*", "application/octet-stream").replace("/*", "/x-take"),
      "content-disposition" -> "attachment; filename=\"take.bin\"")
    val held = file()
    if ("GET" != req.method) req.reply(200, Map("etag" -> ETAG), Array.emptyByteArray)
    else req.headers.getOrElse("range", "") match {
      case PART(from, to) => req.reply(206, headers + ("content-range" -> s"bytes $from-$to/${held.length}"),
        held.slice(from.toInt, to.toInt + 1))
      case _ => req.reply(200, headers, held)
    }
  }

  // A project can start `retry`, so it is off where a case does not ask for it.
  def client(binary: JMap[String, Object] = om(), feature: JMap[String, Object] = om(),
      options: JMap[String, Object] = om()): ProjectNameSDK = {
    val retry = if (CorpusSupport.featured("retry")) om("retry" -> om("active" -> B(false))) else om()
    SdkBinaryTestMain.client(far.api, binary, merged(
      om("headers" -> om("x-canary" -> CANARY, "cookie" -> ("sid=" + CANARY))), options,
      om("feature" -> merged(retry, feature))))
  }

  // A client in test mode, whose slot holds the file.
  def offline(net: JMap[String, Object] = om()): ProjectNameSDK = {
    val given0 = om("net" -> net)
    if (ref != null) {
      val media = String.valueOf(member(fact(), "media"))
      val kind = if ("null" == media || media.contains("*")) "application/octet-stream" else media
      given0.put("entity", om(ref.entity -> om("p1" -> merged(om("id" -> "p1"), params(ref.point)))))
      given0.put("binary", om(ref.entity -> om("p1" -> om((if (ref.slot.isEmpty) "$body" else ref.slot) ->
        om("data" -> file(), "type" -> kind)))))
    }
    ProjectNameSDK.testSDK(given0, SdkTestSupport.atPath(om("feature" -> om("binary" -> om("active" -> B(true))))))
  }

  // What the mock holds in the slot.
  def slot(client: ProjectNameSDK): JMap[String, Object] =
    sub(member(member(mock(client).slots(), ref.entity), "p1"), ref.slot)

  // The same here, where the call that answers a record is no part of a case.
  def on(client: ProjectNameSDK): Moves = {
    val made = far.aside(moves(ref, client))
    links.set(before)
    made
  }

  // A file at this case's link, which no operation handed out.
  def own(client: ProjectNameSDK, opts: (String, Object)*): Moves = new Moves(null, client.binary.link(url, om(opts*)))

  // The bodies of the storage's answers from now on, each of which knows whether it is let go.
  def bodies(client: ProjectNameSDK): CopyOnWriteArrayList[Let] = {
    val out = new CopyOnWriteArrayList[Let]()
    wrapped(client) { (fetch, ctx, url, fetchdef) =>
      val answer = fetch(ctx, url, fetchdef)
      if (!url.startsWith(far.far)) answer
      else {
        val let = new Let(member(answer, "body") match {
          case in: InputStream => in.readAllBytes()
          case null => ""
          case text => text
        })
        out.add(let)
        merged(answer, om("body" -> let))
      }
    }
    out
  }
}

object LinkSite {

  import CorpusCase.{list, member, merged}
  import FarSite.expect
  import SdkBinaryTestMain.{held, params, slotName}
  import SdkTestSupport.om

  val CANARY: String = CorpusWire.CANARY

  private val PART = "bytes=(\\d+)-(\\d+)".r

  // Runs on a slot whose link states what the model says, or with `more` than its usual
  // places.
  def on(ref: LinkSlot, more: JMap[String, Object] = null)(run: LinkSite => Unit): Unit = {
    def within(): Unit = {
      val site = new LinkSite(ref)
      try {
        run(site)
        expect(Nil, site.far.wrong())
      }
      finally site.close()
    }
    if (ref == null) within()
    else {
      val own = list(ref.point.get("links")).filter(one => ref.slot == member(one, "slot") && ref.way == member(one, "dir"))
      LinkSupport.stating(ref, if (more == null) own else Seq(merged(om("url" -> "link.href",
        "expires" -> "link.until", "method" -> "link.method", "headers" -> "link.headers",
        "slot" -> ref.slot, "dir" -> ref.way), more)))(within())
    }
  }

  def said(req: LinkFar.Req, point: JMap[String, Object], record: Object, headers: JMap[String, Object]): Unit = {
    val out = CorpusCase.recorded(point, record, headers)
    req.reply(200, CorpusCase.sub(out, "headers").asScala.toMap,
      CorpusCase.text(member(out.get("body"), "json")).getBytes(StandardCharsets.UTF_8))
  }

  // What a plain call of the operation that hands the link out answers, or the first of it.
  def record(ref: LinkSlot, client: ProjectNameSDK): SdkEntity = {
    val action = slotName(ref.point)
    val got = SdkBinaryTestMain.call(SdkBinaryTestMain.entity(client, ref.entity), ref.op,
      merged(om("id" -> "p1"), params(ref.point), if (action.isEmpty) om() else om("$action" -> action)), null)
    list(got).headOption.getOrElse(got).asInstanceOf[SdkEntity]
  }

  // An entity that has what the slot's link comes from, and the slot's handle.
  def moves(ref: LinkSlot, client: ProjectNameSDK): Moves = {
    val ent = if ("record" == ref.kind) record(ref, client) else {
      val one = SdkBinaryTestMain.entity(client, ref.entity)
      one.data(held(ref.at))
      one.matchArgs(held(ref.at))
      one
    }
    new Moves(ent, SdkBinaryTestMain.binaryOf(ent, ref.slot))
  }
}
