// The API, another server beside it, and a client whose features and transport
// a test chooses. This target ships no transport, so both servers answer as the
// client's `system.fetch`, which follows no redirect itself. 127.0.0.1 and
// localhost differ as hosts, so as origins.

#ifndef SDK_TEST_ORIGIN_HPP
#define SDK_TEST_ORIGIN_HPP

#include <algorithm>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "harness.hpp"
#include "../utility/origin.hpp"

namespace sdk {
namespace fh {

inline const std::string KEY = "APIKEY-canary-k4f8w2";
inline const std::string BEARER = "BEARER-canary-b7d2x5";
inline const std::string REFRESH = "REFRESH-canary-r3n6y8";
inline const std::string REFRESHED = "REFRESHED-canary-t9q1z4";
inline const std::string OPT = "OPTION-canary-o5h3j7";
inline const std::string COOKIE = "COOKIE-canary-c2m8l6";
inline const std::string HSECRET = "HMAC-secret-s6v4p9";
inline const std::string STATED = "STATED-canary-l1k5m3";
inline const std::string CAPSIG = "CAPSIG-p9o8i7u6y5";
inline const std::string CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request";
inline const std::string CAPTOKEN = "captok-7";

// As a store signs a download, plain values beside the secret ones.
inline const std::string SIGNED = "/file?X-Amz-Algorithm=HMAC-SHA256"
  "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600"
  "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=captok-7&X-Amz-Signature=CAPSIG-p9o8i7u6y5"
  "&response-content-type=application%2Foctet-stream"
  "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav";

inline const std::vector<std::string> CREDENTIAL_NAMES = {"authorization", "cookie", "x-api-key", "x-hmac"};

inline const std::string API = "http://127.0.0.1:41000";
// The other server, at the address an operation may declare, and under a name
// that nothing declares.
inline const std::string DECLARED = "http://127.0.0.1:42000";
inline const std::string OTHERHOST = "http://localhost:42000";

// The options that hold the signing key here: every SDK has them, and nothing
// these cases send reads them.
inline const std::string KEY_ID = "path.prefix";
inline const std::string KEY_SECRET = "path.suffix";

// PayConex's format, signing into a header of its own.
inline Value hmacScheme() {
  const std::string slots = "\"" + KEY_ID + "\",\"" + KEY_SECRET + "\"";
  return vs::parse_json("{\"name\":\"hmac\",\"kind\":\"hmac\",\"slot\":{\"id\":\"" + KEY_ID +
    "\",\"secret\":\"" + KEY_SECRET + "\"},\"credential\":[" + slots + "]," +
    R"("hmac":{"header":"x-hmac",
    "value":["Hmac id=\"","id","\", nonce=\"","nonce","\", timestamp=\"","timestamp",
    "\", response=\"","signature","\""],
    "sign":["","method"," ","path","\n","nonce","\n","timestamp","\n\n","bodyhash",""],
    "digest":"sha256","decode":"utf8","output":"hex",
    "body":{"digest":"sha256","output":"hex"},"nonce":{"bytes":32,"output":"hex"},
    "time":"unix","path":"path"}})");
}

// The scheme a refreshed token goes to, beside the one that signs.
inline Value bearerScheme() {
  return vs::parse_json(R"({"name":"bearer","kind":"bearer","slot":{"token":"token"},"credential":["token"],
    "auth":{"in":"header","name":"Authorization","prefix":"Bearer"}})");
}

inline Value authOff() { return vmap({{"active", Value(false)}}); }

inline Value listOf(const std::vector<Value>& items) {
  Value out = vlist();
  for (const auto& item : items) out.as_list()->push_back(item);
  return out;
}

inline Value textMap(std::initializer_list<std::pair<std::string, std::string>> held) {
  Value out = vmap();
  for (const auto& kv : held) map_put(out, kv.first, Value(kv.second));
  return out;
}

// A copy of a map with one value of its own: the generated config is shared.
inline Value with(const Value& map, const std::string& key, const Value& value) {
  Value out = util::copied(map);
  map_put(out, key, value);
  return out;
}

// One request as a server received it, its header names in lower case.
struct Arrival {
  std::string at;
  std::string origin;
  std::string method;
  std::string url;
  std::map<std::string, std::string> headers;
  std::string body;

  std::string header(const std::string& name) const {
    const auto held = headers.find(name);
    return headers.end() == held ? "" : held->second;
  }

