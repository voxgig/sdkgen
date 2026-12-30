// Behavioural tests for the hmac feature - the cpp port of
// tm/ts/test/feature/hmac/Hmac.test.ts. The client is in test mode unless a
// case says otherwise, and its system.fetch records what it is sent.
//
// This file lives in the test/feature/ container on purpose: `target add`
// trims it, with the feature source, for a project whose model does not
// select `hmac`.

#include "../../harness.hpp"

#include "../../../feature/hmac.hpp"

#include <cstdio>
#include <memory>
#include <string>
#include <vector>

using namespace sdk;
using namespace sdk::fh;

static int CASES = 0;
#define RUN(fn)  \
  do {           \
    CASES++;     \
    T_RUN(fn);   \
  } while (0)

// The vendor's published example request, and the same request as a POST.
static const std::string APIKEY = "api_0c169931aa624727a6d7202ab1e9d320";
static const std::string SECRET = "6bf6b48e1794489598bbef89aab69948";
static const std::string NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67";
static const double NOW = 1664932648.0;
static const std::string BASE = "https://api.payconex.net";
static const std::string PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1";
static const std::string GET_HEADER = "Hmac id=\"" + APIKEY + "\", nonce=\"" + NONCE +
  "\", timestamp=\"1664932648\", "
  "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\"";
static const std::string POSTED_BODY = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}";
static const std::string POSTED_HEADER = "Hmac id=\"" + APIKEY + "\", nonce=\"" + NONCE +
  "\", timestamp=\"1664932648\", "
  "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\"";

// The vendor's format as the generator compiles it.
static const char* VENDOR_FORMAT =
  "{\"header\":\"authorization\","
  "\"value\":[\"Hmac id=\\\"\",\"id\",\"\\\", nonce=\\\"\",\"nonce\",\"\\\", timestamp=\\\"\","
  "\"timestamp\",\"\\\", response=\\\"\",\"signature\",\"\\\"\"],"
  "\"sign\":[\"\",\"method\",\" \",\"path\",\"\\n\",\"nonce\",\"\\n\",\"timestamp\",\"\\n\\n\","
  "\"bodyhash\",\"\"],"
  "\"digest\":\"sha256\",\"decode\":\"utf8\",\"output\":\"hex\","
  "\"body\":{\"digest\":\"sha256\",\"output\":\"hex\"},"
  "\"nonce\":{\"bytes\":32,\"output\":\"hex\"},\"time\":\"unix\",\"path\":\"path\"}";

static Value scheme() {
  Value schemes = getp(sharedConfig(), "schemes");
  if (!schemes.is_list()) return Value::undef();
  for (const auto& s : *schemes.as_list()) {
    if ("hmac" == as_str(getp(s, "kind"))) return s;
  }
  return Value::undef();
}

// The harness has no skip of its own, so a skip is a printed reason.
static bool skipped(const std::string& why) {
  if (why.empty()) return false;
  std::printf("SKIP hmac: %s\n", why.c_str());
  return true;
}

static std::string noScheme() {
  return scheme().is_undef() ? "this SDK's API declares no hmac scheme" : "";
}

// Equal as data: a map's keys in any order, a list's items in its own.
static bool deepSame(const Value& a, const Value& b) {
  if (a.is_map() && b.is_map()) {
    if (a.as_map()->size() != b.as_map()->size()) return false;
    for (const auto& kv : *a.as_map()) {
      if (!deepSame(kv.second, getp(b, kv.first))) return false;
    }
    return true;
  }
  if (a.is_list() && b.is_list()) {
    const auto& al = *a.as_list();
    const auto& bl = *b.as_list();
    if (al.size() != bl.size()) return false;
    for (size_t i = 0; i < al.size(); i++) {
      if (!deepSame(al[i], bl[i])) return false;
    }
    return true;
  }
  return vs::jsonify(a, 0) == vs::jsonify(b, 0);
}

static std::string noVendor() {
  if (!noScheme().empty()) return noScheme();
  return deepSame(vs::parse_json(VENDOR_FORMAT), getp(scheme(), "hmac")) ? ""
    : "this SDK's hmac scheme does not sign as the vendor example does";
}

static std::string without(const std::string& name) {
  return getp(getp(sharedConfig(), "feature"), name).is_map() ? ""
    : "this SDK was generated without the " + name + " feature";
}

