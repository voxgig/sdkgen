// ProjectName SDK — behavioural tests for the secrets feature (vendored
// @voxgig/sekreto): the cpp port of tm/ts/test/feature/secrets/
// Secrets.test.ts, in the shape of tm/js/test/feature/secrets/Secrets.test.js
// and c's tests/feature/secrets/secrets_test.c.
//
// The contract under test: the credential's OPTION keeps its exact old meaning
// and always wins, because the feature places it FIRST in the provider chain
// (a `memory` store named `options`) - explicit-beats-lookup falls out of
// sekreto's first-hit rule rather than from special-case logic. With the
// feature inactive nothing changes at all. With it active and the option
// unset, the chain (a memory store, a custom provider, a vault) supplies the
// credential instead.
//
// This file lives in the test/feature/ container on purpose: `target add`
// trims it, along with the feature header and the vendored library, for a
// project whose model does not select `secrets`; the Makefile compiles it
// only when the feature is wired in (feature/secrets/kinds.cpp exists).
//
// THE CLIENT IS LIVE AND THE TRANSPORT IS THE THING COUNTED. Every wire
// assertion here runs against a real ProjectNameSDK whose
// `options.system.fetch` is the recorder below - never testSDK(), whose test
// feature REPLACES the fetcher with its own in-memory mock and would leave a
// system.fetch counter at zero for a healthy SDK carrying no secrets feature
// at all. An assertion that cannot fail pins no rule, so each fail-closed
// case carries a CONTROL leg: the same construction with a WORKING provider
// must reach the same recorder exactly once, carrying the credential. Only
// then does a zero from the broken provider mean REFUSED rather than
// UNWIRED. And the refusal is matched on the PROVIDER'S OWN message, so an
// unrelated failure (a blocked op, a missing route) cannot stand in for
// fail-closed.
//
// Both raw paths (direct, graphql) are driven, because they run no feature
// hooks at all and are guarded ONLY by the transport wrapper. The entity
// pipeline is driven through the feature harness (test/harness.hpp fhMake -
// the same miniature pipeline every other cpp feature test uses, since a
// template cannot name an entity), whose recorder is the Fetcher the wrapper
// wraps; that is also the direct-construction vehicle cpp has instead of
// `extend`.
//
// NO ENVIRONMENT VARIABLES, NO NETWORK: the ts/go suites' `env` chains
// become `memory` chains and `custom` providers here, and the provider that
// ERRORS is a `dotenv` pointed at a directory (readfile answers EISDIR, which
// sekreto reports as a FAILURE, never a MISS). The rule under test - the
// chain answers when the option does not, and a store that cannot answer
// fails the op - is identical either way.

#include "../../harness.hpp"

#include "../../../feature/secrets.hpp"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#if !defined(_WIN32)
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

using namespace sdk;
using namespace sdk::fh;

static int CASES = 0;
#define RUN(fn)  \
  do {           \
    CASES++;     \
    T_RUN(fn);   \
  } while (0)

// Where the API's scheme signs, each client is pinned to one placing a key.
// opts are at this SDK's model paths.
static Value keyedOr(const Value& opts) {
  Value pinned = sdktest::keyed(opts, sdktest::PLACING);
  return pinned.is_undef() ? opts : pinned;
}

// The scheme these clients use, the option it reads its credential from, and
// the name a memory provider holds it under.
static const Value& scScheme() {
  static const Value scheme = [] {
    Value opts = sdktest::keyed(vmap(), sdktest::PLACING);
    return opts.is_undef() ? Value::undef() : sdktest::schemeOf(opts);
  }();
  return scheme;
}

static const std::string& credId() {
  static const std::string id = [] {
    std::vector<std::string> ids = sdktest::slotIds(scScheme());
    return ids.empty() ? std::string("apikey") : ids[0];
  }();
  return id;
}

static const std::string& credEnv() {
  static const std::string env = [] {
    std::string out;
    for (char c : credId()) out += '.' == c ? '_' : ascii::upper(c);
    return out;
  }();
  return env;
}

// The credential at its options, for the scheme these clients use.
static Value cred(const char* value, const char* second = nullptr) {
  return sdktest::credential(value, second, scScheme());
}

// Client options: the credential at the options its scheme binds, and the rest.
static Value withCred(Value given, const Value& rest) {
  if (rest.is_map()) {
    for (const auto& kv : *rest.as_map()) sdktest::placeAt(given, kv.first, kv.second);
  }
  return given;
}

// Where the credential travels, as the scheme says prepareAuth places it,
// and under the DEFAULT client's auth.name, a header's lower-cased. Read from
// a default client because a test's auth switched off leaves no name to read.
static const std::string& credIn() {
  static const std::string in = [] {
    std::string at = as_str(getp(getp(scScheme(), "auth"), "in"));
    return "query" == at || "cookie" == at ? at : std::string("header");
  }();
  return in;
}

static const std::string& credName() {
  static const std::string name = [] {
    std::string n = as_str(Struct::getpath(sdktest::atHome(ProjectNameSDK::testSDK(
        Value::undef(), keyedOr(sdktest::atPath(vmap())))->options()), {"auth", "name"}));
    if (n.empty()) return std::string("authorization");
    if ("header" == credIn()) {
      for (auto& c : n) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
    }
    return n;
  }();
  return name;
}

// The credential a request carries where the scheme places it, or undef.
static Value placed(const std::string& url, const Value& headers) {
  return sdktest::foundAt(url, sdktest::headersOf(headers), {credIn(), credName()});
}

static bool contains(const std::string& hay, const std::string& needle) {
  return std::string::npos != hay.find(needle);
}

// ---- the recording live transport ------------------------------------------

struct Rec {
  std::vector<Value> calls;   // every call, API and token endpoint alike
  int api = 0;                // API calls seen
  int token = 0;              // token-endpoint calls seen
  std::vector<int> script;    // status per API call index; missing/0 means 200
  std::vector<std::string> tokens; // token per token call; missing means ACCESS0N
  int tokenstatus = 0;        // 0 means 200
  std::string tokenpath = "/auth/token";
  std::string tokenfield = "access_token";
  int expires = 0;            // expires_in on each token; 0 means none
  int tokenfail = 0;          // refreshes from this one (1-based) answer 500; 0 means none
  bool marked = false;        // the endpoint answers by its text alone, after a byte-order mark
  Value beside = Value::undef(); // fields each token answer holds beside the token
  std::string takes;          // the one refresh token taken, each answer giving the next; "" takes any

  Value fetch(const std::string& url, const Value& fetchdef) {
    // SNAPSHOT the fetchdef: the exchange retry rewrites the credential
    // header of the same map in place (as go does), so a recorded reference
    // would show every attempt carrying the LAST token.
    calls.push_back(vmap({{"url", Value(url)}, {"fetchdef", Struct::clone(fetchdef)},
                          {"auth", placed(url, getp(fetchdef, "headers"))}}));

    if (std::string::npos != url.find(tokenpath)) {
      int n = ++token;
      std::string tok = (n <= (int)tokens.size() && !tokens[n - 1].empty())
        ? tokens[n - 1] : "ACCESS0" + std::to_string(n);
      int status = 0 == tokenstatus ? 200 : tokenstatus;
      if (0 < tokenfail && tokenfail <= n) status = 500;
      Value body = vmap({{tokenfield, Value(tok)}});
      if (0 != expires) map_put(body, "expires_in", Value(int64_t(expires)));
      if (beside.is_map()) for (const auto& kv : *beside.as_map()) map_put(body, kv.first, kv.second);
      if (!takes.empty() && takes != sent("refresh_token").back()) {
        status = 401;
      } else if (!takes.empty()) {
        takes = "ROTATED0" + std::to_string(n);
        map_put(body, "refresh_token", Value(takes));
      }
      if (marked) {
        return vmap({{"status", Value(status)}, {"body", Value("\xEF\xBB\xBF" + vs::jsonify(body, 0))}});
      }
      return fhResponse(status, body, Value::undef());
    }

    int n = ++api;
    int status = (n <= (int)script.size() && 0 != script[n - 1]) ? script[n - 1] : 200;
    return fhResponse(status, vmap({{"ok", Value(true)}, {"n", Value(n)}}), Value::undef());
  }

  // The credential the i-th call left with ("" when none).
  std::string auth(size_t i) const {
    return i < calls.size() ? as_str(getp(calls[i], "auth")) : "";
  }

  bool hasAuth(size_t i) const {
    return i < calls.size() && !mapget(calls[i], "auth").is_undef();
  }

  std::string body(size_t i) const {
    if (i >= calls.size()) return "";
    Value b = getp(getp(calls[i], "fetchdef"), "body");
    return b.is_string() ? b.as_string() : Struct::stringify(b);
  }

  std::string url(size_t i) const {
    if (i >= calls.size()) return "";
    return as_str(getp(calls[i], "url"));
  }

  // What each token request held under a name, "" for nothing.
  std::vector<std::string> sent(const std::string& name) const {
    std::vector<std::string> out;
    for (size_t i = 0; i < calls.size(); i++) {
      if (contains(url(i), tokenpath)) out.push_back(as_str(getp(vs::parse_json(body(i)), name)));
    }
    return out;
  }
};

static Value recFetch(std::shared_ptr<Rec> rec) {
  vs::Injector fn = [rec](vs::Injection&, const Value& args, const std::string&,
                          const Value&) -> Value {
    Value url = vs::getelem(args, Value(int64_t(0)));
    Value fetchdef = vs::getelem(args, Value(int64_t(1)));
    return rec->fetch(url.is_string() ? url.as_string() : "", fetchdef);
  };
  return Value(fn);
}

// A LIVE client: the recorder is system.fetch, the secrets feature comes
// from the generated makeFeature("secrets") through the options - the only
// route that proves the model wiring. `extra` is client options at their ids
// beside the feature's own (the credential's options, auth, ...).
static std::shared_ptr<ProjectNameSDK> liveClient(std::shared_ptr<Rec> rec, const Value& fopts,
                                                  const Value& extra = Value::undef()) {
  Value opts = vmap({
    {"base", Value(std::string("http://api.test"))},
    {"system", vmap({{"fetch", recFetch(rec)}})}});
  if (fopts.is_map()) map_put(opts, "feature", vmap({{"secrets", fopts}}));
  withCred(opts, extra);
  return std::make_shared<ProjectNameSDK>(keyedOr(sdktest::atPath(opts)));
}

static Value memoryProvider(const std::string& key, const std::string& value) {
  return vmap({{"kind", Value(std::string("memory"))},
               {"values", vmap({{key, Value(value)}})}});
}

// A provider that ERRORS on lookup with no network: dotenv reading a
// DIRECTORY. readfile opens it fine and read(2) fails with EISDIR, which the
// port reports as Readstate::Failed - an ERROR, never a MISS.
static Value brokenProvider() {
  return vmap({{"kind", Value(std::string("dotenv"))}, {"file", Value(std::string("/"))}});
}
static const char* BROKEN_MSG = "sekreto: dotenv provider cannot read /";

static Value secretsOpts(const Value& providers, const Value& more = Value::undef()) {
  Value o = vmap({{"active", Value(true)}});
  if (providers.is_list()) map_put(o, "providers", providers);
  if (more.is_map()) {
    for (const auto& kv : *more.as_map()) map_put(o, kv.first, kv.second);
  }
  return o;
}

// The value prepareAuth would place for this client and token: the options
// decide the prefix and the client's scheme whether it is HTTP Basic, so both
// are read off the live client rather than assumed. Under Basic the token is
// the user half of the encoded pair. The query and the cookie take the key as
// it is.
static std::string expectAuth(SdkClient* client, const std::string& token,
                              const std::string& secret = "") {
  if ("header" != credIn()) return token;
  Value options = client->options();
  std::string prefix = as_str(util::optionWalk(options, sdktest::pathOf("auth.prefix")));
  std::string name = as_str(util::optionWalk(options, sdktest::pathOf("auth.scheme")));
  Value scheme = scScheme();
  for (const Value& s : sdktest::schemes()) {
    if (!name.empty() && name == as_str(getp(s, "name"))) scheme = s;
  }
  std::string value = "basic" == as_str(getp(scheme, "kind")) ? util::cleanBase64(token + ":" + secret) : token;
  return prefix.empty() ? value : prefix + " " + value;
}

static Value direct(std::shared_ptr<ProjectNameSDK> client, const std::string& path = "/thing") {
  return client->direct(vmap({{"path", Value(path)},
                              {"method", Value(std::string("GET"))}}));
}

static bool okOf(const Value& res) { return is_true(getp(res, "ok")); }
static std::string errOf(const Value& res) { return as_str(getp(getp(res, "err"), "message")); }

// A custom provider Injector over a small script: answers `values[i]` on the
// i-th ask for the credential ("" -> MISS, "!msg" -> ERROR msg), the last
// entry repeating, and misses every other name. The chain is asked for every
// record of the set, so a store answering every name would stand in for the
// other records too.
struct Script {
  std::vector<std::string> values;
  int calls = 0;
  std::vector<std::string> names;
};
static Value scripted(std::shared_ptr<Script> s) {
  vs::Injector fn = [s](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    std::string name = as_str(vs::getelem(args, Value(int64_t(0))));
    s->names.push_back(name);
    if (credId() != name) return Value::undef();
    int n = s->calls++;
    if (s->values.empty()) return Value::undef();
    const std::string& v = s->values[std::min<size_t>(n, s->values.size() - 1)];
    if (v.empty()) return Value::undef();
    if ('!' == v[0]) return vmap({{"__err__", Value(v.substr(1))}});
    return Value(v);
  };
  return Value(fn);
}

// ---- inactive: nothing changes -----------------------------------------------

static void t_inactive_credential_as_before() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, vmap({{"active", Value(false)}}), cred("K1", "S1"));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "inactive: direct failed: " + errOf(res));
  ASSERT_EQ(rec->api, 1, "inactive: one API call");
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "K1", "S1"), "inactive: the credential option as before");
  ASSERT_TRUE(nullptr == SecretsFeature::of(client.get()) ||
              !SecretsFeature::of(client.get())->getActive(),
              "inactive: feature must not be active");
}

static void t_inactive_no_credential_no_header() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, vmap({{"active", Value(false)}}),
                           vmap({{"auth", vmap({{"active", Value(false)}})}}));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "inactive: direct failed: " + errOf(res));
  ASSERT_EQ(rec->api, 1, "inactive: one API call");
  ASSERT_FALSE(rec->hasAuth(0), "inactive: no credential option means no header");
}

// ---- the credential's option keeps its meaning ------------------------------

static void t_credential_wins_over_chain() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})), cred("K1"));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "credential wins: direct failed: " + errOf(res));
  ASSERT_EQ(rec->api, 1, "credential wins: one API call");
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "K1"), "credential wins: the OPTION is on the wire");
  auto f = SecretsFeature::of(client.get());
  ASSERT_NOTNULL(f, "credential wins: feature installed");
  if (f) ASSERT_EQ(f->credential(), std::string("K1"), "credential wins: resolved credential");
}

static void t_omitted_credential_defers() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "defers: direct failed: " + errOf(res));
  ASSERT_EQ(rec->api, 1, "defers: one API call");
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "CHAINKEY"), "defers: the CHAIN is on the wire");
}

static void t_empty_credential_defers() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})), cred(""));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "empty credential: direct failed: " + errOf(res));
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "CHAINKEY"),
            "empty credential: an explicitly empty option defers to the chain");
}

