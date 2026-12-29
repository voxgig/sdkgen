package SCALAPACKAGE.utility

import java.util.{ArrayList, List => JList, Locale, Map => JMap}
import java.util.function.Supplier
import SCALAPACKAGE.core.BinarySource
import SCALAPACKAGE.utility.struct.Struct

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.
object Media {

  // The data key holding a raw request body. Like `$action`, it can never be
  // a declared argument name.
  val RawBody: String = "$body"

  // A body's text as the JSON parser takes it, without a byte-order mark at
  // its start.
  def jsonText(text: String): String = text.stripPrefix("\uFEFF")

  // The json of an answer whose text its transport has read already.
  final class TextJson(private val text: String, value: Object) extends Supplier[Object] {
    @volatile private var taken = false

    override def get(): Object = { taken = true; value }
  }

  object TextJson {
    // Whether a reading of the answer's text would give what its json is to
    // give. One who took that value may have changed it, so not once it is taken.
    def unread(answer: JMap[String, Object]): Boolean = answer.get("json") match {
      case json: TextJson => !json.taken && json.text == answer.get("body")
      case _ => false
    }
  }

  def isJsonMedia(media: Object): Boolean = {
    val m = (media match { case s: String => s; case _ => "" })
      .split(";", 2)(0).trim.toLowerCase(Locale.ROOT)
    m == "application/json" || m == "text/json" || m.endsWith("+json")
  }

  // A server's event stream: text, and no record. A 204 or a 304 has no body.
  def isEventStream(status: Int, headers: Object): Boolean =
    status < 400 && 204 != status && 304 != status && "text/event-stream" ==
      Transfer.essence(SCALAPACKAGE.core.Response.headerValue(headers, "content-type"))

  // Every response type a point declares, in model order.
  def declaredMedia(point: Object): JList[String] = {
    val res = Struct.getprop(point, "response")
    val types = new ArrayList[String]()
    Struct.getprop(res, "media") match { case m: String if m.nonEmpty => types.add(m); case _ => }
    Struct.getprop(res, "alternatives") match {
      case alts: JList[_] =>
        alts.forEach { alt =>
          Struct.getprop(alt, "media") match { case m: String if m.nonEmpty => types.add(m); case _ => }
        }
      case _ =>
    }
    types
  }

  // The declared type a call names with ctrl.accept, in its declared spelling.
  def chosenMedia(point: Object, accept: String): String = {
    val want = accept.trim.toLowerCase(java.util.Locale.ROOT)
    val it = declaredMedia(point).iterator()
    var found: String = null
    while (found == null && it.hasNext) {
      val media = it.next()
      if (want == media.toLowerCase(java.util.Locale.ROOT)) found = media
    }
    found
  }

  // The declared JSON type alone, else every declared type in the model's
  // order; null when no success response declares a body.
  def acceptOf(point: Object): String = {
    val res = Struct.getprop(point, "response")
    Struct.getprop(res, "media") match {
      case media: String if media.nonEmpty =>
        if ("json" == Struct.getprop(res, "kind")) media
        else {
          val types = new ArrayList[String]()
          types.add(media)
          Struct.getprop(res, "alternatives") match {
            case alts: JList[_] =>
              alts.forEach { alt =>
                Struct.getprop(alt, "media") match {
                  case m: String if m.nonEmpty => types.add(m)
                  case _ =>
                }
              }
            case _ =>
          }
          String.join(", ", types)
        }
      case _ => null
    }
  }

  def isRawRequest(point: Object): Boolean =
    "raw" == Struct.getprop(Struct.getprop(point, "body"), "kind")

  def isJsonRequest(point: Object): Boolean =
    "json" == Struct.getprop(Struct.getprop(point, "body"), "kind")

  // Bytes, a stream and a text go as given, but a text on a point that declares
  // a JSON body is JSON, as every other value is. Where it declares none, a body
  // JSON has no form for is the transport's to send, but not a file source.
  def requestBody(point: Object, body: Object): Object = body match {
    case _: Array[Byte] | _: java.io.InputStream => body
    case text: CharSequence if !isJsonRequest(point) => text.toString
    case _ =>
      val value = Plain.plain(body)
      if (isJsonRequest(point) || Plain.hasForm(value) || value.isInstanceOf[BinarySource]) Plain.jsonBody(value)
      else value
  }

  private def hasHeader(headers: JMap[String, Object], name: String): Boolean =
    headers.keySet().stream().anyMatch(k => k != null && k.toLowerCase(Locale.ROOT) == name)

  // A caller's accept wins. A declared request type replaces each JSON
  // content-type, the SDK default, and leaves any other the caller set.
  def headers(point: Object, headers: JMap[String, Object]): JMap[String, Object] = {
    val accept = acceptOf(point)
    if (accept != null && !hasHeader(headers, "accept")) {
      headers.put("accept", accept)
    }

    val body = Struct.getprop(point, "body")
    val kind = Struct.getprop(body, "kind")
    Struct.getprop(body, "media") match {
      case media: String if media.nonEmpty && ("raw" == kind || "json" == kind) =>
        headers.entrySet().removeIf(e => e.getKey != null &&
          e.getKey.toLowerCase(Locale.ROOT) == "content-type" && isJsonMedia(e.getValue))
        if (!hasHeader(headers, "content-type")) {
          headers.put("content-type", media)
        }
      case _ =>
    }

    headers
  }

  // Bytes, an InputStream, a source or a String, sent as they are. An
  // InputStream can be read once, so it is read here, before the first
  // attempt, and a retry sends the same bytes again.
  def rawBody(ctx: SCALAPACKAGE.core.Context, sources: JMap[String, Object]): Object = {
    val body = if (sources == null) null else sources.get(RawBody)
    body match {
      case source: SCALAPACKAGE.core.BinarySource => source.data
      case source: SCALAPACKAGE.core.BinarySourceBase =>
        new SCALAPACKAGE.core.BodyPlan(Seq(source), source.mediaType)
      case stream: java.io.InputStream => readWithin(ctx, stream)
      case other => other
    }
  }

  // A caller's bare stream, read whole within limit.buffer; past it the read
  // stops, the stream is closed, and nothing is sent.
  private def readWithin(ctx: SCALAPACKAGE.core.Context, stream: java.io.InputStream): Array[Byte] = {
    val max = maxBuffer(ctx)
    val out = new java.io.ByteArrayOutputStream()
    val buf = new Array[Byte](8192)
    var n = stream.read(buf)
    while (0 <= n) {
      if (max < out.size().toLong + n) {
        try stream.close() catch { case _: Exception => }
        throw ctx.makeError("binary_too_large", "A stream given as the body is read into memory " +
          "before it is sent, and this one is longer than " + OptionUtility.path("limit.buffer") +
          " (" + max + " bytes): " +
          "send it as client.binary.stream(...), which the binary feature streams.")
      }
      out.write(buf, 0, n)
      n = stream.read(buf)
    }
    out.toByteArray
  }

  def maxBuffer(ctx: SCALAPACKAGE.core.Context): Long =
    Transfer.numericOption(OptionUtility.option(ctx, OptionUtility.OPTION.get("limit.buffer")),
      Transfer.numericOption(OptionUtility.walk(SCALAPACKAGE.core.Schema.optspec, OptionUtility.path("limit.buffer")),
        16777216L))
}
