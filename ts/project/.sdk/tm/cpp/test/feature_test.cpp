// ProjectName SDK — behavioural tests for the enterprise features (retry,
// cache, rbac, telemetry, ...), driven through the offline feature-test
// harness (mirrors java test/FeatureTest.java). Each block runs only when
// its feature is present in this SDK.

#include <algorithm>
#include <atomic>
#include <chrono>
#include <future>
#include <memory>
#include <mutex>
#include <regex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "harness.hpp"
#include "origin.hpp"

// The enterprise feature classes exercised below. Every feature header is
// shipped with the runtime; blocks whose feature is absent from this SDK's
// config are skipped at runtime via `have(...)` but must still compile.
#include "../feature/audit.hpp"
#include "../feature/cache.hpp"
#include "../feature/clienttrack.hpp"
#include "../feature/cost.hpp"
#include "../feature/debug.hpp"
#include "../feature/idempotency.hpp"
#include "../feature/metrics.hpp"
#include "../feature/netsim.hpp"
#include "../feature/paging.hpp"
#include "../feature/proxy.hpp"
#include "../feature/ratelimit.hpp"
#include "../feature/rbac.hpp"
#include "../feature/retry.hpp"
#include "../feature/streaming.hpp"
#include "../feature/telemetry.hpp"
#include "../feature/timeout.hpp"
#include "../feature/validate.hpp"

using namespace sdk;
using namespace sdk::fh;

// Every enterprise feature is present in this generated SDK; `have` mirrors
// JUnit's Assumptions.assumeTrue (skip when a feature is absent).
static bool have(std::initializer_list<std::string> names) {
  for (const auto& n : names) {
    if (!fhHasFeature(n)) {
      std::cerr << "skip: feature not present in this SDK: " << n << "\n";
      return false;
    }
  }
  return true;
}

// ---- injectable-callback builders (struct-func Values) ----------------

static Value keygenFn(const std::string& k) {
  vs::Injector fn = [k](vs::Injection&, const Value&, const std::string&, const Value&) { return Value(k); };
  return Value(fn);
}
static Value idgenFn(const std::string& suffix) { // kind -> kind + suffix
  vs::Injector fn = [suffix](vs::Injection&, const Value& args, const std::string&, const Value&) {
    return Value(as_str(vs::getelem(args, Value(int64_t(0)))) + suffix);
  };
  return Value(fn);
}
static Value collectFn(Value sink) { // Consumer<record>
  vs::Injector fn = [sink](vs::Injection&, const Value& args, const std::string&, const Value&) {
    sink.as_list()->push_back(vs::getelem(args, Value(int64_t(0))));
    return Value::undef();
  };
  return Value(fn);
}

template <typename T>
static FhFeature FF(std::shared_ptr<T> f, const Value& opts) { return fhF(f, opts); }

// A mock transport that answers each request by its number.
static FetcherFn serverOf(std::shared_ptr<FhRecorder> rec) {
  return [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
}

// What a feature that lists its records on the client keeps of them. The
// default, where max is -1, keeps a thousand.
struct MaxCase { int records; int kept; int max; };
static const MaxCase MAX_CASES[] = {{3, 2, 2}, {3, 0, 0}, {1001, 1000, -1}};

static Value withMax(const MaxCase& c, const Value& options) {
  if (0 <= c.max) map_put(options, "max", Value(c.max));
  return options;
}

// What the oldest record the feature still has says under a key.
static Value oldest(const Value& records, const std::string& key) {
  return records.as_list()->empty() ? Value::undef() : getp(records.as_list()->front(), key);
}

// ============================ netsim ===================================

static void netsim_fixedLatencyThenDelegate() {
  if (!have({"netsim"})) return;
  FhClock clock;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"latency", Value(250)}, {"sleep", clock.sleepFn()}}))});
  FhOpResult res = h->op(fhOp("load").setCtrl(fhMap({{"explain", vmap()}})));
  ASSERT_TRUE(res.ok, "expected ok");
  ASSERT_EQ(clock.t, (long long)250, "expected 250ms latency");
  ASSERT_EQ(f->calls, 1, "expected 1 call");
}

static void netsim_rangedLatencyInMinMax() {
  if (!have({"netsim"})) return;
  FhClock clock;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"latency", fhMap({{"min", Value(100)}, {"max", Value(300)}})},
                                        {"seed", Value(7)}, {"sleep", clock.sleepFn()}}))});
  h->op(fhOp("load"));
  ASSERT_TRUE(clock.t >= 100 && clock.t < 300, "expected latency in [100,300)");
}

static void netsim_equalMinMaxLatencyExact() {
  if (!have({"netsim"})) return;
  FhClock clock;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"latency", fhMap({{"min", Value(50)}, {"max", Value(50)}})},
                                        {"sleep", clock.sleepFn()}}))});
  h->op(fhOp("load"));
  ASSERT_EQ(clock.t, (long long)50, "expected exactly 50ms");
}

static void netsim_failTimesReturnsRetryableStatus() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"failTimes", Value(2)}, {"failStatus", Value(503)}}))});
  ASSERT_EQ(h->op(fhOp("load")).result->status, 503, "call1 503");
  ASSERT_EQ(h->op(fhOp("load")).result->status, 503, "call2 503");
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected third call to succeed");
}

static void netsim_failEveryFailsEveryNth() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"failEvery", Value(2)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "call 1 should succeed");
  ASSERT_FALSE(h->op(fhOp("load")).ok, "call 2 should fail");
  ASSERT_TRUE(h->op(fhOp("load")).ok, "call 3 should succeed");
}

static void netsim_failRateWithSeedDeterministic() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"failRate", Value(1)}, {"seed", Value(5)}}))});
  ASSERT_FALSE(h->op(fhOp("load")).ok, "expected deterministic failure");
}

static void netsim_errorTimesConnectionError() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"errorTimes", Value(1)}}))});
  ASSERT_EQ(fhErrCode(h->op(fhOp("load")).err), std::string("netsim_conn"), "expected netsim_conn");
}

static void netsim_offlineFailsEveryCall() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"offline", Value(true)}}))});
  ASSERT_EQ(fhErrCode(h->op(fhOp("load")).err), std::string("netsim_offline"), "expected netsim_offline");
}

static void netsim_rateLimitTimes429RetryAfter() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"rateLimitTimes", Value(1)}, {"retryAfter", Value(3)}}))});
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_EQ(res.result->status, 429, "expected 429");
  ASSERT_EQ_VAL(getp(res.result->headers, "retry-after"), Value("3"), "expected retry-after 3");
}

static void netsim_keepsTheLastMaxRecords() {
  if (!have({"netsim"})) return;
  for (const auto& c : MAX_CASES) {
    auto f = std::make_shared<NetsimFeature>();
    auto h = fhMake(nullptr, {FF(f, withMax(c, fhMap({{"errorTimes", Value(1)}, {"failTimes", Value(2)}})))});
    for (int n = 0; n < c.records; n++) h->op(fhOp("load"));
    ASSERT_EQ(f->calls, c.records, "every call is counted");
    ASSERT_EQ((int)f->applied.as_list()->size(), c.kept, "the records kept");
    if (0 < c.kept) ASSERT_EQ_VAL(oldest(f->applied, "failStatus"), Value(503), "the oldest record went first");
  }
}

static void netsim_inactiveDoesNotWrap() {
  if (!have({"netsim"})) return;
  auto f = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}, {"offline", Value(true)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "inactive netsim must not simulate");
  ASSERT_EQ(f->calls, 0, "expected 0 simulated calls");
}

// Faults inside a body: a body `abcdefghij` in chunks, read through
// netsim on a call that carries a transfer.
static Value twoChunks(int status) {
  Value out = fhResponse(status, Value::undef(), vmap());
  auto n = std::make_shared<int>(0);
  map_put(out, "stream", Value(vs::Injector([n](vs::Injection&, const Value& arg, const std::string&,
                                                const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return Value::undef();
    const char* parts[] = { "abcde", "fghij" };
    return *n < 2 ? Value(std::string(parts[(*n)++])) : Value::undef();
  })));
  return out;
}

struct BodyRead {
  std::string got;
  std::string code;
};

static BodyRead readBody(const FhOpResult& res) {
  BodyRead out;
  try {
    for (std::string c; !(c = res.ctx->response->readChunk(res.ctx)).empty();) out.got += c;
  } catch (const SdkErrorPtr& err) {
    out.code = err->code;
  }
  return out;
}

static FhOpResult transferOp(const std::shared_ptr<FhHarness>& h) {
  return h->op(fhOp("load").setCtrl(fhMap({{"transfer", fhMap({{"direction", Value("read")}})}})));
}

static std::shared_ptr<FhHarness> faulted(const Value& body, const Value& extra = Value::undef()) {
  Value opts = fhMap({{"body", body}});
  if (extra.is_map()) {
    for (const auto& kv : *extra.as_map()) map_put(opts, kv.first, kv.second);
  }
  return fhMake([](CtxPtr, const std::string&, const Value&) -> Value { return twoChunks(200); },
                {FF(std::make_shared<NetsimFeature>(), opts)});
}

static void netsim_bodyCutAfterBytes() {
  if (!have({"netsim"})) return;
  auto h = faulted(fhMap({{"cut", fhMap({{"after", Value(4)}, {"times", Value(1)}})}}));
  FhOpResult res = transferOp(h);
  ASSERT_TRUE(res.ok, "a cut body still answers 200");
  BodyRead first = readBody(res);
  ASSERT_EQ(first.got, std::string("abcd"), "the cut body's bytes");
  ASSERT_EQ(first.code, std::string("netsim_cut"), "the cut's code");
  BodyRead next = readBody(transferOp(h));
  ASSERT_TRUE(next.code.empty() && "abcdefghij" == next.got, "the next body is whole");
}

static void netsim_bodyCorruptAt() {
  if (!have({"netsim"})) return;
  auto h = faulted(fhMap({{"corrupt", fhMap({{"at", Value(6)}, {"times", Value(2)}})}}));
  std::string flipped = std::string("abcdef") + static_cast<char>('g' ^ 0xff) + "hij";
  ASSERT_EQ(readBody(transferOp(h)).got, flipped, "the first answer's byte 6");
  ASSERT_EQ(readBody(transferOp(h)).got, flipped, "the second answer's byte 6");
  ASSERT_EQ(readBody(transferOp(h)).got, std::string("abcdefghij"), "the third answer is whole");
}

static void netsim_bodyStallSleeps() {
  if (!have({"netsim"})) return;
  auto slept = std::make_shared<std::vector<long long>>();
  vs::Injector fn = [slept](vs::Injection&, const Value& args, const std::string&, const Value&) {
    slept->push_back(vs::getelem(args, Value(int64_t(0))).as_int());
    return Value::undef();
  };
  auto h = faulted(fhMap({{"stall", fhMap({{"after", Value(3)}, {"ms", Value(250)}})}}),
                   fhMap({{"sleep", Value(fn)}}));
  ASSERT_EQ(readBody(transferOp(h)).got, std::string("abcdefghij"), "a stalled body is whole");
  ASSERT_TRUE(1 == slept->size() && 250 == (*slept)[0], "the stall slept 250 ms once");
}

// An error answer, an answer without a body and a call without a transfer
// pass untouched and spend nothing; times -1 is the default 1.
static void netsim_bodyFaultsOnlyTransfers() {
  if (!have({"netsim"})) return;
  int call = 0;
  auto h = fhMake([&call](CtxPtr, const std::string&, const Value&) -> Value {
    call++;
    if (1 == call) return twoChunks(404);
    if (2 == call) {
      Value out = fhResponse(200, Value::undef(), vmap());
      map_remove(out, "body");
      return out;
    }
    return twoChunks(200);
  }, {FF(std::make_shared<NetsimFeature>(),
         fhMap({{"body", fhMap({{"cut", fhMap({{"after", Value(1)}, {"times", Value(-1)}})}})}}))});
  FhOpResult missing = transferOp(h);
  ASSERT_FALSE(missing.ok, "the 404 is its status");
  transferOp(h);
  FhOpResult plain = h->op(fhOp("load"));
  ASSERT_EQ(readBody(plain).got, std::string("abcdefghij"), "a call without a transfer was faulted");
  BodyRead cut = readBody(transferOp(h));
  ASSERT_TRUE("a" == cut.got && "netsim_cut" == cut.code, "the fault was spent before a transfer's body");
  ASSERT_EQ(readBody(transferOp(h)).got, std::string("abcdefghij"), "times -1 counted more than once");
}

// ============================ retry ====================================

static void retry_retriesTransientThenSucceeds() {
  if (!have({"retry", "netsim"})) return;
  FhClock clock;
  auto rf = std::make_shared<RetryFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failTimes", Value(2)}, {"failStatus", Value(503)}})),
      FF(rf, fhMap({{"retries", Value(3)}, {"minDelay", Value(10)}, {"jitter", Value(false)}, {"sleep", clock.sleepFn()}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success after retries");
  ASSERT_EQ(rf->attempts, 2, "expected 2 retries");
}

static void retry_givesUpAfterBudget() {
  if (!have({"retry", "netsim"})) return;
  FhClock clock;
  auto rf = std::make_shared<RetryFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failTimes", Value(9)}, {"failStatus", Value(500)}})),
      FF(rf, fhMap({{"retries", Value(2)}, {"minDelay", Value(1)}, {"jitter", Value(false)}, {"sleep", clock.sleepFn()}}))});
  ASSERT_EQ(h->op(fhOp("load")).result->status, 500, "expected final 500");
}

static void retry_keepsTheLastMaxRecords() {
  if (!have({"retry"})) return;
  for (const auto& c : MAX_CASES) {
    FhClock clock;
    auto rec = std::make_shared<FhRecorder>();
    int records = c.records;
    rec->reply = [records](int n, const Value&) { return fhResponse(n <= records ? 503 : 200, vmap(), Value::undef()); };
    auto f = std::make_shared<RetryFeature>();
    auto h = fhMake(serverOf(rec), {FF(f, withMax(c, fhMap({{"retries", Value(records)}, {"minDelay", Value(1)},
        {"factor", Value(1)}, {"jitter", Value(false)}, {"sleep", clock.sleepFn()}})))});
    ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success after the retries");
    ASSERT_EQ(f->attempts, records, "every retry is counted");
    ASSERT_EQ((int)f->retries.as_list()->size(), c.kept, "the records kept");
    if (0 < c.kept) ASSERT_EQ_VAL(oldest(f->retries, "attempt"), Value(2), "the oldest record went first");
  }
}

static void retry_doesNotRetryNonRetryableStatus() {
  if (!have({"retry"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(404, Value(nullptr), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(3)}, {"minDelay", Value(0)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
}

// A signal another thread cancels soon after the call starts ends each wait at
// once, and the call fails as request_aborted.
static FhOpSpec cancelledOp() {
  auto flag = std::make_shared<std::atomic<bool>>(false);
  std::thread([flag]() {
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    flag->store(true);
  }).detach();
  return fhOp("load").setCtrl(fhMap({{"signal", cancelSignal(flag)}}));
}

static void assertAborted(const FhOpResult& res, std::chrono::steady_clock::time_point started,
                          long long within) {
  ASSERT_TRUE(!res.ok, "a cancelled call succeeded");
  ASSERT_EQ(fhErrCode(res.err), std::string("request_aborted"), "cancel: error code");
  auto took = std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now() - started).count();
  ASSERT_TRUE(took < within, "cancel: the wait did not end at once");
}

static void cancel_endsTheRetryBackoff() {
  if (!have({"retry"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(503, Value(nullptr), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(3)},
      {"minDelay", Value(20000)}, {"maxDelay", Value(20000)}, {"jitter", Value(false)}}))});
  auto started = std::chrono::steady_clock::now();
  assertAborted(h->op(cancelledOp()), started, 5000);
  ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
  std::printf("ran %s\n", __func__);
}

static void cancel_endsTheNetsimLatency() {
  if (!have({"netsim"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<NetsimFeature>(), fhMap({{"latency", Value(20000)}}))});
  auto started = std::chrono::steady_clock::now();
  assertAborted(h->op(cancelledOp()), started, 5000);
  std::printf("ran %s\n", __func__);
}

static void cancel_endsTheRatelimitWait() {
  if (!have({"ratelimit"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<RatelimitFeature>(),
      fhMap({{"rate", Value(0.05)}, {"burst", Value(1)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "the first call has a token");
  auto started = std::chrono::steady_clock::now();
  assertAborted(h->op(cancelledOp()), started, 5000);
  std::printf("ran %s\n", __func__);
}

static void cancel_endsTheTimeoutWait() {
  if (!have({"timeout"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) {
    std::this_thread::sleep_for(std::chrono::milliseconds(3000));
    return fhResponse(200, Value(nullptr), Value::undef());
  };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<TimeoutFeature>(), fhMap({{"ms", Value(20000)}}))});
  auto started = std::chrono::steady_clock::now();
  assertAborted(h->op(cancelledOp()), started, 2000);
  std::printf("ran %s\n", __func__);
}

static void retry_retriesTransportErrorThenReturnsIt() {
  if (!have({"retry"})) return;
  FhClock clock;
  auto n = std::make_shared<int>(0);
  FetcherFn server = [n](CtxPtr ctx, const std::string&, const Value&) -> Value {
    (*n)++;
    throw ctx->makeError("boom", "boom");
  };
  auto h = fhMake(server, {FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(2)}, {"minDelay", Value(1)}, {"jitter", Value(false)}, {"sleep", clock.sleepFn()}}))});
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_FALSE(res.ok, "expected failure");
  ASSERT_EQ(*n, 3, "expected 3 attempts");
}

static void retry_aRefusalOfTheSdksOwnIsNotRepeatedAFailureIs() {
  if (!have({"retry"})) return;
  struct Case { std::string code; int sent; int records; long long ms; };
  const std::vector<Case> cases = {
    {"fetch_getonly_block", 1, 0, 0}, {"fetch_invalid", 1, 0, 0}, {"hmac_secret", 1, 0, 0}, {"request_aborted", 1, 0, 0},
    {"timeout", 3, 2, 3}, {"netsim_conn", 3, 2, 3}, {"custom", 3, 2, 3}};
  for (const auto& c : cases) {
    FhClock clock;
    auto n = std::make_shared<int>(0);
    const std::string code = c.code;
    FetcherFn server = [n, code](CtxPtr ctx, const std::string&, const Value&) -> Value {
      (*n)++;
      throw ctx->makeError(code, "no answer");
    };
    auto rf = std::make_shared<RetryFeature>();
    auto h = fhMake(server, {FF(rf, fhMap({{"retries", Value(2)}, {"minDelay", Value(1)}, {"jitter", Value(false)}, {"sleep", clock.sleepFn()}}))});
    ASSERT_FALSE(h->op(fhOp("load")).ok, code + ": expected failure");
    ASSERT_EQ(*n, c.sent, code + ": requests sent");
    ASSERT_EQ((int)rf->retries.as_list()->size(), c.records, code + ": records");
    ASSERT_EQ(clock.t, c.ms, code + ": ms waited");
  }
}

static void retry_aClientWithNoTransportIsRefusedOnce() {
  if (!have({"retry"})) return;
  FhClock clock;
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(fhMap({{"base", Value("http://127.0.0.1:9")},
    {"auth", fhMap({{"active", Value(false)}})},
    {"feature", fhMap({{"retry", fhMap({{"active", Value(true)}, {"sleep", clock.sleepFn()}})}})}})));
  std::string code = "answered";
  try {
    client->getUtility()->fetcher(client->getRootCtx(), "http://127.0.0.1:9/w",
      fhMap({{"method", Value("GET")}, {"headers", vmap()}}));
  } catch (const SdkErrorPtr& e) {
    code = e->code;
  }
  ASSERT_TRUE(code == "fetch_no_transport", "expected fetch_no_transport, got " + code);
  ASSERT_TRUE(0 == clock.t, "a refusal waits for nothing");
}

static void retry_theRecordMasksASecretItsErrorQuotes() {
  if (!have({"retry"})) return;
  const std::string secret = "sk-retry-secret-0123456789";
  FetcherFn server = [secret](CtxPtr ctx, const std::string& url, const Value&) -> Value {
    throw ctx->makeError("boom", "no answer from " + url + "?key=" + secret);
  };
  auto rf = std::make_shared<RetryFeature>();
  auto h = fhMakeOpts(fhMap({{"clean", fhMap({{"values", vlist({Value(secret)})}})}}), server,
    {FF(rf, fhMap({{"retries", Value(1)}, {"minDelay", Value(0)}}))});
  h->op(fhOp("load"));
  const std::string kept = vs::jsonify(rf->retries, 0);
  ASSERT_TRUE(kept.find("?key=[redacted]") != std::string::npos, "expected the secret masked, got " + kept);
}

static void retry_retriesNilTransportResult() {
  if (!have({"retry"})) return;
  auto n = std::make_shared<int>(0);
  FetcherFn server = [n](CtxPtr, const std::string&, const Value&) -> Value {
    (*n)++;
    if (*n < 2) return Value::undef();
    return fhResponse(200, fhMap({{"ok", Value(true)}}), Value::undef());
  };
  auto h = fhMake(server, {FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(3)}, {"minDelay", Value(0)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
  ASSERT_EQ(*n, 2, "expected 2 attempts");
}

static void retry_honoursServerRetryAfter() {
  if (!have({"retry", "netsim"})) return;
  FhClock clock;
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"rateLimitTimes", Value(1)}, {"retryAfter", Value(2)}})),
      FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(2)}, {"minDelay", Value(10)}, {"maxDelay", Value(60000)}, {"jitter", Value(false)}, {"sleep", clock.sleepFn()}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
  ASSERT_EQ(clock.t, (long long)2000, "expected 2000ms Retry-After wait");
}

