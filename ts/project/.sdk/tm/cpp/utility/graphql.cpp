#include "graphql.hpp"

#include <set>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// What a server calls an error's kind, less its separators, by the SDK's code.
static const std::vector<std::pair<std::string, std::vector<std::string>>> GRAPHQL_KINDS = {
  {"request_notfound", {"NOTFOUND"}},
  {"request_auth", {"AUTH", "FORBIDDEN", "ACCESSDENIED", "INSUFFICIENTSCOPES"}},
  {"request_ratelimit", {"RATELIMIT", "TOOMANY", "THROTTLED"}},
  {"request_invalid", {"BADUSERINPUT", "VALIDATION", "INVALID"}},
};

// The SDK's code for a GraphQL error. A server names its kind in
// `extensions.code`, in `extensions.type` or beside the message in `type`;
// the first of them that says one listed above decides.
std::string graphqlErrorCode(const Value& gqlerr) {
  Value ext = getp(gqlerr, "extensions");
  for (const Value& kind : {getp(ext, "code"), getp(ext, "type"), getp(gqlerr, "type")}) {
    std::string said;
    for (char ch : as_str(kind)) {
      if (ascii::alnum(ch)) said += ascii::upper(ch);
    }
    for (const auto& known : GRAPHQL_KINDS) {
      for (const std::string& word : known.second) {
        if (std::string::npos != said.find(word)) return known.first;
      }
    }
  }
  return "request_graphql";
}

// Build the request body for a GraphQL point.
//
// Variables come from the op's own arguments: a named variable binds to the
// like-named argument (`from`), and the input-object variable (empty
// `from`) takes the rest of the request data — which is what makes a
// generated create/update call look exactly like its REST equivalent.
Value graphqlBody(CtxPtr ctx) {
  Value gql = getp(ctx->point, "graphql");
  if (!gql.is_map()) return Value::undef();

  // reqmatch/reqdata hold the caller's arguments for this operation; which
  // one depends on whether the op takes match or data input.
  Value reqsrc = ctx->reqmatch;
  Value datasrc = ctx->match;
  if (ctx->op && ctx->op->input == "data") {
    reqsrc = ctx->reqdata;
    datasrc = ctx->data;
  }
  if (!reqsrc.is_map()) reqsrc = vmap();
  if (!datasrc.is_map()) datasrc = vmap();

  Value variables = vmap();

  Value varlist = getp(gql, "vars");
  if (varlist.is_list()) {
    std::set<std::string> taken = {"$action"};
    for (const auto& spec : *varlist.as_list()) taken.insert(as_str(getp(spec, "from")));

    for (const auto& spec : *varlist.as_list()) {
      if (!spec.is_map()) continue;

      std::string name = as_str(getp(spec, "name"));
      std::string from = as_str(getp(spec, "from"));

      if (from.empty()) {
        // The input object IS the request body, less the action selector, an
        // SDK-side point discriminator, and each name another variable takes.
        Value body = vmap();
        for (const auto& item : Struct::items(reqsrc)) {
          std::string key = as_str(pair_key(item));
          if (!taken.count(key)) map_put(body, key, pair_val(item));
        }
        map_put(variables, name, body);
        continue;
      }

      // Only send variables the caller actually supplied: sending an
      // explicit null would clear a field on many APIs.
      Value val = getp(reqsrc, from);
      if (is_nullish(val)) val = getp(datasrc, from);
      if (!is_nullish(val)) map_put(variables, name, val);
    }
  }

  Value out = vmap();
  map_put(out, "query", getp(gql, "doc"));
  map_put(out, "variables", variables);

  return out;
}

// Inspect a decoded GraphQL response body and record a failure when the
// server reported one. Returns true when an error was recorded.
//
// Partial data (`data` alongside `errors`) is treated as failure: the REST
// surface has no partial-success concept, and silently returning half an
// object would be worse than failing.
bool graphqlErrors(CtxPtr ctx) {
  if (!ctx->result) return false;
  if ("graphql" != as_str(getp(ctx->point, "kind"))) return false;

  Value errors = getp(ctx->result->body, "errors");
  if (!errors.is_list()) return false;

  const auto& el = *errors.as_list();
  if (el.empty()) return false;

  Value first = el[0];
  std::string msg = as_str(getp(first, "message"));
  if (msg.empty()) msg = "graphql error";
  if (1 < el.size()) {
    msg = msg + " (+" + std::to_string(el.size() - 1) + " more)";
  }

  ctx->result->err = ctx->makeError(graphqlErrorCode(first), "graphql: " + msg);
  ctx->result->ok = false;

  return true;
}

}  // namespace util
}  // namespace sdk
