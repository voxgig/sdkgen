// ProjectName SDK - requests in flight at once on one client. Each resolves
// its operation through the cache the client's root context shares with
// every request, and registers and cleans secrets through the one registry
// the client holds.

#include "harness.hpp"
#include "testlib.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <future>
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

// A project may start these for every client: a cache would answer some of
// these requests, and a rate limit would hold them.
static Value bare() {
  return vmap({{"cache", vmap({{"active", Value(false)}})},
               {"ratelimit", vmap({{"active", Value(false)}})}});
}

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
    // The user and the pass are options only where the first set binds their slots.
    std::vector<std::string> bound = sdktest::bound();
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
      auto client = ProjectNameSDK::testSDK(seed, sdktest::atPath(vmap({{"feature", bare()}})));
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
  if ("idempotency" == name) return {vmap({{"methods", vlist({Value(std::string("GET")), Value(std::string("POST"))})}}), ""};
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
  Value features = bare();
  if (!name.empty()) {
    Value feature = vmap({{"active", Value(true)}});
    for (const auto& kv : *options.as_map()) map_put(feature, kv.first, kv.second);
    map_put(features, name, feature);
  }
  map_put(opts, "feature", features);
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
    // missing a required parameter: list an entity it accepts. The limit of a
    // slow run is left out, as a busy machine passes it.
    Value probed = "slow" == answer ? vmap() : run.first;
    std::string lister =
      featureLister(featureClient(name, probed, "", std::make_shared<std::atomic<int>>(0)));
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

#if __has_include("../feature/timeout.hpp")

static const int ABANDONED_ROUNDS = 10;
static const std::string HELD_MARK = "x-held";

// Opened once, and waited for by any number of threads.
class Latch {
public:
  void open() { gate.set_value(); }
  void wait() const { opened.wait(); }

private:
  std::promise<void> gate;
  std::shared_future<void> opened = gate.get_future().share();
};
using LatchPtr = std::shared_ptr<Latch>;

// Sits between timeout and cost, and holds an attempt until the test lets it
// go: before it is sent where early, else, by the transport, once it is. The
// attempt then writes on its call, as a wrapper does.
class HeldFeature : public BaseFeature {
public:
  const bool early;
  const LatchPtr sent = std::make_shared<Latch>();
  const LatchPtr released = std::make_shared<Latch>();
  const LatchPtr ended = std::make_shared<Latch>();
  // Run on the caller's own call as it starts, and on the attempt's as it ends.
  std::function<void(const CtxPtr&)> begun;
  std::function<void(const CtxPtr&)> late;
  SdkEntityPtr entity;
  CtxPtr call;

  explicit HeldFeature(bool early_) : BaseFeature("held", "0.0.1", true), early(early_) {}

  void init(CtxPtr ctx, const Value&) override {
    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [inner, early = early, released = released, ended = ended, late = late](
                                CtxPtr own, const std::string& url, const Value& fetchdef) -> Value {
      if (early) released->wait();
      Value res = inner(own, url, fetchdef);
      own->out.extra[HELD_MARK] = Value(true);
      map_put(own->ctrl->explain, HELD_MARK, Value(true));
      map_put(getp(fetchdef, "headers"), HELD_MARK, Value(true));
      if (late) late(own);
      ended->open();
      return res;
    };
  }

  void prePoint(CtxPtr ctx) override {
    if (begun) begun(ctx);
  }

  // The caller comes here with its own call once it has an answer or has given
  // up, and goes on once the attempt is sent, unless that is held.
  void preResponse(CtxPtr ctx) override {
    call = ctx;
    if (!early) sent->wait();
  }

  // How much of what the attempt wrote the caller's call holds.
  int marks() const {
    return (int) call->out.extra.count(HELD_MARK) +
           (int) !getp(call->ctrl->explain, HELD_MARK).is_undef() +
           (int) !getp(call->spec->headers, HELD_MARK).is_undef();
  }

  // Lets an attempt the deadline gave up on finish, and says whether the
  // caller was told of the deadline.
  bool land() const {
    released->open();
    // Read as the attempt writes, for a race detector to judge.
    marks();
    ended->wait();
    return call->ctrl->err && "timeout" == call->ctrl->err->code;
  }
};