static void t_auth_off_suppresses() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})),
                           withCred(cred("K1"), vmap({{"auth", vmap({{"active", Value(false)}})}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "auth off: direct failed: " + errOf(res));
  ASSERT_EQ(rec->api, 1, "auth off: the op still proceeds");
  ASSERT_FALSE(rec->hasAuth(0), "auth off: NO header, chain or explicit credential");
  auto f = SecretsFeature::of(client.get());
  if (f) ASSERT_EQ(f->credential(), std::string(""), "auth off: nothing is resolved");
  Value active = util::optionWalk(client->options(), sdktest::pathOf("auth.active"));
  ASSERT_TRUE(active.is_bool() && !active.as_bool(), "auth off: auth.active survives as false");
}

static void t_resolved_key_paired() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY5")})), cred(nullptr, "PASS01"));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "paired: direct failed: " + errOf(res));
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "CHAINKEY5", "PASS01"),
            "paired: a resolved key is placed as prepareAuth places it, the secret kept");
}

static void t_custom_provider_verbatim() {
  auto rec = std::make_shared<Rec>();
  auto s = std::make_shared<Script>();
  s->values = {"CUSTOMKEY"};
  auto client = liveClient(rec, secretsOpts(vlist({scripted(s)})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "custom: direct failed: " + errOf(res));
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "CUSTOMKEY"), "custom: a bare callable is a provider");
  ASSERT_TRUE(s->names == sdktest::slotIds(scScheme()),
              "custom: asked for each record of the scheme by its option's id");

  // The map form, named, with a memory store behind it.
  auto rec2 = std::make_shared<Rec>();
  auto s2 = std::make_shared<Script>();
  s2->values = {""}; // a MISS
  auto client2 = liveClient(rec2, secretsOpts(vlist({
    vmap({{"kind", Value(std::string("custom"))}, {"lookup", scripted(s2)},
          {"name", Value(std::string("mine"))}}),
    memoryProvider(credEnv(), "BEHIND")})));
  Value res2 = direct(client2);
  ASSERT_TRUE(okOf(res2), "custom miss: direct failed: " + errOf(res2));
  ASSERT_EQ(rec2->auth(0), expectAuth(client2.get(), "BEHIND"),
            "custom miss: a MISS falls through to the next store");
  ASSERT_EQ(s2->calls, 1, "custom miss: the custom provider was asked");
}

static void t_miss_everywhere_no_header() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider("OTHER", "X")})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "miss: direct failed: " + errOf(res));
  ASSERT_EQ(rec->api, 1, "miss: the op proceeds");
  ASSERT_FALSE(rec->hasAuth(0), "miss: a miss everywhere sends no header");
}

// ---- fail-closed: a provider ERROR never degrades into an unauthenticated send

static void t_provider_error_fails_direct() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({brokenProvider()})));
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "error: direct must FAIL");
  ASSERT_TRUE(contains(errOf(res), BROKEN_MSG),
              "error: the refusal carries the PROVIDER'S OWN message, got: " + errOf(res));
  ASSERT_EQ(rec->api, 0, "error: NOTHING left the process");

  // CONTROL: the same construction with a working store reaches the same
  // recorder exactly once, carrying the credential.
  auto crec = std::make_shared<Rec>();
  auto cclient = liveClient(crec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})));
  Value cres = direct(cclient);
  ASSERT_TRUE(okOf(cres), "error control: direct failed: " + errOf(cres));
  ASSERT_EQ(crec->api, 1, "error control: exactly one call reached the transport");
  ASSERT_EQ(crec->auth(0), expectAuth(cclient.get(), "CHAINKEY"), "error control: with the credential");
}

static void t_provider_error_fails_graphql() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({brokenProvider()})));
  Value res = client->graphql("query { thing { id } }");
  ASSERT_FALSE(okOf(res), "error: graphql must FAIL");
  ASSERT_TRUE(contains(errOf(res), BROKEN_MSG),
              "error: graphql refusal carries the provider's message, got: " + errOf(res));
  ASSERT_EQ(rec->api, 0, "error: graphql sent nothing");

  auto crec = std::make_shared<Rec>();
  auto cclient = liveClient(crec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})));
  Value cres = cclient->graphql("query { thing { id } }");
  ASSERT_TRUE(okOf(cres), "error control: graphql failed: " + errOf(cres));
  ASSERT_EQ(crec->api, 1, "error control: graphql reached the transport once");
  ASSERT_EQ(crec->auth(0), expectAuth(cclient.get(), "CHAINKEY"), "error control: graphql credential");
}

// The ENTITY pipeline, through the harness (direct construction - cpp's
// stand-in for `extend`): fhMake installs the recorder as the utility's
// fetcher, then init wraps it, so h->op crosses the wrapper.
static void t_provider_error_fails_entity_op() {
  auto rec = std::make_shared<FhRecorder>();
  auto server = [rec](CtxPtr ctx, const std::string& url, const Value& fd) {
    return rec->fetch(ctx, url, fd);
  };
  auto h = fhMakeOpts(keyedOr(vmap()), server, {fhF(std::make_shared<SecretsFeature>(),
                              fhMap({{"providers", vlist({brokenProvider()})}}))});
  FhOpResult r = h->op(fhOp("load"));
  ASSERT_FALSE(r.ok, "entity: the op must FAIL");
  ASSERT_TRUE(r.err && contains(r.err->msg, BROKEN_MSG),
              "entity: the refusal carries the provider's message, got: " +
              (r.err ? r.err->msg : std::string("(none)")));
  ASSERT_EQ(rec->calls.size(), (size_t)0, "entity: NOTHING left the pipeline");

  auto crec = std::make_shared<FhRecorder>();
  auto cserver = [crec](CtxPtr ctx, const std::string& url, const Value& fd) {
    return crec->fetch(ctx, url, fd);
  };
  auto ch = fhMakeOpts(keyedOr(vmap()), cserver, {fhF(std::make_shared<SecretsFeature>(),
                                fhMap({{"providers", vlist({memoryProvider(credEnv(), "CHAINKEY")})}}))});
  FhOpResult cr = ch->op(fhOp("load"));
  ASSERT_TRUE(cr.ok, "entity control: op failed: " + (cr.err ? cr.err->msg : std::string("")));
  ASSERT_EQ(crec->calls.size(), (size_t)1, "entity control: exactly one call");
  Value auth = placed(crec->url(0), crec->headers(0));
  ASSERT_EQ(as_str(auth), expectAuth(ch->client.get(), "CHAINKEY"),
            "entity control: the chain credential reached the header");
}

static void t_recovers_after_transient_failure() {
  auto rec = std::make_shared<Rec>();
  auto s = std::make_shared<Script>();
  s->values = {"!sekreto: vault is down", "BACK"};
  auto client = liveClient(rec, secretsOpts(vlist({scripted(s)})));
  Value first = direct(client);
  ASSERT_FALSE(okOf(first), "transient: the first request fails");
  ASSERT_TRUE(contains(errOf(first), "sekreto: vault is down"), "transient: with the provider's message");
  ASSERT_EQ(rec->api, 0, "transient: nothing sent while failed");
  Value second = direct(client);
  ASSERT_TRUE(okOf(second), "transient: a failure is never cached: " + errOf(second));
  ASSERT_EQ(rec->api, 1, "transient: the second request went out");
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "BACK"), "transient: with the recovered credential");
}

// A provider can fail without saying why, which is a failure all the same.
static void t_error_without_a_message_fails() {
  auto rec = std::make_shared<Rec>();
  auto s = std::make_shared<Script>();
  s->values = {"!"};
  Value res = direct(liveClient(rec, secretsOpts(vlist({scripted(s)}))));
  ASSERT_FALSE(okOf(res), "silent error: the request fails");
  ASSERT_TRUE(contains(errOf(res), "without a message"), "silent error: and says so, got: " + errOf(res));
  ASSERT_EQ(rec->api, 0, "silent error: nothing was sent");
}

// ---- caching ---------------------------------------------------------------------

static void t_cache_false_asks_every_time() {
  auto rec = std::make_shared<Rec>();
  auto s = std::make_shared<Script>();
  s->values = {"K"};
  auto client = liveClient(rec, secretsOpts(vlist({scripted(s)}), vmap({{"cache", Value(false)}})));
  direct(client); direct(client); direct(client);
  ASSERT_EQ(rec->api, 3, "cache false: three calls");
  ASSERT_EQ(s->calls, 3, "cache false: the chain is asked once per REQUEST");

  auto rec2 = std::make_shared<Rec>();
  auto s2 = std::make_shared<Script>();
  s2->values = {"K"};
  auto client2 = liveClient(rec2, secretsOpts(vlist({scripted(s2)})));
  direct(client2); direct(client2); direct(client2);
  ASSERT_EQ(rec2->api, 3, "cache true: three calls");
  ASSERT_EQ(s2->calls, 1, "cache true (default): the chain is asked once");
}

static void t_cache_false_miss_retracts() {
  auto rec = std::make_shared<Rec>();
  auto s = std::make_shared<Script>();
  s->values = {"K", ""}; // a hit, then revoked
  auto client = liveClient(rec, secretsOpts(vlist({scripted(s)}), vmap({{"cache", Value(false)}})));
  direct(client);
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "K"), "retract: first request carries the hit");
  direct(client);
  ASSERT_EQ(rec->api, 2, "retract: the second request still goes (a miss is not an error)");
  ASSERT_FALSE(rec->hasAuth(1), "retract: an uncached MISS after a hit stops the old value going out");
}

static void t_secret_name_configurable() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider("API_TOKEN", "T1")}),
                                            vmap({{"name", Value(std::string("api.token"))}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "name: direct failed: " + errOf(res));
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "T1"), "name: `api.token` reads API_TOKEN");
}

static void t_chain_is_live() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY"),
                                                   memoryProvider("OTHER_SECRET", "SECRET02")})));
  auto f = SecretsFeature::of(client.get());
  ASSERT_NOTNULL(f, "live: feature installed");
  if (!f) return;
  ASSERT_TRUE(f->initError().empty(), "live: no init error: " + f->initError());
  auto chain = f->chain();
  ASSERT_NOTNULL(chain, "live: the chain is exposed");
  if (!chain) return;
  std::optional<std::string> other = chain->tryget("other.secret");
  ASSERT_TRUE(other.has_value() && "SECRET02" == other.value(), "live: arbitrary secrets through the same chain");
  // Only values of four characters or more are redacted (sekreto's rule).
  ASSERT_EQ(chain->redact("token SECRET02 here"), std::string("token [redacted] here"), "live: redaction");
  ASSERT_EQ(f->credential(), std::string(""), "live: nothing resolved before a request");
  direct(client);
  ASSERT_EQ(f->credential(), std::string("CHAINKEY"), "live: the credential after a request");
  ASSERT_EQ(f->track().resolves, 1LL, "live: one resolution");
}

// ---- construction failures refuse to send -------------------------------------

static void t_unknown_kind_refused() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({
    vmap({{"kind", Value(std::string("nosuchkind"))}})})));
  auto f = SecretsFeature::of(client.get());
  ASSERT_NOTNULL(f, "unknown kind: feature installed");
  if (f) ASSERT_TRUE(contains(f->initError(), "sekreto: unknown provider kind: nosuchkind"),
                     "unknown kind: sekreto's own message, got: " + f->initError());
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "unknown kind: direct refused");
  ASSERT_TRUE(contains(errOf(res), "sekreto: unknown provider kind: nosuchkind"),
              "unknown kind: the refusal is sekreto's, got: " + errOf(res));
  ASSERT_EQ(rec->api, 0, "unknown kind: NOTHING left the process (wrap-first)");

  // A shipped PLUGIN kind this model did not select is refused with the
  // hint that names the fix - checked against the vocabulary this SDK
  // actually has, so the case holds whatever groups the model turned on.
  std::vector<std::string> selected;
  for (const auto& erased : featurePlugins("secrets")) {
    selected.push_back(std::static_pointer_cast<plugin::Definition>(erased)->name);
  }
  std::string unselected;
  for (const std::string& kind : sekreto::KINDS().plugin) {
    if (selected.end() == std::find(selected.begin(), selected.end(), kind)) {
      unselected = kind;
      break;
    }
  }
  if (!unselected.empty()) {
    auto rec2 = std::make_shared<Rec>();
    auto client2 = liveClient(rec2, secretsOpts(vlist({
      vmap({{"kind", Value(unselected)}, {"addr", Value(std::string("https://127.0.0.1:9"))},
            {"token", Value(std::string("t"))}})})));
    Value res2 = direct(client2);
    ASSERT_FALSE(okOf(res2), "unselected plugin kind: refused");
    ASSERT_TRUE(contains(errOf(res2), unselected + " is a sekreto plugin, not built in: pass it in the plugins option"),
                "unselected plugin kind: the hint names the fix, got: " + errOf(res2));
    ASSERT_EQ(rec2->api, 0, "unselected plugin kind: nothing sent");
  }
}

static void t_malformed_entry_never_dropped() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY"), Value(42)})));
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "malformed: a bad entry fails the chain, never shortens it");
  ASSERT_TRUE(contains(errOf(res), "sekreto: not a provider or a provider spec: 42"),
              "malformed: sekreto's own wording, got: " + errOf(res));
  ASSERT_EQ(rec->api, 0, "malformed: nothing sent");

  auto rec2 = std::make_shared<Rec>();
  auto client2 = liveClient(rec2, secretsOpts(vlist({
    vmap({{"kind", Value(std::string("custom"))}})})));
  Value res2 = direct(client2);
  ASSERT_FALSE(okOf(res2), "malformed custom: refused");
  ASSERT_TRUE(contains(errOf(res2), "sekreto: not a provider or a provider spec:") &&
              contains(errOf(res2), "needs a `lookup` callable"),
              "malformed custom: says what is missing, got: " + errOf(res2));
  ASSERT_EQ(rec2->api, 0, "malformed custom: nothing sent");

  // CONTROL: the same chain without the bad entry sends once with the key.
  auto crec = std::make_shared<Rec>();
  auto cclient = liveClient(crec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})));
  Value cres = direct(cclient);
  ASSERT_TRUE(okOf(cres), "malformed control: direct failed: " + errOf(cres));
  ASSERT_EQ(crec->api, 1, "malformed control: exactly one call");
  ASSERT_EQ(crec->auth(0), expectAuth(cclient.get(), "CHAINKEY"), "malformed control: credential");
}

static void t_selected_kinds_in_vocabulary() {
  std::vector<std::shared_ptr<void>> defs = featurePlugins("secrets");
  std::printf("secrets: %zu plugin definition(s) selected by the model\n", defs.size());
  const std::vector<std::string>& shipped = sekreto::KINDS().plugin;
  for (const auto& erased : defs) {
    auto def = std::static_pointer_cast<plugin::Definition>(erased);
    ASSERT_NOTNULL(def, "vocabulary: a definition is not null");
    if (!def) continue;
    ASSERT_TRUE(shipped.end() != std::find(shipped.begin(), shipped.end(), def->name),
                "vocabulary: " + def->name + " is a kind sekreto ships");
    // A chain naming a selected kind CONSTRUCTS (nothing is contacted until
    // the first lookup), which is the whole point of passing it in.
    if ("hashicorp" == def->name) {
      auto rec = std::make_shared<Rec>();
      auto client = liveClient(rec, secretsOpts(vlist({
        vmap({{"kind", Value(std::string("hashicorp"))},
              {"addr", Value(std::string("https://127.0.0.1:9"))},
              {"token", Value(std::string("t"))}})})));
      auto f = SecretsFeature::of(client.get());
      ASSERT_TRUE(f && f->initError().empty(),
                  "vocabulary: a selected kind builds: " + (f ? f->initError() : std::string("(no feature)")));
      // Its lookup fails to CONNECT (nothing listens on 127.0.0.1:9), and
      // that ERROR must refuse the request: the vault kind is fail-closed
      // through the same gate as everything else.
      Value res = direct(client);
      ASSERT_FALSE(okOf(res), "vocabulary: an unreachable vault refuses the request");
      ASSERT_TRUE(contains(errOf(res), "sekreto"), "vocabulary: with sekreto's message: " + errOf(res));
      ASSERT_EQ(rec->api, 0, "vocabulary: nothing sent past an unreachable vault");
    }
  }
  ASSERT_TRUE(true, "vocabulary: read");
}

