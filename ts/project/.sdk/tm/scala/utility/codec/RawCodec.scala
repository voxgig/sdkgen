package SCALAPACKAGE.utility

import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

// The raw codec: a response body that is not JSON.
object RawCodec {

  // A raw success body: text into the record under `$body`, and as the result's
  // text; bytes only into a binary handle's read, never into the record.
  def readRaw(ctx: Context): Unit = {
    val response = ctx.response
    val result = ctx.result
    val transfer = ctx.ctrl.transfer

    if (java.lang.Boolean.TRUE == Struct.getprop(Struct.getprop(ctx.point, "response"), "binary")) {
      result.body = null
      if (transfer != null && transfer.get("receive").isInstanceOf[Function2[_, _, _]])
        transfer.get("receive").asInstanceOf[(Context, Response) => Unit](ctx, response)
      else if (transfer != null && "read" == transfer.get("direction")) {
        // A file is a 200's body; any other answer is its status's error.
        val status = if (response == null) -1 else response.status
        if (200 != status) {
          ResultBody.cancel(ResultBody.source(response))
          val err = ctx.makeError("request_status", "request: " + status + ": " +
            (if (response == null) "" else response.statusText))
          err.status = status
          throw err
        }
        try Transfer.answeredFile(ctx, response.headers, true)
        catch { case err: Throwable => ResultBody.cancel(ResultBody.source(response)); throw err }
        transfer.put("bytes", ResultBody.readBounded(ctx, response, Media.maxBuffer(ctx), "binary_too_large", true))
      }
      else ResultBody.cancel(ResultBody.source(response))
      return
    }

    result.text = ResultBody.readText(ctx, response)
    result.body = ResultBody.textRecord(result.text)
  }
}
