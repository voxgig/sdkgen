#include "fetcher.hpp"

#include <algorithm>
#include <cstdlib>
#include <functional>

#include "option.hpp"
#include "origin.hpp"
#include "prepare_headers.hpp"
#include "transfer.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
SdkErrorPtr getOnlyRefusal(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef) {
  Value raw = getp(fetchdef, "method");
  std::string method = raw.is_string() && !raw.as_string().empty() ? raw.as_string() : "GET";
  for (auto& c : method) c = ascii::upper(c);
  const char* flag = std::getenv("VOXGIG_GETONLY_GUARD");
  if (nullptr == flag || std::string(flag) != "TRUE" || "GET" == method) return nullptr;
  std::string rest = fullurl;
  size_t scheme = rest.find("://");
  if (std::string::npos != scheme) {
    rest = rest.substr(scheme + 3);
    rest = rest.substr(std::min(rest.find_first_of("/?#"), rest.size()));
  }
  std::string path = rest.substr(0, rest.find_first_of("?#"));
  return ctx->makeError("fetch_getonly_block",
      "[GET-ONLY GUARD] blocked " + method + " " + (path.empty() ? "/" : path));
}

namespace {

// A credential crosses origins only between two of the API's own.
bool leavesApi(const CtxPtr& ctx, const std::string& url, const std::string& next) {
  return !(apiOrigin(ctx, url) && apiOrigin(ctx, next));
}

// An answer after a hop names the URL that gave it, where the fetch did not.
Value answered(const Value& res, const std::string& url) {
  if (!as_str(getp(res, "url")).empty()) return res;
  Value out = copied(res);
  map_put(out, "url", Value(url));
  return out;
}

// This SDK ships no transport, so the hop rule runs around the supplied
// fetch. An answer that says nothing of the URL it reached is judged by the
// hop rule alone.
Value supplyHops(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef,
                 const std::function<Value(const std::string&, const Value&)>& send) {
  std::string url = fullurl;
  Value def = vmap();
  for (const auto& kv : *fetchdef.as_map()) map_put(def, kv.first, kv.second);
  map_put(def, "redirect", Value("manual"));
  bool left = false;
  for (int hops = 0;; hops++) {
    Value res = send(url, def);
    if (!res.is_map()) return res;
    Hop h = nextHop(ctx, url, def, res, hops);
    if (Hop::Answer == h.kind) return 0 == hops ? res : answered(res, url);
    cancelBody(res);
    Value s = getp(res, "status");
    if (Hop::Refuse == h.kind) {
      throw redirectRefused(ctx, s.is_number() ? static_cast<int>(s.as_double()) : 0, h.why);
    }
    std::string method = as_str(getp(def, "method"));
    if (method.empty()) method = "GET";
    Value next = vmap();
    for (const auto& kv : *def.as_map()) {
      if ("headers" != kv.first && "body" != kv.first && "reopen" != kv.first) {
        map_put(next, kv.first, kv.second);
      }
    }
    map_put(next, "method", Value(h.toget ? std::string("GET") : method));
    const bool leaves = h.cross && leavesApi(ctx, url, h.next);
    Value headers = vmap();
    Value given = getp(def, "headers");
    if (given.is_map()) {
      for (const auto& kv : *given.as_map()) {
        bool dropped = (h.toget && 0 == lowerOf(kv.first).compare(0, 8, "content-")) ||
          (leaves && isCredential(ctx, kv.first, kv.second));
        if (!dropped) map_put(headers, kv.first, kv.second);
      }
    }
    map_put(next, "headers", headers);
    Value body = getp(def, "body");
    Value reopen = getp(def, "reopen");
    if (!h.toget && !is_nullish(body)) {
      map_put(next, "body", body.is_injector() ? callValue(reopen, Value::undef()) : body);
      if (reopen.is_injector()) map_put(next, "reopen", reopen);
    }
    if (SdkErrorPtr refused = getOnlyRefusal(ctx, h.next, next)) throw refused;
    // A signature covers one request, so a hop is signed afresh while the
    // chain stays on the API's origins; once it has left them, no hop is
    // signed, and a bare request never is.
    left = left || leaves;
    if (!left && !isBare(next) && ctx->client && ctx->client->signer) {
      next = ctx->client->signer(ctx, h.next, next);
    }
    url = h.next;
    def = next;
  }
}

// A request that states no bytes is whole with its headers, so what its body
// gives is read before they go.
void checkEmpty(const Value& def) {
  const Value body = getp(def, "body");
  const bool none = "0" == as_str(getp(getp(def, "headers"), "content-length"));
  if (none && body.is_injector()) callValue(body, Value::undef());
}

// The whole value, and the token after a scheme word.
void addStated(const CtxPtr& ctx, const std::string& value) {
  cleanAddCall(ctx, Value(value));
  const std::string text = trimmed(value);
  const std::string scheme = text.substr(0, text.find_first_of(" \t\r\n"));
  const std::string token = trimmed(text.substr(scheme.size()));
  const bool word = !scheme.empty() && ascii::alpha(scheme[0]) &&
    std::all_of(scheme.begin(), scheme.end(), [](char c) {
      return ascii::alnum(c) || std::string::npos != std::string("_.+-").find(c);
    });
  if (word && !token.empty() && std::string::npos == token.find_first_of(" \t\r\n")) {
    cleanAddCall(ctx, Value(token));
  }
}

}  // namespace

