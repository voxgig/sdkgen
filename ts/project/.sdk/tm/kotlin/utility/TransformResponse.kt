package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.utility.struct.Struct

private val FORM_PATH = Regex("`([^`$.]+(?:\\.[^`$.]+)*)`")

// The path of a transform that is one plain path, else null: it reads a value
// and shapes none, so its reader takes the value as it stands.
internal fun formPath(form: Any?): String? =
  (form as? String)?.let { FORM_PATH.matchEntire(it) }?.groupValues?.get(1)

// Null for a path that leads nowhere, as transform() gives.
internal fun readPath(source: Map<String, Any?>, path: String): Any? =
  Struct.getpath(source, path).takeIf { it !== Struct.UNDEF }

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

  val path = formPath(resform)
  val resdata = if (path == null) Struct.transform(data, resform) else readPath(data, path)

  result.resdata = resdata
  return resdata
}
