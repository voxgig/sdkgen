#include "make_request.hpp"

#include <memory>

#include "binary.hpp"
#include "transfer.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

Value readWithin(CtxPtr ctx, const Value& stream, std::size_t max) {
  std::string data;
  for (;;) {
    Value chunk;
    try {
      chunk = callValue(stream, Value::undef());
    } catch (...) {
      throw ctx->makeError("binary_source_refused", "The stream given as the body failed.");
    }
    if (!chunk.is_string() || chunk.as_string().empty()) break;
    if (max < data.size() + chunk.as_string().size()) {
      callValue(stream, Value("cancel"));
      throw ctx->makeError("binary_too_large", "A stream given as the body is read into memory "
        "before it is sent, and this one is longer than " + optionPath("limit.buffer") + " (" +
        std::to_string(max) + " bytes): send it as binary::stream(client, ...), which the "
        "binary feature streams.");
    }
    data += chunk.as_string();
  }
  return Value(data);
}

}  // namespace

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

  // A caller's bare stream can be read once; read it now, within limit.buffer,
  // so that a retry sends the same bytes. A source's stream is never buffered.
  Value bare = getp(fetchdef, "body");
  if (!spec->plan && bare.is_injector()) {
    try {
      map_put(fetchdef, "body", readWithin(ctx, bare, maxBuffer(ctx)));
    } catch (const SdkErrorPtr& err) {
      response->err = err;
      ctx->response = response;
      spec->step = "postrequest";
      return response;
    }
  }

  // Not the transfer record or reopen: what the explain record holds is the
  // caller's to print.
  if (ctx->ctrl->explain.is_map()) {
    Value shown = vmap();
    for (const auto& kv : *fetchdef.as_map()) {
      if ("transfer" != kv.first && "reopen" != kv.first) map_put(shown, kv.first, kv.second);
    }
    map_put(ctx->ctrl->explain, "fetchdef", shown);
  }

  // What the transport is handed, for the hooks after this step.
  ctx->out.extra["fetchdef"] = fetchdef;

  spec->step = "prerequest";

  Value url = getp(fetchdef, "url");
  Value fetched;
  SdkErrorPtr fetchErr;
  try {
    if (ctx->ctrl->cancelled()) throw ctx->makeError("request_aborted", "request aborted");
    if (spec->plan) spec->plan->checkEmpty();
    fetched = utility->fetcher(ctx, url.is_string() ? url.as_string() : "", fetchdef);
  } catch (const SdkErrorPtr& err) {
    fetchErr = err;
  }
  if (spec->plan) spec->plan->release();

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
    registerLocation(ctx, url.is_string() ? url.as_string() : "", fetched);
    response = std::make_shared<Response>(fetched);
  } else {
    response->err = ctx->makeError("request_invalid_response", "response: invalid type");
  }

  // A source that failed while the transport read it says why; the
  // transport's own report names only itself.
  if (spec->plan && spec->plan->failure && response->err) response->err = spec->plan->failure;

  spec->step = "postrequest";
  ctx->response = response;
  return response;
}

}  // namespace util
}  // namespace sdk
