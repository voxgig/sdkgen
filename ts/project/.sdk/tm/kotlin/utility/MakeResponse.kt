package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Response

@Suppress("UNCHECKED_CAST")
fun makeResponse(ctx: Context): Response {
  val outResponse = ctx.out["response"]
  if (outResponse is Response) {
    return outResponse
  }

  val utility = ctx.utility!!
  val spec = ctx.spec
  val result = ctx.result
  val response = ctx.response

  if (spec == null) {
    throw ctx.makeError("response_no_spec", "Expected context spec property to be defined.")
  }
  if (response == null) {
    throw ctx.makeError("response_no_response", "Expected context response property to be defined.")
  }
  if (result == null) {
    throw ctx.makeError("response_no_result", "Expected context result property to be defined.")
  }

  spec.step = "response"

  try {
    utility.resultBasic(ctx)
    utility.resultHeaders(ctx)
    utility.resultBody(ctx)

    // GraphQL reports failures as a top-level `errors` array under HTTP 200,
    // so resultBasic's status check never sees them. Lift them here, before
    // the response transform tries to unwrap data that is not there.
    utility.graphqlErrors(ctx)

    utility.transformResponse(ctx)

    // A transfer that goes on from what this answer holds, such as a link.
    val answered = ctx.ctrl.transfer?.get("answered") as? (Context) -> Unit
    if (result.err == null && answered != null) {
      answered(ctx)
    }
  } catch (err: RuntimeException) {
    throw abortError(ctx, err)
  }

  if (result.err == null) {
    result.ok = true
  }

  if (ctx.ctrl.explain != null) {
    ctx.ctrl.explain!!["result"] = result
  }

  return response
}
