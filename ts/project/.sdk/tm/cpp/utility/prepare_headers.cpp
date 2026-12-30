#include "prepare_headers.hpp"

#include <algorithm>
#include <utility>

#include "clean.hpp"
#include "make_url.hpp"
#include "media.hpp"
#include "option.hpp"
#include "param.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

std::string joined(const std::vector<std::string>& cookies) {
  std::string out;
  for (size_t i = 0; i < cookies.size(); i++) out += (0 < i ? "; " : "") + cookies[i];
  return out;
}

std::string trimmed(const std::string& text) {
  size_t from = text.find_first_not_of(" \t");
  size_t to = text.find_last_not_of(" \t");
  return std::string::npos == from ? std::string() : text.substr(from, to - from + 1);
}

using Pair = std::pair<std::string, std::string>;

Pair parted(const std::string& pair) {
  size_t at = pair.find('=');
  return {trimmed(pair.substr(0, at)), std::string::npos == at ? "" : trimmed(pair.substr(at + 1))};
}

// The caller's cookie pieces with the named cookies removed: a cookie is one
// ;-delimited piece, whatever its value holds.
std::vector<std::string> cookieKeep(const std::string& header, const std::vector<std::string>& names) {
  std::vector<std::string> kept;
  size_t at = 0;
  while (at <= header.size()) {
    size_t end = std::min(header.find(';', at), header.size());
    std::string cookie = trimmed(header.substr(at, end - at));
    if (!cookie.empty() && !holds(names, parted(cookie).first)) kept.push_back(cookie);
    at = end + 1;
  }
  return kept;
}

std::string unescaped(const std::string& text) {
  auto coded = [&text](size_t at) {
    return at < text.size() && 0 != ascii::xdigit(text[at]);
  };
  std::string out;
  for (size_t i = 0; i < text.size(); i++) {
    if ('%' == text[i] && coded(i + 1) && coded(i + 2)) {
      out += static_cast<char>(std::stoi(text.substr(i + 1, 2), nullptr, 16));
      i += 2;
    } else {
      out += text[i];
    }
  }
  return out;
}

// The names, decoded, and the values of the query a path holds.
std::vector<Pair> pathQuery(const std::string& path) {
  std::vector<Pair> out;
  const std::string query = partUrl(path)[1];
  for (size_t from = 0; from < query.size();) {
    size_t end = std::min(query.find('&', from + 1), query.size());
    if (from + 1 < end) {
      Pair pair = parted(query.substr(from + 1, end - from - 1));
      out.push_back({unescaped(pair.first), pair.second});
    }
    from = end;
  }
  return out;
}

std::vector<std::string> cookieNames(const std::vector<std::string>& cookies) {
  std::vector<std::string> out;
  for (const auto& cookie : cookies) out.push_back(placed("cookie", parted(cookie).first));
  return out;
}

void append(std::vector<std::string>& names, const std::vector<std::string>& more) {
  names.insert(names.end(), more.begin(), more.end());
}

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
  return joined(pairs);
}

std::vector<Value> listOf(const Value& val, const std::string& key) {
  Value found = getp(val, key);
  return found.is_list() ? *found.as_list() : std::vector<Value>{};
}

}  // namespace

std::string headerLower(std::string name) {
  for (auto& c : name) c = ascii::lower(c);
  return name;
}