// Lists once on a new client whose attempt held holds, and returns the client.
static std::shared_ptr<ProjectNameSDK> heldList(const std::shared_ptr<HeldFeature>& held,
                                                const std::string& entity, int ms,
                                                const FeaturePtr& cost = nullptr) {
  auto client = featureClient("", vmap(), "", std::make_shared<std::atomic<int>>(0));
  SdkClient& base = *client;
  CtxPtr root = client->getRootCtx();
  auto answer = base.utility->fetcher;
  base.utility->fetcher = [answer, sent = held->sent, released = held->released](
                              CtxPtr own, const std::string& url, const Value& fetchdef) -> Value {
    sent->open();
    released->wait();
    return answer(own, url, fetchdef);
  };
  // An option holds no feature here, so each joins the client by hand, the
  // innermost first.
  for (const FeaturePtr& f : {cost, FeaturePtr(held), FeaturePtr(std::make_shared<TimeoutFeature>())}) {
    if (!f) continue;
    base.utility->featureAdd(root, f);
    f->init(root, vmap({{"active", Value(true)}, {"ms", Value(ms)}, {"unit", Value(1)}}));
  }
  held->entity = client->entityByName(entity);
  held->entity->list(vmap(), vmap({{"explain", vmap()}, {"throw", Value(false)}}));
  return client;
}

static std::string heldLister() {
  return featureLister(featureClient("", vmap(), "", std::make_shared<std::atomic<int>>(0)));
}

// An attempt the deadline gave up on runs on, on a thread of its own, and
// nothing it writes then reaches the caller. What an attempt taken in time
// wrote does.
static void concurrent_abandoned_attempt_leaves_its_call_alone() {
  std::string entity = heldLister();
  if (entity.empty()) {
    std::cout << "concurrency_test: timeout: skipped, no entity of this SDK lists\n";
    return;
  }
  int told = 0;
  int seen = 0;
  for (int round = 0; round < ABANDONED_ROUNDS; round++) {
    auto held = std::make_shared<HeldFeature>(1 == round % 2);
    auto client = heldList(held, entity, 5);
    told += held->land();
    seen += held->marks();
  }
  std::cout << "concurrency_test: timeout: " << ABANDONED_ROUNDS << " abandoned attempt(s), " << seen
            << " write(s) seen by the caller\n";
  ASSERT_EQ(ABANDONED_ROUNDS, told, "list(s) that failed with a timeout");
  ASSERT_EQ(0, seen, "write(s) of an abandoned attempt on its caller's call");

  auto held = std::make_shared<HeldFeature>(false);
  held->released->open();
  auto client = heldList(held, entity, 60000);
  ASSERT_EQ(3, held->marks(), "of the 3 writes of an attempt taken in time");
}

// An attempt the deadline gave up on masks the links its call held when it
// started, whatever the caller does with its entity since. What the attempt is
// told for itself stays with it.
static void concurrent_abandoned_attempt_keeps_its_secrets() {
  std::string entity = heldLister();
  if (entity.empty()) {
    std::cout << "concurrency_test: secrets: skipped, no entity of this SDK lists\n";
    return;
  }
  int shown = 0;
  int known = 0;
  for (int round = 0; round < ABANDONED_ROUNDS; round++) {
    const std::string link = "https://files.example.test/e1?sig=" + addedSecret("held", round, 0);
    const std::string told = addedSecret("held", round, 1);
    auto seen = std::make_shared<Value>();
    auto held = std::make_shared<HeldFeature>(1 == round % 2);
    held->begun = [link, round](const CtxPtr& ctx) {
      Value config = vs::clone(ctx->config);
      map_put(getp(getp(config, "entity"), ctx->entity->getName()), "links", vlist({Value("url")}));
      ctx->config = config;
      ctx->entity->data(vmap({{"url", Value(link)}}));
      ctx->utility->cleanAddCall(ctx, Value(addedSecret("held", round, 2)));
    };
    held->late = [link, told, seen](const CtxPtr& ctx) {
      ctx->utility->cleanAddCall(ctx, Value(told));
      *seen = ctx->utility->clean(ctx, Value(told + " " + link));
    };
    auto client = heldList(held, entity, 5);

    const CtxPtr call = held->call;
    held->entity->data(vmap({{"id", Value("e2")}}));
    held->released->open();
    // Registered and read as the attempt does both, for a race detector to judge.
    call->utility->cleanAddCall(call, Value(addedSecret("held", round, 3)));
    call->utility->clean(call, Value(link));
    held->ended->wait();
    shown += !(Value("[redacted] [redacted]") == *seen);
    known += util::cleanSecret(call, Value("x-note"), told);
  }
  ASSERT_EQ(shown, 0, "abandoned attempt(s) that showed a secret of their call");
  ASSERT_EQ(known, 0, "caller(s) that mask what an abandoned attempt was told");
}

#if __has_include("../feature/cost.hpp")

