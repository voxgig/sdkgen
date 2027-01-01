package SCALAPACKAGE.utility

import java.io.{ByteArrayInputStream, ByteArrayOutputStream, InputStream}
import java.nio.charset.StandardCharsets
import java.util.{LinkedHashMap, Map => JMap}
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicBoolean
import java.util.function.Supplier
import scala.util.Try
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object ResultBasic {
  def resultBasic(ctx: Context): Result = {
    val response = ctx.response
    val result = ctx.result

    if (result != null && response != null) {
      result.status = response.status
      result.statusText = response.statusText

      if (result.status >= 400) {
        val msg = "request: " + result.status + ": " + result.statusText +
          credentialHint(ctx, result.status)
        if (result.err != null) {
          val prevmsg = result.err.getMessage
          result.err = ctx.makeError("request_status", prevmsg + ": " + msg)
        } else {
          result.err = ctx.makeError("request_status", msg)
        }
      } else if (response.err != null) {
        result.err = response.err
      }
    }

    result
  }

  // A 401 or 403 to a request the auth step marked as sent without a
  // credential names the options the set takes that the client has not set,
  // and the feature it lacked, or says auth is switched off. No mark, no hint.
  private def credentialHint(ctx: Context, status: Int): String = {
    val marked = if (ctx.out == null) null else ctx.out.get("credential")
    val mark = marked match { case m: JMap[?, ?] => m; case _ => new LinkedHashMap[String, Object]() }
    val needs = mark.get("needs") match { case l: java.util.List[?] => l.toArray.toList.map(one => String.valueOf(one)); case _ => Nil }
    val unset = mark.get("unset") match { case l: java.util.List[?] => l.toArray.toList.map(one => String.valueOf(one)); case _ => Nil }
    if ((401 != status && 403 != status) || java.lang.Boolean.FALSE != mark.get("sent") || needs.isEmpty) {
      return ""
    }
    if (java.lang.Boolean.TRUE == mark.get("off")) {
      return ": auth is switched off for this client"
    }
    val named = if (2 < unset.size) unset.init.mkString(", ") + " and " + unset.last else unset.mkString(" and ")
    val missing = (if (unset.isEmpty) Nil
      else List("the " + named + (if (1 < unset.size) " options are" else " option is") + " not set")) ++
      (mark.get("feature") match { case f: String => List("the " + f + " feature is not active"); case _ => Nil })
    if (missing.isEmpty) "" else ": " + missing.mkString(if (1 < unset.size) ", and " else " and ")
  }
}

object ResultBody {
  val ErrorBodyMax = 65536

  def resultBody(ctx: Context): Result = {
    val response = ctx.response
    val result = ctx.result

    if (result != null) {
      val raw = if (ctx.utility.codec == null) null else ctx.utility.codec.get("raw")
      val reader = if (response == null) "" else answerReader(ctx, result.status, response.headers).reader
      if (("text" == reader || "file" == reader) && result.err == null && response.err == null &&
          raw.isInstanceOf[Function1[_, _]]) {
        raw.asInstanceOf[CtxFn[Unit]](ctx)
        return result
      }
      val sent = if (ctx.spec == null) null else ctx.spec.headers
      // An error answer to a file point is read to a bound; the rest is let go. The
      // status has come, so what ends the reading, a limit as well, ends the text alone.
      if ("failed" == reader && source(response).isInstanceOf[InputStream]) {
        result.text = boundedText(response, ErrorBodyMax)
        val json = Media.jsonText(result.text)
        try result.body = if (json.isBlank) null else Json.parse(json)
        catch {
          case _: RuntimeException => result.err = Response.unreadableBody(ctx, result.status,
            result.headers, result.text, sent, result.err)
        }
        return result
      }
      if (source(response) != null && result.err == null && "events" == reader) {
        readEvents(ctx, response, result)
        return result
      }
      var read = true
      if (response != null && response.jsonFunc != null && (response.body != null || response.jsonOnly)) {
        try result.body = response.jsonFunc.get()
        catch {
          case e: RuntimeException =>
            read = false
            result.err = Response.bodyError(ctx, result.status, result.headers, sent, result.err, e)
        }
      }
      else if (response != null && result.err != null) {
        Fetcher.closeBody(response)
      }
      if (response != null) {
        response.body match { case text: String => result.text = text; case _ => }
      }
      if (response != null && response.unreadable && read) {
        result.err = Response.unreadableBody(ctx, result.status, result.headers, response.body,
          sent, result.err)
      }
    }

    result
  }

