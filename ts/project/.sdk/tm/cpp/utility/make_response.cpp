#include "make_response.hpp"

#include "graphql.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

ResponsePtr makeResponse(CtxPtr ctx) {
  if (ctx->out.response) {
    return ctx->out.response;
  }

  UtilityPtr utility = ctx->utility;
  SpecPtr spec = ctx->spec;
  ResultPtr result = ctx->result;
  ResponsePtr response = ctx->response;

  if (!spec) throw ctx->makeError("response_no_spec", "Expected context spec property to be defined.");
  if (!response) throw ctx->makeError("response_no_response", "Expected context response property to be defined.");
  if (!result) throw ctx->makeError("response_no_result", "Expected context result property to be defined.");

  spec->step = "response";

  utility->resultBasic(ctx);
  utility->resultHeaders(ctx);
  utility->resultBody(ctx);

  // GraphQL reports failures as a top-level `errors` array under HTTP 200,
  // so resultBasic's status check never sees them. Lift them here, before
  // the response transform tries to unwrap data that is not there.
  graphqlErrors(ctx);

  utility->transformResponse(ctx);

  if (!result->err) result->ok = true;

  if (ctx->ctrl->explain.is_map()) {
    map_put(ctx->ctrl->explain, "result", result->toValue());
  }

  return response;
}

}  // namespace util
}  // namespace sdk
