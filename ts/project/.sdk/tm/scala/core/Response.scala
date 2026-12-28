package SCALAPACKAGE.core

import java.util.{Map => JMap}
import java.util.function.Supplier
import SCALAPACKAGE.utility.struct.Struct

// A transport-level response (thin wrapper over the fetcher's map shape).
class Response(resmap: JMap[String, Object]) {

  var status: Int = -1
  var statusText: String = ""
  var headers: Object = null
  var jsonFunc: Supplier[Object] = null
  var body: Object = null
  // An answer that names no body is read by its json alone.
  var jsonOnly: Boolean = false
  // A reader of the body, its headers readable before the first byte.
  var stream: Object = null
  var err: RuntimeException = null
  // Set by a transport that could not read a non-blank body as JSON.
  var unreadable: Boolean = false

  locally {
    val s = Struct.getprop(resmap, "status")
    if (s != null) status = Helpers.toInt(s)

    Struct.getprop(resmap, "statusText") match { case st: String => statusText = st; case _ => }

    headers = Struct.getprop(resmap, "headers", null)

    Struct.getprop(resmap, "json") match {
      case jf: Supplier[_] => jsonFunc = jf.asInstanceOf[Supplier[Object]]
      case _ =>
    }

    body = Struct.getprop(resmap, "body", null)
    jsonOnly = body == null && resmap != null && Response.hasBody(resmap)
    if (jsonFunc != null && 400 <= status) jsonFunc = Response.quiet(jsonFunc)

    stream = Struct.getprop(resmap, "stream", null) match {
      case null => if (body.isInstanceOf[java.io.InputStream]) body else null
      case s => s
    }

    Struct.getprop(resmap, "err") match {
      case e: RuntimeException => err = e
      case _ =>
    }

    unreadable = java.lang.Boolean.TRUE == Struct.getprop(resmap, "unreadable")
  }
}

object Response {
  private val PreviewLength = 160

  // Whether an answer has a body to read. A null one is no content; one left
  // out is read by the answer's json, unless its status or its length says none.
  def hasBody(res: JMap[String, Object]): Boolean =
    if (res.containsKey("body")) res.get("body") != null
    else {
      val status = Helpers.toInt(res.get("status"))
      status != 204 && status != 304 && "0" != headerValue(res.get("headers"), "content-length")
    }

  // An HTTP failure stays the error where its json throws.
  private def quiet(json: Supplier[Object]): Supplier[Object] = () =>
    try json.get()
    catch { case _: RuntimeException => null }

  // A body that is not JSON. An HTTP failure keeps its own error, with the
  // response described; otherwise the code tells a wrong content type from
  // malformed JSON.
  def unreadableBody(ctx: Context, status: Int, headers: Object, text: Object, sent: Object,
      failed: RuntimeException): RuntimeException = {
    val ctype = headerValue(headers, "content-type")
    val agent = clean(ctx, headerValue(sent, "user-agent"))
    val detail = "HTTP " + status + ", content-type " + (if (ctype.isEmpty) "none" else ctype) +
      ", user-agent " + (if (agent.isEmpty) "transport default" else agent) +
      (if (text != null && !isBinaryResponse(ctx.point, ctype)) ", body: " + preview(ctx, text) else "")

    failed match {
      case null if ctype.isEmpty || ctype.toLowerCase(java.util.Locale.ROOT).contains("json") =>
        ctx.makeError("response_json_invalid", "response: body is not valid JSON (" + detail + ")")
      case null =>
        ctx.makeError("response_content_type",
          "response: expected JSON, got " + ctype + " (" + detail + ")")
      case e: SdkError =>
        e.msg += " (" + detail + ")"
        e
      case e =>
        new RuntimeException(e.getMessage + " (" + detail + ")", e)
    }
  }

  // What a transport's json threw, as a call reports it.
  def bodyError(ctx: Context, status: Int, headers: Object, sent: Object, failed: RuntimeException,
      err: RuntimeException): RuntimeException =
    if (isJsonFailure(err)) unreadableBody(ctx, status, headers, null, sent, failed)
    else if (failed != null) failed
    else readError(ctx, status, headers, err)

  // Scala has no JSON parser of its own: each library names its failure for
  // JSON, in the class or, as this SDK's, in the message.
  private def isJsonFailure(err: Throwable): Boolean =
    Iterator.iterate(err)(_.getCause).takeWhile(e => e != null && !e.isInstanceOf[SdkError]).exists { e =>
      val name = e.getClass.getName.toLowerCase(java.util.Locale.ROOT)
      Seq("json", "jackson", "circe").exists(name.contains) || String.valueOf(e.getMessage).startsWith("json: ")
    }

  // A body that stopped before its end, named by the failure's kind alone: its
  // message can carry a value.
  def readError(ctx: Context, status: Int, headers: Object, err: Exception): SdkError = err match {
    case coded: SdkError => coded
    case _ if ctx.ctrl.cancelled => ctx.makeError("request_aborted", "request aborted")
    case _ =>
      val ctype = headerValue(headers, "content-type")
      val out = ctx.makeError("response_body_read", "response: body could not be read (" +
        err.getClass.getSimpleName + ") (HTTP " + status + ", content-type " +
        (if (ctype.isEmpty) "none" else ctype) + ")")
      out.initCause(err)
      out
  }

  def headerValue(headers: Object, name: String): String = headers match {
    case hm: JMap[_, _] =>
      val it = hm.entrySet().iterator()
      while (it.hasNext) {
        val e = it.next()
        if (name.equalsIgnoreCase(String.valueOf(e.getKey))) return String.valueOf(e.getValue)
      }
      ""
    case _ => ""
  }

  private def clean(ctx: Context, s: String): String =
    if (ctx.utility == null || ctx.utility.clean == null) s
    else String.valueOf(ctx.utility.clean(ctx, s))

  private val TextMedia = "json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql".r

  // A response whose body is bytes, a file's: by the model, or by the type it
  // declares. Text is no declared type, text/*, or a structured text format.
  // Only text is quoted, and clean describes bytes.
  def isBinaryResponse(point: JMap[String, Object], ctype: String): Boolean = {
    val binary = if (point == null) null else point.get("response") match {
      case response: JMap[_, _] => response.get("binary")
      case _ => null
    }
    if (java.lang.Boolean.TRUE == binary) true
    else {
      val media = ctype.split(";", 2)(0).trim.toLowerCase(java.util.Locale.ROOT)
      !(media.isEmpty || media.startsWith("text/") || TextMedia.findFirstIn(media).isDefined)
    }
  }

  // Cleaned whole: a secret the bound would split could leave its prefix.
  private def preview(ctx: Context, text: Object): String = {
    val flat = clean(ctx, String.valueOf(text).replaceAll("\\s+", " ").trim)
    if (flat.codePointCount(0, flat.length) <= PreviewLength) flat
    else flat.substring(0, flat.offsetByCodePoints(0, PreviewLength)) + "..."
  }
}