static void retry_inactiveDoesNotWrap() {
  if (!have({"retry"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(503, Value(nullptr), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<RetryFeature>(), fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
}

// ============================ timeout ==================================

static void timeout_slowRequestTimesOut() {
  if (!have({"timeout"})) return;
  auto f = std::make_shared<TimeoutFeature>();
  FetcherFn server = [](CtxPtr, const std::string&, const Value&) -> Value {
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    return fhResponse(200, fhMap({{"ok", Value(true)}}), Value::undef());
  };
  auto h = fhMake(server, {FF(f, fhMap({{"ms", Value(10)}}))});
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_EQ(fhErrCode(res.err), std::string("timeout"), "expected timeout error");
  ASSERT_EQ(f->count, 1, "expected 1 timeout");
}

// A clock standing at 0 for the calling thread and at `later` for any other.
static vs::Injector workerClock(long long later) {
  auto caller = std::this_thread::get_id();
  return [caller, later](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    return Value(std::this_thread::get_id() == caller ? 0LL : later);
  };
}

// The deadline runs from the request's start, not from the wait: a response
// that arrives after it is a timeout even when the caller only looks once it
// is complete. The clock stands at the start for the caller and 300 ms later
// for the worker.
static void timeout_lateResponseTimesOutHoweverLateTheCallerLooks() {
  if (!have({"timeout"})) return;
  auto f = std::make_shared<TimeoutFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"ms", Value(20)}, {"now", Value(workerClock(300))}}))});
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_EQ(fhErrCode(res.err), std::string("timeout"), "expected timeout error");
  ASSERT_EQ(f->count, 1, "expected 1 timeout");
}

// A transport failure after the deadline is a timeout too, not the failure.
static void timeout_lateFailureTimesOut() {
  if (!have({"timeout"})) return;
  auto f = std::make_shared<TimeoutFeature>();
  FetcherFn failing = [](CtxPtr ctx, const std::string&, const Value&) -> Value {
    throw ctx->makeError("socket_closed", "socket closed");
  };
  auto h = fhMake(failing, {FF(f, fhMap({{"ms", Value(20)}, {"now", Value(workerClock(300))}}))});
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_EQ(fhErrCode(res.err), std::string("timeout"), "expected timeout error");
  ASSERT_EQ(f->count, 1, "expected 1 timeout");
}

// The attempt goes on in its own thread: what it sends is counted after the
// time that two more attempts would take.
static void timeout_aDeadlineEndsTheRetryBeneathIt() {
  if (!have({"timeout", "retry"})) return;
  auto sent = std::make_shared<std::atomic<int>>(0);
  auto ended = std::make_shared<std::atomic<int>>(0);
  FetcherFn server = [sent, ended](CtxPtr ctx, const std::string&, const Value& fetchdef) -> Value {
    ++*sent;
    for (int i = 0; i < 30 && !fopt::fcancelled(fetchdef); i++) {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    if (fopt::fcancelled(fetchdef)) ++*ended;
    throw ctx->makeError("fetch_transport", "the request was ended");
  };
  auto f = std::make_shared<TimeoutFeature>();
  auto h = fhMake(server, {FF(std::make_shared<RetryFeature>(), fhMap({{"minDelay", Value(1)}})),
      FF(f, fhMap({{"ms", Value(30)}}))});
  static std::vector<decltype(h)> keep;
  keep.push_back(h);
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_EQ(fhErrCode(res.err), std::string("timeout"), "expected timeout error");
  ASSERT_EQ(f->count, 1, "expected 1 timeout");
  std::this_thread::sleep_for(std::chrono::milliseconds(500));
  ASSERT_EQ(sent->load(), 1, "expected 1 request");
  ASSERT_EQ(ended->load(), 1, "expected the request ended by its signal");
}

static void timeout_fastRequestPasses() {
  if (!have({"timeout"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<TimeoutFeature>(), fhMap({{"ms", Value(1000)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
}

static void timeout_msZeroDisables() {
  if (!have({"timeout"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<TimeoutFeature>(), fhMap({{"ms", Value(0)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
}

// Many locales write 1.25 as 1,25, and read 1.25 as 1.
static void cost_fractionsHaveAPoint() {
  if (!have({"cost"})) return;
  FetcherFn server = [](CtxPtr, const std::string&, const Value&) -> Value {
    return fhResponse(200, fhMap({{"ok", Value(true)}}), fhMap({{"x-cost", Value("1.25")}}));
  };
  auto h = fhMake(server, {FF(std::make_shared<CostFeature>(), fhMap({{"header", Value("x-cost")},
      {"perUnit", Value(1)}, {"budget", Value(2.5)}, {"onBudget", Value("deny")}}))});
  h->op(fhOp("load"));
  h->op(fhOp("load"));
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_EQ(fhErrCode(res.err), std::string("cost_budget"), "expected the third call to be refused");
  ASSERT_TRUE(res.err && std::string::npos !=
      std::string(res.err->msg).find("Cost budget of 2.5 USD is spent (2.5 USD used)"),
      "expected the refusal to name both amounts");
}

// The attempt the deadline gave up on is priced with no answer to read.
static void timeout_costNamesTheSourceOfAnAnsweredAttempt() {
  if (!have({"timeout", "cost", "retry"})) return;
  auto sent = std::make_shared<std::atomic<int>>(0);
  std::promise<void> release;
  std::shared_future<void> released = release.get_future().share();
  FetcherFn server = [sent, released](CtxPtr, const std::string&, const Value&) -> Value {
    if (1 == ++*sent) released.wait();
    return fhResponse(200, fhMap({{"ok", Value(true)}}), fhMap({{"x-cost", Value("2")}}));
  };
  auto f = std::make_shared<CostFeature>();
  auto h = fhMake(server,
      {FF(f, fhMap({{"header", Value("x-cost")}, {"perUnit", Value(1)}, {"unit", Value(5)}})),
       FF(std::make_shared<TimeoutFeature>(), fhMap({{"ms", Value(250)}})),
       FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(1)}, {"minDelay", Value(0)}}))});
  // The held attempt goes on reading the client after this test.
  static std::vector<decltype(h)> keep;
  keep.push_back(h);
  FhOpResult res = h->op(fhOp("load"));
  release.set_value();
  ASSERT_TRUE(res.ok, "expected the second attempt to answer");
  ASSERT_EQ_VAL(getp(f->last, "source"), Value("header"), "expected the answered attempt's source");
  ASSERT_EQ_VAL(getp(f->last, "amount"), Value(7.0), "expected both attempts' prices");
  ASSERT_EQ_VAL(getp(f->last, "attempts"), Value(2), "expected 2 attempts");
}

static void timeout_inactiveDoesNotWrap() {
  if (!have({"timeout"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<TimeoutFeature>(), fhMap({{"active", Value(false)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
}

// ============================ ratelimit ================================

static void ratelimit_throttlesOnceBurstSpent() {
  if (!have({"ratelimit"})) return;
  FhClock clock;
  auto f = std::make_shared<RatelimitFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"rate", Value(1)}, {"burst", Value(2)}, {"now", clock.nowFn()}, {"sleep", clock.sleepFn()}}))});
  h->op(fhOp("load"));
  h->op(fhOp("load"));
  h->op(fhOp("load"));
  ASSERT_EQ(f->throttled, 1, "expected 1 throttle");
  ASSERT_TRUE(clock.t > 0, "expected the clock to advance while throttled");
}

static void ratelimit_burstDefaultsToRateAndRefills() {
  if (!have({"ratelimit"})) return;
  FhClock clock;
  auto f = std::make_shared<RatelimitFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"rate", Value(2)}, {"now", clock.nowFn()}, {"sleep", clock.sleepFn()}}))});
  h->op(fhOp("load"));
  h->op(fhOp("load"));
  clock.advance(1000);
  h->op(fhOp("load"));
  ASSERT_EQ(f->throttled, 0, "expected no throttling after refill");
}

static void ratelimit_inactiveDoesNotWrap() {
  if (!have({"ratelimit"})) return;
  auto f = std::make_shared<RatelimitFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
  ASSERT_EQ(f->throttled, 0, "expected no throttling");
}

// ============================ cache ====================================

static void cache_servesRepeatedReadFromCache() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"ttl", Value(10000)}}))});
  FhOpResult a = h->op(fhOp("load").setPath("/w/1"));
  FhOpResult b = h->op(fhOp("load").setPath("/w/1"));
  ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 network call");
  ASSERT_EQ_VAL(a.data, b.data, "expected identical cached data");
  ASSERT_EQ(f->hit, 1, "expected 1 hit");
}

static void cache_doesNotCacheNonGet() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), Value::undef())});
  h->op(fhOp("create").setPath("/w"));
  h->op(fhOp("create").setPath("/w"));
  ASSERT_EQ((int)rec->calls.size(), 2, "expected 2 calls");
}

static void cache_doesNotCacheNon2xx() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(500, Value(nullptr), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(server, {FF(f, Value::undef())});
  h->op(fhOp("load").setPath("/w"));
  h->op(fhOp("load").setPath("/w"));
  ASSERT_EQ((int)rec->calls.size(), 2, "expected 2 calls");
  ASSERT_EQ(f->bypass, 2, "expected 2 bypasses");
}

// Changes an answer where a later one would show it: at its top and below it.
static void change(const Value& data) {
  setp(vs::getelem(getp(data, "list"), Value(1)), "deep", Value("changed"));
  setp(data, "id", Value("changed"));
}

static Value readJson(const Value& res) {
  vs::Injection inj(Value::undef(), Value::undef());
  return mapget(res, "json").as_injector()(inj, Value::undef(), std::string(""), Value::undef());
}

static void cache_eachAnswerHasABodyOfItsOwn() {
  if (!have({"cache"})) return;
  const std::string text = "{\"id\":\"w1\",\"list\":[1,{\"deep\":true}],\"whole\":3,\"part\":1.5,"
                           "\"none\":null,\"empty\":[],\"bare\":{}}";
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [text](int, const Value&) { return fhTexted(text, Value::undef()); };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(serverOf(rec), {FF(f, fhMap({{"ttl", Value(10000)}}))});
  FhOpResult miss = h->op(fhOp("load").setPath("/w/1"));
  FhOpResult hit = h->op(fhOp("load").setPath("/w/1"));
  for (const auto& answer : {miss, hit}) {
    ASSERT_EQ(vs::jsonify(answer.data, 0), text, "the answer");
    change(answer.data);
    ASSERT_EQ(vs::jsonify(h->op(fhOp("load").setPath("/w/1")).data, 0), text,
              "a change to one answer reached a later one");
  }
  ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
  ASSERT_EQ_VAL(hit.ctx->response->body, Value(text), "the text of a hit");
  // An entry counts the values it holds beside its text.
  ASSERT_EQ(f->size, text.size(), "the entry is the text alone");
}

static void cache_aByteOrderMarkStaysInTheTextAlone() {
  if (!have({"cache"})) return;
  const std::string text = "\xEF\xBB\xBF{\"id\":\"w1\"}";
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [text](int, const Value&) {
    Value res = fhTexted("{\"id\":\"w1\"}", Value::undef());
    map_put(res, "body", Value(text));
    return res;
  };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(serverOf(rec), {FF(f, fhMap({{"ttl", Value(10000)}}))});
  for (int n = 0; n < 2; n++) {
    FhOpResult answer = h->op(fhOp("load").setPath("/w/1"));
    ASSERT_EQ(vs::jsonify(answer.data, 0), std::string("{\"id\":\"w1\"}"), "the answer");
    ASSERT_EQ_VAL(answer.ctx->response->body, Value(text), "the text");
  }
  ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
  ASSERT_EQ(f->size, text.size(), "the entry is the marked text alone");
}

// Read from its text, each number would be an integer.
static void cache_valuesComeBackAsTheTransportGaveThem() {
  if (!have({"cache"})) return;
  auto made = [] {
    return fhMap({{"id", Value("w1")}, {"moons", Value(3.0)},
                  {"list", vlist({Value(1.0), fhMap({{"deep", Value(true)}})})}});
  };
  for (const std::string text : {"not-used", "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}"}) {
    Value seed = made();
    auto rec = std::make_shared<FhRecorder>();
    rec->reply = [seed, text](int, const Value&) {
      Value res = fhResponse(200, seed, Value::undef());
      map_put(res, "body", Value(text));
      return res;
    };
    auto h = fhMake(serverOf(rec), {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}}))});
    for (int n = 0; n < 2; n++) {
      Value seen = h->op(fhOp("load").setPath("/w/1")).data;
      ASSERT_EQ_VAL(seen, made(), "answer " + std::to_string(n));
      ASSERT_TRUE(getp(seen, "moons").is_double(), "the number keeps its type");
      change(seen);
      ASSERT_EQ_VAL(seed, made(), "a change reached the transport's own value");
    }
    map_put(seed, "id", Value("theirs"));
    ASSERT_EQ_VAL(h->op(fhOp("load").setPath("/w/1")).data, made(), "the entry holds the transport's own value");
    ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
  }
}

static void cache_keepsWhatAWrapperBeneathItChanged() {
  if (!have({"cache"})) return;
  auto ours = [] { return fhMap({{"id", Value("w1")}, {"name", Value("ours")}}); };
  for (bool inPlace : {true, false}) {
    auto rec = std::make_shared<FhRecorder>();
    rec->reply = [ours, inPlace](int, const Value&) {
      Value res = fhTexted("{\"id\":\"w1\",\"name\":\"theirs\"}", Value::undef());
      if (inPlace) map_put(readJson(res), "name", Value("ours"));
      else map_put(res, "json", json_thunk(ours()));
      return res;
    };
    auto h = fhMake(serverOf(rec), {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}}))});
    for (int n = 0; n < 2; n++) {
      ASSERT_EQ_VAL(h->op(fhOp("load").setPath("/w/1")).data, ours(),
                    (inPlace ? "in place: answer " : "its own json: answer ") + std::to_string(n));
    }
    ASSERT_EQ((int)rec->calls.size(), 1, "expected 1 call");
  }
}

static void cache_handsOnUnreadWhatItWillNotStore() {
  if (!have({"cache"})) return;
  const std::string over(99, 'x');
  struct Case { std::string what; Value res; int reads; };
  const std::vector<Case> cases = {
    {"a text over the bound", fhTexted("\"" + over + "\"", Value::undef()), 0},
    {"no lifetime", fhTexted("\"x\"", fhMap({{"cache-control", Value("no-store")}})), 0},
    // How long values are shows only once they are read.
    {"values over the bound", fhResponse(200, Value(over), Value::undef()), 1},
  };
  for (const auto& c : cases) {
    Value want = readJson(c.res);
    auto seen = std::make_shared<int>(0);
    vs::Injector counted = [want, seen](vs::Injection&, const Value&, const std::string&, const Value&) {
      ++*seen;
      return want;
    };
    map_put(c.res, "json", Value(counted));
    Value res = c.res;
    auto f = std::make_shared<CacheFeature>();
    auto h = fhMake([res](CtxPtr, const std::string&, const Value&) { return res; },
                    {FF(f, fhMap({{"ttl", Value(10000)}, {"size", fhMap({{"max", Value(100)}})}}))});
    Value out = h->utility->fetcher(h->rootctx, "http://api.test/w/1", fhMap({{"method", Value("GET")}}));
    ASSERT_EQ(*seen, c.reads, "times the json was read: " + c.what);
    ASSERT_EQ_VAL(readJson(out), want, c.what);
    ASSERT_EQ(f->bypass, 1, c.what);
    ASSERT_EQ(f->size, (size_t)0, c.what);
  }
}

