package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

fun transformResponse(ctx: Context): Any? {
  val result = ctx.result

  if (ctx.spec != null) {
    ctx.spec!!.step = "resform"
  }

  if (result == null || !result.ok) {
    return null
  }

  if (ResultBody.isEventRecord(ctx)) {
    result.resdata = result.body
    return result.resdata
  }

  val transform = Helpers.toMapAny(Struct.getprop(ctx.point, "transform"))
    ?: return null

  val resform = Struct.getprop(transform, "res", null)
    ?: return null

  val data = linkedMapOf<String, Any?>()
  data["ok"] = result.ok
  data["status"] = result.status
  data["statusText"] = result.statusText
  data["headers"] = result.headers
  data["body"] = result.body
  data["err"] = result.err
  data["resdata"] = result.resdata
  data["resmatch"] = result.resmatch

  val resdata = Struct.transform(data, resform)

  result.resdata = resdata
  return resdata
}