  // A body's first `max` bytes as text; the rest is never read.
  def boundedText(response: Response, max: Int): String = {
    val body = source(response)
    new String(head(body, max), if (!body.isInstanceOf[InputStream]) StandardCharsets.UTF_8
      else Fetcher.charsetOf(Response.headerValue(response.headers, "content-type")))
  }

  // A body's first `max` bytes, or those that came before it failed. Nothing is
  // read past them: a server that has sent them may send no more.
  private[utility] def head(body: Object, max: Int): Array[Byte] = body match {
    case null => Array.emptyByteArray
    case in: InputStream =>
      val out = new ByteArrayOutputStream()
      val chunk = new Array[Byte](8192)
      try {
        var n = 0
        while (0 <= n && out.size() < max) {
          n = in.read(chunk, 0, Math.min(chunk.length, max - out.size()))
          out.write(chunk, 0, Math.max(0, n))
        }
      }
      catch { case _: Exception => }
      finally cancel(in)
      out.toByteArray
    case other =>
      val bytes = Binary.toBytes(other)
      java.util.Arrays.copyOf(bytes, Math.min(max, bytes.length))
  }

  // What an answer that carries no file says of it: the start of a text body, and
  // none of any other.
  def answerDetail(ctx: Context, response: Response): String = {
    val media = Response.headerValue(response.headers, "content-type")
    val binary = Response.isBinaryResponse(null, media)
    if (binary) Fetcher.closeBody(response)
    val text = if (binary) "" else boundedText(response, ErrorBodyMax)
    "HTTP " + response.status + ", content-type " + (if (media.isEmpty) "none" else media) +
      (if (text.isBlank) "" else ", body: " + Response.preview(ctx, text))
  }

  private[utility] final case class Reading(reader: String, takes: Long)

  // Which reader takes an answer's body, and the most bytes it takes: none of
  // a text whose stated length is past the bound, and of a longer one the byte
  // that refuses it. A raw request reads every answer whole.
  private[utility] def answerReader(ctx: Context, status: Int, headers: Object): Reading = {
    val response = Struct.getprop(ctx.point, "response")
    val raw = "raw" == Struct.getprop(response, "kind")
    val file = java.lang.Boolean.TRUE == Struct.getprop(response, "binary")
    val text = raw && status < 400
    val direct = ctx.out != null && ctx.out.get("direct") != null
    if (file && 400 <= status) Reading("failed", ErrorBodyMax.toLong)
    else if (file && raw) Reading("file", 0L)
    else if (!text && (direct || !isEventAnswer(ctx, status, headers))) Reading("json", Long.MaxValue)
    else {
      val max = Media.maxBuffer(ctx)
      val stated = Transfer.headerInteger(headers, "content-length")
      Reading(if (text) "text" else "events", if (Transfer.Unfit == stated || max < stated) 0L else max + 1L)
    }
  }

