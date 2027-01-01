// The storage of a file that goes by a link, as the far end of an upload session at each
// URL, in the dialect that its links open.

import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

// What answers in such a session, which `length` has state how long the file is.
final class SessionFar(val site: LinkSite, val dialect: String) {

  import LinkFar.{Answer, Req}
  import SessionFar.{Held, JSON, RANGE}

  @volatile var length: Option[Int] = None

  private var sessions = Map.empty[String, Held]

  // Of the nth append since the plan, the bytes that are kept, and what answers it instead.
  private var kept = Map.empty[Int, Long]
  private var broken = Map.empty[Int, Answer]
  private var appends = 0

  site.store = takes

  // The usual answers from here on. What the sessions have stays.
  def plan(): SessionFar = synchronized {
    site.plan()
    appends = 0
    kept = Map.empty
    broken = Map.empty
    this
  }

  def afresh(): SessionFar = synchronized {
    sessions = Map.empty
    plan()
  }

  def keeps(nth: Int, bytes: Long): SessionFar = synchronized {
    kept = kept.updated(nth, bytes)
    this
  }

  def breaks(nth: Int, answer: Answer): SessionFar = synchronized {
    broken = broken.updated(nth, answer)
    this
  }

  // The session that the nth link opens.
  def session(n: Int): Held = synchronized(sessions("/files/take?sig=" + CorpusCase.signature(n)))

  def takes(req: Req): Unit = {
    val one = synchronized {
      if (!sessions.contains(req.url)) sessions = sessions.updated(req.url, new Held)
      sessions(req.url)
    }
    val part = RANGE.findFirstMatchIn(req.headers.getOrElse("content-range", ""))
    if (one.gone || "DELETE" == req.method) {
      val status = if (one.gone) 404 else 204
      one.gone = true
      req.reply(status, Map.empty, Array.emptyByteArray)
    }
    else if (part.isEmpty && "PATCH" != req.method) holds(req, one, 200)
    else {
      val first = part.map(_.group(1)).getOrElse(req.headers("upload-offset")).toLong
      val (left, own) = synchronized {
        appends += 1
        (kept.getOrElse(appends, Long.MaxValue), broken.get(appends))
      }
      if (first != one.at) req.reply(409, Map.empty, Array.emptyByteArray)
      else {
        append(req, one, left)
        one.took = one.took :+ (one.at - first)
        one.done = part match {
          case Some(range) => one.at == range.group(2).toLong
          case None => req.headers.get("upload-complete").contains("?1") &&
            req.headers("content-length").toLong == one.at - first
        }
        own.getOrElse((_: Req) => holds(req, one, 202))(req)
      }
    }
  }

  private def append(req: Req, one: Held, left: Long): Unit = {
    var rest = left
    try {
      var piece = req.next()
      while (piece != null) {
        val many = Math.min(rest, piece.length.toLong).toInt
        rest -= many
        one.hash.update(piece, 0, many)
        one.at += many
        LinkFar.passed(one.at - many, one.at)
        piece = req.next()
      }
    }
    catch {
      case _: IOException => // What came of it is kept.
    }
  }

  private def holds(req: Req, one: Held, status: Int): Unit = {
    val none = Array.emptyByteArray
    val answers = Seq("google", "graph").contains(dialect)
    if (one.done && answers) {
      req.reply(201, JSON, "{\"id\":\"far-1\",\"name\":\"take.bin\"}".getBytes(StandardCharsets.US_ASCII))
    }
    else if ("graph" == dialect) {
      req.reply(status, JSON, ("{\"nextExpectedRanges\":[\"" + one.at + "-\"]}").getBytes(StandardCharsets.US_ASCII))
    }
    else if (answers) {
      req.reply(308, if (0 == one.at) Map.empty else Map("range" -> ("bytes=0-" + (one.at - 1))), none)
    }
    else req.reply(204, Map[String, Any]("upload-offset" -> one.at, "tus-resumable" -> "1.0.0") ++
      (if ("ietf" == dialect) Map("upload-complete" -> (if (one.done) "?1" else "?0")) else Map.empty) ++
      length.map("upload-length" -> _), none)
  }
}

object SessionFar {

  private val RANGE = "^bytes (\\d+)-\\d+/(\\d+)$".r

  private val JSON = Map("content-type" -> "application/json")

  // An upload session: where it is, what each append gave it, and whether it is over.
  final class Held {
    val hash: MessageDigest = LinkFar.sha256()

    @volatile var took = Vector.empty[Long]
    @volatile var at = 0L
    @volatile var done = false
    @volatile var gone = false

    def sum(): String = at.toString + " " + LinkFar.hex(hash.clone().asInstanceOf[MessageDigest])
  }
}
