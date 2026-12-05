#include "make_error.hpp"

#include <exception>
#include <memory>

#include "clean.hpp"
#include "done.hpp"
#include "feature_hook.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

Value makeError(CtxPtr ctx, SdkErrorPtr err) {
  std::string opname = (!ctx->op) ? "" : ctx->op->name;
  if (opname.empty() || opname == "_") opname = "unknown operation";

  ResultPtr result = ctx->result;
  if (!result) result = std::make_shared<Result>();
  result->ok = false;

  if (!err) err = result->err;
  if (!err) err = ctx->makeError("unknown", "unknown error");

  // The source error is cleaned too: it stays reachable through the
  // response it came from.
  cleanError(ctx, err);

  std::string errmsg = err->getMessage();
  std::string msg = "ProjectNameSDK: " + opname + ": " + errmsg;

  result->err = nullptr;

  SpecPtr spec = ctx->spec;

  std::string code = err->code;

  auto sdkErr = std::make_shared<SdkError>(code, msg, ctx.get());
  sdkErr->result = result->toValue();
  sdkErr->spec = spec ? spec->toValue() : Value::undef();
  sdkErr->status = result->status;
  sdkErr->cause = err->cause;
  sdkErr->timeout = err->timeout;
  sdkErr->resume = err->resume;
  cleanError(ctx, sdkErr);

  if (ctx->ctrl->explain.is_map()) {
    Value errRecord = vmap();
    map_put(errRecord, "code", Value(sdkErr->code));
    map_put(errRecord, "message", Value(sdkErr->msg));
    map_put(ctx->ctrl->explain, "err", errRecord);
    // A pipeline failure reaches here without passing done, so the record
    // is cleaned on this path as well.
    cleanExplain(ctx);
  }

  ctx->ctrl->err = sdkErr;

  // Fire PreUnexpected so features hooked on it close/record error paths that
  // never reach PreDone (e.g. a PrePoint short-circuit). Fires after
  // ctx->ctrl->err is set so hooks can read the error; features guard against
  // double-recording when PreDone fired. What a hook throws here replaces the
  // error, and leaves cleaned too.
  SdkErrorPtr raised = sdkErr;
  try {
    featureHook(ctx, "PreUnexpected");
  } catch (const SdkErrorPtr& hookerr) {
    raised = hookerr;
  } catch (const std::exception& e) {
    raised = ctx->makeError("unexpected", e.what());
  }
  if (raised != sdkErr) {
    cleanError(ctx, raised);
    cleanExplain(ctx);
    ctx->ctrl->err = raised;
  }

  if (is_false(ctx->ctrl->throwing)) {
    return result->resdata;
  }

  throw raised;
}

}  // namespace util
}  // namespace sdk
