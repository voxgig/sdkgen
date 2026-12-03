#include "param.hpp"

#include <algorithm>
#include <map>
#include <memory>
#include <mutex>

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

using ModelNameTable = std::map<std::string, std::vector<std::string>>;

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config, which the
// memo holds.
std::shared_ptr<const ModelNameTable> modelNames(const Value& config) {
  static std::mutex lock;
  static Value memoConfig = Value::undef();
  static std::shared_ptr<const ModelNameTable> memo;
  std::lock_guard<std::mutex> guard(lock);
  if (config.is_map() && memoConfig.is_map() && memoConfig.as_map() == config.as_map()) return memo;

  auto found = std::make_shared<ModelNameTable>();
  Value entities = getp(config, "entity");
  if (entities.is_map()) for (const auto& ent : *entities.as_map()) {
    Value ops = getp(ent.second, "op");
    if (ops.is_map()) for (const auto& op : *ops.as_map()) {
      Value points = getp(op.second, "points");
      if (points.is_list()) for (const auto& point : *points.as_list()) {
        Value pl = getp(getp(point, "args"), "params");
        if (pl.is_list()) for (const auto& pd : *pl.as_list()) {
          Value name = getp(pd, "name");
          Value orig = getp(pd, "orig");
          if (name.is_string() && !name.as_string().empty() &&
              orig.is_string() && !orig.as_string().empty()) {
            (*found)[orig.as_string()].push_back(name.as_string());
          }
        }
      }
    }
  }
  for (auto& entry : *found) {
    std::sort(entry.second.begin(), entry.second.end());
    entry.second.erase(std::unique(entry.second.begin(), entry.second.end()), entry.second.end());
  }

  memoConfig = config;
  memo = found;
  return memo;
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
Value directDefault(CtxPtr ctx, const std::string& name) {
  auto names = modelNames(ctx->config);
  auto found = names->find(name);
  if (names->end() != found) for (const auto& model : found->second) {
    Value val = paramDefault(ctx, model);
    if (!is_nullish(val)) return val;
  }
  return paramDefault(ctx, name);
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
      Value val = directDefault(ctx, name);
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
