// The transport of a shared case: what it holds each request against, and how it
// answers it.

import java.io.{ByteArrayInputStream, InputStream}
import java.nio.charset.StandardCharsets
import java.util.{Base64, LinkedHashMap, Locale, Map => JMap}
import java.util.concurrent.{CancellationException, CompletableFuture, Future, TimeUnit, TimeoutException}
import java.util.function.Supplier

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.utility.Json

object CorpusWire {

  // The client's own secrets, and what the signature of every link begins with.
  val CANARY = "canary-t7Yh3Kq9"
  val KEY = "cred-t5Rw8Zp1"
  val SECRET = "cred-u6Sx9Aq2"
  val COOKIE = "sid-w5Nc8Jd2"
  val OWN: Seq[String] = Seq(KEY, SECRET,
    Base64.getEncoder.encodeToString((KEY + ":" + SECRET).getBytes(StandardCharsets.UTF_8)), COOKIE)
  val STEM: String = CorpusCase.signature(0).init

  private val TRANSPORT_HEADERS = Set("accept", "accept-encoding", "connection", "content-length", "host", "user-agent")
}

abstract class CorpusWire(val kase: JMap[String, Object]) {

  import CorpusCase.{Got, bytesOf, count, differs, misses, sub, text}
  import CorpusWire.*
  import SdkTestSupport.{I, B, jl, om}

  // What of the client's own the API was sent first, as it is then to be each time.
  private var own: String = null

  // What a step has yet to send, and the number of the step and of its request. An
  // attempt that its call has given up on may go on beside the next.
  private var wire = Seq.empty[Object]
  private var step = 0
  private var request = 0
  private val wrong = Seq.newBuilder[String]
  val lines = new StringBuffer()

  // Holds a request against the one expected, and says whether it leaves the API's origin.
  def check(want: JMap[String, Object], got: Got): Boolean

  def reply(req: JMap[String, Object], res: JMap[String, Object], got: Got): JMap[String, Object]

  def note(kind: String, whats: Seq[String]): Unit = synchronized {
    wrong ++= whats.map(what => kind + ": step " + step + " request " + request + ": " + what)
  }

  def found(): Seq[String] = synchronized(wrong.result())

  def left(): Int = synchronized(wire.size)

  // The requests that the step is to send, with their answers.
  def expect(requests: Seq[Object]): Unit = synchronized { wire = requests }

  def next(requests: Seq[Object]): Unit = synchronized {
    step += 1
    request = 0
    expect(requests)
  }

  // Holds what a request carries against the case. A bare one has nothing of the client's,
  // and no header that neither the case names nor a transport adds.
  private def checkCarried(want: JMap[String, Object], got: Got, bare: Boolean): Unit = {
    val stated = sub(want, "headers")
    note("wire", differs(got.headers, stated, "its header"))
    val length = String.valueOf(got.body.length)
    note("wire", differs(got.headers.getOrDefault("content-length", length), length, "its length"))
    val all = got.url + "\n" + text(got.headers) + "\n" + new String(got.body, StandardCharsets.ISO_8859_1)
    note("wire", misses(all, want.get("has"), want.get("lacks"), "it"))
    val secrets = OWN :+ CANARY
    if (bare) {
      note("bare", got.headers.keySet.asScala.toSeq
        .filter(name => !TRANSPORT_HEADERS(name) && !stated.containsKey(name))
        .map("it has a header that no one stated: " + _))
      note("bare", misses(all, null, jl(secrets*), "it"))
    }
    else {
      val carried = secrets.filter(all.contains).mkString(" ")
      if (own == null) own = carried
      note("wire", differs(got.headers, om("x-canary" -> CANARY), "its header"))
      note("wire", differs(carried, own, "what it has of the client"))
    }
  }

  // The transport of a case: holds each request against the next one expected, and answers it.
  def answer(url: String, fetchdef: JMap[String, Object]): Object = {
    val due = synchronized {
      request += 1
      val first = wire.headOption
      wire = wire.drop(1)
      first
    }
    val headers = lowered(fetchdef)
    val got = new Got(url, String.valueOf(fetchdef.getOrDefault("method", "GET")).toUpperCase(Locale.ROOT), headers,
      sent(fetchdef.get("body")))
    if ("bare" == kase.get("control")) headers.put("x-added", CANARY)
    if (due.isEmpty) {
      note("wire", Seq("it is one more than the case has: " + got.method + " " + url))
      throw new IllegalStateException("the case answers no such request")
    }
    val req = sub(due.get, "req")
    val res = sub(due.get, "res")
    val bare = sure {
      val away = check(req, got)
      checkCarried(req, got, away)
      away
    }
    // A late answer comes to no call that has been given up on.
    if (res.get("delay") != null) late(count(res.get("delay")), fetchdef.get("signal"))
    if (java.lang.Boolean.TRUE == res.get("lost")) throw new IllegalStateException("the connection was lost")
    sure {
      val said = reply(req, res, got)
      answered(said, bytesOf(kase, said.get("body")), bare)
    }
  }

  // A fault of the runner's own, which an SDK would take for a lost request.
  private def sure[T](run: => T): T =
    try run
    catch {
      case err: Throwable =>
        note("wire", Seq("the runner failed: " + CorpusCase.quoted(err)))
        throw err
    }

  private def sent(body: Object): Array[Byte] = body match {
    case null => Array.emptyByteArray
    case in: InputStream => try in.readAllBytes() finally in.close()
    case raw: Array[Byte] => raw
    case other => String.valueOf(other).getBytes(StandardCharsets.UTF_8)
  }

  private def lowered(of: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    sub(of, "headers").forEach((name, value) => out.put(name.toLowerCase(Locale.ROOT), String.valueOf(value)))
    out
  }

  private def late(ms: Long, signal: Object): Unit = {
    val ended = signal match {
      case one: Future[_] => one
      case _ => new CompletableFuture[Object]()
    }
    val gone = try { ended.get(ms, TimeUnit.MILLISECONDS); true }
      catch { case _: TimeoutException => false }
    if (gone) throw new CancellationException("the call was given up on")
  }

  // The transport reads what the API answers as text, and hands on any other body unread.
  private def answered(said: JMap[String, Object], body: Array[Byte], bare: Boolean): JMap[String, Object] = {
    val status = if (said.get("status") == null) 200 else count(said.get("status")).toInt
    val headers = lowered(said)
    val out = om("status" -> I(status), "statusText" -> (if (200 == status) "OK" else "Status " + status), "headers" -> headers)
    if (0 < body.length) {
      if (bare || (!String.valueOf(headers.get("content-type")).contains("json") && status < 300)) {
        out.put("body", new ByteArrayInputStream(body))
      }
      else {
        val text = new String(body, StandardCharsets.UTF_8)
        val parsed = Json.parseOrNull(text)
        val json: Supplier[Object] = () => parsed
        out.put("body", text)
        out.put("json", json)
        out.put("unreadable", B(parsed == null))
      }
    }
    out
  }
}