static void t_raw_paths_get_chain_credential() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINKEY")})));
  Value d = direct(client);
  ASSERT_TRUE(okOf(d), "raw: direct failed: " + errOf(d));
  Value g = client->graphql("query { thing { id } }");
  ASSERT_TRUE(okOf(g), "raw: graphql failed: " + errOf(g));
  ASSERT_EQ(rec->api, 2, "raw: two calls");
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "CHAINKEY"), "raw: direct carries the chain credential");
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "CHAINKEY"), "raw: graphql carries the chain credential");
}

// ---- the exchange ------------------------------------------------------------------

static Value exchangeOn(const Value& more = Value::undef()) {
  Value x = vmap({{"active", Value(true)}});
  if (more.is_map()) for (const auto& kv : *more.as_map()) map_put(x, kv.first, kv.second);
  return x;
}

static void t_exchange_refreshes_and_carries() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "exchange: direct failed: " + errOf(res));
  ASSERT_EQ(rec->token, 1, "exchange: one token refresh");
  ASSERT_EQ(rec->api, 1, "exchange: one API call");
  ASSERT_TRUE(contains(rec->url(0), "http://api.test/auth/token"), "exchange: endpoint relative to base: " + rec->url(0));
  ASSERT_TRUE(contains(rec->body(0), "\"refresh_token\":\"REFRESH1\""), "exchange: marshalled body: " + rec->body(0));
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01"), "exchange: the ACCESS token is on the wire");
  ASSERT_FALSE(contains(rec->auth(1), "REFRESH1"), "exchange: the refresh token never is");
  Value fetchdef = getp(rec->calls[0], "fetchdef");
  ASSERT_EQ(as_str(getp(fetchdef, "redirect")), std::string("manual"),
            "exchange: the refresh follows no redirect");
  ASSERT_EQ_VAL(getp(fetchdef, "timeout"), Value(30000), "exchange: the refresh has a limit, in milliseconds");
}

static void t_exchange_reads_a_text_past_a_byte_order_mark() {
  auto rec = std::make_shared<Rec>();
  rec->marked = true;
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "exchange marked: direct failed: " + errOf(res));
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01"), "exchange marked: the token is on the wire");
}

static void t_exchange_explicit_refresh_wins() {
  auto rec = std::make_shared<Rec>();
  // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "CHAINREFRESH")}),
    vmap({{"exchange", exchangeOn(vmap({{"url", Value(std::string("http://api.test/auth/token"))}}))}})),
    vmap({{"refresh", Value(std::string("R2"))}}));
  direct(client);
  ASSERT_EQ(rec->token, 1, "explicit refresh: one refresh");
  ASSERT_TRUE(contains(rec->body(0), "\"R2\""), "explicit refresh: the refresh option seats first: " + rec->body(0));
}

static void t_exchange_one_refresh_many_requests() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  direct(client); direct(client); direct(client);
  ASSERT_EQ(rec->token, 1, "many: one refresh serves many requests");
  ASSERT_EQ(rec->api, 3, "many: three API calls");
}

static void t_exchange_401_refreshes_and_retries() {
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "401: the retried request succeeded: " + errOf(res));
  ASSERT_EQ(rec->token, 2, "401: refreshed again");
  ASSERT_EQ(rec->api, 2, "401: retried once");
  // calls: token, api(401), token, api(200)
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01"), "401: first attempt with the first token");
  ASSERT_EQ(rec->auth(3), expectAuth(client.get(), "ACCESS02"), "401: the retry carries the NEW token");
}

// What a PUT came to that was refused once, sent with the keys given.
struct SentAgain {
  std::shared_ptr<ProjectNameSDK> client;
  std::shared_ptr<Rec> rec;
  std::string came;
  std::string failed;
};

static SentAgain sentAgain(const Value& given) {
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  auto bodies = std::make_shared<std::string>();
  Value fetch(vs::Injector([rec, bodies](vs::Injection&, const Value& args, const std::string&,
                                         const Value&) -> Value {
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    Value def = vs::getelem(args, Value(int64_t(1)));
    if (std::string::npos == url.find(rec->tokenpath)) {
      Value body = mapget(def, "body");
      *bodies += bodies->empty() ? "" : ",";
      if (body.is_undef()) *bodies += "none";
      for (Value piece; body.is_injector() && (piece = util::callValue(body, Value::undef())).is_string();) {
        *bodies += piece.as_string();
      }
    }
    return rec->fetch(url, def);
  }));
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})),
                           vmap({{"system", vmap({{"fetch", fetch}})}}));
  auto utility = client->getUtility();
  CtxSpec cs;
  cs.opname = "direct";
  CtxPtr ctx = utility->makeContext(cs, client->getRootCtx());
  Value fetchdef = vmap();
  const Value prepared = client->prepare(vmap({{"path", Value("/thing")}}));
  for (const auto& kv : *prepared.as_map()) {
    if ("body" != kv.first) map_put(fetchdef, kv.first, kv.second);
  }
  map_put(fetchdef, "method", Value("PUT"));
  for (const auto& kv : *given.as_map()) map_put(fetchdef, kv.first, kv.second);
  std::string status, failed;
  try {
    Value res = utility->fetcher(ctx, as_str(getp(fetchdef, "url")), fetchdef);
    status = Struct::stringify(getp(res, "status"));
  } catch (const SdkErrorPtr& err) {
    status = err->code;
    failed = err->msg;
  }
  return { client, rec, status + " " + *bodies + " " + std::to_string(rec->token), failed };
}

// A body that is read once goes out again only from a fresh copy; the calls
// after it carry the renewed token either way.
static void t_exchange_refused_stream() {
  auto stream = []() {
    auto given = std::make_shared<bool>(false);
    return Value(vs::Injector([given](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
      return std::exchange(*given, true) ? Value::undef() : Value("FILE");
    }));
  };
  Value reopen(vs::Injector([stream](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    return stream();
  }));

  SentAgain whole = sentAgain(vmap({{"body", stream()}, {"reopen", reopen}}));
  ASSERT_EQ(whole.came, "200 FILE,FILE 2", "refused stream: sent again from a fresh copy");
  ASSERT_EQ(whole.rec->auth(3), expectAuth(whole.client.get(), "ACCESS02"), "refused stream: with the new token");

  SentAgain once = sentAgain(vmap({{"body", stream()}}));
  ASSERT_EQ(once.came, "binary_source_spent FILE 2", "refused stream: not sent again without one");
  ASSERT_TRUE(std::string::npos != once.failed.find("(status 401)"), "refused stream: its cause: " + once.failed);
  direct(once.client);
  ASSERT_EQ(once.rec->token, 2, "refused stream: the next call refreshes no token");
  ASSERT_EQ(once.rec->auth(3), expectAuth(once.client.get(), "ACCESS02"), "refused stream: the next call carries it");

  ASSERT_EQ(sentAgain(vmap()).came, "200 none,none 2", "refused stream: a request without a body");
}

static void t_exchange_retry_paired() {
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})), cred(nullptr, "PASS01"));
  direct(client);
  ASSERT_EQ(rec->api, 2, "paired 401: retried once");
  // calls: token, api(401), token, api(200)
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01", "PASS01"),
            "paired 401: the first attempt kept the secret");
  ASSERT_EQ(rec->auth(3), expectAuth(client.get(), "ACCESS02", "PASS01"),
            "paired 401: a token refreshed on a refusal is placed as prepareAuth places it");
}

// A new refresh token an answer gives is the one sent next, until the store
// changes its own.
static void t_exchange_sends_the_new_refresh_token() {
  int held = 0, uncached = 0, changed = 0, kept = 0;
  auto text = [](const char* value) { return Value(std::string(value)); };

  for (bool cache : {true, false}) {
    std::string what = std::string("rotated, cache ") + (cache ? "on" : "off");
    auto rec = std::make_shared<Rec>();
    rec->script = {401, 200, 401, 200, 401, 200};
    rec->takes = "REFRESH01";
    auto store = std::make_shared<Script>();
    store->values = {"REFRESH01"};
    auto client = liveClient(rec, secretsOpts(vlist({scripted(store)}),
                                              vmap({{"cache", Value(cache)}, {"exchange", exchangeOn()}})));
    Value one = direct(client, "/one");
    Value two = direct(client, "/two");
    ASSERT_TRUE(okOf(one) && okOf(two), what + ": a request failed: " + sdktest::vstr(okOf(one) ? two : one));

    std::vector<std::string> sent = rec->sent("refresh_token");
    ASSERT_EQ(sent.size(), (size_t) 3, what + ": refreshes");
    sent.resize(3);
    ASSERT_EQ(sent[0], std::string("REFRESH01"), what + ": the store's is sent first");
    for (int n : {1, 2}) {
      ASSERT_EQ(sent[n], "ROTATED0" + std::to_string(n), what + ": sent next");
      (cache ? held : uncached) += sent[n] == "ROTATED0" + std::to_string(n) ? 1 : 0;
    }

    std::string said = as_str(util::clean(client->getRootCtx(), text("sent ROTATED01, then ROTATED02")));
    ASSERT_FALSE(contains(said, "ROTATED0"), what + ": the clean registry lacks a new refresh token: " + said);

    if (!cache) {
      store->values = {"REFRESH02"};
      rec->takes = "REFRESH02";
      Value three = direct(client, "/three");
      ASSERT_TRUE(okOf(three), "a changed store: the request failed: " + sdktest::vstr(three));
      ASSERT_EQ(rec->sent("refresh_token").back(), std::string("REFRESH02"), "a changed store: sent next");
      changed += "REFRESH02" == rec->sent("refresh_token").back() ? 1 : 0;
    }
  }

  // What each kind of request sends next, by what the answer holds.
  struct Kind { std::string request; Value beside; std::string next; };
  const std::vector<Kind> kinds = {
    {"refresh", vmap({{"refresh", text("NEXT01")}}), "NEXT01"},
    {"refreshToken", vmap({{"refreshToken", text("NEXT01")}, {"refresh_token", text("OTHER01")}}), "NEXT01"},
    {"refreshToken", vmap({{"refresh_token", text("NEXT01")}}), "NEXT01"},
    {"refresh_token", vmap({{"refresh_token", text("")}}), "REFRESH01"},
    {"api_key", vmap({{"api_key", text("OTHER01")}, {"refresh_token", text("OTHER01")}}), "REFRESH01"},
  };
  for (const Kind& kind : kinds) {
    auto rec = std::make_shared<Rec>();
    rec->script = {401, 200};
    rec->beside = kind.beside;
    direct(liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH01")}),
      vmap({{"exchange", exchangeOn(vmap({{"request", Value(kind.request)}}))}}))));
    std::vector<std::string> sent = rec->sent(kind.request);
    bool right = sent == std::vector<std::string>{"REFRESH01", kind.next};
    ASSERT_TRUE(right, "rotated: " + kind.request + " answered " + vs::jsonify(kind.beside, 0) + ", " +
                std::to_string(sent.size()) + " refresh(es) sent, the last " + (sent.empty() ? "" : sent.back()));
    kept += right && "REFRESH01" == kind.next ? 1 : 0;
  }

  std::printf("secrets: rotated refresh tokens: sent next %d of 2, with cache off %d of 2, "
              "a changed store's %d of 1, another kind's kept %d of 2\n", held, uncached, changed, kept);
}

// Whichever scheme the client chose, the re-placed token is what prepareAuth
// places with it as the credential.
static void t_exchange_retry_as_prepare_auth() {
  int fails = sdktest::fails();
  int checked = 0;
  std::vector<Value> all = sdktest::schemes();
  std::string primary = all.empty() ? std::string("header") : sdktest::placed(all[0]);
  std::string ours = as_str(getp(scScheme(), "name"));
  std::vector<std::string> named = {""};
  for (const Value& s : all) {
    std::string name = as_str(getp(s, "name"));
    if (!name.empty() && name != ours && sdktest::kinded(s, sdktest::PLACING) && sdktest::placed(s) == primary) {
      named.push_back(name);
    }
  }
  for (const std::string& name : named) {
    std::string what = name.empty() ? "auth {}" : "auth {scheme: " + name + "}";
    Value chosen = scScheme();
    for (const Value& s : all) {
      if (!name.empty() && name == as_str(getp(s, "name"))) chosen = s;
    }
    auto auth = [&name] { return name.empty() ? vmap() : vmap({{"scheme", Value(name)}}); };
    auto rec = std::make_shared<Rec>();
    rec->script = {401, 200};
    // Named, as ts does: unnamed, the chain is asked under the chosen scheme's own id.
    direct(liveClient(rec, secretsOpts(vlist({memoryProvider("REFRESH_TOKEN", "REFRESH1")}),
                                       vmap({{"name", Value(std::string("refresh_token"))},
                                             {"exchange", exchangeOn()}})),
                      withCred(sdktest::credential(nullptr, "PASS01", chosen), vmap({{"auth", auth()}}))));
    Value fetchdef = ProjectNameSDK::testSDK(Value::undef(), keyedOr(sdktest::atPath(withCred(
      sdktest::credential("ACCESS02", "PASS01", chosen), vmap({{"auth", auth()}})))))
      ->prepare(vmap({{"path", Value(std::string("/"))}}));
    ASSERT_EQ(rec->api, 2, what + ": retried once");
    // calls: token, api(401), token, api(200)
    ASSERT_EQ(rec->auth(3), as_str(placed(as_str(getp(fetchdef, "url")), getp(fetchdef, "headers"))),
              what + ": the re-placed token differs from prepareAuth's");
    checked++;
  }
  if (fails == sdktest::fails()) {
    std::printf("secrets: re-placed %d refreshed token(s) in the %s as prepareAuth places one\n",
                checked, credIn().c_str());
  }
}

// The refresh grant renews a token past its expires_in before it is sent, as
// the client grant does, and keeps one still in its life.
static void t_exchange_renews_on_expiry() {
  auto rec = std::make_shared<Rec>();
  rec->expires = 3600;
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  direct(client);
  direct(client, "/next");
  ASSERT_EQ(rec->token, 1, "expiry: a token still in its life is not refreshed");

  rec = std::make_shared<Rec>();
  rec->expires = 1;
  client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                       vmap({{"exchange", exchangeOn()}})));
  direct(client);
  int before = rec->token;
  std::this_thread::sleep_for(std::chrono::milliseconds(1100));
  direct(client);
  int renewed = rec->token - before;
  ASSERT_TRUE(0 < renewed, "expiry: an expired token went out instead of a new one");
  for (size_t i = 0; i < rec->calls.size(); i++) {
    if (!contains(rec->url(i), rec->tokenpath)) continue;
    ASSERT_TRUE(contains(rec->body(i), "\"refresh_token\":\"REFRESH1\""),
                "expiry: the renewal sends the refresh token: " + rec->body(i));
  }
  ASSERT_EQ(rec->api, 2, "expiry: the renewal waited for no refusal");
  ASSERT_EQ(rec->auth(rec->calls.size() - 1),
            expectAuth(client.get(), "ACCESS0" + std::to_string(rec->token)),
            "expiry: the renewed token is sent");
  std::printf("secrets: refresh grant renewed %d token(s) on expiry\n", renewed);
}