static void cache_asksEachTimeForAnAnswerThatHandsOutALink() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int n, const Value&) {
    return fhTexted("{\"url\":\"https://files.example.test/e1?sig=" + std::to_string(n) + "\"}", Value::undef());
  };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(serverOf(rec), {FF(f, Value::undef())});
  const auto load = [&h](const Value& point) {
    return as_str(getp(h->op(fhOp("load").setPath("/episode/e1/audio-link").setPoint(point)).data, "url"));
  };
  const Value linked = fhMap({{"links", vlist({fhMap({
    {"url", Value("url")}, {"slot", Value("audio")}, {"dir", Value("read")}})})}});
  ASSERT_EQ(load(linked), "https://files.example.test/e1?sig=1", "the first link");
  ASSERT_EQ(load(linked), "https://files.example.test/e1?sig=2", "a stored link was handed out");
  ASSERT_EQ(f->bypass, 2, "passed by");
  ASSERT_EQ((int)f->size, 0, "total");

  // Another point's answer is stored as before.
  const std::string stored = load(vmap());
  ASSERT_EQ(load(vmap()), stored, "another point's answer");
  ASSERT_EQ((int)rec->calls.size(), 3, "requests");
}

static void cache_aMaxOfZeroOrBelowStoresNothing() {
  if (!have({"cache"})) return;
  for (int max : {0, -1}) {
    int calls = 0;
    auto f = std::make_shared<CacheFeature>();
    auto h = fhMake([&](CtxPtr, const std::string&, const Value&) {
      return fhTexted("\"" + std::to_string(++calls) + "\"", Value::undef());
    }, {FF(f, fhMap({{"max", Value(max)}}))});
    const std::string at = " at a max of " + std::to_string(max);
    ASSERT_EQ_VAL(h->op(fhOp("load")).data, Value("1"), "the first read" + at);
    ASSERT_EQ_VAL(h->op(fhOp("load")).data, Value("2"), "the second read" + at);
    ASSERT_EQ(f->hit, 0, "hits" + at);
    ASSERT_EQ(f->miss, 0, "misses" + at);
    ASSERT_EQ(f->bypass, 2, "passed by" + at);
    ASSERT_EQ((int)f->size, 0, "total" + at);
  }
}

static void cache_boundsTheTextOfTheStore() {
  if (!have({"cache"})) return;
  auto sized = [](const std::string& path) { return "/large" == path ? 90 : "/over" == path ? 101 : 40; };
  int calls = 0;
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake([&](CtxPtr, const std::string& url, const Value&) {
    calls++;
    return fhTexted("\"" + std::string(sized(url.substr(std::string("http://api.test").size())) - 2, 'x') + "\"",
                    Value::undef());
  }, {FF(f, fhMap({{"ttl", Value(10000)}, {"size", fhMap({{"max", Value(100)}})}}))});
  struct Step { std::string path; int calls; size_t total; };
  const std::vector<Step> steps = {
    {"/a", 1, 40}, {"/b", 2, 80},
    // The oldest goes, and the two newest stay.
    {"/c", 3, 80}, {"/b", 3, 80}, {"/c", 3, 80},
    // Longer than the bound by itself: handed on whole, and nothing goes.
    {"/over", 4, 80}, {"/b", 4, 80},
    {"/large", 5, 90}, {"/large", 5, 90}, {"/b", 6, 40},
  };
  for (const auto& step : steps) {
    Value data = h->op(fhOp("load").setPath(step.path)).data;
    ASSERT_EQ((int)as_str(data).size(), sized(step.path) - 2, "read of " + step.path);
    ASSERT_EQ(calls, step.calls, "calls after " + step.path);
    ASSERT_EQ(f->size, step.total, "total after " + step.path);
  }
  ASSERT_EQ(f->bypass, 1, "expected 1 bypass");
}

static void cache_anEntryGivesItsTextBack() {
  if (!have({"cache"})) return;
  FhClock clock;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int n, const Value&) {
    return 9 == n ? fhResponse(500, Value::undef(), Value::undef())
                  : fhTexted("\"" + std::to_string(n) + "\"", Value::undef());
  };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(serverOf(rec), {FF(f, fhMap({{"ttl", Value(10000)}, {"max", Value(2)}, {"now", clock.nowFn()}}))});
  struct Step { std::string op; std::string path; int wait; size_t total; };
  const std::vector<Step> steps = {
    {"load", "/a", 0, 3},
    {"load", "/a", 20000, 3}, // replaces the expired one
    {"load", "/b", 0, 6},
    {"load", "/c", 0, 6}, // evicts /a
    {"update", "/b", 0, 3},
    {"update", "/c", 0, 0},
    {"load", "/d", 0, 3},
    {"load", "/e", 20000, 6},
    {"load", "/d", 0, 3}, // expired, and the read then failed
  };
  for (const auto& step : steps) {
    clock.advance(step.wait);
    h->op(fhOp(step.op).setPath(step.path));
    ASSERT_EQ(f->size, step.total, step.op + " " + step.path);
  }
}

static void cache_passesOtherThanJsonByUnread() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  auto sent = std::make_shared<std::vector<Value>>();
  rec->reply = [sent](int, const Value&) {
    Value res = fhResponse(200, Value::undef(), vmap({{"content-type", Value(std::string("audio/wav"))}}));
    sent->push_back(res);
    return res;
  };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(server, {FF(f, Value::undef())});
  FhOpResult a = h->op(fhOp("load").setPath("/w/1/audio"));
  FhOpResult b = h->op(fhOp("load").setPath("/w/1/audio"));
  // The transport's own response shares its headers map; a rebuilt copy does not.
  auto same = [&](const FhOpResult& r, size_t i) {
    Value got = r.ctx && r.ctx->response ? r.ctx->response->headers : Value::undef();
    Value own = i < sent->size() ? getp((*sent)[i], "headers") : Value::undef();
    return got.is_map() && own.is_map() && got.as_map() == own.as_map();
  };
  ASSERT_EQ((int)rec->calls.size(), 2, "the body was stored");
  ASSERT_TRUE(same(a, 0), "the cache handed on a copy it had read");
  ASSERT_TRUE(same(b, 1), "the cache handed on a copy it had read");
  ASSERT_EQ(f->bypass, 2, "expected 2 bypasses");
}

static void cache_refetchesAfterTtl() {
  if (!have({"cache"})) return;
  FhClock clock;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(1000)}, {"now", clock.nowFn()}}))});
  h->op(fhOp("load").setPath("/w"));
  clock.advance(1500);
  h->op(fhOp("load").setPath("/w"));
  ASSERT_EQ((int)rec->calls.size(), 2, "expected 2 calls after ttl expiry");
}

static void cache_evictsOldestPastMax() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}, {"max", Value(1)}}))});
  h->op(fhOp("load").setPath("/a"));
  h->op(fhOp("load").setPath("/b"));
  h->op(fhOp("load").setPath("/a"));
  ASSERT_EQ((int)rec->calls.size(), 3, "expected 3 calls");
}

static void cache_inactiveDoesNotWrap() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load").setPath("/x"));
  h->op(fhOp("load").setPath("/x"));
  ASSERT_EQ((int)rec->calls.size(), 2, "expected 2 calls");
}

// The reference vectors of the SipHash paper: key 00..0f, message 00..len-1.
static void cache_siphashMatchesTheReferenceVectors() {
  if (!have({"cache"})) return;
  const std::vector<std::pair<size_t, uint64_t>> vectors = {{0, 0x726fdb47dd0e0e31ULL}, {1, 0x74f839c593dc67fdULL}, {2, 0x0d6c8009d9a94f5aULL}, {3, 0x85676696d7fb7e2dULL}, {4, 0xcf2794e0277187b7ULL}, {5, 0x18765564cd99a68dULL}, {6, 0xcbc9466e58fee3ceULL}, {7, 0xab0200f58b01d137ULL}, {8, 0x93f5f5799a932462ULL}, {15, 0xa129ca6149be45e5ULL}, {16, 0x3f2acc7f57c29bdbULL}, {63, 0x958a324ceb064572ULL}};
  uint8_t key[16];
  for (int i = 0; i < 16; i++) key[i] = static_cast<uint8_t>(i);
  std::string msg;
  for (int i = 0; i < 64; i++) msg.push_back(static_cast<char>(i));
  for (const auto& v : vectors) {
    ASSERT_TRUE(CacheFeature::siphash24(key, msg.substr(0, v.first)) == v.second,
                "siphash reference vector " + std::to_string(v.first));
  }
}

static void cache_keysOnRequestHeaders() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}}))});
  h->op(fhOp("load").setPath("/w/1").setHeaders(fhMap({{"x-tenant", Value("tenant-a")}})));
  h->op(fhOp("load").setPath("/w/1").setHeaders(fhMap({{"X-Tenant", Value("tenant-b")}})));
  ASSERT_EQ((int)rec->calls.size(), 2, "a second tenant was served the first tenant's entry");
  h->op(fhOp("load").setPath("/w/1").setHeaders(fhMap({{"x-tenant", Value("tenant-b")}})));
  ASSERT_EQ((int)rec->calls.size(), 2, "the same headers did not share an entry");
  for (const char* last : {"b", "c", "c"}) {
    h->op(fhOp("load").setPath("/w/1").setHeaders(fhMap({{"x-tenant", vlist({Value("a"), Value(last)})}})));
  }
  ASSERT_EQ((int)rec->calls.size(), 4, "a list of tenants was not told from another");
}

static void cache_aHeaderWrittenAnewForEachCallStaysOutOfTheKey() {
  if (!have({"cache", "clienttrack", "telemetry"})) return;
  // Each writer, under names of its own as well, and a header of the caller's.
  std::vector<std::pair<FhFeature, std::string>> cases = {
      {FF(std::make_shared<ClienttrackFeature>(), fhMap({})), "X-Client-Id"},
      {FF(std::make_shared<ClienttrackFeature>(),
          fhMap({{"headers", fhMap({{"request", Value("X-Call")}})}})), "X-Request-Id"},
      {FF(std::make_shared<TelemetryFeature>(), fhMap({})), "X-Mine"},
      {FF(std::make_shared<TelemetryFeature>(),
          fhMap({{"headers", fhMap({{"trace", Value("X-A")}, {"span", Value("X-B")},
                                    {"parent", Value("X-C")}})}})), "traceparent"},
  };
  for (const auto& c : cases) {
    auto rec = std::make_shared<FhRecorder>();
    FetcherFn server = [rec](CtxPtr x, const std::string& u, const Value& fd) { return rec->fetch(x, u, fd); };
    auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}})), c.first});
    std::vector<int> sent;
    for (const char* mine : {"", "", "a", "b", "b"}) {
      Value headers = fhMap({});
      if (*mine) map_put(headers, c.second, Value(mine));
      h->op(fhOp("load").setPath("/w/1").setHeaders(headers));
      sent.push_back((int) rec->calls.size());
    }
    ASSERT_TRUE((std::vector<int>{1, 1, 2, 3, 3}) == sent, "requests sent beside " + c.second);
  }
}

static void cache_idempotencyKeysKeepTwoEqualWritesApart() {
  if (!have({"cache", "idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(),
                              fhMap({{"methods", vlist({Value("GET"), Value("POST")})}})),
                           FF(std::make_shared<IdempotencyFeature>(), Value::undef())});
  h->op(fhOp("create").setPath("/w"));
  h->op(fhOp("create").setPath("/w"));
  ASSERT_EQ((int)rec->calls.size(), 2, "the second write was served from the cache");
}

static void cache_aWriteDropsItsCollection() {
  if (!have({"cache"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<CacheFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"ttl", Value(10000)}}))});
  const char* paths[] = {"/w/1", "/w", "/w/1/part", "/other/1", "/w/2"};
  for (const char* p : paths) h->op(fhOp("load").setPath(p));
  h->op(fhOp("update").setMethod("PUT").setPath("/w/1"));
  for (const char* p : paths) h->op(fhOp("load").setPath(p));
  ASSERT_EQ((int)rec->calls.size(), 9, "expected the collection refetched and /other cached");
  ASSERT_EQ(f->hit, 2, "expected /other served from cache");
}

static void cache_cacheControlPreventsStoring() {
  if (!have({"cache"})) return;
  for (std::string control : {"no-store", "private", "No-Cache", "max-age=60, private"}) {
    auto rec = std::make_shared<FhRecorder>();
    rec->reply = [control](int, const Value&) {
      return fhResponse(200, fhMap({{"ok", Value(true)}}), fhMap({{"Cache-Control", Value(control)}}));
    };
    FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
    auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}}))});
    h->op(fhOp("load").setPath("/w"));
    h->op(fhOp("load").setPath("/w"));
    ASSERT_EQ((int)rec->calls.size(), 2, control + " was stored");
  }
}

static void cache_maxAgeCapsTheTtl() {
  if (!have({"cache"})) return;
  FhClock clock;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) {
    return fhResponse(200, fhMap({{"ok", Value(true)}}), fhMap({{"cache-control", Value("max-age=1")}}));
  };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}, {"now", clock.nowFn()}}))});
  h->op(fhOp("load").setPath("/w"));
  clock.advance(500);
  h->op(fhOp("load").setPath("/w"));
  ASSERT_EQ((int)rec->calls.size(), 1, "expected a hit inside max-age");
  clock.advance(600);
  h->op(fhOp("load").setPath("/w"));
  ASSERT_EQ((int)rec->calls.size(), 2, "expected max-age=1 to expire the entry before the ttl");
}

// ============================ idempotency ==============================

