#include "make_url.hpp"

#include <algorithm>
#include <string>
#include <vector>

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

std::string escVal(const Value& val) { return Struct::escurl(Value(Struct::stringify(val))); }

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
  for (const auto& item : Struct::items(val)) {
    const std::string k = as_str(pair_key(item));
    Value v = pair_val(item);
    if (isMap && "deepObject" == style) {
      pairs.push_back(escKey(key + "[" + k + "]") + "=" + escVal(v));
    } else if (explode) {
      pairs.push_back(escKey(isList ? key : k) + "=" + escVal(v));
    } else if (isList) {
      parts.push_back(escVal(v));
    } else {
      parts.push_back(escKey(k));
      parts.push_back(escVal(v));
    }
  }
  if (!parts.empty()) {
    std::string joined;
    for (size_t i = 0; i < parts.size(); i++) {
      joined += (0 == i ? "" : queryDelimiter(style)) + parts[i];
    }
    pairs.push_back(escKey(key) + "=" + joined);
  }
  return pairs;
}

}  // namespace

std::string makeUrl(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  ResultPtr result = ctx->result;
  if (!spec) throw ctx->makeError("url_no_spec", "Expected context spec property to be defined.");
  if (!result) throw ctx->makeError("url_no_result", "Expected context result property to be defined.");

  Value joinParts = vlist({Value(spec->base), Value(spec->prefix), Value(spec->path), Value(spec->suffix)});
  std::string url = Struct::join(joinParts, "/", true);
  // join merges the // a followed link may hold; with no origin before it, a leading // names a host.
  if (spec->followed) {
    size_t lead = 0 == spec->path.rfind('/', 0) ? 1 : 0;
    while (spec->base.empty() && lead < spec->path.size() && '/' == spec->path[lead]) lead++;
    url = spec->base + "/" + spec->path.substr(lead);
  }

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  // A followed link keeps its own ending, whatever the route's.
  Value orig = !spec->followed && ctx->point.is_map() ? getp(ctx->point, "orig") : Value::undef();
  const bool slashed = (orig.is_string() && !orig.as_string().empty() && '/' == orig.as_string().back()) ||
    (!spec->path.empty() && '/' == spec->path.back());
  if (slashed && spec->suffix.empty() && (url.empty() || '/' != url.back())) {
    url += "/";
  }
  const size_t authority = url.find("://");
  if (std::string::npos != authority && 0 < authority &&
      std::string::npos == url.find_first_of("/?#", authority + 3)) {
    url += "/";
  }

  Value resmatch = vmap();

  for (const auto& item : Struct::items(spec->params)) {
    std::string key = as_str(pair_key(item));
    Value val = pair_val(item);
    if (!is_nullish(val)) {
      // A whole . or .. is a dot segment, which moves the request to another route.
      std::string text = Struct::stringify(val);
      if ("." == text || ".." == text) {
        throw ctx->makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + text + "\".");
      }
      url = replace_all(url, "{" + key + "}", Struct::escurl(Value(text)));
      map_put(resmatch, key, val);
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  std::string base = spec->base;
  while (!base.empty() && '/' == base.back()) base.pop_back();
  const std::string route = 0 == url.compare(0, base.size(), base) ? url.substr(base.size()) : url;
  std::string unfilled;
  for (size_t at = route.find('{'); std::string::npos != at; at = route.find('{', at + 1)) {
    size_t end = route.find_first_of("{}/", at + 1);
    if (std::string::npos != end && '}' == route[end] && end > at + 1) {
      unfilled += (unfilled.empty() ? "" : ", ") + route.substr(at, end - at + 1);
      at = end;
    }
  }
  if (!unfilled.empty()) {
    throw ctx->makeError("url_param_missing", "URL path has no value for " + unfilled + ".");
  }

  std::string qsep = "?";
  for (const auto& item : Struct::items(spec->query)) {
    std::string key = as_str(pair_key(item));
    Value val = pair_val(item);
    if (!is_nullish(val)) {
      for (const auto& pair : queryPairs(ctx->point, key, val)) {
        url += qsep + pair;
        qsep = "&";
      }
      // Sent with the request, never recorded as the entity's match.
      if (spec->authquery.end() == std::find(spec->authquery.begin(), spec->authquery.end(), key)) {
        map_put(resmatch, key, val);
      }
    }
  }

  result->resmatch = resmatch;
  return url;
}

}  // namespace util
}  // namespace sdk
