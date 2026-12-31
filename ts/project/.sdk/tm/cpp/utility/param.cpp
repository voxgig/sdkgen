#include "param.hpp"

#include <algorithm>
#include <map>
#include <memory>
#include <mutex>
#include <optional>

#include "ring.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// The name a point gives a parameter in the call, if it renames it.
std::string paramAlias(const Value& point, const std::string& key) {
  if (!point.is_map()) return "";
  Value alias = Helpers::toMapAny(getp(point, "alias"));
  if (!alias.is_map()) return "";
  Value ak = getp(alias, key);
  return ak.is_string() ? ak.as_string() : "";
}

namespace {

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

Value param(CtxPtr ctx, const ParamDef& paramdef) {
  const std::string& key = paramdef.name;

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
  Value params = option(ctx, OPTION("params"));

  Value val = getp(params, name, Value(nullptr));
  if (val.is_null() && !orig.empty()) val = getp(params, orig, Value(nullptr));

  return val;
}

static std::string withQuery(const std::string& path, const std::string& given) {
  const std::string text = given.substr(!given.empty() && ('?' == given[0] || '&' == given[0]) ? 1 : 0);
  if (text.empty()) return path;
  const auto [route, query, fragment] = partUrl(path);
  const std::string sep = query.empty() ? "?" : '?' == query.back() || '&' == query.back() ? "" : "&";
  return route + query + sep + text + fragment;
}

// A raw request's arguments as the pipeline reads them: its path takes a query
// given as text. One that holds no names is refused.
Value directArgs(const CtxPtr& ctx, const Value& given) {
  const auto refused = [&](const std::string& why) {
    return ctx->makeError("request_args_invalid", "raw request: " + why);
  };
  if (!is_nullish(given) && !given.is_map()) throw refused("takes a map of arguments, got " + kindOf(given));

  Value args = copied(ringCut(given));
  const Value query = getp(args, "query");
  if (query.is_string()) {
    const Value path = getp(args, "path");
    map_put(args, "path", Value(withQuery(path.is_string() ? path.as_string() : "", query.as_string())));
    map_put(args, "query", Value(nullptr));
  }
  for (const std::string name : {"headers", "query", "params"}) {
    const Value val = getp(args, name);
    if (is_nullish(val) || val.is_map()) continue;
    throw refused("\"" + name + "\" takes names with their values, got " + kindOf(val));
  }
  return args;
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

std::vector<Value> declaredArgs(const Value& point, const std::string& kind) {
  Value defs = point.is_map() ? getp(getp(point, "args"), kind) : Value::undef();
  return defs.is_list() ? *defs.as_list() : std::vector<Value>{};
}

bool throughHandle(const CtxPtr& ctx) {
  return ctx->transfer || (ctx->ctrl && ctx->ctrl->transfer.is_map());
}

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
static Value heldArg(const CtxPtr& ctx, const Value& point, const Value& arg) {
  if (!throughHandle(ctx)) return Value::undef();
  Value val = getp(ctx->match, as_str(getp(arg, "name")));
  const std::string orig = as_str(getp(arg, "orig"));
  if (!is_nullish(val) || orig.empty()) return val;
  for (const std::string kind : {"params", "query", "header", "cookie"}) {
    for (const Value& one : declaredArgs(point, kind)) {
      if (orig == as_str(getp(one, "name"))) return Value::undef();
    }
  }
  return getp(ctx->match, orig);
}

// That or, for a query argument, what the client's params option gives.
Value handleArg(CtxPtr ctx, const Value& point, const std::string& kind, const Value& arg) {
  Value val = heldArg(ctx, point, arg);
  if (is_nullish(val) && "query" == kind && throughHandle(ctx)) {
    return paramDefault(ctx, as_str(getp(arg, "name")), as_str(getp(arg, "orig")));
  }
  return val;
}

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. The entity's stored match gives one only to a call through a
// binary handle, which takes none of its own; no stored data gives one.
std::vector<CallArg> callArgs(CtxPtr ctx, const std::string& kind) {
  std::vector<CallArg> out;
  for (const Value& ad : declaredArgs(ctx->point, kind)) {
    const std::string name = as_str(getp(ad, "name"));
    if (name.empty()) continue;
    const std::string orig = as_str(getp(ad, "orig"));
    Value val = getp(ctx->reqmatch, name, Value(nullptr));
    if (is_nullish(val)) val = getp(ctx->reqdata, name, Value(nullptr));
    const bool own = !is_nullish(val);
    if (!own) val = heldArg(ctx, ctx->point, ad);
    out.push_back({name, orig.empty() ? name : orig, val, !own && !is_nullish(val)});
  }
  return out;
}

namespace {

// The name a call gives an argument: the model's, unless only the other is given.
std::string givenName(const CtxPtr& ctx, const std::string& name, const std::string& other) {
  for (const std::string& key : {name, other}) {
    for (const Value& bag : {ctx->reqmatch, ctx->reqdata, ctx->match, ctx->data}) {
      if (!key.empty() && !is_nullish(getp(bag, key))) return key;
    }
  }
  return name;
}

// The model's name for the query argument that travels under this one.
std::string queryName(const Value& point, const std::string& wire) {
  for (const Value& arg : declaredArgs(point, "query")) {
    const std::string name = as_str(getp(arg, "name"));
    const std::string orig = as_str(getp(arg, "orig"));
    if (!name.empty() && wire == (orig.empty() ? name : orig)) return name;
  }
  return wire;
}

}  // namespace

void refuseCircularArg(const CtxPtr& ctx) {
  using Named = std::function<std::string(const std::string&)>;
  const Named same = [](const std::string& key) { return key; };
  const auto check = [&ctx](const std::string& key, const Value& val, const Named& named) {
    const std::optional<std::string> at = ringAt(val);
    if (!at) return;
    throw ctx->makeError("request_param_encode", "the value of \"" + named(key) + (at->empty() ? "" : ".") +
        *at + "\" has no text (a circular reference)");
  };
  const auto checkAll = [&check](const Value& held, const Named& named) {
    if (held.is_map()) for (const auto& kv : *held.as_map()) check(kv.first, kv.second, named);
  };

  if ("graphql" != as_str(getp(ctx->point, "kind"))) {
    checkAll(ctx->spec->params, [&ctx](const std::string& key) {
      return givenName(ctx, key, paramAlias(ctx->point, key));
    });
    checkAll(ctx->spec->query, [&ctx](const std::string& key) {
      return givenName(ctx, queryName(ctx->point, key), key);
    });
  }
  for (const char* kind : {"header", "cookie"}) {
    if (ctx->circular) for (const CallArg& arg : callArgs(ctx, kind)) check(arg.name, arg.val, same);
  }
  checkAll(ctx->ctrl ? ctx->ctrl->headers : Value::undef(), same);
  checkAll(ctx->spec->headers, same);
}

}  // namespace util
}  // namespace sdk
