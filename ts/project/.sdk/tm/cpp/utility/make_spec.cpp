#include "make_spec.hpp"

#include <algorithm>
#include <memory>
#include <utility>

#include "graphql.hpp"
#include "media.hpp"
#include "prepare_method.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

SpecPtr makeSpec(CtxPtr ctx) {
  // A PreSpec feature hook (e.g. validate) may short-circuit by storing an
  // error; surface it before the request is built, the same way makePoint
  // surfaces out.pointError.
  if (ctx->out.specError) {
    throw ctx->out.specError;
  }
  if (ctx->out.spec) {
    ctx->spec = ctx->out.spec;
    return ctx->spec;
  }

  Value point = ctx->point;
  Value options = ctx->options;
  UtilityPtr utility = ctx->utility;

  Value base = getp(options, "base");
  Value prefix = getp(options, "prefix");
  Value suffix = getp(options, "suffix");
  Value parts = getp(point, "parts");

  Value specmap = vmap();
  map_put(specmap, "base", base.is_string() ? base : Value(""));
  map_put(specmap, "prefix", prefix.is_string() ? prefix : Value(""));
  if (parts.is_list()) map_put(specmap, "parts", parts);
  map_put(specmap, "suffix", suffix.is_string() ? suffix : Value(""));
  map_put(specmap, "step", Value("start"));
  ctx->spec = std::make_shared<Spec>(specmap);

  ctx->spec->method = utility->prepareMethod(ctx);

  Value allowMethodVal = Struct::getpath(options, {"allow", "method"});
  std::string allowMethod = as_str(allowMethodVal);
  if (!allowed(allowMethodVal, ctx->spec->method)) {
    throw ctx->makeError("spec_method_allow",
        "Method \"" + ctx->spec->method + "\" not allowed by SDK option allow.method value: \"" + allowMethod + "\"");
  }

  ctx->spec->params = utility->prepareParams(ctx);
  ctx->spec->query = utility->prepareQuery(ctx);
  ctx->spec->headers = utility->prepareHeaders(ctx);

  // A call's accept names one declared response type, and wins over the client's.
  if (ctx->ctrl && !ctx->ctrl->accept.empty()) {
    std::string accept = chosenMedia(ctx->point, ctx->ctrl->accept);
    if (accept.empty()) {
      std::string declared;
      for (const auto& media : declaredMedia(ctx->point)) declared += (declared.empty() ? "" : ", ") + media;
      throw ctx->makeError("spec_accept_undeclared",
          "Accept \"" + ctx->ctrl->accept + "\" is not a response type operation \"" +
          (ctx->op ? ctx->op->name : std::string()) + "\" declares (declared: " +
          (declared.empty() ? "none" : declared) + ").");
    }
    Value& headers = ctx->spec->headers;
    for (const auto& item : Struct::items(headers)) {
      std::string key = as_str(pair_key(item));
      if (lowerOf(key) == "accept") headers.as_map()->erase(key);
    }
    map_put(headers, "accept", Value(accept));
  }

  if ("graphql" == as_str(getp(ctx->point, "kind"))) {
    // GraphQL addresses one endpoint: no path parts, no query string, and
    // the body carries the operation. prepareBody is skipped deliberately
    // — it builds only a REST body, whereas every GraphQL op
    // posts one, including load/list/remove.
    ctx->spec->body = graphqlBody(ctx);
    ctx->spec->path = "";
    // prepareQuery already copied the op's match arguments into the query
    // string. Those same values are bound as operation variables, so
    // leaving them would send /graphql?id=i1.
    ctx->spec->query = vmap();
    map_put(ctx->spec->headers, "content-type", Value(GRAPHQL_CONTENT_TYPE));
  } else {
    ctx->spec->body = utility->prepareBody(ctx);
    ctx->spec->path = utility->preparePath(ctx);
  }

  if (ctx->ctrl->explain.is_map()) {
    map_put(ctx->ctrl->explain, "spec", ctx->spec->toValue());
  }

  // Whatever prepareAuth sets in the query, under whichever name, is the
  // credential; a key it leaves as it was is the caller's.
  std::vector<std::pair<std::string, Value>> query;
  for (const auto& item : Struct::items(ctx->spec->query)) {
    query.emplace_back(as_str(pair_key(item)), pair_val(item));
  }

  SpecPtr spec = utility->prepareAuth(ctx);
  if (spec) {
    spec->authquery.clear();
    for (const auto& item : Struct::items(spec->query)) {
      std::string key = as_str(pair_key(item));
      auto was = std::find_if(query.begin(), query.end(),
        [&](const std::pair<std::string, Value>& kv) { return kv.first == key; });
      if (query.end() == was || !(was->second == pair_val(item))) {
        spec->authquery.push_back(key);
      }
    }
  }
  ctx->spec = spec;
  return spec;
}

}  // namespace util
}  // namespace sdk
