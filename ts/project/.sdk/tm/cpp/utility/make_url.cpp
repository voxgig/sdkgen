#include "make_url.hpp"

#include <algorithm>
#include <string>
#include <vector>

#include "binary.hpp"
#include "param.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

const char* queryDelimiter(const std::string& style) {
  if ("spaceDelimited" == style) return "%20";
  if ("pipeDelimited" == style) return "%7C";
  if ("tabDelimited" == style) return "%09";
  return ",";
}

std::string escKey(const std::string& key) { return Struct::escurl(Value(key)); }

std::string escVal(const Value& val) { return val.is_null() ? "" : escKey(wireText(val)); }

std::string joined(const std::vector<std::string>& texts, const std::string& delimiter) {
  std::string out;
  for (size_t i = 0; i < texts.size(); i++) out += (0 == i ? "" : delimiter) + texts[i];
  return out;
}

// What a name of a deepObject's map holds: a list of plain values is one text,
// with commas, and a null an empty one.
Value deepHeld(const Value& val) {
  if (is_nullish(val)) return Value("");
  if (!isFlat(val)) return val;
  const std::vector<std::string> texts = simpleItems(val);
  return texts.empty() ? Value::undef() : Value(joined(texts, ","));
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
std::vector<std::string> queryPairs(const Value& point, const std::string& key, const Value& val) {
  const bool isList = val.is_list();
  const bool isMap = val.is_map();
  if (!isList && !isMap) return {escKey(key) + "=" + escVal(val)};
  Value aquery = point.is_map() ? getp(getp(point, "args"), "query") : Value::undef();
  Value arg = Value::undef();
  for (const char* field : {"orig", "name"}) {
    if (!aquery.is_list()) break;
    for (const auto& qd : *aquery.as_list()) {
      Value wire = getp(qd, field);
      if (!arg.is_map() && wire.is_string() && wire.as_string() == key) arg = qd;
    }
  }
  Value styleVal = arg.is_map() ? getp(arg, "style") : Value::undef();
  const std::string style = styleVal.is_string() ? styleVal.as_string() : "form";
  Value explodeVal = arg.is_map() ? getp(arg, "explode") : Value::undef();
  const bool explode = explodeVal.is_bool() ? explodeVal.as_bool() : "form" == style;
  std::vector<std::string> pairs;
  std::vector<std::string> parts;
  auto bracketed = [&](const std::string& name, const Value& held) {
    for (const auto& pair : deepPairs(name, held)) pairs.push_back(escKey(pair.first) + "=" + escVal(pair.second));
  };
  if (isList && "deepObject" == style) {
    bracketed(key, val);
    return pairs;
  }
  for (const auto& item : Struct::items(val)) {
    const std::string k = as_str(pair_key(item));
    Value v = pair_val(item);
    if ("deepObject" == style) {
      bracketed(key + "[" + k + "]", deepHeld(v));
    } else if (explode) {
      pairs.push_back(escKey(isList ? key : k) + "=" + escVal(v));
    } else if (isList) {
      parts.push_back(escVal(v));
    } else {
      parts.push_back(escKey(k));
      parts.push_back(escVal(v));
    }
  }
  if (!parts.empty()) pairs.push_back(escKey(key) + "=" + joined(parts, queryDelimiter(style)));
  return pairs;
}

}  // namespace

