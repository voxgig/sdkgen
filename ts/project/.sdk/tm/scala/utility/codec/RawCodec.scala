package SCALAPACKAGE.utility

import java.io.{ByteArrayOutputStream, InputStream}
import java.nio.charset.StandardCharsets
import java.util.LinkedHashMap
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

// The raw codec: a response body that is not JSON, read to a bound.
object RawCodec {

  private val DefaultMax = 16777216L

  def maxBuffer(ctx: Context): Long =
    Transfer.numericOption(OptionUtility.option(ctx, OptionUtility.OPTION.get("limit.buffer")),
      Transfer.numericOption(OptionUtility.walk(Schema.optspec, OptionUtility.path("limit.buffer")), DefaultMax))

  private def cancel(body: Object): Unit = body match {
    case in: InputStream => try in.close() catch { case _: Exception => }
    case _ =>
  }

  private def tooLarge(ctx: Context, code: String, max: Long, declared: java.lang.Long): SdkError =
    ctx.makeError(code, "response: body " + (if (declared == null) "is longer than" else
      "of " + declared + " bytes exceeds") + " " + OptionUtility.path("limit.buffer") + " (" + max + " bytes)")

  // The whole body, refused past the bound: by its declared length before a
  // byte is read, else by the count as it arrives. A file is held to its
  // declared length as well, and a failed read of it is the SDK's.
  // A reader of the body where the transport gave one, else the body.
  private def source(response: Response): Object =
    if (response == null) null else if (response.stream != null) response.stream else response.body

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

  // A raw success body: text into the record under `$body`, and as the result's
  // text; bytes only into a binary handle's read, never into the record.
  def readRaw(ctx: Context): Unit = {
    val response = ctx.response
    val result = ctx.result
    val transfer = ctx.ctrl.transfer
    val max = maxBuffer(ctx)

    if (java.lang.Boolean.TRUE == Struct.getprop(Struct.getprop(ctx.point, "response"), "binary")) {
      result.body = null
      if (transfer != null && transfer.get("receive").isInstanceOf[Function2[_, _, _]])
        transfer.get("receive").asInstanceOf[(Context, Response) => Unit](ctx, response)
      else if (transfer != null && "read" == transfer.get("direction")) {
        // A file is a 200's body; any other answer is its status's error.
        val status = if (response == null) -1 else response.status
        if (200 != status) {
          cancel(source(response))
          val err = ctx.makeError("request_status", "request: " + status + ": " +
            (if (response == null) "" else response.statusText))
          err.status = status
          throw err
        }
        try Transfer.answeredFile(ctx, response.headers, true)
        catch { case err: Throwable => cancel(source(response)); throw err }
        transfer.put("bytes", readBounded(ctx, response, max, "binary_too_large", true))
      }
      else cancel(source(response))
      return
    }

    val text = new String(readBounded(ctx, response, max, "response_too_large"), StandardCharsets.UTF_8)
    val out = new LinkedHashMap[String, Object]()
    out.put(Media.RawBody, text)
    result.body = out
    result.text = text
  }
}