  bool headerHolds(const std::string& text) const {
    return std::any_of(headers.begin(), headers.end(),
      [&text](const auto& kv) { return std::string::npos != kv.second.find(text); });
  }

  bool holds(const std::string& text) const {
    return std::string::npos != url.find(text) || headerHolds(text);
  }

  // Its method and its whole URL.
  std::string line() const { return method + " " + origin + url; }
};

// A body read a chunk at a time, the empty one its end.
inline Value chunked(std::vector<std::string> parts) {
  auto left = std::make_shared<std::vector<std::string>>(std::move(parts));
  return Value(vs::Injector([left](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    if (left->empty()) return Value("");
    const std::string chunk = left->front();
    left->erase(left->begin());
    return Value(chunk);
  }));
}

inline Value answerOf(int status, const Value& data, const std::string& name, const std::string& value) {
  return fhResponse(status, data, textMap({{"content-type", "application/json"}, {name, value}}));
}

inline Value okReply() { return fhResponse(200, vmap({{"ok", Value(true)}}), textMap({{"content-type", "application/json"}})); }

inline Value emptyReply(int status) { return fhResponse(status, vmap(), textMap({{"content-type", "application/json"}})); }

// An answer that prices itself, from no origin.
inline Value pricedReply() { return answerOf(200, vmap(), "x-cost", "5"); }

inline Value movedTo(int status, const std::string& to) {
  return fhResponse(status, Value(), textMap({{"location", to}}));
}

class World {
public:
  std::vector<Arrival> arrivals;
  int refreshes = 0;
  // Where the API redirects a request for any other path of its own.
  std::string moved;
  // Whether an answer's body is a stream, as a file's is.
  bool streams = false;

  Value fetch() {
    return Value(vs::Injector([this](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
      return call(as_str((*args.as_list())[0]), (*args.as_list())[1]);
    }));
  }

  void reset() {
    arrivals.clear();
    refreshes = 0;
  }

  std::vector<Arrival> at(const std::string& where) const {
    std::vector<Arrival> out;
    for (const auto& one : arrivals) {
      if (where == one.at) out.push_back(one);
    }
    return out;
  }

  // Every canary a request to another origin must not carry, wherever it hides.
  std::string leaked(const Arrival& one) const {
    std::vector<std::string> canaries = {KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET};
    canaries.insert(canaries.end(), signatures_.begin(), signatures_.end());
    std::string found;
    for (const auto& canary : canaries) {
      if (one.holds(canary) || std::string::npos != one.body.find(canary)) found += canary + ", ";
    }
    for (const auto& name : CREDENTIAL_NAMES) {
      if (0 < one.headers.count(name)) found += name + ", ";
    }
    return found;
  }

private:
  std::vector<std::string> signatures_;
  bool spent_ = false;

  Value call(const std::string& url, const Value& def) {
    const Arrival sent = received(url, def);
    arrivals.push_back(sent);
    const std::string path = sent.url.substr(0, sent.url.find('?'));
    if ("api" != sent.at) return served(otherReply(path));
    if (!sent.header("x-hmac").empty()) signatures_.push_back(sent.header("x-hmac"));
    return served(apiReply(sent, path));
  }

  Value served(Value answer) const {
    if (streams) map_put(answer, "stream", chunked({"BYTES"}));
    return answer;
  }

  Value apiReply(const Arrival& sent, const std::string& path) {
    if ("/token" == path) {
      refreshes++;
      return fhResponse(200, textMap({{"access_token", REFRESHED}}), textMap({{"content-type", "application/json"}}));
    }
    // The token a client holds before its first call there is spent.
    if ("/guarded" == path) {
      const bool open = spent_ && sent.holds(REFRESHED);
      spent_ = true;
      return open ? okReply() : emptyReply(403);
    }
    if ("/up" == path) return movedTo(307, DECLARED + "/landed");
    if ("/up-other" == path) return movedTo(307, OTHERHOST + "/landed");
    if ("/away-back" == path) return movedTo(307, OTHERHOST + "/back");
    if ("/signed" == path) return movedTo(302, OTHERHOST + SIGNED);
    if ("/created" == path) return answerOf(201, textMap({{"id", "c1"}}), "location", OTHERHOST + SIGNED);
    return "/home" == path || "/ok" == path || moved.empty() ? okReply() : movedTo(307, moved);
  }

