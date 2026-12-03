#include "prepare_query.hpp"

#include <string>

#include "param.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// Whether the point's body declares this field, which prepareBody sends.
bool bodyField(const Value& point, const std::string& name) {
  Value fields = getp(point, "fields");
  if (!fields.is_list()) return false;
  for (const auto& f : *fields.as_list()) {
    if (f.is_string() && f.as_string() == name) return true;
  }
  return false;
}

}  // namespace

Value prepareQuery(CtxPtr ctx) {
  Value point = ctx->point;
  Value reqmatch = ctx->reqmatch;
  if (!reqmatch.is_map()) reqmatch = vmap();

  Value params = Value::undef();
  if (point.is_map()) {
    Value p = getp(point, "params");
    if (p.is_list()) params = p;
  }
  if (!params.is_list()) params = vlist();

  auto contains_str = [&](const Value& list, const std::string& s) {
    for (const auto& v : *list.as_list()) {
      if (v.is_string() && v.as_string() == s) return true;
    }
    return false;
  };

  // A path parameter travels in the path. The generated config lists them as
  // args.params, which prepareParams reads; params is the older list of names.
  Value aparams = point.is_map() ? getp(getp(point, "args"), "params") : Value::undef();
  Value aheader = point.is_map() ? getp(getp(point, "args"), "header") : Value::undef();
  Value acookie = point.is_map() ? getp(getp(point, "args"), "cookie") : Value::undef();
  auto named = [&](const Value& defs, const std::string& s) {
    if (!defs.is_list()) return false;
    for (const auto& pd : *defs.as_list()) {
      Value name = getp(pd, "name");
      if (name.is_string() && name.as_string() == s) return true;
    }
    return false;
  };

  // A header or cookie parameter travels in the headers, and a body field in
  // the body, unless a query parameter shares its name: then both are sent.
  Value aquery = point.is_map() ? getp(getp(point, "args"), "query") : Value::undef();
  auto located = [&](const std::string& s) { return named(aheader, s) || named(acookie, s) || bodyField(point, s); };
  auto elsewhere = [&](const std::string& s) { return located(s) && !named(aquery, s); };

  // A query parameter travels under the name the definition gives it, its
  // orig, which the model may have renamed for the caller.
  auto wire_name = [&](const std::string& s) {
    if (aquery.is_list()) {
      for (const auto& qd : *aquery.as_list()) {
        Value name = getp(qd, "name");
        Value orig = getp(qd, "orig");
        if (name.is_string() && orig.is_string() && name.as_string() == s &&
            !orig.as_string().empty()) {
          return orig.as_string();
        }
      }
    }
    return s;
  };

  Value out = vmap();
  for (const auto& item : Struct::items(reqmatch)) {
    std::string key = as_str(pair_key(item));
    Value val = pair_val(item);
    if (!is_nullish(val) && "$action" != key && !contains_str(params, key) &&
        !named(aparams, key) && !elsewhere(key)) {
      map_put(out, wire_name(key), val);
    }
  }

  // A create or update passes its query arguments in its data, and the
  // client's params option gives one the call does not.
  for (const auto& arg : callArgs(ctx, "query")) {
    if (contains_str(params, arg.name) || named(aparams, arg.name) || elsewhere(arg.name)) continue;
    Value val = arg.val;
    if (is_nullish(val) && is_nullish(getp(out, arg.wire))) val = paramDefault(ctx, arg.name, arg.wire);
    if (!is_nullish(val)) map_put(out, arg.wire, val);
  }
  return out;
}

}  // namespace util
}  // namespace sdk