// exchange.url is the token endpoint and path is not read, and a client cannot
// be built with a url that is not absolute http(s).
static void t_exchange_url() {
  const std::string url = "https://auth.example.com/auth/token";
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
    vmap({{"exchange", exchangeOn(vmap({{"url", Value(url)},
                                        {"path", Value(std::string("not/here"))}}))}})));
  direct(client);
  ASSERT_EQ(rec->token, 1, "url: one token was refreshed");
  ASSERT_EQ(rec->api, 1, "url: one API call");
  // calls: token, api
  ASSERT_EQ(rec->url(0), url, "url: the refresh went to exchange.url");
  ASSERT_TRUE(0 == rec->url(1).rfind("http://api.test/", 0),
              "url: the API stays on the base: " + rec->url(1));
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01"), "url: the token refreshed there is sent");

  int refused = 0;
  for (const std::string& bad : std::vector<std::string>{"auth/token", "/auth/token",
         "ftp://auth.example.com/token", "https://", "auth.example.com/token", "http://?x"}) {
    std::string message;
    try {
      liveClient(std::make_shared<Rec>(), secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
        vmap({{"exchange", exchangeOn(vmap({{"url", Value(bad)}}))}})));
    } catch (const SdkErrorPtr& err) {
      message = err->msg;
    }
    ASSERT_TRUE(contains(message, "feature.secrets") && contains(message, "url:" + bad),
                "url: exchange.url " + bad + " was not refused at construction: " + message);
    refused++;
  }
  std::printf("secrets: exchange.url refreshed %d token(s) at its endpoint, and construction refused %d url(s)\n",
              rec->token, refused);
}

static void t_exchange_retry_once_not_loop() {
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 401, 401};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "loop: a second 401 is returned, not spun on");
  ASSERT_EQ(rec->api, 2, "loop: exactly one retry (retries: 1)");
  ASSERT_EQ(rec->token, 2, "loop: exactly two refreshes");
}

static void t_exchange_other_status_not_expiry() {
  auto rec = std::make_shared<Rec>();
  rec->script = {403};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})));
  direct(client);
  ASSERT_EQ(rec->api, 1, "403: not an expiry, no retry");
  ASSERT_EQ(rec->token, 1, "403: no second refresh");
}

static void t_exchange_statuses_configurable() {
  auto rec = std::make_shared<Rec>();
  rec->script = {403, 200};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
    vmap({{"exchange", exchangeOn(vmap({{"statuses", vlist({Value(403)})}}))}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "statuses: retried on the configured status: " + errOf(res));
  ASSERT_EQ(rec->api, 2, "statuses: one retry");
  ASSERT_EQ(rec->token, 2, "statuses: two refreshes");
}

static void t_exchange_fields_configurable() {
  auto rec = std::make_shared<Rec>();
  rec->tokenfield = "at";
  rec->tokenpath = "/oauth/token";
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
    vmap({{"exchange", exchangeOn(vmap({
      {"path", Value(std::string("oauth/token"))},
      {"request", Value(std::string("rt"))},
      {"response", Value(std::string("at"))}}))}})));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "fields: direct failed: " + errOf(res));
  ASSERT_TRUE(contains(rec->url(0), "/oauth/token"), "fields: configured path");
  ASSERT_TRUE(contains(rec->body(0), "\"rt\":\"REFRESH1\""), "fields: configured request field: " + rec->body(0));
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01"), "fields: configured response field read");
}

static void t_exchange_explicit_credential_spent_first() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})), cred("OLDACCESS"));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "spent first: direct failed: " + errOf(res));
  ASSERT_EQ(rec->token, 0, "spent first: a held access token is spent before any refresh");
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "OLDACCESS"), "spent first: the option is the starting token");
}

static void t_exchange_expired_credential_falls_through() {
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})), cred("OLDACCESS"));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "expired: the retry succeeded: " + errOf(res));
  ASSERT_EQ(rec->token, 1, "expired: one refresh after the refusal");
  ASSERT_EQ(rec->api, 2, "expired: one retry");
  ASSERT_EQ(rec->auth(2), expectAuth(client.get(), "ACCESS01"), "expired: the retry carries the refreshed token");
}

static void t_exchange_no_refresh_is_error() {
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider("OTHER", "X")}),
                                            vmap({{"exchange", exchangeOn()}})));
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "no refresh: refused");
  ASSERT_TRUE(contains(errOf(res), "secrets: no refresh token"), "no refresh: says so: " + errOf(res));
  ASSERT_EQ(rec->api, 0, "no refresh: nothing sent");
  ASSERT_EQ(rec->token, 0, "no refresh: nothing refreshed");
}

static void t_exchange_failing_endpoint_surfaces_refusal() {
  auto rec = std::make_shared<Rec>();
  rec->script = {401};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})), cred("OLDACCESS"));
  rec->tokenstatus = 500;
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "failing endpoint: the API's refusal is answered");
  ASSERT_EQ(rec->api, 1, "failing endpoint: no retry without a token");
  ASSERT_EQ(rec->token, 1, "failing endpoint: one attempted refresh");
}

static void t_exchange_auth_off_suppresses() {
  auto rec = std::make_shared<Rec>();
  rec->script = {401};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                            vmap({{"exchange", exchangeOn()}})),
                           vmap({{"auth", vmap({{"active", Value(false)}})}}));
  Value res = direct(client);
  ASSERT_FALSE(okOf(res), "auth off exchange: the 401 comes back");
  ASSERT_EQ(rec->api, 1, "auth off exchange: no retry for a deliberately unauthenticated request");
  ASSERT_EQ(rec->token, 0, "auth off exchange: no token is refreshed");
  ASSERT_FALSE(rec->hasAuth(rec->calls.size() - 1), "auth off exchange: no header");
}

// Test mode refreshes nothing: through the harness, whose client is testSDK().
static void t_exchange_test_mode_refreshes_nothing() {
  auto rec = std::make_shared<FhRecorder>();
  auto server = [rec](CtxPtr ctx, const std::string& url, const Value& fd) {
    return rec->fetch(ctx, url, fd);
  };
  auto h = fhMakeOpts(keyedOr(vmap()), server, {fhF(std::make_shared<SecretsFeature>(),
                              fhMap({{"providers", vlist({memoryProvider(credEnv(), "REFRESH1")})},
                                     {"exchange", exchangeOn()}}))});
  FhOpResult r = h->op(fhOp("load"));
  ASSERT_TRUE(r.ok, "test mode: op failed: " + (r.err ? r.err->msg : std::string("")));
  ASSERT_EQ(rec->calls.size(), (size_t)1, "test mode: exactly one call, and it is the API call");
  Value auth = placed(rec->url(0), rec->headers(0));
  ASSERT_EQ(as_str(auth), expectAuth(h->client.get(), "test-access_token"),
            "test mode: the deterministic fake token");
}

// The entity pipeline through the harness carries the chain credential too
// (the happy path of t_provider_error_fails_entity_op).
static void t_entity_op_gets_chain_credential() {
  auto rec = std::make_shared<FhRecorder>();
  auto server = [rec](CtxPtr ctx, const std::string& url, const Value& fd) {
    return rec->fetch(ctx, url, fd);
  };
  auto h = fhMakeOpts(keyedOr(vmap()), server, {fhF(std::make_shared<SecretsFeature>(),
                              fhMap({{"providers", vlist({memoryProvider(credEnv(), "CHAINKEY")})}}))});
  FhOpResult r = h->op(fhOp("list"));
  ASSERT_TRUE(r.ok, "entity: op failed: " + (r.err ? r.err->msg : std::string("")));
  ASSERT_EQ(rec->calls.size(), (size_t)1, "entity: one call");
  ASSERT_EQ(as_str(placed(rec->url(0), rec->headers(0))), expectAuth(h->client.get(), "CHAINKEY"),
            "entity: the chain credential on the entity path");
}

// The cases: the exchange answered with a status and a Location on another
// origin (`away`) or on its own.
struct Moved {
  int status;
  bool away;
};
static const std::vector<Moved> MOVED = {{307, true}, {308, true}, {302, true}, {307, false}};

static Value redirectClient(const std::string& base, const Value& fetch,
                            const std::string& redirect = "") {
  // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  Value x = exchangeOn(vmap({{"url", Value(base + "/auth/token")}}));
  if (!redirect.empty()) map_put(x, "redirect", Value(redirect));
  Value opts = vmap({
    {"base", Value(base)},
    {"refresh", Value(std::string("REFRESH01"))},
    {"feature", vmap({{"secrets", vmap({
      {"active", Value(true)},
      {"name", Value(std::string("refresh_token"))},
      {"exchange", x}})}})}});
  if (fetch.is_injector()) map_put(opts, "system", vmap({{"fetch", fetch}}));
  return direct(std::make_shared<ProjectNameSDK>(keyedOr(sdktest::atPath(opts))));
}

static std::string redirectWant(int status, const std::string& base) {
  return "token exchange failed: " + std::to_string(status) + " from " + base + "/auth/token";
}

#if !defined(_WIN32)