// cost files an attempt the deadline gave up on once, under the operation that
// sent it, whether it was sent before the deadline or after.
static void concurrent_abandoned_attempt_is_charged_to_its_operation() {
  std::string entity = heldLister();
  if (entity.empty()) {
    std::cout << "concurrency_test: cost: skipped, no entity of this SDK lists\n";
    return;
  }
  int early = 0;
  int calls = 0;
  int charged = 0;
  int direct = 0;
  for (int round = 0; round < ABANDONED_ROUNDS; round++) {
    auto held = std::make_shared<HeldFeature>(1 == round % 2);
    auto cost = std::make_shared<CostFeature>();
    auto client = heldList(held, entity, 5, cost);
    early += cost->total.attempts;
    held->land();
    calls += cost->total.calls;
    for (const auto& op : cost->ops) ("_.direct" == op.first ? direct : charged) += (int) op.second.amount;
  }
  std::cout << "concurrency_test: cost: " << ABANDONED_ROUNDS << " timed out request(s) charged "
            << charged << " attempt(s) to their operation, " << direct << " to _.direct\n";
  ASSERT_EQ(ABANDONED_ROUNDS / 2, early, "attempt(s) sent and charged as the caller gave up on them");
  ASSERT_EQ(ABANDONED_ROUNDS, calls, "call(s) counted");
  ASSERT_EQ(ABANDONED_ROUNDS, charged, "attempt(s) charged to their operation");
  ASSERT_EQ(0, direct, "attempt(s) filed under _.direct");
}

#endif
#endif

// ---- requests that need a token at once --------------------------------------

static const std::string TOKEN_URL = "http://concurrency.test/auth/token";
static const std::string STALE = "CONCURRENCY-STALE";

// Whether a request carries STALE, wherever its scheme places it. HTTP Basic
// encodes it: in whole groups with its colon, whatever secret comes after.
static bool stale(const std::string& url, const Value& fetchdef) {
  static const std::string encoded = util::cleanBase64(STALE + ":");
  Value headers = getp(fetchdef, "headers");
  return std::string::npos != url.find(STALE) || carries(headers, STALE) || carries(headers, encoded);
}

static void pause(int ms) { std::this_thread::sleep_for(std::chrono::milliseconds(ms)); }

// A token endpoint and an API behind one fetch. A refresh takes `pausems` and
// answers the next token, or a 503 after 300 ms while `failing`. The API
// refuses STALE but at /fine, the nth such request after n times `gapms`.
struct TokenApi {
  std::atomic<int> refreshes{0};
  std::atomic<int> refused{0};
  std::atomic<bool> failing{false};
  int pausems = 10;
  int gapms = 0;
  int expires = 0;
  // Refusals are answered once this many requests have met one.
  int together = 0;
  // Run on the refresh's own thread, before its answer.
  std::function<void()> during;

  Value fetch(const std::string& url, const Value& fetchdef) {
    if (TOKEN_URL == url) {
      std::string token = "CONCURRENCY-ACCESS-" + std::to_string(++refreshes);
      if (during) during();
      if (failing) {
        pause(300);
        return fh::fhResponse(503, vmap(), Value::undef());
      }
      pause(pausems);
      Value body = vmap({{"access_token", Value(token)}});
      if (0 < expires) map_put(body, "expires_in", Value(expires));
      return fh::fhResponse(200, body, Value::undef());
    }
    if (stale(url, fetchdef) && std::string::npos == url.find("/fine")) {
      int before = refused++;
      for (int waited = 0; refused < together && waited < 5000; waited++) pause(1);
      pause(before * gapms);
      return fh::fhResponse(401, vmap(), Value::undef());
    }
    return fh::fhResponse(200, vmap({{"ok", Value(true)}}), Value::undef());
  }
};

// Whether these cases cannot run on this SDK, having said why after label.
static bool refreshSkips(const std::string& label) {
  std::string why;
  if (!fh::fhHasFeature("secrets")) {
    why = "this SDK lacks the secrets feature";
  } else if (is_nullish(getp(sdktest::atHome(getp(sharedConfig(), "options")), "auth"))) {
    why = "this SDK's config declares no auth";
  } else if (sdktest::keyed(vmap(), sdktest::PLACING).is_undef()) {
    why = sdktest::UNKEYED;
  }
  if (!why.empty()) std::cout << "concurrency_test: " << label << ": skipped, " << why << "\n";
  return !why.empty();
}

