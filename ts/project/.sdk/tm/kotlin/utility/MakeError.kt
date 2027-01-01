package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkError

// makeError finalises a failed operation: wraps the causing error in an
// SdkError carrying the cleaned result and spec, records it on ctx.ctrl,
// and either throws it (default) or — when ctrl.throw is false — returns
// the result's fallback resdata instead.
fun makeError(ctx: Context, errIn: RuntimeException?): Any? {
  var opname = ctx.op.name
  if ("" == opname || "_" == opname) {
    opname = "unknown operation"
  }

  var result = ctx.result
  if (result == null) {
    result = Result(linkedMapOf())
  }
  result.ok = false

  var err = errIn
  if (err == null) {
    err = result.err
  }
  if (err == null) {
    err = ctx.makeError("unknown", "unknown error")
  }

  val errmsg = err.message ?: err.toString()
  var msg = "ProjectNameSDK: $opname: $errmsg"
  msg = clean(ctx, msg) as String

  result.err = null

  val spec = ctx.spec

  if (ctx.ctrl.explain != null) {
    cleanExplain(ctx)
    val errRecord = linkedMapOf<String, Any?>()
    errRecord["message"] = msg
    ctx.ctrl.explain!!["err"] = errRecord
  }

  var code = ""
  if (err is SdkError) {
    code = clean(ctx, err.code) as String
  }

  val sdkErr = SdkError(code, msg, ctx)
  sdkErr.result = clean(ctx, result)
  sdkErr.spec = clean(ctx, spec)
  sdkErr.status = result.status
  if (err is SdkError) {
    sdkErr.resume = clean(ctx, err.resume)
    sdkErr.timeout = clean(ctx, err.timeout)
  }
  callerCause(ctx, err)?.let { sdkErr.initCause(it) }

  ctx.ctrl.err = sdkErr

  // Fire PreUnexpected so features hooked on it close/record error paths that
  // never reach PreDone (e.g. a PrePoint short-circuit). Fires after
  // ctx.ctrl.err is set so hooks can read the error; features guard against
  // double-recording when PreDone already fired.
  ctx.utility?.let { it.featureHook(ctx, "PreUnexpected") }

  if (ctx.ctrl.throwing == false) {
    return result.resdata
  }

  throw sdkErr
}