static std::string either(const std::string& a, const std::string& b) {
  return a.empty() ? b : a;
}

static std::string header() {
  return as_str(getp(getp(scheme(), "hmac"), "header"));
}

// ---- the recording transport ----------------------------------------------

struct Wire {
  std::vector<Value> sent;  // the fetchdefs, as sent
  std::vector<int> statuses = {200};

  Value fetch(const Value& fetchdef) {
    sent.push_back(Struct::clone(fetchdef));
    size_t n = sent.size();
    int status = statuses[(n < statuses.size() ? n : statuses.size()) - 1];
    return fhResponse(status, vmap({{"id", Value(std::string("i1"))}}),
                      vmap({{"content-type", Value(std::string("application/json"))}}));
  }

  std::string sentHeader(size_t i, const std::string& name) const {
    if (i >= sent.size()) return "";
    return as_str(getp(getp(sent[i], "headers"), name));
  }

  bool hasHeader(size_t i, const std::string& name) const {
    return i < sent.size() && getp(getp(sent[i], "headers"), name).is_string();
  }
};

static Value wireFetch(std::shared_ptr<Wire> w) {
  vs::Injector fn = [w](vs::Injection&, const Value& args, const std::string&,
                        const Value&) -> Value {
    return w->fetch(vs::getelem(args, Value(int64_t(1))));
  };
  return Value(fn);
}

struct Over {
  Value feature = vmap({{"hmac", vmap({{"active", Value(true)}})}});
  std::vector<int> statuses = {200};
  Value seam = vmap({{"now", Value(NOW)}, {"nonce", Value(NONCE)}});
  bool live = false;
  std::string id = APIKEY;
  std::string secret = SECRET;
};

// The options of a client signing with the hmac scheme's id and secret.
static Value signer(bool test, const std::string& id, const std::string& secret, const std::string& base) {
  Value opts = sdktest::credential(id.c_str(), secret.c_str(), scheme());
  sdktest::placeAt(opts, "test", vmap({{"active", Value(test)}}));
  sdktest::placeAt(opts, "base", Value(base));
  sdktest::placeAt(opts, "path", vmap({{"prefix", Value(std::string(""))}, {"suffix", Value(std::string(""))}}));
  sdktest::placeAt(opts, "allow", vmap({{"op", vlist({Value(std::string("direct")), Value(std::string("graphql"))})}}));
  sdktest::placeAt(opts, "auth", vmap({{"scheme", Value(as_str(getp(scheme(), "name")))}}));
  return opts;
}

// Test mode answers from the mock unless the test feature is switched off,
// as these clients' own transport must answer.
static Value unmocked(const Value& feature) {
  if (!getp(getp(sharedConfig(), "feature"), "test").is_map()) return feature;
  Value off = vmap({{"active", Value(false)}});
  if (feature.is_list()) {
    Value items = Struct::clone(feature);
    map_put(off, "name", Value(std::string("test")));
    items.as_list()->push_back(off);
    return items;
  }
  if (!feature.is_map()) return feature;
  Value out = vmap({{"test", off}});
  for (const auto& kv : *feature.as_map()) map_put(out, kv.first, kv.second);
  return out;
}

// A client of the hmac scheme whose transport records what it is sent and
// answers with the statuses given.
static std::shared_ptr<ProjectNameSDK> client(const Over& o, std::shared_ptr<Wire> w) {
  w->statuses = o.statuses;
  Value system = vmap();
  if (o.seam.is_map()) {
    for (const auto& kv : *o.seam.as_map()) map_put(system, kv.first, kv.second);
  }
  map_put(system, "fetch", wireFetch(w));
  Value opts = signer(!o.live, o.id, o.secret, BASE);
  map_put(opts, "system", system);
  map_put(opts, "feature", unmocked(o.feature));
  return std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
}

static Value direct(std::shared_ptr<ProjectNameSDK> sdk, const std::string& method,
                    const std::string& body = "", const Value& headers = Value::undef()) {
  Value args = vmap({{"method", Value(method)}, {"path", Value(PATH)}});
  if (!body.empty()) map_put(args, "body", Value(body));
  if (headers.is_map()) map_put(args, "headers", headers);
  return sdk->direct(args);
}

static bool okOf(const Value& res) { return is_true(getp(res, "ok")); }
static std::string errOf(const Value& res) { return as_str(getp(getp(res, "err"), "message")); }
static bool contains(const std::string& hay, const std::string& needle) {
  return std::string::npos != hay.find(needle);
}

