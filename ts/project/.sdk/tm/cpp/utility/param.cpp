#include "param.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// The name a point gives a parameter in the call, if it renames it.
std::string paramAlias(const Value& point, const std::string& key) {
  if (!point.is_map()) return "";
  Value alias = Helpers::toMapAny(getp(point, "alias"));
  if (!alias.is_map()) return "";
  Value ak = getp(alias, key);
  return ak.is_string() ? ak.as_string() : "";
}

}  // namespace

Value param(CtxPtr ctx, const Value& paramdef) {
  int pt = Struct::typify(paramdef);

  std::string key;
  if (0 < (Struct::T_string & pt)) {
    key = paramdef.is_string() ? paramdef.as_string() : "";
  } else {
    Value k = getp(paramdef, "name");
    key = k.is_string() ? k.as_string() : "";
  }

  std::string akey = paramAlias(ctx->point, key);
  if (ctx->spec && !akey.empty() &&
      getp(ctx->reqmatch, key, Value(nullptr)).is_null() &&
      getp(ctx->match, key, Value(nullptr)).is_null()) {
    map_put(ctx->spec->alias, akey, Value(key));
  }

  return paramValue(ctx, ctx->point, key);
}

// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
Value paramValue(CtxPtr ctx, const Value& point, const std::string& key) {
  std::string akey = paramAlias(point, key);

  Value val = getp(ctx->reqmatch, key, Value(nullptr));
  if (val.is_null()) val = getp(ctx->match, key, Value(nullptr));
  if (val.is_null() && !akey.empty()) val = getp(ctx->reqmatch, akey, Value(nullptr));
  if (val.is_null()) val = getp(ctx->reqdata, key, Value(nullptr));
  if (val.is_null()) val = getp(ctx->data, key, Value(nullptr));
  if (val.is_null() && !akey.empty()) {
    val = getp(ctx->reqdata, akey, Value(nullptr));
    if (val.is_null()) val = getp(ctx->data, akey, Value(nullptr));
  }

  if (val.is_null()) {
    Value pl = point.is_map() ? getp(getp(point, "args"), "params") : Value::undef();
    if (pl.is_list()) {
      for (const auto& pd : *pl.as_list()) {
        Value name = getp(pd, "name");
        if (name.is_string() && name.as_string() == key) {
          Value orig = getp(pd, "orig");
          val = paramDefault(ctx, key, orig.is_string() ? orig.as_string() : std::string());
          break;
        }
      }
    }
  }

  return val;
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
Value paramDefault(CtxPtr ctx, const std::string& name, const std::string& orig) {
  Value params = getp(ctx->options, "params", Value(nullptr));

  Value val = getp(params, name, Value(nullptr));
  if (val.is_null() && !orig.empty()) val = getp(params, orig, Value(nullptr));

  return val;
}

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
Value directParams(CtxPtr ctx, const std::string& path, const Value& params) {
  Value out = vmap();
  if (params.is_map()) {
    for (const auto& kv : *params.as_map()) map_put(out, kv.first, kv.second);
  }

  for (size_t at = path.find('{'); std::string::npos != at; at = path.find('{', at + 1)) {
    size_t end = path.find_first_of("{}/", at + 1);
    if (std::string::npos == end || '}' != path[end] || at + 1 == end) continue;
    std::string name = path.substr(at + 1, end - at - 1);
    if (is_nullish(getp(out, name))) {
      Value val = paramDefault(ctx, name);
      if (!is_nullish(val)) map_put(out, name, val);
    }
    at = end;
  }

  return out;
}

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. Unlike a path parameter, the entity's stored match and data
// never supply one.
std::vector<CallArg> callArgs(CtxPtr ctx, const std::string& kind) {
  std::vector<CallArg> out;
  Value defs = ctx->point.is_map() ? getp(getp(ctx->point, "args"), kind) : Value::undef();
  if (!defs.is_list()) return out;
  for (const auto& ad : *defs.as_list()) {
    Value name = getp(ad, "name");
    if (!name.is_string() || name.as_string().empty()) continue;
    Value orig = getp(ad, "orig");
    std::string wire = orig.is_string() && !orig.as_string().empty() ?
      orig.as_string() : name.as_string();
    Value val = getp(ctx->reqmatch, name.as_string(), Value(nullptr));
    if (is_nullish(val)) val = getp(ctx->reqdata, name.as_string(), Value(nullptr));
    out.push_back({name.as_string(), wire, val});
  }
  return out;
}

}  // namespace util
}  // namespace sdk