static int redirectListener(int* port) {
  struct sockaddr_in addr;
  socklen_t len = sizeof(addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  std::memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (0 != bind(fd, (struct sockaddr*)&addr, sizeof(addr)) || 0 != listen(fd, 16)) return -1;
  getsockname(fd, (struct sockaddr*)&addr, &len);
  *port = ntohs(addr.sin_port);
  return fd;
}

static void redirectSay(int c, const std::string& text) {
  size_t done = 0;
  while (done < text.size()) {
    ssize_t w = write(c, text.data() + done, text.size() - done);
    if (w <= 0) return;
    done += (size_t)w;
  }
}

// A forked listener. The token path of the origin answers `moved`; every
// other request is written to `log` as one line and answered with a token.
static pid_t redirectServe(int fd, int log, const std::string& moved) {
  std::fflush(nullptr);
  pid_t pid = fork();
  if (0 != pid) return pid;
  signal(SIGPIPE, SIG_IGN);
  for (;;) {
    int c = accept(fd, nullptr, nullptr);
    if (c < 0) continue;
    std::string req;
    char buf[4096];
    size_t end = std::string::npos;
    while (std::string::npos == end) {
      ssize_t got = read(c, buf, sizeof(buf));
      if (got <= 0) break;
      req.append(buf, (size_t)got);
      end = req.find("\r\n\r\n");
    }
    if (std::string::npos != end) {
      std::string head = req.substr(0, end);
      std::string lower = head;
      for (auto& ch : lower) ch = ('A' <= ch && ch <= 'Z') ? static_cast<char>(ch - 'A' + 'a') : ch;
      size_t cl = lower.find("\r\ncontent-length:");
      size_t want = std::string::npos == cl ? 0 : std::strtoul(lower.c_str() + cl + 17, nullptr, 10);
      std::string body = req.substr(end + 4);
      while (body.size() < want) {
        ssize_t got = read(c, buf, sizeof(buf));
        if (got <= 0) break;
        body.append(buf, (size_t)got);
      }
      std::string line = head.substr(0, head.find("\r\n"));
      std::string target = line.substr(line.find(' ') + 1);
      target = target.substr(0, target.find(' '));
      if (!moved.empty() && "/api/auth/token" == target) {
        redirectSay(c, moved);
      } else {
        redirectSay(log, line.substr(0, line.find(' ')) + " " + target + " " + body + "\n");
        redirectSay(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
          "Content-Length: 30\r\nConnection: close\r\n\r\n{\"access_token\":\"ELSEWHERE01\"}");
      }
    }
    shutdown(c, SHUT_WR);
    close(c);
  }
}

static int redirectLines(int log, std::string& into) {
  char buf[1024];
  ssize_t got;
  while (0 < (got = read(log, buf, sizeof(buf)))) into.append(buf, (size_t)got);
  return (int)std::count(into.begin(), into.end(), '\n');
}

// Real listeners and the vendored exchange client: a stub follows nothing.
static void redirectListeners() {
  int refused = 0;
  int followed = 0;
  std::vector<std::string> allowed;

  for (const Moved& m : MOVED) {
    int port = 0;
    int otherport = 0;
    int fd = redirectListener(&port);
    int otherfd = redirectListener(&otherport);
    int elsewhere[2];
    int beyond[2];
    ASSERT_TRUE(0 <= fd && 0 <= otherfd && 0 == pipe(elsewhere) && 0 == pipe(beyond),
                "redirect: loopback listeners");

    std::string location = m.away
      ? "http://127.0.0.1:" + std::to_string(otherport) + "/api/auth/token"
      : std::string("/api/moved/token");
    pid_t origin = redirectServe(fd, beyond[1], "HTTP/1.1 " + std::to_string(m.status) +
      " Moved\r\nLocation: " + location + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    pid_t other = redirectServe(otherfd, elsewhere[1], "");
    close(fd);
    close(otherfd);
    close(beyond[1]);
    close(elsewhere[1]);

    std::string base = "http://127.0.0.1:" + std::to_string(port) + "/api";
    Value res = redirectClient(base, Value::undef());

    kill(origin, SIGTERM);
    kill(other, SIGTERM);
    waitpid(origin, nullptr, 0);
    waitpid(other, nullptr, 0);

    std::string away;
    std::string again;
    int reached = redirectLines(elsewhere[0], away);
    int after = redirectLines(beyond[0], again);
    close(elsewhere[0]);
    close(beyond[0]);
    followed += reached + after;

    bool failed = !okOf(res) && contains(errOf(res), redirectWant(m.status, base));
    refused += failed ? 1 : 0;
    if (!failed || 0 < reached || 0 < after) {
      allowed.push_back(std::to_string(m.status) + " to " + location + ": other origin got [" +
        away + "], origin got [" + again + "], ended: " + errOf(res));
    }
  }

  std::printf("secrets: exchange refused %d redirect(s), %d followed\n", refused, followed);
  for (const auto& a : allowed) ASSERT_TRUE(false, "redirect: " + a);
  ASSERT_EQ(refused, (int)MOVED.size(), "redirect: every case is a failed exchange");
  ASSERT_EQ(followed, 0, "redirect: nothing followed a refused exchange");
}

#endif

// No exchange client is compiled: the caller's system.fetch is the one
// transport, and it is handed the redirect rule.
static void redirectSystemFetch() {
  const std::string base = "http://api.test/api";
  int refused = 0;
  int followed = 0;
  for (const Moved& m : MOVED) {
    std::vector<std::string> urls;
    std::vector<std::string> modes;
    std::string location = m.away ? "http://other.test/api/auth/token" : "/api/moved/token";
    vs::Injector fn = [&](vs::Injection&, const Value& args, const std::string&,
                          const Value&) -> Value {
      urls.push_back(as_str(vs::getelem(args, Value(int64_t(0)))));
      modes.push_back(as_str(getp(vs::getelem(args, Value(int64_t(1))), "redirect")));
      return vmap({{"status", Value(m.status)},
                   {"headers", vmap({{"location", Value(location)}})},
                   {"body", Value(std::string(""))}});
    };
    Value res = redirectClient(base, Value(fn));
    bool failed = !okOf(res) && contains(errOf(res), redirectWant(m.status, base));
    refused += failed ? 1 : 0;
    followed += urls.empty() ? 0 : (int)urls.size() - 1;
    std::string label = std::to_string(m.status) + " to " + location + ": ";
    ASSERT_EQ((int)urls.size(), 1, label + "system.fetch is called once");
    ASSERT_EQ(urls.empty() ? std::string() : urls[0], base + "/auth/token", label + "with the exchange's url");
    ASSERT_EQ(modes.empty() ? std::string() : modes[0], std::string("manual"), label + "redirect: manual");
    ASSERT_TRUE(failed, label + errOf(res));
  }
  std::printf("secrets: exchange refused %d redirect(s), %d followed\n", refused, followed);
  ASSERT_EQ(refused, (int)MOVED.size(), "redirect: every case is a failed exchange");
  ASSERT_EQ(followed, 0, "redirect: nothing followed a refused exchange");
}

static void t_exchange_redirect_refused() {
#if !defined(_WIN32)
  if (!featurePlugins("secrets").empty()) {
    redirectListeners();
    return;
  }
#endif
  redirectSystemFetch();
}

// The option through the caller's system.fetch, the one transport whose
// answer carries a Location in every cpp build.
static void t_exchange_redirect_same_origin() {
  const std::string base = "http://api.test/api";
  const std::string sent = " POST manual {\"refresh_token\":\"REFRESH01\"}";
  const std::string asked = base + "/auth/token" + sent;
  // The url the exchange is asked again at, empty when refused; a Location of
  // a query alone keeps the path that answered.
  struct Case {
    int status;
    std::string location;
    std::string next;
  };
  const std::vector<Case> cases = {
    {307, "/api/moved/token", base + "/moved/token"},
    {308, "http://api.test/api/moved/token", base + "/moved/token"},
    {307, "?step=2", base + "/auth/token?step=2"},
    {307, "http://other.test/api/auth/token", ""},
    {302, "/api/moved/token", ""},
    {307, "/api/auth/token", ""}};

  int followed = 0;
  int refused = 0;
  int elsewhere = 0;
  size_t looped = 0;
  std::vector<std::string> wrong;

  for (const Case& c : cases) {
    std::vector<std::string> calls;
    vs::Injector fn = [&](vs::Injection&, const Value& args, const std::string&,
                          const Value&) -> Value {
      std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
      Value fd = vs::getelem(args, Value(int64_t(1)));
      if (0 != url.rfind("http://api.test/", 0)) elsewhere++;
      if (base + "/thing" == url.substr(0, url.find('?'))) {
        return fhResponse(200, vmap({{"ok", Value(true)}}), Value::undef());
      }
      calls.push_back(url + " " + as_str(getp(fd, "method")) + " " +
                      as_str(getp(fd, "redirect")) + " " + as_str(getp(fd, "body")));
      if (base + "/auth/token" != url) {
        return fhResponse(200, vmap({{"access_token", Value(std::string("MOVED01"))}}), Value::undef());
      }
      return vmap({{"status", Value(c.status)},
                   {"headers", vmap({{"location", Value(c.location)}})},
                   {"body", Value(std::string(""))}});
    };
    Value res = redirectClient(base, Value(fn), "same-origin");

    bool loop = "/api/auth/token" == c.location;
    if (loop) looped = calls.size();
    bool follows = !c.next.empty();
    std::vector<std::string> want = follows ? std::vector<std::string>{asked, c.next + sent}
      : std::vector<std::string>(loop ? std::max<size_t>(calls.size(), 1) : 1, asked);
    bool failed = !okOf(res) && contains(errOf(res), redirectWant(c.status, base));
    if (calls == want && (follows ? okOf(res) : failed)) {
      (follows ? followed : refused)++;
    } else {
      std::string seen;
      for (const auto& call : calls) seen += "[" + call + "]";
      wrong.push_back(std::to_string(c.status) + " to " + c.location + ": " + errOf(res) + " " + seen);
    }
  }

  std::printf("secrets: exchange opt-in followed %d redirect(s) on its own origin, refused %d, "
              "%d elsewhere\n", followed, refused, elsewhere);
  for (const auto& w : wrong) ASSERT_TRUE(false, "same-origin: " + w);
  ASSERT_EQ(elsewhere, 0, "same-origin: the exchange reached another origin");
  ASSERT_EQ(followed, 3, "same-origin: every redirect on the origin followed");
  ASSERT_EQ(refused, 3, "same-origin: every other redirect refused");
  ASSERT_EQ(looped, (size_t)6, "same-origin: a redirect to itself is followed five times");
}

// ---- the client-credentials grant -----------------------------------------
//
// A form body, the client's own Basic credentials, and the token renewed on
// a refusal or once its life is spent.

static const std::string GRANT = "grant_type=client_credentials";
static const std::string CLIENTID = "CLIENT01";
// Each half is form-encoded before the pair is joined: the colon, the slash
// and the space must not reach the Basic value as they are.
static const std::string CLIENTSECRET = "S3CR:ET/01 x";

// A custom store, so the options the caller set do not carry the pair.
static Value grantOpts(const Value& more = Value::undef()) {
  vs::Injector fn = [](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    std::string name = as_str(vs::getelem(args, Value(int64_t(0))));
    if ("client.id" == name) return Value(CLIENTID);
    if ("client.secret" == name) return Value(CLIENTSECRET);
    return Value::undef();
  };
  Value store = vmap({{"kind", Value(std::string("custom"))}, {"lookup", Value(fn)}});
  Value x = exchangeOn(vmap({{"grant", Value(std::string("client_credentials"))}}));
  if (more.is_map()) for (const auto& kv : *more.as_map()) map_put(x, kv.first, kv.second);
  return secretsOpts(vlist({store}), vmap({{"exchange", x}}));
}

// The index in the recorder of the i-th API call, or of the first refresh.
static size_t apiCall(const Rec& rec, size_t i) {
  for (size_t k = 0; k < rec.calls.size(); k++) {
    if (std::string::npos == rec.url(k).find(rec.tokenpath) && 0 == i--) return k;
  }
  return rec.calls.size();
}

static size_t tokenCall(const Rec& rec) {
  for (size_t k = 0; k < rec.calls.size(); k++) {
    if (std::string::npos != rec.url(k).find(rec.tokenpath)) return k;
  }
  return rec.calls.size();
}

// Where a declared exchange refreshes, as the recorder marks a refresh: its URL's
// path, else the default.
static std::string tokenPath(const Value& exchange) {
  std::string url = as_str(getp(exchange, "url"));
  size_t rest = url.find("://");
  size_t at = std::string::npos == rest ? std::string::npos : url.find('/', rest + 3);
  if (std::string::npos == at) return "/auth/token";
  return url.substr(at, url.find_first_of("?#", at) - at);
}

// The form codec's serialisation of one value, as the grant body carries it.
static std::string formPart(const std::string& in) {
  std::string out;
  for (unsigned char c : in) {
    if (('0' <= c && c <= '9') || ('A' <= c && c <= 'Z') || ('a' <= c && c <= 'z') ||
        '*' == c || '-' == c || '.' == c || '_' == c) {
      out += static_cast<char>(c);
    } else if (' ' == c) {
      out += '+';
    } else {
      char hex[4];
      std::snprintf(hex, sizeof(hex), "%%%02X", c);
      out += hex;
    }
  }
  return out;
}

// Every refresh was the grant: this form body, and the client's own Basic
// credentials. Answers the refreshes counted.
static int granted(const Rec& rec, const std::string& body, const std::string& pair,
                   const std::string& what) {
  int refreshed = 0;
  for (size_t i = 0; i < rec.calls.size(); i++) {
    if (!contains(rec.url(i), rec.tokenpath)) continue;
    Value fd = getp(rec.calls[i], "fetchdef");
    Value headers = getp(fd, "headers");
    ASSERT_EQ(as_str(getp(headers, "content-type")), std::string("application/x-www-form-urlencoded"), what);
    ASSERT_EQ(as_str(getp(headers, "authorization")), "Basic " + util::cleanBase64(pair), what);
    ASSERT_EQ(rec.body(i), body, what);
    ASSERT_EQ(as_str(getp(fd, "redirect")), std::string("manual"), what);
    ASSERT_EQ_VAL(getp(fd, "timeout"), Value(30000), what);
    refreshed++;
  }
  return refreshed;
}

static void t_exchange_client_credentials() {
  const std::string pair = "CLIENT01:S3CR%3AET%2F01+x";
  int refreshed = 0;
  int refusal = 0;
  int expiry = 0;
  int getonly = 0;
  int leaks = 0;

  // The grant posts a form body with Basic client authentication, and the
  // request carries the token.
  auto rec = std::make_shared<Rec>();
  auto client = liveClient(rec, grantOpts(),
                           vmap({{"client", vmap({{"scope", Value(std::string("payments:read accounts"))}})}}));
  Value res = direct(client);
  ASSERT_TRUE(okOf(res), "grant: the request succeeds: " + errOf(res));
  ASSERT_EQ(rec->token, 1, "grant: one refresh");
  refreshed += granted(*rec, GRANT + "&scope=payments%3Aread+accounts", pair, "grant: with a scope");
  ASSERT_EQ(rec->api, 1, "grant: one API call");
  ASSERT_EQ(rec->auth(1), expectAuth(client.get(), "ACCESS01"), "grant: the request carries the token");

  // Without a scope the body is the grant alone, and a token with a life
  // serves the next request.
  rec = std::make_shared<Rec>();
  rec->expires = 3600;
  client = liveClient(rec, grantOpts());
  direct(client);
  direct(client, "/next");
  ASSERT_EQ(rec->token, 1, "grant: a token still in its life is not refreshed");
  refreshed += granted(*rec, GRANT, pair, "grant: without a scope");
  ASSERT_EQ(rec->auth(2), expectAuth(client.get(), "ACCESS01"), "grant: the token serves the next request");

  // An explicit client.id and client.secret win over the chain.
  Value explicitPair = vmap({{"client", vmap({{"id", Value(std::string("EXPLICITID01"))},
                                              {"secret", Value(std::string("EXPLICITSECRET01"))}})}});
  // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
  Value exchange = Value::undef();
  Value pairOpts = withCred(vmap({{"base", Value(std::string("http://api.test"))}}), explicitPair);
  for (const Value& scheme : sdktest::setSchemes(sdktest::setOf(sdktest::atPath(pairOpts)))) {
    if (exchange.is_undef() && getp(scheme, "exchange").is_map()) exchange = getp(scheme, "exchange");
  }
  rec = std::make_shared<Rec>();
  rec->tokenpath = tokenPath(exchange);
  client = liveClient(rec, grantOpts(), explicitPair);
  res = direct(client);
  ASSERT_TRUE(okOf(res), "grant: explicit client credentials, the request succeeds: " + errOf(res));
  ASSERT_EQ(rec->token, 1, "grant: explicit client credentials, one refresh");
  std::string xurl = as_str(getp(exchange, "url"));
  if (!xurl.empty()) {
    ASSERT_EQ(rec->url(tokenCall(*rec)), xurl,
              "grant: explicit client credentials, the refresh goes to the declared exchange");
  }
  std::string xscope = as_str(getp(exchange, "scope"));
  refreshed += granted(*rec, GRANT + (xscope.empty() ? "" : "&scope=" + formPart(xscope)),
                    "EXPLICITID01:EXPLICITSECRET01", "grant: explicit client credentials");
  auto f = SecretsFeature::of(client.get());
  auto chain = nullptr == f ? nullptr : f->chain();
  ASSERT_NOTNULL(chain, "grant: the chain built");
  if (chain) {
    ASSERT_EQ(chain->getfrom("options", "client.id"), std::string("EXPLICITID01"),
              "grant: the explicit client id is the options store's");
  }

  // A 401 refreshes the token with the grant and retries the request.
  rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  client = liveClient(rec, grantOpts());
  res = direct(client);
  ASSERT_TRUE(okOf(res), "grant 401: the retried request succeeds: " + errOf(res));
  ASSERT_EQ(rec->token, 2, "grant 401: a second refresh");
  refreshed += granted(*rec, GRANT, pair, "grant 401: the refreshes");
  ASSERT_EQ(rec->api, 2, "grant 401: the request was retried");
  // calls: token, api(401), token, api(200)
  ASSERT_EQ(rec->auth(3), expectAuth(client.get(), "ACCESS02"), "grant 401: the retry carries the new token");
  refusal++;

  // A token past its expires_in is renewed before it is sent.
  rec = std::make_shared<Rec>();
  rec->expires = 1;
  client = liveClient(rec, grantOpts());
  direct(client);
  int before = rec->token;
  std::this_thread::sleep_for(std::chrono::milliseconds(1100));
  direct(client);
  ASSERT_TRUE(rec->token > before, "grant expiry: an expired token went out instead of a new one");
  refreshed += granted(*rec, GRANT, pair, "grant expiry: the refreshes");
  ASSERT_EQ(rec->api, 2, "grant expiry: the renewal waited for no refusal");
  ASSERT_EQ(rec->auth(rec->calls.size() - 1),
            expectAuth(client.get(), "ACCESS0" + std::to_string(rec->token)),
            "grant expiry: the renewed token is sent");
  expiry++;

  // No client credentials anywhere is an error, not an unauthenticated call.
  rec = std::make_shared<Rec>();
  client = liveClient(rec, secretsOpts(vlist({}), vmap({{"exchange",
    exchangeOn(vmap({{"grant", Value(std::string("client_credentials"))}}))}})));
  res = direct(client);
  ASSERT_FALSE(okOf(res), "grant: no client credentials fails the request");
  ASSERT_TRUE(contains(errOf(res), "no client credentials: the provider chain has no 'client.id'"),
              "grant: with the feature's own message: " + errOf(res));
  ASSERT_EQ((int)rec->calls.size(), 0, "grant: nothing went out without the client credentials");

  // A GET-only run refuses the refresh before anything is sent. No
  // system.fetch: a supplied one is the caller's, and is not guarded.
  // Nothing listens on port 9, so a refresh the guard let through fails there.
#if defined(_WIN32)
  _putenv_s("VOXGIG_GETONLY_GUARD", "TRUE");
#else
  setenv("VOXGIG_GETONLY_GUARD", "TRUE", 1);
#endif
  auto guarded = std::make_shared<ProjectNameSDK>(keyedOr(sdktest::atPath(vmap({
    {"base", Value(std::string("http://127.0.0.1:9/api"))},
    {"feature", vmap({{"secrets", grantOpts()}})}}))));
  res = direct(guarded);
#if defined(_WIN32)
  _putenv_s("VOXGIG_GETONLY_GUARD", "");
#else
  unsetenv("VOXGIG_GETONLY_GUARD");
#endif
  ASSERT_FALSE(okOf(res), "grant: a GET-only run fails the request");
  ASSERT_TRUE(contains(errOf(res), "[GET-ONLY GUARD] blocked POST /api/auth/token"),
              "grant: a GET-only run refuses the refresh before anything is sent: " + errOf(res));
  getonly++;

  // The client credentials stay in the feature: the options and an error
  // hold none of them. Refreshed, refused, and the second refresh fails: the
  // refusal is the answer. Then the first refresh fails.
  rec = std::make_shared<Rec>();
  rec->script = {401, 401};
  rec->tokenfail = 2;
  client = liveClient(rec, grantOpts());
  Value failed = direct(client);
  ASSERT_EQ(rec->token, 2, "grant: refreshed, then the second refresh failed");
  ASSERT_FALSE(okOf(failed), "grant: the refusal is the answer");

  auto brokenrec = std::make_shared<Rec>();
  brokenrec->tokenfail = 1;
  Value broken = direct(liveClient(brokenrec, grantOpts()));
  ASSERT_FALSE(okOf(broken), "grant: a failed first refresh fails the request");
  ASSERT_TRUE(contains(errOf(broken), "token exchange failed: 500"), "grant: with the exchange's message");

  const std::string basic = util::cleanBase64(pair);
  std::vector<std::string> surfaces = {
    Struct::stringify(client->options()),
    Struct::stringify(failed),
    Struct::stringify(broken),
    errOf(broken),
    as_str(util::clean(client->rootctx, Value("id " + CLIENTID + ", secret " + CLIENTSECRET +
                                             ", basic " + basic))),
  };
  for (const auto& surface : surfaces) {
    if (contains(surface, CLIENTID) || contains(surface, CLIENTSECRET) || contains(surface, basic)) {
      leaks++;
    }
  }
  ASSERT_EQ(leaks, 0, "grant: no client credential is carried out");

  std::printf("secrets: client credentials grant refreshed %d token(s), renewed %d on a refusal and %d "
              "on expiry, refused %d under GET-only, %d leak(s)\n",
              refreshed, refusal, expiry, getonly, leaks);
}

// ---- auth off ----------------------------------------------------------------

// Off by the config where it declares no auth, else by `auth: null`: either
// way the feature places no credential, refreshes no token and retries nothing.
// The credential prepareAuth places, or a header or URL holding a secret.
static bool carries(const Rec& rec, size_t i) {
  static const std::vector<std::string> SECRETS = {"OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"};
  if (rec.hasAuth(i)) return true;
  for (const auto& secret : SECRETS) {
    if (contains(rec.url(i), secret)) return true;
  }
  Value headers = getp(getp(rec.calls[i], "fetchdef"), "headers");
  if (!headers.is_map()) return false;
  for (const auto& kv : *headers.as_map()) {
    std::string v = as_str(kv.second);
    for (const auto& secret : SECRETS) {
      if (contains(v, secret)) return true;
    }
  }
  return false;
}

// An unnamed exchange names its secret as with auth on, by the scheme's
// credential option, or not at all where the API declares no scheme.
static void t_auth_off() {
  bool declared = getp(sdktest::atHome(getp(sharedConfig(), Value("options"))), Value("auth")).is_map();
  int sent = 0;
  int credentials = 0;
  int refreshed = 0;
  int unnamed = 0;

  for (int scenario = 0; scenario < 5; scenario++) {
    auto rec = std::make_shared<Rec>();
    Value fopts = secretsOpts(Value::undef());
    Value extra = vmap();
    if (0 == scenario) {
      fopts = secretsOpts(vlist({memoryProvider(credEnv(), "OFFKEY01")}));
    } else if (1 == scenario) {
      withCred(extra, cred("OFFKEY02"));
    } else if (2 == scenario) {
      rec->script = {401};
      fopts = secretsOpts(vlist({memoryProvider(credEnv(), "OFFREFRESH01")}),
                          vmap({{"exchange", exchangeOn()}}));
    } else if (3 == scenario) {
      rec->script = {401};
      fopts = secretsOpts(vlist(), vmap({{"exchange", exchangeOn()}}));
      map_put(extra, "refresh", Value("OFFREFRESH01"));
    } else {
      rec->script = {401};
      fopts = secretsOpts(vlist(), vmap({{"exchange", exchangeOn(vmap({{"grant", Value("client_credentials")}}))}}));
      map_put(extra, "client", vmap({{"id", Value("OFFKEY01")}, {"secret", Value("OFFKEY02")}}));
    }
    if (declared) map_put(extra, "auth", vmap({{"active", Value(false)}}));

    auto client = liveClient(rec, fopts, extra);
    direct(client);

    ASSERT_EQ(rec->api, 1, "auth off: one request, not retried");
    ASSERT_EQ(rec->token, 0, "auth off: no token refreshed");
    ASSERT_FALSE(carries(*rec, rec->calls.size() - 1), "auth off: no credential sent");
    auto f = SecretsFeature::of(client.get());
    ASSERT_TRUE(nullptr != f, "auth off: the feature is installed");
    if (f) ASSERT_EQ(f->credential(), std::string(""), "auth off: nothing resolved");

    for (size_t i = 0; i < rec->calls.size(); i++) {
      if (!contains(rec->url(i), rec->tokenpath) && carries(*rec, i)) credentials++;
    }
    sent += rec->api;
    refreshed += rec->token;
    if (3 <= scenario) unnamed++;
  }

  std::printf("secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)\n",
              declared ? "option" : "config", sent, credentials, refreshed);
  std::printf("secrets: auth off with an unnamed exchange: %d client(s) built\n", unnamed);
}

// A list call through the whole pipeline: the auth step, the secrets transport
// and the result step. Returns the message the call fails with.
static std::string refusal(std::shared_ptr<ProjectNameSDK> client) {
  UtilityPtr utility = client->getUtility();
  CtxSpec cs;
  cs.setOpname("list");
  cs.point = vmap({{"parts", vlist()}, {"args", vmap({{"params", vlist()}})}, {"params", vlist()},
                   {"alias", vmap()}, {"transform", vmap()}});
  CtxPtr ctx = utility->makeContext(cs, client->getRootCtx());
  utility->makeSpec(ctx);
  utility->makeRequest(ctx);
  utility->makeResponse(ctx);
  return ctx->result && ctx->result->err ? ctx->result->err->getMessage() : std::string("");
}

static bool bare(const std::string& msg) {
  const std::string at = "request: 401: ";
  size_t i = msg.find(at);
  return std::string::npos != i && std::string::npos == msg.find(':', i + at.size());
}

// With the feature active the auth step leaves no mark, since the
// credential is placed later, at the transport: a refusal reads as the
// server sent it.
static void t_refusal_reads_bare() {
  int seen[3] = {0, 0, 0};

  auto rec = std::make_shared<Rec>();
  rec->script = {401};
  auto client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "BAREKEY01")})));
  std::string msg = refusal(client);
  ASSERT_TRUE(bare(msg), "bare: resolved: expected a bare message, got: " + msg);
  ASSERT_EQ(rec->auth(0), expectAuth(client.get(), "BAREKEY01"), "bare: resolved: the chain's key was sent");
  if (bare(msg)) seen[0]++;

  rec = std::make_shared<Rec>();
  rec->script = {401, 401};
  client = liveClient(rec, secretsOpts(vlist({memoryProvider(credEnv(), "BAREREFRESH01")}),
                                       vmap({{"exchange", exchangeOn()}})));
  msg = refusal(client);
  ASSERT_TRUE(bare(msg), "bare: refreshed: expected a bare message, got: " + msg);
  ASSERT_EQ(rec->token, 2, "bare: refreshed: the first refresh and one on the refusal");
  ASSERT_EQ(rec->api, 2, "bare: refreshed: retried once");
  // calls: token, api(401), token, api(401)
  ASSERT_EQ(rec->auth(3), expectAuth(client.get(), "ACCESS02"), "bare: refreshed: the retry's token");
  if (bare(msg)) seen[1]++;

  rec = std::make_shared<Rec>();
  rec->script = {401};
  client = liveClient(rec, secretsOpts(vlist({memoryProvider("OTHER", "X")})));
  msg = refusal(client);
  ASSERT_TRUE(bare(msg), "bare: none: expected a bare message, got: " + msg);
  ASSERT_FALSE(rec->hasAuth(0), "bare: none: nothing resolved, yet a credential went out");
  if (bare(msg)) seen[2]++;

  std::printf("secrets: 401 bare with a resolved credential: %d, after a refresh: %d, with none: %d\n",
              seen[0], seen[1], seen[2]);
}