// A header's value as the text that goes out.
std::string headerText(const std::string& name, const Value& val) {
  const std::vector<std::string> items = simpleItems(val);
  std::string out;
  for (size_t i = 0; i < items.size(); i++) {
    out += (0 == i ? "" : "cookie" == headerLower(name) ? "; " : ",") + items[i];
  }
  return out;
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

// A map's own copy, and an empty one of any other value.
Value copied(const Value& val) {
  Value out = vmap();
  if (val.is_map()) {
    for (const auto& kv : *val.as_map()) map_put(out, kv.first, kv.second);
  }
  return out;
}

// The control of a direct call, with the headers it passes beside it over the control's own.
Value directCtrl(const Value& fetchargs) {
  Value ctrl = copied(getp(fetchargs, "ctrl"));
  Value own = getp(fetchargs, "headers");
  if (own.is_map()) {
    Value headers = copied(getp(ctrl, "headers"));
    std::vector<std::string> names;
    for (const auto& kv : *own.as_map()) names.push_back(kv.first);
    dropHeaders(headers, names);
    for (const auto& kv : *own.as_map()) map_put(headers, kv.first, kv.second);
    map_put(ctrl, "headers", headers);
  }
  return ctrl;
}

// The cookies these headers send, however the header is spelled, less the
// named ones.
std::vector<std::string> sentCookies(const Value& headers, const std::vector<std::string>& names) {
  std::vector<std::string> cookies;
  if (!headers.is_map()) return cookies;
  for (const auto& kv : *headers.as_map()) {
    if ("cookie" == headerLower(kv.first) && kv.second.is_string()) {
      append(cookies, cookieKeep(kv.second.as_string(), names));
    }
  }
  return cookies;
}

void setCookies(const Value& headers, const std::vector<std::string>& cookies) {
  dropHeaders(headers, {"cookie"});
  if (!cookies.empty()) map_put(headers, "cookie", Value(joined(cookies)));
}

// A name after the place it is sent in. A header's has no case; a cookie's
// and a query parameter's have one.
std::string placed(const std::string& where, const std::string& name) {
  return where + ":" + ("header" == where ? headerLower(name) : name);
}

namespace {

std::vector<std::string> namesIn(const Value& headers, const Value& query, const std::string& path) {
  std::vector<std::string> names = cookieNames(sentCookies(headers, {}));
  auto add = [&names](const std::string& where, const Value& bag) {
    if (!bag.is_map()) return;
    for (const auto& kv : *bag.as_map()) {
      if (!is_nullish(kv.second)) names.push_back(placed(where, kv.first));
    }
  };
  add("header", headers);
  add("query", query);
  for (const Pair& pair : pathQuery(path)) names.push_back(placed("query", pair.first));
  return names;
}

// A call's own headers, each value as the text that goes out. A null stays,
// since it drops the client's header of its name.
Value callHeaders(const CtxPtr& ctx) {
  Value out = copied(ctx->ctrl ? ctx->ctrl->headers : Value::undef());
  for (auto& kv : *out.as_map()) {
    if (!is_nullish(kv.second)) kv.second = Value(headerText(kv.first, kv.second));
  }
  return out;
}

// The arguments given for one location. One that the entity's match holds gives
// way to the call's own headers.
std::vector<CallArg> carriedArgs(const CtxPtr& ctx, const std::string& kind) {
  const Value headers = callHeaders(ctx);
  std::vector<std::string> own = cookieNames(sentCookies(headers, {}));
  if (headers.is_map()) {
    for (const auto& kv : *headers.as_map()) own.push_back(placed("header", kv.first));
  }
  std::vector<CallArg> out;
  for (const auto& arg : callArgs(ctx, kind)) {
    if (!is_nullish(arg.val) && !(arg.held && holds(own, placed(kind, arg.wire)))) out.push_back(arg);
  }
  return out;
}

}  // namespace

// The names a call passes itself: in its headers, in the header and cookie
// arguments its operation declares, and in the query of a direct call or of
// the path. A query argument gives way to the client's credential: the types
// name it, so a call may pass a placeholder there.
std::vector<std::string> ownNames(const CtxPtr& ctx) {
  auto held = ctx->out.extra.find("direct");
  const Value direct = ctx->out.extra.end() == held ? Value::undef() : held->second;
  const Value path = getp(direct, "path");
  std::vector<std::string> own = namesIn(callHeaders(ctx), getp(direct, "query"),
                                         as_str(path.is_string() ? path : getp(ctx->point, "orig")));
  for (const std::string where : {"header", "cookie"}) {
    for (const auto& arg : carriedArgs(ctx, where)) {
      if ("cookie" == where) append(own, cookieNames(cookieKeep(cookiePair(arg.wire, arg.val), {})));
      else own.push_back(placed(where, arg.wire));
    }
  }
  return own;
}

// The names what the request carries is sent under.
std::vector<std::string> sentNames(const CtxPtr& ctx) {
  return namesIn(ctx->spec->headers, ctx->spec->query, ctx->spec->path);
}

std::vector<std::string> schemeNames(const CtxPtr& ctx, const std::vector<Value>& schemes, bool lone) {
  std::vector<std::string> out;
  auto add = [&out](const std::string& where, const Value& name) {
    if (name.is_string() && !name.as_string().empty()) out.push_back(placed(where, name.as_string()));
  };
  for (const Value& scheme : schemes) {
    Value auth = getp(scheme, "auth");
    std::string in = as_str(getp(auth, "in"));
    std::string where = in.empty() ? "header" : in;
    if ("hmac" == as_str(getp(scheme, "kind"))) {
      add("header", getp(getp(scheme, "hmac"), "header"));
    } else {
      add(where, getp(auth, "name"));
      if (lone) add(where, option(ctx, OPTION("auth.name")));
    }
  }
  return out;
}

std::vector<Value> configSets(const CtxPtr& ctx) { return listOf(ctx->config, "sets"); }

// The names these sets and the client's own send a credential under.
std::vector<std::string> credentialNames(const CtxPtr& ctx, const std::vector<Value>& sets) {
  std::vector<Value> set = listOf(declaredSet(ctx), "scheme");
  std::vector<std::string> names = schemeNames(ctx, set, 1 == set.size());
  for (const Value& other : sets) append(names, schemeNames(ctx, listOf(other, "scheme"), false));
  return names;
}

// Beside a credential of the client's, what the caller set under a scheme's
// name stays only where the call passes it or its scheme lacks a credential.
// Takes the rest out of the headers, and returns the query parameters that go.
std::vector<std::string> dropCaller(const CtxPtr& ctx, const Value& headers, const std::vector<std::string>& own,
                                    const std::vector<Value>& lacking) {
  std::vector<std::string> kept = schemeNames(ctx, lacking, 1 == listOf(declaredSet(ctx), "scheme").size());
  std::vector<Value> first = configSets(ctx);
  if (1 < first.size()) first.resize(1);
  std::vector<std::string> gone, cookies, query;
  for (const auto& name : credentialNames(ctx, first)) {
    if (holds(own, name) || holds(kept, name)) continue;
    size_t at = name.find(':');
    std::string where = name.substr(0, at);
    ("header" == where ? gone : "cookie" == where ? cookies : query).push_back(name.substr(at + 1));
  }
  dropHeaders(headers, gone);
  std::vector<std::string> left = sentCookies(headers, cookies);
  if (left.size() < sentCookies(headers, {}).size()) setCookies(headers, left);
  return query;
}

static void registerNamed(const CtxPtr& ctx, const std::vector<std::string>& names, const std::string& where,
                          const std::string& name, const std::vector<Value>& values) {
  if (!holds(names, placed(where, name))) return;
  for (const Value& val : values) {
    if (!is_nullish(val)) cleanAdd(ctx, Value(Struct::stringify(val)));
  }
}

// A value the caller sends under a scheme's name is a credential: a redirect
// to another origin and a cleaned copy drop only what the registry knows. A
// parameter the call does not pass itself may yet give way to what the secrets
// feature resolves, so that feature registers those it leaves.
void registerCaller(const CtxPtr& ctx, const std::vector<std::string>& own) {
  const SpecPtr spec = ctx->spec;
  const std::vector<std::string> names = credentialNames(ctx, configSets(ctx));
  if (spec->headers.is_map()) {
    for (const auto& kv : *spec->headers.as_map()) registerNamed(ctx, names, "header", kv.first, {kv.second});
  }
  for (const auto& cookie : sentCookies(spec->headers, {})) {
    const Pair pair = parted(cookie);
    registerNamed(ctx, names, "cookie", pair.first, {Value(pair.second), Value(unescaped(pair.second))});
  }
  const bool resolves = is_true(featureOption(ctx, "secrets", "active"));
  if (spec->query.is_map()) {
    for (const auto& kv : *spec->query.as_map()) {
      if (!resolves || holds(own, placed("query", kv.first))) registerNamed(ctx, names, "query", kv.first, {kv.second});
    }
  }
  registerQuery(ctx, spec->path, spec->params);
}

// Registers what the query of a URL or a path carries under a scheme's name.
void registerQuery(const CtxPtr& ctx, const std::string& url, const Value& params) {
  const std::vector<std::string> names = credentialNames(ctx, configSets(ctx));
  for (const Pair& pair : pathQuery(url)) {
    const std::string& value = pair.second;
    if (1 < value.size() && '{' == value.front() && '}' == value.back()) {
      registerNamed(ctx, names, "query", pair.first, {getp(params, value.substr(1, value.size() - 2))});
    } else {
      registerNamed(ctx, names, "query", pair.first, {Value(value), Value(unescaped(value))});
    }
  }
}

Value prepareHeaders(CtxPtr ctx) {
  // A call's own headers replace the client's of the same name, whatever its case.
  Value own = Helpers::toMapAny(Struct::clone(option(ctx, OPTION("headers"))));
  if (!own.is_map()) own = vmap();
  Value call = callHeaders(ctx);
  cleanAddSensitive(ctx, vmap({{"headers", call}}));
  for (const auto& kv : *call.as_map()) {
    dropHeaders(own, {kv.first});
    if (!is_nullish(kv.second)) map_put(own, kv.first, kv.second);
  }

  Value out = mediaHeaders(ctx->point, own);

  // A header argument replaces a default of the same name, whatever its case.
  for (const auto& arg : carriedArgs(ctx, "header")) {
    dropHeaders(out, {arg.wire});
    map_put(out, headerLower(arg.wire), Value(headerText(arg.wire, arg.val)));
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  std::vector<std::string> names, pairs;
  for (const auto& arg : carriedArgs(ctx, "cookie")) {
    if (!arg.val.is_map()) names.push_back(arg.wire);
    for (const auto& pair : cookieKeep(cookiePair(arg.wire, arg.val), {})) {
      names.push_back(parted(pair).first);
      pairs.push_back(pair);
    }
  }

  // One cookie header goes out, however often the caller spells its name.
  const auto& sent = *out.as_map();
  bool several = 1 < std::count_if(sent.begin(), sent.end(),
    [](const auto& kv) { return "cookie" == headerLower(kv.first); });
  if (!names.empty() || several) {
    std::vector<std::string> cookies = sentCookies(out, names);
    append(cookies, pairs);
    setCookies(out, cookies);
  }
  return out;
}

}  // namespace util
}  // namespace sdk
