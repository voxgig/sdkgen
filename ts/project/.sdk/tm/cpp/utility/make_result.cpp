#include "make_result.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

ResultPtr makeResult(CtxPtr ctx) {
  if (ctx->out.result) {
    return ctx->out.result;
  }

  UtilityPtr utility = ctx->utility;
  OperationPtr op = ctx->op;
  SpecPtr spec = ctx->spec;
  ResultPtr result = ctx->result;

  if (!spec) throw ctx->makeError("result_no_spec", "Expected context spec property to be defined.");
  if (!result) throw ctx->makeError("result_no_result", "Expected context result property to be defined.");

  spec->step = "result";

  utility->transformResponse(ctx);

  // Value has no slot for an entity, so the operation makes one of each
  // record that a list holds.
  if (op->name == "list" && !result->resdata.is_list()) result->resdata = vlist();

  if (ctx->ctrl->explain.is_map()) {
    map_put(ctx->ctrl->explain, "result", result->toValue());
  }

  return result;
}

}  // namespace util
}  // namespace sdk