static void idempotency_addsKeyToMutatingOps() {
  if (!have({"idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<IdempotencyFeature>(), Value::undef())});
  h->op(fhOp("create").setPath("/w"));
  ASSERT_TRUE(!getp(rec->headers(0), "Idempotency-Key").is_undef(), "expected Idempotency-Key on create");
}

static void idempotency_addsKeyByHttpMethod() {
  if (!have({"idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<IdempotencyFeature>(), Value::undef())});
  h->op(fhOp("act").setMethod("PUT").setPath("/w"));
  ASSERT_TRUE(!getp(rec->headers(0), "Idempotency-Key").is_undef(), "expected Idempotency-Key on PUT");
}

static void idempotency_leavesReadsUntouched() {
  if (!have({"idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<IdempotencyFeature>(), Value::undef())});
  h->op(fhOp("load").setPath("/w/1"));
  ASSERT_TRUE(getp(rec->headers(0), "Idempotency-Key").is_undef(), "expected no key on load");
}

static void idempotency_preservesCallerKeyCustomHeader() {
  if (!have({"idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<IdempotencyFeature>(), fhMap({{"header", Value("X-Idem")}}))});
  h->op(fhOp("create").setPath("/w").setHeaders(fhMap({{"X-Idem", Value("caller-1")}})));
  ASSERT_EQ_VAL(getp(rec->headers(0), "X-Idem"), Value("caller-1"), "expected caller key preserved");
}

static void idempotency_injectedKeygen() {
  if (!have({"idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<IdempotencyFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"keygen", keygenFn("K1")}}))});
  h->op(fhOp("create").setPath("/w"));
  ASSERT_EQ_VAL(getp(rec->headers(0), "Idempotency-Key"), Value("K1"), "expected injected key");
  ASSERT_EQ(f->issued, 1, "expected 1 issued");
  ASSERT_EQ(f->last, std::string("K1"), "expected last K1");
}

static void idempotency_keysAndClientIdsDifferBetweenClients() {
  if (!have({"idempotency", "clienttrack"})) return;
  std::set<std::string> seen;
  for (int i = 0; i < 2; i++) {
    auto rec = std::make_shared<FhRecorder>();
    FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
    auto h = fhMake(server, {FF(std::make_shared<IdempotencyFeature>(), Value::undef()),
                             FF(std::make_shared<ClienttrackFeature>(), Value::undef())});
    h->op(fhOp("create").setPath("/w"));
    for (const char* name : {"Idempotency-Key", "X-Client-Id", "X-Request-Id"}) {
      Value id = getp(rec->headers(0), name);
      ASSERT_TRUE(id.is_string() && seen.insert(id.as_string()).second, std::string("sent before: ") + name);
    }
    ASSERT_EQ(getp(rec->headers(0), "Idempotency-Key").as_string().size(), (size_t) 24, "24 digits");
    ASSERT_EQ(getp(rec->headers(0), "X-Client-Id").as_string().size(), (size_t) 20, "a letter and 18 digits");
  }
}

static void idempotency_inactiveIsNoop() {
  if (!have({"idempotency"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<IdempotencyFeature>(), fhMap({{"active", Value(false)}}))});
  h->op(fhOp("create").setPath("/w"));
  ASSERT_TRUE(getp(rec->headers(0), "Idempotency-Key").is_undef(), "inactive must not add a key");
}

// ============================ rbac =====================================

static void rbac_deniesBeforeAnyCall() {
  if (!have({"rbac"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<RbacFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"rules", fhMap({{"widget.remove", Value("admin")}})}, {"permissions", vlist()}}))});
  FhOpResult res = h->op(fhOp("remove").setPath("/w/1"));
  ASSERT_EQ(fhErrCode(res.err), std::string("rbac_denied"), "expected rbac_denied");
  ASSERT_EQ((int)rec->calls.size(), 0, "expected no network calls");
  ASSERT_EQ(f->denied, 1, "expected 1 denial");
}

static void rbac_allowsHeldPermission() {
  if (!have({"rbac"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(), fhMap({{"rules", fhMap({{"widget.remove", Value("admin")}})}, {"permissions", vlist({Value("admin")})}}))});
  ASSERT_TRUE(h->op(fhOp("remove").setPath("/w/1")).ok, "expected allow");
}

static void rbac_opRuleAndWildcardGrant() {
  if (!have({"rbac"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(), fhMap({{"rules", fhMap({{"load", Value("read")}})}, {"permissions", vlist({Value("*")})}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected wildcard grant");
}

static void rbac_defaultAllowAndDenyTrue() {
  if (!have({"rbac"})) return;
  auto allow = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(), fhMap({{"permissions", vlist()}}))});
  ASSERT_TRUE(allow->op(fhOp("load")).ok, "expected default allow");
  auto deny = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(), fhMap({{"deny", Value(true)}, {"permissions", vlist()}}))});
  ASSERT_EQ(fhErrCode(deny->op(fhOp("load")).err), std::string("rbac_denied"), "expected default deny");
}

static void rbac_inactiveIsNoop() {
  if (!have({"rbac"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(), fhMap({{"active", Value(false)}, {"deny", Value(true)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "inactive rbac must not deny");
}

// ============================ metrics ==================================

static void metrics_countsOkAndErrPerOp() {
  if (!have({"metrics", "netsim"})) return;
  auto f = std::make_shared<MetricsFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failTimes", Value(1)}, {"failStatus", Value(500)}})),
      FF(f, Value::undef())});
  h->op(fhOp("load"));
  h->op(fhOp("load"));
  h->op(fhOp("list"));
  ASSERT_EQ(f->total.count, 3, "expected total 3");
  ASSERT_EQ(f->total.ok, 2, "expected 2 ok");
  ASSERT_EQ(f->total.err, 1, "expected 1 err");
  ASSERT_TRUE(f->ops.count("widget.load") > 0, "expected widget.load bucket");
  ASSERT_EQ(f->ops["widget.load"].count, 2, "expected widget.load count 2");
}

static void metrics_injectedClock() {
  if (!have({"metrics"})) return;
  FhClock clock;
  auto f = std::make_shared<MetricsFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"now", clock.nowFn()}}))});
  h->op(fhOp("load"));
  ASSERT_EQ(f->total.count, 1, "expected 1 recorded op");
  ASSERT_EQ(f->total.totalMs, (long long)0, "expected 0ms with frozen clock");
}

static void metrics_inactiveRecordsNothing() {
  if (!have({"metrics"})) return;
  auto f = std::make_shared<MetricsFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ(f->total.count, 0, "expected no records");
}

// ============================ sensitive names ==========================
// clean masks a value by the name of its field, and an operation or an actor
// is no field: a name holding a sensitive word reaches the sink in full.

static void sensitiveNames_metricsSinkGetsEachSuchOperation() {
  if (!have({"metrics"})) return;
  Value seen = vlist();
  auto f = std::make_shared<MetricsFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"sink", collectFn(seen)}}))});
  h->op(fhOp("list").setEntity("api_key_scope"));
  h->op(fhOp("load").setEntity("token"));
  ASSERT_EQ((int)seen.as_list()->size(), 2, "expected 2 sink calls");
  Value last = (*seen.as_list())[1];
  ASSERT_EQ_VAL(getp(getp(getp(last, "ops"), "api_key_scope.list"), "count"), Value(1),
                "expected api_key_scope.list count 1");
  ASSERT_EQ_VAL(getp(getp(getp(last, "ops"), "token.load"), "count"), Value(1),
                "expected token.load count 1");
  ASSERT_EQ_VAL(getp(getp(last, "total"), "count"), Value(2), "expected total count 2");
}

static void sensitiveNames_costSinkGetsEachSuchActorAndOperation() {
  if (!have({"cost"})) return;
  Value sunk = vlist();
  auto f = std::make_shared<CostFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"unit", Value(1)}, {"sink", collectFn(sunk)}}))});
  h->op(fhOp("list").setEntity("api_key_scope").setCtrl(fhMap({{"actor", Value("token-bot")}})));
  ASSERT_EQ((int)sunk.as_list()->size(), 1, "expected 1 sunk record");
  ASSERT_EQ_VAL(getp((*sunk.as_list())[0], "entity"), Value("api_key_scope"), "expected the entity");
  ASSERT_EQ_VAL(getp((*sunk.as_list())[0], "actor"), Value("token-bot"), "expected the actor");
  ASSERT_EQ(f->ops["api_key_scope.list"].calls, 1, "expected api_key_scope.list calls 1");
  ASSERT_EQ(f->ops["api_key_scope.list"].amount, 1.0, "expected api_key_scope.list amount 1");
  ASSERT_EQ(f->actors["token-bot"].calls, 1, "expected token-bot calls 1");
  ASSERT_EQ(f->actors["token-bot"].amount, 1.0, "expected token-bot amount 1");
}

// ============================ telemetry ================================

static void telemetry_opensSpansAndPropagatesHeaders() {
  if (!have({"telemetry"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  Value exported = vlist();
  auto f = std::make_shared<TelemetryFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"exporter", collectFn(exported)}}))});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "expected success");
  ASSERT_EQ((int)f->spans.as_list()->size(), 1, "expected 1 span");
  ASSERT_EQ((int)exported.as_list()->size(), 1, "expected 1 export");
  Value sent = rec->headers(0);
  ASSERT_EQ_VAL(getp((*f->spans.as_list())[0], "traceId"), getp(sent, "X-Trace-Id"), "expected propagated trace id");
  std::string tp = as_str(getp(sent, "traceparent"));
  ASSERT_TRUE(std::regex_search(tp, std::regex("^00-.+-.+-01$")), "expected W3C traceparent");
}

static void telemetry_recordsFailedSpan() {
  if (!have({"telemetry", "netsim"})) return;
  auto f = std::make_shared<TelemetryFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failTimes", Value(1)}, {"failStatus", Value(500)}})),
      FF(f, Value::undef())});
  h->op(fhOp("load"));
  ASSERT_EQ((int)f->spans.as_list()->size(), 1, "expected 1 span");
  ASSERT_EQ_VAL(getp((*f->spans.as_list())[0], "ok"), Value(false), "expected failed span");
}

static void telemetry_injectedIdgenAndClock() {
  if (!have({"telemetry"})) return;
  FhClock clock;
  auto f = std::make_shared<TelemetryFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"idgen", idgenFn("-X")}, {"now", clock.nowFn()}}))});
  h->op(fhOp("load"));
  ASSERT_EQ_VAL(getp((*f->spans.as_list())[0], "traceId"), Value("trace-X"), "expected injected trace id");
  ASSERT_EQ(as_long(getp((*f->spans.as_list())[0], "durationMs")), (long long)0, "expected 0ms span");
}

static void telemetry_keepsTheLastMaxSpans() {
  if (!have({"telemetry"})) return;
  for (const auto& c : MAX_CASES) {
    Value exported = vlist();
    auto f = std::make_shared<TelemetryFeature>();
    auto h = fhMake(nullptr, {FF(f, withMax(c, fhMap({{"exporter", collectFn(exported)}})))});
    for (int n = 1; n <= c.records; n++) h->op(fhOp("load").setEntity("w" + std::to_string(n)));
    ASSERT_EQ((int)exported.as_list()->size(), c.records, "every span is exported");
    ASSERT_EQ((int)f->spans.as_list()->size(), c.kept, "the spans kept");
    ASSERT_EQ(f->activeSpans, 0, "no span is open");
    if (0 < c.kept) ASSERT_EQ_VAL(oldest(f->spans, "name"), Value("w2.load"), "the oldest span went first");
  }
}

static void telemetry_inactiveRecordsNothing() {
  if (!have({"telemetry"})) return;
  auto f = std::make_shared<TelemetryFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ((int)f->spans.as_list()->size(), 0, "expected no spans");
}

// ============================ debug ====================================

static void debug_aMaxOfZeroOrBelowKeepsNothing() {
  if (!have({"debug"})) return;
  for (int max : {0, -1}) {
    Value seen = vlist();
    auto f = std::make_shared<DebugFeature>();
    auto h = fhMake(nullptr, {FF(f, fhMap({{"max", Value(max)}, {"onEntry", collectFn(seen)}}))});
    h->op(fhOp("load"));
    h->op(fhOp("list"));
    ASSERT_EQ((int)f->entries.as_list()->size(), 0, "entries kept at a max of " + std::to_string(max));
    ASSERT_EQ((int)seen.as_list()->size(), 2, "entries handed on at a max of " + std::to_string(max));
  }
}

static void debug_redactsAndHonoursOnEntryMax() {
  if (!have({"debug"})) return;
  Value seen = vlist();
  auto f = std::make_shared<DebugFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"max", Value(1)}, {"onEntry", collectFn(seen)}}))});
  h->op(fhOp("load").setHeaders(fhMap({{"authorization", Value("Bearer secret")}})));
  h->op(fhOp("list"));
  ASSERT_EQ((int)f->entries.as_list()->size(), 1, "expected ring buffer capped at 1");
  ASSERT_EQ((int)seen.as_list()->size(), 2, "expected onEntry for both ops");
  Value headers = getp((*seen.as_list())[0], "headers");
  ASSERT_EQ_VAL(getp(headers, "authorization"), Value("[redacted]"), "expected redacted authorization");
}

static void debug_capturesFailures() {
  if (!have({"debug", "netsim"})) return;
  auto f = std::make_shared<DebugFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failTimes", Value(1)}, {"failStatus", Value(500)}})),
      FF(f, Value::undef())});
  h->op(fhOp("load"));
  ASSERT_EQ((int)f->entries.as_list()->size(), 1, "expected 1 entry");
  ASSERT_EQ_VAL(getp((*f->entries.as_list())[0], "ok"), Value(false), "expected failed entry");
}

static void debug_injectedClockAndCustomRedact() {
  if (!have({"debug"})) return;
  FhClock clock;
  auto f = std::make_shared<DebugFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"now", clock.nowFn()}, {"redact", vlist({Value("x-secret")})}}))});
  h->op(fhOp("load").setHeaders(fhMap({{"x-secret", Value("hide")}, {"x-ok", Value("show")}})));
  Value headers = getp((*f->entries.as_list())[0], "headers");
  ASSERT_EQ_VAL(getp(headers, "x-secret"), Value("[redacted]"), "expected x-secret redacted");
  ASSERT_EQ_VAL(getp(headers, "x-ok"), Value("show"), "expected x-ok kept");
}

static void debug_inactiveRecordsNothing() {
  if (!have({"debug"})) return;
  auto f = std::make_shared<DebugFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ((int)f->entries.as_list()->size(), 0, "expected no entries");
}

static void debug_traceOffByDefaultAndOnRecordsContextSpecFetchdef() {
  if (!have({"debug"})) return;
  auto off = std::make_shared<DebugFeature>();
  fhMake(nullptr, {FF(off, Value::undef())})->op(fhOp("load"));
  ASSERT_TRUE(getp((*off->entries.as_list())[0], "trace").is_undef(), "expected no trace by default");

  auto f = std::make_shared<DebugFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"trace", Value(true)}}))});
  h->op(fhOp("create")
    .setReqdata(fhMap({{"name", Value("w1")}}))
    .setQuery(fhMap({{"q", Value("x")}}))
    .setBody(fhMap({{"name", Value("w1")}}))
    .setHeaders(fhMap({{"authorization", Value("Bearer secret")}, {"x-plain", Value("kept")}})));
  Value trace = getp((*f->entries.as_list())[0], "trace");
  Value context = getp(trace, "context");
  Value spec = getp(trace, "spec");
  Value fetchdef = getp(trace, "fetchdef");
  ASSERT_EQ_VAL(getp(context, "op"), Value("create"), "expected the context's operation");
  ASSERT_EQ_VAL(getp(context, "reqdata"), vlist({Value("name")}), "expected the reqdata key names");
  ASSERT_EQ_VAL(getp(spec, "method"), Value("POST"), "expected the spec's method");
  ASSERT_EQ_VAL(getp(getp(spec, "query"), "q"), Value("x"), "expected the spec's query");
  ASSERT_EQ_VAL(getp(getp(spec, "body"), "name"), Value("w1"), "expected the spec's body");
  ASSERT_EQ_VAL(getp(getp(spec, "headers"), "authorization"), Value("[redacted]"),
    "expected the spec's authorization redacted");
  ASSERT_EQ_VAL(getp(fetchdef, "method"), Value("POST"), "expected the fetch definition's method");
  Value url = getp(fetchdef, "url");
  ASSERT_TRUE(url.is_string() && url.as_string().find("q=x") != std::string::npos,
    "expected the fetch definition's url");
  ASSERT_EQ_VAL(getp(getp(fetchdef, "headers"), "x-plain"), Value("kept"),
    "expected the fetch definition's headers");
}

static void debug_traceKeepsTheBodySizeNeverASensitiveField() {
  if (!have({"debug"})) return;
  const std::string field = "CANARY-PW-j4k8m2n6p0";
  Value seen = vlist();
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<DebugFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"trace", Value(true)}, {"onEntry", collectFn(seen)}}))});
  Value data = fhMap({{"name", Value("w1")}, {"password", Value(field)}});
  h->op(fhOp("create").setReqdata(data).setBody(data));
  Value sent = getp(rec->fetchdef(0), "body");
  ASSERT_TRUE(sent.is_string() && sent.as_string().find(field) != std::string::npos,
    "expected the transport to be handed the field");
  if (!sent.is_string()) return;
  for (const Value& out : {f->entries, seen}) {
    std::string text = vs::jsonify(out, 0);
    ASSERT_TRUE(text.find("fetchdef") != std::string::npos && text.find(field) == std::string::npos,
      "the field left the trace: " + text);
  }
  Value fetchdef = getp(getp((*f->entries.as_list())[0], "trace"), "fetchdef");
  Value size = getp(fetchdef, "bodySize");
  ASSERT_TRUE(size.is_number() && size.as_int() == (int64_t)sent.as_string().size(),
    "expected the size of the body sent");
  ASSERT_TRUE(getp(fetchdef, "body").is_undef(), "expected no body in the fetch definition");
}

// ============================ action keys ==============================
// A custom action is `$action` in the request argument, and its keys name
// it, `<entity>.<op>:<action>` first.

static Value akAudio() { return fhMap({{"$action", Value("audio")}, {"id", Value("e1")}}); }
static Value akRecord() { return fhMap({{"id", Value("e1")}}); }
static FhOpSpec akLoad(const Value& reqmatch) {
  return fhOp("load").setEntity("episode").setReqmatch(reqmatch);
}
static Value akRules() {
  return fhMap({{"episode.load", Value("read")}, {"episode.load:audio", Value("audio")}});
}

static void actionKeys_rbacRecordGrantedActionRefused() {
  if (!have({"rbac"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<RbacFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"rules", akRules()}, {"permissions", vlist({Value("read")})}}))});
  ASSERT_TRUE(h->op(akLoad(akRecord())).ok, "expected the record ok");
  FhOpResult res = h->op(akLoad(akAudio()));
  ASSERT_EQ(fhErrCode(res.err), std::string("rbac_denied"), "expected the action denied");
  ASSERT_EQ((int)rec->calls.size(), 1, "expected one network call");
  ASSERT_EQ_VAL(getp(f->last, "action"), Value("audio"), "expected last.action audio");
  ASSERT_TRUE(res.err && std::string(res.err->msg).find("operation \"load:audio\"") != std::string::npos,
              "expected the message to name load:audio");
}

static void actionKeys_rbacActionGrantedRecordRefused() {
  if (!have({"rbac"})) return;
  auto f = std::make_shared<RbacFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"rules", akRules()}, {"permissions", vlist({Value("audio")})}}))});
  ASSERT_EQ(fhErrCode(h->op(akLoad(akRecord())).err), std::string("rbac_denied"), "expected the record denied");
  ASSERT_TRUE(getp(f->last, "action").is_undef(), "expected a plain call's last to have no action");
  ASSERT_TRUE(h->op(akLoad(akAudio())).ok, "expected the action ok");
}

static void actionKeys_rbacActionFallsBackToOperation() {
  if (!have({"rbac"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(),
      fhMap({{"rules", fhMap({{"episode.load", Value("read")}})}, {"permissions", vlist()}}))});
  ASSERT_EQ(fhErrCode(h->op(akLoad(akAudio())).err), std::string("rbac_denied"),
            "expected the operation's rule to apply");
}

static void actionKeys_rbacDataOpReadsReqdata() {
  if (!have({"rbac"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<RbacFeature>(),
      fhMap({{"rules", fhMap({{"episode.create:upload", Value("write")}})}, {"permissions", vlist()}}))});
  Value upload = fhMap({{"$action", Value("upload")}});
  ASSERT_EQ(fhErrCode(h->op(fhOp("create").setEntity("episode").setReqdata(upload)).err),
            std::string("rbac_denied"), "expected a data op to read reqdata");
  ASSERT_TRUE(h->op(fhOp("create").setEntity("episode").setReqmatch(upload)).ok,
              "expected a data op to ignore reqmatch");
}

static void actionKeys_metricsCountedApart() {
  if (!have({"metrics"})) return;
  auto f = std::make_shared<MetricsFeature>();
  auto h = fhMake(nullptr, {FF(f, Value::undef())});
  h->op(akLoad(akRecord()));
  h->op(akLoad(akAudio()));
  h->op(akLoad(akAudio()));
  ASSERT_EQ(f->total.count, 3, "expected total 3");
  ASSERT_EQ(f->ops["episode.load"].count, 1, "expected episode.load 1");
  ASSERT_EQ(f->ops["episode.load:audio"].count, 2, "expected episode.load:audio 2");
}

static void actionKeys_auditRecordNamesAction() {
  if (!have({"audit"})) return;
  auto f = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {FF(f, Value::undef())});
  h->op(akLoad(akRecord()));
  h->op(akLoad(akAudio()));
  Value r0 = (*f->records.as_list())[0];
  Value r1 = (*f->records.as_list())[1];
  ASSERT_TRUE(r0.is_map() && getp(r0, "action").is_undef(), "expected record 0 to have no action");
  ASSERT_EQ_VAL(getp(r0, "op"), Value("load"), "expected record 0 op load");
  ASSERT_EQ_VAL(getp(r1, "action"), Value("audio"), "expected record 1 action audio");
  ASSERT_EQ_VAL(getp(r1, "op"), Value("load"), "expected record 1 op load");
}

