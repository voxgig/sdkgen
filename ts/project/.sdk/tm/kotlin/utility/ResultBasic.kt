package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context

fun resultBasic(ctx: Context): KOTLINPACKAGE.core.Result {
  val response = ctx.response
  val result = ctx.result

  if (result != null && response != null) {
    result.status = response.status
    result.statusText = response.statusText

    if (result.status >= 400) {
      val msg = "request: " + result.status + ": " + result.statusText +
        credentialHint(ctx, result.status)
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

// A 401 or 403 to a request the auth step marked as sent without a
// credential says so, and names the options that set one. No mark, no hint.
private fun credentialHint(ctx: Context, status: Int): String {
  val mark = ctx.out["credential"] as? Map<*, *>
  val needs = mark?.get("needs") as? List<*> ?: emptyList<Any?>()
  if ((401 != status && 403 != status) || false != mark?.get("sent") || needs.isEmpty()) {
    return ""
  }
  return ": no credential was sent: " + (if (true == mark?.get("off")) "auth is switched off for this client"
    else "set the " + needs.joinToString(" and ") + " option" + (if (1 < needs.size) "s" else "") + " to send one")
}
