#include "make_request.hpp"

#include <memory>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

ResponsePtr makeRequest(CtxPtr ctx) {
  if (ctx->out.request) {
    return ctx->out.request;
  }

  SpecPtr spec = ctx->spec;
  UtilityPtr utility = ctx->utility;

  auto response = std::make_shared<Response>();
  auto result = std::make_shared<Result>();
  ctx->result = result;

  if (!spec) throw ctx->makeError("request_no_spec", "Expected context spec property to be defined.");

  Value fetchdef;
  try {
    fetchdef = utility->makeFetchDef(ctx);
  } catch (const SdkErrorPtr& err) {
    response->err = err;
    ctx->response = response;
    spec->step = "postrequest";
    return response;
  }

  if (ctx->ctrl->explain.is_map()) {
    map_put(ctx->ctrl->explain, "fetchdef", fetchdef);
  }

  // What the transport is handed, for the hooks after this step.
  ctx->out.extra["fetchdef"] = fetchdef;

  spec->step = "prerequest";

  Value url = getp(fetchdef, "url");
  Value fetched;
  SdkErrorPtr fetchErr;
  try {
    if (ctx->ctrl->cancelled()) throw ctx->makeError("request_aborted", "request aborted");
    fetched = utility->fetcher(ctx, url.is_string() ? url.as_string() : "", fetchdef);
  } catch (const SdkErrorPtr& err) {
    fetchErr = err;
  }

  // A request that failed once its signal cancelled failed because of it,
  // whatever the transport threw for it.
  if (fetchErr && ctx->ctrl->cancelled()) {
    response->err = ctx->makeError("request_aborted", "request aborted");
  } else if (fetchErr) {
    response->err = fetchErr;
  } else if (is_nullish(fetched)) {
    Value resmap = vmap();
    ctx->response = response; // placeholder
    auto e = ctx->makeError("request_no_response", "response: undefined");
    response = std::make_shared<Response>();
    response->err = e;
  } else if (fetched.is_map()) {
    response = std::make_shared<Response>(fetched);
  } else {
    response->err = ctx->makeError("request_invalid_response", "response: invalid type");
  }

  spec->step = "postrequest";
  ctx->response = response;
  return response;
}

}  // namespace util
}  // namespace sdk