  static Value otherReply(const std::string& path) {
    if ("/denied" == path) return emptyReply(403);
    if ("/unauthorized" == path) return emptyReply(401);
    if ("/hop" == path) return movedTo(302, OTHERHOST + "/landed");
    if ("/hop-same" == path) return movedTo(302, "/landed");
    if ("/back" == path) return movedTo(307, API + "/home");
    return answerOf(200, textMap({{"id", "landed"}, {"title", "Landed"}}), "x-cost", "5");
  }

  static Arrival received(const std::string& url, const Value& def) {
    const size_t path = std::min(url.find_first_of("/?#", std::string("http://").size()), url.size());
    Arrival out;
    out.origin = url.substr(0, path);
    out.at = API == out.origin ? "api" : "other";
    out.method = as_str(getp(def, "method"), "GET");
    out.url = url.substr(path, url.find('#') - path);
    if (0 != out.url.compare(0, 1, "/")) out.url = "/" + out.url;
    const Value headers = getp(def, "headers");
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) {
        if (is_nullish(kv.second)) continue;
        const std::string text = util::headerText(kv.first, kv.second);
        const auto held = out.headers.emplace(lowerOf(kv.first), text);
        if (!held.second) held.first->second += ", " + text;
      }
    }
    out.body = bodyText(getp(def, "body"));
    return out;
  }

  static std::string bodyText(const Value& body) {
    if (!body.is_injector()) return as_str(body);
    std::string out;
    for (;;) {
      const std::string chunk = as_str(util::callValue(body, Value::undef()));
      if (chunk.empty()) return out;
      out += chunk;
    }
  }
};

// A wrapper over the client's transport, which hands `inner` what it will.
using Wrap = std::function<Value(const FetcherFn& inner, const CtxPtr&, const std::string& url, const Value& def)>;

// What a request came to: the transport's answer, or the error it ended in.
struct Answer {
  Value value;
  SdkErrorPtr err;

  int status() const { return value.is_map() ? Helpers::toInt(getp(value, "status")) : -1; }
};

inline Answer answered(const std::function<Value()>& ask) {
  try {
    return {ask(), nullptr};
  } catch (const SdkErrorPtr& err) {
    return {Value(), err};
  }
}

// What a case gives its client beside the world's API as its base.
struct Case {
  std::vector<FhFeature> features;
  FetcherFn transport;
  Wrap wrap;
  Value options;
  std::vector<Value> schemes;
};

// What the pipeline gives an API request before the transport.
inline Value apiHeaders() {
  return textMap({{"authorization", "Bearer " + BEARER}, {"x-api-key", KEY}, {"x-opt", OPT}, {"cookie", "origin-probe=" + COOKIE}});
}

struct Stack {
  std::shared_ptr<ProjectNameSDK> client;
  UtilityPtr utility;
  CtxPtr rootctx;

  // A client as the generated constructor leaves it: the options, the clean
  // registry, the check of a bare request in front of the transport, and the
  // features' wrappers over it, in the order given. Its schemes are the
  // case's, which this SDK need not declare.
  explicit Stack(World& world, const Case& how = {}) {
    const std::string cookie = "origin-probe=" + COOKIE;
    Value given = vmap({{"base", Value(API)}, {"headers", textMap({{"x-opt", OPT}, {"cookie", cookie}})},
                        {"auth", authOff()}, {"system", vmap({{"fetch", world.fetch()}})}});
    if (how.options.is_map()) {
      for (const auto& kv : *how.options.as_map()) map_put(given, kv.first, kv.second);
    }
    client = std::make_shared<ProjectNameSDK>(sdktest::atPath(given));
    client->features.clear();
    client->signer = nullptr;

    Value options = sdktest::atPath(given);
    sdktest::placeAt(options, util::optionPath("auth.active"), Value(true));
    sdktest::placeAt(options, util::optionPath(KEY_ID), Value(KEY));
    sdktest::placeAt(options, util::optionPath(KEY_SECRET), Value(HSECRET));

    const Value& own = sharedConfig();
    Value defaults = util::copied(Struct::clone(getp(own, "options")));
    sdktest::placeAt(defaults, util::optionPath("auth"), vmap({{"active", Value(true)}}), true);
    Value set = vmap({{"name", Value("origin")},
                      {"scheme", listOf(how.schemes.empty() ? std::vector<Value>{hmacScheme()} : how.schemes)}});

    utility = client->getUtility();
    const FetcherFn checked = util::bareGuard(how.transport ? how.transport : FetcherFn(util::fetcher));
    const std::shared_ptr<int> made = made_;
    utility->fetcher = [checked, made](CtxPtr ctx, const std::string& url, const Value& def) -> Value {
      if (!signature(def).empty()) ++*made;
      return checked(ctx, url, def);
    };
    CtxSpec cs;
    cs.client = client.get();
    cs.utility = utility;
    cs.config = with(with(own, "options", defaults), "sets", vlist({set}));
    cs.options = options;
    cs.shared = vmap();
    cs.cleancfg = client->getRootCtx()->cleancfg;
    rootctx = utility->makeContext(cs, nullptr);
    client->rootctx = rootctx;
    for (const auto& secret : {KEY, HSECRET, cookie}) util::cleanAdd(rootctx, Value(secret));

    for (const auto& one : how.features) {
      Value on = vmap({{"active", Value(true)}});
      if (one.options.is_map()) {
        for (const auto& kv : *one.options.as_map()) map_put(on, kv.first, kv.second);
      }
      one.f->init(rootctx, on);
      client->features.push_back(one.f);
    }
    if (const auto signer = client->signer) {
      client->signer = [signer, made](CtxPtr ctx, const std::string& url, const Value& def) -> Value {
        const Value out = signer(ctx, url, def);
        if (signature(out) != signature(def)) ++*made;
        return out;
      };
    }
    if (how.wrap) {
      const Wrap wrap = how.wrap;
      const FetcherFn inner = utility->fetcher;
      utility->fetcher = [wrap, inner](CtxPtr ctx, const std::string& url, const Value& def) -> Value {
        return wrap(inner, ctx, url, def);
      };
    }
  }