static void actionKeys_costPricedApart() {
  if (!have({"cost"})) return;
  Value sunk = vlist();
  auto f = std::make_shared<CostFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({
      {"rates", fhMap({{"episode.load", Value(1)}, {"episode.load:audio", Value(5)}})},
      {"sink", collectFn(sunk)}}))});
  h->op(akLoad(akRecord()));
  h->op(akLoad(akAudio()));
  ASSERT_EQ(f->total.amount, 6.0, "expected total 6");
  ASSERT_EQ(f->ops["episode.load"].calls, 1, "expected episode.load calls 1");
  ASSERT_EQ(f->ops["episode.load"].amount, 1.0, "expected episode.load amount 1");
  ASSERT_EQ(f->ops["episode.load:audio"].calls, 1, "expected episode.load:audio calls 1");
  ASSERT_EQ(f->ops["episode.load:audio"].amount, 5.0, "expected episode.load:audio amount 5");
  ASSERT_EQ((int)sunk.as_list()->size(), 2, "expected 2 sunk records");
  ASSERT_TRUE(getp((*sunk.as_list())[0], "action").is_undef(), "expected sink record 0 to have no action");
  ASSERT_EQ_VAL(getp((*sunk.as_list())[1], "action"), Value("audio"), "expected sink record 1 action audio");
  ASSERT_EQ_VAL(getp(f->last, "action"), Value("audio"), "expected last.action audio");
}

// An action that holds a registered secret (a value the client cleans) is cleaned
// wherever a consumer reads it, and still matched raw by a rule or a rate.
static const std::string AK_SECRET = "ak-secret-action-canary-5d1e";
static Value akSecretOpts() { return fhMap({{"clean", fhMap({{"values", vlist({Value(AK_SECRET)})}})}}); }
static Value akSecret() { return fhMap({{"$action", Value(AK_SECRET)}, {"id", Value("e1")}}); }

template <typename M>
static bool akKeysHoldSecret(const M& ops) {
  for (const auto& kv : ops) if (kv.first.find(AK_SECRET) != std::string::npos) return true;
  return false;
}
template <typename M>
static bool akKeysHavePrefix(const M& ops, const std::string& prefix) {
  for (const auto& kv : ops) if (0 == kv.first.rfind(prefix, 0)) return true;
  return false;
}

static void actionKeys_rbacRecordCleansTheAction() {
  if (!have({"rbac"})) return;
  auto f = std::make_shared<RbacFeature>();
  auto h = fhMakeOpts(akSecretOpts(), nullptr, {FF(f, fhMap({
      {"rules", fhMap({{"episode.load:" + AK_SECRET, Value("secret")}})}, {"permissions", vlist()}}))});
  ASSERT_EQ(fhErrCode(h->op(akLoad(akSecret())).err), std::string("rbac_denied"),
            "expected the raw rule to decide");
  Value got = getp(f->last, "action");
  ASSERT_TRUE(got.is_string() && !got.as_string().empty(), "expected last.action to be set");
  ASSERT_TRUE(got.is_string() && got.as_string().find(AK_SECRET) == std::string::npos,
              "expected last.action to be masked");
}

static void actionKeys_metricsBucketCleansTheAction() {
  if (!have({"metrics"})) return;
  auto f = std::make_shared<MetricsFeature>();
  auto h = fhMakeOpts(akSecretOpts(), nullptr, {FF(f, Value::undef())});
  h->op(akLoad(akSecret()));
  ASSERT_TRUE(akKeysHavePrefix(f->ops, "episode.load:"), "expected the call filed as an action");
  ASSERT_FALSE(akKeysHoldSecret(f->ops), "expected no bucket to name the secret");
}

static void actionKeys_costBucketCleansTheAction() {
  if (!have({"cost"})) return;
  auto f = std::make_shared<CostFeature>();
  auto h = fhMakeOpts(akSecretOpts(), nullptr, {FF(f, fhMap({
      {"rates", fhMap({{"episode.load:" + AK_SECRET, Value(7)}})}}))});
  h->op(akLoad(akSecret()));
  ASSERT_EQ(f->total.amount, 7.0, "expected the raw rate to decide");
  ASSERT_TRUE(akKeysHavePrefix(f->ops, "episode.load:"), "expected the call filed as an action");
  ASSERT_FALSE(akKeysHoldSecret(f->ops), "expected no bucket to name the secret");
}

// With `action` a sensitive key name, a plain action is masked where a
// consumer reads it, and the raw rule still decides.
static void actionKeys_sensitiveKeyMasksTheAction() {
  if (!have({"rbac", "metrics", "cost"})) return;
  Value opts = fhMap({{"clean", fhMap({{"keys", vlist({Value("action")})}})}});
  const std::string masked = "episode.load:[redacted]";

  auto rf = std::make_shared<RbacFeature>();
  auto rh = fhMakeOpts(opts, nullptr, {FF(rf, fhMap({
      {"rules", fhMap({{"episode.load:audio", Value("audio")}})},
      {"permissions", vlist({Value("audio")})}}))});
  ASSERT_TRUE(rh->op(akLoad(akAudio())).ok, "expected the raw rule to admit");
  ASSERT_EQ_VAL(getp(rf->last, "action"), Value("[redacted]"), "expected last.action to be the mask");

  auto mf = std::make_shared<MetricsFeature>();
  auto mh = fhMakeOpts(opts, nullptr, {FF(mf, Value::undef())});
  mh->op(akLoad(akAudio()));
  ASSERT_EQ(mf->ops[masked].count, 1, "expected metrics to file under the mask");

  auto cf = std::make_shared<CostFeature>();
  auto ch = fhMakeOpts(opts, nullptr, {FF(cf, fhMap({{"rates", fhMap({{"episode.load:audio", Value(5)}})}}))});
  ch->op(akLoad(akAudio()));
  ASSERT_EQ(cf->ops[masked].calls, 1, "expected cost to file under the mask");
  ASSERT_EQ(cf->ops[masked].amount, 5.0, "expected the raw rate to decide");
}

static void actionKeys_costActionFallsBackToOperationRate() {
  if (!have({"cost"})) return;
  auto f = std::make_shared<CostFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"rates", fhMap({{"episode.load", Value(2)}, {"*", Value(9)}})}}))});
  h->op(akLoad(akAudio()));
  ASSERT_EQ(f->ops["episode.load:audio"].calls, 1, "expected episode.load:audio calls 1");
  ASSERT_EQ(f->ops["episode.load:audio"].amount, 2.0, "expected episode.load:audio amount 2");
}

// ============================ audit ====================================

static void audit_aMaxOfZeroOrBelowKeepsNothing() {
  if (!have({"audit"})) return;
  for (int max : {0, -1}) {
    Value sunk = vlist();
    auto f = std::make_shared<AuditFeature>();
    auto h = fhMake(nullptr, {FF(f, fhMap({{"max", Value(max)}, {"sink", collectFn(sunk)}}))});
    h->op(fhOp("load"));
    h->op(fhOp("list"));
    ASSERT_EQ((int)f->records.as_list()->size(), 0, "records kept at a max of " + std::to_string(max));
    ASSERT_EQ((int)sunk.as_list()->size(), 2, "records handed on at a max of " + std::to_string(max));
  }
}

static void audit_oneRecordPerOpSinkActor() {
  if (!have({"audit", "netsim"})) return;
  Value sunk = vlist();
  auto f = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failTimes", Value(1)}, {"failStatus", Value(500)}})),
      FF(f, fhMap({{"actor", Value("svc")}, {"max", Value(5)}, {"sink", collectFn(sunk)}}))});
  h->op(fhOp("remove").setPath("/w/1"));
  h->op(fhOp("load").setCtrl(fhMap({{"actor", Value("per-call")}})));
  ASSERT_EQ((int)f->records.as_list()->size(), 2, "expected 2 records");
  ASSERT_EQ_VAL(getp((*f->records.as_list())[0], "outcome"), Value("error"), "expected error outcome");
  ASSERT_EQ_VAL(getp((*f->records.as_list())[0], "actor"), Value("svc"), "expected svc actor");
  ASSERT_EQ_VAL(getp((*f->records.as_list())[1], "actor"), Value("per-call"), "expected per-call actor");
  ASSERT_EQ((int)sunk.as_list()->size(), 2, "expected 2 sunk records");
}

static void audit_defaultActorAnonymous() {
  if (!have({"audit"})) return;
  auto f = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {FF(f, Value::undef())});
  h->op(fhOp("load"));
  ASSERT_EQ_VAL(getp((*f->records.as_list())[0], "actor"), Value("anonymous"), "expected anonymous actor");
}

static void audit_injectedClock() {
  if (!have({"audit"})) return;
  auto f = std::make_shared<AuditFeature>();
  vs::Injector nowfn = [](vs::Injection&, const Value&, const std::string&, const Value&) { return Value((long long)42); };
  auto h = fhMake(nullptr, {FF(f, fhMap({{"now", Value(nowfn)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ(as_long(getp((*f->records.as_list())[0], "ts")), (long long)42, "expected ts 42");
}

static void audit_inactiveRecordsNothing() {
  if (!have({"audit"})) return;
  auto f = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load"));
  ASSERT_EQ((int)f->records.as_list()->size(), 0, "expected no records");
}

static void audit_perCallMarkerEndsWithTheCall() {
  if (!have({"audit", "netsim"})) return;
  auto f = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {
      FF(std::make_shared<NetsimFeature>(), fhMap({{"failEvery", Value(2)}, {"failStatus", Value(500)}})),
      FF(f, Value::undef())});
  std::vector<std::weak_ptr<Context>> held;
  for (int i = 0; i < 20; i++) {
    auto res = h->op(fhOp("load").setPath("/w/" + std::to_string(i)));
    ASSERT_TRUE(nullptr != res.ctx, "expected the call's context");
    if (nullptr == res.ctx) return;
    ASSERT_TRUE(res.ctx->out.extra.count("audit_seen") == 1, "expected the marker on the call's context");
    held.push_back(res.ctx);
  }
  ASSERT_EQ((int)f->records.as_list()->size(), 20, "expected one record per call");
  int alive = 0;
  for (auto& w : held) if (!w.expired()) alive++;
  ASSERT_EQ(alive, 0, "expected no context kept alive past its call");
}

// ============================ one call, one id =========================

static void telemetryDebugAudit_carryOneCallsContextId() {
  if (!have({"telemetry", "debug", "audit"})) return;
  auto tf = std::make_shared<TelemetryFeature>();
  auto df = std::make_shared<DebugFeature>();
  auto af = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {FF(tf, Value::undef()), FF(df, Value::undef()), FF(af, Value::undef())});
  h->op(fhOp("load"));
  h->op(fhOp("list"));
  auto ids = [](const Value& recs) {
    Value out = vlist();
    for (const auto& rec : *recs.as_list()) out.as_list()->push_back(getp(rec, "correlationId"));
    return out;
  };
  Value calls = ids(af->records);
  ASSERT_EQ((int)calls.as_list()->size(), 2, "expected 2 audit records");
  for (const auto& id : *calls.as_list()) {
    ASSERT_TRUE(id.is_string() && !id.as_string().empty(),
                "expected a non-empty string id, got " + sdktest::vstr(calls));
  }
  ASSERT_TRUE(vs::getelem(calls, Value(int64_t(0))) != vs::getelem(calls, Value(int64_t(1))),
              "expected one id per call");
  ASSERT_EQ_VAL(ids(tf->spans), calls, "expected the spans' ids");
  ASSERT_EQ_VAL(ids(df->entries), calls, "expected the debug entries' ids");
}

// ============================ clienttrack ==============================

static void clienttrack_stableClientIdUniqueRequestIdsUa() {
  if (!have({"clienttrack"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<ClienttrackFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"clientName", Value("Acme")}, {"clientVersion", Value("2.0.0")}}))});
  h->op(fhOp("load"));
  h->op(fhOp("load"));
  Value h0 = rec->headers(0);
  Value h1 = rec->headers(1);
  ASSERT_EQ_VAL(getp(h0, "User-Agent"), Value("Acme/2.0.0"), "expected Acme/2.0.0 UA");
  ASSERT_EQ_VAL(getp(h0, "X-Client-Id"), getp(h1, "X-Client-Id"), "expected stable client id");
  ASSERT_TRUE(getp(h0, "X-Request-Id") != getp(h1, "X-Request-Id"), "expected fresh request ids");
  ASSERT_EQ(f->requests, 2, "expected 2 tracked requests");
}

static void clienttrack_doesNotClobberCallerUa() {
  if (!have({"clienttrack"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ClienttrackFeature>(), Value::undef())});
  h->op(fhOp("load").setHeaders(fhMap({{"User-Agent", Value("mine")}})));
  ASSERT_EQ_VAL(getp(rec->headers(0), "User-Agent"), Value("mine"), "expected caller UA preserved");
}

static void clienttrack_injectedIdgenFixedSession() {
  if (!have({"clienttrack"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ClienttrackFeature>(), fhMap({{"sessionId", Value("S1")}, {"idgen", idgenFn("-1")}}))});
  h->op(fhOp("load"));
  ASSERT_EQ_VAL(getp(rec->headers(0), "X-Client-Id"), Value("S1"), "expected fixed session");
  ASSERT_EQ_VAL(getp(rec->headers(0), "X-Request-Id"), Value("request-1"), "expected injected request id");
}

static void clienttrack_inactiveStampsNothing() {
  if (!have({"clienttrack"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ClienttrackFeature>(), fhMap({{"active", Value(false)}}))});
  h->op(fhOp("load"));
  ASSERT_TRUE(getp(rec->headers(0), "X-Client-Id").is_undef(), "inactive must not stamp headers");
}

// ============================ paging ===================================

// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. One with `answers` gets them in
// turn, and its record is that of the last one.
static const char* PAGING_CASES = R"json(
[
  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": ""}},
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a more flag that wins over a cursor",
    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
  {"name": "a total", "page": {"total": "body.meta.count"},
    "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
  {"name": "a route that takes a cursor", "query": ["cursor"],
    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
  {"name": "a blank cursor",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a blank header",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    "urls": ["/w", "/w?page=2"],
    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
  {"name": "a cursor of 0", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a next page of 0",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "0"}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a next page of false",
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "more pages by their number", "query": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
      {"res": {"has_more": false}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "more pages by their number in the body", "fields": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "more pages and nothing to ask with",
    "answers": [{"res": {"has_more": true}}],
    "urls": ["/w"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    "answers": [{"res": {"next": "/w?page=1"}}],
    "urls": ["/w?limit=5&page=1"],
    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
  {"name": "the page number just asked for", "query": ["page"],
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
  {"name": "a cursor that comes back",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
  {"name": "a scroll until a page is empty", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
      {"res": [2], "headers": {"x-cursor": "s1"}},
      {"res": [], "headers": {"x-cursor": "s1"}}],
    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "an empty page with a new cursor", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": "c2"}},
      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
  {"name": "a cursor beside an empty next cursor",
    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link to another origin",
    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    "urls": ["/w"],
    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
      "hasMore": false, "unreachable": true}},
  {"name": "a URL for the next page",
    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a path for the next page",
    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number where a next is a link", "options": {"next": "url"},
    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a next that is a page number", "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link inside a next",
    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
      {"res": {"next": {"page": 4}}}],
    "urls": ["/w", "/w?after=2", "/w?after=3"],
    "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a next that is a flag", "query": ["page"],
    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    "answers": [{"res": {"meta": {"after": true}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    "body": {"about": "x"},
    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
      {"res": {"next_cursor": {}}}],
    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
  {"name": "a page count", "query": ["page"],
    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size of 0", "query": ["page"],
    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next link whose URL holds a comma", "query": ["page"],
    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next page given as an object", "query": ["page"],
    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a link that is not next", "query": ["page"],
    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside an empty header", "query": ["page"],
    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a next of null", "query": ["page"],
    "answers": [{"res": {"totalPages": 3, "next": null}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count on a route that takes no page",
    "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a cursor under the name the model records", "query": ["marker"],
    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
]
)json";

// A point as the generated config writes it.
static Value pagingPoint(const Value& c) {
  Value names = getp(c, "vars");
  if (names.is_list()) {
    Value vars = vlist();
    for (const auto& name : *names.as_list()) vars.as_list()->push_back(fhMap({{"name", name}}));
    Value places = fhMap({{"connpath", Value("data.w")}, {"cursor", Value("pageInfo.endCursor")},
      {"more", Value("pageInfo.hasNextPage")}});
    return fhMap({{"kind", Value("graphql")}, {"method", Value("POST")},
      {"graphql", fhMap({{"vars", vars}, {"page", places}})}});
  }
  Value transform = fhMap({{"res", Value("`body.items`")}});
  Value page = getp(c, "page");
  if (page.is_map()) {
    Value parts = vmap();
    for (const auto& kv : *page.as_map()) {
      const Value& held = kv.second;
      map_put(parts, kv.first, held.is_string() ? Value("`" + held.as_string() + "`") : held);
    }
    map_put(transform, "page", parts);
  }
  Value query = vlist();
  for (const auto& kv : Struct::items(getp(c, "query"))) {
    query.as_list()->push_back(fhMap({
      {"name", pair_val(kv)}, {"orig", pair_val(kv)}, {"kind", Value("query")}}));
  }
  Value point = fhMap({{"kind", Value("http")}, {"method", Value("GET")},
    {"args", fhMap({{"query", query}})}, {"transform", transform}});
  Value fields = getp(c, "fields");
  if (fields.is_list()) {
    map_put(point, "method", Value("POST"));
    map_put(point, "fields", fields);
  }
  return point;
}

static Value numbered() { return pagingPoint(fhMap({{"query", vlist({Value("page")})}})); }

static void paging_followsWhatTheConfigSays() {
  if (!have({"paging"})) return;
  Value cases = vs::parse_json(PAGING_CASES);
  for (const auto& c : *cases.as_list()) {
    std::string name = as_str(getp(c, "name"));
    auto rec = std::make_shared<FhRecorder>();
    Value answers = getp(c, "answers").is_list() ? getp(c, "answers") : vlist({c});
    const int pages = static_cast<int>(answers.as_list()->size());
    rec->reply = [answers, pages](int n, const Value&) {
      Value answer = (*answers.as_list())[static_cast<size_t>(std::min(n, pages) - 1)];
      return fhResponse(200, getp(answer, "res"), getp(answer, "headers"));
    };
    FetcherFn server = [rec](CtxPtr x, const std::string& u, const Value& fd) { return rec->fetch(x, u, fd); };
    auto h = fhMake(server, {FF(std::make_shared<PagingFeature>(), getp(c, "options"))});
    Value paging = vmap();
    int n = 0;
    for (const auto& url : *getp(c, "urls").as_list()) {
      Value point = pagingPoint(c);
      h->op(fhOp("list").setMethod(as_str(getp(point, "method"))).setPath("/w").setPoint(point)
        .setBody(Struct::clone(getp(c, "body"))).setCtrl(fhMap({{"paging", paging}})));
      ASSERT_EQ_VAL(Value(rec->url(n)), Value("http://api.test" + url.as_string()), name);
      Value bodies = getp(c, "bodies");
      if (bodies.is_list()) {
        Value sent = vs::parse_json(as_str(getp(rec->fetchdef(n), "body")));
        ASSERT_EQ_VAL(sent, Struct::getelem(bodies, n), name);
      }
      if (n + 1 < pages) ASSERT_EQ_VAL(getp(paging, "hasMore"), Value(true), name);
      if (n + 1 == pages) {
        for (const auto& kv : *getp(c, "paging").as_map()) {
          Value got = getp(paging, kv.first);
          if (kv.second.is_null()) ASSERT_TRUE(is_nullish(got), name + ": " + kv.first);
          else ASSERT_EQ_VAL(got, kv.second, name + ": " + kv.first);
        }
      }
      n++;
    }
  }
  std::printf("ran %s\n", __func__);
}

static void paging_stampsPageLimitAndReadsHeaders() {
  if (!have({"paging"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) {
    return fhResponse(200, fhMap({{"items", vlist({Value(1), Value(2)})}}),
                      fhMap({{"x-next-page", Value("2")}, {"x-total-count", Value("5")}, {"link", Value("</w?page=2>; rel=\"next\"")}}));
  };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<PagingFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"limit", Value(2)}}))});
  FhOpResult res = h->op(fhOp("list").setPath("/w").setPoint(numbered()));
  ASSERT_TRUE(rec->url(0).find("page=1") != std::string::npos, "expected page=1 stamped");
  ASSERT_TRUE(rec->url(0).find("limit=2") != std::string::npos, "expected limit=2 stamped");
  Value paging = res.result->paging;
  ASSERT_EQ(as_int(getp(paging, "nextPage")), 2, "expected nextPage 2");
  ASSERT_EQ(as_int(getp(paging, "totalCount")), 5, "expected totalCount 5");
  ASSERT_EQ_VAL(getp(paging, "next"), Value("/w?page=2"), "expected link next");
}

static void paging_bodyCursorAndExplicitCursor() {
  if (!have({"paging"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(200, fhMap({{"nextCursor", Value("abc")}, {"hasMore", Value(true)}}), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<PagingFeature>(), Value::undef())});
  FhOpResult res = h->op(fhOp("list").setPath("/w").setCtrl(fhMap({{"paging", fhMap({{"cursor", Value("xyz")}})}})));
  ASSERT_TRUE(rec->url(0).find("cursor=xyz") != std::string::npos, "expected cursor=xyz stamped");
  ASSERT_EQ_VAL(getp(res.result->paging, "cursor"), Value("abc"), "expected body cursor");
  ASSERT_EQ_VAL(getp(res.result->paging, "hasMore"), Value(true), "expected hasMore");
}

// The documented hasMore loop, one request per page, of an operation that takes
// a page number and declares the servers of the point given.
static std::vector<std::string> pagingWalk(std::function<Value(int)> reply, Value& paging,
                                           Value options = Value::undef(),
                                           Value point = Value::undef()) {
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [reply](int n, const Value&) { return reply(n); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<PagingFeature>(), options)});
  paging = vmap();
  Value ctrl = fhMap({{"paging", paging}});
  const Value asked = numbered();
  if (!is_nullish(point)) map_put(asked, "servers", getp(point, "servers"));
  h->op(fhOp("list").setPath("/w").setPoint(asked).setCtrl(ctrl));
  while (getp(paging, "hasMore").is_bool() && getp(paging, "hasMore").as_bool() && rec->calls.size() < 4) {
    h->op(fhOp("list").setPath("/w").setPoint(asked).setCtrl(ctrl));
  }
  std::vector<std::string> urls;
  for (size_t i = 0; i < rec->calls.size(); i++) urls.push_back(rec->url((int)i));
  return urls;
}

static void checkWalk(const std::vector<std::string>& urls, const Value& paging,
                      const std::vector<std::string>& want, const char* where) {
  sdktest::expect_true(urls == want, where, "requests sent: " + (urls.empty() ? std::string() : urls.back()));
  sdktest::expect_eq_val(getp(paging, "hasMore"), Value(false), where, "expected hasMore false");
  std::printf("ran %s\n", where);
}

static void paging_bodyNextIsSentAsTheCursor() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int n) {
    Value next = n == 1 ? Value("c3") : n == 2 ? Value("c6") : Value(nullptr);
    return fhResponse(200, fhMap({{"next", next}}), Value::undef());
  }, paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1", "http://api.test/w?cursor=c3",
    "http://api.test/w?cursor=c6"}, __func__);
}

static void paging_bodyNextUrlIsTheNextRequest() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int n) {
    Value next = n == 1 ? Value("http://api.test/v2/w?cursor=c%2F3&limit=3")
      : n == 2 ? Value("/v2/w?cursor=c6") : Value(nullptr);
    return fhResponse(200, fhMap({{"next", next}}), Value::undef());
  }, paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1", "http://api.test/v2/w?cursor=c%2F3&limit=3",
    "http://api.test/v2/w?cursor=c6"}, __func__);
}