// ---- an answer the feature does not hand on is let go, once ----------------

struct LetGo {
  std::vector<int> status;
  std::vector<std::string> location;
  std::vector<std::string> seen;
  std::vector<std::shared_ptr<int>> released;
};

// Answers each call by the script, with a stream that counts its let-go.
static Value letGoFetch(std::shared_ptr<LetGo> g) {
  vs::Injector fn = [g](vs::Injection&, const Value& args, const std::string&,
                        const Value&) -> Value {
    size_t n = std::min(g->seen.size(), g->status.size() - 1);
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    size_t host = url.find("://");
    size_t path = std::string::npos == host ? std::string::npos : url.find('/', host + 3);
    std::string at = std::string::npos == path ? url : url.substr(path);
    g->seen.push_back(std::to_string(g->status[n]) + " " + at.substr(0, at.find('?')));
    auto count = std::make_shared<int>(0);
    g->released.push_back(count);
    Value headers = n < g->location.size() && !g->location[n].empty()
      ? vmap({{"location", Value(g->location[n])}}) : Value::undef();
    Value res = fhResponse(g->status[n], vmap({{"access_token", Value(std::string("ACCESS01"))}}),
                           headers);
    map_put(res, "stream", Value(vs::Injector([count](vs::Injection&, const Value& arg,
                                                      const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) (*count)++;
      return Value::undef();
    })));
    return res;
  };
  return Value(fn);
}

static std::string letGoLine(const LetGo& g) {
  std::string out;
  for (size_t i = 0; i < g.seen.size(); i++) {
    out += (0 < i ? ", " : "") + g.seen[i] + ": " + std::to_string(*g.released[i]);
  }
  return out;
}

static void letGoDirect(std::shared_ptr<LetGo> g, Value secretsopts, const Value& extra) {
  map_put(secretsopts, "active", Value(true));
  Value opts = vmap({
    {"base", Value(std::string("http://api.test"))},
    // The project may give every client a prefix, which the paths below leave out.
    {"path", vmap({{"prefix", Value(std::string(""))}})},
    {"system", vmap({{"fetch", letGoFetch(g)}})},
    {"feature", vmap({{"secrets", secretsopts}})}});
  withCred(opts, extra);
  direct(std::make_shared<ProjectNameSDK>(keyedOr(sdktest::atPath(opts))));
}

static void t_exchange_answers_let_go() {
  auto retried = std::make_shared<LetGo>();
  retried->status = {200, 401, 200, 200};
  letGoDirect(retried, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                   vmap({{"exchange", exchangeOn()}})), Value::undef());
  ASSERT_EQ(letGoLine(*retried),
            std::string("200 /auth/token: 0, 401 /thing: 1, 200 /auth/token: 0, 200 /thing: 0"),
            "let go: the 401 a token is refreshed for, once");

  auto refused = std::make_shared<LetGo>();
  refused->status = {401, 500};
  letGoDirect(refused, secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                   vmap({{"exchange", exchangeOn()}})), cred("STALE01"));
  ASSERT_EQ(letGoLine(*refused), std::string("401 /thing: 0, 500 /auth/token: 1"),
            "let go: the answer the exchange refuses, once");

  auto moved = std::make_shared<LetGo>();
  moved->status = {307, 200, 200};
  moved->location = {"/auth/moved"};
  letGoDirect(moved, vmap({{"name", Value(std::string("refresh_token"))},
    {"exchange", exchangeOn(vmap({{"url", Value(std::string("http://api.test/auth/token"))},
                                  {"redirect", Value(std::string("same-origin"))}}))}}),
              vmap({{"refresh", Value(std::string("REFRESH01"))}}));
  ASSERT_EQ(letGoLine(*moved), std::string("307 /auth/token: 1, 200 /auth/moved: 0, 200 /thing: 0"),
            "let go: the redirect the exchange follows, once");
}

// The exchange answers 2xx in one shape: a reader alone, data beside it, or
// json. The times that answer is let go, and whether the call succeeds.
static int unreadReleased(const std::string& shape, bool* ok) {
  auto released = std::make_shared<int>(0);
  vs::Injector fn = [released, shape](vs::Injection&, const Value& args, const std::string&,
                                      const Value&) -> Value {
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    if (std::string::npos == url.find("/auth/token")) {
      return fhResponse(200, vmap({{"ok", Value(true)}}), Value::undef());
    }
    Value token = vmap({{"access_token", Value(std::string("ACCESS01"))}});
    Value res = "read by its json" == shape ? fhResponse(200, token, Value::undef())
      : vmap({{"status", Value(200)}, {"statusText", Value(std::string("OK"))}, {"headers", vmap()}});
    if ("data" == shape) map_put(res, "body", token);
    map_put(res, "stream", Value(vs::Injector([released](vs::Injection&, const Value& arg,
                                                         const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) (*released)++;
      return Value::undef();
    })));
    return res;
  };
  Value secretsopts = secretsOpts(vlist({memoryProvider(credEnv(), "REFRESH1")}),
                                  vmap({{"exchange", exchangeOn()}}));
  map_put(secretsopts, "active", Value(true));
  Value opts = vmap({
    {"base", Value(std::string("http://api.test"))},
    {"system", vmap({{"fetch", Value(fn)}})},
    {"feature", vmap({{"secrets", secretsopts}})}});
  withCred(opts, Value::undef());
  *ok = okOf(direct(std::make_shared<ProjectNameSDK>(keyedOr(sdktest::atPath(opts)))));
  return *released;
}

static void t_exchange_unread_answer_let_go() {
  bool ok[3];
  std::string got = "a reader " + std::to_string(unreadReleased("a reader", &ok[0])) +
    ", data " + std::to_string(unreadReleased("data", &ok[1])) +
    ", read by its json " + std::to_string(unreadReleased("read by its json", &ok[2]));
  ASSERT_TRUE(!ok[0] && ok[1] && ok[2], "let go: the token is taken from data or json, not a reader");
  ASSERT_EQ(got, std::string("a reader 1, data 1, read by its json 0"),
            "let go: an exchange answer json does not read, once");
}

// ---- beside a credential the caller set -------------------------------------------

static const std::vector<std::string> STATES = {"option", "empty", "key", "token"};

// A client: the key as its option with the feature off, or the feature on with
// a chain that resolves nothing, the key, or a refresh token that gets one. The
// API answers each request 401.
static std::shared_ptr<ProjectNameSDK> clientIn(std::shared_ptr<Rec> rec, const std::string& state,
                                                const Value& given) {
  rec->script = std::vector<int>(8, 401);
  Value held = "key" == state ? vlist({memoryProvider(credEnv(), "HELDKEY01")})
    : "token" == state ? vlist({memoryProvider(credEnv(), "REFRESH01")}) : vlist();
  Value fopts = "option" == state ? vmap({{"active", Value(false)}})
    : secretsOpts(held, "token" == state ? vmap({{"exchange", exchangeOn()}}) : Value::undef());
  return liveClient(rec, fopts, "option" == state ? withCred(cred("HELDKEY01", "PASS01"), given) : given);
}

// A value that went out as a credential is one the cleaned copies mask.
static bool registered(std::shared_ptr<ProjectNameSDK> client, const std::string& value) {
  Value cleaned = client->getUtility()->clean(client->getRootCtx(), Value(value));
  return std::string::npos == sdktest::vstr(cleaned).find(value);
}

// An operation that declares the scheme's name as an argument, which its match
// gives or not, through the steps it takes to its response.
static void operate(std::shared_ptr<ProjectNameSDK> client, const Value& scheme, const Value& reqmatch) {
  const auto at = sdktest::sentAt(scheme);
  Value arg = vmap({{"name", Value(at.second)}, {"orig", Value(at.second)}, {"kind", Value(at.first)}});
  UtilityPtr utility = client->getUtility();
  CtxSpec cs;
  cs.setOpname("load");
  cs.point = vmap({{"parts", vlist({Value(std::string("thing"))})},
                   {"args", vmap({{"params", vlist()}, {at.first, vlist({arg})}})},
                   {"params", vlist()}, {"alias", vmap()}, {"transform", vmap()}});
  cs.reqmatch = reqmatch;
  CtxPtr ctx = utility->makeContext(cs, client->getRootCtx());
  utility->makeSpec(ctx);
  utility->makeRequest(ctx);
}

// Where the credential goes, as a scheme declares it.
static Value owned() { return sdktest::schemeAt(credIn(), credName()); }

static std::string carried(const Rec& rec, size_t i, const Value& scheme);

static void t_what_a_call_passes_itself_goes_out_as_passed() {
  const Value scheme = owned(), passed = Value(std::string("OWN01"));
  int own = 0, kept = 0;
  for (const std::string& state : STATES) {
    for (const auto& way : sdktest::ways(scheme, "OWN01")) {
      std::string which = "own " + credIn() + ": " + state + ": " + sdktest::vstr(way.second);
      auto rec = std::make_shared<Rec>();
      auto client = clientIn(rec, state, vmap());
      std::vector<sdktest::Way> calls = {{"ctrl", vmap({way})}, way};
      if ("query" == credIn()) {
        calls = {{"query", vmap({{credName(), passed}})}, {"path", Value("/thing?" + credName() + "=OWN01")}};
      }
      for (const auto& call : calls) {
        Value args = vmap({{"path", Value(std::string("/thing"))}, {"method", Value(std::string("GET"))}});
        map_put(args, call.first, call.second);
        client->direct(args);
      }
      // A query argument is not the call's own.
      const bool argued = "query" != credIn();
      if (argued) operate(client, scheme, vmap({{credName(), passed}}));

      ASSERT_EQ(rec->token, 0, which);
      ASSERT_EQ(rec->api, argued ? 3 : 2, which);
      for (int i = 0; i < rec->api; i++) {
        bool stays = "OWN01" == carried(*rec, apiCall(*rec, i), scheme);
        ASSERT_TRUE(stays, which);
        own++;
        if (stays) kept++;
      }
    }
  }
  std::printf("secrets: the call's own %s kept on %d of %d request(s)\n", credIn().c_str(), kept, own);
}