static std::shared_ptr<HmacFeature> feature(std::shared_ptr<ProjectNameSDK> sdk) {
  for (const auto& f : sdk->features) {
    if (f && "hmac" == f->getName()) return std::dynamic_pointer_cast<HmacFeature>(f);
  }
  return nullptr;
}

static int signedOf(std::shared_ptr<ProjectNameSDK> sdk) {
  auto f = feature(sdk);
  return f ? f->signedCount.load() : -1;
}

static int refusedOf(std::shared_ptr<ProjectNameSDK> sdk) {
  auto f = feature(sdk);
  return f ? f->refusedCount.load() : -1;
}

static Value retry() {
  return vmap({{"active", Value(true)}, {"delay", vmap({{"min", Value(1)}, {"max", Value(1)}})},
               {"jitter", Value(false)}});
}

static Value named(const std::string& name, Value opts) {
  map_put(opts, "name", Value(name));
  return opts;
}

// The client signing with the format given in place of its API's.
static void signingAs(std::shared_ptr<ProjectNameSDK> sdk, const Value& format) {
  Value held = HmacFeature::signingFormat(sdk->getRootCtx());
  for (const auto& kv : *format.as_map()) map_put(held, kv.first, kv.second);
}

// A field of the vendor's header value.
static std::string fieldOf(const std::string& value, const std::string& name) {
  size_t at = value.find(name + "=\"");
  if (std::string::npos == at) return "";
  at += name.size() + 2;
  return value.substr(at, value.find('"', at) - at);
}

static std::string hexMac(const std::string& key, const std::string& data) {
  return hmaccrypto::hex(hmaccrypto::tobytes(HmacFeature::hmac(key, data)));
}

// Whether the vendor's format, keyed by the secret given, signs a request of
// that body as the value says.
static bool verify(const std::string& method, const std::string& path, const std::string& value,
                   const std::string& secret, const std::string& body = "") {
  std::string bodyhash = hmaccrypto::hex(hmaccrypto::sha256(hmaccrypto::tobytes(body)));
  std::string signing = method + " " + path + "\n" + fieldOf(value, "nonce") + "\n" +
    fieldOf(value, "timestamp") + "\n\n" + bodyhash;
  return !fieldOf(value, "nonce").empty() && fieldOf(value, "response") == hexMac(secret, signing);
}

static bool isContentType(const std::string& name) {
  std::string lower;
  for (char c : name) lower += ascii::lower(c);
  return "content-type" == lower;
}

// ---- the cases --------------------------------------------------------------

static void t_get_signed_as_vendor() {
  if (skipped(noVendor())) return;
  auto w = std::make_shared<Wire>();
  auto sdk = client(Over(), w);
  ASSERT_TRUE(okOf(direct(sdk, "GET")), "get: the request completes");
  ASSERT_EQ(w->sentHeader(0, "authorization"), GET_HEADER, "get: the vendor's signature");
  ASSERT_EQ(signedOf(sdk), 1, "get: signed once");
  ASSERT_EQ(refusedOf(sdk), 0, "get: refused none");
}

static void t_post_hashes_body() {
  if (skipped(noVendor())) return;
  auto w = std::make_shared<Wire>();
  auto sdk = client(Over(), w);
  ASSERT_TRUE(okOf(direct(sdk, "POST", POSTED_BODY)), "post: the request completes");
  ASSERT_EQ(as_str(getp(w->sent[0], "body")), POSTED_BODY, "post: the body as sent");
  ASSERT_EQ(w->sentHeader(0, "authorization"), POSTED_HEADER, "post: the body's signature");

  const std::pair<Value, std::string> bodies[] = {
    {Value(int64_t(42)), "42"}, {Value(2.5), "2.5"}, {Value(true), "true"}, {Value(false), "false"}};
  for (const auto& [body, text] : bodies) {
    auto wire = std::make_shared<Wire>();
    ASSERT_TRUE(okOf(client(Over(), wire)->direct(vmap({
      {"method", Value(std::string("POST"))}, {"path", Value(PATH)}, {"body", body}}))),
      "post: " + text + " completes");
    ASSERT_EQ(as_str(getp(wire->sent[0], "body")), text, "post: " + text + " as sent");
    ASSERT_TRUE(verify("POST", PATH, wire->sentHeader(0, "authorization"), SECRET, text),
      "post: the signature of " + text);
  }
}

