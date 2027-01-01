// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link: calls on a slot's handle.
// Run: scala-cli run . --main-class SdkLinkCorpusTestMain -- SDKREL/.sdk/test/test.json

import java.net.URI
import java.util.{LinkedHashMap, Map => JMap}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.SdkEntity

// A case runs on a slot of this SDK, with what the model is to say of its links.
final class LinkWorld(kase0: JMap[String, Object], ref: LinkSlot, facts: Seq[Object]) extends CorpusSupport(kase0) {

  import CorpusCase.{Got, UNSAID, bytesOf, changed, differs, list, mapOf, member, merged, signature, sub, text}
  import SdkBinaryTestMain.{entityPoints, params, slotName}
  import SdkTestSupport.{jl, om}

  private val api = String.valueOf(member(kase.get("origin"), "api")) + "/"
  private var handle: Object = null

  // How many links the API gave, and the URL of the last.
  private var links = 0
  private var url = ""

  // The point that a request calls: of the link, of a completion, or of the slot's own
  // operation.
  private def pointOf(which: Object): JMap[String, Object] =
    if (which == null || "link" == which) ref.point
    else {
      val ends = "complete" == which
      val action = if (!ends) ref.slot else String.valueOf(ref.complete.getOrDefault("action", ""))
      val op = if (ends) String.valueOf(ref.complete.get("op")) else LinkSupport.directOps(ref).head
      entityPoints(ref.entity, op).find(action == slotName(_)).get
    }

  // What the API answers with a record: the case's own, and in it each part of a
  // link where the model says that it stands, as the operation's answer holds it.
  def reply(req: JMap[String, Object], res: JMap[String, Object], got: Got): JMap[String, Object] = {
    if (res.get("link") == null && res.get("record") == null) return res
    val point = pointOf(req.get("op"))
    val record = merged(params(point), om("id" -> "p1"), res.get("record"))
    val headers = new LinkedHashMap[String, Object]()
    if (res.get("link") != null) {
      links += 1
      val fact = facts.head
      val parts = merged(om("url" -> (String.valueOf(member(kase.get("origin"), "far")) + "/files/take?sig=" +
        signature(links))), res.get("link"))
      url = resolved(got.url, parts.get("url"))
      for ((name, value) <- parts.asScala) put(record, headers, member(fact, name), value)
      for (path <- sub(member(fact, "complete"), "fields").values.asScala) put(record, headers, path, parts.get("part"))
    }
    val listed = "list" == ref.op && (point eq ref.point)
    merged(om("status" -> res.get("status")), CorpusCase.recorded(point, if (listed) jl(record) else record, headers))
  }

  // By the platform, and not by the SDK's own rule, which the cases judge.
  private def resolved(from: String, stated: Object): String =
    try URI.create(from).resolve(String.valueOf(stated)).toString
    catch { case _: IllegalArgumentException => "" }

  private def put(record: JMap[String, Object], headers: JMap[String, Object], path: Object, value: Object): Unit =
    path match {
      case at: String if value != null =>
        if (at.startsWith("header:")) headers.put(at.substring(7), value)
        else SdkTestSupport.place(record, at, value, true)
      case _ =>
    }

  def check(want: JMap[String, Object], got: Got): Boolean = {
    var method = want.get("method")
    if ("api" == want.get("to") && want.get("url") == null && "file" != want.get("op")) {
      val point = pointOf(want.get("op"))
      val parts = list(point.get("parts")).map(String.valueOf)
      val path = got.url.takeWhile(_ != '?').stripPrefix(api).split("/", -1).toSeq
      if (!got.url.startsWith(api) || path.size != parts.size ||
          parts.zip(path).exists { case (part, one) => !part.startsWith("{") && part != one }) {
        note("wire", Seq("it goes to " + got.url + ", not to " + parts.mkString("/")))
      }
      if (method == null) method = point.get("method")
    }
    else note("wire", differs(got.url, want.getOrDefault("url", url), "its url"))
    note("wire", differs(got.method, if (method == null) UNSAID else method, "its method"))
    val bare = want.get("bare") match {
      case on: java.lang.Boolean => on.booleanValue
      case _ => "api" != want.get("to")
    }
    val body = if (want.containsKey("body")) want.get("body") else if (bare) "" else "#ANY"
    if ("#ANY" != body && !java.util.Arrays.equals(got.body, bytesOf(kase, body))) {
      note("wire", Seq("its body of " + got.body.length + " byte(s) is not " + text(body)))
    }
    bare
  }

