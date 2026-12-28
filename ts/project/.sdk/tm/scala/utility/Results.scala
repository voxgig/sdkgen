package SCALAPACKAGE.utility

import java.io.{ByteArrayOutputStream, InputStream}
import java.nio.charset.StandardCharsets
import java.util.{LinkedHashMap, Map => JMap}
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
      if (response != null && result.err == null && response.err == null && result.status < 400 &&
          "raw" == Struct.getprop(Struct.getprop(ctx.point, "response"), "kind") &&
          raw.isInstanceOf[Function1[_, _]]) {
        raw.asInstanceOf[CtxFn[Unit]](ctx)
        return result
      }
      // An error answer to a file point is read to a bound; the rest is let go.
      if (response != null && result.status >= 400 &&
          java.lang.Boolean.TRUE == Struct.getprop(Struct.getprop(ctx.point, "response"), "binary")) {
        Seq(response.stream, response.body).collectFirst { case in: InputStream => in } match {
          case Some(in) =>
            val text = try new String(in.readNBytes(ErrorBodyMax), StandardCharsets.UTF_8)
              catch { case _: Exception => "" }
              finally try in.close() catch { case _: Exception => }
            result.text = text
            if (text.trim.nonEmpty) result.body = try Json.parse(Media.jsonText(text)) catch { case _: RuntimeException => null }
            return result
          case None =>
        }
      }
      if (source(response) != null && result.err == null && isEventAnswer(ctx, result.status, response.headers)) {
        readEvents(ctx, response, result)
        return result
      }
      if (response != null && response.jsonFunc != null && (response.body != null || response.jsonOnly)) {
        result.body = response.jsonFunc.get()
      }
      else if (response != null && result.err != null) {
        Fetcher.closeBody(response)
      }
      if (response != null) {
        response.body match { case text: String => result.text = text; case _ => }
      }
      if (response != null && response.unreadable) {
        val sent = if (ctx.spec == null) null else ctx.spec.headers
        result.err = Response.unreadableBody(ctx, result.status, result.headers, response.body,
          sent, result.err)
      }
    }

    result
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
      else try response.jsonFunc.get() catch { case _: RuntimeException => null }
    if (result.body != null) {
      result.text = response.body match { case text: String => text; case _ => null }
      return
    }
    try { result.text = readText(ctx, response) }
    catch { case refused: SdkError => result.err = refused; return }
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
    new String(readBounded(ctx, response, Media.maxBuffer(ctx), "response_too_large"), StandardCharsets.UTF_8)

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