static void t_untyped_body_signed_as_sent() {
  if (skipped(noScheme())) return;
  auto w = std::make_shared<Wire>();
  auto sdk = client(Over(), w);
  Value format = vs::parse_json(VENDOR_FORMAT);
  Value sign = vlist();
  for (const char* part : {"", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n",
                           "timestamp", ""}) {
    sign.as_list()->push_back(Value(std::string(part)));
  }
  map_put(format, "sign", sign);
  signingAs(sdk, format);
  // The request reaches the signer untyped, whatever this SDK's default headers say.
  auto util = sdk->getRootCtx()->utility;
  auto signing = util->fetcher;
  util->fetcher = [signing](CtxPtr ctx, const std::string& url, const Value& def) -> Value {
    Value untyped = vmap();
    for (const auto& kv : *def.as_map()) map_put(untyped, kv.first, kv.second);
    Value headers = vmap();
    Value given = getp(def, "headers");
    if (given.is_map()) {
      for (const auto& kv : *given.as_map()) {
        if (!isContentType(kv.first)) map_put(headers, kv.first, kv.second);
      }
    }
    map_put(untyped, "headers", headers);
    return signing(ctx, url, untyped);
  };
  ASSERT_TRUE(okOf(direct(sdk, "POST", POSTED_BODY)), "type: the request completes");
  // No transport here adds a type of its own, so none is signed or sent.
  ASSERT_FALSE(w->hasHeader(0, "content-type"), "type: sent untyped");
  std::string signedText = "POST " + PATH + "\n\n" + NONCE + "\n" +
    std::to_string(static_cast<long long>(NOW));
  ASSERT_EQ(fieldOf(w->sentHeader(0, "authorization"), "response"), hexMac(SECRET, signedText),
            "type: the type sent is the type signed");
}

static void t_hex_key_signs_as_its_bytes() {
  if (skipped(noScheme())) return;
  std::vector<std::string> headers;
  for (const auto& pair : std::vector<std::pair<std::string, std::string>>{
           {"Jefe", "utf8"}, {"4a656665", "hex"}}) {
    Over o;
    o.secret = pair.first;
    auto w = std::make_shared<Wire>();
    auto sdk = client(o, w);
    Value format = vs::parse_json(VENDOR_FORMAT);
    map_put(format, "decode", Value(pair.second));
    signingAs(sdk, format);
    ASSERT_TRUE(okOf(direct(sdk, "GET")), "hex: the request completes, " + pair.second);
    ASSERT_EQ(signedOf(sdk), 1, "hex: signed once, " + pair.second);
    ASSERT_EQ(refusedOf(sdk), 0, "hex: refused none, " + pair.second);
    headers.push_back(w->sentHeader(0, "authorization"));
    ASSERT_TRUE(verify("GET", PATH, headers.back(), "Jefe"), "hex: verifies keyed by Jefe");
  }
  ASSERT_EQ(headers[0], headers[1], "hex: the same signature");
}

// SHA-512 is not carried: the client refuses a scheme that needs it instead.
static void t_rfc4231_case_2() {
  std::string mac = HmacFeature::hmac("Jefe", "what do ya want for nothing?");
  ASSERT_EQ(hmaccrypto::hex(hmaccrypto::tobytes(mac)),
            std::string("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"),
            "rfc 4231: case 2");
}

static void t_uncarried_digest_refused() {
  Value s = vmap({{"name", Value(std::string("hmac"))},
                  {"hmac", vmap({{"digest", Value(std::string("sha256"))},
                                 {"body", vmap({{"digest", Value(std::string("sha512"))}})}})}});
  ASSERT_EQ(util::uncarriedDigest(s), std::string("sha512"), "digest: sha512 is not carried");
  std::string why = util::digestRefusal("SDK", "hmac", "sha512");
  ASSERT_TRUE(contains(why, "'hmac' signs with sha512"), why);
  map_put(getp(s, "hmac"), "body", vmap({{"digest", Value(std::string("sha256"))}}));
  ASSERT_EQ(util::uncarriedDigest(s), std::string(""), "digest: sha256 is carried");
}

