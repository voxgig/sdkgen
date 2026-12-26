package KOTLINPACKAGE.utility.codec

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.ResultBody
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.struct.Struct

/** The reader of a raw response body. */
object RawCodec {

  // A raw success body: text into the record under `$body`, and as the result's
  // text; bytes only into a binary handle's read, never into the record.
  fun readRaw(ctx: Context) {
    val response = ctx.response
    val result = ctx.result!!
    val transfer = ctx.ctrl.transfer

    if (true == Struct.getprop(Struct.getprop(ctx.point, "response", null), "binary", null)) {
      result.body = null
      @Suppress("UNCHECKED_CAST")
      val receive = transfer?.get("receive") as? (Context, Response?) -> Unit
      if (receive != null) {
        receive(ctx, response)
      } else if (transfer != null && "read" == transfer["direction"]) {
        // A file is a 200's body; any other answer is its status's error.
        val status = response?.status ?: -1
        if (200 != status) {
          ResultBody.cancel(response?.body)
          val failed = ctx.makeError("request_status", "request: $status: " + (response?.statusText ?: ""))
          failed.status = status
          throw failed
        }
        try {
          Transfer.answeredFile(ctx, response!!.headers, true)
        } catch (e: RuntimeException) {
          ResultBody.cancel(response!!.body)
          throw e
        }
        transfer["bytes"] = ResultBody.readBounded(ctx, response, Media.maxBuffer(ctx),
          "binary_too_large", true)
      } else {
        ResultBody.cancel(response?.body)
      }
      return
    }

    val text = ResultBody.readText(ctx, response)
    result.body = linkedMapOf<String, Any?>(Media.RAW_BODY to text)
    result.text = text
  }
}
