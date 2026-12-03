#include "op_key.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// The custom action a call names: `$action` in its own request argument,
// never in a response. Empty when there is none.
std::string opAction(const CtxPtr& ctx) {
  if (!ctx || !ctx->op) return "";
  Value req = "data" == ctx->op->input ? ctx->reqdata : ctx->reqmatch;
  Value action = getp(req, "$action", Value(nullptr));
  return action.is_string() ? action.as_string() : "";
}

// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
std::vector<std::string> opKeys(const CtxPtr& ctx) {
  auto set = [](const std::string& s) { return !s.empty() && "_" != s; };
  std::string name = "_";
  std::string entity = "_";
  if (ctx && ctx->op && set(ctx->op->name)) name = ctx->op->name;
  if (ctx && ctx->op && set(ctx->op->entity)) {
    entity = ctx->op->entity;
  } else if (ctx && ctx->entity && set(ctx->entity->getName())) {
    entity = ctx->entity->getName();
  }
  std::string base = entity + "." + name;
  std::string action = opAction(ctx);
  if (action.empty()) return {base, name, "*"};
  return {base + ":" + action, base, name, "*"};
}

// The key a call is filed under where a consumer reads it: the first op key
// with the action cleaned, as the field `action` of a record, so a sensitive
// key name masks it as well as a registered value.
std::string opFileKey(const CtxPtr& ctx) {
  std::vector<std::string> keys = opKeys(ctx);
  std::string action = opAction(ctx);
  if (action.empty()) return keys[0];
  std::string named = action;
  if (ctx->utility && ctx->utility->clean) {
    Value cleaned = getp(ctx->utility->clean(ctx, vmap({{"action", Value(action)}})), "action");
    if (cleaned.is_string()) named = cleaned.as_string();
  }
  return keys[1] + ":" + named;
}

}  // namespace util
}  // namespace sdk