  // An answer whose body is read now, as far as its reader takes it, and read
  // again by whoever comes next, the failure of this read included. The body
  // is let go once: with the answer, or when lapse completes.
  def readAhead(ctx: Context, res: Object, lapse: CompletableFuture[Void]): Object = {
    val answer = Helpers.toMapAny(res)
    if (answer == null || lapse.isDone || Media.TextJson.unread(answer)) return res
    val status = Helpers.toInt(answer.get("status"))
    val headers = answer.get("headers")
    val reading = answerReader(ctx, status, headers)
    val body = Seq(answer.get("stream"), answer.get("body")).collectFirst { case in: InputStream => in }
    if (204 == status || 304 == status || 0L == Transfer.headerInteger(headers, "content-length") ||
        "file" == reading.reader || (body.isDefined && 0L == reading.takes)) return res

    val again = new LinkedHashMap[String, Object](answer)
    if (body.isDefined) {
      val held = new HeldBody(body.get)
      val letGo: Runnable = () => held.abandon()
      lapse.thenRun(letGo)
      for (name <- Seq("stream", "body")) if (body.get eq answer.get(name)) again.put(name, held)
      if ("json" != reading.reader) {
        held.fill(reading.takes)
        return again
      }
    }
    answer.get("json") match {
      case json: Supplier[_] if Response.hasBody(answer) && "text" != reading.reader =>
        val value = Try(json.asInstanceOf[Supplier[Object]].get())
        val replay: Supplier[Object] = () => value.get
        again.put("json", replay)
      case _ =>
    }
    again
  }

  // What was read of a body, then the failure that came or what is still
  // unread. Its source is closed once.
  private final class HeldBody(from: InputStream) extends InputStream {
    private val closed = new AtomicBoolean()
    private var ahead: InputStream = InputStream.nullInputStream()
    private var failed: Exception = null
    private var ended = false

    def fill(max: Long): Unit = {
      val out = new ByteArrayOutputStream()
      val chunk = new Array[Byte](8192)
      try {
        while (!ended && out.size().toLong < max) {
          val n = from.read(chunk)
          ended = n < 0
          out.write(chunk, 0, Math.max(0, n))
        }
      }
      catch { case err: Exception => failed = err }
      ahead = new ByteArrayInputStream(out.toByteArray)
    }

    // On its own thread: a stream's close may wait for the read it would end.
    def abandon(): Unit = {
      val shut: Runnable = () => close()
      val closing = new Thread(shut)
      closing.setDaemon(true)
      closing.start()
    }

    override def read(): Int = {
      val one = new Array[Byte](1)
      if (read(one, 0, 1) < 0) -1 else one(0) & 0xff
    }

    override def read(into: Array[Byte], off: Int, len: Int): Int = {
      var n = ahead.read(into, off, len)
      while (n < 0 && !ended) {
        if (failed != null) throw failed
        fill(1L)
        n = ahead.read(into, off, len)
      }
      n
    }

    override def close(): Unit = if (closed.compareAndSet(false, true)) cancel(from)
  }

  // An event stream where the model gives JSON. A list keeps its error: a
  // stream is no list of records.
  private[utility] def isEventAnswer(ctx: Context, status: Int, headers: Object): Boolean =
    (ctx.op == null || "list" != ctx.op.name) &&
      "raw" != Struct.getprop(Struct.getprop(ctx.point, "response"), "kind") &&
      Media.isEventStream(status, headers)

  // An event stream's text as the record. JSON sent under this type is read as
  // JSON. A stream is read once, so its text comes first.
  private def readEvents(ctx: Context, response: Response, result: Result): Unit = {
    result.body =
      if (response.stream != null || response.jsonFunc == null) null
      else try response.jsonFunc.get()
      catch {
        case e: RuntimeException if Response.isJsonFailure(e) => null
        case e: RuntimeException =>
          result.err = Response.readError(ctx, response.status, response.headers, e)
          return
      }
    if (result.body != null) {
      result.text = response.body match { case text: String => text; case _ => null }
      return
    }
    try { result.text = readText(ctx, response) }
    catch {
      case e: SdkError =>
        result.err = e
        return
    }
    val json = Json.parseOrNull(Media.jsonText(result.text))
    result.body = if (json != null) json else textRecord(result.text)
  }

