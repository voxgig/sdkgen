// ProjectName SDK - requests in flight at once on one client. Each resolves
// its operation through the cache the client's root context shares with
// every request, and registers and cleans secrets through the one registry
// the client holds.

#include "testlib.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

using namespace sdk;

// PROJECTENV_TEST_CONCURRENCY_ROUNDS sets the rounds: fewer where each costs
// more, as under ThreadSanitizer.
static int envRounds() {
  const char* set = std::getenv("PROJECTENV_TEST_CONCURRENCY_ROUNDS");
  int rounds = nullptr == set ? 0 : std::atoi(set);
  return 0 < rounds ? rounds : 200;
}

static const int ROUNDS = envRounds();
static const int QUARTER = std::max(1, ROUNDS / 4);
static const int WIDTH = 8;
static const int OPS = 32;

static const std::string BASIC_USER = "CONCURRENCY-BASIC-USER";
static const std::string BASIC_PASS = "CONCURRENCY-BASIC-PASS";

static Value liveOptions() {
  return vmap({{"base", Value(std::string("http://concurrency.test/api"))},
               {"allow", vmap({{"op", vlist({Value(std::string("direct"))})}})}});
}

// A client that sends no credential, as nothing here is the API's.
static Value offlineOptions() {
  Value options = liveOptions();
  map_put(options, "auth", vmap({{"active", Value(false)}}));
  return options;
}

// A live client whose transport answers at once, showing `seen` the headers
// of each request.
static std::shared_ptr<ProjectNameSDK> liveClient(
    const Value& options = offlineOptions(), std::function<void(const Value&)> seen = nullptr) {
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(options));
  // Through the base: an entity accessor may share the member's name.
  SdkClient& base = *client;
  base.utility->fetcher = [seen](CtxPtr, const std::string&, const Value& fetchdef) -> Value {
    if (seen) seen(getp(fetchdef, "headers"));
    vs::Injector json = [](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
      return vmap({{"ok", Value(true)}});
    };
    return vmap({{"status", Value(200)}, {"statusText", Value(std::string("OK"))},
                 {"headers", vmap()}, {"json", Value(json)}});
  };
  return client;
}

// Runs body on WIDTH threads released together, and returns what they threw.
template <typename F>
static std::vector<std::string> atOnce(F body) {
  std::atomic<int> ready{0};
  std::mutex mu;
  std::vector<std::string> thrown;
  std::vector<std::thread> threads;
  for (int n = 0; n < WIDTH; n++) {
    threads.emplace_back([&, n]() {
      ready.fetch_add(1);
      while (ready.load() < WIDTH) std::this_thread::yield();
      try {
        body(n);
      } catch (const SdkErrorPtr& e) {
        std::lock_guard<std::mutex> lk(mu);
        thrown.push_back(e->msg);
      } catch (const std::exception& e) {
        std::lock_guard<std::mutex> lk(mu);
        thrown.push_back(e.what());
      }
    });
  }
  for (auto& t : threads) t.join();
  return thrown;
}

static void concurrent_first_requests_succeed() {
  for (int round = 0; round < ROUNDS; round++) {
    // A fresh client each round, so every request in it is a first request.
    auto client = liveClient();
    std::vector<Value> results(WIDTH);
    auto thrown = atOnce([&](int n) {
      results[n] = client->direct(vmap({{"path", Value("p" + std::to_string(n))}}));
    });
    if (!thrown.empty()) {
      ASSERT_TRUE(false, "round " + std::to_string(round) + " threw: " + thrown[0]);
      return;
    }
    for (int n = 0; n < WIDTH; n++) {
      if (!is_true(getp(results[n], "ok"))) {
        ASSERT_TRUE(false, "round " + std::to_string(round) + ", request " + std::to_string(n) +
                    " failed: " + sdktest::vstr(results[n]));
        return;
      }
    }
  }
  ASSERT_TRUE(true, "every request succeeded");
}