// A live client whose secrets feature refreshes its token from api, holding
// `token` to start with where one is given.
static std::shared_ptr<ProjectNameSDK> refreshClient(std::shared_ptr<TokenApi> api,
                                                     const char* token = nullptr) {
  vs::Injector fetch = [api](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    return api->fetch(as_str(vs::getelem(args, Value(int64_t(0)))), vs::getelem(args, Value(int64_t(1))));
  };
  Value exchange = vmap({{"active", Value(true)},
                         {"grant", Value(std::string("refresh_token"))},
                         {"url", Value(TOKEN_URL)},
                         {"request", Value(std::string("refresh_token"))},
                         {"response", Value(std::string("access_token"))},
                         {"statuses", vlist({Value(401)})},
                         {"retries", Value(1)}});
  Value features = bare();
  map_put(features, "secrets", vmap({{"active", Value(true)}, {"cache", Value(true)}, {"exchange", exchange}}));
  Value opts = liveOptions();
  map_put(opts, "system", vmap({{"fetch", Value(fetch)}}));
  map_put(opts, "feature", features);
  map_put(opts, "refresh", Value(std::string("CONCURRENCY-REFRESH")));
  return std::make_shared<ProjectNameSDK>(
    sdktest::keyed(sdktest::atPath(sdktest::withCredential(opts, token)), sdktest::PLACING));
}

static Value requestTo(const std::shared_ptr<ProjectNameSDK>& client, const std::string& path) {
  return client->direct(vmap({{"path", Value(path)}}));
}

// WIDTH requests on threads released together, the nth begun after n times gapms.
static std::vector<Value> requestsAtOnce(const std::shared_ptr<ProjectNameSDK>& client, int gapms = 0) {
  std::vector<Value> results(WIDTH);
  auto thrown = atOnce([&](int n) {
    pause(n * gapms);
    results[n] = requestTo(client, "p" + std::to_string(n));
  });
  for (const auto& msg : thrown) ASSERT_TRUE(false, "a request threw: " + msg);
  return results;
}

static int succeeded(const std::vector<Value>& results) {
  return (int) std::count_if(results.begin(), results.end(),
                             [](const Value& res) { return is_true(getp(res, "ok")); });
}

// First requests at once on a new client while its token endpoint fails: they
// share one refresh and its error, and the request after them refreshes again.
static void refresh_failed_is_shared_by_first_requests() {
  if (refreshSkips("refresh")) return;
  auto api = std::make_shared<TokenApi>();
  api->failing = true;
  auto client = refreshClient(api);
  auto results = requestsAtOnce(client);
  int first = api->refreshes;
  int shared = (int) std::count_if(results.begin(), results.end(), [](const Value& res) {
    return std::string::npos != as_str(getp(getp(res, "err"), "message")).find("token exchange failed: 503");
  });
  api->failing = false;
  Value next = requestTo(client, "next");
  std::cout << "concurrency_test: refresh: " << shared << " of " << WIDTH << " first requests shared " << first
            << " failed refresh(s)\n";
  ASSERT_EQ(first, 1, "refresh(es) by the first requests");
  ASSERT_EQ(shared, WIDTH, "first requests that failed with the refresh's error");
  ASSERT_EQ(succeeded({next}), 1, "of the request after them, which answered " + sdktest::vstr(next));
  ASSERT_EQ(api->refreshes.load(), 2, "refresh(es) in all");
}

// Requests at once whose token the API refuses, each refusal answered later
// than the one before: they share one refresh.
static void refresh_is_shared_by_refused_requests() {
  if (refreshSkips("refusal")) return;
  auto api = std::make_shared<TokenApi>();
  api->gapms = 5;
  api->together = WIDTH;
  auto results = requestsAtOnce(refreshClient(api, STALE.c_str()));
  std::cout << "concurrency_test: refusal: " << succeeded(results) << " of " << api->refused
            << " refused requests shared " << api->refreshes << " refresh(s)\n";
  ASSERT_EQ(api->refused.load(), WIDTH, "requests refused");
  ASSERT_EQ(succeeded(results), WIDTH, "requests that succeeded");
  ASSERT_EQ(api->refreshes.load(), 1, "refresh(es)");
}

// Requests begun one after another while a token is refreshed, each carrying
// the token held as it began: refused for that one, it takes the token
// refreshed since.
static void refresh_is_judged_by_the_token_carried() {
  if (refreshSkips("placement")) return;
  auto api = std::make_shared<TokenApi>();
  api->pausems = 20;
  api->gapms = 5;
  auto results = requestsAtOnce(refreshClient(api, STALE.c_str()), 5);
  std::cout << "concurrency_test: placement: " << succeeded(results) << " of " << WIDTH
            << " requests made while a token was refreshed shared " << api->refreshes << " refresh(s)\n";
  ASSERT_EQ(succeeded(results), WIDTH, "requests that succeeded");
  ASSERT_EQ(api->refreshes.load(), 1, "refresh(es)");
}

