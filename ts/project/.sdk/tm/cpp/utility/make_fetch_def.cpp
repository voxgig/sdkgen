#include "make_fetch_def.hpp"

#include <memory>

#include "media.hpp"
#include "param.hpp"
#include "prepare_body.hpp"
#include "prepare_headers.hpp"
#include "transfer.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// A plan's body as the transport contract's function: each call answers the
// next chunk, undef at the end; a source's failure is thrown through it.
Value planReader(const BodyPlanPtr& plan) {
  return Value(vs::Injector([plan](vs::Injection&, const Value&, const std::string&,
                                   const Value&) -> Value {
    std::string chunk = plan->read();
    return chunk.empty() ? Value::undef() : Value(chunk);
  }));
}

// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
void planBody(CtxPtr ctx, const BodyPlanPtr& plan, Value fetchdef) {
  plan->begin(ctx);
  Value headers = vmap();
  Value given = getp(fetchdef, "headers");
  if (given.is_map()) {
    for (const auto& kv : *given.as_map()) {
      if ("content-length" != lowerOf(kv.first)) map_put(headers, kv.first, kv.second);
    }
  }
  if (0 <= plan->size()) map_put(headers, "content-length", Value(std::to_string(plan->size())));
  map_put(fetchdef, "headers", headers);
  map_put(fetchdef, "body", planReader(plan));
  if (plan->replayable()) {
    map_put(fetchdef, "reopen", Value(vs::Injector([plan, ctx](vs::Injection&, const Value&,
        const std::string&, const Value&) -> Value {
      plan->begin(ctx);
      return planReader(plan);
    })));
  }
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
void dropUnusedType(const CtxPtr& ctx, const SpecPtr& spec) {
  bool bare = !spec->plan && is_nullish(spec->body) && "GET" != spec->method && "HEAD" != spec->method;
  if (bare && !holds(ownNames(ctx), placed("header", "content-type"))) {
    dropHeaders(spec->headers, {"content-type"});
  }
}

}  // namespace

Value makeFetchDef(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  if (!spec) {
    throw ctx->makeError("fetchdef_no_spec", "Expected context spec property to be defined.");
  }

  if (!ctx->result) ctx->result = std::make_shared<Result>();

  spec->step = "prepare";
  refuseCircularArg(ctx);
  refuseCircularBody(ctx, spec->body);

  std::string url = ctx->utility->makeUrl(ctx);
  spec->url = url;
  dropUnusedType(ctx, spec);

  Value fetchdef = vmap();
  map_put(fetchdef, "url", Value(url));
  map_put(fetchdef, "method", Value(spec->method));
  map_put(fetchdef, "headers", spec->headers);
  if (ctx->ctrl && ctx->ctrl->signal.is_injector()) map_put(fetchdef, "signal", ctx->ctrl->signal);

  if (ctx->transfer) map_put(fetchdef, "transfer", binaryTransferValue(ctx->transfer));

  // The core read asks for the bytes as stored; the feature's transfer asks
  // for itself.
  TransferView view = transferView(ctx, Value::undef());
  if (view.present && !view.record && "read" == view.direction) {
    Value headers = vmap();
    Value given = getp(fetchdef, "headers");
    if (given.is_map()) {
      for (const auto& kv : *given.as_map()) {
        if ("accept-encoding" != lowerOf(kv.first)) map_put(headers, kv.first, kv.second);
      }
    }
    map_put(headers, "accept-encoding", Value("identity"));
    map_put(fetchdef, "headers", headers);
  }

  if (spec->plan) {
    if (spec->plan->spent()) {
      throw ctx->makeError("binary_source_spent", "A stream source is read once, and this one "
        "has been: build a new one to send it again.");
    }
    planBody(ctx, spec->plan, fetchdef);
    return fetchdef;
  }

  // A text goes as given unless the point declares a JSON body, and a stream
  // always does. Any other value is JSON, a number's own text.
  if (!is_nullish(spec->body)) {
    const Value& body = spec->body;
    if (body.is_map() || body.is_list() || body.is_number() || body.is_bool() ||
        (body.is_string() && isJsonRequest(ctx->point))) {
      map_put(fetchdef, "body", Value(Struct::jsonify(body)));
    } else {
      map_put(fetchdef, "body", body);
    }
  }

  return fetchdef;
}

}  // namespace util
}  // namespace sdk