static void t_what_the_client_sets_gives_way_to_a_credential_alone() {
  const Value scheme = owned();
  int sent = 0, replaced = 0;
  std::vector<std::pair<Value, Value>> cases;
  for (const auto& way : sdktest::ways(scheme, "OWN01")) cases.push_back({vmap({way}), Value::undef()});
  // A query argument does as the client's own parameter.
  if ("query" == credIn()) cases.push_back({vmap(), vmap({{credName(), Value(std::string("OWN01"))}})});
  for (bool on : {true, false}) {
    for (const std::string& state : STATES) {
      for (const auto& way : cases) {
        std::string which = "the client's " + credIn() + ": auth " + (on ? "on, " : "off, ") + state + ": " +
          sdktest::vstr(way.first);
        Value given = Struct::clone(way.first);
        if (!on) map_put(given, "auth", vmap({{"active", Value(false)}}));
        auto rec = std::make_shared<Rec>();
        auto client = clientIn(rec, state, given);
        operate(client, scheme, way.second);

        bool refreshed = on && "token" == state;
        bool held = on && "empty" != state;
        ASSERT_EQ(rec->token, refreshed ? 2 : 0, which);
        ASSERT_EQ(rec->api, refreshed ? 2 : 1, which);
        for (int i = 0; i < rec->api; i++) {
          std::string token = refreshed ? "ACCESS0" + std::to_string(i + 1) : std::string("HELDKEY01");
          std::string want = held ? expectAuth(client.get(), token, "option" == state ? "PASS01" : "") : "OWN01";
          ASSERT_EQ(carried(*rec, apiCall(*rec, i), scheme), want, which);
          (held ? replaced : sent)++;
        }
        if (way.second.is_map()) ASSERT_TRUE(held != registered(client, "OWN01"), which);
      }
    }
  }
  std::printf("secrets: the client's %s sent on %d request(s), replaced on %d\n", credIn().c_str(), sent, replaced);
}

// ---- sets -----------------------------------------------------------------------
//
// These cases send real requests through the recorder, not prepare(): this
// port resolves the chain at the transport, where it places each scheme of the set.

struct SetsSeen {
  int records = 0;
  int several = 0;
  int basic = 0;
  int signing = 0;
  int first = 0;
  int refresh = 0;
  int credname = 0;
  int given = 0;
  int scope = 0;
  int again = 0;
  int beside = 0;
  int gave = 0;
  int alone = 0;
};

// The kinds of scheme that refresh a token.
static const std::vector<std::string> REFRESHING = {"client", "refresh"};

using Records = std::vector<std::pair<std::string, std::string>>;

// The name a record is held under in an environment-keyed store.
static std::string envOf(const std::string& id) {
  std::string out;
  for (char c : id) out += '.' == c ? '_' : ascii::upper(c);
  return out;
}

// Whether each record of a set has an environment name of its own.
static bool envApart(const Value& set) {
  std::vector<std::string> ids = sdktest::setIds(set);
  std::vector<std::string> envs;
  for (const std::string& id : ids) {
    if (envs.end() == std::find(envs.begin(), envs.end(), envOf(id))) envs.push_back(envOf(id));
  }
  return envs.size() == ids.size();
}

// A set of several schemes that each send a key as given, passing the check, or undef.
static Value rawSet(const std::function<bool(const Value&)>& check) {
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    bool keys = 1 < held.size();
    for (const Value& scheme : held) keys = keys && sdktest::kinded(scheme, sdktest::RAW);
    if (keys && check(set)) return set;
  }
  return Value::undef();
}

// The feature's options: active, its chain a memory store holding each record
// under its id.
static Value chained(const Records& records) {
  Value values = vmap();
  for (const auto& r : records) map_put(values, envOf(r.first), Value(r.second));
  return vmap({{"active", Value(true)},
               {"providers", vlist({vmap({{"kind", Value(std::string("memory"))}, {"values", values}})})}});
}

// Options holding each value at the path of its option.
static Value holding(const Records& records) {
  Value opts = vmap();
  for (const auto& r : records) sdktest::placeAt(opts, sdktest::pathOf(r.first), Value(r.second));
  return opts;
}

// The set of one scheme of this kind that passes the check, or undef.
static Value loneSet(const std::string& kind, const std::function<bool(const Value&)>& check = nullptr) {
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (1 == held.size() && kind == as_str(getp(held[0], "kind")) && (!check || check(held[0]))) return set;
  }
  return Value::undef();
}

// What call i carried under a scheme, where that scheme places it.
static std::string carried(const Rec& rec, size_t i, const Value& scheme) {
  if (i >= rec.calls.size()) return "";
  Value headers = getp(getp(rec.calls[i], "fetchdef"), "headers");
  return as_str(sdktest::foundAt(rec.url(i), sdktest::headersOf(headers), sdktest::sentAt(scheme)));
}

// The value a scheme places for a credential: a header's prefix, space-joined.
static std::string formed(const Value& scheme, const std::string& value) {
  Value auth = getp(scheme, "auth");
  std::string in = as_str(getp(auth, "in"));
  std::string prefix = in.empty() || "header" == in ? as_str(getp(auth, "prefix")) : "";
  return prefix.empty() ? value : prefix + " " + value;
}

// A client naming a set, not pinned to a key, its options at the paths this
// SDK sets them, the secrets feature's own beside them.
static std::shared_ptr<ProjectNameSDK> setClient(std::shared_ptr<Rec> rec, const std::string& base,
                                                 const Value& set, const Value& given, const Value& fopts) {
  Value opts = vmap({
    {"base", Value(base)},
    {"system", vmap({{"fetch", recFetch(rec)}})},
    {"auth", vmap({{"scheme", getp(set, "name")}})},
    {"feature", vmap({{"secrets", fopts}})}});
  return std::make_shared<ProjectNameSDK>(sdktest::atPath(withCred(given, opts)));
}

static bool sentOk(std::shared_ptr<ProjectNameSDK> client, const std::string& path) {
  Value res = client->direct(vmap({{"path", Value(path)}, {"method", Value(std::string("GET"))}}));
  ASSERT_TRUE(okOf(res), "sets: the request failed: " + errOf(res));
  return okOf(res);
}

// Each record of a set of several schemes is asked of the chain by its own id.
static void setsSeveral(SetsSeen& seen) {
  // Records that meet as environment names are one variable there.
  Value set = rawSet(envApart);
  if (!set.is_map()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends several schemes that each place a key\n";
    return;
  }
  std::vector<std::string> ids = sdktest::setIds(set);
  Records records;
  for (size_t i = 0; i < ids.size(); i++) records.push_back({ids[i], "CHAINED0" + std::to_string(i)});
  auto rec = std::make_shared<Rec>();
  auto client = setClient(rec, "http://api.test", set, vmap(), chained(records));
  if (!sentOk(client, "/")) return;
  for (const Value& scheme : sdktest::setSchemes(set)) {
    std::vector<std::string> own = sdktest::slotIds(scheme);
    size_t at = 0;
    for (size_t i = 0; i < ids.size(); i++) {
      if (!own.empty() && ids[i] == own[0]) at = i;
    }
    ASSERT_EQ(carried(*rec, apiCall(*rec, 0), scheme), formed(scheme, "CHAINED0" + std::to_string(at)),
              as_str(getp(scheme, "name")));
  }
  seen.records += static_cast<int>(ids.size());
  seen.several++;
}

// feature.secrets.name is refused where the chosen set asks for several records.
static void setsNameRefused() {
  Value set = Value::undef();
  for (const Value& each : sdktest::sets()) {
    if (1 < sdktest::setSchemes(each).size() && !set.is_map()) set = each;
  }
  if (!set.is_map()) {
    std::cout << "  SKIP [secrets]: every set of this SDK holds one scheme\n";
    return;
  }
  Value fopts = chained({});
  map_put(fopts, "name", Value(std::string("zzname")));
  std::string code;
  std::string msg;
  try {
    setClient(std::make_shared<Rec>(), "http://api.test", set, vmap(), fopts);
  } catch (const SdkErrorPtr& e) {
    code = e->code;
    msg = e->msg;
  }
  ASSERT_EQ(code, std::string("secrets_name"), msg.empty() ? "a client naming one secret for a set of several schemes was made" : msg);
  ASSERT_TRUE(contains(msg, "'" + as_str(getp(set, "name")) + "'"), msg);
}

// A Basic set asks the chain for its user and its password by their ids.
static void setsBasic(SetsSeen& seen) {
  Value set = loneSet("basic");
  if (!set.is_map()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends HTTP Basic alone\n";
    return;
  }
  Value scheme = sdktest::setSchemes(set)[0];
  std::vector<std::string> ids = sdktest::slotIds(scheme);
  auto rec = std::make_shared<Rec>();
  auto client = setClient(rec, "http://api.test", set, vmap(),
                          chained({{ids[0], "CHAINUSER01"}, {ids[1], "CHAINPASS01"}}));
  if (!sentOk(client, "/")) return;
  ASSERT_EQ(carried(*rec, apiCall(*rec, 0), scheme), formed(scheme, util::cleanBase64("CHAINUSER01:CHAINPASS01")),
            "sets: the Basic pair the chain held");
  seen.records += 2;
  seen.basic++;
}

// The signature a signing set's client sends in the one request it makes, its
// options and its feature's own given.
static std::string signedBy(std::shared_ptr<Rec> rec, const Value& set, const std::string& header, const Value& given,
                            const Value& fopts) {
  size_t at = rec->calls.size();
  Value feature = vmap({{"hmac", vmap({{"active", Value(true)}})}, {"secrets", fopts}});
  if (getp(getp(sharedConfig(), "feature"), "test").is_map()) {
    map_put(feature, "test", vmap({{"active", Value(false)}}));
  }
  Value opts = vmap({
    {"test", vmap({{"active", Value(true)}})},
    {"base", Value(std::string("http://sign.test"))},
    {"path", vmap({{"prefix", Value(std::string(""))}, {"suffix", Value(std::string(""))}})},
    {"auth", vmap({{"scheme", getp(set, "name")}})},
    {"system", vmap({{"fetch", recFetch(rec)}, {"now", Value(1664932648.0)},
                     {"nonce", Value(std::string("n0"))}})},
    {"feature", feature}});
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(withCred(given, opts)));
  client->direct(vmap({{"method", Value(std::string("GET"))}, {"path", Value(std::string("/thing"))}}));
  if (at >= rec->calls.size()) return "";
  return as_str(getp(getp(getp(rec->calls[at], "fetchdef"), "headers"), header));
}

// The signer asks the chain for its key by each record's id.
static void setsSigning(SetsSeen& seen) {
  Value set = loneSet("hmac");
  if (!set.is_map() || !getp(getp(sharedConfig(), "feature"), "hmac").is_map()) {
    std::cout << "  SKIP [secrets]: no set of this SDK signs alone with the hmac feature generated\n";
    return;
  }
  Value scheme = sdktest::setSchemes(set)[0];
  std::vector<std::string> ids = sdktest::slotIds(scheme);
  std::string header = as_str(getp(getp(scheme, "hmac"), "header"));
  if (header.empty()) header = "authorization";
  for (auto& c : header) c = ascii::lower(c);
  Records records = {{ids[0], "SIGNID01"}, {ids[1], "SIGNSECRET01"}};
  auto rec = std::make_shared<Rec>();
  std::string given = signedBy(rec, set, header, holding(records), vmap({{"active", Value(false)}}));
  std::string chain = signedBy(rec, set, header, vmap(), chained(records));
  // With the exchange on, the set has no scheme to place a refreshed token: it
  // refreshes none, and its request goes out signed as before.
  Value keyed = holding(records);
  map_put(keyed, "refresh", Value(std::string("REFRESH01")));
  std::string exchanged = signedBy(rec, set, header, keyed,
                                   vmap({{"active", Value(true)}, {"exchange", vmap({{"active", Value(true)}})}}));
  ASSERT_TRUE(!given.empty(), "sets: the signer signed nothing with its key given");
  ASSERT_EQ(chain, given, "sets: the signature from the chain's key");
  ASSERT_EQ(exchanged, given, "sets: with the exchange on, the signing set did not sign as without it");
  int beside = 0;
  for (const Value& call : rec->calls) {
    Value headers = getp(getp(call, "fetchdef"), "headers");
    if (!headers.is_map()) continue;
    for (const auto& kv : *headers.as_map()) {
      std::string name = sdktest::spellings(kv.first)[0];
      bool credential = "authorization" == name;
      for (const char* held : {"SIGNID01", "SIGNSECRET01", "ACCESS"}) {
        credential = credential || contains(as_str(kv.second), held);
      }
      if (!credential || header == name) continue;
      ASSERT_TRUE(false, "sets: a credential header went out beside the signature: " + kv.first);
      beside++;
    }
  }
  ASSERT_EQ(rec->calls.size(), size_t(3), "sets: one request of each signing client");
  std::printf("secrets: signed %zu request(s) in %s, %d credential header(s) beside it\n",
              rec->calls.size(), header.c_str(), beside);
  seen.records += 2;
  seen.signing++;
}

// What the one request of a client of a set carries under a scheme and under
// others, with what the caller set and a chain that holds these options.
static std::string called(const Value& set, const Value& scheme, const sdktest::Way& way,
                          const std::vector<std::string>& ids, const std::vector<Value>& others = {}) {
  Records records;
  for (const std::string& id : ids) records.push_back({id, "CHAINED01"});
  auto rec = std::make_shared<Rec>();
  operate(setClient(rec, "http://api.test", set, vmap({way}), chained(records)), scheme, Value::undef());
  ASSERT_EQ(rec->api, 1, sdktest::vstr(way.second));
  for (const Value& other : others) {
    ASSERT_EQ(carried(*rec, apiCall(*rec, 0), other), formed(other, "CHAINED01"), sdktest::vstr(way.second));
  }
  return carried(*rec, apiCall(*rec, 0), scheme);
}

// As the auth step has it for the options' own credentials: what the caller
// sets stands in for the scheme it names, and under the first set's name
// gives way to another set the chain resolves.
static void setsBeside(SetsSeen& seen) {
  const std::string caller = "CALLER01";
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> first = all.empty() ? std::vector<Value>{} : sdktest::placers(all[0]);
  bool leaves = false;
  for (const Value& set : all) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (held.empty() || !envApart(set) ||
        !std::all_of(held.begin(), held.end(), [](const Value& s) { return sdktest::kinded(s, sdktest::RAW); })) {
      continue;
    }
    const std::string which = as_str(getp(set, "name"));
    for (size_t i = 0; 1 < held.size() && i < held.size(); i++) {
      std::vector<Value> rest = held;
      rest.erase(rest.begin() + static_cast<std::ptrdiff_t>(i));
      std::vector<std::string> ids;
      for (const Value& other : rest) {
        for (const std::string& id : sdktest::slotIds(other)) ids.push_back(id);
      }
      for (const auto& way : sdktest::ways(held[i], caller)) {
        ASSERT_EQ(called(set, held[i], way, ids, rest), caller, which);
        seen.beside++;
      }
      leaves = true;
    }

    if (sdktest::sharesName(first, held)) continue;
    for (const Value& scheme : first) {
      for (const auto& way : sdktest::ways(scheme, caller)) {
        ASSERT_EQ(called(set, scheme, way, sdktest::setIds(set)), std::string(), which + ": beside the set");
        seen.gave++;
        ASSERT_EQ(called(set, scheme, way, {}), caller, which);
        seen.alone++;
      }
      leaves = true;
    }
  }
  if (!leaves) std::cout << "  SKIP [secrets]: no set of this SDK leaves a name for the caller to set\n";
}