// The one way to send a request to another origin: bare, with the headers
// given and nothing of the client's. A credential among them is the link's
// own, sent as stated and masked for its call. A body that streams is a
// function, as makeFetchDef gives one, beside a `reopen` where it has one.
Value bareRequest(CtxPtr ctx, const std::string& url, const Value& given) {
  Value headers = vmap();
  const Value stated = getp(given, "headers");
  if (stated.is_map()) {
    for (const auto& kv : *stated.as_map()) {
      const std::string text = is_nullish(kv.second) ? "null" : headerText(kv.first, kv.second);
      if (isCredential(ctx, kv.first, Value(text))) addStated(ctx, text);
      map_put(headers, headerLower(kv.first), Value(text));
    }
  }
  std::string method = as_str(getp(given, "method"));
  for (auto& c : method) c = ascii::upper(c);
  Value fetchdef = vmap({ { "method", Value(method.empty() ? "GET" : method) },
    { "headers", headers }, { "credentials", Value("omit") } });
  for (const char* key : { "body", "reopen", "signal", "transfer" }) {
    const Value val = getp(given, key);
    if (!is_nullish(val)) map_put(fetchdef, key, val);
  }

  struct Call {
    CtxPtr ctx;
    BarePtr record;
    Call(const CtxPtr& on, const BarePtr& built) : ctx(on), record(built) {
      std::vector<BarePtr> calls = bareCalls(ctx);
      calls.push_back(record);
      setBareCalls(ctx, calls);
    }
    ~Call() {
      std::vector<BarePtr> calls = bareCalls(ctx);
      calls.erase(std::remove(calls.begin(), calls.end(), record), calls.end());
      setBareCalls(ctx, calls);
    }
  } sent(ctx, markBare(url, fetchdef));
  return ctx->utility->fetcher(ctx, url, fetchdef);
}

Value fetcher(CtxPtr ctx, const std::string& fullurl, const Value& given) {
  const Value fetchdef = bareChecked(ctx, fullurl, given);
  if (ctx->client->mode != "live") {
    throw ctx->makeError("fetch_mode_block",
        "Request blocked by mode: \"" + ctx->client->mode + "\" (URL was: \"" + fullurl + "\")");
  }

  if (is_true(featureOption(ctx, "test", "active"))) {
    throw ctx->makeError("fetch_test_block",
        "Request blocked as test feature is active (URL was: \"" + fullurl + "\")");
  }

  Value sysFetch = option(ctx, OPTION("system.fetch"));

  if (sysFetch.is_injector()) {
    // A governed request (a transfer, or one that carries a file) is asked
    // not to follow, and the hop rule decides each 3xx the fetch returns;
    // anything else is the fetch's own to decide.
    auto sendOnce = [&ctx, sysFetch](const std::string& url, const Value& def) -> Value {
      auto send = [sysFetch, url](const Value& d) -> Value {
        // Every attempt and every hop: a file can have grown since the last one.
        checkEmpty(d);
        vs::Injection inj(Value::undef(), Value::undef());
        return sysFetch.as_injector()(inj, vlist({Value(url), d}), std::string(""), Value::undef());
      };
      return transferView(ctx, def).present ? transferTimedFetch(ctx, def, send) : send(def);
    };
    if (!governed(ctx, fetchdef)) return sendOnce(fullurl, fetchdef);
    return supplyHops(ctx, fullurl, fetchdef, sendOnce);
  }

  if (is_nullish(sysFetch)) {
    if (SdkErrorPtr refused = getOnlyRefusal(ctx, fullurl, fetchdef)) throw refused;
    // No live HTTP transport is built into the generated C++ SDK; supply a
    // system.fetch callable for live requests. So nothing here can honour the
    // tls option: the options carry it, and a supplied fetch reads it there.
    throw ctx->makeError("fetch_no_transport",
        "live HTTP transport not available; provide options." + optionPath("system.fetch"));
  }

  throw ctx->makeError("fetch_invalid", optionPath("system.fetch") + " is not a valid function");
}

}  // namespace util
}  // namespace sdk