  // Whether the record is an event stream's text, which no response transform reads.
  private[utility] def isEventRecord(ctx: Context): Boolean =
    ctx.response != null && (ctx.result.body match {
      case record: JMap[_, _] => record.get(Media.RawBody).isInstanceOf[String] &&
        isEventAnswer(ctx, ctx.result.status, ctx.response.headers)
      case _ => false
    })

  // The whole body as text, within the bound.
  def readText(ctx: Context, response: Response): String =
    try new String(readBounded(ctx, response, Media.maxBuffer(ctx), "response_too_large"), StandardCharsets.UTF_8)
    catch { case e: Exception => throw Response.readError(ctx, response.status, response.headers, e) }

  def textRecord(text: String): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put(Media.RawBody, text)
    out
  }

  def cancel(body: Object): Unit = body match {
    case in: InputStream => try in.close() catch { case _: Exception => }
    case _ =>
  }

  private def tooLarge(ctx: Context, code: String, max: Long, declared: java.lang.Long): SdkError =
    ctx.makeError(code, "response: body " + (if (declared == null) "is longer than" else
      "of " + declared + " bytes exceeds") + " " + OptionUtility.path("limit.buffer") + " (" + max + " bytes)")

  // A reader of the body where the transport gave one, else the body.
  def source(response: Response): Object =
    if (response == null) null else if (response.stream != null) response.stream else response.body

  // The whole body, refused past the bound: by its declared length before a
  // byte is read, else by the count as it arrives. A file is held to its
  // declared length as well, and a failed read of it is the SDK's.
  def readBounded(ctx: Context, response: Response, max: Long, code: String, file: Boolean = false): Array[Byte] = {
    val body = source(response)
    val stated = Transfer.headerInteger(if (response == null) null else response.headers, "content-length")
    if (Transfer.Unfit == stated || max < stated) {
      cancel(body)
      throw tooLarge(ctx, code, max, if (stated < 0) null else java.lang.Long.valueOf(stated))
    }
    val length = if (file) stated else -1L

    body match {
      case in: InputStream =>
        val out = new ByteArrayOutputStream()
        var count = 0L
        var refused: Throwable = null
        try {
          val chunk = new Array[Byte](8192)
          var read = in.read(chunk)
          while (0 <= read) {
            count += read
            if (max < count) { refused = tooLarge(ctx, code, max, null); throw refused }
            out.write(chunk, 0, read)
            val over = if (file) Transfer.lengthFailure(ctx, count, length, false) else null
            if (over != null) { refused = over; throw over }
            read = in.read(chunk)
          }
        }
        catch {
          case err: Throwable if file && (err ne refused) => throw Transfer.bodyFailure(ctx, err, count, length)
        }
        finally cancel(in)
        val short = if (file) Transfer.lengthFailure(ctx, count, length, true) else null
        if (short != null) throw short
        out.toByteArray
      case _ =>
        val bytes = body match {
          case null => Array.emptyByteArray
          case other if Binary.isBytes(other) => Binary.toBytes(other)
          case s: String => s.getBytes(StandardCharsets.UTF_8)
          case other if Struct.isnode(other) => Struct.jsonify(other, java.util.Map.of("indent", 0))
              .getBytes(StandardCharsets.UTF_8)
          case other => Binary.itemText(other).getBytes(StandardCharsets.UTF_8)
        }
        if (max < bytes.length) throw tooLarge(ctx, code, max, null)
        val wrong = if (file) Transfer.lengthFailure(ctx, bytes.length.toLong, length, true) else null
        if (wrong != null) throw wrong
        bytes
    }
  }
}

object ResultHeaders {
  def resultHeaders(ctx: Context): Result = {
    val response = ctx.response
    val result = ctx.result

    if (result != null) {
      if (response != null && response.headers != null) {
        val hm = Helpers.toMapAny(response.headers)
        result.headers = if (hm != null) hm else new LinkedHashMap[String, Object]()
      } else {
        result.headers = new LinkedHashMap[String, Object]()
      }
    }

    result
  }
}
