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
    // A copy without the transfer record, which holds what the transfer moved.
    val explained = LinkedHashMap(fetchdef)
    explained.remove("transfer")
    explained.remove("reopen")
    ctx.ctrl.explain!!["fetchdef"] = explained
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
    (spec.body as? BodyPlan)?.checkEmpty(ctx, fetchdef["body"] as java.io.InputStream, ctx.ctrl.signal)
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
    Transfer.registerLocation(ctx, if (url is String) url else "", fetched as Map<String, Any?>)
    response = Response(fetched as MutableMap<String, Any?>)
  } else {
    response.err = ctx.makeError("request_invalid_response", "response: invalid type")
  }

  // A source that failed while the transport read it says why; the
  // transport's own report names only itself.
  val failure = (spec.body as? BodyPlan)?.failure
  (spec.body as? BodyPlan)?.release()
  if (failure != null && response.err != null) {
    response.err = failure
  }

  spec.step = "postrequest"
  ctx.response = response

  return response
}
