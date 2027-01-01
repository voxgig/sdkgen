// The far ends of a file that goes in numbered parts: the API of the uploads of one entity,
// by the facts that a case states for it, and the storage that their links lead to. Each
// request is held against what the model gives it.

import java.io.ByteArrayOutputStream
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.{Base64, HexFormat, List => JList, Locale, Map => JMap}
import java.util.regex.Pattern

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.utility.Json

final class PartsFar(site: PartsSite) {

  import CorpusCase.{list, mapOf, member, merged, same, signature, sub, text}
  import LinkFar.{Answer, Req, say}
  import PartsFar.*
  import PartsUploads.{argumentsFor, factsOf, first, keyOf, pointsOf, recordOf, textsOf, valueOf}
  import SdkTestSupport.{jl, om}

  private var opens = Vector.empty[Upload]
  private var leads = Map.empty[String, Lead]
  private var parts = 0

  // What came since the plan, and what it has the ends do with the nth request of a kind.
  private var all = Vector.empty[Req]
  private var rules = Map.empty[(String, Int), Own]

  // The name and the type of each file in a form.
  private var files = Vector.empty[(String, String)]

  def plan(): Unit = synchronized {
    all = Vector.empty
    rules = Map.empty
    files = Vector.empty
  }

  // What is done with the nth request of a kind in place of the usual.
  def rule(role: String, nth: Int, own: Own): Unit = synchronized {
    rules = rules.updated((role, nth), own)
  }

  // The API loses a part of its last upload before it answers.
  def dropping(index: Int): Own = usual => req => {
    last().lose(index * site.part)
    usual(req)
  }

  def uploads(): Seq[Upload] = synchronized(opens)

  def last(): Upload = uploads().last

  // The requests so far, but for those that ask for a link.
  def requests(): Seq[Req] = synchronized(all.filter("ask" != _.role))

  def names(): Seq[(String, String)] = synchronized(files)

  // Counts a request of a kind, which the case may answer or end.
  private def ruled(req: Req, role: String, usual: Answer): Unit = {
    val own = synchronized {
      req.role = role
      all = all :+ req
      rules.get((role, all.count(role == _.role)))
    }
    val answer = own.map(_(usual)).getOrElse(usual)
    answer(req)
  }

  // The API: a part, or the link that its bytes are to go to, and what is beside the parts.
  def hand(req: Req): Unit = meantBy(req, members(req)) match {
    case None =>
      site.far.wrong(req.method + " " + req.url + " is no request of this upload's")
      say(404)(req)
    case Some(meant) =>
      val asks = "part" == meant.role && "link" == site.kind().get("bytes")
      ruled(req, if (asks) "ask" else meant.role, taken(_, meant))
  }

  // The storage, which takes the bytes of a part at the link that it was asked for.
  def store(req: Req): Unit = synchronized(leads.get(req.url)) match {
    case None =>
      site.far.wrong("no link leads to " + req.url)
      say(404)(req)
    case Some(lead) => ruled(req, "part", { one =>
      val tags = keep(lead.upload, lead.args, came(one, lead.upload, None), lead.record)
      one.reply(200, tags, Array.emptyByteArray)
    })
  }

  // What a request has in a form or as JSON, by name.
  private def members(req: Req): JMap[String, Object] = {
    val media = req.headers.getOrElse("content-type", "")
    if (media.startsWith("application/json")) {
      req.read()
      merged(Json.parseOrNull(new String(req.body, StandardCharsets.UTF_8)))
    }
    else if (!media.startsWith("multipart/")) om()
    else {
      req.read()
      val mark = "--" + media.split("boundary=", 2)(1).takeWhile(_ != ';').replace("\"", "")
      val out = om()
      for (part <- req.text().split(Pattern.quote(mark), -1).toSeq.drop(1).dropRight(1)) {
        val halves = part.split("\r\n\r\n", 2)
        NAME.findFirstMatchIn(halves(0)).foreach(one => out.put(one.group(1), halves(1).dropRight(2)))
        FILENAME.findFirstMatchIn(halves(0)).foreach { one =>
          val kind = TYPE.findFirstMatchIn(halves(0)).map(_.group(1)).orNull
          synchronized { files = files :+ (one.group(1), kind) }
        }
      }
      out
    }
  }