static void paging_linkNextUrlIsTheNextRequest() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int n) {
    Value headers = n == 1 ? fhMap({{"link", Value("<http://api.test/w?after=b3>; rel=\"next\"")}})
      : n == 2 ? fhMap({{"link", Value("</w?after=b6>; rel=\"next\"")}}) : Value::undef();
    return fhResponse(200, vlist(), headers);
  }, paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1", "http://api.test/w?after=b3",
    "http://api.test/w?after=b6"}, __func__);
}

static void paging_queryOnlyLinkKeepsThePath() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int n) {
    Value headers = n == 1 ? fhMap({{"link", Value("</v1/items?page=2>; rel=\"next\"")}})
      : n == 2 ? fhMap({{"link", Value("<?page=3>; rel=\"next\"")}}) : Value::undef();
    return fhResponse(200, vlist(), headers);
  }, paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1", "http://api.test/v1/items?page=2",
    "http://api.test/v1/items?page=3"}, __func__);
}

static void paging_pathRelativeLinkResolvesAgainstTheRequest() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int n) {
    Value headers = n == 1 ? fhMap({{"link", Value("</v1/items?page=2>; rel=\"next\"")}})
      : n == 2 ? fhMap({{"link", Value("<more?page=3>; rel=\"next\"")}}) : Value::undef();
    return fhResponse(200, vlist(), headers);
  }, paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1", "http://api.test/v1/items?page=2",
    "http://api.test/v1/more?page=3"}, __func__);
}

static void paging_foreignLinkEndsTheWalk() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int) {
    return fhResponse(200, vlist(), fhMap({{"link", Value("<https://elsewhere.test/w?after=b3>; rel=\"next\"")}}));
  }, paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1"}, __func__);
  ASSERT_EQ_VAL(getp(paging, "foreign"), Value("https://elsewhere.test/w?after=b3"), "expected the foreign link");
}

// A page that links to each of these in turn, then to nothing.
static std::function<Value(int)> linking(const std::vector<std::string>& links) {
  return [links](int n) {
    const size_t at = static_cast<size_t>(n - 1);
    return fhResponse(200, vlist(), links.size() <= at ? Value::undef()
      : fhMap({{"link", Value("<" + links[at] + ">; rel=\"next\"")}}));
  };
}

static void paging_aLinkToAServerTheOperationDeclaresIsFollowedThere() {
  if (!have({"paging"})) return;
  const std::string next = "https://files.api.test/v1/w?after=b3";
  Value paging;
  auto urls = pagingWalk(linking({next}), paging, Value::undef(), declaring("https://files.api.test/v1"));
  checkWalk(urls, paging, {"http://api.test/w?page=1", next}, __func__);
  ASSERT_TRUE(is_nullish(getp(paging, "foreign")), "expected no foreign link");
  urls = pagingWalk(linking({next}), paging);
  checkWalk(urls, paging, {"http://api.test/w?page=1"}, __func__);
  ASSERT_EQ_VAL(getp(paging, "foreign"), Value(next), "expected the foreign link");
}

static void paging_onePathOnTwoOfTheServersIsTwoRequests() {
  if (!have({"paging"})) return;
  const std::string again = "https://files.api.test/w?page=1";
  Value paging;
  auto urls = pagingWalk(linking({again, again, again}), paging, Value::undef(),
                         declaring("https://files.api.test"));
  checkWalk(urls, paging, {"http://api.test/w?page=1", again}, __func__);
  ASSERT_EQ_VAL(getp(paging, "unreachable"), Value(true), "expected unreachable");
}

static void paging_aPathInALinkFromADeclaredServerItFollowedStaysOnThatServer() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk(linking({"https://files.api.test/v1/w?after=b3", "/v1/w?after=c4"}), paging,
                         Value::undef(), declaring("https://files.api.test/v1"));
  checkWalk(urls, paging, {"http://api.test/w?page=1", "https://files.api.test/v1/w?after=b3",
    "https://files.api.test/v1/w?after=c4"}, __func__);
}

static void paging_cursorModeSendsASlashCursor() {
  if (!have({"paging"})) return;
  Value paging;
  auto urls = pagingWalk([](int n) {
    return fhResponse(200, fhMap({{"next", n == 1 ? Value("/c3") : Value(nullptr)}}), Value::undef());
  }, paging, fhMap({{"next", Value("cursor")}}));
  checkWalk(urls, paging, {"http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3"}, __func__);
}

static void paging_nonListNotPaged() {
  if (!have({"paging"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<PagingFeature>(), Value::undef())});
  h->op(fhOp("load").setPath("/w/1").setPoint(numbered()));
  ASSERT_TRUE(rec->url(0).find("page=") == std::string::npos, "expected no page param");
}

static void paging_inactiveStampsNothing() {
  if (!have({"paging"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<PagingFeature>(), fhMap({{"active", Value(false)}}))});
  h->op(fhOp("list").setPath("/w").setPoint(numbered()));
  ASSERT_TRUE(rec->url(0).find("page=") == std::string::npos, "inactive paging must not stamp");
}

// ============================ streaming =================================

static void streaming_streamsListItems() {
  if (!have({"streaming"})) return;
  FhClock clock;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(200, vlist({Value("a"), Value("b"), Value("c")}), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<StreamingFeature>(), fhMap({{"chunkDelay", Value(5)}, {"sleep", clock.sleepFn()}}))});
  FhOpResult res = h->op(fhOp("list").setPath("/w"));
  ASSERT_TRUE(res.result->streaming, "expected streaming result");
  Value seen = vlist();
  for (const auto& v : res.result->stream()) seen.as_list()->push_back(v);
  ASSERT_EQ_VAL(seen, vlist({Value("a"), Value("b"), Value("c")}), "expected streamed items");
  ASSERT_EQ(clock.t, (long long)15, "expected 15ms paced delay");
}