  CtxPtr ctx(const Value& point = Value()) const {
    CtxSpec cs;
    cs.point = point;
    return utility->makeContext(cs, rootctx);
  }

  // The context of a file's transfer, whose redirects alone the SDK follows
  // itself: any other request's are the supplied fetch's own.
  CtxPtr filed(const Value& point = Value()) const {
    CtxSpec cs;
    cs.point = point;
    cs.ctrlMap = vmap({{"transfer", reading()}});
    return utility->makeContext(cs, rootctx);
  }

  // An API request, as the pipeline hands one to the transport.
  Answer get(const CtxPtr& on, const std::string& url) const {
    return answered([&] {
      return utility->fetcher(on, url, vmap({{"method", Value("GET")}, {"headers", apiHeaders()}}));
    });
  }

  Answer bare(const CtxPtr& on, const std::string& url, const Value& given) const {
    return answered([&] { return util::bareRequest(on, url, given); });
  }

  // What the client masks in every call.
  std::vector<std::string> kept() const { return util::cleanStrings(util::cleanValues(rootctx->cleancfg)); }

  // The signatures made so far: on the requests handed to the check, and on hops.
  int signatures() const { return *made_; }

  static Value reading() { return textMap({{"slot", "body"}, {"direction", "read"}}); }

private:
  std::shared_ptr<int> made_ = std::make_shared<int>(0);

  static std::string signature(const Value& def) { return util::headerValue(getp(def, "headers"), "x-hmac"); }
};

inline FhFeature feature(const std::string& name, const Value& options = Value()) {
  return fhF(makeFeature(name), options);
}

// The signer, where this SDK holds one, and what is given beside it.
inline std::vector<FhFeature> signing(std::vector<FhFeature> more = {}) {
  if (fhHasFeature("hmac")) more.insert(more.begin(), feature("hmac"));
  return more;
}

// The secrets feature, whose chain reads the signing key off the options,
// exchanging its refresh token on these statuses.
inline FhFeature refreshing(std::initializer_list<int> statuses) {
  Value on = vlist();
  for (int status : statuses) on.as_list()->push_back(Value(status));
  return feature("secrets", vmap({{"exchange", vmap({
    {"active", Value(true)}, {"url", Value(API + "/token")}, {"statuses", on}, {"refresh", Value(REFRESH)},
  })}}));
}

inline Value serversOf(const std::vector<Value>& declared) { return vmap({{"servers", listOf(declared)}}); }

inline Value serverAt(const std::string& url) { return textMap({{"url", url}}); }

// A point that declares a server on an origin of its own.
inline Value declaring(const std::string& server) { return serversOf({serverAt(server + "/api/2.0")}); }

} // namespace fh
} // namespace sdk

#endif // SDK_TEST_ORIGIN_HPP