// A client scheme spends the caller's token first, then refreshes with its declared exchange.
static void setsClient(SetsSeen& seen) {
  Value set = loneSet("client", [](const Value& scheme) { return getp(scheme, "exchange").is_map(); });
  if (!set.is_map()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends a client credentials scheme with a declared exchange\n";
    return;
  }
  Value scheme = sdktest::setSchemes(set)[0];
  Value exchange = getp(scheme, "exchange");
  Value slot = getp(scheme, "slot");
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  rec->tokenpath = tokenPath(exchange);
  Value fopts = vmap({{"active", Value(true)}, {"providers", vlist()},
                      {"exchange", vmap({{"active", Value(true)}})}});
  auto client = setClient(rec, "http://grant.test/api", set,
    holding({{as_str(getp(slot, "token")), "CALLER01"}, {as_str(getp(slot, "id")), "CLIENT01"},
             {as_str(getp(slot, "secret")), "SECRET01"}}), fopts);
  if (!sentOk(client, "/thing")) return;
  ASSERT_EQ(rec->api, 2, "sets: the refused request and its retry");
  ASSERT_EQ(carried(*rec, apiCall(*rec, 0), scheme), formed(scheme, "CALLER01"), "sets: the caller's token went first");
  ASSERT_EQ(carried(*rec, apiCall(*rec, 1), scheme), formed(scheme, "ACCESS01"), "sets: the retry carried the refreshed token");
  ASSERT_EQ(rec->token, 1, "sets: one refresh, on the refusal");
  size_t at = tokenCall(*rec);
  if (getp(exchange, "url").is_string()) {
    ASSERT_EQ(rec->url(at), as_str(getp(exchange, "url")), "sets: refreshed where the scheme declares");
  }
  std::string body = rec->body(at);
  ASSERT_TRUE(0 == body.rfind("grant_type=client_credentials", 0), body);
  ASSERT_EQ(as_str(getp(getp(getp(rec->calls[at], "fetchdef"), "headers"), "authorization")),
            "Basic " + util::cleanBase64("CLIENT01:SECRET01"), "sets: the client's own Basic pair");
  seen.first++;
}

// The refresh token a refresh set's exchange sent, the chain holding these records.
static std::string refreshedWith(const Value& set, const Records& records) {
  Value scheme = sdktest::setSchemes(set)[0];
  Value exchange = getp(scheme, "exchange");
  auto rec = std::make_shared<Rec>();
  rec->script = {401, 200};
  rec->tokenpath = tokenPath(exchange);
  Value fopts = chained(records);
  map_put(fopts, "exchange", vmap({{"active", Value(true)}}));
  auto client = setClient(rec, "http://grant.test/api", set,
                          holding({{as_str(getp(getp(scheme, "slot"), "token")), "CALLER01"}}), fopts);
  if (!sentOk(client, "/thing")) return "";
  ASSERT_EQ(rec->api, 2, "sets: the refused request and its retry");
  ASSERT_EQ(carried(*rec, apiCall(*rec, 0), scheme), formed(scheme, "CALLER01"), "sets: the caller's token went first");
  ASSERT_EQ(carried(*rec, apiCall(*rec, 1), scheme), formed(scheme, "ACCESS01"), "sets: the retry carried the refreshed token");
  ASSERT_EQ(rec->token, 1, "sets: one refresh, on the refusal");
  std::string field = as_str(getp(exchange, "request"));
  return as_str(getp(vs::parse_json(rec->body(tokenCall(*rec))), field.empty() ? "refresh_token" : field));
}

// A refresh scheme asks the chain for its refresh token by that record's id,
// and where the chain holds it under the credential's name alone, as 5.1.0
// asked for it, the exchange still finds it.
static void setsRefresh(SetsSeen& seen) {
  Value set = loneSet("refresh", [](const Value& scheme) {
    return getp(scheme, "exchange").is_map() && getp(getp(scheme, "slot"), "refresh").is_string();
  });
  if (!set.is_map()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends a refresh scheme with a declared exchange\n";
    return;
  }
  Value slot = getp(sdktest::setSchemes(set)[0], "slot");
  std::string token = as_str(getp(slot, "token"));
  std::string refresh = as_str(getp(slot, "refresh"));
  ASSERT_EQ(refreshedWith(set, {{refresh, "CHAINREFRESH01"}, {token, "WRONGREFRESH01"}}), std::string("CHAINREFRESH01"),
            "sets: the refresh token asked for by its own id");
  seen.refresh++;
  ASSERT_EQ(refreshedWith(set, {{token, "OLDREFRESH01"}}), std::string("OLDREFRESH01"),
            "sets: the refresh token asked for by the credential's name");
  seen.credname++;
}

// Each value given in code reaches its own scheme where records meet as
// environment names.
static void setsGiven(SetsSeen& seen) {
  Value set = rawSet([](const Value& each) { return !envApart(each); });
  if (!set.is_map()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends two keys whose records meet as environment names\n";
    return;
  }
  std::vector<std::string> ids = sdktest::setIds(set);
  Records records;
  for (size_t i = 0; i < ids.size(); i++) records.push_back({ids[i], "GIVEN0" + std::to_string(i)});
  auto rec = std::make_shared<Rec>();
  auto client = setClient(rec, "http://api.test", set, holding(records),
                          vmap({{"active", Value(true)}, {"providers", vlist()}}));
  if (!sentOk(client, "/")) return;
  for (const Value& scheme : sdktest::setSchemes(set)) {
    std::vector<std::string> own = sdktest::slotIds(scheme);
    size_t at = 0;
    for (size_t i = 0; i < ids.size(); i++) {
      if (!own.empty() && ids[i] == own[0]) at = i;
    }
    ASSERT_EQ(carried(*rec, apiCall(*rec, 0), scheme), formed(scheme, "GIVEN0" + std::to_string(at)),
              as_str(getp(scheme, "name")));
  }
  seen.given += static_cast<int>(ids.size());
}

// The value a form body carries under a name, decoded, or "".
static std::string formValue(const std::string& body, const std::string& name) {
  std::string query = "?" + body;
  std::replace(query.begin(), query.end(), '+', ' ');
  return as_str(sdktest::foundAt(query, {}, {"query", name}));
}

// Each client scheme asks for its token with the scope its own exchange declares.
static void setsScope(SetsSeen& seen) {
  std::vector<Value> sets;
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (1 == held.size() && "client" == as_str(getp(held[0], "kind")) &&
        !as_str(getp(getp(held[0], "exchange"), "scope")).empty()) {
      sets.push_back(set);
    }
  }
  if (sets.empty()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends a client scheme whose exchange declares a scope\n";
    return;
  }
  for (const Value& set : sets) {
    std::string name = as_str(getp(set, "name"));
    Value scheme = sdktest::setSchemes(set)[0];
    Value exchange = getp(scheme, "exchange");
    Value slot = getp(scheme, "slot");
    auto rec = std::make_shared<Rec>();
    rec->tokenpath = tokenPath(exchange);
    Value fopts = vmap({{"active", Value(true)}, {"providers", vlist()},
                        {"exchange", vmap({{"active", Value(true)}})}});
    auto client = setClient(rec, "http://grant.test/api", set,
      holding({{as_str(getp(slot, "id")), "CLIENT01"}, {as_str(getp(slot, "secret")), "SECRET01"}}), fopts);
    if (!sentOk(client, "/thing")) continue;
    ASSERT_EQ(rec->token, 1, name + ": expected one refresh");
    std::string body = rec->body(tokenCall(*rec));
    ASSERT_EQ(formValue(body, "scope"), as_str(getp(exchange, "scope")), name + ": " + body);
    seen.scope++;
  }
}

// A set the chain resolves in part is asked again on the next request.
static void setsAgain(SetsSeen& seen) {
  std::vector<Value> sets;
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    bool refreshes = false;
    bool keys = false;
    for (const Value& scheme : held) {
      refreshes = refreshes || (sdktest::kinded(scheme, REFRESHING) && getp(scheme, "exchange").is_map());
      keys = keys || sdktest::kinded(scheme, sdktest::RAW);
    }
    if (2 == held.size() && refreshes && keys) sets.push_back(set);
  }
  if (sets.empty()) {
    std::cout << "  SKIP [secrets]: no set of this SDK sends a key beside a scheme that refreshes its token\n";
    return;
  }
  for (const Value& set : sets) {
    std::string name = as_str(getp(set, "name"));
    Value refresher = Value::undef();
    Value key = Value::undef();
    for (const Value& scheme : sdktest::setSchemes(set)) {
      if (!refresher.is_map() && sdktest::kinded(scheme, REFRESHING)) refresher = scheme;
      if (!key.is_map() && sdktest::kinded(scheme, sdktest::RAW)) key = scheme;
    }
    Value slot = getp(refresher, "slot");
    Records given = "client" == as_str(getp(refresher, "kind")) ?
      Records{{as_str(getp(slot, "id")), "CLIENT01"}, {as_str(getp(slot, "secret")), "SECRET01"}} :
      Records{{as_str(getp(slot, "refresh")), "REFRESH01"}};
    // No environment here, as in the rest of this suite: a provider whose
    // value changes between the requests stands in for it.
    std::string want = sdktest::slotIds(key)[0];
    auto late = std::make_shared<std::string>();
    vs::Injector lookup = [late, want](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
      if (late->empty() || want != as_str(vs::getelem(args, Value(int64_t(0))))) return Value::undef();
      return Value(*late);
    };
    auto rec = std::make_shared<Rec>();
    rec->tokenpath = tokenPath(getp(refresher, "exchange"));
    Value fopts = vmap({
      {"active", Value(true)},
      {"providers", vlist({vmap({{"kind", Value(std::string("custom"))}, {"lookup", Value(lookup)}})})},
      {"exchange", vmap({{"active", Value(true)}})}});
    auto client = setClient(rec, "http://grant.test/api", set, holding(given), fopts);
    if (!sentOk(client, "/one")) continue;
    *late = "LATEKEY01";
    if (!sentOk(client, "/two")) continue;
    ASSERT_EQ(rec->api, 2, name + ": expected two requests");
    ASSERT_EQ(carried(*rec, apiCall(*rec, 0), key), std::string(""), name);
    ASSERT_EQ(carried(*rec, apiCall(*rec, 1), key), formed(key, "LATEKEY01"), name + ": the second request");
    ASSERT_EQ(carried(*rec, apiCall(*rec, 1), refresher), formed(refresher, "ACCESS01"), name);
    seen.again++;
  }
}

static void t_sets() {
  SetsSeen seen;
  setsSeveral(seen);
  setsNameRefused();
  setsBasic(seen);
  setsSigning(seen);
  setsBeside(seen);
  setsClient(seen);
  setsRefresh(seen);
  setsGiven(seen);
  setsScope(seen);
  setsAgain(seen);
  std::printf("secrets: sets asked the chain for %d record(s) of %d set(s) of several schemes, %d Basic set(s) and "
              "%d signing set(s), and spent the caller's token first in %d client set(s)\n",
              seen.records, seen.several, seen.basic, seen.signing, seen.first);
  std::printf("secrets: refresh sets asked the chain for the refresh token by its own id in %d set(s), and by the "
              "credential's name where that held none in %d\n",
              seen.refresh, seen.credname);
  std::printf("secrets: %d value(s) given in code reached their own scheme, %d token request(s) carried their "
              "scheme's scope, and %d set(s) resolved in part were asked again\n",
              seen.given, seen.scope, seen.again);
  std::printf("secrets: the caller's credential went out beside %d set(s) resolved in part, gave way to %d other set(s), "
              "and went out for %d that resolved none\n",
              seen.beside, seen.gave, seen.alone);
}

int main() {
  // Read from the config, never from a probe: an SDK whose config declares no
  // auth places no credential, and these tests assert on the one it places.
  if (!getp(sdktest::atHome(getp(sharedConfig(), Value("options"))), Value("auth")).is_map()) {
    std::cout << "  SKIP [secrets]: this SDK's config declares no auth, so it places no credential\n";
    RUN(t_auth_off);
    return sdktest::summary("secrets_test");
  }

  // Where the API's scheme signs, each client is pinned to one placing a key.
  if (sdktest::keyed(vmap(), sdktest::PLACING).is_undef()) {
    std::cout << "  SKIP [secrets]: " << sdktest::UNKEYED << "\n";
  }
  else {
    RUN(t_inactive_credential_as_before);
    RUN(t_inactive_no_credential_no_header);
    RUN(t_credential_wins_over_chain);
    RUN(t_omitted_credential_defers);
    RUN(t_empty_credential_defers);
    RUN(t_auth_off_suppresses);
    RUN(t_resolved_key_paired);
    RUN(t_custom_provider_verbatim);
    RUN(t_miss_everywhere_no_header);
    RUN(t_provider_error_fails_direct);
    RUN(t_provider_error_fails_graphql);
    RUN(t_provider_error_fails_entity_op);
    RUN(t_recovers_after_transient_failure);
    RUN(t_error_without_a_message_fails);
    RUN(t_cache_false_asks_every_time);
    RUN(t_cache_false_miss_retracts);
    RUN(t_secret_name_configurable);
    RUN(t_chain_is_live);
    RUN(t_unknown_kind_refused);
    RUN(t_malformed_entry_never_dropped);
    RUN(t_selected_kinds_in_vocabulary);
    RUN(t_raw_paths_get_chain_credential);
    RUN(t_entity_op_gets_chain_credential);
    RUN(t_exchange_refreshes_and_carries);
    RUN(t_exchange_reads_a_text_past_a_byte_order_mark);
    RUN(t_exchange_explicit_refresh_wins);
    RUN(t_exchange_one_refresh_many_requests);
    RUN(t_exchange_401_refreshes_and_retries);
    RUN(t_exchange_refused_stream);
    RUN(t_refusal_reads_bare);
    RUN(t_what_a_call_passes_itself_goes_out_as_passed);
    RUN(t_what_the_client_sets_gives_way_to_a_credential_alone);
    RUN(t_exchange_retry_paired);
    RUN(t_exchange_retry_as_prepare_auth);
    RUN(t_exchange_sends_the_new_refresh_token);
    RUN(t_exchange_renews_on_expiry);
    RUN(t_exchange_url);
    RUN(t_exchange_retry_once_not_loop);
    RUN(t_exchange_other_status_not_expiry);
    RUN(t_exchange_statuses_configurable);
    RUN(t_exchange_fields_configurable);
    RUN(t_exchange_explicit_credential_spent_first);
    RUN(t_exchange_expired_credential_falls_through);
    RUN(t_exchange_no_refresh_is_error);
    RUN(t_exchange_failing_endpoint_surfaces_refusal);
    RUN(t_exchange_auth_off_suppresses);
    RUN(t_exchange_test_mode_refreshes_nothing);
    RUN(t_exchange_redirect_refused);
    RUN(t_exchange_redirect_same_origin);
    RUN(t_exchange_answers_let_go);
    RUN(t_exchange_unread_answer_let_go);
    RUN(t_exchange_client_credentials);
    RUN(t_sets);
  }
  RUN(t_auth_off);

  std::printf("secrets: ran %d case(s)\n", CASES);
  return sdktest::summary("secrets_test");
}