static void streaming_batchesWithChunkSize() {
  if (!have({"streaming"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(200, vlist({Value(1), Value(2), Value(3), Value(4), Value(5)}), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<StreamingFeature>(), fhMap({{"chunkSize", Value(2)}}))});
  FhOpResult res = h->op(fhOp("list").setPath("/w"));
  Value batches = vlist();
  for (const auto& v : res.result->stream()) batches.as_list()->push_back(v);
  Value expected = vlist({vlist({Value(1), Value(2)}), vlist({Value(3), Value(4)}), vlist({Value(5)})});
  ASSERT_EQ_VAL(batches, expected, "expected chunked batches");
}

static void streaming_failedResultIsNotStreamed() {
  if (!have({"streaming"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(503, vlist(), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<StreamingFeature>();
  auto h = fhMake(server, {FF(f, Value::undef())});
  FhOpResult res = h->op(fhOp("list").setPath("/w"));
  ASSERT_FALSE(res.result->streaming || (bool)res.result->stream, "a failed result must keep no stream");
  ASSERT_EQ(f->opened, 0, "expected no opened streams");
  std::printf("ran %s\n", __func__);
}

static void streaming_emptyListStreamsNothing() {
  if (!have({"streaming"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(200, vlist(), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<StreamingFeature>(), Value::undef())});
  FhOpResult res = h->op(fhOp("list").setPath("/w"));
  ASSERT_TRUE((bool)res.result->stream, "an empty list still streams");
  if (res.result->stream) ASSERT_TRUE(res.result->stream().empty(), "an empty list streams nothing");
  std::printf("ran %s\n", __func__);
}

static void streaming_nonListNotStreamed() {
  if (!have({"streaming"})) return;
  auto h = fhMake(nullptr, {FF(std::make_shared<StreamingFeature>(), Value::undef())});
  FhOpResult res = h->op(fhOp("load"));
  ASSERT_FALSE(res.result->streaming, "expected no stream on a non-list op");
  ASSERT_FALSE((bool)res.result->stream, "expected no stream fn on a non-list op");
}

static void streaming_inactiveIsNoop() {
  if (!have({"streaming"})) return;
  auto f = std::make_shared<StreamingFeature>();
  auto h = fhMake(nullptr, {FF(f, fhMap({{"active", Value(false)}}))});
  FhOpResult res = h->op(fhOp("list").setPath("/w"));
  ASSERT_FALSE(res.result->streaming, "inactive streaming must not attach");
  ASSERT_EQ(f->opened, 0, "expected no opened streams");
}

static void streaming_aResultLetGoIsFreed() {
  if (!have({"streaming"})) return;
  auto rec = std::make_shared<FhRecorder>();
  rec->reply = [](int, const Value&) { return fhResponse(200, vlist({Value(1), Value(2)}), Value::undef()); };
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<StreamingFeature>(), Value::undef())});
  std::weak_ptr<Result> kept;
  {
    FhOpResult res = h->op(fhOp("list").setPath("/w"));
    ASSERT_TRUE(res.result->streaming, "expected a streamed result");
    kept = res.result;
  }
  ASSERT_TRUE(kept.expired(), "a result the caller lets go must be freed");
}

// ============================ proxy ====================================

static void proxy_routesThroughProxy() {
  if (!have({"proxy"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto f = std::make_shared<ProxyFeature>();
  auto h = fhMake(server, {FF(f, fhMap({{"url", Value("http://proxy:8080")}}))});
  h->op(fhOp("load"));
  ASSERT_EQ_VAL(getp(rec->fetchdef(0), "proxy"), Value("http://proxy:8080"), "expected proxy annotation");
  ASSERT_EQ(f->routed, 1, "expected 1 routed call");
}

static void proxy_bypassesNoProxyHosts() {
  if (!have({"proxy"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ProxyFeature>(), fhMap({{"url", Value("http://proxy:8080")}, {"noProxy", vlist({Value("api.test")})}}))});
  h->op(fhOp("load"));
  ASSERT_TRUE(getp(rec->fetchdef(0), "proxy").is_undef(), "expected noProxy bypass");
}

// MinGW declares neither setenv nor unsetenv.
static void proxyEnv(const char* key, const char* val) {
#ifdef _WIN32
  _putenv_s(key, val);
#else
  if (*val) setenv(key, val, 1); else unsetenv(key);
#endif
}

static void proxy_fromEnvFillsAnEmptyOption() {
  if (!have({"proxy"})) return;
  proxyEnv("HTTPS_PROXY", "http://env-proxy:8080");
  proxyEnv("NO_PROXY", "api.test");
  auto route = [](const Value& noProxy) {
    auto rec = std::make_shared<FhRecorder>();
    FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
    auto h = fhMake(server, {FF(std::make_shared<ProxyFeature>(),
        fhMap({{"fromEnv", Value(true)}, {"url", Value("")}, {"noProxy", noProxy}}))});
    h->op(fhOp("load"));
    return getp(rec->fetchdef(0), "proxy");
  };
  Value empty = route(vlist());
  Value listed = route(vlist({Value("other.test")}));
  proxyEnv("HTTPS_PROXY", "");
  proxyEnv("NO_PROXY", "");
  ASSERT_TRUE(empty.is_undef(), "an empty noProxy reads NO_PROXY");
  ASSERT_EQ_VAL(listed, Value("http://env-proxy:8080"), "an empty url reads HTTPS_PROXY");
}

static void proxy_anEmptyUrlIsNoUrl() {
  if (!have({"proxy"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ProxyFeature>(), fhMap({{"url", Value("")}, {"noProxy", vlist()}}))});
  h->op(fhOp("load"));
  ASSERT_TRUE(getp(rec->fetchdef(0), "proxy").is_undef(), "an empty url must not route");
}

static void proxy_noUrlIsNoop() {
  if (!have({"proxy"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ProxyFeature>(), Value::undef())});
  h->op(fhOp("load"));
  ASSERT_TRUE(getp(rec->fetchdef(0), "proxy").is_undef(), "expected no proxy annotation");
}

static void proxy_inactiveDoesNotWrap() {
  if (!have({"proxy"})) return;
  auto rec = std::make_shared<FhRecorder>();
  FetcherFn server = [rec](CtxPtr c, const std::string& u, const Value& fd) { return rec->fetch(c, u, fd); };
  auto h = fhMake(server, {FF(std::make_shared<ProxyFeature>(), fhMap({{"active", Value(false)}, {"url", Value("http://proxy:8080")}}))});
  h->op(fhOp("load"));
  ASSERT_TRUE(getp(rec->fetchdef(0), "proxy").is_undef(), "inactive proxy must not route");
}

// ============================ composition ==============================

static void composition_cacheHitSkipsSimulatedFailure() {
  if (!have({"cache", "netsim"})) return;
  auto nf = std::make_shared<NetsimFeature>();
  auto h = fhMake(nullptr, {
      FF(nf, fhMap({{"failEvery", Value(2)}})),
      FF(std::make_shared<CacheFeature>(), fhMap({{"ttl", Value(10000)}}))});
  ASSERT_TRUE(h->op(fhOp("load").setPath("/w")).ok, "first load should succeed");
  ASSERT_TRUE(h->op(fhOp("load").setPath("/w")).ok, "second load should hit the cache");
  ASSERT_EQ(nf->calls, 1, "expected 1 simulated call");
}


// ============================ file transfers ===========================

// A stream body as the transport contract's reader: `n` chunks of `part`.
static Value streamBody(int n, const std::string& part, std::shared_ptr<std::vector<std::string>> made,
                        int id) {
  auto left = std::make_shared<int>(n);
  return Value(vs::Injector([left, part, made, id](vs::Injection&, const Value&, const std::string&,
                                                   const Value&) -> Value {
    if (0 >= *left) return Value::undef();
    (*left)--;
    if (made) made->push_back(std::to_string(id));
    return Value(part);
  }));
}

static std::string drain(const Value& body) {
  std::string out;
  if (body.is_string()) return body.as_string();
  if (!body.is_injector()) return out;
  for (;;) {
    vs::Injection inj(Value::undef(), Value::undef());
    Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
    if (!chunk.is_string() || chunk.as_string().empty()) break;
    out += chunk.as_string();
  }
  return out;
}

struct Scripted {
  explicit Scripted(std::vector<int> s) : statuses(std::move(s)) {}
  std::vector<int> statuses;
  std::vector<std::string> bodies;
  int calls = 0;
  FetcherFn fn() {
    return [this](CtxPtr, const std::string&, const Value& fd) -> Value {
      bodies.push_back(drain(getp(fd, "body")));
      int status = statuses[std::min<size_t>(calls, statuses.size() - 1)];
      calls++;
      return fhResponse(status, vmap(), vmap());
    };
  }
};

static Value countedReopen(std::shared_ptr<int> count, std::shared_ptr<std::vector<std::string>> made) {
  return Value(vs::Injector([count, made](vs::Injection&, const Value&, const std::string&,
                                          const Value&) -> Value {
    (*count)++;
    return streamBody(2, "ab", made, 1 + *count);
  }));
}

static Value retryOpts() {
  return fhMap({{"retries", Value(3)}, {"minDelay", Value(0)}, {"maxDelay", Value(0)},
                {"jitter", Value(false)}});
}

static void transfer_retryStreamReopened() {
  if (!have({"retry"})) return;
  Scripted net({503, 503, 200});
  auto made = std::make_shared<std::vector<std::string>>();
  auto reopened = std::make_shared<int>(0);
  auto h = fhMake(net.fn(), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("update").setMethod("PUT").setBody(streamBody(2, "ab", made, 1))
    .setReopen(countedReopen(reopened, made)));
  ASSERT_TRUE(res.ok, "D1: the third attempt answers");
  ASSERT_EQ(*reopened, 2, "D1: reopen called twice");
  ASSERT_EQ((int) net.bodies.size(), 3, "D1: three bodies sent");
  for (const auto& b : net.bodies) ASSERT_TRUE("abab" == b, "D1: each body whole");
  ASSERT_TRUE(made->front() != made->back(), "D1: each a different stream");
}

static void transfer_retryStreamSpent() {
  if (!have({"retry"})) return;
  Scripted net({503});
  auto h = fhMake(net.fn(), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("update").setMethod("PUT").setBody(streamBody(1, "x", nullptr, 1)));
  ASSERT_EQ(net.calls, 1, "D2: one call");
  ASSERT_EQ(fhErrCode(res.err), std::string("binary_source_spent"), "D2: spent");
  ASSERT_TRUE(res.err && std::string::npos != res.err->msg.find("status 503") &&
    std::string::npos != res.err->msg.find("cannot be sent again"), "D2: the message");
  ASSERT_TRUE(res.err && res.err->cause && 503 == res.err->cause->status, "D2: the cause");
}

static void transfer_retryStreamPostNotRepeated() {
  if (!have({"retry"})) return;
  Scripted net({503});
  auto reopened = std::make_shared<int>(0);
  auto h = fhMake(net.fn(), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("create").setMethod("POST").setBody(streamBody(1, "x", nullptr, 1))
    .setReopen(countedReopen(reopened, nullptr)));
  ASSERT_EQ(net.calls, 1, "D3: one call");
  ASSERT_TRUE(res.result && 503 == res.result->status, "D3: the 503 returned");
}

static void transfer_retryStreamPostKeyed() {
  if (!have({"retry"})) return;
  Scripted net({503, 200});
  auto reopened = std::make_shared<int>(0);
  auto h = fhMake(net.fn(), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("create").setMethod("POST").setBody(streamBody(1, "x", nullptr, 1))
    .setReopen(countedReopen(reopened, nullptr)).setHeaders(fhMap({{"Idempotency-Key", Value("k1")}})));
  ASSERT_EQ(net.calls, 2, "D4: two calls");
  ASSERT_TRUE(res.ok, "D4: 200");
}

static void transfer_retryBytesUnchanged() {
  if (!have({"retry"})) return;
  Scripted net({503, 503, 200});
  auto h = fhMake(net.fn(), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("create").setMethod("POST").setBody(Value("bytes")));
  ASSERT_EQ(net.calls, 3, "D5: three calls");
  ASSERT_TRUE(res.ok, "D5: 200");
}

static void transfer_retryDownloadBodyNotRetried() {
  if (!have({"retry"})) return;
  int calls = 0;
  auto h = fhMake([&calls](CtxPtr, const std::string&, const Value&) -> Value {
    calls++;
    Value out = fhResponse(200, vmap(), vmap());
    auto n = std::make_shared<int>(0);
    map_put(out, "stream", Value(vs::Injector([n](vs::Injection&, const Value&, const std::string&,
                                                  const Value&) -> Value {
      if (0 == (*n)++) return Value("half");
      throw std::make_shared<SdkError>("response_body_read", "the body broke", nullptr);
    })));
    return out;
  }, {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("load").setCtrl(fhMap({{"transfer",
    fhMap({{"direction", Value("read")}})}})));
  ASSERT_TRUE(res.ok && 1 == calls, "D6: 200 after one call");
  bool broke = false;
  try {
    while (!res.ctx->response->readChunk(res.ctx).empty()) {}
  } catch (const SdkErrorPtr&) {
    broke = true;
  }
  ASSERT_TRUE(broke && 1 == calls, "D6: reading the body fails, nothing asked again");
}

static void transfer_metricsAuditBytesMoved() {
  if (!have({"metrics", "audit"})) return;
  auto mf = std::make_shared<MetricsFeature>();
  auto af = std::make_shared<AuditFeature>();
  auto h = fhMake(nullptr, {FF(mf, fhMap({})), FF(af, fhMap({}))});
  auto withRecord = [](const std::string& direction, long long count) {
    auto t = std::make_shared<BinaryTransfer>();
    t->slot = "audio";
    t->direction = direction;
    t->count = count;
    return t;
  };
  auto run = [&](const std::string& op, Value transfer) {
    return h->op(fhOp(op).setEntity("episode").setCtrl(transfer.is_undef() ? fhMap({})
      : fhMap({{"transfer", transfer}})));
  };
  run("load", binaryTransferValue(withRecord("read", 5)));
  run("load", fhMap({{"slot", Value("audio")}, {"direction", Value("read")}, {"bytes", Value("abc")}}));
  run("update", binaryTransferValue(withRecord("write", 4)));
  run("list", Value::undef());
  Value total = mf->total.value();
  ASSERT_EQ(getp(getp(total, "bytes"), "read").as_int(), 8LL, "E1: total read");
  ASSERT_EQ(getp(getp(total, "bytes"), "written").as_int(), 4LL, "E1: total written");
  bool listBytes = false, loadBytes = false;
  for (const auto& kv : mf->ops) {
    Value v = kv.second.value();
    if (std::string::npos != kv.first.find("list")) listBytes = !getp(v, "bytes").is_undef();
    if (std::string::npos != kv.first.find("load")) {
      loadBytes = 8 == getp(getp(v, "bytes"), "read").as_int() && 0 == getp(getp(v, "bytes"), "written").as_int();
    }
  }
  ASSERT_TRUE(loadBytes, "E1: the load bucket");
  ASSERT_FALSE(listBytes, "E1: the list bucket keeps its shape");
  const List& recs = *af->records.as_list();
  ASSERT_EQ((int) recs.size(), 4, "E1: four audit records");
  ASSERT_EQ(getp(recs[0], "bytes").as_int(), 5LL, "E1: load 5");
  ASSERT_EQ(getp(recs[1], "bytes").as_int(), 3LL, "E1: load 3");
  ASSERT_EQ(getp(recs[2], "bytes").as_int(), 4LL, "E1: update 4");
  ASSERT_TRUE("audio" == as_str(getp(recs[0], "slot")), "E1: the slot");
  ASSERT_TRUE(getp(recs[3], "slot").is_undef() && getp(recs[3], "bytes").is_undef(), "E1: list has neither");
  ASSERT_TRUE(std::string::npos == vs::jsonify(af->records, 0).find("abc"), "E1: nothing holds the bytes");
}

static void transfer_validateBinaryContent() {
  auto vf = std::make_shared<ValidateFeature>();
  auto h = fhMake(nullptr, {FF(vf, fhMap({}))});
  Value seen = vlist();
  vf->onInvalid = [seen](const Value& report) { seen.as_list()->push_back(report); };
  Value title = Value("t");
  auto check = [&](bool open, Value lifted, std::shared_ptr<BinarySources> given) -> SdkErrorPtr {
    Value fields = fhMap({{"title", Value("`$STRING`")}, {"audio", Value("`$STRING`")}});
    if (open) map_put(fields, "`$OPEN`", Value(true));
    vf->spec = fhMap({{"episode", fhMap({{"op", fhMap({{"create", fields}})}})}});
    CtxSpec cs;
    cs.setOpname("create");
    cs.reqdata = fhMap({{"title", title}});
    if (open) map_put(cs.reqdata, "password", Value("hunter22"));
    CtxPtr ctx = h->utility->makeContext(cs, h->rootctx);
    ctx->op = std::make_shared<Operation>(fhMap({{"entity", Value("episode")}, {"name", Value("create")},
      {"input", Value("data")}}));
    ctx->lifted = lifted;
    ctx->given = given;
    vf->preSpec(ctx);
    return ctx->out.specError;
  };
  auto source = std::make_shared<BinarySources>(BinarySources{{"audio",
    binary::bytes(std::string("SECRET-AUDIO"))}});
  ASSERT_NULL(check(true, vmap(), source), "F1: a source passes");
  ASSERT_NULL(check(false, vmap(), source), "F1: a source passes, strict");
  ASSERT_NULL(check(true, fhMap({{"audio", vlist({Value("bytes"), Value("text")})}}), source),
    "F2: a list of content passes");
  SdkErrorPtr f3 = check(true, fhMap({{"audio", Value(7)}}), nullptr);
  ASSERT_TRUE(f3 && "validate_failed" == f3->code &&
    std::string::npos != f3->msg.find("audio to be file content"), "F3: a number is not content");
  ASSERT_NOTNULL(check(true, vmap(), nullptr), "F4: audio is required");
  ASSERT_TRUE(std::string::npos == vs::jsonify(seen, 0).find("SECRET-AUDIO"), "F5: onInvalid never sees content");

  for (const char* mode : {"throw", "report"}) {
    for (int count = 1; count <= 2; count++) {
      vf->mode = mode;
      title = 1 == count ? Value("t") : Value(5);
      seen.as_list()->clear();
      SdkErrorPtr err = check(true, fhMap({{"audio", Value(7)}}), nullptr);
      ASSERT_TRUE((nullptr == err) == ("report" == vf->mode), "F6: the mode decides the call");
      ASSERT_EQ((int) seen.as_list()->size(), 1, "F6: onInvalid hears of a wrong file once");
      const Value report = (*seen.as_list())[0];
      const List& errs = *getp(report, "errs").as_list();
      ASSERT_EQ((int) errs.size(), count, "F6: with every error of the call");
      ASSERT_TRUE(std::string::npos != as_str(errs[0]).find("audio to be file content"), "F6: the file's first");
      ASSERT_TRUE("[redacted]" == as_str(getp(getp(report, "data"), "password")), "F6: and a masked record");
    }
  }
}

static void validate_holdsAnActionToWhatItsOwnRouteTakes() {
  auto vf = std::make_shared<ValidateFeature>();
  auto h = fhMake(nullptr, {FF(vf, fhMap({}))});
  vf->spec = fhMap({{"episode", fhMap({
    {"op", fhMap({{"create", fhMap({{"`$OPEN`", Value(true)}, {"title", Value("`$STRING`")}})}})},
    {"action", fhMap({{"create", fhMap({{"publish",
      fhMap({{"title", Value("`$ANY`")}, {"shelf", Value("`$STRING`")}})}})}})}})}});
  const std::vector<std::vector<std::string>> cases = {
    {"publish", "shelf", ""}, {"publish", "title", "shelf"}, {"", "shelf", "title"}, {"copy", "title", ""}};
  for (const auto& c : cases) {
    CtxSpec cs;
    cs.setOpname("create");
    cs.reqdata = fhMap({{c[1], Value("a")}});
    CtxPtr ctx = h->utility->makeContext(cs, h->rootctx);
    ctx->op = std::make_shared<Operation>(fhMap({{"entity", Value("episode")}, {"name", Value("create")},
      {"input", Value("data")}}));
    ctx->point = c[0].empty() ? vmap() : fhMap({{"select", fhMap({{"$action", Value(c[0])}})}});
    vf->preSpec(ctx);
    const std::string said = ctx->out.specError ? ctx->out.specError->msg : "";
    ASSERT_TRUE(c[2].empty() == said.empty(), "the action's own fields are asked for");
    ASSERT_TRUE(c[2].empty() || std::string::npos != said.find("field " + c[2]), "the missing field is named");
  }
}

static void transfer_liftRefusesASourceInAPlainField() {
  auto client = ProjectNameSDK::testSDK();
  CtxSpec cs;
  cs.setOpname("create");
  cs.sources = std::make_shared<BinarySources>(BinarySources{{"title", binary::bytes(std::string("x"))}});
  CtxPtr ctx = client->getUtility()->makeContext(cs, client->getRootCtx());
  ctx->op = std::make_shared<Operation>(fhMap({{"entity", Value("episode")}, {"name", Value("create")},
    {"input", Value("data")}}));
  ctx->point = fhMap({{"body", fhMap({{"kind", Value("multipart")}, {"fields", vlist({fhMap({
    {"name", Value("audio")}, {"binary", Value(true)}})})}})}});
  std::string code;
  try {
    util::liftSources(ctx);
  } catch (const SdkErrorPtr& e) {
    code = e->code;
  }
  ASSERT_TRUE("binary_source_refused" == code, "F6: the lift refuses it");
}

// ============================ let go ===================================

// Answers by a script of statuses, each with a stream that counts the times
// it is let go: 1 for an answer dropped, 0 for one handed on.
struct LetGo {
  LetGo(std::vector<int> s, int l = 0) : statuses(std::move(s)), lag(l) {}
  std::vector<int> statuses;
  int lag;
  std::mutex mu;
  std::vector<std::shared_ptr<std::atomic<int>>> released;

  // Waits up to a second for the counts to read `want`, for an answer a
  // worker lets go after the call has ended.
  std::string counts(const std::string& want = "") {
    std::string got;
    for (int i = 0; i < 100; i++) {
      {
        std::lock_guard<std::mutex> lk(mu);
        got.clear();
        for (const auto& c : released) got += (got.empty() ? "" : " ") + std::to_string(c->load());
      }
      if (want.empty() || want == got) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    return got;
  }
};

static FetcherFn letGoFetch(std::shared_ptr<LetGo> lg) {
  return [lg](CtxPtr, const std::string&, const Value&) -> Value {
    if (0 < lg->lag) std::this_thread::sleep_for(std::chrono::milliseconds(lg->lag));
    auto count = std::make_shared<std::atomic<int>>(0);
    int status = 200;
    {
      std::lock_guard<std::mutex> lk(lg->mu);
      status = lg->statuses[std::min<size_t>(lg->released.size(), lg->statuses.size() - 1)];
      lg->released.push_back(count);
    }
    Value res = fhResponse(status, vmap(), vmap());
    map_put(res, "stream", Value(vs::Injector([count](vs::Injection&, const Value& arg,
                                                      const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) (*count)++;
      return Value::undef();
    })));
    return res;
  };
}

static void letGo_retry() {
  if (!have({"retry"})) return;
  auto retried = std::make_shared<LetGo>(std::vector<int>{503, 503, 200});
  auto h = fhMake(letGoFetch(retried), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  ASSERT_TRUE(h->op(fhOp("load")).ok, "let go: the third attempt answers");
  ASSERT_EQ(retried->counts(), std::string("1 1 0"),
            "let go: each answer retried, once, and the last handed on");

  auto spent = std::make_shared<LetGo>(std::vector<int>{503});
  h = fhMake(letGoFetch(spent), {FF(std::make_shared<RetryFeature>(), retryOpts())});
  FhOpResult res = h->op(fhOp("update").setMethod("PUT").setBody(streamBody(1, "x", nullptr, 1)));
  ASSERT_EQ(fhErrCode(res.err), std::string("binary_source_spent"), "let go: spent");
  ASSERT_EQ(spent->counts(), std::string("1"), "let go: the answer a spent stream cannot retry");

  auto aborted = std::make_shared<LetGo>(std::vector<int>{503});
  h = fhMake(letGoFetch(aborted), {FF(std::make_shared<RetryFeature>(), fhMap({{"retries", Value(3)},
      {"minDelay", Value(20000)}, {"maxDelay", Value(20000)}, {"jitter", Value(false)}}))});
  ASSERT_EQ(fhErrCode(h->op(cancelledOp()).err), std::string("request_aborted"), "let go: aborted");
  ASSERT_EQ(aborted->counts(), std::string("1"), "let go: the answer whose wait is aborted");
}

static void letGo_timeout() {
  if (!have({"timeout"})) return;
  auto byClock = std::make_shared<LetGo>(std::vector<int>{200});
  auto h = fhMake(letGoFetch(byClock), {FF(std::make_shared<TimeoutFeature>(),
      fhMap({{"ms", Value(20)}, {"now", Value(workerClock(300))}}))});
  ASSERT_EQ(fhErrCode(h->op(fhOp("load")).err), std::string("timeout"), "let go: late by the clock");

  auto late = std::make_shared<LetGo>(std::vector<int>{200}, 60);
  h = fhMake(letGoFetch(late), {FF(std::make_shared<TimeoutFeature>(), fhMap({{"ms", Value(10)}}))});
  ASSERT_EQ(fhErrCode(h->op(fhOp("load")).err), std::string("timeout"), "let go: after the deadline");

  auto cancelled = std::make_shared<LetGo>(std::vector<int>{200}, 300);
  h = fhMake(letGoFetch(cancelled), {FF(std::make_shared<TimeoutFeature>(),
      fhMap({{"ms", Value(20000)}}))});
  ASSERT_EQ(fhErrCode(h->op(cancelledOp()).err), std::string("request_aborted"),
            "let go: after the cancel");

  std::string got = "late by the clock " + byClock->counts("1") + ", after the deadline " +
    late->counts("1") + ", after the cancel " + cancelled->counts("1");
  ASSERT_EQ(got, std::string("late by the clock 1, after the deadline 1, after the cancel 1"),
            "let go: an answer the timeout gave up on, once");
}

// The times the answer a cache replay stands in for is let go: 1 for one
// that offers no json, whose body the snapshot does not read, 0 for one it
// reads or passes by unread.
static int cachedReleased(const std::string& shape) {
  auto count = std::make_shared<std::atomic<int>>(0);
  FetcherFn server = [count, shape](CtxPtr, const std::string&, const Value&) -> Value {
    Value headers = "another type than JSON" == shape
      ? vmap({{"content-type", Value(std::string("audio/wav"))}}) : vmap();
    bool nullBody = "a null body" == shape;
    Value res = nullBody || "read by its json" == shape
      ? fhResponse(200, vmap({{"id", Value("w1")}}), headers)
      : vmap({{"status", Value(200)}, {"statusText", Value("OK")}, {"headers", headers}});
    if (nullBody) map_put(res, "body", Value(nullptr));
    map_put(res, "stream", Value(vs::Injector([count](vs::Injection&, const Value& arg,
                                                      const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) (*count)++;
      return Value::undef();
    })));
    return res;
  };
  auto h = fhMake(server, {FF(std::make_shared<CacheFeature>(), Value::undef())});
  h->op(fhOp("load").setPath("/w/1"));
  return count->load();
}

static void letGo_cache() {
  if (!have({"cache"})) return;
  std::string got = "no reader " + std::to_string(cachedReleased("no reader")) +
    ", a null body " + std::to_string(cachedReleased("a null body")) +
    ", read by its json " + std::to_string(cachedReleased("read by its json")) +
    ", another type than JSON " + std::to_string(cachedReleased("another type than JSON"));
  ASSERT_EQ(got, std::string("no reader 1, a null body 1, read by its json 0, another type than JSON 0"),
            "let go: the answer a replay stands in for, its body unread, once");
}

// ============================ the origins of the API ====================

static void origin_costRatelimitAndCacheLeaveABareRequestOutOfWhatTheyCount() {
  if (!have({"cost", "ratelimit", "cache"})) return;
  auto cost = std::make_shared<CostFeature>();
  auto rate = std::make_shared<RatelimitFeature>();
  auto cache = std::make_shared<CacheFeature>();
  std::string sent;
  World world;
  Case how;
  how.features = {FF(cost, fhMap({{"header", Value("x-cost")}})),
    FF(rate, fhMap({{"rate", Value(100)}, {"burst", Value(3)}})),
    FF(cache, fhMap({{"ttl", Value(10000)}}))};
  // A transport that prices itself, and marks each call as bare or the API's.
  how.transport = [&sent](CtxPtr, const std::string&, const Value& def) -> Value {
    sent += util::isBare(def) ? " bare" : " api";
    return pricedReply();
  };
  const Stack stack(world, how);
  for (int i = 0; i < 2; i++) {
    const Value given = fhMap({{"method", Value("GET")}});
    ASSERT_EQ(stack.bare(stack.ctx(), DECLARED + "/file", given).status(), 200, "a bare request");
  }
  ASSERT_EQ(sent, " bare bare", "what was sent");
  ASSERT_EQ(cost->total.attempts, 0, "attempts priced");
  ASSERT_TRUE(is_nullish(cost->last), "no price recorded");
  ASSERT_EQ(rate->tokens, 3.0, "tokens");
  ASSERT_EQ(cache->hit + cache->miss, 0, "requests the cache saw");
  for (int i = 0; i < 2; i++) {
    ASSERT_EQ(stack.get(stack.ctx(), API + "/ok").status(), 200, "an API request");
  }
  ASSERT_EQ(sent, " bare bare api", "what was sent");
  ASSERT_EQ(cost->total.attempts, 1, "attempts priced");
  ASSERT_EQ_VAL(getp(cost->last, "source"), Value("header"), "the price's source");
  ASSERT_TRUE(rate->tokens < 3, "expected a token spent");
  ASSERT_EQ(cache->miss, 1, "answers stored");
  ASSERT_EQ(cache->hit, 1, "answers replayed");
}

// The source of the price a request gets, by a stack of these features.
static std::string pricedBy(const Stack& stack, const CtxPtr& ctx, const std::string& url,
                            const CostFeature& cost) {
  ASSERT_EQ(stack.get(ctx, url).status(), 200, url);
  return as_str(getp(cost.last, "source"));
}

static FhFeature pricing(const std::shared_ptr<CostFeature>& cost) {
  return FF(cost, fhMap({{"header", Value("x-cost")}, {"unit", Value(1)}}));
}

static void origin_costReadsAPriceOnlyFromAnAnswerOnTheApisOrigins() {
  if (!have({"cost"})) return;
  struct Hop { std::string url; Value point; std::string source; };
  for (const Hop& hop : {Hop{API + "/up", declaring(DECLARED), "header"},
                         Hop{API + "/up-other", declaring(DECLARED), "unit"},
                         Hop{API + "/up", vmap(), "unit"}}) {
    auto cost = std::make_shared<CostFeature>();
    World world;
    Case how;
    how.features = {pricing(cost)};
    const Stack stack(world, how);
    ASSERT_EQ(pricedBy(stack, stack.filed(hop.point), hop.url, *cost), hop.source, hop.url);
  }
}

static void origin_costReadsAPriceFromAnAnswerThatNamesNoOrigin() {
  if (!have({"cost"})) return;
  for (const std::string& base : {std::string(), API}) {
    auto cost = std::make_shared<CostFeature>();
    World world;
    Case how;
    how.features = {pricing(cost)};
    how.transport = [](CtxPtr, const std::string&, const Value&) { return pricedReply(); };
    how.options = fhMap({{"base", Value(base)}});
    const Stack stack(world, how);
    ASSERT_EQ(pricedBy(stack, stack.ctx(), "/planet/p01", *cost), "header", "with the base '" + base + "'");
  }
}

static void origin_costBehindTheCacheReadsNoPriceFromAnotherOriginsAnswer() {
  if (!have({"cache", "cost"})) return;
  auto cost = std::make_shared<CostFeature>();
  auto cache = std::make_shared<CacheFeature>();
  World world;
  Case how;
  how.features = {FF(cache, fhMap({{"ttl", Value(10000)}})), pricing(cost)};
  const Stack stack(world, how);
  for (const std::string& round : {std::string("stored"), std::string("replayed")}) {
    const Answer answer = stack.get(stack.filed(declaring(DECLARED)), API + "/up-other");
    ASSERT_EQ(answer.status(), 200, round);
    ASSERT_EQ(as_str(getp(answer.value, "url")), OTHERHOST + "/landed", round);
    ASSERT_EQ(as_str(getp(cost->last, "source")), "unit", round);
  }
  ASSERT_EQ(cache->miss, 1, "answers stored");
  ASSERT_EQ(cache->hit, 1, "answers replayed");
}

int main() {
  T_RUN(transfer_retryStreamReopened);
  T_RUN(transfer_retryStreamSpent);
  T_RUN(transfer_retryStreamPostNotRepeated);
  T_RUN(transfer_retryStreamPostKeyed);
  T_RUN(transfer_retryBytesUnchanged);
  T_RUN(transfer_retryDownloadBodyNotRetried);
  T_RUN(letGo_retry);
  T_RUN(letGo_timeout);
  T_RUN(letGo_cache);
  T_RUN(transfer_metricsAuditBytesMoved);
  T_RUN(transfer_validateBinaryContent);
  T_RUN(validate_holdsAnActionToWhatItsOwnRouteTakes);
  T_RUN(transfer_liftRefusesASourceInAPlainField);

  T_RUN(netsim_fixedLatencyThenDelegate);
  T_RUN(netsim_rangedLatencyInMinMax);
  T_RUN(netsim_equalMinMaxLatencyExact);
  T_RUN(netsim_failTimesReturnsRetryableStatus);
  T_RUN(netsim_failEveryFailsEveryNth);
  T_RUN(netsim_failRateWithSeedDeterministic);
  T_RUN(netsim_errorTimesConnectionError);
  T_RUN(netsim_offlineFailsEveryCall);
  T_RUN(netsim_rateLimitTimes429RetryAfter);
  T_RUN(netsim_keepsTheLastMaxRecords);
  T_RUN(netsim_inactiveDoesNotWrap);
  T_RUN(netsim_bodyCutAfterBytes);
  T_RUN(netsim_bodyCorruptAt);
  T_RUN(netsim_bodyStallSleeps);
  T_RUN(netsim_bodyFaultsOnlyTransfers);

  T_RUN(retry_retriesTransientThenSucceeds);
  T_RUN(retry_givesUpAfterBudget);
  T_RUN(retry_doesNotRetryNonRetryableStatus);
  T_RUN(retry_retriesTransportErrorThenReturnsIt);
  T_RUN(retry_aRefusalOfTheSdksOwnIsNotRepeatedAFailureIs);
  T_RUN(retry_aClientWithNoTransportIsRefusedOnce);
  T_RUN(retry_theRecordMasksASecretItsErrorQuotes);
  T_RUN(retry_retriesNilTransportResult);
  T_RUN(retry_honoursServerRetryAfter);
  T_RUN(retry_keepsTheLastMaxRecords);
  T_RUN(retry_inactiveDoesNotWrap);

  T_RUN(cancel_endsTheRetryBackoff);
  T_RUN(cancel_endsTheNetsimLatency);
  T_RUN(cancel_endsTheRatelimitWait);
  T_RUN(cancel_endsTheTimeoutWait);

  T_RUN(timeout_slowRequestTimesOut);
  T_RUN(timeout_lateResponseTimesOutHoweverLateTheCallerLooks);
  T_RUN(timeout_lateFailureTimesOut);
  T_RUN(timeout_aDeadlineEndsTheRetryBeneathIt);
  T_RUN(timeout_fastRequestPasses);
  T_RUN(timeout_msZeroDisables);
  T_RUN(timeout_costNamesTheSourceOfAnAnsweredAttempt);
  T_RUN(cost_fractionsHaveAPoint);
  T_RUN(timeout_inactiveDoesNotWrap);

  T_RUN(ratelimit_throttlesOnceBurstSpent);
  T_RUN(ratelimit_burstDefaultsToRateAndRefills);
  T_RUN(ratelimit_inactiveDoesNotWrap);

  T_RUN(cache_servesRepeatedReadFromCache);
  T_RUN(cache_doesNotCacheNonGet);
  T_RUN(cache_doesNotCacheNon2xx);
  T_RUN(cache_eachAnswerHasABodyOfItsOwn);
  T_RUN(cache_aByteOrderMarkStaysInTheTextAlone);
  T_RUN(cache_valuesComeBackAsTheTransportGaveThem);
  T_RUN(cache_keepsWhatAWrapperBeneathItChanged);
  T_RUN(cache_handsOnUnreadWhatItWillNotStore);
  T_RUN(cache_asksEachTimeForAnAnswerThatHandsOutALink);
  T_RUN(cache_aMaxOfZeroOrBelowStoresNothing);
  T_RUN(cache_boundsTheTextOfTheStore);
  T_RUN(cache_anEntryGivesItsTextBack);
  T_RUN(cache_passesOtherThanJsonByUnread);
  T_RUN(cache_refetchesAfterTtl);
  T_RUN(cache_evictsOldestPastMax);
  T_RUN(cache_inactiveDoesNotWrap);
  T_RUN(cache_keysOnRequestHeaders);
  T_RUN(cache_aHeaderWrittenAnewForEachCallStaysOutOfTheKey);
  T_RUN(cache_idempotencyKeysKeepTwoEqualWritesApart);
  T_RUN(cache_aWriteDropsItsCollection);
  T_RUN(cache_cacheControlPreventsStoring);
  T_RUN(cache_maxAgeCapsTheTtl);
  T_RUN(cache_siphashMatchesTheReferenceVectors);

  T_RUN(idempotency_addsKeyToMutatingOps);
  T_RUN(idempotency_addsKeyByHttpMethod);
  T_RUN(idempotency_leavesReadsUntouched);
  T_RUN(idempotency_preservesCallerKeyCustomHeader);
  T_RUN(idempotency_injectedKeygen);
  T_RUN(idempotency_keysAndClientIdsDifferBetweenClients);
  T_RUN(idempotency_inactiveIsNoop);

  T_RUN(rbac_deniesBeforeAnyCall);
  T_RUN(rbac_allowsHeldPermission);
  T_RUN(rbac_opRuleAndWildcardGrant);
  T_RUN(rbac_defaultAllowAndDenyTrue);
  T_RUN(rbac_inactiveIsNoop);

  T_RUN(metrics_countsOkAndErrPerOp);
  T_RUN(metrics_injectedClock);
  T_RUN(metrics_inactiveRecordsNothing);
  T_RUN(sensitiveNames_metricsSinkGetsEachSuchOperation);
  T_RUN(sensitiveNames_costSinkGetsEachSuchActorAndOperation);

  T_RUN(telemetry_opensSpansAndPropagatesHeaders);
  T_RUN(telemetry_recordsFailedSpan);
  T_RUN(telemetry_injectedIdgenAndClock);
  T_RUN(telemetry_keepsTheLastMaxSpans);
  T_RUN(telemetry_inactiveRecordsNothing);

  T_RUN(debug_aMaxOfZeroOrBelowKeepsNothing);
  T_RUN(debug_redactsAndHonoursOnEntryMax);
  T_RUN(debug_capturesFailures);
  T_RUN(debug_injectedClockAndCustomRedact);
  T_RUN(debug_inactiveRecordsNothing);
  T_RUN(debug_traceOffByDefaultAndOnRecordsContextSpecFetchdef);
  T_RUN(debug_traceKeepsTheBodySizeNeverASensitiveField);

  T_RUN(actionKeys_rbacRecordGrantedActionRefused);
  T_RUN(actionKeys_rbacActionGrantedRecordRefused);
  T_RUN(actionKeys_rbacActionFallsBackToOperation);
  T_RUN(actionKeys_rbacDataOpReadsReqdata);
  T_RUN(actionKeys_metricsCountedApart);
  T_RUN(actionKeys_auditRecordNamesAction);
  T_RUN(actionKeys_costPricedApart);
  T_RUN(actionKeys_costActionFallsBackToOperationRate);
  T_RUN(actionKeys_rbacRecordCleansTheAction);
  T_RUN(actionKeys_metricsBucketCleansTheAction);
  T_RUN(actionKeys_costBucketCleansTheAction);
  T_RUN(actionKeys_sensitiveKeyMasksTheAction);
  T_RUN(audit_aMaxOfZeroOrBelowKeepsNothing);
  T_RUN(audit_oneRecordPerOpSinkActor);
  T_RUN(audit_defaultActorAnonymous);
  T_RUN(audit_injectedClock);
  T_RUN(audit_inactiveRecordsNothing);
  T_RUN(audit_perCallMarkerEndsWithTheCall);

  T_RUN(telemetryDebugAudit_carryOneCallsContextId);

  T_RUN(clienttrack_stableClientIdUniqueRequestIdsUa);
  T_RUN(clienttrack_doesNotClobberCallerUa);
  T_RUN(clienttrack_injectedIdgenFixedSession);
  T_RUN(clienttrack_inactiveStampsNothing);

  T_RUN(paging_followsWhatTheConfigSays);
  T_RUN(paging_stampsPageLimitAndReadsHeaders);
  T_RUN(paging_bodyCursorAndExplicitCursor);
  T_RUN(paging_nonListNotPaged);
  T_RUN(paging_inactiveStampsNothing);
  T_RUN(paging_bodyNextIsSentAsTheCursor);
  T_RUN(paging_bodyNextUrlIsTheNextRequest);
  T_RUN(paging_linkNextUrlIsTheNextRequest);
  T_RUN(paging_queryOnlyLinkKeepsThePath);
  T_RUN(paging_pathRelativeLinkResolvesAgainstTheRequest);
  T_RUN(paging_foreignLinkEndsTheWalk);
  T_RUN(paging_aLinkToAServerTheOperationDeclaresIsFollowedThere);
  T_RUN(paging_onePathOnTwoOfTheServersIsTwoRequests);
  T_RUN(paging_aPathInALinkFromADeclaredServerItFollowedStaysOnThatServer);
  T_RUN(paging_cursorModeSendsASlashCursor);

  T_RUN(streaming_streamsListItems);
  T_RUN(streaming_batchesWithChunkSize);
  T_RUN(streaming_nonListNotStreamed);
  T_RUN(streaming_failedResultIsNotStreamed);
  T_RUN(streaming_emptyListStreamsNothing);
  T_RUN(streaming_inactiveIsNoop);
  T_RUN(streaming_aResultLetGoIsFreed);

  T_RUN(proxy_routesThroughProxy);
  T_RUN(proxy_bypassesNoProxyHosts);
  T_RUN(proxy_fromEnvFillsAnEmptyOption);
  T_RUN(proxy_anEmptyUrlIsNoUrl);
  T_RUN(proxy_noUrlIsNoop);
  T_RUN(proxy_inactiveDoesNotWrap);

  T_RUN(composition_cacheHitSkipsSimulatedFailure);

  T_RUN(origin_costRatelimitAndCacheLeaveABareRequestOutOfWhatTheyCount);
  T_RUN(origin_costReadsAPriceOnlyFromAnAnswerOnTheApisOrigins);
  T_RUN(origin_costReadsAPriceFromAnAnswerThatNamesNoOrigin);
  T_RUN(origin_costBehindTheCacheReadsNoPriceFromAnotherOriginsAnswer);

  return sdktest::summary("feature_test");
}