static void concurrent_resolutions_share_one_cached_operation() {
  for (int round = 0; round < ROUNDS; round++) {
    auto client = liveClient();
    auto utility = client->getUtility();
    auto root = client->getRootCtx();
    std::vector<std::vector<OperationPtr>> ops(WIDTH, std::vector<OperationPtr>(OPS));
    auto resolve = [&](int k) {
      CtxSpec cs;
      cs.setOpname("op" + std::to_string(k));
      return utility->makeContext(cs, root)->op;
    };
    auto thrown = atOnce([&](int n) {
      for (int k = 0; k < OPS; k++) ops[n][k] = resolve(k);
    });
    if (!thrown.empty()) {
      ASSERT_TRUE(false, "round " + std::to_string(round) + " threw: " + thrown[0]);
      return;
    }
    for (int k = 0; k < OPS; k++) {
      OperationPtr cached = resolve(k);
      for (int n = 0; n < WIDTH; n++) {
        if (ops[n][k] != cached) {
          ASSERT_TRUE(false, "round " + std::to_string(round) + ": op" + std::to_string(k) +
                      " resolved to more than one Operation");
          return;
        }
      }
    }
  }
  ASSERT_TRUE(true, "every operation resolved to one cached Operation");
}

// The k-th secret registering thread n adds in round r.
static std::string addedSecret(const std::string& r, int n, int k) {
  return "ADDED-SECRET-" + r + "-" + std::to_string(n) + "-" + std::to_string(k);
}

// Registers thread n's secrets, then counts the thread out of `left`.
static void registerSecrets(UtilityPtr utility, CtxPtr root, const std::string& r, int n,
                            std::atomic<int>& left) {
  struct Done {
    std::atomic<int>& left;
    ~Done() { left.fetch_sub(1); }
  } done{left};
  for (int k = 0; k < OPS; k++) utility->cleanAdd(root, Value(addedSecret(r, n, k)));
}

// The first of `known` and the secrets `registrars` threads registered in
// round r that a clean leaves raw, or "".
static std::string unmaskedSecret(UtilityPtr utility, CtxPtr root, const std::string& r,
                                  int registrars, std::vector<std::string> known = {}) {
  for (int n = 0; n < registrars; n++) {
    for (int k = 0; k < OPS; k++) known.push_back(addedSecret(r, n, k));
  }
  for (const auto& secret : known) {
    Value got = utility->clean(root, Value(secret));
    if (!got.is_string() || "[redacted]" != got.as_string()) return secret;
  }
  return "";
}

// Secrets registered on some threads while others clean: every clean masks
// what was registered before it, the longer secret whole, and no
// registration is lost.
static void concurrent_registration_keeps_every_secret_masked() {
  const std::string masked = "a [redacted] b [redacted] c";
  for (int round = 0; round < QUARTER; round++) {
    auto client = liveClient();
    auto utility = client->getUtility();
    auto root = client->getRootCtx();
    std::string r = std::to_string(round);
    std::string inner = "INNER-SECRET-" + r;
    utility->cleanAdd(root, Value(inner));
    utility->cleanAdd(root, Value("OUTER-" + inner + "-TAIL"));
    Value text("a " + inner + " b OUTER-" + inner + "-TAIL c");
    Value before = utility->clean(root, text);
    if (!before.is_string() || masked != before.as_string()) {
      ASSERT_TRUE(false, "round " + r + " cleaned to: " + sdktest::vstr(before));
      return;
    }

    std::atomic<int> registering{WIDTH / 2};
    std::mutex mu;
    std::vector<std::string> wrong;
    auto thrown = atOnce([&](int n) {
      if (n < WIDTH / 2) {
        registerSecrets(utility, root, r, n, registering);
        return;
      }
      while (0 < registering.load()) {
        Value got = utility->clean(root, text);
        if (!got.is_string() || masked != got.as_string()) {
          std::lock_guard<std::mutex> lk(mu);
          wrong.push_back(sdktest::vstr(got));
          return;
        }
      }
    });
    if (!thrown.empty()) {
      ASSERT_TRUE(false, "round " + r + " threw: " + thrown[0]);
      return;
    }
    if (!wrong.empty()) {
      ASSERT_TRUE(false, "round " + r + " cleaned to: " + wrong[0]);
      return;
    }
    std::string raw = unmaskedSecret(utility, root, r, WIDTH / 2);
    if (!raw.empty()) {
      ASSERT_TRUE(false, "round " + r + ": " + raw + " was registered but not masked");
      return;
    }
  }
  ASSERT_TRUE(true, "every secret stayed masked");
}

