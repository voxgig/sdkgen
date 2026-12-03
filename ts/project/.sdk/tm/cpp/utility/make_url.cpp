#include "make_url.hpp"

#include <algorithm>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

std::string makeUrl(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  ResultPtr result = ctx->result;
  if (!spec) throw ctx->makeError("url_no_spec", "Expected context spec property to be defined.");
  if (!result) throw ctx->makeError("url_no_result", "Expected context result property to be defined.");

  Value joinParts = vlist({Value(spec->base), Value(spec->prefix), Value(spec->path), Value(spec->suffix)});
  std::string url = Struct::join(joinParts, "/", true);

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  Value orig = ctx->point.is_map() ? getp(ctx->point, "orig") : Value::undef();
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
      url += qsep + Struct::escurl(Value(key)) + "=" + Struct::escurl(Value(Struct::stringify(val)));
      qsep = "&";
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