  // The operation that a request is of: the one whose endpoint asks for the most of what it
  // is given, and that of a part before the plain load that it can share one with.
  private def meantBy(req: Req, sent: JMap[String, Object]): Option[Meant] = {
    val found = for {
      role <- Seq("part", "complete", "abort", "held", "open", "load")
      stated = sub(factsOf(site.entity), role)
      op = if (stated.isEmpty && PLAIN.contains(role)) om("op" -> PLAIN(role)) else stated
      if !op.isEmpty
      point <- pointsOf(site.entity, op)
      args <- gives(point, req, sent).toSeq
      if PartsApi.asks(point).forall(args.get(_) != null)
    } yield new Meant(role, op, point, args)
    found.maxByOption(one => PartsApi.asks(one.point).size)
  }

  // What a request gives an endpoint, where it is not another's.
  private def gives(point: JMap[String, Object], req: Req, sent: JMap[String, Object]): Option[JMap[String, Object]] = {
    val (path, query) = req.url.span(_ != '?')
    val parts = list(point.get("parts")).map(String.valueOf)
    val ways = path.drop(1).split("/", -1).toSeq.map(one =>
      URLDecoder.decode(one.replace("+", "%2B"), StandardCharsets.UTF_8))
    val fits = req.method == point.get("method") && parts.size == ways.size &&
      parts.zip(ways).forall { case (part, way) => part.startsWith("{") || part == way }
    if (!fits) None
    else {
      val out = merged(sent)
      for ((part, way) <- parts.zip(ways) if part.startsWith("{")) out.put(part.drop(1).dropRight(1), way)
      val asked = PartsApi.searched(query.drop(1))
      for (kind <- Seq("query", "header"); arg <- list(sub(point, "args").get(kind))) {
        val name = String.valueOf(member(arg, "name"))
        val wire = PartsApi.wireOf(arg, name)
        val said = if ("query" == kind) asked.get(wire) else req.headers.get(wire.toLowerCase(Locale.ROOT))
        said.foreach(out.put(name, _))
      }
      Some(out)
    }
  }

  private def shown(value: Object): String = value match {
    case null => ""
    case n: java.lang.Number if n.longValue.toDouble == n.doubleValue => n.longValue.toString
    case one => one.toString
  }

  private def agrees(name: String, role: String, args: JMap[String, Object], want: Object): Unit =
    if (shown(want) != shown(args.get(name))) {
      site.far.wrong("the " + name + " of a " + role + " is " + text(args.get(name)) + ", not " + text(want))
    }

  // Holds what the model's braces stand for in an operation against what it was given.
  private def stands(role: String, op: JMap[String, Object], args: JMap[String, Object],
      values: JMap[String, Object]): Unit =
    for ((name, text) <- sub(op, "fields").asScala if String.valueOf(text).contains("{")) {
      agrees(name, role, args, valueOf(String.valueOf(text), values, null))
    }

  private def says(req: Req, meant: Meant, record: Object, headers: JMap[String, Object] = om()): Unit =
    LinkSite.said(req, meant.point, record, headers)

  // An open upload is named by a value that begins with its key.
  private def named(args: JMap[String, Object]): Option[Upload] = synchronized(opens.find(one => !one.gone &&
    args.values.asScala.exists(arg => one.id == arg || String.valueOf(arg).startsWith(one.id + "-"))))

  private def taken(req: Req, meant: Meant): Unit = {
    val role = meant.role
    if ("open" == role) says(req, meant, merged(opened().record, site.tells.get(role)))
    else named(meant.args) match {
      case None => refuse(req, 404, "no such upload")
      case Some(upload) =>
        val own = meant.op.get("args")
        val names = if (own == null) argumentsFor(site.entity, role) else list(own).map(String.valueOf)
        for (name <- names if site.opening.get(name) != null) agrees(name, role, meant.args, site.opening.get(name))
        role match {
          case "part" => takePart(req, meant, upload)
          case "complete" => complete(req, meant, upload)
          case "held" => says(req, meant, listed(upload))
          case "load" =>
            // The record has what opened the upload, but not what the path says already.
            val said = merged(site.opening)
            said.keySet.removeIf(name => list(meant.point.get("parts")).contains("{" + name + "}"))
            says(req, meant, merged(said, upload.record, site.tells.get(role)))
          case _ =>
            upload.gone = true
            says(req, meant, upload.record)
        }
    }
  }

  private def refuse(req: Req, status: Int, why: String): Unit = req.reply(status,
    Map("content-type" -> "application/json"), ("{\"reason\":\"" + why + "\"}").getBytes(StandardCharsets.US_ASCII))