// Requests on one client while secrets register on it: each request copies
// the client's options, the registry among them.
static void concurrent_requests_survive_registration() {
  for (int round = 0; round < QUARTER; round++) {
    auto client = liveClient();
    auto utility = client->getUtility();
    auto root = client->getRootCtx();
    std::string r = std::to_string(round);
    std::atomic<int> registering{WIDTH / 2};
    std::mutex mu;
    std::vector<std::string> failed;
    auto thrown = atOnce([&](int n) {
      if (n < WIDTH / 2) {
        registerSecrets(utility, root, r, n, registering);
        return;
      }
      while (0 < registering.load()) {
        Value got = client->direct(vmap({{"path", Value("p" + std::to_string(n))}}));
        if (!is_true(getp(got, "ok"))) {
          std::lock_guard<std::mutex> lk(mu);
          failed.push_back(sdktest::vstr(got));
          return;
        }
      }
    });
    if (!thrown.empty()) {
      ASSERT_TRUE(false, "round " + r + " threw: " + thrown[0]);
      return;
    }
    if (!failed.empty()) {
      ASSERT_TRUE(false, "round " + r + ", a request failed: " + failed[0]);
      return;
    }
    std::string raw = unmaskedSecret(utility, root, r, WIDTH / 2);
    if (!raw.empty()) {
      ASSERT_TRUE(false, "round " + r + ": " + raw + " was registered but not masked");
      return;
    }
  }
  ASSERT_TRUE(true, "every request succeeded while secrets registered");
}

// Whether a header value holds `text`.
static bool carries(const Value& headers, const std::string& text) {
  if (!headers.is_map()) return false;
  for (const auto& kv : *headers.as_map()) {
    if (kv.second.is_string() && std::string::npos != kv.second.as_string().find(text)) return true;
  }
  return false;
}

// First requests on a client carrying Basic credentials while secrets
// register on it: where the API takes HTTP Basic, prepareAuth registers the
// encoded pair as the other requests copy the options.
static void concurrent_basic_requests_survive_registration() {
  const std::string pair = util::cleanBase64(BASIC_USER + ":" + BASIC_PASS);
  int sent = 0;
  int paired = 0;
  for (int round = 0; round < QUARTER; round++) {
    std::atomic<int> roundSent{0};
    std::atomic<int> roundPaired{0};
    Value options = sdktest::withCredential(liveOptions(), BASIC_USER.c_str(), BASIC_PASS.c_str());
    auto client = liveClient(options, [&](const Value& headers) {
      roundSent.fetch_add(1);
      if (carries(headers, pair)) roundPaired.fetch_add(1);
    });
    auto utility = client->getUtility();
    auto root = client->getRootCtx();
    std::string r = "basic-" + std::to_string(round);
    std::atomic<int> registering{1};
    std::mutex mu;
    std::vector<std::string> failed;
    auto thrown = atOnce([&](int n) {
      if (0 == n) {
        registerSecrets(utility, root, r, n, registering);
        return;
      }
      // Bounded, as requests that never pause can hold off a registration.
      int made = 0;
      do {
        Value got = client->direct(vmap({{"path", Value("p" + std::to_string(n))}}));
        if (!is_true(getp(got, "ok"))) {
          std::lock_guard<std::mutex> lk(mu);
          failed.push_back(sdktest::vstr(got));
          return;
        }
      } while (0 < registering.load() && ++made < OPS);
    });
    if (!thrown.empty()) {
      ASSERT_TRUE(false, "round " + r + " threw: " + thrown[0]);
      return;
    }
    if (!failed.empty()) {
      ASSERT_TRUE(false, "round " + r + ", a request failed: " + failed[0]);
      return;
    }
    int rsent = roundSent.load();
    int rpaired = roundPaired.load();
    if (0 < rpaired && rpaired != rsent) {
      ASSERT_TRUE(false, "round " + r + ": " + std::to_string(rpaired) + " of " +
                  std::to_string(rsent) + " requests carried the Basic pair");
      return;
    }
    // The user and the pass are options only where the scheme binds their slots.
    std::vector<std::string> bound = sdktest::slotIds(sdktest::primary());
    std::vector<std::string> known;
    if (0 < bound.size()) known.push_back(BASIC_USER);
    if (1 < bound.size()) known.push_back(BASIC_PASS);
    if (0 < rpaired) known.push_back(pair);
    std::string raw = unmaskedSecret(utility, root, r, 1, known);
    if (!raw.empty()) {
      ASSERT_TRUE(false, "round " + r + ": " + raw + " was registered but not masked");
      return;
    }
    sent += rsent;
    paired += rpaired;
  }
  std::cout << "concurrency_test: " << paired << " of " << sent
            << " requests carried the Basic pair\n";
  ASSERT_TRUE(true, "every request succeeded while the Basic pair and secrets registered");
}