static void t_retry_signed_afresh() {
  if (skipped(either(noScheme(), without("retry")))) return;
  Value hmacOn = vmap({{"active", Value(true)}});
  std::vector<Value> features = {
    vlist({named("hmac", Struct::clone(hmacOn)), named("retry", retry())}),
    vlist({named("retry", retry()), named("hmac", Struct::clone(hmacOn))}),
    vmap({{"hmac", Struct::clone(hmacOn)}, {"retry", retry()}}),
  };
  for (const auto& feature : features) {
    Over o;
    o.feature = feature;
    o.statuses = {503, 200};
    o.seam = vmap({{"now", Value(NOW)}});
    auto w = std::make_shared<Wire>();
    auto sdk = client(o, w);
    ASSERT_TRUE(okOf(direct(sdk, "GET")), "retry: the request completes");
    ASSERT_EQ(w->sent.size(), size_t(2), "retry: two attempts");
    ASSERT_TRUE(w->sentHeader(0, header()) != w->sentHeader(1, header()),
                "retry: one signature per attempt");
    ASSERT_EQ(signedOf(sdk), 2, "retry: signed twice");
  }
}

// This SDK ships no transport for a listener to answer, so the supplied fetch
// answers for both origins, home and away, and a read transfer is the request
// whose redirects the SDK follows itself.
static void t_redirect_left_never_signed_again() {
  if (skipped(noScheme())) return;
  const std::string home = "http://127.0.0.1:8401";
  const std::string away = "http://127.0.0.1:8402";
  auto seen = std::make_shared<std::vector<std::pair<std::string, Value>>>();
  vs::Injector fetch = [seen, home, away](vs::Injection&, const Value& args, const std::string&,
                                          const Value&) -> Value {
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    seen->push_back({url, Struct::clone(getp(vs::getelem(args, Value(int64_t(1))), "headers"))});
    std::string to = home + "/first" == url ? away + "/second"
      : away + "/second" == url ? std::string("/third")
      : away + "/third" == url ? home + "/fourth" : std::string();
    if (to.empty()) {
      return fhResponse(200, vmap({{"id", Value(std::string("i1"))}}),
                        vmap({{"content-type", Value(std::string("application/json"))}}));
    }
    return fhResponse(307, Value::undef(), vmap({{"location", Value(to)}}));
  };
  Value opts = signer(false, APIKEY, SECRET, home);
  map_put(opts, "system", vmap({{"fetch", Value(fetch)}}));
  map_put(opts, "feature", vmap({{"hmac", vmap({{"active", Value(true)}})}}));
  auto sdk = std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
  signingAs(sdk, vs::parse_json(VENDOR_FORMAT));
  Value res = sdk->direct(vmap({
    {"method", Value(std::string("GET"))},
    {"path", Value(std::string("/first"))},
    {"ctrl", vmap({{"transfer", vmap({{"direction", Value(std::string("read"))}})}})}}));
  ASSERT_TRUE(okOf(res), "chain: the request completes " + errOf(res));
  const std::vector<std::string> asked = {
    home + "/first", away + "/second", away + "/third", home + "/fourth"};
  ASSERT_EQ(seen->size(), asked.size(), "chain: four requests");
  for (size_t i = 0; i < seen->size() && i < asked.size(); i++) {
    const std::string& url = (*seen)[i].first;
    ASSERT_EQ(url, asked[i], "chain: each request in order");
    std::string signature;
    bool sent = false;
    Value headers = (*seen)[i].second;
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) {
        std::string name;
        for (char c : kv.first) name += ascii::lower(c);
        if ("authorization" == name) {
          sent = true;
          signature = as_str(kv.second);
        }
      }
    }
    if (0 == i) {
      ASSERT_TRUE(verify("GET", "/first", signature, SECRET), "chain: the first request verifies");
    } else {
      ASSERT_FALSE(sent, "chain: " + url + " carries no signature");
    }
  }
  ASSERT_EQ(signedOf(sdk), 1, "chain: signed once");
  ASSERT_EQ(refusedOf(sdk), 0, "chain: refused none");
}

static void t_cache_never_signed() {
  if (skipped(either(noScheme(), without("cache")))) return;
  Over o;
  o.feature = vmap({
    {"cache", vmap({{"active", Value(true)}, {"ttl", Value(10000)}})},
    {"hmac", vmap({{"active", Value(true)}})}});
  auto w = std::make_shared<Wire>();
  auto sdk = client(o, w);
  direct(sdk, "GET");
  direct(sdk, "GET");
  ASSERT_EQ(w->sent.size(), size_t(1), "cache: one request sent");
  ASSERT_EQ(signedOf(sdk), 1, "cache: signed once");
}

