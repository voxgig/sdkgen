#include "fetcher.hpp"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <functional>

#include "transfer.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
SdkErrorPtr getOnlyRefusal(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef) {
  Value raw = getp(fetchdef, "method");
  std::string method = raw.is_string() && !raw.as_string().empty() ? raw.as_string() : "GET";
  for (auto& c : method) c = (char)std::toupper((unsigned char)c);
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
    if (Hop::Answer == h.kind) return res;
    Value stream = getp(res, "stream");
    if (stream.is_injector()) callValue(stream, Value("cancel"));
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
    Value headers = vmap();
    Value given = getp(def, "headers");
    if (given.is_map()) {
      for (const auto& kv : *given.as_map()) {
        bool dropped = (h.toget && 0 == lowerOf(kv.first).compare(0, 8, "content-")) ||
          (h.cross && isCredential(ctx, kv.first, kv.second));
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
    // chain is on its first origin; once it has left, no hop is signed.
    left = left || h.cross;
    if (!left && ctx->client && ctx->client->signer) next = ctx->client->signer(ctx, h.next, next);
    url = h.next;
    def = next;
  }
}

}  // namespace

Value fetcher(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef) {
  if (ctx->client->mode != "live") {
    throw ctx->makeError("fetch_mode_block",
        "Request blocked by mode: \"" + ctx->client->mode + "\" (URL was: \"" + fullurl + "\")");
  }

  Value options = ctx->client->optionsMap();
  if (is_true(Struct::getpath(options, {"feature", "test", "active"}))) {
    throw ctx->makeError("fetch_test_block",
        "Request blocked as test feature is active (URL was: \"" + fullurl + "\")");
  }

  Value sysFetch = Struct::getpath(options, {"system", "fetch"});

  if (sysFetch.is_injector()) {
    // A governed request (a transfer, or one that carries a file) is asked
    // not to follow, and the hop rule decides each 3xx the fetch returns;
    // anything else is the fetch's own to decide.
    auto sendOnce = [&ctx, sysFetch](const std::string& url, const Value& def) -> Value {
      auto send = [sysFetch, url](const Value& d) -> Value {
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
        "live HTTP transport not available; provide options.system.fetch");
  }

  throw ctx->makeError("fetch_invalid", "system.fetch is not a valid function");
}

}  // namespace util
}  // namespace sdk