// The parameters a point's route names, each "c1".
static Value routeMatch(const Value& point) {
  Value out = vmap();
  Value parts = getp(point, "parts");
  if (!parts.is_list()) return out;
  for (const auto& part : *parts.as_list()) {
    if (!part.is_string()) continue;
    const std::string& p = part.as_string();
    if (2 < p.size() && '{' == p.front() && '}' == p.back()) {
      map_put(out, p.substr(1, p.size() - 2), Value(std::string("c1")));
    }
  }
  return out;
}

// Loads at once on one test-mode client, through a route whose parameters the
// mock selects its records by: the mock shares them with every request.
static void concurrent_test_mode_requests() {
  Value entities = getp(sharedConfig(), "entity");
  if (entities.is_map()) {
    for (const auto& ent : *entities.as_map()) {
      Value points = Struct::getpath(ent.second, {"op", "load", "points"});
      if (!points.is_list()) continue;
      Value match = Value::undef();
      for (const auto& point : *points.as_list()) {
        Value found = routeMatch(point);
        if (!found.as_map()->empty()) {
          match = found;
          break;
        }
      }
      if (!match.is_map()) continue;

      Value seed = vmap({{"entity", vmap({{ent.first, vmap({{"c1", Struct::clone(match)}})}})}});
      auto client = ProjectNameSDK::testSDK(seed, Value::undef());
      auto load = [&]() { client->entityByName(ent.first)->load(Struct::clone(match), Value::undef()); };
      try {
        load();
      } catch (const SdkErrorPtr&) {
        continue;
      }

      const int each = 25;
      auto thrown = atOnce([&](int) {
        for (int i = 0; i < each; i++) load();
      });
      int loads = WIDTH * each;
      if (!thrown.empty()) {
        ASSERT_TRUE(false, ent.first + ": a load threw: " + thrown[0]);
        return;
      }
      std::cout << "concurrency_test: test mode: " << loads << " of " << loads
                << " loads of " << ent.first << " succeeded\n";
      ASSERT_TRUE(true, "every load succeeded");
      return;
    }
  }
  std::cout << "concurrency_test: test mode: skipped, no entity of this SDK loads by a route parameter\n";
  ASSERT_TRUE(true, "no entity loads by a route parameter");
}

// Options set beside active, and the transport's answer: "fail" with a 503,
// "slow" after the deadline.
static std::pair<Value, std::string> featureRun(const std::string& name) {
  if ("idempotency" == name) return {vmap({{"methods", vlist({Value(std::string("GET"))})}}), ""};
  if ("proxy" == name) {
    return {vmap({{"url", Value(std::string("http://proxy.concurrency.test:3128"))}}), ""};
  }
  if ("ratelimit" == name) return {vmap({{"rate", Value(1000000)}}), ""};
  if ("rbac" == name) {
    return {vmap({{"rules", vmap({{"*", Value(std::string("read"))}})},
                  {"permissions", vlist({Value(std::string("read"))})}}), ""};
  }
  if ("retry" == name) {
    return {vmap({{"count", Value(1)}, {"delay", vmap({{"min", Value(0)}, {"max", Value(0)}})}}), "fail"};
  }
  if ("timeout" == name) return {vmap({{"ms", Value(1)}}), "slow"};
  return {vmap(), ""};
}