std::string makeUrl(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  ResultPtr result = ctx->result;
  if (!spec) throw ctx->makeError("url_no_spec", "Expected context spec property to be defined.");
  if (!result) throw ctx->makeError("url_no_result", "Expected context result property to be defined.");

  // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  const std::string route = partUrl(spec->path)[0];
  std::string tail = spec->path.substr(route.size());
  Value joinParts = vlist({Value(spec->base), Value(spec->prefix), Value(route), Value(spec->suffix)});
  std::string url = Struct::join(joinParts, "/", true);
  if (spec->followed) {
    size_t lead = 0 == route.rfind('/', 0) ? 1 : 0;
    while (spec->base.empty() && lead < route.size() && '/' == route[lead]) lead++;
    url = spec->base + "/" + route.substr(lead);
  }

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  // A followed link keeps its own ending, whatever the route's.
  Value orig = !spec->followed && ctx->point.is_map() ? getp(ctx->point, "orig") : Value::undef();
  const std::string declared = orig.is_string() ? partUrl(orig.as_string())[0] : "";
  const bool slashed = (!declared.empty() && '/' == declared.back()) || (!route.empty() && '/' == route.back());
  if (slashed && spec->suffix.empty() && (url.empty() || '/' != url.back())) {
    url += "/";
  }
  const size_t authority = url.find("://");
  if (std::string::npos != authority && 0 < authority &&
      std::string::npos == url.find_first_of("/?#", authority + 3)) {
    url += "/";
  }

  const bool handled = throughHandle(ctx);
  Value resmatch = handled ? copied(ctx->match) : vmap();

  for (const auto& item : Struct::items(spec->params)) {
    std::string key = as_str(pair_key(item));
    Value val = pair_val(item);
    std::vector<std::string> sent = simpleItems(val);
    if (!sent.empty()) {
      std::transform(sent.begin(), sent.end(), sent.begin(), escKey);
      // A whole . or .. in the route is a dot segment, which moves the request to another one.
      const std::string fill = joined(sent, ",");
      if (std::string::npos != url.find("{" + key + "}") && ("." == fill || ".." == fill)) {
        throw ctx->makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + fill + "\".");
      }
      url = replace_all(url, "{" + key + "}", fill);
      tail = replace_all(tail, "{" + key + "}", fill);
      map_put(resmatch, key, val);
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  std::string base = spec->base;
  while (!base.empty() && '/' == base.back()) base.pop_back();
  const std::string filled = (0 == url.compare(0, base.size(), base) ? url.substr(base.size()) : url) + tail;
  std::string unfilled;
  for (size_t at = filled.find('{'); std::string::npos != at; at = filled.find('{', at + 1)) {
    size_t end = filled.find_first_of("{}/", at + 1);
    if (std::string::npos != end && '}' == filled[end] && end > at + 1) {
      unfilled += (unfilled.empty() ? "" : ", ") + filled.substr(at, end - at + 1);
      at = end;
    }
  }
  if (!unfilled.empty()) {
    throw ctx->makeError("url_param_missing", "URL path has no value for " + unfilled + ".");
  }

  const auto [bare, own, fragment] = partUrl(tail);
  url += own;
  std::string qsep = own.empty() ? "?" : '?' == own.back() || '&' == own.back() ? "" : "&";
  for (const auto& item : Struct::items(spec->query)) {
    std::string key = as_str(pair_key(item));
    Value val = pair_val(item);
    if (!is_nullish(val)) {
      // A name that a followed link repeats goes out as the link has it.
      for (const auto& pair : queryPairs(spec->followed ? Value::undef() : ctx->point, key, val)) {
        url += qsep + pair;
        qsep = "&";
      }
      // Sent with the request, never recorded as the entity's match.
      if (!handled && spec->authquery.end() == std::find(spec->authquery.begin(), spec->authquery.end(), key)) {
        map_put(resmatch, key, val);
      }
    }
  }

  result->resmatch = resmatch;
  return url + fragment;
}

std::vector<std::string> simpleItems(const Value& val) {
  std::vector<std::string> out;
  if (val.is_map()) {
    for (const Value& item : Struct::items(val)) {
      if (is_nullish(pair_val(item))) continue;
      out.push_back(as_str(pair_key(item)));
      out.push_back(wireText(pair_val(item)));
    }
    return out;
  }
  const std::vector<Value> items = val.is_list() ? *val.as_list() : std::vector<Value>{val};
  for (const Value& item : items) {
    if (!is_nullish(item)) out.push_back(wireText(item));
  }
  return out;
}

std::string wireText(const Value& val) { return Struct::isnode(val) ? Struct::jsonify(val) : Struct::stringify(val); }

std::array<std::string, 3> partUrl(const std::string& url) {
  const std::string bare = url.substr(0, url.find('#'));
  const std::string route = bare.substr(0, bare.find('?'));
  return {route, bare.substr(route.size()), url.substr(bare.size())};
}

}  // namespace util
}  // namespace sdk
