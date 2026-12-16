#include "prepare_headers.hpp"

#include <cctype>

#include "clean.hpp"
#include "media.hpp"
#include "option.hpp"
#include "param.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
std::string cookiePair(const std::string& wire, const Value& val) {
  auto esc = [](const Value& v) { return Struct::escurl(Value(Struct::stringify(v))); };
  std::vector<std::string> pairs;
  if (val.is_list()) {
    for (const auto& item : *val.as_list()) pairs.push_back(wire + "=" + esc(item));
  } else if (val.is_map()) {
    for (const auto& item : Struct::items(val)) {
      pairs.push_back(Struct::escurl(pair_key(item)) + "=" + esc(pair_val(item)));
    }
  } else {
    pairs.push_back(wire + "=" + esc(val));
  }
  std::string joined;
  for (size_t i = 0; i < pairs.size(); i++) joined += (0 < i ? "; " : "") + pairs[i];
  return joined;
}

}  // namespace

Value prepareHeaders(CtxPtr ctx) {
  auto lower = [](std::string s) {
    for (auto& ch : s) ch = (char)std::tolower((unsigned char)ch);
    return s;
  };

  // A call's own headers replace the client's of the same name, whatever its case.
  Value own = Helpers::toMapAny(Struct::clone(option(ctx, OPTION("headers"))));
  if (!own.is_map()) own = vmap();
  Value call = ctx->ctrl ? ctx->ctrl->headers : Value::undef();
  if (call.is_map()) {
    cleanAddSensitive(ctx, vmap({{"headers", call}}));
    for (const auto& kv : *call.as_map()) {
      std::string name = lower(kv.first);
      for (const auto& item : Struct::items(own)) {
        std::string key = as_str(pair_key(item));
        if (lower(key) == name) map_remove(own, key);
      }
      if (!is_nullish(kv.second)) map_put(own, kv.first, kv.second);
    }
  }

  Value out = mediaHeaders(ctx->point, own);

  // A header argument replaces a default of the same name, whatever its case.
  for (const auto& arg : callArgs(ctx, "header")) {
    if (is_nullish(arg.val)) continue;
    std::string wire = lower(arg.wire);
    for (const auto& item : Struct::items(out)) {
      std::string key = as_str(pair_key(item));
      if (lower(key) == wire) out.as_map()->erase(key);
    }
    map_put(out, wire, Value(Struct::stringify(arg.val)));
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a cookie of the same name among those the
  // caller's headers already send.
  std::vector<CallArg> sent;
  for (const auto& arg : callArgs(ctx, "cookie")) {
    if (!is_nullish(arg.val)) sent.push_back(arg);
  }
  if (!sent.empty()) {
    std::vector<std::string> names;
    for (const auto& arg : sent) {
      if (arg.val.is_map()) {
        for (const auto& item : Struct::items(arg.val)) names.push_back(Struct::escurl(pair_key(item)));
      } else {
        names.push_back(arg.wire);
      }
    }
    std::vector<std::string> kept;
    for (const auto& item : Struct::items(out)) {
      std::string key = as_str(pair_key(item));
      if (lower(key) != "cookie") continue;
      Value given = getp(out, key);
      if (given.is_string()) {
        for (const auto& cookie : cookieKeep(given.as_string(), names)) kept.push_back(cookie);
      }
      out.as_map()->erase(key);
    }
    for (const auto& arg : sent) {
      std::string pair = cookiePair(arg.wire, arg.val);
      if (!pair.empty()) kept.push_back(pair);
    }
    if (!kept.empty()) {
      std::string joined;
      for (size_t i = 0; i < kept.size(); i++) joined += (0 < i ? "; " : "") + kept[i];
      map_put(out, "cookie", Value(joined));
    }
  }
  return out;
}

// The caller's cookie pieces with the named cookies removed: a cookie is one
// ;-delimited piece, whatever its value holds.
std::vector<std::string> cookieKeep(const std::string& header, const std::vector<std::string>& names) {
  auto trim = [](const std::string& s) {
    size_t a = s.find_first_not_of(" \t");
    size_t b = s.find_last_not_of(" \t");
    return std::string::npos == a ? std::string() : s.substr(a, b - a + 1);
  };
  std::vector<std::string> kept;
  size_t at = 0;
  while (at <= header.size()) {
    size_t end = header.find(';', at);
    if (std::string::npos == end) end = header.size();
    std::string cookie = trim(header.substr(at, end - at));
    std::string name = trim(cookie.substr(0, cookie.find('=')));
    bool owned = false;
    for (const auto& n : names) {
      if (n == name) owned = true;
    }
    if (!cookie.empty() && !owned) kept.push_back(cookie);
    at = end + 1;
  }
  return kept;
}

}  // namespace util
}  // namespace sdk
