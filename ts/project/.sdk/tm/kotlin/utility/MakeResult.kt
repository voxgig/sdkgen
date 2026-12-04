package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Result

@Suppress("UNCHECKED_CAST")
fun makeResult(ctx: Context): Result {
  val outResult = ctx.out["result"]
  if (outResult is Result) {
    return outResult
  }

  val utility = ctx.utility!!
  val op = ctx.op
  val entity = ctx.entity
  val spec = ctx.spec
  val result = ctx.result

  if (spec == null) {
    throw ctx.makeError("result_no_spec", "Expected context spec property to be defined.")
  }
  if (result == null) {
    throw ctx.makeError("result_no_result", "Expected context result property to be defined.")
  }

  spec.step = "result"

  utility.transformResponse(ctx)

  if ("list" == op.name) {
    val resdata = result.resdata
    result.resdata = mutableListOf<Any?>()

    if (resdata is List<*> && resdata.isNotEmpty() && entity != null) {
      val entities = mutableListOf<Any?>()
      for (entry in resdata) {
        val ent = entity.make()
        ent.data(entry)
        entities.add(ent)
      }
      result.resdata = entities
    }
  }

  if (ctx.ctrl.explain != null) {
    ctx.ctrl.explain!!["result"] = result
  }

  return result
}