// Requests begun one after another once the token is past its life: they share
// one renewal.
static void refresh_past_a_tokens_life_is_shared() {
  if (refreshSkips("renewal")) return;
  auto api = std::make_shared<TokenApi>();
  api->pausems = 20;
  api->expires = 1;
  auto client = refreshClient(api);
  Value first = requestTo(client, "first");
  api->expires = 0;
  pause(1100);
  auto results = requestsAtOnce(client, 5);
  int renewed = api->refreshes - 1;
  std::cout << "concurrency_test: renewal: " << succeeded(results) << " of " << WIDTH
            << " requests past their token's life shared " << renewed << " refresh(s)\n";
  ASSERT_EQ(succeeded({first}), 1, "of the first request, which answered " + sdktest::vstr(first));
  ASSERT_EQ(succeeded(results), WIDTH, "requests that succeeded");
  ASSERT_EQ(renewed, 1, "renewal(s)");
}

// A request that needs no refresh is answered while one runs.
static void refresh_holds_up_no_request_needing_none() {
  if (refreshSkips("waiting")) return;
  auto api = std::make_shared<TokenApi>();
  auto client = refreshClient(api, STALE.c_str());
  std::promise<void> began;
  std::promise<void> answered;
  std::atomic<bool> running{false};
  api->during = [&]() {
    running = true;
    began.set_value();
    answered.get_future().wait_for(std::chrono::seconds(5));
    running = false;
  };
  Value refreshed;
  std::thread refresher([&]() { refreshed = requestTo(client, "refused"); });
  began.get_future().wait_for(std::chrono::seconds(10));
  Value passing = requestTo(client, "fine");
  int passed = running ? succeeded({passing}) : 0;
  answered.set_value();
  refresher.join();
  std::cout << "concurrency_test: waiting: " << passed
            << " of 1 requests needing no refresh answered while one ran\n";
  ASSERT_EQ(passed, 1, "request(s) answered while a refresh ran, by " + sdktest::vstr(passing));
  ASSERT_EQ(succeeded({refreshed}), 1, "of the request that refreshed, which answered " + sdktest::vstr(refreshed));
}

// A request made by the refresh's own transport, on its thread, cannot wait
// for it: it goes out with the token held, and refreshes none.
static void refresh_answers_a_request_of_its_own() {
  if (refreshSkips("nested")) return;
  auto api = std::make_shared<TokenApi>();
  auto client = refreshClient(api);
  bool asked = false;
  Value nested;
  api->during = [&]() {
    if (!asked) {
      asked = true;
      nested = requestTo(client, "fine");
    }
  };
  Value outer = requestTo(client, "outer");
  std::cout << "concurrency_test: nested: " << succeeded({nested}) << " of 1 requests made by a refresh answered\n";
  ASSERT_EQ(succeeded({nested, outer}), 2, "of the request made by the refresh and the one it ran for: " +
            sdktest::vstr(nested) + " and " + sdktest::vstr(outer));
  ASSERT_EQ(api->refreshes.load(), 1, "refresh(es)");
}

int main() {
  T_RUN(concurrent_first_requests_succeed);
  T_RUN(concurrent_resolutions_share_one_cached_operation);
  T_RUN(concurrent_registration_keeps_every_secret_masked);
  T_RUN(concurrent_requests_survive_registration);
  T_RUN(concurrent_basic_requests_survive_registration);
  T_RUN(concurrent_test_mode_requests);
  T_RUN(concurrent_features);
#if __has_include("../feature/timeout.hpp")
  T_RUN(concurrent_abandoned_attempt_leaves_its_call_alone);
  T_RUN(concurrent_abandoned_attempt_keeps_its_secrets);
#if __has_include("../feature/cost.hpp")
  T_RUN(concurrent_abandoned_attempt_is_charged_to_its_operation);
#endif
#endif
  T_RUN(refresh_failed_is_shared_by_first_requests);
  T_RUN(refresh_is_shared_by_refused_requests);
  T_RUN(refresh_is_judged_by_the_token_carried);
  T_RUN(refresh_past_a_tokens_life_is_shared);
  T_RUN(refresh_holds_up_no_request_needing_none);
  T_RUN(refresh_answers_a_request_of_its_own);
  return sdktest::summary("concurrency_test");
}
