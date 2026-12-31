#include "make_spec.hpp"

#include <algorithm>
#include <memory>
#include <utility>

#include "graphql.hpp"
#include "media.hpp"
#include "option.hpp"
#include "origin.hpp"
#include "param.hpp"
#include "prepare_headers.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// An operation that declares servers goes to the first, unless the caller gave
// a base; any other goes to the client's base.
Value specBase(const CtxPtr& ctx) {
  const Value servers = getp(ctx->point, "servers");
  const Value first = servers.is_list() && !servers.as_list()->empty() ? (*servers.as_list())[0] : Value::undef();
  if (is_nullish(first) || !is_false(getp(option(ctx, DERIVED().server), "base"))) {
    return option(ctx, OPTION("base"));
  }
  const ServerUrl filled = serverUrl(ctx, first);
  if (filled.missing.empty()) return Value(filled.url);
  std::string declared = as_str(getp(first, "template"));
  if (declared.empty()) declared = as_str(getp(first, "url"));
  throw ctx->makeError("server_var_required", "The server variable '" + filled.missing[0] +
      "' is required: operation \"" + (ctx->op ? ctx->op->name : std::string()) + "\" is sent to " +
      declared + ", which has no default for it. Pass it in the SDK option " +
      optionPath("server.variable") + ".");
}

}  // namespace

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
  UtilityPtr utility = ctx->utility;

  Value base = specBase(ctx);
  Value prefix = option(ctx, OPTION("path.prefix"));
  Value suffix = option(ctx, OPTION("path.suffix"));
  Value parts = getp(point, "parts");

  Value specmap = vmap();
  map_put(specmap, "base", base.is_string() ? base : Value(""));
  map_put(specmap, "prefix", prefix.is_string() ? prefix : Value(""));
  if (parts.is_list()) map_put(specmap, "parts", parts);
  map_put(specmap, "suffix", suffix.is_string() ? suffix : Value(""));
  map_put(specmap, "step", Value("start"));
  ctx->spec = std::make_shared<Spec>(specmap);

  ctx->spec->method = utility->prepareMethod(ctx);

  if (!allows(option(ctx, DERIVED().allowmethod), ctx->spec->method)) {
    throw ctx->makeError("spec_method_allow",
        "Method \"" + ctx->spec->method + "\" not allowed by SDK option " +
        optionPath("allow.method") + " value: \"" +
        allowText(option(ctx, OPTION("allow.method"))) + "\"");
  }

  ctx->spec->params = utility->prepareParams(ctx);
  ctx->spec->query = utility->prepareQuery(ctx);
  refuseCircularArg(ctx);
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

  // Whatever prepareAuth sets in the query, under whichever name, is a
  // credential, and so is what the caller sends under a scheme's name.
  std::vector<std::pair<std::string, Value>> query;
  for (const auto& item : Struct::items(ctx->spec->query)) {
    query.emplace_back(as_str(pair_key(item)), pair_val(item));
  }

  SpecPtr spec = utility->prepareAuth(ctx);
  if (spec) {
    spec->authquery.clear();
    const std::vector<std::string> names = credentialNames(ctx, configSets(ctx));
    for (const auto& item : Struct::items(spec->query)) {
      std::string key = as_str(pair_key(item));
      auto was = std::find_if(query.begin(), query.end(),
        [&](const std::pair<std::string, Value>& kv) { return kv.first == key; });
      if (query.end() == was || !(was->second == pair_val(item)) || holds(names, placed("query", key))) {
        spec->authquery.push_back(key);
      }
    }
  }
  ctx->spec = spec;
  return spec;
}

}  // namespace util
}  // namespace sdk