  // In test mode a mock holds a record of the slot's entity, and a file in the slot.
  def mocked(options: JMap[String, Object]): JMap[String, Object] = {
    val out = merged(options)
    val file = out.remove("file")
    SdkTestSupport.place(out, "entity." + ref.entity + ".p1", merged(params(ref.point), out.remove("record")))
    if (file != null) {
      out.put("binary", om(ref.entity -> om("p1" -> om((if (ref.slot.isEmpty) "$body" else ref.slot) ->
        om("type" -> member(file, "type"), "data" -> bytesOf(kase, member(file, "body")))))))
    }
    out
  }

  // The entity is one that names its record: that of a token, where there is one.
  def begin(): Unit = {
    handle = null
    ent = SdkBinaryTestMain.entity(client, ref.entity)
    if (last != null) ent.matchArgs(last.get("match"))
    else if ("record" != ref.kind) {
      ent.data(SdkBinaryTestMain.held(ref.at))
      ent.matchArgs(SdkBinaryTestMain.held(ref.at))
    }
  }

  // The handle that a step calls: a link of the caller's own, by default the last, or the
  // slot by its link alone, but where the case is about one that an operation writes as well.
  private def handleOf(step: JMap[String, Object]): Object =
    if (step.get("own") != null) {
      val opts = merged(om("url" -> url), step.get("own"))
      url = String.valueOf(opts.remove("url"))
      client.binary.link(url, opts)
    }
    else {
      val of = sub(kase, "slot")
      LinkSupport.handle(client, ent, ref, facts.map(member(_, "dir")), of.get("session"), of.get("direct"))
    }

  def call(step: JMap[String, Object], ctrl: JMap[String, Object]): Object = {
    import SdkBinaryTestMain.{call => invoke}
    // The last token, or else the last link's URL.
    def token: Object = changed(merged(om("url" -> url), last), step.getOrDefault("token", om()))
    step.get("do") match {
      case "abort" =>
        client.binary.abort(token, ctrl)
        null
      case "call" =>
        val args = params(ref.point)
        if (slotName(ref.point).nonEmpty) args.put("$action", slotName(ref.point))
        val got = invoke(ent, ref.op, args, ctrl)
        ent = list(got).headOption.getOrElse(got).asInstanceOf[SdkEntity]
        null
      case what =>
        handle = handleOf(step)
        val opts = step.get("opts")
        if ("bytes" == what) invoke(handle, "bytes", opts, ctrl)
        else if ("link" == what) {
          val link = invoke(handle, "link", ref.way, opts, ctrl)
          if (link != null) url = String.valueOf(member(link, "url"))
          link
        }
        else invoke(handle, "put", sourceOf(step.get("source")),
          if (step.containsKey("token")) merged(opts, om("resume" -> token)) else opts, ctrl)
    }
  }

  private def sourceOf(source: Object): Object = source match {
    case text: String => text
    case _ =>
      val bytes = bytesOf(kase, mapOf(source))
      val kind = mapOf(source).get("type")
      if (kind == null) bytes else client.binary.bytes(bytes, mediaType = String.valueOf(kind))
  }

  private def told(what: String): JMap[String, Object] =
    if (handle == null) null else SdkBinaryTestMain.call(handle, what).asInstanceOf[JMap[String, Object]]