  private def opened(): Upload = synchronized {
    val id = "up-" + (1 + opens.size)
    val one = new Upload(id, recordOf(site.entity, om("file" -> om("part" -> L(site.part))), id, null))
    opens = opens :+ one
    one
  }

  private def takePart(req: Req, meant: Meant, upload: Upload): Unit = {
    val n = synchronized {
      parts += 1
      parts
    }
    val kind = site.kind()
    val record = merged(if (site.does("complete") || site.does("apart")) om("id" -> ("part-" + n)) else upload.record,
      site.more)
    for (path <- textsOf(sub(site.facts(), "complete").get("item"))) {
      if ("id" != path && !path.contains("{") && !path.contains(":")) {
        SdkTestSupport.place(record, path, "value-" + n, true)
      }
    }
    if ("link" == kind.get("bytes")) {
      val to = "/parts/" + n + "?sig=" + signature(n)
      synchronized { leads = leads.updated(to, new Lead(upload, meant.args, merged(record))) }
      PartsApi.linked(site.entity, record, meant.point.get("links"), site.far.far + to)
      says(req, meant, record)
    }
    else {
      val field = String.valueOf(sub(meant.op, "bytes").get("field"))
      val form = if ("raw" == kind.get("bytes")) None else Some(String.valueOf(meant.args.get(field)))
      val tags = keep(upload, meant.args, came(req, upload, form), record)
      says(req, meant, record, om(tags.toSeq*))
    }
  }

  // Those that a form has come as its text.
  private def came(req: Req, upload: Upload, form: Option[String]): Came = {
    val hashes = hashing()
    val kept = new ByteArrayOutputStream()
    var size = 0L
    def take(piece: Array[Byte]): Unit = {
      size += piece.length
      hashes.values.foreach(_.update(piece))
      upload.takes(piece)
      if (site.size <= KEPT) kept.write(piece)
    }
    if (form.isEmpty) req.read(take) else take(form.get.getBytes(StandardCharsets.ISO_8859_1))
    new Came(size, kept.toByteArray, hashed(hashes))
  }

  private def hashing(): Map[String, MessageDigest] =
    HASHES.map { case (name, alg) => name -> MessageDigest.getInstance(alg) }

  // What the braces of each hash stand for, in both of its forms.
  private def hashed(hashes: Map[String, MessageDigest]): JMap[String, Object] = {
    val out = om()
    for ((name, hash) <- hashes) {
      val bytes = hash.digest()
      out.put(name, Base64.getEncoder.encodeToString(bytes))
      out.put(name + ":hex", HexFormat.of().formatHex(bytes))
    }
    out
  }

  // Holds what a request states of its bytes against them. Gives the headers that the
  // completion is to list.
  private def keep(upload: Upload, args: JMap[String, Object], came: Came,
      record: JMap[String, Object]): Map[String, String] = {
    val item = sub(site.facts(), "complete").get("item")
    val offset = if (site.size <= KEPT && 0 < came.size) TAPE.indexOfSlice(came.data).toLong else upload.size()
    if (offset < 0) {
      site.far.wrong(came.size.toString + " bytes of a part are none of the file's")
      Map.empty
    }
    else {
      val number = first(site.entity) + offset / site.part
      val values = merged(came.hashes, om("number" -> L(number), "offset" -> L(offset), "size" -> L(came.size),
        "range" -> ("bytes " + offset + "-" + (offset + came.size - 1) + "/" + site.size)))
      stands("part", sub(site.facts(), "part"), args, values)
      val tags = textsOf(item).filter(_.startsWith("header:")).map(_.substring(7) -> ("\"tag-" + number + "\"")).toMap
      def told(path: Object): Object = {
        val of = String.valueOf(path)
        if (of.startsWith("header:")) tags(of.substring(7)) else valueOf(of, values, record)
      }
      upload.put(new Piece(offset, came.size, came.data, item match {
        case null => record
        case one: String => told(one)
        case _ => om(mapOf(item).asScala.toSeq.map { case (name, path) => name -> told(path) }*)
      }))
      tags
    }
  }

  // The API lists its parts in records of its own, with their tags bare of quotes, and
  // without what is null. It gives the number of each only where no completion lists them.
  private def listed(upload: Upload): JList[Object] = jl(upload.pieces().map { piece =>
    val entry = if (!site.does("list")) om("no" -> L(first(site.entity) + piece.offset / site.part))
      else piece.entry match {
        case one: JMap[_, _] => merged(one)
        case one => om("tag" -> one)
      }
    entry.values.removeIf(_ == null)
    PartsApi.unquoted(entry)
  }*)