// What the feature keeps for the client that counts each request once, or -1
// where it keeps no such count.
static long featureCount(const FeaturePtr& f) {
#if __has_include("../feature/audit.hpp")
  if (auto audit = std::dynamic_pointer_cast<AuditFeature>(f)) return (long) audit->records.as_list()->size();
#endif
#if __has_include("../feature/clienttrack.hpp")
  if (auto track = std::dynamic_pointer_cast<ClienttrackFeature>(f)) return track->requests;
#endif
#if __has_include("../feature/cost.hpp")
  if (auto cost = std::dynamic_pointer_cast<CostFeature>(f)) return cost->total.calls;
#endif
#if __has_include("../feature/idempotency.hpp")
  if (auto idem = std::dynamic_pointer_cast<IdempotencyFeature>(f)) return idem->issued;
#endif
#if __has_include("../feature/metrics.hpp")
  if (auto metrics = std::dynamic_pointer_cast<MetricsFeature>(f)) return metrics->total.count;
#endif
#if __has_include("../feature/netsim.hpp")
  if (auto netsim = std::dynamic_pointer_cast<NetsimFeature>(f)) return netsim->calls;
#endif
#if __has_include("../feature/proxy.hpp")
  if (auto proxy = std::dynamic_pointer_cast<ProxyFeature>(f)) return proxy->routed;
#endif
#if __has_include("../feature/rbac.hpp")
  if (auto rbac = std::dynamic_pointer_cast<RbacFeature>(f)) return rbac->allowed;
#endif
#if __has_include("../feature/retry.hpp")
  if (auto retry = std::dynamic_pointer_cast<RetryFeature>(f)) return retry->attempts;
#endif
#if __has_include("../feature/streaming.hpp")
  if (auto streaming = std::dynamic_pointer_cast<StreamingFeature>(f)) return streaming->opened;
#endif
#if __has_include("../feature/telemetry.hpp")
  if (auto telemetry = std::dynamic_pointer_cast<TelemetryFeature>(f)) {
    return (long) telemetry->spans.as_list()->size();
  }
#endif
#if __has_include("../feature/timeout.hpp")
  if (auto timeout = std::dynamic_pointer_cast<TimeoutFeature>(f)) return timeout->count;
#endif
  (void) f;
  return -1;
}

// A live client with the named feature active, or none where name is "",
// whose transport answers each request with a list of one record, or as
// answer says, and counts the answers in `answered`.
static std::shared_ptr<ProjectNameSDK> featureClient(const std::string& name, const Value& options,
                                                     const std::string& answer,
                                                     std::shared_ptr<std::atomic<int>> answered) {
  vs::Injector fetch = [answer, answered](vs::Injection&, const Value&, const std::string&,
                                          const Value&) -> Value {
    if ("slow" == answer) std::this_thread::sleep_for(std::chrono::milliseconds(50));
    bool fail = "fail" == answer;
    vs::Injector json = [](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
      return vlist({vmap({{"id", Value(std::string("c1"))}})});
    };
    Value res = vmap({{"status", Value(fail ? 503 : 200)},
                      {"statusText", Value(std::string(fail ? "Service Unavailable" : "OK"))},
                      {"headers", vmap({{"content-type", Value(std::string("application/json"))}})},
                      {"json", Value(json)},
                      {"body", Value(std::string("[{\"id\":\"c1\"}]"))}});
    answered->fetch_add(1);
    return res;
  };
  Value opts = vmap({{"auth", vmap({{"active", Value(false)}})},
                     {"base", Value(std::string("http://concurrency.test/api"))},
                     {"system", vmap({{"fetch", Value(fetch)}})}});
  if (!name.empty()) {
    Value feature = vmap({{"active", Value(true)}});
    for (const auto& kv : *options.as_map()) map_put(feature, kv.first, kv.second);
    map_put(opts, "feature", vmap({{name, feature}}));
  }
  return std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
}

