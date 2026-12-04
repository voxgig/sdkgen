package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result

@Suppress("UNCHECKED_CAST")
fun makeRequest(ctx: Context): Response {
  val outRequest = ctx.out["request"]
  if (outRequest is Response) {
    return outRequest
  }

  val utility = ctx.utility!!

  var response = Response(linkedMapOf())
  val result = Result(linkedMapOf())
  ctx.result = result

  val spec = ctx.spec
    ?: throw ctx.makeError("request_no_spec", "Expected context spec property to be defined.")

  val fetchdef: MutableMap<String, Any?>
  try {
    fetchdef = utility.makeFetchDef(ctx)
  } catch (err: RuntimeException) {
    response.err = err
    ctx.response = response
    spec.step = "postrequest"
    return response
  }

  if (ctx.ctrl.explain != null) {
    ctx.ctrl.explain!!["fetchdef"] = fetchdef
  }

  // What the transport is handed, for the hooks after this step.
  ctx.out["fetchdef"] = fetchdef

  spec.step = "prerequest"

  val url = fetchdef["url"]
  var fetched: Any? = null
  var fetchErr: RuntimeException? = null
  try {
    if (ctx.ctrl.cancelled) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
    fetched = utility.fetcher(ctx, if (url is String) url else "", fetchdef)
  } catch (err: RuntimeException) {
    fetchErr = err
  }

  // A request that failed once its signal was done failed because of it,
  // whatever the transport threw for it.
  if (fetchErr != null && ctx.ctrl.cancelled) {
    response.err = ctx.makeError("request_aborted", "request aborted")
  } else if (fetchErr != null) {
    response.err = fetchErr
  } else if (fetched == null) {
    val resmap = linkedMapOf<String, Any?>()
    resmap["err"] = ctx.makeError("request_no_response", "response: undefined")
    response = Response(resmap)
  } else if (fetched is MutableMap<*, *>) {
    response = Response(fetched as MutableMap<String, Any?>)
  } else {
    response.err = ctx.makeError("request_invalid_response", "response: invalid type")
  }

  spec.step = "postrequest"
  ctx.response = response

  return response
}
