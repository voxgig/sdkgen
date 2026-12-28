#include "transform_request.hpp"

#include <algorithm>
#include <string>
#include <utility>
#include <vector>

#include "param.hpp"
#include "transform_response.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// The field a `reqdata.<name>` reference reads, where the name is an
// identifier; empty otherwise.
std::string fieldRef(const Value& val) {
  static const std::string prefix = "`reqdata.";
  if (!val.is_string()) return "";
  const std::string& ref = val.as_string();
  if (ref.size() < prefix.size() + 2 || ref.compare(0, prefix.size(), prefix) != 0 || ref.back() != '`') {
    return "";
  }
  std::string name = ref.substr(prefix.size(), ref.size() - prefix.size() - 1);
  if (ascii::digit(name[0])) return "";
  for (char c : name) {
    if (!(ascii::alnum(c) || c == '_')) return "";
  }
  return name;
}

using BodyFields = std::vector<std::pair<std::string, std::string>>;

// The (original, canonical) name pairs of a request transform that maps each
// top-level body field to one request data field; empty for any other shape.
BodyFields bodyFields(const Value& reqform) {
  BodyFields fields;
  if (!reqform.is_map()) return fields;
  for (const auto& kv : *reqform.as_map()) {
    std::string canon = fieldRef(kv.second);
    if (canon.empty()) return BodyFields();
    fields.emplace_back(kv.first, canon);
  }
  return fields;
}

// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
Value canonical(const Value& data, const BodyFields& fields) {
  if (fields.empty() || !data.is_map()) return data;
  Value out;
  bool copied = false;
  for (const auto& [orig, canon] : fields) {
    Value given = getp(data, orig);
    if (orig != canon && is_nullish(getp(data, canon)) && !is_nullish(given)) {
      if (!copied) {
        out = vmap();
        for (const auto& kv : *data.as_map()) map_put(out, kv.first, kv.second);
        copied = true;
      }
      map_put(out, canon, given);
    }
  }
  return copied ? out : data;
}

// Every name, in either spelling, of a point's arguments and its id alias.
std::vector<std::string> pointNames(const Value& point) {
  std::vector<std::string> names;
  for (const char* kind : {"params", "header", "cookie", "query"}) {
    Value defs = getp(getp(point, "args"), kind);
    if (!defs.is_list()) continue;
    for (const auto& ad : *defs.as_list()) {
      for (const char* key : {"name", "orig"}) {
        Value n = getp(ad, key);
        if (n.is_string()) names.push_back(n.as_string());
      }
    }
  }
  Value alias = getp(point, "alias");
  if (alias.is_map()) {
    for (const auto& kv : *alias.as_map()) {
      names.push_back(kv.first);
      if (kv.second.is_string()) names.push_back(kv.second.as_string());
    }
  }
  return names;
}

// A field the point neither sends nor routes keeps the name the caller gave.
Value passThrough(CtxPtr ctx, const Value& data, const Value& body, const BodyFields& fields) {
  Value kind = getp(getp(ctx->point, "body"), "kind");
  bool coded = kind.is_string() && ("form" == kind.as_string() || "multipart" == kind.as_string());
  if (fields.empty() || coded || !data.is_map() || !body.is_map()) return body;
  std::vector<std::string> known = pointNames(ctx->point);
  for (const auto& [orig, canon] : fields) {
    known.push_back(orig);
    known.push_back(canon);
  }
  for (const auto& kv : *data.as_map()) {
    const std::string& key = kv.first;
    if (key.empty() || '$' == key[0] || map_contains(body, key) ||
        std::find(known.begin(), known.end(), key) != known.end()) {
      continue;
    }
    map_put(body, key, kv.second);
  }
  return body;
}

Value omit(const Value& reqdata, const std::vector<std::string>& names) {
  bool has = false;
  for (const auto& name : names) has = has || map_contains(reqdata, name);
  if (!has) return reqdata;
  Value body = vmap();
  for (const auto& item : Struct::items(reqdata)) {
    std::string key = as_str(pair_key(item));
    if (std::find(names.begin(), names.end(), key) == names.end()) map_put(body, key, pair_val(item));
  }
  return body;
}

// `$action` selects the point (see makePoint); it is never an API field, so
// the body is a copy without it. The caller's map is left untouched.
Value stripAction(const Value& reqdata) { return omit(reqdata, {"$action"}); }

bool fieldArg(CtxPtr ctx, const std::string& name) {
  if (!ctx->point.is_map()) return false;
  for (const char* kind : {"header", "cookie", "query"}) {
    Value defs = getp(getp(ctx->point, "args"), kind);
    if (!defs.is_list()) continue;
    for (const auto& ad : *defs.as_list()) {
      Value n = getp(ad, "name");
      Value f = getp(ad, "field");
      if (n.is_string() && n.as_string() == name && f.is_bool() && f.as_bool()) return true;
    }
  }
  return false;
}

// A header, cookie or query argument travels where prepareHeaders or
// prepareQuery sends it, and a `path` one in the URL, so the body is built
// from the request data without it, unless the point marks it as a field the
// body keeps.
std::vector<std::string> routedArgNames(CtxPtr ctx) {
  std::vector<std::string> names;
  for (const char* kind : {"header", "cookie", "query", "path"}) {
    for (const auto& arg : callArgs(ctx, kind)) {
      if (!fieldArg(ctx, arg.name)) names.push_back(arg.name);
    }
  }
  return names;
}

}  // namespace

Value transformRequest(CtxPtr ctx) {
  if (ctx->spec) ctx->spec->step = "reqform";

  Value reqdata = omit(ctx->reqdata, routedArgNames(ctx));

  Value transform = Helpers::toMapAny(getp(ctx->point, "transform"));
  if (!transform.is_map()) return stripAction(reqdata);

  Value reqform = getp(transform, "req");
  if (is_nullish(reqform)) return stripAction(reqdata);

  Value path = formPath(reqform);
  if (path.is_string()) {
    // A copy, since a step or a hook may write into the body.
    return stripAction(Struct::clone(vs::getpath_v(vmap({{"reqdata", reqdata}}), path)));
  }

  BodyFields fields = bodyFields(reqform);
  Value data = vmap();
  map_put(data, "reqdata", canonical(reqdata, fields));
  return stripAction(passThrough(ctx, reqdata, Struct::transform(data, reqform), fields));
}

// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
Value canonicalRequest(const Value& point, const Value& data) {
  BodyFields fields = bodyFields(getp(Helpers::toMapAny(getp(point, "transform")), "req"));
  if (fields.empty() || !data.is_map()) return data;
  Value src = canonical(data, fields);
  Value out = vmap();
  for (const auto& kv : *src.as_map()) map_put(out, kv.first, kv.second);
  for (const auto& field : fields) {
    bool canon = std::any_of(fields.begin(), fields.end(),
                             [&](const auto& f) { return f.second == field.first; });
    if (!canon) map_remove(out, field.first);
  }
  return out;
}

}  // namespace util
}  // namespace sdk
