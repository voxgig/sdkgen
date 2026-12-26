#include "prepare_headers.hpp"

#include <algorithm>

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

std::vector<Value> listOf(const Value& val, const std::string& key) {
  Value found = getp(val, key);
  return found.is_list() ? *found.as_list() : std::vector<Value>{};
}

}  // namespace

// ASCII rules, as a field name is ASCII: std::tolower follows the C locale.
std::string headerLower(std::string name) {
  for (auto& c : name) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
  return name;
}

bool holds(const std::vector<std::string>& names, const std::string& name) {
  return names.end() != std::find(names.begin(), names.end(), name);
}

// Removes every header of these names, whatever its case.
void dropHeaders(const Value& headers, const std::vector<std::string>& names) {
  if (!headers.is_map()) return;
  std::vector<std::string> lower;
  for (const auto& name : names) lower.push_back(headerLower(name));
  std::vector<std::string> held;
  for (const auto& kv : *headers.as_map()) {
    if (holds(lower, headerLower(kv.first))) held.push_back(kv.first);
  }
  for (const auto& key : held) map_remove(headers, key);
}

// The control of a direct call, with the headers it passes beside it over the control's own.
Value directCtrl(const Value& fetchargs) {
  auto put = [](const Value& into, const Value& from) {
    if (!from.is_map()) return;
    for (const auto& kv : *from.as_map()) map_put(into, kv.first, kv.second);
  };
  Value ctrl = vmap();
  put(ctrl, getp(fetchargs, "ctrl"));
  Value own = getp(fetchargs, "headers");
  if (own.is_map()) {
    Value headers = vmap();
    put(headers, getp(ctrl, "headers"));
    std::vector<std::string> names;
    for (const auto& kv : *own.as_map()) names.push_back(kv.first);
    dropHeaders(headers, names);
    put(headers, own);
    map_put(ctrl, "headers", headers);
  }
  return ctrl;
}

// The names of the headers a call passes itself.
std::vector<std::string> ownHeaders(const CtxPtr& ctx) {
  std::vector<std::string> own;
  for (const auto& arg : callArgs(ctx, "header")) {
    if (!is_nullish(arg.val)) own.push_back(headerLower(arg.wire));
  }
  Value call = ctx->ctrl ? ctx->ctrl->headers : Value::undef();
  if (call.is_map()) {
    for (const auto& kv : *call.as_map()) {
      if (!is_nullish(kv.second)) own.push_back(headerLower(kv.first));
    }
  }
  return own;
}

// The names of the headers the schemes send a credential in.
std::vector<std::string> schemeHeaders(const CtxPtr& ctx, const std::vector<Value>& schemes, bool lone) {
  std::vector<std::string> out;
  auto add = [&out](const Value& name) {
    if (name.is_string() && !name.as_string().empty()) out.push_back(headerLower(name.as_string()));
  };
  for (const Value& scheme : schemes) {
    Value auth = getp(scheme, "auth");
    std::string where = as_str(getp(auth, "in"));
    if ("hmac" == as_str(getp(scheme, "kind"))) {
      add(getp(getp(scheme, "hmac"), "header"));
    } else if (where.empty() || "header" == where) {
      add(getp(auth, "name"));
      if (lone) add(option(ctx, OPTION("auth.name")));
    }
  }
  return out;
}

// Beside a credential of the client's, a caller's header under a scheme's name
// stays only where the call passes it or its scheme lacks a credential.
void dropCallerHeaders(const CtxPtr& ctx, const Value& headers, const std::vector<std::string>& own,
                       const std::vector<Value>& lacking) {
  std::vector<Value> set = listOf(declaredSet(ctx), "scheme");
  bool lone = 1 == set.size();
  std::vector<std::string> kept = schemeHeaders(ctx, lacking, lone);
  std::vector<std::string> names = schemeHeaders(ctx, set, lone);
  std::vector<Value> sets = listOf(ctx->config, "sets");
  if (!sets.empty()) {
    for (const auto& name : schemeHeaders(ctx, listOf(sets[0], "scheme"), false)) names.push_back(name);
  }
  std::vector<std::string> gone;
  for (const auto& name : names) {
    if (!holds(own, name) && !holds(kept, name)) gone.push_back(name);
  }
  dropHeaders(headers, gone);
}

// A redirect to another origin drops only the headers the registry knows.
void registerHeaders(const CtxPtr& ctx) {
  std::vector<Value> set = listOf(declaredSet(ctx), "scheme");
  std::vector<std::string> names = schemeHeaders(ctx, set, 1 == set.size());
  for (const Value& other : listOf(ctx->config, "sets")) {
    for (const auto& name : schemeHeaders(ctx, listOf(other, "scheme"), false)) names.push_back(name);
  }
  if (!ctx->spec || !ctx->spec->headers.is_map()) return;
  for (const auto& kv : *ctx->spec->headers.as_map()) {
    if (!is_nullish(kv.second) && holds(names, headerLower(kv.first))) {
      cleanAdd(ctx, Value(Struct::stringify(kv.second)));
    }
  }
}

Value prepareHeaders(CtxPtr ctx) {
  // A call's own headers replace the client's of the same name, whatever its case.
  Value own = Helpers::toMapAny(Struct::clone(option(ctx, OPTION("headers"))));
  if (!own.is_map()) own = vmap();
  Value call = ctx->ctrl ? ctx->ctrl->headers : Value::undef();
  if (call.is_map()) {
    cleanAddSensitive(ctx, vmap({{"headers", call}}));
    for (const auto& kv : *call.as_map()) {
      dropHeaders(own, {kv.first});
      if (!is_nullish(kv.second)) map_put(own, kv.first, kv.second);
    }
  }

  Value out = mediaHeaders(ctx->point, own);

  // A header argument replaces a default of the same name, whatever its case.
  for (const auto& arg : callArgs(ctx, "header")) {
    if (is_nullish(arg.val)) continue;
    dropHeaders(out, {arg.wire});
    map_put(out, headerLower(arg.wire), Value(Struct::stringify(arg.val)));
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
      if (headerLower(key) != "cookie") continue;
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
