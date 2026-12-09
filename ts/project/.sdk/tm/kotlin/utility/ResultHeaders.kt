package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers

fun resultHeaders(ctx: Context): KOTLINPACKAGE.core.Result {
  val response = ctx.response
  val result = ctx.result

  if (result != null) {
    if (response != null && response.headers != null) {
      val hm = Helpers.toMapAny(response.headers)
      result.headers = hm ?: linkedMapOf()
    } else {
      result.headers = linkedMapOf()
    }
  }

  return result!!
}
