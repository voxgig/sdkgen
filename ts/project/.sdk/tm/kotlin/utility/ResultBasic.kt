package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context

fun resultBasic(ctx: Context): KOTLINPACKAGE.core.Result {
  val response = ctx.response
  val result = ctx.result

  if (result != null && response != null) {
    result.status = response.status
    result.statusText = response.statusText

    if (result.status >= 400) {
      val msg = "request: " + result.status + ": " + result.statusText
      val existing = result.err
      if (existing != null) {
        val prevmsg = existing.message
        result.err = ctx.makeError("request_status", "$prevmsg: $msg")
      } else {
        result.err = ctx.makeError("request_status", msg)
      }
    } else if (response.err != null) {
      result.err = response.err
    }
  }

  return result!!
}