// A body the transport reads while sending reaches the signer as a reader,
// as a file source's does; neither it nor multipart is hashed.
static void t_multipart_refused() {
  if (skipped(noScheme())) return;
  Value h = getp(scheme(), "hmac");
  if (!contains(vs::jsonify(getp(h, "sign"), 0) + vs::jsonify(getp(h, "value"), 0),
                "\"bodyhash\"")) {
    std::printf("SKIP hmac: this SDK's hmac scheme does not hash the body\n");
    return;
  }
  auto w = std::make_shared<Wire>();
  auto sdk = client(Over(), w);
  Value res = direct(sdk, "POST", "--x--",
                     vmap({{"content-type", Value(std::string("multipart/form-data; boundary=x"))}}));
  ASSERT_FALSE(okOf(res), "multipart: refused");
  ASSERT_TRUE(contains(errOf(res), "a multipart body"), errOf(res));
  ASSERT_EQ(w->sent.size(), size_t(0), "multipart: nothing sent");
  ASSERT_EQ(signedOf(sdk), 0, "multipart: signed none");
  ASSERT_EQ(refusedOf(sdk), 1, "multipart: refused once");

  auto util = sdk->getRootCtx()->utility;
  auto signing = util->fetcher;
  auto read = std::make_shared<int>(0);
  util->fetcher = [signing, read](CtxPtr ctx, const std::string& url, const Value& def) -> Value {
    Value streamed = vmap();
    for (const auto& kv : *def.as_map()) map_put(streamed, kv.first, kv.second);
    vs::Injector reader = [read](vs::Injection&, const Value&, const std::string&,
                                 const Value&) -> Value {
      ++*read;
      return Value(std::string(POSTED_BODY));
    };
    map_put(streamed, "body", Value(reader));
    return signing(ctx, url, streamed);
  };
  res = direct(sdk, "POST", POSTED_BODY);
  ASSERT_FALSE(okOf(res), "stream: refused");
  ASSERT_TRUE(contains(errOf(res), "a stream body"), errOf(res));
  ASSERT_EQ(*read, 0, "stream: never read");
  ASSERT_EQ(w->sent.size(), size_t(0), "stream: nothing sent");
  ASSERT_EQ(signedOf(sdk), 0, "stream: signed none");
  ASSERT_EQ(refusedOf(sdk), 2, "stream: refused once more");
}

static void t_seam_in_test_mode_only() {
  if (skipped(noScheme())) return;
  auto w1 = std::make_shared<Wire>();
  auto w2 = std::make_shared<Wire>();
  auto w3 = std::make_shared<Wire>();
  direct(client(Over(), w1), "GET");
  direct(client(Over(), w2), "GET");
  ASSERT_EQ(w1->sentHeader(0, header()), w2->sentHeader(0, header()),
            "seam: the same signature twice in test mode");

  Over o;
  o.live = true;
  direct(client(o, w3), "GET");
  std::string live = w3->sentHeader(0, header());
  ASSERT_TRUE(!live.empty() && live != w1->sentHeader(0, header()), "seam: live signs afresh");
  ASSERT_TRUE(!live.empty() && !contains(live, NONCE), "seam: live ignores the nonce option");
}

static void t_test_client_unsigned() {
  if (skipped(noScheme())) return;
  Over o;
  o.id = "";
  o.secret = "";
  auto w = std::make_shared<Wire>();
  auto sdk = client(o, w);
  ASSERT_TRUE(okOf(direct(sdk, "GET")), "unsigned: the request completes");
  ASSERT_FALSE(w->hasHeader(0, header()), "unsigned: no signature");
  ASSERT_EQ(signedOf(sdk), 0, "unsigned: signed none");
  ASSERT_EQ(refusedOf(sdk), 0, "unsigned: refused none");
}

// Whether the project requires the credential of the set the scheme is sent alone in.
static bool required() {
  std::string name = as_str(getp(scheme(), "name"));
  Value sets = getp(sharedConfig(), "sets");
  if (!sets.is_list()) return false;
  for (const Value& set : *sets.as_list()) {
    Value held = getp(set, "scheme");
    if (!held.is_list() || 1 != held.as_list()->size() ||
        name != as_str(getp((*held.as_list())[0], "name"))) {
      continue;
    }
    Value ids = getp(set, "credential");
    return ids.is_list() && !ids.as_list()->empty();
  }
  return false;
}

