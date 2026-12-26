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
// credential names the options the set takes that the client has not set, and
// the feature it lacked, or says auth is switched off. No mark, no hint.
private fun credentialHint(ctx: Context, status: Int): String {
  val mark = ctx.out["credential"] as? Map<*, *>
  val needs = mark?.get("needs") as? List<*> ?: emptyList<Any?>()
  val unset = (mark?.get("unset") as? List<*> ?: emptyList<Any?>()).map { it.toString() }
  if ((401 != status && 403 != status) || false != mark?.get("sent") || needs.isEmpty()) {
    return ""
  }
  if (true == mark?.get("off")) {
    return ": auth is switched off for this client"
  }
  val last = unset.size - 1
  val named = if (1 < last) unset.subList(0, last).joinToString(", ") + " and " + unset[last]
    else unset.joinToString(" and ")
  val missing = (if (unset.isEmpty()) listOf() else
    listOf("the " + named + (if (1 < unset.size) " options are" else " option is") + " not set")) +
    ((mark?.get("feature") as? String)?.let { listOf("the $it feature is not active") } ?: listOf())
  return if (missing.isEmpty()) "" else ": " + missing.joinToString(if (1 < unset.size) ", and " else " and ")
}