// The first entity of the client's whose list succeeds, or "" where none does.
static std::string featureLister(const std::shared_ptr<ProjectNameSDK>& client) {
  Value entities = getp(sharedConfig(), "entity");
  if (!entities.is_map()) return "";
  for (const auto& ent : *entities.as_map()) {
    try {
      SdkEntityPtr e = client->entityByName(ent.first);
      if (e && 1 == e->list(vmap(), Value::undef()).size()) return ent.first;
    } catch (const SdkErrorPtr&) {
    }
  }
  return "";
}

// Requests at once on one client with each of the SDK's features active: what
// a feature keeps for the client is shared by every request, and counts each
// request once.
static void concurrent_features() {
  std::string entity = featureLister(featureClient("", vmap(), "", std::make_shared<std::atomic<int>>(0)));
  if (entity.empty()) {
    std::cout << "concurrency_test: features: skipped, no entity of this SDK lists\n";
    ASSERT_TRUE(true, "no entity lists");
    return;
  }

  std::vector<std::string> names;
  Value features = getp(sharedConfig(), "feature");
  if (features.is_map()) {
    for (const auto& kv : *features.as_map()) {
      // The test feature answers in place of the transport.
      if ("test" != kv.first) names.push_back(kv.first);
    }
  }
  std::sort(names.begin(), names.end());

  const int rounds = std::max(1, ROUNDS / 10);
  const int requests = rounds * WIDTH;
  int ran = 0;
  std::vector<std::string> problems;
  for (const auto& name : names) {
    auto run = featureRun(name);
    const std::string& answer = run.second;
    auto answered = std::make_shared<std::atomic<int>>(0);
    std::shared_ptr<ProjectNameSDK> client;
    try {
      client = featureClient(name, run.first, answer, answered);
    } catch (const SdkErrorPtr& e) {
      problems.push_back(name + ": the client refuses it: " + e->msg);
      continue;
    }
    // A feature can refuse a request by its shape, as validate refuses a list
    // missing a required parameter: list an entity it accepts.
    std::string lister =
      featureLister(featureClient(name, run.first, "", std::make_shared<std::atomic<int>>(0)));
    if (lister.empty()) {
      std::cout << "concurrency_test: features: no entity lists with " << name << " active\n";
      continue;
    }

    int failed = 0;
    for (int round = 0; round < rounds; round++) {
      failed += (int) atOnce([&](int) {
        client->entityByName(lister)->list(vmap(), Value::undef());
      }).size();
    }
    // An abandoned attempt keeps running: the client outlives every answer.
    for (int waited = 0; "slow" == answer && answered->load() < requests && waited < 10000; waited += 10) {
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }

    std::string problem;
    if (answer.empty() && 0 < failed) {
      problem = std::to_string(failed) + " of " + std::to_string(requests) + " requests failed";
    } else if (!answer.empty() && requests != failed) {
      problem = std::to_string(requests - failed) + " requests succeeded against a " + answer +
        " transport";
    }
    SdkClient& base = *client;
    for (const auto& f : base.features) {
      if (name != f->getName()) continue;
      long count = featureCount(f);
      if (problem.empty() && -1 != count && requests != count) {
        problem = "counted " + std::to_string(count) + " of " + std::to_string(requests) + " requests";
      }
    }
    if (problem.empty()) {
      ran++;
    } else {
      problems.push_back(name + ": " + problem);
    }
  }

  for (const auto& problem : problems) std::cout << "concurrency_test: features: " << problem << "\n";
  std::cout << "concurrency_test: features: ran " << ran << " of " << names.size() << "\n";
  std::string all;
  for (const auto& problem : problems) all += (all.empty() ? "" : "; ") + problem;
  ASSERT_TRUE(problems.empty(), all);
}

int main() {
  T_RUN(concurrent_first_requests_succeed);
  T_RUN(concurrent_resolutions_share_one_cached_operation);
  T_RUN(concurrent_registration_keeps_every_secret_masked);
  T_RUN(concurrent_requests_survive_registration);
  T_RUN(concurrent_basic_requests_survive_registration);
  T_RUN(concurrent_test_mode_requests);
  T_RUN(concurrent_features);
  return sdktest::summary("concurrency_test");
}