// Switched off by name: an empty map keeps a model default that turns it on.
// Where the project requires the credential the client is refused; else it
// sends the request unsigned, and the refusal names the feature.
static void t_live_without_feature_refused_only_where_required() {
  if (skipped(noScheme())) return;
  Over o;
  o.live = true;
  o.feature = vmap({{"hmac", vmap({{"active", Value(false)}})}});
  if (required()) {
    std::string msg;
    try {
      client(o, std::make_shared<Wire>());
    } catch (const SdkErrorPtr& e) {
      msg = e->msg;
    }
    ASSERT_TRUE(!msg.empty(), "inactive: refused at construction");
    ASSERT_TRUE(contains(msg, "signs every request"), msg.empty() ? "(no error)" : msg);
    return;
  }
  o.statuses = {401};
  auto w = std::make_shared<Wire>();
  auto sdk = client(o, w);
  UtilityPtr utility = sdk->getUtility();
  CtxSpec cs;
  cs.setOpname("list");
  cs.point = vmap({{"parts", vlist()}, {"args", vmap({{"params", vlist()}})}, {"params", vlist()},
                   {"alias", vmap()}, {"transform", vmap()}});
  CtxPtr ctx = utility->makeContext(cs, sdk->getRootCtx());
  utility->makeSpec(ctx);
  utility->makeRequest(ctx);
  utility->makeResponse(ctx);
  ASSERT_EQ(w->sent.size(), size_t(1), "inactive: one request sent");
  ASSERT_FALSE(w->hasHeader(0, header()), "inactive: the request went unsigned");
  ASSERT_EQ(ctx->result ? ctx->result->status : 0, 401, "inactive: the request answered 401");
  std::string said = ctx->result && ctx->result->err ? ctx->result->err->getMessage() : "";
  const std::string ending = ": the hmac feature is not active";
  ASSERT_TRUE(said.size() >= ending.size() &&
              0 == said.compare(said.size() - ending.size(), ending.size(), ending), said);
  std::printf("hmac: a client without the feature constructed and its 401 named the feature\n");
}

static void t_nothing_reaches_a_diagnostic() {
  if (skipped(noScheme())) return;
  const std::string canary[2] = {"CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4"};
  Over o;
  o.id = canary[0];
  o.secret = canary[1];
  o.statuses = {200, 401, 200, 401};
  auto w = std::make_shared<Wire>();
  auto sdk = client(o, w);
  Value results = vlist();
  const std::string bodies[4] = {"", POSTED_BODY, "", POSTED_BODY};
  for (const auto& body : bodies) {
    results.as_list()->push_back(direct(sdk, body.empty() ? "GET" : "POST", body));
  }
  ASSERT_EQ(w->sent.size(), size_t(4), "sweep: every call sent");
  std::string swept = vs::jsonify(results, 0);
  for (const auto& c : canary) {
    ASSERT_FALSE(contains(swept, c), c);
    ASSERT_FALSE(contains(swept, util::cleanBase64(c)), util::cleanBase64(c));
  }
  for (size_t i = 0; i < w->sent.size(); i++) {
    std::string sig = w->sentHeader(i, header());
    ASSERT_TRUE(!sig.empty(), "sweep: every call signed");
    ASSERT_TRUE(sig.empty() || !contains(swept, sig), "sweep: a signature was emitted");
  }
}

int main() {
  RUN(t_get_signed_as_vendor);
  RUN(t_post_hashes_body);
  RUN(t_untyped_body_signed_as_sent);
  RUN(t_hex_key_signs_as_its_bytes);
  RUN(t_rfc4231_case_2);
  RUN(t_uncarried_digest_refused);
  RUN(t_retry_signed_afresh);
  RUN(t_redirect_left_never_signed_again);
  RUN(t_cache_never_signed);
  RUN(t_multipart_refused);
  RUN(t_seam_in_test_mode_only);
  RUN(t_test_client_unsigned);
  RUN(t_live_without_feature_refused_only_where_required);
  RUN(t_nothing_reaches_a_diagnostic);

  // The generator's lane reads this line: a suite that RAN fewer cases than
  // it declares was trimmed, not passed.
  std::printf("hmac: ran %d case(s)\n", CASES);
  return sdktest::summary("hmac");
}
