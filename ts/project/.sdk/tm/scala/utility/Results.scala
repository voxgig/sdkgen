package SCALAPACKAGE.utility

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
        Seq(response.stream, response.body).collectFirst { case in: java.io.InputStream => in } match {
          case Some(in) =>
            val text = try new String(in.readNBytes(ErrorBodyMax), java.nio.charset.StandardCharsets.UTF_8)
              catch { case _: Exception => "" }
              finally try in.close() catch { case _: Exception => }
            result.text = text
            if (text.trim.nonEmpty) result.body = try Json.parse(text) catch { case _: RuntimeException => null }
            return result
          case None =>
        }
      }
      if (response != null && response.jsonFunc != null && response.body != null) {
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
