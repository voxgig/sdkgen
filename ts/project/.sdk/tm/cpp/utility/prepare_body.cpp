#include "prepare_body.hpp"

#include <algorithm>
#include <memory>
#include <string>
#include <vector>

#include "binary.hpp"
#include "media.hpp"
#include "ring.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
Value matchBody(CtxPtr ctx, const Value& fields) {
  std::vector<std::string> routed;
  Value params = getp(ctx->point, "params");
  if (params.is_list()) {
    for (const auto& p : *params.as_list()) {
      if (p.is_string()) routed.push_back(p.as_string());
    }
  }
  for (const char* kind : {"params", "header", "cookie", "query"}) {
    Value defs = getp(getp(ctx->point, "args"), kind);
    if (!defs.is_list()) continue;
    for (const auto& ad : *defs.as_list()) {
      Value n = getp(ad, "name");
      Value f = getp(ad, "field");
      bool kept = std::string("params") != kind && f.is_bool() && f.as_bool();
      if (n.is_string() && !kept) routed.push_back(n.as_string());
    }
  }

  Value body = vmap();
  for (const auto& f : *fields.as_list()) {
    if (!f.is_string()) continue;
    std::string name = f.as_string();
    Value val = getp(ctx->reqmatch, name);
    if (!is_nullish(val) && "$action" != name &&
        std::find(routed.begin(), routed.end(), name) == routed.end()) {
      map_put(body, name, val);
    }
  }
  return body;
}

// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
Value encodeBody(CtxPtr ctx, const std::string& kind, const Value& data) {
  const auto& encode = "form" == kind ? ctx->utility->codec.form : ctx->utility->codec.multipart;
  if (!encode) {
    throw ctx->makeError("body_codec_missing",
      "This SDK was generated without a " + kind + " encoder.");
  }
  Utility::Encoded encoded = encode(ctx, data);
  Value headers = ctx->spec ? ctx->spec->headers : Value::undef();
  if (headers.is_map()) {
    std::vector<std::string> named;
    for (const auto& kv : *headers.as_map()) {
      if ("content-type" == lowerOf(kv.first)) named.push_back(kv.first);
    }
    for (const auto& key : named) map_remove(headers, key);
    map_put(headers, "content-type", Value(encoded.type));
  }
  return Value(encoded.body);
}

// The definition declares no body, so one goes out only where the call gives
// more than the operation's arguments.
Value undeclaredBody(const Value& body) {
  return Struct::isempty(body) ? Value::undef() : body;
}

}  // namespace

void refuseCircularBody(const CtxPtr& ctx, const Value& body) {
  const std::optional<std::string> at = ringAt(body);
  if (!at) return;
  throw ctx->makeError("request_body_encode", "request body: the value" +
      (at->empty() ? std::string() : " of \"" + *at + "\"") + " has no JSON form (a circular reference)");
}

Value prepareBody(CtxPtr ctx) {
  std::string kind = as_str(getp(getp(ctx->point, "body"), "kind"));
  Value body = Value::undef();
  if (ctx->op->input == "data") {
    liftSources(ctx);
    if (isRawRequest(ctx->point)) {
      const BinarySource* src = liftedSource(ctx, RAW_BODY);
      // A stream or file source makes the body a plan.
      if (nullptr != src && src->reader && ctx->spec) {
        auto plan = std::make_shared<BodyPlan>();
        plan->type = src->type;
        plan->addSource(*src);
        ctx->spec->plan = plan;
        return Value::undef();
      }
      return nullptr != src ? Value(src->data) : rawBody(ctx->lifted);
    }
    body = ctx->utility->transformRequest(ctx);
    if ("form" == kind || "multipart" == kind) {
      refuseCircularBody(ctx, body);
      refuseCircularBody(ctx, ctx->lifted);
      return encodeBody(ctx, kind, body);
    }
  } else {
    Value fields = getp(ctx->point, "fields");
    if (fields.is_list() && !fields.as_list()->empty()) body = matchBody(ctx, fields);
  }
  return "none" == kind ? undeclaredBody(body) : body;
}

}  // namespace util
}  // namespace sdk