  private def complete(req: Req, meant: Meant, upload: Upload): Unit = {
    val op = meant.op
    val lists = op.get("list") == null ||
      same(jl(upload.pieces().map(_.entry)*), meant.args.get(String.valueOf(op.get("list"))))
    if (upload.size() != site.size || !lists) refuse(req, 400, "not every part is here")
    else {
      if (site.size <= KEPT) {
        val hashes = hashing()
        hashes.values.foreach(_.update(upload.file()))
        stands("complete", op, meant.args, merged(hashed(hashes), om("size" -> L(site.size))))
      }
      val made = op.get("entity")
      val record = if (made == null) upload.record else om(keyOf(String.valueOf(made)).field -> ("made-" + upload.id))
      says(req, meant, merged(record, om("title" -> "finished")))
    }
  }
}

object PartsFar {

  import LinkFar.{Answer, Ends, sha256}

  // What a case has the ends do in place of the usual answer.
  type Own = Answer => Answer

  val SIZE = 2600

  // The largest file that the API keeps, beside its length and its digest.
  private val KEPT = 100000

  // The operations that the facts of an upload can leave out.
  private val PLAIN = Map("open" -> "create", "load" -> "load")

  private val HASHES = Map("md5" -> "MD5", "sha1" -> "SHA-1", "sha256" -> "SHA-256", "sha512" -> "SHA-512")

  private val NAME = "(?i); name=\"([^\"]*)\"".r
  private val FILENAME = "(?i); filename=\"([^\"]*)\"".r
  private val TYPE = "(?im)^content-type: *(\\S+)".r

  // No run of these bytes comes twice, so a part says itself where it stands.
  private val TAPE = (0 until 90).toArray.flatMap(n =>
    sha256().digest(("block " + n).getBytes(StandardCharsets.US_ASCII))).take(SIZE)

  // A part as it came: where in its file it is, and what a completion is to list of it.
  final class Piece(val offset: Long, val size: Long, val data: Array[Byte], val entry: Object)

  // An upload that the API has opened, with each part as often as it came.
  final class Upload(val id: String, val record: JMap[String, Object]) {
    private var came = Vector.empty[Piece]
    private val hash = sha256()
    private var total = 0L

    @volatile var gone = false

    // The last version of each part, in the order of the file.
    def pieces(): Seq[Piece] = synchronized(came.groupBy(_.offset).values.map(_.last).toSeq.sortBy(_.offset))

    def sizes(): Seq[Long] = pieces().map(_.size)

    def size(): Long = sizes().sum

    def file(): Array[Byte] = pieces().toArray.flatMap(_.data)

    // What came in all, as it came.
    def sum(): String = synchronized(total.toString + " " + LinkFar.hex(hash))

    def takes(bytes: Array[Byte]): Unit = synchronized {
      hash.update(bytes)
      total += bytes.length
      LinkFar.passed(total - bytes.length, total)
    }

    def put(piece: Piece): Unit = synchronized { came = came :+ piece }

    def lose(offset: Long): Unit = synchronized { came = came.filter(offset != _.offset) }
  }

  // The operation that a request is of, with what it is given by the model's names.
  private final class Meant(val role: String, val op: JMap[String, Object], val point: JMap[String, Object],
    val args: JMap[String, Object])

  // What a link is for: an upload, what it was asked for with, and the record it came in.
  private final class Lead(val upload: Upload, val args: JMap[String, Object], val record: JMap[String, Object])

  // The bytes of a part: how many, those of a small file, and what each hash makes of them.
  private final class Came(val size: Long, val data: Array[Byte], val hashes: JMap[String, Object])

  // The answer to a request that was taken is lost, late, or cut short.
  val LOST: Ends = (_, _, _, _) => ()
  val LATE: Ends = (req, _, _, _) => req.hold()
  val SHORT: Ends = (req, status, headers, body) => {
    req.begin(status, headers + ("content-length" -> (body.length + 10)))
    req.send(body)
  }

  def ending(how: Ends): Own = usual => req => {
    req.ends = how
    usual(req)
  }

  def tape(size: Long = SIZE): Array[Byte] = TAPE.take(size.toInt)

  def L(n: Long): java.lang.Long = java.lang.Long.valueOf(n)
}