  def token(): JMap[String, Object] = told("token")

  def outcome(out: JMap[String, Object], got: Object, token: JMap[String, Object]): Seq[String] = {
    val read = got match { case raw: Array[Byte] => raw; case _ => Array.emptyByteArray }
    Seq("link" -> got, "token" -> token, "info" -> told("info"), "record" -> ent.data()).flatMap { case (name, value) =>
      differs(value, out.getOrDefault(name, UNSAID), name)
    } ++ (if (!out.containsKey("bytes") || java.util.Arrays.equals(read, bytesOf(kase, out.get("bytes")))) Nil
      else Seq("the " + read.length + " byte(s) read are not " + text(out.get("bytes"))))
  }
}

object SdkLinkCorpusTestMain {

  import CorpusCase.{list, mapOf, member, merged, sub}
  import SdkTestSupport.om

  val PLUGIN = Map("graph" -> "session-graph", "google" -> "session-google", "ietf" -> "session-rufh",
    "tus" -> "session-tus")

  private lazy val SLOTS = LinkSupport.linkSlots(PLUGIN.keySet)

  // The slot that a case runs on: the first of its kind, by default of one whose link can
  // be asked for again, which no operation moves the bytes of. `apart` says whether its
  // own operation has another key than the one that hands out its link.
  private def slotOf(want: JMap[String, Object]): Option[LinkSlot] = SLOTS.find { ref =>
    val words = LinkSupport.wordsOf(ref, om())
    val asks = (name: String) => java.lang.Boolean.TRUE == want.get(name)
    ref.way == want.get("way") &&
      (if (want.get("kind") == null) "record" != ref.kind else ref.kind == want.get("kind")) &&
      (want.get("method") == null || want.get("method") == ref.point.get("method")) &&
      (want.get("direct") != null) == LinkSupport.directOps(ref).nonEmpty &&
      (!asks("complete") || ref.complete != null) &&
      // A link's form takes the encoder that only an SDK with such a body has.
      (!asks("form") || SdkBinaryTestMain.codec("multipart")) &&
      (want.get("apart") == null || want.get("apart") == SdkTestSupport.B(words("SLOTOP") != words("LINKOP")))
  }

  private def missing(kase: JMap[String, Object]): String = {
    val want = sub(kase, "slot")
    CorpusSupport.lacksOf(kase, "indirect" +: PLUGIN.get(String.valueOf(want.get("session"))).toSeq) match {
      case null => if (slotOf(want).isEmpty) "a slot like " + CorpusCase.text(want) else null
      case lacking => lacking
    }
  }

  private def runCase(raw: JMap[String, Object]): Seq[String] = {
    val want = sub(raw, "slot")
    val ref = slotOf(want).get
    val origin = merged(CorpusCase.ORIGIN, raw.get("origin"))
    val words = LinkSupport.wordsOf(ref, origin)
    val now = 1000 * (1 + System.currentTimeMillis() / 1000)
    val kase = mapOf(CorpusCase.filledIn(raw, now, (word, _) => words.getOrElse(word, null)))
    kase.put("origin", origin)
    val stated = if (list(kase.get("fact")).isEmpty) Seq(kase.get("fact")) else list(kase.get("fact"))
    val facts = stated.map { fact =>
      val made = om("url" -> "link.href", "slot" -> ref.slot, "dir" -> ref.way)
      if (want.get("session") != null) made.put("session", want.get("session"))
      if (java.lang.Boolean.TRUE == want.get("complete")) made.put("complete", ref.complete)
      merged(made, fact)
    }
    LinkSupport.stating(ref, facts)(new LinkWorld(kase, ref, facts).runSteps())
  }

  def main(args: Array[String]): Unit = {
    val spec = SdkTestSupport.readJson(args(0))
    val sound = Seq("link", "session").map(name => CorpusSupport.runSection(spec, name, missing, runCase))
    if (sound.contains(false)) System.exit(1)
  }
}
