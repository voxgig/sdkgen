// Behavioural tests for the enterprise features shipped with this SDK
// (C port of tm/rust/tests/feature_test.rs). Each feature is unit-tested by
// driving it through a faithful miniature of the real operation pipeline
// (feature_harness.h) against a configurable mock transport — the same hook
// order and short-circuit rules as the generated entity op code, but with no
// live server and no API-specific fixtures. Each block runs only when its
// feature is present in this SDK (fh_present). Feature internal counters are
// read through feature_track(), mirroring the rust `f.track`/state assertions.

#include "feature_harness.h"

#include <stdio.h>

static int TESTS = 0;
#define RUN(fn)                                                                 \
  do {                                                                         \
    TESTS++;                                                                   \
    fn();                                                                      \
    printf("ran %s\n", #fn);                                                  \
  } while (0)

// ---- reply callbacks for the mock transport --------------------------------

static voxgig_value* rep_404(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(404, v_undef(), v_undef());
}
static voxgig_value* rep_500(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(500, v_undef(), v_undef());
}
static voxgig_value* rep_503(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(503, v_undef(), v_undef());
}
static voxgig_value* rep_boom(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd;
  *e = context_make_error(ctx, "boom", "boom");
  return NULL;
}
static voxgig_value* rep_fails(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd;
  *e = context_make_error(ctx, (const char*)ud, "no answer");
  return NULL;
}
#define RETRY_SECRET "sk-retry-secret-0123456789"
static voxgig_value* rep_quotes_secret(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd;
  *e = context_make_error(ctx, "boom", "no answer from http://h.test/item?key=" RETRY_SECRET);
  return NULL;
}
static voxgig_value* rep_nil_then_ok(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  if (n < 2) return v_undef();
  return fh_response(200, cmap(1, "ok", v_bool(true)), v_undef());
}
static voxgig_value* rep_paging_headers(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, cmap(1, "items", clist(2, v_num(1), v_num(2))),
                     cmap(3, "x-next-page", v_str("2"), "x-total-count", v_str("5"),
                          "link", v_str("</w?page=2>; rel=\"next\"")));
}
static voxgig_value* rep_paging_cursor(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, cmap(2, "nextCursor", v_str("abc"), "hasMore", v_bool(true)),
                     v_undef());
}
static voxgig_value* rep_stream_list(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, clist(3, v_str("a"), v_str("b"), v_str("c")), v_undef());
}
static voxgig_value* rep_stream_nums(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, clist(5, v_num(1), v_num(2), v_num(3), v_num(4), v_num(5)),
                     v_undef());
}

// ---- injectable helpers -----------------------------------------------------

static voxgig_value* collect_fn(void* ud, voxgig_value* arg) {
  voxgig_list_push(voxgig_as_list((voxgig_value*)ud), v_share(arg));
  return v_undef();
}
static voxgig_value* keygen_K1(void* ud, voxgig_value* arg) {
  (void)ud; (void)arg; return v_str("K1");
}
static voxgig_value* idgen_suffix_X(void* ud, voxgig_value* arg) {
  (void)ud;
  const char* k = voxgig_is_string(arg) ? voxgig_as_string(arg) : "x";
  char b[64]; snprintf(b, sizeof(b), "%s-X", k); return v_str(b);
}
static voxgig_value* idgen_suffix_1(void* ud, voxgig_value* arg) {
  (void)ud;
  const char* k = voxgig_is_string(arg) ? voxgig_as_string(arg) : "x";
  char b[64]; snprintf(b, sizeof(b), "%s-1", k); return v_str(b);
}
static voxgig_value* const_42(void* ud, voxgig_value* arg) {
  (void)ud; (void)arg; return v_num(42);
}

// Convenience: default op (load /widget).
static FhOpSpec op_load(void) { FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "load"; return o; }

// What a feature that lists its records on the client keeps of them. The
// default, where max is -1, keeps a thousand.
typedef struct {
  int records;
  int kept;
  int max;
} MaxCase;

static const MaxCase MAX_CASES[] = {{3, 2, 2}, {3, 0, 0}, {1001, 1000, -1}};
#define N_MAX_CASES (sizeof(MAX_CASES) / sizeof(MAX_CASES[0]))

static voxgig_value* with_max(MaxCase c, voxgig_value* options) {
  if (0 <= c.max) setp(options, "max", v_num(c.max));
  return options;
}

// What the oldest record the feature still has says under a key.
static voxgig_value* oldest(Feature* f, const char* key) {
  return getp(getp(feature_track(f), "oldest"), key);
}

// =============================================================================
// netsim
// =============================================================================

static void test_netsim_fixed_latency_then_delegate(void) {
  if (!fh_present("netsim")) return;
  FhClock clock = fh_clock_new();
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(2, "latency", v_num(250), "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o = op_load();
  o.ctrl = cmap(1, "explain", v_map());
  FhOpResult res = fh_op(&h, o);
  CHECK(res.ok, "netsim latency: expected ok");
  CHECK_INT_EQ(fh_t(&clock), 250, "netsim latency: expected 250ms");
  CHECK_INT_EQ(fh_track_int(f, "calls"), 1, "netsim latency: 1 call");
}

static void test_netsim_ranged_latency_in_min_max(void) {
  if (!fh_present("netsim")) return;
  FhClock clock = fh_clock_new();
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(3, "latency", cmap(2, "min", v_num(100), "max", v_num(300)),
                            "seed", v_num(7), "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK(fh_t(&clock) >= 100 && fh_t(&clock) < 300, "netsim ranged latency in [100,300)");
}

static void test_netsim_equal_min_max_latency_exact(void) {
  if (!fh_present("netsim")) return;
  FhClock clock = fh_clock_new();
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(2, "latency", cmap(2, "min", v_num(50), "max", v_num(50)),
                            "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_t(&clock), 50, "netsim equal min/max: exactly 50ms");
}

static void test_netsim_fail_times_returns_retryable_status(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(2, "failTimes", v_num(2), "failStatus", v_num(503))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpResult a = fh_op(&h, op_load());
  CHECK_INT_EQ(a.result->status, 503, "netsim failTimes: 1st 503");
  FhOpResult b = fh_op(&h, op_load());
  CHECK_INT_EQ(b.result->status, 503, "netsim failTimes: 2nd 503");
  FhOpResult c = fh_op(&h, op_load());
  CHECK(c.ok, "netsim failTimes: 3rd ok");
}

static void test_netsim_fail_every_fails_every_nth(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(1, "failEvery", v_num(2))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "netsim failEvery: call 1 ok");
  CHECK(!fh_op(&h, op_load()).ok, "netsim failEvery: call 2 fails");
  CHECK(fh_op(&h, op_load()).ok, "netsim failEvery: call 3 ok");
}

static void test_netsim_fail_rate_with_seed_deterministic(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(2, "failRate", v_num(1), "seed", v_num(5))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(!fh_op(&h, op_load()).ok, "netsim failRate: deterministic failure");
}

static void test_netsim_error_times_connection_error(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(1, "errorTimes", v_num(1))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK_STR_EQ(fh_err_code(res.err), "netsim_conn", "netsim errorTimes: conn error");
}

static void test_netsim_offline_fails_every_call(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(1, "offline", v_bool(true))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK_STR_EQ(fh_err_code(res.err), "netsim_offline", "netsim offline error");
}

static void test_netsim_rate_limit_times_429_retry_after(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(2, "rateLimitTimes", v_num(1), "retryAfter", v_num(3))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK_INT_EQ(res.result->status, 429, "netsim rateLimit: 429");
  CHECK_STR_EQ(get_str(res.result->headers, "retry-after"), "3", "netsim rateLimit: retry-after 3");
}

static void test_netsim_keeps_the_last_max_records(void) {
  if (!fh_present("netsim")) return;
  for (size_t i = 0; i < N_MAX_CASES; i++) {
    MaxCase c = MAX_CASES[i];
    Feature* f = feature_netsim_new();
    FhFeat feats[] = {{f, with_max(c, cmap(2, "errorTimes", v_num(1), "failTimes", v_num(2)))}};
    FhHarness h = fh_make(NULL, feats, 1);
    for (int n = 0; n < c.records; n++) fh_op(&h, op_load());
    CHECK_INT_EQ(fh_track_int(f, "calls"), c.records, "netsim max: every call is counted");
    CHECK_INT_EQ(fh_track_int(f, "applied"), c.kept, "netsim max: the records kept");
    if (0 < c.kept) {
      CHECK_INT_EQ(to_int(oldest(f, "failStatus")), 503, "netsim max: the oldest record went first");
    }
  }
}

static void test_netsim_inactive_does_not_wrap(void) {
  if (!fh_present("netsim")) return;
  Feature* f = feature_netsim_new();
  FhFeat feats[] = {{f, cmap(2, "active", v_bool(false), "offline", v_bool(true))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "inactive netsim must not simulate");
  CHECK_INT_EQ(fh_track_int(f, "calls"), 0, "inactive netsim: 0 calls");
}


// ---- faults inside a body (netsim's `body`) ---------------------------------

typedef struct {
  int status;
  bool bodied;
} FaultReply;

typedef struct {
  const char* chunks[2];
  int at;
} TwoChunks;

static voxgig_value* two_chunks(void* ud, voxgig_value* arg) {
  TwoChunks* t = (TwoChunks*)ud;
  if (v_str_eq(arg, "cancel") || 2 <= t->at) return voxgig_new_undef();
  return v_str(t->chunks[t->at++]);
}

// `abcdefghij` in two chunks of five, as a streaming transport answers.
static voxgig_value* rep_abcdefghij(void* ud, int64_t n, voxgig_value* fd, Context* ctx,
                                    PNError** e) {
  (void)n; (void)fd; (void)ctx;
  *e = NULL;
  FaultReply* r = (FaultReply*)ud;
  voxgig_value* res = fh_response(r->status, v_undef(), v_undef());
  if (r->bodied) {
    TwoChunks* t = (TwoChunks*)calloc(1, sizeof(TwoChunks));
    t->chunks[0] = "abcde";
    t->chunks[1] = "fghij";
    setp(res, "stream", vfn(two_chunks, t));
  } else {
    setp(res, "body", v_undef());
  }
  return res;
}

// One call through netsim's fetcher, its body read whole: what was read, and
// the code it failed with ("" for none).
static voxgig_value* fault_call(FhHarness* h, bool transfer, int64_t* status, char* code,
                                size_t cap) {
  voxgig_value* fd = cmap(2, "method", v_str("GET"), "headers", v_map());
  if (transfer) setp(fd, "transfer", cmap(2, "slot", v_str(""), "direction", v_str("read")));
  PNError* err = NULL;
  voxgig_value* res = h->utility->fetcher->fn(h->utility->fetcher, h->rootctx, "http://api.test/f",
    fd, &err);
  code[0] = '\0';
  if (NULL != err) {
    snprintf(code, cap, "%s", err->code);
    return v_str("");
  }
  Response* r = response_new(res);
  *status = r->status;
  char got[64];
  size_t n = 0;
  uint8_t buf[64];
  for (size_t k; n < sizeof(got) - 1 && 0 < (k = response_body_read(r, buf, sizeof(buf), &err));) {
    memcpy(got + n, buf, k);
    n += k;
  }
  if (NULL != err) snprintf(code, cap, "%s", err->code);
  return voxgig_new_string_n(got, n);
}

static FhHarness fault_harness(FaultReply* reply, voxgig_value* body, voxgig_value* sleep) {
  voxgig_value* opts = cmap(1, "body", body);
  if (NULL != sleep) setp(opts, "sleep", sleep);
  FhFeat feats[] = {{feature_netsim_new(), opts}};
  return fh_make(fh_recorder(rep_abcdefghij, reply, NULL), feats, 1);
}

static bool read_is(voxgig_value* got, const char* want, size_t n) {
  return voxgig_is_string(got) && n == voxgig_string_len(got) &&
    0 == memcmp(voxgig_as_string(got), want, n);
}

static void test_netsim_body_cut(void) {
  if (!fh_present("netsim")) return;
  FaultReply reply = { 200, true };
  FhHarness h = fault_harness(&reply, cmap(1, "cut", cmap(2, "after", v_num(4), "times",
    v_num(1))), NULL);
  int64_t status = 0;
  char code[64];
  voxgig_value* got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK_INT_EQ(status, 200, "netsim cut: the answer arrived");
  CHECK(read_is(got, "abcd", 4), "netsim cut: abcd before the cut");
  CHECK_STR_EQ(code, "netsim_cut", "netsim cut: netsim_cut");
  got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK(read_is(got, "abcdefghij", 10) && '\0' == code[0], "netsim cut: the next call reads whole");
}

static void test_netsim_body_corrupt(void) {
  if (!fh_present("netsim")) return;
  FaultReply reply = { 200, true };
  FhHarness h = fault_harness(&reply, cmap(1, "corrupt", cmap(2, "at", v_num(6), "times",
    v_num(2))), NULL);
  char flipped[10];
  memcpy(flipped, "abcdefghij", 10);
  flipped[6] = (char)(flipped[6] ^ 0xff);
  int64_t status = 0;
  char code[64];
  for (int i = 0; i < 2; i++) {
    voxgig_value* got = fault_call(&h, true, &status, code, sizeof(code));
    CHECK(read_is(got, flipped, 10) && '\0' == code[0], "netsim corrupt: byte 6 flipped");
  }
  voxgig_value* got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK(read_is(got, "abcdefghij", 10), "netsim corrupt: the third reads whole");
}

static voxgig_value* SLEPT_MS = NULL;

static voxgig_value* record_ms(void* ud, voxgig_value* ms) {
  (void)ud;
  voxgig_list_push(voxgig_as_list(SLEPT_MS), voxgig_retain(ms));
  return v_undef();
}

static void test_netsim_body_stall(void) {
  if (!fh_present("netsim")) return;
  SLEPT_MS = v_list();
  FaultReply reply = { 200, true };
  FhHarness h = fault_harness(&reply, cmap(1, "stall", cmap(2, "after", v_num(3), "ms",
    v_num(250))), vfn(record_ms, NULL));
  int64_t status = 0;
  char code[64];
  voxgig_value* got = fault_call(&h, true, &status, code, sizeof(code));
  voxgig_list* slept = voxgig_as_list(SLEPT_MS);
  CHECK(read_is(got, "abcdefghij", 10), "netsim stall: whole");
  CHECK(1 == slept->len && 250 == to_int(slept->items[0]), "netsim stall: sleep called with [250]");
}

static void test_netsim_body_untouched(void) {
  if (!fh_present("netsim")) return;
  int64_t status = 0;
  char code[64];
  FaultReply missing = { 404, true };
  FhHarness h = fault_harness(&missing, cmap(1, "cut", cmap(1, "after", v_num(1))), NULL);
  voxgig_value* got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK(read_is(got, "abcdefghij", 10) && '\0' == code[0], "netsim cut: a 404 is untouched");
  FaultReply bare = { 200, false };
  h = fault_harness(&bare, cmap(1, "cut", cmap(1, "after", v_num(1))), NULL);
  got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK(read_is(got, "", 0) && '\0' == code[0], "netsim cut: a 200 without a body is untouched");
}

// H38: no transfer, the same answer back; `times: -1` counts as 1.
static void test_netsim_body_transfer_only(void) {
  if (!fh_present("netsim")) return;
  FaultReply reply = { 200, true };
  FhHarness h = fault_harness(&reply, cmap(1, "cut", cmap(2, "after", v_num(2), "times",
    v_num(-1))), NULL);
  int64_t status = 0;
  char code[64];
  voxgig_value* got = fault_call(&h, false, &status, code, sizeof(code));
  CHECK(read_is(got, "abcdefghij", 10) && '\0' == code[0], "H38: no transfer, untouched");
  got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK(read_is(got, "ab", 2), "H38: a transfer is cut after 2");
  CHECK_STR_EQ(code, "netsim_cut", "H38: netsim_cut");
  got = fault_call(&h, true, &status, code, sizeof(code));
  CHECK(read_is(got, "abcdefghij", 10) && '\0' == code[0], "H38: times -1 counts as 1");
}

// =============================================================================
// retry
// =============================================================================

static void test_retry_retries_transient_then_succeeds(void) {
  if (!fh_present("retry,netsim")) return;
  FhClock clock = fh_clock_new();
  Feature* nf = feature_netsim_new();
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {
    {nf, cmap(2, "failTimes", v_num(2), "failStatus", v_num(503))},
    {rf, cmap(4, "retries", v_num(3), "minDelay", v_num(10), "jitter", v_bool(false),
              "sleep", fh_sleep_fn(&clock))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  FhOpResult res = fh_op(&h, op_load());
  CHECK(res.ok, "retry transient: expected success after retries");
  CHECK_INT_EQ(fh_track_int(rf, "attempts"), 2, "retry transient: 2 retries");
}

static void test_retry_gives_up_after_budget(void) {
  if (!fh_present("retry,netsim")) return;
  FhClock clock = fh_clock_new();
  Feature* nf = feature_netsim_new();
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {
    {nf, cmap(2, "failTimes", v_num(9), "failStatus", v_num(500))},
    {rf, cmap(4, "retries", v_num(2), "minDelay", v_num(1), "jitter", v_bool(false),
              "sleep", fh_sleep_fn(&clock))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  FhOpResult res = fh_op(&h, op_load());
  CHECK_INT_EQ(res.result->status, 500, "retry budget: final 500");
}

static voxgig_value* rep_503_then_ok(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)fd; (void)ctx; *e = NULL;
  return fh_response(n <= *(const int*)ud ? 503 : 200, v_map(), v_undef());
}

static void test_retry_keeps_the_last_max_records(void) {
  if (!fh_present("retry")) return;
  for (size_t i = 0; i < N_MAX_CASES; i++) {
    MaxCase c = MAX_CASES[i];
    FhClock clock = fh_clock_new();
    Fetcher* srv = fh_recorder(rep_503_then_ok, &c.records, NULL);
    Feature* f = feature_retry_new();
    FhFeat feats[] = {{f, with_max(c, cmap(5, "retries", v_num(c.records), "minDelay", v_num(1),
                                          "factor", v_num(1), "jitter", v_bool(false),
                                          "sleep", fh_sleep_fn(&clock)))}};
    FhHarness h = fh_make(srv, feats, 1);
    CHECK(fh_op(&h, op_load()).ok, "retry max: expected success after the retries");
    CHECK_INT_EQ(fh_track_int(f, "attempts"), c.records, "retry max: every retry is counted");
    CHECK_INT_EQ(fh_track_int(f, "retries"), c.kept, "retry max: the records kept");
    if (0 < c.kept) {
      CHECK_INT_EQ(to_int(oldest(f, "attempt")), 2, "retry max: the oldest record went first");
    }
  }
}

static void test_retry_does_not_retry_non_retryable_status(void) {
  if (!fh_present("retry")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_404, NULL, &calls);
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {{rf, cmap(2, "retries", v_num(3), "minDelay", v_num(0))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(rec_count(calls), 1, "retry 404: expected 1 call");
}

static void test_retry_retries_transport_error_then_returns_it(void) {
  if (!fh_present("retry")) return;
  FhClock clock = fh_clock_new();
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_boom, NULL, &calls);
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {{rf, cmap(4, "retries", v_num(2), "minDelay", v_num(1),
                             "jitter", v_bool(false), "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK(!res.ok, "retry transport error: expected failure");
  CHECK_INT_EQ(rec_count(calls), 3, "retry transport error: 3 attempts");
}

static void test_retry_a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is(void) {
  if (!fh_present("retry")) return;
  struct { char* code; int sent, records, ms; } cases[] = {
    {"fetch_getonly_block", 1, 0, 0}, {"fetch_no_transport", 1, 0, 0}, {"fetch_tls", 1, 0, 0},
    {"hmac_secret", 1, 0, 0}, {"request_aborted", 1, 0, 0},
    {"timeout", 3, 2, 3}, {"netsim_conn", 3, 2, 3}, {"custom", 3, 2, 3},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    FhClock clock = fh_clock_new();
    voxgig_value* calls;
    Fetcher* srv = fh_recorder(rep_fails, cases[i].code, &calls);
    Feature* rf = feature_retry_new();
    FhFeat feats[] = {{rf, cmap(4, "retries", v_num(2), "minDelay", v_num(1),
                               "jitter", v_bool(false), "sleep", fh_sleep_fn(&clock))}};
    FhHarness h = fh_make(srv, feats, 1);
    CHECK(!fh_op(&h, op_load()).ok, cases[i].code);
    CHECK_INT_EQ(rec_count(calls), cases[i].sent, cases[i].code);
    CHECK_INT_EQ(fh_track_int(rf, "retries"), cases[i].records, cases[i].code);
    CHECK_INT_EQ(fh_t(&clock), cases[i].ms, cases[i].code);
  }
}

#if defined(_WIN32)
#define UNSENT "fetch_no_transport"
#else
#define UNSENT "fetch_tls"
#endif

static void test_retry_a_fingerprint_that_is_none_is_refused_once(void) {
  if (!fh_present("retry")) return;
  FhClock clock = fh_clock_new();
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(cmap(4, "base", v_str("https://127.0.0.1:1"),
    "auth", cmap(1, "active", v_bool(false)), "tls", cmap(1, "fingerprint", v_str("none")),
    "feature", cmap(1, "retry", cmap(2, "active", v_bool(true), "sleep", fh_sleep_fn(&clock))))), &err);
  CHECK(NULL != sdk && NULL == err, "the client is made");
  if (NULL == sdk) return;
  utility_fetch(sdk_get_utility(sdk), sdk_get_root_ctx(sdk), "https://127.0.0.1:1/w",
    cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  CHECK_STR_EQ(NULL == err ? NULL : err->code, UNSENT, "a fingerprint that is none");
  CHECK_INT_EQ(fh_t(&clock), 0, "a fingerprint that is none: ms waited");
}

static void test_retry_record_masks_a_secret_its_error_quotes(void) {
  if (!fh_present("retry")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_quotes_secret, NULL, &calls);
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {{rf, cmap(2, "retries", v_num(1), "minDelay", v_num(0))}};
  FhHarness h = fh_make_opts(cmap(1, "clean", cmap(1, "values", clist(1, v_str(RETRY_SECRET)))),
                             srv, feats, 1);
  fh_op(&h, op_load());
  CHECK_STR_EQ(get_str(getp(feature_track(rf), "oldest"), "error"),
               "no answer from http://h.test/item?key=[redacted]", "retry record: the secret is masked");
}

static void test_retry_retries_nil_transport_result(void) {
  if (!fh_present("retry")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_nil_then_ok, NULL, &calls);
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {{rf, cmap(2, "retries", v_num(3), "minDelay", v_num(0))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK(res.ok, "retry nil result: expected success");
  CHECK_INT_EQ(rec_count(calls), 2, "retry nil result: 2 attempts");
}

static void test_retry_honours_server_retry_after(void) {
  if (!fh_present("retry,netsim")) return;
  FhClock clock = fh_clock_new();
  Feature* nf = feature_netsim_new();
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {
    {nf, cmap(2, "rateLimitTimes", v_num(1), "retryAfter", v_num(2))},
    {rf, cmap(5, "retries", v_num(2), "minDelay", v_num(10), "maxDelay", v_num(60000),
              "jitter", v_bool(false), "sleep", fh_sleep_fn(&clock))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  FhOpResult res = fh_op(&h, op_load());
  CHECK(res.ok, "retry retry-after: expected success");
  CHECK_INT_EQ(fh_t(&clock), 2000, "retry retry-after: 2000ms wait");
}

static void test_retry_inactive_does_not_wrap(void) {
  if (!fh_present("retry")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_503, NULL, &calls);
  Feature* rf = feature_retry_new();
  FhFeat feats[] = {{rf, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(rec_count(calls), 1, "inactive retry: 1 call");
}

// =============================================================================
// timeout (elapsed measured via injectable now which advances on sleep)
// =============================================================================

// A server that "takes" 60ms of virtual time by advancing the shared clock.
static voxgig_value* rep_slow60(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  *(int64_t*)ud += 60; // advance virtual clock 60ms
  return fh_response(200, cmap(1, "ok", v_bool(true)), v_undef());
}

static void test_timeout_slow_request_times_out(void) {
  if (!fh_present("timeout")) return;
  FhClock clock = fh_clock_new();
  Fetcher* srv = fh_recorder(rep_slow60, clock.t, NULL);
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{f, cmap(2, "ms", v_num(10), "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK_STR_EQ(fh_err_code(res.err), "timeout", "timeout: expected timeout error");
  CHECK_INT_EQ(fh_track_int(f, "count"), 1, "timeout: 1 timeout recorded");
}

static void test_timeout_fast_request_passes(void) {
  if (!fh_present("timeout")) return;
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{f, cmap(1, "ms", v_num(1000))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "timeout fast: expected success");
}

static void test_timeout_ms_zero_disables(void) {
  if (!fh_present("timeout")) return;
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{f, cmap(1, "ms", v_num(0))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "timeout ms=0: expected success");
}

static void test_timeout_inactive_does_not_wrap(void) {
  if (!fh_present("timeout")) return;
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "timeout inactive: expected success");
}

// The transport saw the deadline lapse before the feature's clock moved.
static voxgig_value* rep_deadline(void* ud, int64_t n, voxgig_value* fd, Context* ctx,
                                  PNError** e) {
  (void)ud; (void)n; (void)fd;
  *e = request_timeout_error(ctx, 10);
  return NULL;
}

static voxgig_value* rep_idle(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd;
  *e = transfer_timeout_error(ctx, "idle", 1000);
  return NULL;
}

static void test_timeout_records_reported_lapse(void) {
  if (!fh_present("timeout")) return;
  FhClock clock = fh_clock_new();
  Fetcher* srv = fh_recorder(rep_deadline, NULL, NULL);
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{f, cmap(2, "ms", v_num(10), "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK_STR_EQ(fh_err_code(res.err), "timeout", "timeout: a reported lapse fails timeout");
  CHECK_INT_EQ(fh_track_int(f, "count"), 1, "timeout: a reported lapse is recorded");
}

static void test_timeout_leaves_transfer_lapse(void) {
  if (!fh_present("timeout")) return;
  FhClock clock = fh_clock_new();
  Fetcher* srv = fh_recorder(rep_idle, NULL, NULL);
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{f, cmap(2, "ms", v_num(10), "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "count"), 0, "timeout: a transfer's idle lapse is not recorded");
}

// Waits for its signal, and not for ever, and fails.
static voxgig_value* rep_until_done(void* ud, int64_t n, voxgig_value* fd, Context* ctx,
                                    PNError** e) {
  (void)n;
  *(int*)ud += 1;
  int64_t began = monotonic_ms();
  while (!signal_cancelled(getp(fd, "signal")) && monotonic_ms() - began < 5000) sleep_ms(5);
  *e = context_make_error(ctx, "fetch_transport", "the request was ended");
  return NULL;
}

static void test_timeout_a_deadline_ends_the_retry_beneath_it(void) {
  if (!fh_present("timeout") || !fh_present("retry")) return;
  int asked = 0;
  Feature* f = feature_timeout_new();
  FhFeat feats[] = {{feature_retry_new(), cmap(1, "minDelay", v_num(1))},
                    {f, cmap(1, "ms", v_num(30))}};
  FhHarness h = fh_make(fh_recorder(rep_until_done, &asked, NULL), feats, 2);
  CHECK_STR_EQ(fh_err_code(fh_op(&h, op_load()).err), "timeout", "timeout over retry: its error");
  CHECK_INT_EQ(asked, 1, "timeout over retry: one request");
  CHECK_INT_EQ(fh_track_int(f, "count"), 1, "timeout over retry: one timeout recorded");
}

// =============================================================================
// ratelimit
// =============================================================================

static void test_ratelimit_throttles_once_burst_spent(void) {
  if (!fh_present("ratelimit")) return;
  FhClock clock = fh_clock_new();
  Feature* f = feature_ratelimit_new();
  FhFeat feats[] = {{f, cmap(4, "rate", v_num(1), "burst", v_num(2),
                            "now", fh_now_fn(&clock), "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  fh_op(&h, op_load());
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "throttled"), 1, "ratelimit: 1 throttle");
  CHECK(fh_t(&clock) > 0, "ratelimit: clock advanced while throttled");
}

static void test_ratelimit_burst_defaults_to_rate_and_refills(void) {
  if (!fh_present("ratelimit")) return;
  FhClock clock = fh_clock_new();
  Feature* f = feature_ratelimit_new();
  FhFeat feats[] = {{f, cmap(3, "rate", v_num(2), "now", fh_now_fn(&clock),
                            "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  fh_op(&h, op_load());
  fh_advance(&clock, 1000); // refill
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "throttled"), 0, "ratelimit refill: no throttling");
}

static void test_ratelimit_inactive_does_not_wrap(void) {
  if (!fh_present("ratelimit")) return;
  Feature* f = feature_ratelimit_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "ratelimit inactive: expected success");
  CHECK_INT_EQ(fh_track_int(f, "throttled"), 0, "ratelimit inactive: 0 throttled");
}

// =============================================================================
// cache
// =============================================================================

static FhOpSpec op_load_path(const char* path) {
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "load"; o.path = path; return o;
}

// ---- cancel ---------------------------------------------------------------

// A signal that answers true soon after the call starts ends each wait at
// once, and the call fails as request_aborted. The harness runs on one thread,
// so the signal reads the clock where a caller's would read a flag another
// thread sets.
static voxgig_value* after_deadline(void* ud, voxgig_value* arg) {
  (void)arg;
  return v_bool(now_ms() >= *(int64_t*)ud);
}

static FhOpSpec op_cancelled(int64_t* deadline) {
  *deadline = now_ms() + 50;
  FhOpSpec o = op_load();
  o.ctrl = cmap(1, "signal", vfn(after_deadline, deadline));
  return o;
}

static void check_aborted(FhOpResult res, int64_t started, const char* what) {
  CHECK(!res.ok, what);
  CHECK_STR_EQ(fh_err_code(res.err), "request_aborted", what);
  CHECK(now_ms() - started < 5000, what);
}

static void test_cancel_ends_the_retry_backoff(void) {
  if (!fh_present("retry")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_503, NULL, &calls);
  FhFeat feats[] = {{feature_retry_new(), cmap(4, "retries", v_num(3), "minDelay", v_num(20000),
                                              "maxDelay", v_num(20000), "jitter", v_bool(false))}};
  FhHarness h = fh_make(srv, feats, 1);
  int64_t deadline;
  int64_t started = now_ms();
  check_aborted(fh_op(&h, op_cancelled(&deadline)), started, "cancel retry: request_aborted at once");
  CHECK_INT_EQ(rec_count(calls), 1, "cancel retry: expected 1 call");
}

static void test_cancel_ends_the_netsim_latency(void) {
  if (!fh_present("netsim")) return;
  FhFeat feats[] = {{feature_netsim_new(), cmap(1, "latency", v_num(20000))}};
  FhHarness h = fh_make(NULL, feats, 1);
  int64_t deadline;
  int64_t started = now_ms();
  check_aborted(fh_op(&h, op_cancelled(&deadline)), started, "cancel netsim: request_aborted at once");
}

static void test_cancel_ends_the_ratelimit_wait(void) {
  if (!fh_present("ratelimit")) return;
  FhFeat feats[] = {{feature_ratelimit_new(), cmap(2, "rate", v_num(0.05), "burst", v_num(1))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "cancel ratelimit: the first call has a token");
  int64_t deadline;
  int64_t started = now_ms();
  check_aborted(fh_op(&h, op_cancelled(&deadline)), started, "cancel ratelimit: request_aborted at once");
}

static void test_cancel_signal_reads_its_flag(void) {
  volatile int flag = 0;
  voxgig_value* signal = cancel_signal(&flag);
  CHECK(!signal_cancelled(signal), "cancel_signal: not cancelled while the flag is clear");
  flag = 1;
  CHECK(signal_cancelled(signal), "cancel_signal: cancelled once the flag is set");
}

static void test_cache_serves_repeated_read_from_cache(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult a = fh_op(&h, op_load_path("/w/1"));
  FhOpResult b = fh_op(&h, op_load_path("/w/1"));
  CHECK_INT_EQ(rec_count(calls), 1, "cache: 1 network call");
  CHECK(v_eq(a.data, b.data), "cache: identical cached data");
  CHECK_INT_EQ(fh_track_int(f, "hit"), 1, "cache: 1 hit");
}

static void test_cache_does_not_cache_non_get(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o1; memset(&o1, 0, sizeof(o1)); o1.op = "create"; o1.path = "/w";
  fh_op(&h, o1);
  fh_op(&h, o1);
  CHECK_INT_EQ(rec_count(calls), 2, "cache non-GET: 2 calls");
}

static void test_cache_does_not_cache_non_2xx(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_500, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_path("/w"));
  fh_op(&h, op_load_path("/w"));
  CHECK_INT_EQ(rec_count(calls), 2, "cache non-2xx: 2 calls");
  CHECK_INT_EQ(fh_track_int(f, "bypass"), 2, "cache non-2xx: 2 bypasses");
}

static voxgig_value* rep_text(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_texted((const char*)ud, v_undef());
}

static char* compact(voxgig_value* v) { return voxgig_jsonify(v, cmap(1, "indent", v_num(0))); }

// Changes an answer where a later one would show it: at its top and below it.
static void change(voxgig_value* data) {
  setp(voxgig_getelem(getp(data, "list"), v_int(1), v_undef()), "deep", v_str("changed"));
  setp(data, "id", v_str("changed"));
}

static void test_cache_each_answer_has_a_body_of_its_own(void) {
  if (!fh_present("cache")) return;
  const char* text = "{\"id\":\"w1\",\"list\":[1,{\"deep\":true}],\"whole\":3,\"part\":1.5,"
                     "\"none\":null,\"empty\":[],\"bare\":{}}";
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_text, (void*)text, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult answers[2];
  for (int n = 0; n < 2; n++) answers[n] = fh_op(&h, op_load_path("/w/1"));
  for (int n = 0; n < 2; n++) {
    CHECK_STR_EQ(compact(answers[n].data), text, "cache own body: the answer");
    change(answers[n].data);
    CHECK_STR_EQ(compact(fh_op(&h, op_load_path("/w/1")).data), text,
                 "cache own body: a change to one answer reached a later one");
  }
  CHECK_INT_EQ(rec_count(calls), 1, "cache own body: 1 call");
  CHECK(v_str_eq(answers[1].ctx->response->body, text), "cache own body: the text of a hit");
  // An entry counts the values it holds beside its text.
  CHECK_INT_EQ(fh_track_int(f, "size"), strlen(text), "cache own body: the entry is the text alone");
}

static voxgig_value* rep_marked(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  voxgig_value* res = fh_texted("{\"id\":\"w1\"}", v_undef());
  setp(res, "body", v_str((const char*)ud));
  return res;
}

static void test_cache_a_byte_order_mark_stays_in_the_text_alone(void) {
  if (!fh_present("cache")) return;
  const char* text = "\xEF\xBB\xBF{\"id\":\"w1\"}";
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_marked, (void*)text, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
  FhHarness h = fh_make(srv, feats, 1);
  for (int n = 0; n < 2; n++) {
    FhOpResult answer = fh_op(&h, op_load_path("/w/1"));
    CHECK_STR_EQ(compact(answer.data), "{\"id\":\"w1\"}", "cache marked: the answer");
    CHECK(v_str_eq(answer.ctx->response->body, text), "cache marked: the text");
  }
  CHECK_INT_EQ(rec_count(calls), 1, "cache marked: 1 call");
  CHECK_INT_EQ(fh_track_int(f, "size"), strlen(text), "cache marked: the entry is the text alone");
}

typedef struct {
  voxgig_value* seed;
  const char* text;
} Seeded;

static voxgig_value* rep_seeded(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  Seeded* s = (Seeded*)ud;
  voxgig_value* res = fh_response(200, s->seed, v_undef());
  setp(res, "body", v_str(s->text));
  return res;
}

static voxgig_value* seed_made(void) {
  return cmap(3, "id", v_str("w1"), "moons", v_num(3), "list",
              clist(2, v_num(1), cmap(1, "deep", v_bool(true))));
}

// Read from its text, each number would be an integer.
static void test_cache_values_come_back_as_the_transport_gave_them(void) {
  if (!fh_present("cache")) return;
  const char* texts[] = {"not-used", "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}"};
  for (int i = 0; i < 2; i++) {
    Seeded s = {seed_made(), texts[i]};
    voxgig_value* calls;
    FhFeat feats[] = {{feature_cache_new(), cmap(1, "ttl", v_num(10000))}};
    FhHarness h = fh_make(fh_recorder(rep_seeded, &s, &calls), feats, 1);
    for (int n = 0; n < 2; n++) {
      voxgig_value* seen = fh_op(&h, op_load_path("/w/1")).data;
      CHECK(v_eq(seen, seed_made()), "cache values: the answer");
      CHECK(voxgig_is_double(getp(seen, "moons")), "cache values: the number keeps its type");
      change(seen);
      CHECK(v_eq(s.seed, seed_made()), "cache values: a change reached the transport's own value");
    }
    setp(s.seed, "id", v_str("theirs"));
    CHECK(v_eq(fh_op(&h, op_load_path("/w/1")).data, seed_made()),
          "cache values: the entry holds the transport's own value");
    CHECK_INT_EQ(rec_count(calls), 1, "cache values: 1 call");
  }
}

static voxgig_value* renamed(void* ud, voxgig_value* arg) {
  (void)arg;
  voxgig_value* data = call_json((voxgig_value*)ud);
  setp(data, "name", v_str("ours"));
  return data;
}

static voxgig_value* rep_changed(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  voxgig_value* res = fh_texted("{\"id\":\"w1\",\"name\":\"theirs\"}", v_undef());
  if (0 == *(const int*)ud) {
    setp(call_json(getp(res, "json")), "name", v_str("ours"));
  } else if (1 == *(const int*)ud) {
    setp(res, "json", vfn(renamed, getp(res, "json")));
  } else {
    setp(res, "json", json_thunk(cmap(2, "id", v_str("w1"), "name", v_str("ours"))));
  }
  return res;
}

static void test_cache_keeps_what_a_wrapper_beneath_it_changed(void) {
  if (!fh_present("cache")) return;
  static const char* WAYS[] = {"cache wrapper: changed in place", "cache wrapper: changed in place, once read",
                               "cache wrapper: its own json"};
  for (int i = 0; i < 3; i++) {
    voxgig_value* calls;
    FhFeat feats[] = {{feature_cache_new(), cmap(1, "ttl", v_num(10000))}};
    FhHarness h = fh_make(fh_recorder(rep_changed, &i, &calls), feats, 1);
    for (int n = 0; n < 2; n++) {
      CHECK_STR_EQ(get_str(fh_op(&h, op_load_path("/w/1")).data, "name"), "ours", WAYS[i]);
    }
    CHECK_INT_EQ(rec_count(calls), 1, "cache wrapper: 1 call");
  }
}

static voxgig_value* rep_unread(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  voxgig_value* res = fh_response(200, v_undef(), v_undef());
  voxgig_value* body = v_str("unread");
  setp(res, "json", text_thunk(body, (voxgig_value*)ud));
  setp(res, "body", body);
  return res;
}

// The text is no JSON, so that a reading of it shows.
static void test_cache_a_miss_takes_the_value_the_transport_read_and_reads_no_text(void) {
  if (!fh_present("cache")) return;
  voxgig_value* value = cmap(1, "id", v_str("w1"));
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
  FhHarness h = fh_make(fh_recorder(rep_unread, value, NULL), feats, 1);
  CHECK(value == fh_op(&h, op_load_path("/w/1")).data, "cache miss: the value was copied");
  CHECK_INT_EQ(fh_track_int(f, "size"), strlen("unread"), "cache miss: the entry is the text alone");
}

typedef struct {
  voxgig_value* data;
  int reads;
} Counted;

static voxgig_value* counted_read(void* ud, voxgig_value* arg) {
  (void)arg;
  ((Counted*)ud)->reads++;
  return v_share(((Counted*)ud)->data);
}

static voxgig_value* rep_same(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  return (voxgig_value*)ud;
}

static char* quoted(int size) {
  char* s = (char*)malloc((size_t)size + 1);
  memset(s, 'x', (size_t)size);
  s[0] = s[size - 1] = '"';
  s[size] = '\0';
  return s;
}

static void test_cache_hands_on_unread_what_it_will_not_store(void) {
  if (!fh_present("cache")) return;
  struct {
    const char* what;
    voxgig_value* res;
    int reads;
  } cases[] = {
    {"cache unread: a text over the bound", fh_texted(quoted(101), v_undef()), 0},
    {"cache unread: no lifetime",
     fh_texted("\"x\"", cmap(1, "cache-control", v_str("no-store"))), 0},
    // How long values are shows only once they are read.
    {"cache unread: values over the bound", fh_response(200, json_parse(quoted(101)), v_undef()), 1},
  };
  for (size_t i = 0; i < 3; i++) {
    Counted c = {call_json(getp(cases[i].res, "json")), 0};
    setp(cases[i].res, "json", vfn(counted_read, &c));
    Feature* f = feature_cache_new();
    FhFeat feats[] = {{f, cmap(2, "ttl", v_num(10000), "size", cmap(1, "max", v_num(100)))}};
    FhHarness h = fh_make(fh_recorder(rep_same, cases[i].res, NULL), feats, 1);
    PNError* err = NULL;
    voxgig_value* out = h.utility->fetcher->fn(h.utility->fetcher, h.rootctx, "http://api.test/w/1",
                                              cmap(1, "method", v_str("GET")), &err);
    CHECK(NULL == err, cases[i].what);
    CHECK_INT_EQ(c.reads, cases[i].reads, cases[i].what);
    CHECK(v_eq(call_json(getp(out, "json")), c.data), cases[i].what);
    CHECK_INT_EQ(fh_track_int(f, "bypass"), 1, cases[i].what);
    CHECK_INT_EQ(fh_track_int(f, "size"), 0, cases[i].what);
  }
}

static voxgig_value* rep_linked(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  char text[64];
  snprintf(text, sizeof(text), "{\"url\":\"https://files.example.test/e1?sig=%d\"}", (int)n);
  return fh_texted(text, v_undef());
}

static const char* link_of(FhHarness* h, voxgig_value* point) {
  FhOpSpec o = op_load_path("/episode/e1/audio-link");
  o.point = point;
  return get_str(fh_op(h, o).data, "url");
}

static void test_cache_asks_each_time_for_an_answer_that_hands_out_a_link(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_linked, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  voxgig_value* linked = cmap(1, "links", clist(1,
    cmap(3, "url", v_str("url"), "slot", v_str("audio"), "dir", v_str("read"))));
  CHECK_STR_EQ(link_of(&h, linked), "https://files.example.test/e1?sig=1", "cache link: the first");
  CHECK_STR_EQ(link_of(&h, linked), "https://files.example.test/e1?sig=2",
               "cache link: a stored link was handed out");
  CHECK_INT_EQ(fh_track_int(f, "bypass"), 2, "cache link: passed by");
  CHECK_INT_EQ(fh_track_int(f, "size"), 0, "cache link: total");

  // Another point's answer is stored as before.
  const char* stored = link_of(&h, v_map());
  CHECK_STR_EQ(link_of(&h, v_map()), stored, "cache link: another point's answer");
  CHECK_INT_EQ(rec_count(calls), 3, "cache link: requests");
}

static int sized(const char* path) {
  return 0 == strcmp(path, "/large") ? 90 : 0 == strcmp(path, "/over") ? 101 : 40;
}

static voxgig_value* sized_fetch(Fetcher* self, Context* ctx, const char* url, voxgig_value* fd,
                                 PNError** e) {
  (void)ctx; (void)fd; *e = NULL;
  (*(int*)self->state)++;
  return fh_texted(quoted(sized(url + strlen("http://api.test"))), v_undef());
}

static void test_cache_bounds_the_text_of_the_store(void) {
  if (!fh_present("cache")) return;
  static const struct {
    const char* path;
    int calls;
    int total;
  } steps[] = {
    {"/a", 1, 40}, {"/b", 2, 80},
    // The oldest goes, and the two newest stay.
    {"/c", 3, 80}, {"/b", 3, 80}, {"/c", 3, 80},
    // Longer than the bound by itself: handed on whole, and nothing goes.
    {"/over", 4, 80}, {"/b", 4, 80},
    {"/large", 5, 90}, {"/large", 5, 90}, {"/b", 6, 40},
  };
  int calls = 0;
  Fetcher srv = {sized_fetch, &calls};
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(2, "ttl", v_num(10000), "size", cmap(1, "max", v_num(100)))}};
  FhHarness h = fh_make(&srv, feats, 1);
  for (size_t i = 0; i < sizeof(steps) / sizeof(steps[0]); i++) {
    voxgig_value* data = fh_op(&h, op_load_path(steps[i].path)).data;
    CHECK_INT_EQ(strlen(compact(data)), sized(steps[i].path), "cache size.max: the answer is whole");
    CHECK_INT_EQ(calls, steps[i].calls, "cache size.max: calls");
    CHECK_INT_EQ(fh_track_int(f, "size"), steps[i].total, "cache size.max: total");
  }
  CHECK_INT_EQ(fh_track_int(f, "bypass"), 1, "cache size.max: 1 bypass");
}

static voxgig_value* rep_numbered(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  char text[32];
  snprintf(text, sizeof(text), "\"%lld\"", (long long)n);
  return 9 == n ? fh_response(500, v_undef(), v_undef()) : fh_texted(text, v_undef());
}

static void test_cache_a_max_of_zero_or_below_stores_nothing(void) {
  if (!fh_present("cache")) return;
  for (int max = 0; -1 <= max; max--) {
    Feature* f = feature_cache_new();
    FhFeat feats[] = {{f, cmap(1, "max", v_num(max))}};
    FhHarness h = fh_make(fh_recorder(rep_numbered, NULL, NULL), feats, 1);
    CHECK_STR_EQ(compact(fh_op(&h, op_load()).data), "\"1\"", "cache max 0 or below: the first read");
    CHECK_STR_EQ(compact(fh_op(&h, op_load()).data), "\"2\"", "cache max 0 or below: the second read");
    CHECK_INT_EQ(fh_track_int(f, "hit"), 0, "cache max 0 or below: hits");
    CHECK_INT_EQ(fh_track_int(f, "miss"), 0, "cache max 0 or below: misses");
    CHECK_INT_EQ(fh_track_int(f, "bypass"), 2, "cache max 0 or below: passed by");
    CHECK_INT_EQ(fh_track_int(f, "size"), 0, "cache max 0 or below: total");
  }
}

static void test_cache_an_entry_gives_its_text_back(void) {
  if (!fh_present("cache")) return;
  static const struct {
    const char* op;
    const char* path;
    int wait;
    int total;
  } steps[] = {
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
  FhClock clock = fh_clock_new();
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(3, "ttl", v_num(10000), "max", v_num(2), "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(fh_recorder(rep_numbered, NULL, NULL), feats, 1);
  for (size_t i = 0; i < sizeof(steps) / sizeof(steps[0]); i++) {
    char what[64];
    snprintf(what, sizeof(what), "cache total: %s %s", steps[i].op, steps[i].path);
    fh_advance(&clock, steps[i].wait);
    FhOpSpec o = op_load_path(steps[i].path);
    o.op = steps[i].op;
    fh_op(&h, o);
    CHECK_INT_EQ(fh_track_int(f, "size"), steps[i].total, what);
  }
}

static voxgig_value* rep_audio(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  voxgig_value* res = fh_response(200, v_undef(), cmap(1, "content-type", v_str("audio/wav")));
  voxgig_list_push(voxgig_as_list((voxgig_value*)ud), res);
  return res;
}

static Response* handed(FhOpResult r) { return NULL == r.ctx ? NULL : r.ctx->response; }

// The response's headers are the transport's own map; a rebuilt copy has another.
static bool handed_is(FhOpResult r, voxgig_value* sent, size_t i) {
  voxgig_list* l = voxgig_as_list(sent);
  return NULL != handed(r) && i < l->len && handed(r)->headers == getp(l->items[i], "headers");
}

static void test_cache_passes_other_than_json_by_unread(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  voxgig_value* sent = voxgig_new_list();
  Fetcher* srv = fh_recorder(rep_audio, sent, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult a = fh_op(&h, op_load_path("/w/1/audio"));
  FhOpResult b = fh_op(&h, op_load_path("/w/1/audio"));
  CHECK_INT_EQ(rec_count(calls), 2, "cache audio: the body was stored");
  CHECK(handed_is(a, sent, 0), "cache audio: the cache handed on a copy it had read");
  CHECK(handed_is(b, sent, 1), "cache audio: the cache handed on a copy it had read");
  CHECK_INT_EQ(fh_track_int(f, "bypass"), 2, "cache audio: 2 bypasses");
}

static void test_cache_refetches_after_ttl(void) {
  if (!fh_present("cache")) return;
  FhClock clock = fh_clock_new();
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(2, "ttl", v_num(1000), "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_path("/w"));
  fh_advance(&clock, 1500);
  fh_op(&h, op_load_path("/w"));
  CHECK_INT_EQ(rec_count(calls), 2, "cache ttl expiry: 2 calls");
}

static void test_cache_evicts_oldest_past_max(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(2, "ttl", v_num(10000), "max", v_num(1))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_path("/a"));
  fh_op(&h, op_load_path("/b")); // evicts /a
  fh_op(&h, op_load_path("/a")); // miss again
  CHECK_INT_EQ(rec_count(calls), 3, "cache evict: 3 calls");
}

static void test_cache_inactive_does_not_wrap(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_path("/x"));
  fh_op(&h, op_load_path("/x"));
  CHECK_INT_EQ(rec_count(calls), 2, "cache inactive: 2 calls");
}

uint64_t feature_cache_siphash24(const uint8_t key[16], const uint8_t* in, size_t len);

// The reference vectors of the SipHash paper: key 00..0f, message 00..len-1.
static void test_cache_siphash_matches_the_reference_vectors(void) {
  if (!fh_present("cache")) return;
  static const struct { size_t len; uint64_t want; } vectors[] = {
    {0, 0x726fdb47dd0e0e31ULL},
    {1, 0x74f839c593dc67fdULL},
    {2, 0x0d6c8009d9a94f5aULL},
    {3, 0x85676696d7fb7e2dULL},
    {4, 0xcf2794e0277187b7ULL},
    {5, 0x18765564cd99a68dULL},
    {6, 0xcbc9466e58fee3ceULL},
    {7, 0xab0200f58b01d137ULL},
    {8, 0x93f5f5799a932462ULL},
    {15, 0xa129ca6149be45e5ULL},
    {16, 0x3f2acc7f57c29bdbULL},
    {63, 0x958a324ceb064572ULL}
  };
  uint8_t key[16], msg[64];
  for (int i = 0; i < 16; i++) key[i] = (uint8_t)i;
  for (int i = 0; i < 64; i++) msg[i] = (uint8_t)i;
  for (size_t i = 0; i < sizeof(vectors) / sizeof(vectors[0]); i++) {
    CHECK(feature_cache_siphash24(key, msg, vectors[i].len) == vectors[i].want, "cache: siphash reference vector");
  }
}

static voxgig_value* rep_control(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, cmap(1, "ok", v_bool(true)),
                     cmap(1, "Cache-Control", v_str((const char*)ud)));
}

static FhOpSpec op_load_headers(const char* path, voxgig_value* headers) {
  FhOpSpec o = op_load_path(path); o.headers = headers; return o;
}

static void test_cache_keys_on_request_headers(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_headers("/w/1", cmap(1, "x-tenant", v_str("tenant-a"))));
  fh_op(&h, op_load_headers("/w/1", cmap(1, "X-Tenant", v_str("tenant-b"))));
  CHECK_INT_EQ(rec_count(calls), 2, "cache tenant header: 2 calls");
  fh_op(&h, op_load_headers("/w/1", cmap(1, "x-tenant", v_str("tenant-b"))));
  CHECK_INT_EQ(rec_count(calls), 2, "cache same headers: still 2 calls");
  for (int i = 0; i < 3; i++) {
    voxgig_value* tenants = clist(2, v_str("a"), v_str(0 == i ? "b" : "c"));
    fh_op(&h, op_load_headers("/w/1", cmap(1, "x-tenant", tenants)));
  }
  CHECK_INT_EQ(rec_count(calls), 4, "cache a list of tenants: one call for each list");
}

static void test_cache_leaves_out_a_header_written_anew_for_each_call(void) {
  if (!fh_present("cache") || !fh_present("clienttrack") || !fh_present("telemetry")) return;
  // Each writer, under names of its own as well, and a header of the caller's.
  struct { Feature* writer; voxgig_value* names; const char* own; } cases[] = {
    {feature_clienttrack_new(), v_map(), "X-Client-Id"},
    {feature_clienttrack_new(), cmap(1, "request", v_str("X-Call")), "X-Request-Id"},
    {feature_telemetry_new(), v_map(), "X-Mine"},
    {feature_telemetry_new(),
     cmap(3, "trace", v_str("X-A"), "span", v_str("X-B"), "parent", v_str("X-C")), "traceparent"},
  };
  const char* mine[] = {NULL, NULL, "a", "b", "b"};
  const int want[] = {1, 1, 2, 3, 3};
  for (int c = 0; c < 4; c++) {
    voxgig_value* calls;
    Fetcher* srv = fh_recorder(NULL, NULL, &calls);
    FhFeat feats[] = {{feature_cache_new(), cmap(1, "ttl", v_num(10000))},
                      {cases[c].writer, cmap(1, "headers", cases[c].names)}};
    FhHarness h = fh_make(srv, feats, 2);
    for (int i = 0; i < 5; i++) {
      fh_op(&h, op_load_headers("/w/1", mine[i] ? cmap(1, cases[c].own, v_str(mine[i])) : v_map()));
      CHECK_INT_EQ(rec_count(calls), want[i], cases[c].own);
    }
  }
}

static void test_cache_idempotency_keys_keep_two_equal_writes_apart(void) {
  if (!fh_present("cache") || !fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  voxgig_value* methods = v_list();
  voxgig_list_push(voxgig_as_list(methods), v_str("GET"));
  voxgig_list_push(voxgig_as_list(methods), v_str("POST"));
  FhFeat feats[] = {{feature_cache_new(), cmap(1, "methods", methods)}, {feature_idempotency_new(), NULL}};
  FhHarness h = fh_make(srv, feats, 2);
  for (int i = 0; i < 2; i++) {
    FhOpSpec o = op_load_path("/w");
    o.op = "create";
    fh_op(&h, o);
  }
  CHECK_INT_EQ(rec_count(calls), 2, "cache: the second write was sent");
}

static void test_cache_a_write_drops_its_collection(void) {
  if (!fh_present("cache")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
  FhHarness h = fh_make(srv, feats, 1);
  const char* paths[] = {"/w/1", "/w", "/w/1/part", "/other/1", "/w/2"};
  for (int i = 0; i < 5; i++) fh_op(&h, op_load_path(paths[i]));
  FhOpSpec w; memset(&w, 0, sizeof(w)); w.op = "update"; w.method = "PUT"; w.path = "/w/1";
  fh_op(&h, w);
  for (int i = 0; i < 5; i++) fh_op(&h, op_load_path(paths[i]));
  CHECK_INT_EQ(rec_count(calls), 9, "cache write: collection refetched");
  CHECK_INT_EQ(fh_track_int(f, "hit"), 2, "cache write: other entity cached");
}

static void test_cache_control_prevents_storing(void) {
  if (!fh_present("cache")) return;
  const char* controls[] = {"no-store", "private", "No-Cache", "max-age=60, private"};
  for (int i = 0; i < 4; i++) {
    voxgig_value* calls;
    Fetcher* srv = fh_recorder(rep_control, (void*)controls[i], &calls);
    Feature* f = feature_cache_new();
    FhFeat feats[] = {{f, cmap(1, "ttl", v_num(10000))}};
    FhHarness h = fh_make(srv, feats, 1);
    fh_op(&h, op_load_path("/w"));
    fh_op(&h, op_load_path("/w"));
    CHECK_INT_EQ(rec_count(calls), 2, controls[i]);
  }
}

static void test_cache_max_age_caps_the_ttl(void) {
  if (!fh_present("cache")) return;
  FhClock clock = fh_clock_new();
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_control, (void*)"max-age=1", &calls);
  Feature* f = feature_cache_new();
  FhFeat feats[] = {{f, cmap(2, "ttl", v_num(10000), "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_path("/w"));
  fh_advance(&clock, 500);
  fh_op(&h, op_load_path("/w"));
  CHECK_INT_EQ(rec_count(calls), 1, "cache max-age: a hit inside max-age");
  fh_advance(&clock, 600);
  fh_op(&h, op_load_path("/w"));
  CHECK_INT_EQ(rec_count(calls), 2, "cache max-age: expired before the ttl");
}

// =============================================================================
// idempotency
// =============================================================================

static void test_idempotency_adds_key_to_mutating_ops(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_idempotency_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create"; o.path = "/w";
  fh_op(&h, o);
  CHECK(!v_is_noval(getp(rec_headers(calls, 0), "Idempotency-Key")),
        "idempotency: key on create");
}

static void test_idempotency_adds_key_by_http_method(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_idempotency_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "act"; o.method = "PUT"; o.path = "/w";
  fh_op(&h, o);
  CHECK(!v_is_noval(getp(rec_headers(calls, 0), "Idempotency-Key")),
        "idempotency: key on PUT");
}

static void test_idempotency_leaves_reads_untouched(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_idempotency_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load_path("/w/1"));
  CHECK(v_is_noval(getp(rec_headers(calls, 0), "Idempotency-Key")),
        "idempotency: no key on load");
}

static void test_idempotency_preserves_caller_key_custom_header(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_idempotency_new();
  FhFeat feats[] = {{f, cmap(1, "header", v_str("X-Idem"))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create"; o.path = "/w";
  o.headers = cmap(1, "X-Idem", v_str("caller-1"));
  fh_op(&h, o);
  CHECK_STR_EQ(get_str(rec_headers(calls, 0), "X-Idem"), "caller-1",
               "idempotency: caller key preserved");
}

static void test_idempotency_injected_keygen(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_idempotency_new();
  FhFeat feats[] = {{f, cmap(1, "keygen", vfn(keygen_K1, NULL))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create"; o.path = "/w";
  fh_op(&h, o);
  CHECK_STR_EQ(get_str(rec_headers(calls, 0), "Idempotency-Key"), "K1",
               "idempotency: injected key");
  voxgig_value* t = feature_track(f);
  CHECK_STR_EQ(get_str(t, "last"), "K1", "idempotency: last==K1");
  CHECK_INT_EQ(to_int(getp(t, "issued")), 1, "idempotency: issued==1");
}

static unsigned drawn_after(unsigned draw) {
  return (draw * 1103515245u + 12345u) & 0xffffffu;
}

// A generator that carries its state from one draw to the next is given away
// by the draws of one key. The compiler chooses the order they are made in.
static void test_idempotency_key_draws_do_not_follow_from_each_other(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  FhFeat feats[] = {{feature_idempotency_new(), v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create"; o.path = "/w";
  fh_op(&h, o);
  const char* key = get_str(rec_headers(calls, 0), "Idempotency-Key");
  unsigned part[4] = {0, 0, 0, 0};
  CHECK(24 == strlen(key) && 24 == strspn(key, "0123456789abcdef") &&
        4 == sscanf(key, "%6x%6x%6x%6x", &part[0], &part[1], &part[2], &part[3]),
        "idempotency: key of 24 hex digits");
  int follows = 0;
  for (int i = 0; i < 3; i++) {
    follows += part[i + 1] == drawn_after(part[i]) || part[i] == drawn_after(part[i + 1]);
  }
  CHECK_INT_EQ(follows, 0, "idempotency: a draw follows from the one before");
}

static void test_idempotency_inactive_is_noop(void) {
  if (!fh_present("idempotency")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_idempotency_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create"; o.path = "/w";
  fh_op(&h, o);
  CHECK(v_is_noval(getp(rec_headers(calls, 0), "Idempotency-Key")),
        "idempotency inactive: no key");
}

// =============================================================================
// rbac
// =============================================================================

static void test_rbac_denies_before_any_call(void) {
  if (!fh_present("rbac")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", cmap(1, "widget.remove", v_str("admin")),
                            "permissions", v_list())}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "remove"; o.path = "/w/1";
  FhOpResult res = fh_op(&h, o);
  CHECK_STR_EQ(fh_err_code(res.err), "rbac_denied", "rbac: denied");
  CHECK_INT_EQ(rec_count(calls), 0, "rbac: no network calls");
  CHECK_INT_EQ(fh_track_int(f, "denied"), 1, "rbac: 1 denial");
}

static void test_rbac_allows_held_permission(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", cmap(1, "widget.remove", v_str("admin")),
                            "permissions", clist(1, v_str("admin")))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "remove"; o.path = "/w/1";
  CHECK(fh_op(&h, o).ok, "rbac: allow held permission");
}

static void test_rbac_op_rule_and_wildcard_grant(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", cmap(1, "load", v_str("read")),
                            "permissions", clist(1, v_str("*")))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "rbac: wildcard grant");
}

static void test_rbac_default_allow_and_deny_true(void) {
  if (!fh_present("rbac")) return;
  Feature* fa = feature_rbac_new();
  FhFeat af[] = {{fa, cmap(1, "permissions", v_list())}};
  FhHarness allow = fh_make(NULL, af, 1);
  CHECK(fh_op(&allow, op_load()).ok, "rbac: default allow");

  Feature* fd = feature_rbac_new();
  FhFeat df[] = {{fd, cmap(2, "deny", v_bool(true), "permissions", v_list())}};
  FhHarness deny = fh_make(NULL, df, 1);
  FhOpResult res = fh_op(&deny, op_load());
  CHECK_STR_EQ(fh_err_code(res.err), "rbac_denied", "rbac: default deny");
}

static void test_rbac_inactive_is_noop(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "active", v_bool(false), "deny", v_bool(true))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK(fh_op(&h, op_load()).ok, "rbac inactive: must not deny");
}

// =============================================================================
// metrics
// =============================================================================

static void test_metrics_counts_ok_and_err_per_op(void) {
  if (!fh_present("metrics,netsim")) return;
  Feature* nf = feature_netsim_new();
  Feature* f = feature_metrics_new();
  FhFeat feats[] = {
    {nf, cmap(2, "failTimes", v_num(1), "failStatus", v_num(500))},
    {f, v_undef()},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  fh_op(&h, op_load());
  fh_op(&h, op_load());
  FhOpSpec ol; memset(&ol, 0, sizeof(ol)); ol.op = "list";
  fh_op(&h, ol);
  voxgig_value* t = feature_track(f);
  voxgig_value* total = getp(t, "total");
  CHECK_INT_EQ(to_int(getp(total, "count")), 3, "metrics total count 3");
  CHECK_INT_EQ(to_int(getp(total, "ok")), 2, "metrics total ok 2");
  CHECK_INT_EQ(to_int(getp(total, "err")), 1, "metrics total err 1");
  voxgig_value* wl = getp(getp(t, "ops"), "widget.load");
  CHECK_INT_EQ(to_int(getp(wl, "count")), 2, "metrics widget.load count 2");
}

static void test_metrics_injected_clock(void) {
  if (!fh_present("metrics")) return;
  FhClock clock = fh_clock_new();
  Feature* f = feature_metrics_new();
  FhFeat feats[] = {{f, cmap(1, "now", fh_now_fn(&clock))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  voxgig_value* total = getp(feature_track(f), "total");
  CHECK_INT_EQ(to_int(getp(total, "count")), 1, "metrics: 1 recorded op");
  CHECK_INT_EQ(to_int(getp(total, "totalMs")), 0, "metrics: 0ms frozen clock");
}

static void test_metrics_inactive_records_nothing(void) {
  if (!fh_present("metrics")) return;
  Feature* f = feature_metrics_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(to_int(getp(getp(feature_track(f), "total"), "count")), 0,
               "metrics inactive: no records");
}

// =============================================================================
// sensitive names: clean masks a value by the name of its field, and an
// operation or an actor is no field, so a name holding a sensitive word
// reaches the sink in full.
// =============================================================================

static void test_sensitive_names_metrics_sink_gets_each_such_operation(void) {
  if (!fh_present("metrics")) return;
  voxgig_value* seen = v_list();
  Feature* f = feature_metrics_new();
  FhFeat feats[] = {{f, cmap(1, "sink", vfn(collect_fn, seen))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o1; memset(&o1, 0, sizeof(o1)); o1.entity = "api_key_scope"; o1.op = "list";
  fh_op(&h, o1);
  FhOpSpec o2; memset(&o2, 0, sizeof(o2)); o2.entity = "token"; o2.op = "load";
  fh_op(&h, o2);
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(seen)), 2, "sensitive names metrics: 2 sink calls");
  voxgig_value* last = voxgig_getelem(seen, v_int(1), v_undef());
  voxgig_value* ops = getp(last, "ops");
  CHECK_INT_EQ(to_int(getp(getp(ops, "api_key_scope.list"), "count")), 1,
               "sensitive names metrics: api_key_scope.list count 1");
  CHECK_INT_EQ(to_int(getp(getp(ops, "token.load"), "count")), 1,
               "sensitive names metrics: token.load count 1");
  CHECK_INT_EQ(to_int(getp(getp(last, "total"), "count")), 2, "sensitive names metrics: total 2");
}

static void test_sensitive_names_cost_sink_gets_each_such_actor_and_operation(void) {
  if (!fh_present("cost")) return;
  voxgig_value* sunk = v_list();
  Feature* f = feature_cost_new();
  FhFeat feats[] = {{f, cmap(2, "unit", v_num(1), "sink", vfn(collect_fn, sunk))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.entity = "api_key_scope"; o.op = "list";
  o.ctrl = cmap(1, "actor", v_str("token-bot"));
  fh_op(&h, o);
  voxgig_value* r0 = voxgig_getelem(sunk, v_int(0), v_undef());
  CHECK_STR_EQ(get_str(r0, "entity"), "api_key_scope", "sensitive names cost: entity");
  CHECK_STR_EQ(get_str(r0, "actor"), "token-bot", "sensitive names cost: actor");
  voxgig_value* t = feature_track(f);
  voxgig_value* op = getp(getp(t, "ops"), "api_key_scope.list");
  CHECK_INT_EQ(to_int(getp(op, "calls")), 1, "sensitive names cost: op calls 1");
  CHECK_INT_EQ(to_int(getp(op, "amount")), 1, "sensitive names cost: op amount 1");
  voxgig_value* actor = getp(getp(t, "actors"), "token-bot");
  CHECK_INT_EQ(to_int(getp(actor, "calls")), 1, "sensitive names cost: actor calls 1");
  CHECK_INT_EQ(to_int(getp(actor, "amount")), 1, "sensitive names cost: actor amount 1");
}

static voxgig_value* rep_priced(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, cmap(1, "ok", v_bool(true)), cmap(1, "x-cost", v_str("1.25")));
}

// Many locales write 1.25 as 1,25, and read 1.25 as 1.
static void test_cost_fractions_have_a_point(void) {
  if (!fh_present("cost")) return;
  Feature* f = feature_cost_new();
  FhFeat feats[] = {{f, cmap(4, "header", v_str("x-cost"), "perUnit", v_num(1), "budget", v_num(2.5),
                            "onBudget", v_str("deny"))}};
  FhHarness h = fh_make(fh_recorder(rep_priced, NULL, NULL), feats, 1);
  fh_op(&h, op_load());
  fh_op(&h, op_load());
  FhOpResult res = fh_op(&h, op_load());
  CHECK_STR_EQ(fh_err_code(res.err), "cost_budget", "cost fractions: the third call is refused");
  CHECK(NULL != res.err &&
          NULL != strstr(res.err->msg, "Cost budget of 2.5 USD is spent (2.5 USD used)"),
        "cost fractions: the refusal names both amounts");
}

// =============================================================================
// telemetry
// =============================================================================

static void test_telemetry_opens_spans_and_propagates_headers(void) {
  if (!fh_present("telemetry")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  voxgig_value* exported = v_list();
  Feature* f = feature_telemetry_new();
  FhFeat feats[] = {{f, cmap(1, "exporter", vfn(collect_fn, exported))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK(res.ok, "telemetry: expected success");
  CHECK_INT_EQ(fh_track_int(f, "spans"), 1, "telemetry: 1 span");
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(exported)), 1, "telemetry: 1 export");
  voxgig_value* span = voxgig_getelem(exported, v_int(0), v_undef());
  voxgig_value* sent = rec_headers(calls, 0);
  CHECK(v_eq(getp(sent, "X-Trace-Id"), getp(span, "traceId")),
        "telemetry: propagated trace id");
  const char* tp = get_str(sent, "traceparent");
  CHECK(tp && strncmp(tp, "00-", 3) == 0 && strlen(tp) >= 3 &&
            strcmp(tp + strlen(tp) - 3, "-01") == 0,
        "telemetry: W3C traceparent shape");
}

static void test_telemetry_records_failed_span(void) {
  if (!fh_present("telemetry,netsim")) return;
  voxgig_value* exported = v_list();
  Feature* nf = feature_netsim_new();
  Feature* f = feature_telemetry_new();
  FhFeat feats[] = {
    {nf, cmap(2, "failTimes", v_num(1), "failStatus", v_num(500))},
    {f, cmap(1, "exporter", vfn(collect_fn, exported))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "spans"), 1, "telemetry fail: 1 span");
  voxgig_value* span = voxgig_getelem(exported, v_int(0), v_undef());
  bool ok = true;
  CHECK(get_bool(span, "ok", &ok) && ok == false, "telemetry fail: span ok=false");
}

static void test_telemetry_injected_idgen_and_clock(void) {
  if (!fh_present("telemetry")) return;
  FhClock clock = fh_clock_new();
  voxgig_value* exported = v_list();
  Feature* f = feature_telemetry_new();
  FhFeat feats[] = {{f, cmap(3, "idgen", vfn(idgen_suffix_X, NULL), "now", fh_now_fn(&clock),
                            "exporter", vfn(collect_fn, exported))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  voxgig_value* span = voxgig_getelem(exported, v_int(0), v_undef());
  CHECK_STR_EQ(get_str(span, "traceId"), "trace-X", "telemetry idgen: traceId");
  CHECK_INT_EQ(to_int(getp(span, "durationMs")), 0, "telemetry clock: 0ms");
}

static void test_telemetry_keeps_the_last_max_spans(void) {
  if (!fh_present("telemetry")) return;
  for (size_t i = 0; i < N_MAX_CASES; i++) {
    MaxCase c = MAX_CASES[i];
    voxgig_value* exported = v_list();
    Feature* f = feature_telemetry_new();
    FhFeat feats[] = {{f, with_max(c, cmap(1, "exporter", vfn(collect_fn, exported)))}};
    FhHarness h = fh_make(NULL, feats, 1);
    for (int n = 1; n <= c.records; n++) {
      char entity[16];
      snprintf(entity, sizeof(entity), "w%d", n);
      FhOpSpec o = op_load();
      o.entity = entity;
      fh_op(&h, o);
    }
    CHECK_INT_EQ(voxgig_list_len(voxgig_as_list(exported)), c.records, "telemetry max: every span is exported");
    CHECK_INT_EQ(fh_track_int(f, "spans"), c.kept, "telemetry max: the spans kept");
    CHECK_INT_EQ(fh_track_int(f, "active"), 0, "telemetry max: no span is open");
    if (0 < c.kept) {
      CHECK(v_str_eq(oldest(f, "name"), "w2.load"), "telemetry max: the oldest span went first");
    }
  }
}

static void test_telemetry_inactive_records_nothing(void) {
  if (!fh_present("telemetry")) return;
  Feature* f = feature_telemetry_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "spans"), 0, "telemetry inactive: no spans");
}

// =============================================================================
// debug
// =============================================================================

static void test_debug_a_max_of_zero_or_below_keeps_nothing(void) {
  if (!fh_present("debug")) return;
  for (int max = 0; -1 <= max; max--) {
    voxgig_value* seen = v_list();
    Feature* f = feature_debug_new();
    FhFeat feats[] = {{f, cmap(2, "max", v_num(max), "onEntry", vfn(collect_fn, seen))}};
    FhHarness h = fh_make(NULL, feats, 1);
    fh_op(&h, op_load());
    fh_op(&h, op_load());
    CHECK_INT_EQ(fh_track_int(f, "entries"), 0, "debug: max 0 or below keeps nothing");
    CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(seen)), 2, "debug: max 0 or below hands both on");
  }
}

static void test_debug_redacts_and_honours_onentry_max(void) {
  if (!fh_present("debug")) return;
  voxgig_value* seen = v_list();
  Feature* f = feature_debug_new();
  FhFeat feats[] = {{f, cmap(2, "max", v_num(1), "onEntry", vfn(collect_fn, seen))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o = op_load();
  o.headers = cmap(1, "authorization", v_str("Bearer secret"));
  fh_op(&h, o);
  FhOpSpec ol; memset(&ol, 0, sizeof(ol)); ol.op = "list";
  fh_op(&h, ol);
  CHECK_INT_EQ(fh_track_int(f, "entries"), 1, "debug: ring buffer capped at 1");
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(seen)), 2, "debug: onEntry for both ops");
  voxgig_value* headers = getp(voxgig_getelem(seen, v_int(0), v_undef()), "headers");
  CHECK_STR_EQ(get_str(headers, "authorization"), "[redacted]", "debug: redacted authorization");
}

static void test_debug_captures_failures(void) {
  if (!fh_present("debug,netsim")) return;
  voxgig_value* seen = v_list();
  Feature* nf = feature_netsim_new();
  Feature* f = feature_debug_new();
  FhFeat feats[] = {
    {nf, cmap(2, "failTimes", v_num(1), "failStatus", v_num(500))},
    {f, cmap(1, "onEntry", vfn(collect_fn, seen))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "entries"), 1, "debug fail: 1 entry");
  bool ok = true;
  voxgig_value* e0 = voxgig_getelem(seen, v_int(0), v_undef());
  CHECK(get_bool(e0, "ok", &ok) && ok == false, "debug fail: entry ok=false");
}

static void test_debug_injected_clock_and_custom_redact(void) {
  if (!fh_present("debug")) return;
  FhClock clock = fh_clock_new();
  voxgig_value* seen = v_list();
  Feature* f = feature_debug_new();
  FhFeat feats[] = {{f, cmap(3, "now", fh_now_fn(&clock), "redact", clist(1, v_str("x-secret")),
                            "onEntry", vfn(collect_fn, seen))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o = op_load();
  o.headers = cmap(2, "x-secret", v_str("hide"), "x-ok", v_str("show"));
  fh_op(&h, o);
  voxgig_value* headers = getp(voxgig_getelem(seen, v_int(0), v_undef()), "headers");
  CHECK_STR_EQ(get_str(headers, "x-secret"), "[redacted]", "debug custom redact: x-secret");
  CHECK_STR_EQ(get_str(headers, "x-ok"), "show", "debug custom redact: x-ok kept");
}

static void test_debug_inactive_records_nothing(void) {
  if (!fh_present("debug")) return;
  Feature* f = feature_debug_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "entries"), 0, "debug inactive: no entries");
}

static void test_debug_trace_off_by_default_and_on_records_context_spec_fetchdef(void) {
  if (!fh_present("debug")) return;
  voxgig_value* plain = v_list();
  Feature* off = feature_debug_new();
  FhFeat offs[] = {{off, cmap(1, "onEntry", vfn(collect_fn, plain))}};
  FhHarness hoff = fh_make(NULL, offs, 1);
  fh_op(&hoff, op_load());
  voxgig_value* e0 = voxgig_getelem(plain, v_int(0), v_undef());
  CHECK(v_is_noval(getp(e0, "trace")), "debug trace: off by default");

  voxgig_value* seen = v_list();
  Feature* f = feature_debug_new();
  FhFeat feats[] = {{f, cmap(2, "trace", v_bool(true), "onEntry", vfn(collect_fn, seen))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create";
  o.reqdata = cmap(1, "name", v_str("w1"));
  o.query = cmap(1, "q", v_str("x"));
  o.body = cmap(1, "name", v_str("w1"));
  o.headers = cmap(2, "authorization", v_str("Bearer secret"), "x-plain", v_str("kept"));
  fh_op(&h, o);
  voxgig_value* trace = getp(voxgig_getelem(seen, v_int(0), v_undef()), "trace");
  voxgig_value* context = getp(trace, "context");
  voxgig_value* spec = getp(trace, "spec");
  voxgig_value* fetchdef = getp(trace, "fetchdef");
  CHECK_STR_EQ(get_str(context, "op"), "create", "debug trace: context op");
  CHECK(v_eq(getp(context, "reqdata"), clist(1, v_str("name"))), "debug trace: reqdata key names");
  CHECK_STR_EQ(get_str(spec, "method"), "POST", "debug trace: spec method");
  CHECK_STR_EQ(get_str(getp(spec, "query"), "q"), "x", "debug trace: spec query");
  CHECK_STR_EQ(get_str(getp(spec, "body"), "name"), "w1", "debug trace: spec body");
  CHECK_STR_EQ(get_str(getp(spec, "headers"), "authorization"), "[redacted]",
               "debug trace: spec headers redacted");
  CHECK_STR_EQ(get_str(fetchdef, "method"), "POST", "debug trace: fetchdef method");
  const char* url = get_str(fetchdef, "url");
  CHECK(url && strstr(url, "q=x"), "debug trace: fetchdef url");
  CHECK_STR_EQ(get_str(getp(fetchdef, "headers"), "x-plain"), "kept", "debug trace: fetchdef headers");
}

// The buffered entry and the onEntry argument are one cleaned value.
static void test_debug_trace_keeps_the_body_size_never_a_sensitive_field(void) {
  if (!fh_present("debug")) return;
  const char* field = "CANARY-PW-j4k8m2n6p0";
  voxgig_value* seen = v_list();
  voxgig_value* calls = NULL;
  Fetcher* server = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_debug_new();
  FhFeat feats[] = {{f, cmap(2, "trace", v_bool(true), "onEntry", vfn(collect_fn, seen))}};
  FhHarness h = fh_make(server, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "create";
  o.reqdata = cmap(2, "name", v_str("w1"), "password", v_str(field));
  o.body = cmap(2, "name", v_str("w1"), "password", v_str(field));
  fh_op(&h, o);
  voxgig_value* sent = getp(rec_fetchdef(calls, 0), "body");
  CHECK(voxgig_is_string(sent) && strstr(voxgig_as_string(sent), field),
        "debug trace: the transport was handed the field");
  char* text = voxgig_jsonify(seen, NULL);
  CHECK(text && strstr(text, "fetchdef") && !strstr(text, field),
        "debug trace: a field under a sensitive name never leaves");
  free(text);
  voxgig_value* fetchdef = getp(getp(voxgig_getelem(seen, v_int(0), v_undef()), "trace"), "fetchdef");
  int64_t size = -1;
  CHECK(get_i64(fetchdef, "bodySize", &size) && voxgig_is_string(sent) &&
        size == (int64_t)voxgig_string_len(sent), "debug trace: the size of the body sent");
  CHECK(v_is_noval(getp(fetchdef, "body")), "debug trace: no body in the fetch definition");
}

// =============================================================================
// audit
// =============================================================================

static void test_audit_a_max_of_zero_or_below_keeps_nothing(void) {
  if (!fh_present("audit")) return;
  for (int max = 0; -1 <= max; max--) {
    voxgig_value* sunk = v_list();
    Feature* f = feature_audit_new();
    FhFeat feats[] = {{f, cmap(2, "max", v_num(max), "sink", vfn(collect_fn, sunk))}};
    FhHarness h = fh_make(NULL, feats, 1);
    fh_op(&h, op_load());
    fh_op(&h, op_load());
    CHECK_INT_EQ(fh_track_int(f, "records"), 0, "audit: max 0 or below keeps nothing");
    CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(sunk)), 2, "audit: max 0 or below hands both on");
  }
}

static void test_audit_one_record_per_op_sink_actor(void) {
  if (!fh_present("audit,netsim")) return;
  voxgig_value* sunk = v_list();
  Feature* nf = feature_netsim_new();
  Feature* f = feature_audit_new();
  FhFeat feats[] = {
    {nf, cmap(2, "failTimes", v_num(1), "failStatus", v_num(500))},
    {f, cmap(3, "actor", v_str("svc"), "max", v_num(5), "sink", vfn(collect_fn, sunk))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  FhOpSpec o1; memset(&o1, 0, sizeof(o1)); o1.op = "remove"; o1.path = "/w/1";
  fh_op(&h, o1);
  FhOpSpec o2 = op_load();
  o2.ctrl = cmap(1, "actor", v_str("per-call"));
  fh_op(&h, o2);
  CHECK_INT_EQ(fh_track_int(f, "records"), 2, "audit: 2 records");
  voxgig_value* r0 = voxgig_getelem(sunk, v_int(0), v_undef());
  voxgig_value* r1 = voxgig_getelem(sunk, v_int(1), v_undef());
  CHECK_STR_EQ(get_str(r0, "outcome"), "error", "audit: r0 outcome error");
  CHECK_STR_EQ(get_str(r0, "actor"), "svc", "audit: r0 actor svc");
  CHECK_STR_EQ(get_str(r1, "actor"), "per-call", "audit: r1 actor per-call");
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(sunk)), 2, "audit: 2 sunk");
}

static void test_audit_default_actor_anonymous(void) {
  if (!fh_present("audit")) return;
  voxgig_value* sunk = v_list();
  Feature* f = feature_audit_new();
  FhFeat feats[] = {{f, cmap(1, "sink", vfn(collect_fn, sunk))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_STR_EQ(get_str(voxgig_getelem(sunk, v_int(0), v_undef()), "actor"), "anonymous",
               "audit: default actor anonymous");
}

static void test_audit_injected_clock(void) {
  if (!fh_present("audit")) return;
  voxgig_value* sunk = v_list();
  Feature* f = feature_audit_new();
  FhFeat feats[] = {{f, cmap(2, "now", vfn(const_42, NULL), "sink", vfn(collect_fn, sunk))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(to_int(getp(voxgig_getelem(sunk, v_int(0), v_undef()), "ts")), 42,
               "audit injected clock: ts==42");
}

static void test_audit_inactive_records_nothing(void) {
  if (!fh_present("audit")) return;
  Feature* f = feature_audit_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, op_load());
  CHECK_INT_EQ(fh_track_int(f, "records"), 0, "audit inactive: no records");
}

// =============================================================================
// action keys: a custom action is `$action` in the request argument, and its
// keys name it, `<entity>.<op>:<action>` first.
// =============================================================================

static voxgig_value* ak_audio(void) { return cmap(2, "$action", v_str("audio"), "id", v_str("e1")); }
static voxgig_value* ak_record(void) { return cmap(1, "id", v_str("e1")); }

static FhOpSpec ak_load(voxgig_value* reqmatch) {
  FhOpSpec o; memset(&o, 0, sizeof(o));
  o.entity = "episode"; o.op = "load"; o.reqmatch = reqmatch;
  return o;
}

static voxgig_value* ak_rules(void) {
  return cmap(2, "episode.load", v_str("read"), "episode.load:audio", v_str("audio"));
}

static void test_action_keys_rbac_record_granted_action_refused(void) {
  if (!fh_present("rbac")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", ak_rules(), "permissions", clist(1, v_str("read")))}};
  FhHarness h = fh_make(srv, feats, 1);
  CHECK(fh_op(&h, ak_load(ak_record())).ok, "action-keys rbac: record ok");
  FhOpResult res = fh_op(&h, ak_load(ak_audio()));
  CHECK_STR_EQ(fh_err_code(res.err), "rbac_denied", "action-keys rbac: action denied");
  CHECK_INT_EQ(rec_count(calls), 1, "action-keys rbac: one network call");
  CHECK_STR_EQ(get_str(getp(feature_track(f), "last"), "action"), "audio",
               "action-keys rbac: last.action audio");
  CHECK(res.err && res.err->msg && strstr(res.err->msg, "operation \"load:audio\""),
        "action-keys rbac: message names load:audio");
}

static void test_action_keys_rbac_action_granted_record_refused(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", ak_rules(), "permissions", clist(1, v_str("audio")))}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK_STR_EQ(fh_err_code(fh_op(&h, ak_load(ak_record())).err), "rbac_denied",
               "action-keys rbac: record denied");
  CHECK(v_is_noval(getp(getp(feature_track(f), "last"), "action")),
        "action-keys rbac: a plain call's last has no action");
  CHECK(fh_op(&h, ak_load(ak_audio())).ok, "action-keys rbac: action ok");
}

static void test_action_keys_rbac_action_falls_back_to_operation(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", cmap(1, "episode.load", v_str("read")),
                            "permissions", v_list())}};
  FhHarness h = fh_make(NULL, feats, 1);
  CHECK_STR_EQ(fh_err_code(fh_op(&h, ak_load(ak_audio())).err), "rbac_denied",
               "action-keys rbac: fallback to the operation's rule");
}

static void test_action_keys_rbac_data_op_reads_reqdata(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", cmap(1, "episode.create:upload", v_str("write")),
                            "permissions", v_list())}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpSpec o; memset(&o, 0, sizeof(o));
  o.entity = "episode"; o.op = "create";
  o.reqdata = cmap(1, "$action", v_str("upload"));
  CHECK_STR_EQ(fh_err_code(fh_op(&h, o).err), "rbac_denied",
               "action-keys rbac: data op reads reqdata");
  o.reqdata = NULL;
  o.reqmatch = cmap(1, "$action", v_str("upload"));
  CHECK(fh_op(&h, o).ok, "action-keys rbac: data op ignores reqmatch");
}

static void test_action_keys_metrics_counted_apart(void) {
  if (!fh_present("metrics")) return;
  Feature* f = feature_metrics_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, ak_load(ak_record()));
  fh_op(&h, ak_load(ak_audio()));
  fh_op(&h, ak_load(ak_audio()));
  voxgig_value* t = feature_track(f);
  CHECK_INT_EQ(to_int(getp(getp(t, "total"), "count")), 3, "action-keys metrics: total 3");
  CHECK_INT_EQ(to_int(getp(getp(getp(t, "ops"), "episode.load"), "count")), 1,
               "action-keys metrics: episode.load 1");
  CHECK_INT_EQ(to_int(getp(getp(getp(t, "ops"), "episode.load:audio"), "count")), 2,
               "action-keys metrics: episode.load:audio 2");
}

static void test_action_keys_audit_record_names_action(void) {
  if (!fh_present("audit")) return;
  voxgig_value* sunk = v_list();
  Feature* f = feature_audit_new();
  FhFeat feats[] = {{f, cmap(1, "sink", vfn(collect_fn, sunk))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, ak_load(ak_record()));
  fh_op(&h, ak_load(ak_audio()));
  voxgig_value* r0 = voxgig_getelem(sunk, v_int(0), v_undef());
  voxgig_value* r1 = voxgig_getelem(sunk, v_int(1), v_undef());
  CHECK(voxgig_is_map(r0) && v_is_noval(getp(r0, "action")), "action-keys audit: r0 no action");
  CHECK_STR_EQ(get_str(r0, "op"), "load", "action-keys audit: r0 op load");
  CHECK_STR_EQ(get_str(r1, "action"), "audio", "action-keys audit: r1 action audio");
  CHECK_STR_EQ(get_str(r1, "op"), "load", "action-keys audit: r1 op load");
}

static void test_action_keys_cost_priced_apart(void) {
  if (!fh_present("cost")) return;
  voxgig_value* sunk = v_list();
  Feature* f = feature_cost_new();
  FhFeat feats[] = {{f, cmap(2, "rates",
                            cmap(2, "episode.load", v_num(1), "episode.load:audio", v_num(5)),
                            "sink", vfn(collect_fn, sunk))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, ak_load(ak_record()));
  fh_op(&h, ak_load(ak_audio()));
  voxgig_value* t = feature_track(f);
  voxgig_value* ops = getp(t, "ops");
  CHECK_INT_EQ(to_int(getp(getp(t, "total"), "amount")), 6, "action-keys cost: total 6");
  CHECK_INT_EQ(to_int(getp(getp(ops, "episode.load"), "calls")), 1, "action-keys cost: load calls 1");
  CHECK_INT_EQ(to_int(getp(getp(ops, "episode.load"), "amount")), 1, "action-keys cost: load amount 1");
  CHECK_INT_EQ(to_int(getp(getp(ops, "episode.load:audio"), "calls")), 1,
               "action-keys cost: audio calls 1");
  CHECK_INT_EQ(to_int(getp(getp(ops, "episode.load:audio"), "amount")), 5,
               "action-keys cost: audio amount 5");
  voxgig_value* r0 = voxgig_getelem(sunk, v_int(0), v_undef());
  voxgig_value* r1 = voxgig_getelem(sunk, v_int(1), v_undef());
  CHECK(voxgig_is_map(r0) && v_is_noval(getp(r0, "action")), "action-keys cost: r0 no action");
  CHECK_STR_EQ(get_str(r1, "action"), "audio", "action-keys cost: r1 action audio");
  CHECK_STR_EQ(get_str(getp(t, "last"), "action"), "audio", "action-keys cost: last.action");
}

// An action that holds a registered secret (a value the client cleans) is cleaned
// wherever a consumer reads it, and still matched raw by a rule or a rate.
#define AK_SECRET "ak-secret-action-canary-5d1e"

static voxgig_value* ak_secret_opts(void) {
  return cmap(1, "clean", cmap(1, "values", clist(1, v_str(AK_SECRET))));
}
static voxgig_value* ak_secret(void) { return cmap(2, "$action", v_str(AK_SECRET), "id", v_str("e1")); }

static bool ak_keys_hold_secret(voxgig_value* ops) {
  if (!voxgig_is_map(ops)) return false;
  voxgig_map* m = voxgig_as_map(ops);
  for (size_t i = 0; i < m->len; i++) {
    if (strstr(m->entries[i].key, AK_SECRET)) return true;
  }
  return false;
}

static bool ak_keys_have_prefix(voxgig_value* ops, const char* prefix) {
  if (!voxgig_is_map(ops)) return false;
  voxgig_map* m = voxgig_as_map(ops);
  for (size_t i = 0; i < m->len; i++) {
    if (0 == strncmp(m->entries[i].key, prefix, strlen(prefix))) return true;
  }
  return false;
}

static void test_action_keys_rbac_record_cleans_the_action(void) {
  if (!fh_present("rbac")) return;
  Feature* f = feature_rbac_new();
  FhFeat feats[] = {{f, cmap(2, "rules", cmap(1, "episode.load:" AK_SECRET, v_str("secret")),
                            "permissions", v_list())}};
  FhHarness h = fh_make_opts(ak_secret_opts(), NULL, feats, 1);
  CHECK_STR_EQ(fh_err_code(fh_op(&h, ak_load(ak_secret())).err), "rbac_denied",
               "action-keys clean rbac: the raw rule decides");
  const char* got = get_str(getp(feature_track(f), "last"), "action");
  CHECK(NULL != got && '\0' != got[0], "action-keys clean rbac: last.action is set");
  CHECK(NULL != got && NULL == strstr(got, AK_SECRET),
        "action-keys clean rbac: last.action is masked");
}

static void test_action_keys_metrics_bucket_cleans_the_action(void) {
  if (!fh_present("metrics")) return;
  Feature* f = feature_metrics_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make_opts(ak_secret_opts(), NULL, feats, 1);
  fh_op(&h, ak_load(ak_secret()));
  voxgig_value* ops = getp(feature_track(f), "ops");
  CHECK(ak_keys_have_prefix(ops, "episode.load:"), "action-keys clean metrics: filed as an action");
  CHECK(!ak_keys_hold_secret(ops), "action-keys clean metrics: no bucket names the secret");
}

static void test_action_keys_cost_bucket_cleans_the_action(void) {
  if (!fh_present("cost")) return;
  Feature* f = feature_cost_new();
  FhFeat feats[] = {{f, cmap(1, "rates", cmap(1, "episode.load:" AK_SECRET, v_num(7)))}};
  FhHarness h = fh_make_opts(ak_secret_opts(), NULL, feats, 1);
  fh_op(&h, ak_load(ak_secret()));
  voxgig_value* t = feature_track(f);
  CHECK_INT_EQ(to_int(getp(getp(t, "total"), "amount")), 7, "action-keys clean cost: the raw rate decides");
  CHECK(ak_keys_have_prefix(getp(t, "ops"), "episode.load:"), "action-keys clean cost: filed as an action");
  CHECK(!ak_keys_hold_secret(getp(t, "ops")), "action-keys clean cost: no bucket names the secret");
}

// With `action` a sensitive key name, a plain action is masked where a
// consumer reads it, and the raw rule still decides.
static void test_action_keys_sensitive_key_masks_the_action(void) {
  if (!fh_present("rbac,metrics,cost")) return;
  voxgig_value* opts = cmap(1, "clean", cmap(1, "keys", clist(1, v_str("action"))));
  const char* masked = "episode.load:[redacted]";

  Feature* rf = feature_rbac_new();
  FhFeat rfeats[] = {{rf, cmap(2, "rules", cmap(1, "episode.load:audio", v_str("audio")),
                              "permissions", clist(1, v_str("audio")))}};
  FhHarness rh = fh_make_opts(opts, NULL, rfeats, 1);
  CHECK(fh_op(&rh, ak_load(ak_audio())).ok, "action-keys sensitive rbac: the raw rule admits");
  CHECK_STR_EQ(get_str(getp(feature_track(rf), "last"), "action"), "[redacted]",
               "action-keys sensitive rbac: last.action is the mask");

  Feature* mf = feature_metrics_new();
  FhFeat mfeats[] = {{mf, v_undef()}};
  FhHarness mh = fh_make_opts(opts, NULL, mfeats, 1);
  fh_op(&mh, ak_load(ak_audio()));
  CHECK_INT_EQ(to_int(getp(getp(getp(feature_track(mf), "ops"), masked), "count")), 1,
               "action-keys sensitive metrics: filed under the mask");

  Feature* cf = feature_cost_new();
  FhFeat cfeats[] = {{cf, cmap(1, "rates", cmap(1, "episode.load:audio", v_num(5)))}};
  FhHarness ch = fh_make_opts(opts, NULL, cfeats, 1);
  fh_op(&ch, ak_load(ak_audio()));
  voxgig_value* bucket = getp(getp(feature_track(cf), "ops"), masked);
  CHECK_INT_EQ(to_int(getp(bucket, "calls")), 1, "action-keys sensitive cost: filed under the mask");
  CHECK_INT_EQ(to_int(getp(bucket, "amount")), 5, "action-keys sensitive cost: the raw rate decides");
}

static void test_action_keys_cost_action_falls_back_to_operation_rate(void) {
  if (!fh_present("cost")) return;
  Feature* f = feature_cost_new();
  FhFeat feats[] = {{f, cmap(1, "rates", cmap(2, "episode.load", v_num(2), "*", v_num(9)))}};
  FhHarness h = fh_make(NULL, feats, 1);
  fh_op(&h, ak_load(ak_audio()));
  voxgig_value* audio = getp(getp(feature_track(f), "ops"), "episode.load:audio");
  CHECK_INT_EQ(to_int(getp(audio, "calls")), 1, "action-keys cost fallback: calls 1");
  CHECK_INT_EQ(to_int(getp(audio, "amount")), 2, "action-keys cost fallback: amount 2");
}

// =============================================================================
// one call, one id
// =============================================================================

static void test_telemetry_debug_audit_carry_one_calls_context_id(void) {
  if (!fh_present("telemetry,debug,audit")) return;
  voxgig_value* spans = v_list();
  voxgig_value* entries = v_list();
  voxgig_value* records = v_list();
  Feature* tf = feature_telemetry_new();
  Feature* df = feature_debug_new();
  Feature* af = feature_audit_new();
  FhFeat feats[] = {
    {tf, cmap(1, "exporter", vfn(collect_fn, spans))},
    {df, cmap(1, "onEntry", vfn(collect_fn, entries))},
    {af, cmap(1, "sink", vfn(collect_fn, records))},
  };
  FhHarness h = fh_make(NULL, feats, 3);
  fh_op(&h, op_load());
  FhOpSpec ol; memset(&ol, 0, sizeof(ol)); ol.op = "list";
  fh_op(&h, ol);
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(records)), 2, "one id: 2 audit records");
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(spans)), 2, "one id: 2 spans");
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(entries)), 2, "one id: 2 debug entries");
  const char* calls[2];
  for (int i = 0; i < 2; i++) {
    calls[i] = get_str(voxgig_getelem(records, v_int(i), v_undef()), "correlationId");
    CHECK(calls[i] && calls[i][0] != '\0', "one id: audit id is a non-empty string");
    CHECK_STR_EQ(get_str(voxgig_getelem(spans, v_int(i), v_undef()), "correlationId"),
                 calls[i], "one id: span id is the audit id");
    CHECK_STR_EQ(get_str(voxgig_getelem(entries, v_int(i), v_undef()), "correlationId"),
                 calls[i], "one id: debug entry id is the audit id");
  }
  CHECK(calls[0] && calls[1] && strcmp(calls[0], calls[1]) != 0, "one id: one id per call");
}

// =============================================================================
// clienttrack
// =============================================================================

static void test_clienttrack_stable_client_id_unique_request_ids_ua(void) {
  if (!fh_present("clienttrack")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_clienttrack_new();
  FhFeat feats[] = {{f, cmap(2, "clientName", v_str("Acme"), "clientVersion", v_str("2.0.0"))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  fh_op(&h, op_load());
  voxgig_value* h0 = rec_headers(calls, 0);
  voxgig_value* h1 = rec_headers(calls, 1);
  CHECK_STR_EQ(get_str(h0, "User-Agent"), "Acme/2.0.0", "clienttrack: UA");
  CHECK_STR_EQ(get_str(h0, "X-Client-Id"), get_str(h1, "X-Client-Id"), "clienttrack: stable client id");
  CHECK(strcmp(get_str(h0, "X-Request-Id"), get_str(h1, "X-Request-Id")) != 0,
        "clienttrack: fresh request ids");
  CHECK_INT_EQ(fh_track_int(f, "requests"), 2, "clienttrack: 2 tracked requests");
}

static void test_clienttrack_does_not_clobber_caller_ua(void) {
  if (!fh_present("clienttrack")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_clienttrack_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o = op_load();
  o.headers = cmap(1, "User-Agent", v_str("mine"));
  fh_op(&h, o);
  CHECK_STR_EQ(get_str(rec_headers(calls, 0), "User-Agent"), "mine",
               "clienttrack: caller UA preserved");
}

static void test_clienttrack_injected_idgen_fixed_session(void) {
  if (!fh_present("clienttrack")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_clienttrack_new();
  FhFeat feats[] = {{f, cmap(2, "sessionId", v_str("S1"), "idgen", vfn(idgen_suffix_1, NULL))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK_STR_EQ(get_str(rec_headers(calls, 0), "X-Client-Id"), "S1", "clienttrack: fixed session");
  CHECK_STR_EQ(get_str(rec_headers(calls, 0), "X-Request-Id"), "request-1",
               "clienttrack: injected request id");
}

static void test_clienttrack_inactive_stamps_nothing(void) {
  if (!fh_present("clienttrack")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_clienttrack_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK(v_is_noval(getp(rec_headers(calls, 0), "X-Client-Id")),
        "clienttrack inactive: no headers");
}

// =============================================================================
// paging
// =============================================================================

static FhOpSpec op_list_path(const char* path) {
  FhOpSpec o; memset(&o, 0, sizeof(o)); o.op = "list"; o.path = path; return o;
}

// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. One with `answers` gets them in
// turn, and its record is that of the last one.
static const char* PAGING_CASES =
  "["
  "  {\"name\": \"a cursor at another path\", \"page\": {\"cursor\": \"body.meta.after\"},"
  "    \"res\": {\"cursor\": \"c1\", \"meta\": {\"after\": \"c2\"}},"
  "    \"urls\": [\"/w\", \"/w?cursor=c2\"], \"paging\": {\"cursor\": \"c2\", \"hasMore\": true}},"
  "  {\"name\": \"no cursor at its path\", \"page\": {\"cursor\": \"body.meta.after\"},"
  "    \"res\": {\"cursor\": \"c1\", \"meta\": {\"after\": \"\"}},"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a cursor in the body\", \"fields\": [\"about\", \"cursor\", \"limit\"],"
  "    \"options\": {\"limit\": 5}, \"body\": {\"about\": \"x\"}, \"res\": {\"next_cursor\": \"c2\"},"
  "    \"urls\": [\"/w\", \"/w\"], \"paging\": {\"cursor\": \"c2\", \"hasMore\": true},"
  "    \"bodies\": [{\"about\": \"x\", \"limit\": 5}, {\"about\": \"x\", \"cursor\": \"c2\", \"limit\": 5}]},"
  "  {\"name\": \"a page number in the body\", \"fields\": [\"page\"], \"res\": {\"next_page\": 2},"
  "    \"urls\": [\"/w\", \"/w\"], \"paging\": {\"nextPage\": 2, \"hasMore\": true},"
  "    \"bodies\": [{\"page\": 1}, {\"page\": 2}]},"
  "  {\"name\": \"a more flag that wins over a cursor\","
  "    \"page\": {\"cursor\": \"body.page.end\", \"more\": \"body.page.more\"},"
  "    \"res\": {\"has_more\": true, \"page\": {\"end\": \"c9\", \"more\": false}},"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": \"c9\", \"hasMore\": false}},"
  "  {\"name\": \"a total\", \"page\": {\"total\": \"body.meta.count\"},"
  "    \"res\": {\"meta\": {\"count\": 240}},"
  "    \"urls\": [\"/w\"], \"paging\": {\"totalCount\": 240, \"hasMore\": false}},"
  "  {\"name\": \"a total the header states\", \"page\": {\"total\": \"body.meta.count\"},"
  "    \"headers\": {\"x-total-count\": \"5\"}, \"res\": {\"meta\": {\"count\": 240}},"
  "    \"urls\": [\"/w\"], \"paging\": {\"totalCount\": 5, \"hasMore\": false}},"
  "  {\"name\": \"a relative next link at another path\", \"page\": {\"next\": \"body.links.next\"},"
  "    \"options\": {\"next\": \"url\"}, \"res\": {\"links\": {\"next\": \"?after=2\"}},"
  "    \"urls\": [\"/w\", \"/w?after=2\"], \"paging\": {\"next\": \"/w?after=2\", \"hasMore\": true}},"
  "  {\"name\": \"a route that takes a cursor\", \"query\": [\"cursor\"],"
  "    \"res\": {}, \"urls\": [\"/w\"], \"paging\": {\"hasMore\": false}},"
  "  {\"name\": \"a route that takes a cursor and a page number\", \"query\": [\"cursor\", \"page\"],"
  "    \"res\": {}, \"urls\": [\"/w?page=1\"], \"paging\": {\"hasMore\": false}},"
  "  {\"name\": \"a blank cursor\","
  "    \"answers\": [{\"res\": {\"next_cursor\": \"c2\"}}, {\"res\": {\"next_cursor\": \" \"}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=c2\"],"
  "    \"paging\": {\"cursor\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a blank header\","
  "    \"answers\": [{\"res\": {}, \"headers\": {\"x-next-page\": \"2\"}},"
  "      {\"res\": {}, \"headers\": {\"x-next-page\": \"\", \"x-total-count\": \"\"}}],"
  "    \"urls\": [\"/w\", \"/w?page=2\"],"
  "    \"paging\": {\"nextPage\": null, \"totalCount\": null, \"hasMore\": false}},"
  "  {\"name\": \"a cursor of 0\", \"query\": [\"cursor\"],"
  "    \"answers\": [{\"res\": {\"next_cursor\": 7}}, {\"res\": {\"next_cursor\": 0}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=7\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a next page of 0\","
  "    \"answers\": [{\"res\": {}, \"headers\": {\"x-next-page\": \"2\"}},"
  "      {\"res\": {}, \"headers\": {\"x-next-page\": \"0\"}}],"
  "    \"urls\": [\"/w\", \"/w?page=2\"], \"paging\": {\"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a next page of false\","
  "    \"answers\": [{\"res\": {\"next_page\": 2}}, {\"res\": {\"next_page\": false}}],"
  "    \"urls\": [\"/w\", \"/w?page=2\"], \"paging\": {\"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"more pages by their number\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"has_more\": true}}, {\"res\": {\"has_more\": true}},"
  "      {\"res\": {\"has_more\": false}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\", \"/w?page=3\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"more pages by their number in the body\", \"fields\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"has_more\": true}}, {\"res\": {\"has_more\": false}}],"
  "    \"urls\": [\"/w\", \"/w\"], \"paging\": {\"nextPage\": null, \"hasMore\": false},"
  "    \"bodies\": [{\"page\": 1}, {\"page\": 2}]},"
  "  {\"name\": \"more pages and nothing to ask with\","
  "    \"answers\": [{\"res\": {\"has_more\": true}}],"
  "    \"urls\": [\"/w\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": true}},"
  "  {\"name\": \"a link to the page just asked for\", \"query\": [\"page\"], \"options\": {\"limit\": 5},"
  "    \"answers\": [{\"res\": {\"next\": \"/w?page=1\"}}],"
  "    \"urls\": [\"/w?limit=5&page=1\"],"
  "    \"paging\": {\"next\": \"/w?page=1\", \"hasMore\": false, \"unreachable\": true}},"
  "  {\"name\": \"the page number just asked for\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next_page\": 2}}, {\"res\": {\"next_page\": 2}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"],"
  "    \"paging\": {\"nextPage\": 2, \"hasMore\": false, \"unreachable\": true}},"
  "  {\"name\": \"a cursor that comes back\","
  "    \"answers\": [{\"res\": {\"next_cursor\": \"c2\"}}, {\"res\": {\"next_cursor\": \"c2\"}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=c2\"],"
  "    \"paging\": {\"cursor\": \"c2\", \"hasMore\": false, \"unreachable\": true}},"
  "  {\"name\": \"a scroll until a page is empty\", \"query\": [\"cursor\"],"
  "    \"page\": {\"cursor\": \"headers.x-cursor\"},"
  "    \"answers\": [{\"res\": [1], \"headers\": {\"x-cursor\": \"s1\"}},"
  "      {\"res\": [2], \"headers\": {\"x-cursor\": \"s1\"}},"
  "      {\"res\": [], \"headers\": {\"x-cursor\": \"s1\"}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=s1\", \"/w?cursor=s1\"],"
  "    \"paging\": {\"cursor\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"an empty page with a new cursor\", \"query\": [\"cursor\"],"
  "    \"page\": {\"cursor\": \"headers.x-cursor\"},"
  "    \"answers\": [{\"res\": [], \"headers\": {\"x-cursor\": \"c2\"}}, {\"res\": [1], \"headers\": {}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=c2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a link beside the cursor just asked for\", \"query\": [\"cursor\"],"
  "    \"answers\": [{\"res\": {\"next_cursor\": \"c2\"}},"
  "      {\"res\": {\"cursor\": \"c2\", \"next\": \"/w?cursor=c3\"}}, {\"res\": {\"cursor\": \"c3\"}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=c2\", \"/w?cursor=c3\"],"
  "    \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page number beside a cursor the route does not declare\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next_cursor\": \"c2\", \"next_page\": 2}}, {\"res\": {}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"], \"paging\": {\"hasMore\": false}},"
  "  {\"name\": \"a cursor beside an empty next cursor\","
  "    \"answers\": [{\"res\": {\"cursor\": \"c1\", \"next_cursor\": null}}],"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a link to another origin\","
  "    \"answers\": [{\"res\": {\"next\": \"https://other.test/w?page=2\"}}],"
  "    \"urls\": [\"/w\"],"
  "    \"paging\": {\"next\": null, \"foreign\": \"https://other.test/w?page=2\","
  "      \"hasMore\": false, \"unreachable\": true}},"
  "  {\"name\": \"a URL for the next page\","
  "    \"answers\": [{\"res\": {\"next_page\": \"http://api.test/w?page=2\"}}, {\"res\": {\"next_page\": null}}],"
  "    \"urls\": [\"/w\", \"/w?page=2\"], \"paging\": {\"next\": null, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a path for the next page\","
  "    \"answers\": [{\"res\": {\"nextPage\": \"/w?after=2\"}}, {\"res\": {\"nextPage\": \"\"}}],"
  "    \"urls\": [\"/w\", \"/w?after=2\"], \"paging\": {\"next\": null, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page number where a next is a link\", \"options\": {\"next\": \"url\"},"
  "    \"answers\": [{\"res\": {\"next_page\": \"2\"}}, {\"res\": {}}],"
  "    \"urls\": [\"/w\", \"/w?page=2\"], \"paging\": {\"next\": null, \"hasMore\": false}},"
  "  {\"name\": \"a next that is a page number\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next\": 2}}, {\"res\": {\"next\": \"3\"}}, {\"res\": {\"next\": null}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\", \"/w?page=3\"],"
  "    \"paging\": {\"cursor\": null, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page number at another path\", \"page\": {\"next\": \"body.meta.next\"}, \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"meta\": {\"next\": 2}}}, {\"res\": {\"meta\": {\"next\": null}}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a number on a route that takes a cursor\", \"query\": [\"cursor\", \"page\"],"
  "    \"answers\": [{\"res\": {\"next\": 2}}, {\"res\": {\"next\": null}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?cursor=2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a number the option reads as a cursor\", \"options\": {\"next\": \"cursor\"}, \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next\": 2}}, {\"res\": {\"next\": null}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?cursor=2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a link inside a next\","
  "    \"answers\": [{\"res\": {\"next\": {\"href\": \"?after=2\"}}}, {\"res\": {\"next\": {\"url\": \"/w?after=3\"}}},"
  "      {\"res\": {\"next\": {\"page\": 4}}}],"
  "    \"urls\": [\"/w\", \"/w?after=2\", \"/w?after=3\"],"
  "    \"paging\": {\"next\": null, \"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a link inside an object at another path\", \"page\": {\"next\": \"body._links.next\"},"
  "    \"answers\": [{\"res\": {\"_links\": {\"next\": {\"href\": \"?page=2\"}}}}, {\"res\": {\"_links\": {}}}],"
  "    \"urls\": [\"/w\", \"/w?page=2\"], \"paging\": {\"next\": null, \"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a next that is a flag\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next\": true}}, {\"res\": {\"next\": false}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"], \"paging\": {\"cursor\": null, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a flag where the cursor belongs\", \"page\": {\"cursor\": \"body.meta.after\"},"
  "    \"answers\": [{\"res\": {\"meta\": {\"after\": true}}}],"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"an object where a cursor goes in the query\", \"query\": [\"cursor\"],"
  "    \"answers\": [{\"res\": {\"next_cursor\": {\"id\": 5}}}],"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"an object where a cursor goes in the body\", \"fields\": [\"about\", \"cursor\"],"
  "    \"body\": {\"about\": \"x\"},"
  "    \"answers\": [{\"res\": {\"next_cursor\": {\"id\": 5}}}, {\"res\": {\"next_cursor\": [6]}},"
  "      {\"res\": {\"next_cursor\": {}}}],"
  "    \"urls\": [\"/w\", \"/w\", \"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false},"
  "    \"bodies\": [{\"about\": \"x\"}, {\"about\": \"x\", \"cursor\": {\"id\": 5}}, {\"about\": \"x\", \"cursor\": [6]}]},"
  "  {\"name\": \"a page count\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"totalPages\": 3}}, {\"res\": {\"totalPages\": 3}}, {\"res\": {\"totalPages\": 3}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\", \"/w?page=3\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count at another path\", \"page\": {\"pages\": \"body.meta.of\"}, \"fields\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"total_pages\": 1, \"meta\": {\"of\": \"3\"}}}, {\"res\": {\"total_pages\": 9, \"meta\": {}}}],"
  "    \"urls\": [\"/w\", \"/w\"], \"paging\": {\"nextPage\": null, \"hasMore\": false},"
  "    \"bodies\": [{\"page\": 1}, {\"page\": 2}]},"
  "  {\"name\": \"a page size and a total\", \"page\": {\"total\": \"body.total\"}, \"query\": [\"page\"],"
  "    \"options\": {\"startPage\": 5}, \"answers\": [{\"res\": {\"pages\": [3], \"limit\": 2, \"total\": 4}},"
  "      {\"res\": {\"pages\": [3], \"limit\": 2, \"total\": 4}}],"
  "    \"urls\": [\"/w?page=5\", \"/w?page=6\"], \"paging\": {\"totalCount\": 4, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page size at another path\", \"page\": {\"size\": \"body.meta.size\"}, \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"meta\": {\"size\": 2}}, \"headers\": {\"x-total-count\": \"3\"}},"
  "      {\"res\": {\"meta\": {\"size\": 2}}, \"headers\": {\"x-total-count\": \"3\"}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"], \"paging\": {\"totalCount\": 3, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page size that only the request states\", \"options\": {\"limit\": 2}, \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"size\": 2}, \"headers\": {\"x-total-count\": \"3\"}}],"
  "    \"urls\": [\"/w?limit=2&page=1\"], \"paging\": {\"totalCount\": 3, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page size of 0\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"pageSize\": 0}, \"headers\": {\"x-total-count\": \"3\"}}],"
  "    \"urls\": [\"/w?page=1\"], \"paging\": {\"totalCount\": 3, \"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"an empty page before the last\", \"page\": {\"pages\": \"headers.x-pages\"}, \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": [1], \"headers\": {\"x-pages\": \"3\"}}, {\"res\": [], \"headers\": {\"x-pages\": \"3\"}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a next link whose URL holds a comma\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"id\": 3}, \"headers\": {\"link\": \"</w,x?page=2>; rel=next\"}}, {\"res\": {\"id\": 3}}],"
  "    \"urls\": [\"/w?page=1\", \"/w,x?page=2\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a next page given as an object\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next_page\": {\"offset\": \"b\", \"path\": \"/w?offset=b\", \"uri\": \"http://api.test/w?offset=b\"}}},"
  "      {\"res\": {\"nextPage\": {\"href\": \"/w?offset=c\"}}}, {\"res\": {\"next_page\": null}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?offset=b\", \"/w?offset=c\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a next object that holds a uri, and one without a link\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"next\": {\"uri\": \"/w?after=2\"}}}, {\"res\": {\"next_page\": {\"offset\": \"c\"}}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?after=2\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count beside a link that is not next\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"last_page\": 3}, \"headers\": {\"link\": \"</w?page=1>; rel=prev\"}}],"
  "    \"urls\": [\"/w?page=1\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count beside an empty header\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"pageCount\": 3}, \"headers\": {\"x-next-page\": \"\"}}],"
  "    \"urls\": [\"/w?page=1\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count beside a next of null\", \"query\": [\"page\"],"
  "    \"answers\": [{\"res\": {\"totalPages\": 3, \"next\": null}}],"
  "    \"urls\": [\"/w?page=1\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count beside a flag the model names\", \"page\": {\"more\": \"body.meta.more\"},"
  "    \"query\": [\"page\"], \"answers\": [{\"res\": {\"totalPages\": 3}}],"
  "    \"urls\": [\"/w?page=1\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count on a route that takes no page\","
  "    \"answers\": [{\"res\": {\"totalPages\": 3}}],"
  "    \"urls\": [\"/w\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a page count from page 0\", \"page\": {\"pages\": \"headers.x-pages\"}, \"query\": [\"page\"],"
  "    \"options\": {\"startPage\": 0}, \"answers\": [{\"res\": [1, 2], \"headers\": {\"x-pages\": \"3\"}},"
  "      {\"res\": [3, 4], \"headers\": {\"x-pages\": \"3\"}}, {\"res\": [5], \"headers\": {\"x-pages\": \"3\"}}],"
  "    \"urls\": [\"/w?page=0\", \"/w?page=1\", \"/w?page=2\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"the next page by its header from page 0\", \"query\": [\"page\"], \"options\": {\"startPage\": 0},"
  "    \"answers\": [{\"res\": [1, 2], \"headers\": {\"x-next-page\": \"1\"}},"
  "      {\"res\": [3, 4], \"headers\": {\"x-next-page\": \"2\"}}, {\"res\": [5], \"headers\": {\"x-next-page\": \"\"}}],"
  "    \"urls\": [\"/w?page=0\", \"/w?page=1\", \"/w?page=2\"], \"paging\": {\"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a cursor under the name the model records\", \"query\": [\"marker\"],"
  "    \"page\": {\"cursor\": \"body.next_marker\", \"param\": {\"cursor\": \"marker\"}},"
  "    \"answers\": [{\"res\": {\"next_marker\": \"m2\"}}, {\"res\": {\"next_marker\": \"\"}}],"
  "    \"urls\": [\"/w\", \"/w?marker=m2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a page number and a size under the names the model records\", \"options\": {\"limit\": 2},"
  "    \"query\": [\"pageNumber\", \"perPage\"], \"page\": {\"param\": {\"page\": \"pageNumber\", \"limit\": \"perPage\"}, \"start\": 0},"
  "    \"answers\": [{\"res\": {\"totalPages\": 2}}, {\"res\": {\"totalPages\": 2}}],"
  "    \"urls\": [\"/w?pageNumber=0&perPage=2\", \"/w?pageNumber=1&perPage=2\"],"
  "    \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a name an option sets over the one the model records\", \"query\": [\"after\", \"marker\"],"
  "    \"options\": {\"cursorParam\": \"after\"}, \"page\": {\"cursor\": \"body.next_marker\", \"param\": {\"cursor\": \"marker\"}},"
  "    \"answers\": [{\"res\": {\"next_marker\": \"m2\"}}, {\"res\": {\"next_marker\": null}}],"
  "    \"urls\": [\"/w\", \"/w?after=m2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a first page an option sets over the one the model records\", \"query\": [\"page\"],"
  "    \"options\": {\"startPage\": 1}, \"page\": {\"start\": 0}, \"answers\": [{\"res\": {\"totalPages\": 1}}],"
  "    \"urls\": [\"/w?page=1\"], \"paging\": {\"nextPage\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a place whose name holds a dot\", \"page\": {\"next\": \"body.@odata.nextLink\"},"
  "    \"answers\": [{\"res\": {\"@odata.nextLink\": \"http://api.test/w?skip=2\"}}, {\"res\": {}}],"
  "    \"urls\": [\"/w\", \"/w?skip=2\"], \"paging\": {\"next\": null, \"hasMore\": false}},"
  "  {\"name\": \"a place inside another whose name holds a dot\", \"page\": {\"cursor\": \"body.meta.next.id\"},"
  "    \"query\": [\"cursor\"], \"answers\": [{\"res\": {\"meta\": {\"next.id\": \"c2\"}}}, {\"res\": {\"meta\": {}}}],"
  "    \"urls\": [\"/w\", \"/w?cursor=c2\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"a first page an option sets on a route that declares no page\", \"options\": {\"startPage\": 1},"
  "    \"answers\": [{\"res\": {\"next_page\": 2}}, {\"res\": {}}],"
  "    \"urls\": [\"/w?page=1\", \"/w?page=2\"], \"paging\": {\"nextPage\": null, \"hasMore\": false}},"
  "  {\"name\": \"a first page an option sets on a route that takes a cursor\", \"options\": {\"startPage\": 1},"
  "    \"query\": [\"cursor\"], \"answers\": [{\"res\": {}}], \"urls\": [\"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false}},"
  "  {\"name\": \"GraphQL cursors\", \"vars\": [\"after\"], \"body\": {\"query\": \"q\"},"
  "    \"answers\": [{\"res\": {\"data\": {\"w\": {\"pageInfo\": {\"endCursor\": \"c2\", \"hasNextPage\": true}}}}},"
  "      {\"res\": {\"data\": {\"w\": {\"pageInfo\": {\"endCursor\": \"c3\", \"hasNextPage\": false}}}}}],"
  "    \"urls\": [\"/w\", \"/w\"], \"paging\": {\"cursor\": \"c3\", \"hasMore\": false, \"unreachable\": null},"
  "    \"bodies\": [{\"query\": \"q\", \"variables\": {}}, {\"query\": \"q\", \"variables\": {\"after\": \"c2\"}}]},"
  "  {\"name\": \"a null GraphQL cursor\", \"vars\": [\"after\"], \"body\": {\"query\": \"q\"},"
  "    \"answers\": [{\"res\": {\"data\": {\"w\": {\"pageInfo\": {\"endCursor\": null}}}}}],"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": null, \"hasMore\": false, \"unreachable\": null}},"
  "  {\"name\": \"a GraphQL cursor without its variable\", \"vars\": [], \"body\": {\"query\": \"q\"},"
  "    \"answers\": [{\"res\": {\"data\": {\"w\": {\"pageInfo\": {\"endCursor\": \"c2\", \"hasNextPage\": true}}}}}],"
  "    \"urls\": [\"/w\"], \"paging\": {\"cursor\": \"c2\", \"hasMore\": false, \"unreachable\": true}}"
  "]";

// A point as the generated config writes it.
static voxgig_value* paging_point(voxgig_value* c) {
  voxgig_value* names = getp(c, "vars");
  if (voxgig_is_list(names)) {
    voxgig_value* vars = v_list();
    for (size_t i = 0; i < voxgig_as_list(names)->len; i++) {
      voxgig_list_push(voxgig_as_list(vars), cmap(1, "name", voxgig_as_list(names)->items[i]));
    }
    voxgig_value* places = cmap(3, "connpath", v_str("data.w"), "cursor", v_str("pageInfo.endCursor"),
                                "more", v_str("pageInfo.hasNextPage"));
    return cmap(3, "kind", v_str("graphql"), "method", v_str("POST"),
                "graphql", cmap(2, "vars", vars, "page", places));
  }
  voxgig_value* transform = cmap(1, "res", v_str("`body.items`"));
  voxgig_value* page = getp(c, "page");
  if (voxgig_is_map(page)) {
    voxgig_value* parts = v_map();
    voxgig_map* m = voxgig_as_map(page);
    for (size_t i = 0; i < m->len; i++) {
      voxgig_value* held = m->entries[i].value;
      if (voxgig_is_string(held)) {
        char path[64];
        snprintf(path, sizeof(path), "`%s`", voxgig_as_string(held));
        held = v_str(path);
      }
      setp(parts, m->entries[i].key, held);
    }
    setp(transform, "page", parts);
  }
  voxgig_value* query = v_list();
  names = getp(c, "query");
  for (size_t i = 0; voxgig_is_list(names) && i < voxgig_as_list(names)->len; i++) {
    voxgig_value* name = voxgig_as_list(names)->items[i];
    voxgig_list_push(voxgig_as_list(query),
                     cmap(3, "name", name, "orig", name, "kind", v_str("query")));
  }
  voxgig_value* point = cmap(4, "kind", v_str("http"), "method", v_str("GET"),
                             "args", cmap(1, "query", query), "transform", transform);
  voxgig_value* fields = getp(c, "fields");
  if (voxgig_is_list(fields)) {
    setp(point, "method", v_str("POST"));
    setp(point, "fields", fields);
  }
  return point;
}

static voxgig_value* rep_paging_case(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)fd; (void)ctx; *e = NULL;
  voxgig_value* answer = (voxgig_value*)ud;
  voxgig_value* answers = getp(answer, "answers");
  if (voxgig_is_list(answers)) {
    size_t len = voxgig_as_list(answers)->len;
    answer = voxgig_as_list(answers)->items[(size_t)n < len ? (size_t)n - 1 : len - 1];
  }
  return fh_response(200, getp(answer, "res"), getp(answer, "headers"));
}

static void test_paging_follows_what_the_config_says(void) {
  if (!fh_present("paging")) return;
  voxgig_value* cases = json_parse(PAGING_CASES);
  CHECK(voxgig_is_list(cases), "paging: the cases are read");
  for (size_t i = 0; voxgig_is_list(cases) && i < voxgig_as_list(cases)->len; i++) {
    voxgig_value* c = voxgig_as_list(cases)->items[i];
    const char* name = get_str(c, "name");
    voxgig_value* calls;
    FhFeat feats[] = {{feature_paging_new(), getp(c, "options")}};
    FhHarness h = fh_make(fh_recorder(rep_paging_case, c, &calls), feats, 1);
    voxgig_value* paging = v_map();
    voxgig_list* urls = voxgig_as_list(getp(c, "urls"));
    voxgig_value* answers = getp(c, "answers");
    size_t pages = voxgig_is_list(answers) ? voxgig_as_list(answers)->len : 1;
    for (size_t n = 0; n < urls->len; n++) {
      FhOpSpec o = op_list_path("/w");
      o.point = paging_point(c);
      o.method = get_str(o.point, "method");
      o.body = v_clone(getp(c, "body"));
      o.ctrl = cmap(1, "paging", paging);
      fh_op(&h, o);
      char url[64];
      snprintf(url, sizeof(url), "http://api.test%s", voxgig_as_string(urls->items[n]));
      CHECK_STR_EQ(rec_url(calls, (int)n), url, name);
      voxgig_value* bodies = getp(c, "bodies");
      if (voxgig_is_list(bodies)) {
        const char* sent = get_str(rec_fetchdef(calls, (int)n), "body");
        CHECK(sent && v_eq(json_parse(sent), voxgig_as_list(bodies)->items[n]), name);
      }
      if (n + 1 < pages) CHECK(v_eq(getp(paging, "hasMore"), v_bool(true)), name);
      voxgig_map* record = voxgig_as_map(getp(c, "paging"));
      for (size_t p = 0; n + 1 == pages && p < record->len; p++) {
        voxgig_value* got = getp(paging, record->entries[p].key);
        voxgig_value* want = record->entries[p].value;
        CHECK(v_is_null(want) ? v_is_noval(got) : v_eq(got, want), name);
      }
    }
  }
}

static FhOpSpec op_numbered(FhOpSpec o) {
  o.point = paging_point(cmap(1, "query", clist(1, v_str("page"))));
  return o;
}

static void test_paging_stamps_page_limit_and_reads_headers(void) {
  if (!fh_present("paging")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_paging_headers, NULL, &calls);
  Feature* f = feature_paging_new();
  FhFeat feats[] = {{f, cmap(1, "limit", v_num(2))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_numbered(op_list_path("/w")));
  CHECK(strstr(rec_url(calls, 0), "page=1") != NULL, "paging: page=1 stamped");
  CHECK(strstr(rec_url(calls, 0), "limit=2") != NULL, "paging: limit=2 stamped");
  voxgig_value* paging = res.result->paging;
  CHECK_INT_EQ(to_int(getp(paging, "nextPage")), 2, "paging: nextPage 2");
  CHECK_INT_EQ(to_int(getp(paging, "totalCount")), 5, "paging: totalCount 5");
  CHECK_STR_EQ(get_str(paging, "next"), "/w?page=2", "paging: next");
}

static void test_paging_body_cursor_and_explicit_cursor(void) {
  if (!fh_present("paging")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(rep_paging_cursor, NULL, &calls);
  Feature* f = feature_paging_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpSpec o = op_list_path("/w");
  o.ctrl = cmap(1, "paging", cmap(1, "cursor", v_str("xyz")));
  FhOpResult res = fh_op(&h, o);
  CHECK(strstr(rec_url(calls, 0), "cursor=xyz") != NULL, "paging: cursor=xyz stamped");
  voxgig_value* paging = res.result->paging;
  CHECK_STR_EQ(get_str(paging, "cursor"), "abc", "paging: cursor abc");
  bool hm = false;
  CHECK(get_bool(paging, "hasMore", &hm) && hm, "paging: hasMore true");
}

static voxgig_value* rep_paging_next_cursor(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  const char* pages[] = { "c3", "c6" };
  return fh_response(200, cmap(1, "next", n <= 2 ? v_str(pages[n - 1]) : v_null()), v_undef());
}
static voxgig_value* rep_paging_next_url(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  const char* pages[] = { "http://api.test/v2/w?cursor=c%2F3&limit=3", "/v2/w?cursor=c6" };
  return fh_response(200, cmap(1, "next", n <= 2 ? v_str(pages[n - 1]) : v_null()), v_undef());
}
static voxgig_value* rep_paging_link(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  const char* links[] = { "<http://api.test/w?after=b3>; rel=\"next\"", "</w?after=b6>; rel=\"next\"" };
  return fh_response(200, clist(0), n <= 2 ? cmap(1, "link", v_str(links[n - 1])) : v_undef());
}

static voxgig_value* rep_paging_query_only(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  const char* links[] = { "</v1/items?page=2>; rel=\"next\"", "<?page=3>; rel=\"next\"" };
  return fh_response(200, clist(0), n <= 2 ? cmap(1, "link", v_str(links[n - 1])) : v_undef());
}

static voxgig_value* rep_paging_path_relative(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  const char* links[] = { "</v1/items?page=2>; rel=\"next\"", "<more?page=3>; rel=\"next\"" };
  return fh_response(200, clist(0), n <= 2 ? cmap(1, "link", v_str(links[n - 1])) : v_undef());
}

static voxgig_value* rep_paging_foreign(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, clist(0), cmap(1, "link", v_str("<https://elsewhere.test/w?after=b3>; rel=\"next\"")));
}
static voxgig_value* rep_paging_slash_cursor(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, cmap(1, "next", n == 1 ? v_str("/c3") : v_null()), v_undef());
}

// A page that links to each of these in turn, then to nothing.
static voxgig_value* rep_paging_linking(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)fd; (void)ctx; *e = NULL;
  voxgig_value* link = voxgig_getelem((voxgig_value*)ud, v_int(n - 1), v_undef());
  if (!voxgig_is_string(link)) return fh_response(200, clist(0), v_undef());
  char text[256];
  snprintf(text, sizeof(text), "<%s>; rel=\"next\"", voxgig_as_string(link));
  return fh_response(200, clist(0), cmap(1, "link", v_str(text)));
}

// The documented hasMore loop, one request per page, of an operation that takes
// a page number and declares the servers of the point given.
static voxgig_value* paging_walk_at(FhReplyFn reply, void* ud, voxgig_value* options, voxgig_value* point,
                                    voxgig_value** paging) {
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(reply, ud, &calls);
  Feature* f = feature_paging_new();
  FhFeat feats[] = {{f, options}};
  FhHarness h = fh_make(srv, feats, 1);
  *paging = v_map();
  FhOpSpec o = op_numbered(op_list_path("/w"));
  if (point) setp(o.point, "servers", getp(point, "servers"));
  o.ctrl = cmap(1, "paging", *paging);
  fh_op(&h, o);
  bool more = false;
  while (get_bool(*paging, "hasMore", &more) && more && rec_count(calls) < 4) {
    fh_op(&h, o);
  }
  return calls;
}

static voxgig_value* paging_walk_with(FhReplyFn reply, voxgig_value* options, voxgig_value** paging) {
  return paging_walk_at(reply, NULL, options, NULL, paging);
}

static voxgig_value* paging_walk(FhReplyFn reply, voxgig_value** paging) {
  return paging_walk_with(reply, v_undef(), paging);
}

static void check_walk_n(voxgig_value* calls, voxgig_value* paging, const char** want, int n,
                         const char* label) {
  CHECK_INT_EQ(rec_count(calls), n, label);
  for (int i = 0; i < n && i < rec_count(calls); i++) {
    CHECK_STR_EQ(rec_url(calls, i), want[i], label);
  }
  bool more = true;
  CHECK(get_bool(paging, "hasMore", &more) && !more, label);
}

static void check_walk(voxgig_value* calls, voxgig_value* paging, const char** want, const char* label) {
  check_walk_n(calls, paging, want, 3, label);
}

static void test_paging_foreign_link_ends_the_walk(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk(rep_paging_foreign, &paging);
  const char* want[] = { "http://api.test/w?page=1" };
  check_walk_n(calls, paging, want, 1, "paging: a foreign link ends the walk");
  CHECK_STR_EQ(get_str(paging, "foreign"), "https://elsewhere.test/w?after=b3", "paging: the foreign link is kept");
}

// A point whose operation declares this server.
static voxgig_value* declaring(const char* url) {
  return cmap(1, "servers", clist(1, cmap(1, "url", v_str(url))));
}

static void test_paging_a_link_to_a_server_the_operation_declares_is_followed_there(void) {
  if (!fh_present("paging")) return;
  const char* want[] = { "http://api.test/w?page=1", "https://files.api.test/v1/w?after=b3" };
  voxgig_value* links = clist(1, v_str(want[1]));
  voxgig_value* paging;
  voxgig_value* calls = paging_walk_at(rep_paging_linking, links, v_undef(),
                                       declaring("https://files.api.test/v1"), &paging);
  check_walk_n(calls, paging, want, 2, "paging: a declared server's link is followed there");
  CHECK(v_is_noval(getp(paging, "foreign")), "paging: no foreign link");
  calls = paging_walk_at(rep_paging_linking, links, v_undef(), NULL, &paging);
  check_walk_n(calls, paging, want, 1, "paging: the same link where none is declared");
  CHECK_STR_EQ(get_str(paging, "foreign"), want[1], "paging: the foreign link is kept");
}

static void test_paging_one_path_on_two_of_the_servers_is_two_requests(void) {
  if (!fh_present("paging")) return;
  const char* want[] = { "http://api.test/w?page=1", "https://files.api.test/w?page=1" };
  voxgig_value* again = v_str(want[1]);
  voxgig_value* paging;
  voxgig_value* calls = paging_walk_at(rep_paging_linking, clist(3, again, again, again), v_undef(),
                                       declaring("https://files.api.test"), &paging);
  check_walk_n(calls, paging, want, 2, "paging: one path on two of the servers");
  CHECK(v_eq(getp(paging, "unreachable"), v_bool(true)), "paging: the repeated page is unreachable");
}

static void test_paging_a_path_in_a_link_from_a_declared_server_it_followed_stays_on_that_server(void) {
  if (!fh_present("paging")) return;
  const char* want[] = { "http://api.test/w?page=1", "https://files.api.test/v1/w?after=b3",
    "https://files.api.test/v1/w?after=c4" };
  voxgig_value* links = clist(2, v_str(want[1]), v_str("/v1/w?after=c4"));
  voxgig_value* paging;
  voxgig_value* calls = paging_walk_at(rep_paging_linking, links, v_undef(),
                                       declaring("https://files.api.test/v1"), &paging);
  check_walk(calls, paging, want, "paging: a path stays on the declared server it came from");
}

static void test_paging_cursor_mode_sends_a_slash_cursor(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk_with(rep_paging_slash_cursor, cmap(1, "next", v_str("cursor")), &paging);
  // The harness writes query values unescaped.
  const char* want[] = { "http://api.test/w?page=1", "http://api.test/w?cursor=/c3" };
  check_walk_n(calls, paging, want, 2, "paging: next cursor sends a / cursor");
}

static void test_paging_body_next_is_sent_as_the_cursor(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk(rep_paging_next_cursor, &paging);
  const char* want[] = {
    "http://api.test/w?page=1", "http://api.test/w?cursor=c3", "http://api.test/w?cursor=c6",
  };
  check_walk(calls, paging, want, "paging: a body next is the cursor");
}

static void test_paging_body_next_url_is_the_next_request(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk(rep_paging_next_url, &paging);
  // The harness writes query values unescaped, so the decoded cursor shows.
  const char* want[] = {
    "http://api.test/w?page=1", "http://api.test/v2/w?cursor=c/3&limit=3",
    "http://api.test/v2/w?cursor=c6",
  };
  check_walk(calls, paging, want, "paging: a body next URL is the next request");
}

static void test_paging_link_next_url_is_the_next_request(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk(rep_paging_link, &paging);
  const char* want[] = {
    "http://api.test/w?page=1", "http://api.test/w?after=b3", "http://api.test/w?after=b6",
  };
  check_walk(calls, paging, want, "paging: a Link next URL is the next request");
}

static void test_paging_query_only_link_keeps_the_path(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk(rep_paging_query_only, &paging);
  const char* want[] = {
    "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/items?page=3",
  };
  check_walk(calls, paging, want, "paging: a query-only Link keeps the path");
}

static void test_paging_path_relative_link_resolves_against_the_request(void) {
  if (!fh_present("paging")) return;
  voxgig_value* paging;
  voxgig_value* calls = paging_walk(rep_paging_path_relative, &paging);
  const char* want[] = {
    "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/more?page=3",
  };
  check_walk(calls, paging, want, "paging: a path-relative Link resolves against the request");
}

static void test_paging_non_list_not_paged(void) {
  if (!fh_present("paging")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_paging_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_numbered(op_load_path("/w/1")));
  CHECK(strstr(rec_url(calls, 0), "page=") == NULL, "paging: no page param on load");
}

static void test_paging_inactive_stamps_nothing(void) {
  if (!fh_present("paging")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_paging_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_numbered(op_list_path("/w")));
  CHECK(strstr(rec_url(calls, 0), "page=") == NULL, "paging inactive: no stamp");
}

// =============================================================================
// streaming
// =============================================================================

static void test_streaming_streams_list_items(void) {
  if (!fh_present("streaming")) return;
  FhClock clock = fh_clock_new();
  Fetcher* srv = fh_recorder(rep_stream_list, NULL, NULL);
  Feature* f = feature_streaming_new();
  FhFeat feats[] = {{f, cmap(2, "chunkDelay", v_num(5), "sleep", fh_sleep_fn(&clock))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_list_path("/w"));
  CHECK(res.result->streaming, "streaming: expected streaming result");
  CHECK(res.result->stream != NULL, "streaming: stream fn present");
  voxgig_value* seen = res.result->stream(res.result->stream_ud);
  CHECK(v_eq(seen, clist(3, v_str("a"), v_str("b"), v_str("c"))), "streaming: streamed items");
  CHECK_INT_EQ(fh_t(&clock), 15, "streaming: 15ms paced delay");
}

static void test_streaming_batches_with_chunksize(void) {
  if (!fh_present("streaming")) return;
  Fetcher* srv = fh_recorder(rep_stream_nums, NULL, NULL);
  Feature* f = feature_streaming_new();
  FhFeat feats[] = {{f, cmap(1, "chunkSize", v_num(2))}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_list_path("/w"));
  voxgig_value* batches = res.result->stream(res.result->stream_ud);
  voxgig_value* want = clist(3, clist(2, v_num(1), v_num(2)), clist(2, v_num(3), v_num(4)),
                            clist(1, v_num(5)));
  CHECK(v_eq(batches, want), "streaming: chunked batches");
}

static voxgig_value* rep_stream_empty(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)ud; (void)n; (void)fd; (void)ctx; *e = NULL;
  return fh_response(200, clist(0), v_undef());
}

static void test_streaming_failed_result_is_not_streamed(void) {
  if (!fh_present("streaming")) return;
  Fetcher* srv = fh_recorder(rep_503, NULL, NULL);
  Feature* f = feature_streaming_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_list_path("/w"));
  CHECK(!res.result->streaming && res.result->stream == NULL,
        "streaming: a failed result keeps no stream");
  CHECK_INT_EQ(fh_track_int(f, "opened"), 0, "streaming: a failed result opens nothing");
}

static void test_streaming_empty_list_streams_nothing(void) {
  if (!fh_present("streaming")) return;
  Fetcher* srv = fh_recorder(rep_stream_empty, NULL, NULL);
  Feature* f = feature_streaming_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  FhOpResult res = fh_op(&h, op_list_path("/w"));
  CHECK(res.result->stream != NULL, "streaming: an empty list still streams");
  if (res.result->stream != NULL) {
    voxgig_value* seen = res.result->stream(res.result->stream_ud);
    CHECK(v_eq(seen, clist(0)), "streaming: an empty list streams nothing");
  }
}

static void test_streaming_non_list_not_streamed(void) {
  if (!fh_present("streaming")) return;
  Feature* f = feature_streaming_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpResult res = fh_op(&h, op_load());
  CHECK(!res.result->streaming && res.result->stream == NULL,
        "streaming: no stream on a non-list op");
}

static void test_streaming_inactive_is_noop(void) {
  if (!fh_present("streaming")) return;
  Feature* f = feature_streaming_new();
  FhFeat feats[] = {{f, cmap(1, "active", v_bool(false))}};
  FhHarness h = fh_make(NULL, feats, 1);
  FhOpResult res = fh_op(&h, op_list_path("/w"));
  CHECK(!res.result->streaming, "streaming inactive: must not attach");
  CHECK_INT_EQ(fh_track_int(f, "opened"), 0, "streaming inactive: 0 opened");
}

// =============================================================================
// proxy
// =============================================================================

static void test_proxy_routes_through_proxy(void) {
  if (!fh_present("proxy")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_proxy_new();
  FhFeat feats[] = {{f, cmap(1, "url", v_str("http://proxy:8080"))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK_STR_EQ(get_str(rec_fetchdef(calls, 0), "proxy"), "http://proxy:8080",
               "proxy: annotation");
  CHECK_INT_EQ(fh_track_int(f, "routed"), 1, "proxy: 1 routed call");
}

static void test_proxy_bypasses_noproxy_hosts(void) {
  if (!fh_present("proxy")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_proxy_new();
  FhFeat feats[] = {{f, cmap(2, "url", v_str("http://proxy:8080"),
                            "noProxy", clist(1, v_str("api.test")))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK(v_is_noval(getp(rec_fetchdef(calls, 0), "proxy")), "proxy: noProxy bypass");
}

static void test_proxy_fromenv_reads_https_proxy(void) {
  if (!fh_present("proxy")) return;
  fh_setenv("HTTPS_PROXY", "http://env-proxy:8080");
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_proxy_new();
  FhFeat feats[] = {{f, cmap(1, "fromEnv", v_bool(true))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  fh_unsetenv("HTTPS_PROXY");
  CHECK_STR_EQ(get_str(rec_fetchdef(calls, 0), "proxy"), "http://env-proxy:8080",
               "proxy: env proxy");
}

static void test_proxy_fromenv_fills_an_empty_option(void) {
  if (!fh_present("proxy")) return;
  fh_setenv("HTTPS_PROXY", "http://env-proxy:8080");
  fh_setenv("NO_PROXY", "api.test");
  for (int listed = 0; listed < 2; listed++) {
    voxgig_value* calls;
    Fetcher* srv = fh_recorder(NULL, NULL, &calls);
    Feature* f = feature_proxy_new();
    voxgig_value* no_proxy = listed ? clist(1, v_str("other.test")) : clist(0);
    FhFeat feats[] = {{f, cmap(3, "fromEnv", v_bool(true), "url", v_str(""),
                              "noProxy", no_proxy)}};
    FhHarness h = fh_make(srv, feats, 1);
    fh_op(&h, op_load());
    if (listed) {
      CHECK_STR_EQ(get_str(rec_fetchdef(calls, 0), "proxy"), "http://env-proxy:8080",
                   "proxy: an empty url reads HTTPS_PROXY");
    } else {
      CHECK(v_is_noval(getp(rec_fetchdef(calls, 0), "proxy")),
            "proxy: an empty noProxy reads NO_PROXY");
    }
  }
  fh_unsetenv("HTTPS_PROXY");
  fh_unsetenv("NO_PROXY");
}

static void test_proxy_an_empty_url_is_no_url(void) {
  if (!fh_present("proxy")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_proxy_new();
  FhFeat feats[] = {{f, cmap(2, "url", v_str(""), "noProxy", clist(0))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK(v_is_noval(getp(rec_fetchdef(calls, 0), "proxy")), "proxy: an empty url");
}

static void test_proxy_no_url_is_noop(void) {
  if (!fh_present("proxy")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_proxy_new();
  FhFeat feats[] = {{f, v_undef()}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK(v_is_noval(getp(rec_fetchdef(calls, 0), "proxy")), "proxy: no annotation");
}

static void test_proxy_inactive_does_not_wrap(void) {
  if (!fh_present("proxy")) return;
  voxgig_value* calls;
  Fetcher* srv = fh_recorder(NULL, NULL, &calls);
  Feature* f = feature_proxy_new();
  FhFeat feats[] = {{f, cmap(2, "active", v_bool(false), "url", v_str("http://proxy:8080"))}};
  FhHarness h = fh_make(srv, feats, 1);
  fh_op(&h, op_load());
  CHECK(v_is_noval(getp(rec_fetchdef(calls, 0), "proxy")), "proxy inactive: no route");
}

// =============================================================================
// composition
// =============================================================================

static void test_composition_cache_hit_skips_simulated_failure(void) {
  if (!fh_present("cache,netsim")) return;
  Feature* nf = feature_netsim_new();
  Feature* cf = feature_cache_new();
  FhFeat feats[] = {
    {nf, cmap(1, "failEvery", v_num(2))},
    {cf, cmap(1, "ttl", v_num(10000))},
  };
  FhHarness h = fh_make(NULL, feats, 2);
  CHECK(fh_op(&h, op_load_path("/w")).ok, "composition: first load ok");
  CHECK(fh_op(&h, op_load_path("/w")).ok, "composition: second load hits cache");
  CHECK_INT_EQ(fh_track_int(nf, "calls"), 1, "composition: 1 simulated call");
}

// =============================================================================


// =============================================================================
// file transfers: retry, metrics, audit, validate
// =============================================================================

typedef struct {
  int64_t statuses[4];
  int nstatus;
  voxgig_value* bodies; // what each call's body read as
  const void* last;
  int distinct;
  bool break_body;
} FtServer;

static voxgig_value* ft_broken(void* ud, voxgig_value* arg) {
  int* at = (int*)ud;
  if (v_str_eq(arg, "cancel")) return voxgig_new_undef();
  if (0 == (*at)++) return v_str("half");
  return cmap(1, "error", v_str("the body broke"));
}

static voxgig_value* ft_reply(void* ud, int64_t n, voxgig_value* fetchdef, Context* ctx,
                              PNError** err) {
  (void)ctx;
  *err = NULL;
  FtServer* srv = (FtServer*)ud;
  voxgig_value* body = getp(fetchdef, "body");
  char text[256] = "";
  if (voxgig_is_func(body)) {
    if (body != srv->last) srv->distinct++;
    srv->last = body;
    size_t len = 0;
    for (voxgig_value* c; voxgig_is_string(c = call_vfn(body, voxgig_new_undef())) &&
         0 < voxgig_string_len(c);) {
      len += (size_t)snprintf(text + len, sizeof(text) - len, "%s", voxgig_as_string(c));
    }
  } else if (voxgig_is_string(body)) {
    snprintf(text, sizeof(text), "%s", voxgig_as_string(body));
  }
  voxgig_list_push(voxgig_as_list(srv->bodies), v_str(text));
  int64_t status = n <= srv->nstatus ? srv->statuses[n - 1] : 200;
  voxgig_value* res = fh_response(status, cmap(1, "id", v_str("e1")), v_undef());
  if (srv->break_body) {
    int* at = (int*)calloc(1, sizeof(int));
    setp(res, "stream", vfn(ft_broken, at));
  }
  return res;
}

static int FT_REOPENED = 0;

static voxgig_value* ft_parts(void* ud, voxgig_value* arg) {
  (void)arg;
  int* at = (int*)ud;
  const char* parts[] = { "a", "b", "c" };
  return *at < 3 ? v_str(parts[(*at)++]) : voxgig_new_undef();
}

static voxgig_value* ft_reopen(void* ud, voxgig_value* arg) {
  (void)ud; (void)arg;
  FT_REOPENED++;
  return vfn(ft_parts, calloc(1, sizeof(int)));
}

static FhOpSpec ft_put(const char* method, voxgig_value* body, bool reopen) {
  FhOpSpec o; memset(&o, 0, sizeof(o));
  o.entity = "episode"; o.op = "update"; o.method = method;
  o.reqdata = cmap(1, "id", v_str("e1"));
  o.body = body;
  o.reopen = reopen ? vfn(ft_reopen, NULL) : NULL;
  return o;
}

static FhHarness ft_retry(FtServer* srv, voxgig_value** calls) {
  srv->bodies = v_list();
  static FhClock clock;
  clock = fh_clock_new();
  Feature* rf = feature_retry_new();
  static FhFeat feats[1];
  feats[0].f = rf;
  feats[0].options = cmap(4, "retries", v_num(3), "minDelay", v_num(1), "jitter", v_bool(false),
    "sleep", fh_sleep_fn(&clock));
  return fh_make(fh_recorder(ft_reply, srv, calls), feats, 1);
}

static void test_retry_stream_reopened(void) {
  if (!fh_present("retry")) return;
  FtServer srv = { { 503, 503 }, 2, NULL, NULL, 0, false };
  voxgig_value* calls;
  FhHarness h = ft_retry(&srv, &calls);
  FT_REOPENED = 0;
  FhOpResult res = fh_op(&h, ft_put("PUT", vfn(ft_parts, calloc(1, sizeof(int))), true));
  CHECK(res.ok, "retry stream: a PUT with reopen succeeds after its failures");
  CHECK_INT_EQ(rec_count(calls), 3, "retry stream: three calls");
  CHECK_INT_EQ(FT_REOPENED, 2, "retry stream: reopen called twice");
  CHECK_INT_EQ(srv.distinct, 3, "retry stream: each attempt a different stream");
  bool whole = true;
  for (int i = 0; i < 3; i++) whole = whole && v_str_eq(voxgig_getelem(srv.bodies, v_int(i), NULL), "abc");
  CHECK(whole, "retry stream: each body sent whole");
}

static void test_retry_stream_spent(void) {
  if (!fh_present("retry")) return;
  FtServer srv = { { 503, 503, 503 }, 3, NULL, NULL, 0, false };
  voxgig_value* calls;
  FhHarness h = ft_retry(&srv, &calls);
  FhOpResult res = fh_op(&h, ft_put("PUT", vfn(ft_parts, calloc(1, sizeof(int))), false));
  CHECK_INT_EQ(rec_count(calls), 1, "retry spent: one call");
  CHECK_STR_EQ(fh_err_code(res.err), "binary_source_spent", "retry spent: binary_source_spent");
  CHECK(NULL != res.err && NULL != strstr(res.err->msg, "status 503") &&
    NULL != strstr(res.err->msg, "cannot be sent again"), "retry spent: the message");
  CHECK(NULL != res.err && NULL != res.err->cause && 503 == res.err->cause->status,
    "retry spent: the cause is the 503");
}

static void test_retry_stream_post_not_repeated(void) {
  if (!fh_present("retry")) return;
  FtServer srv = { { 503 }, 1, NULL, NULL, 0, false };
  voxgig_value* calls;
  FhHarness h = ft_retry(&srv, &calls);
  FhOpResult res = fh_op(&h, ft_put("POST", vfn(ft_parts, calloc(1, sizeof(int))), true));
  CHECK_INT_EQ(rec_count(calls), 1, "retry post: one call");
  CHECK(!res.ok && NULL != res.result && 503 == res.result->status, "retry post: the 503 returned");
}

static void test_retry_stream_post_keyed(void) {
  if (!fh_present("retry")) return;
  FtServer srv = { { 503 }, 1, NULL, NULL, 0, false };
  voxgig_value* calls;
  FhHarness h = ft_retry(&srv, &calls);
  FhOpSpec o = ft_put("POST", vfn(ft_parts, calloc(1, sizeof(int))), true);
  o.headers = cmap(1, "Idempotency-Key", v_str("k1"));
  FhOpResult res = fh_op(&h, o);
  CHECK_INT_EQ(rec_count(calls), 2, "retry keyed post: two calls");
  CHECK(res.ok, "retry keyed post: success");
}

static void test_retry_bytes_unchanged(void) {
  if (!fh_present("retry")) return;
  FtServer srv = { { 503, 503 }, 2, NULL, NULL, 0, false };
  voxgig_value* calls;
  FhHarness h = ft_retry(&srv, &calls);
  FhOpResult res = fh_op(&h, ft_put("POST", v_str("bytes"), false));
  CHECK_INT_EQ(rec_count(calls), 3, "retry bytes: three calls");
  CHECK(res.ok, "retry bytes: success");
}

static void test_retry_download_body_not_retried(void) {
  if (!fh_present("retry")) return;
  FtServer srv = { { 200 }, 1, NULL, NULL, 0, true };
  voxgig_value* calls;
  FhHarness h = ft_retry(&srv, &calls);
  FhOpSpec o; memset(&o, 0, sizeof(o));
  o.entity = "episode"; o.op = "load"; o.reqmatch = cmap(1, "id", v_str("e1"));
  o.ctrl = cmap(1, "transfer", cmap(2, "slot", v_str("audio"), "direction", v_str("read")));
  FhOpResult res = fh_op(&h, o);
  CHECK(res.ok && 1 == rec_count(calls), "retry download: the 200 after one call");
  PNError* err = NULL;
  uint8_t buf[16];
  while (0 < response_body_read(res.ctx->response, buf, sizeof(buf), &err)) {}
  CHECK(NULL != err && 1 == rec_count(calls), "retry download: the body fails, not requested again");
}

// =============================================================================
// an answer the SDK does not hand on is let go, once
// =============================================================================

typedef struct {
  int64_t statuses[4];
  int nstatus;
  int64_t* clock; // advanced by lag on each call, when set
  int64_t lag;
  bool fail;      // an error comes beside each answer
  int released[4];
} LgServer;

static voxgig_value* lg_stream(void* ud, voxgig_value* arg) {
  if (v_str_eq(arg, "cancel")) (*(int*)ud)++;
  return voxgig_new_undef();
}

static voxgig_value* lg_reply(void* ud, int64_t n, voxgig_value* fetchdef, Context* ctx,
                              PNError** err) {
  (void)fetchdef;
  LgServer* srv = (LgServer*)ud;
  if (NULL != srv->clock) *srv->clock += srv->lag;
  int64_t status = n <= srv->nstatus ? srv->statuses[n - 1] : 200;
  voxgig_value* res = fh_response(status, cmap(1, "id", v_str("w1")), v_undef());
  setp(res, "stream", vfn(lg_stream, &srv->released[n < 4 ? n - 1 : 3]));
  *err = srv->fail ? context_make_error(ctx, "boom", "boom") : NULL;
  return res;
}

static FhHarness lg_retry(LgServer* srv, voxgig_value* sleep) {
  FhFeat feats[] = {{feature_retry_new(), cmap(4, "retries", v_num(3), "minDelay", v_num(1),
    "jitter", v_bool(false), "sleep", sleep)}};
  return fh_make(fh_recorder(lg_reply, srv, NULL), feats, 1);
}

static voxgig_value* lg_raise(void* ud, voxgig_value* arg) {
  (void)arg;
  *(volatile int*)ud = 1;
  return voxgig_new_undef();
}

static void test_letgo_retry(void) {
  if (!fh_present("retry")) return;
  FhClock clock = fh_clock_new();
  LgServer srv = { { 503, 503 }, 2, NULL, 0, false, { 0 } };
  FhHarness h = lg_retry(&srv, fh_sleep_fn(&clock));
  FhOpResult res = fh_op(&h, op_load());
  char got[32];
  snprintf(got, sizeof(got), "%d %d %d", srv.released[0], srv.released[1], srv.released[2]);
  CHECK(res.ok, "let go: retry succeeds on its third attempt");
  CHECK_STR_EQ(got, "1 1 0", "let go: each answer retry tries again after, once");

  LgServer spent = { { 503 }, 1, NULL, 0, false, { 0 } };
  h = lg_retry(&spent, fh_sleep_fn(&clock));
  res = fh_op(&h, ft_put("PUT", vfn(ft_parts, calloc(1, sizeof(int))), false));
  CHECK_STR_EQ(fh_err_code(res.err), "binary_source_spent", "let go: a spent stream");
  CHECK_INT_EQ(spent.released[0], 1, "let go: the answer a spent stream ends on, once");

  static volatile int flag;
  flag = 0;
  LgServer waited = { { 503 }, 1, NULL, 0, false, { 0 } };
  h = lg_retry(&waited, vfn(lg_raise, (void*)&flag));
  FhOpSpec o = op_load();
  o.ctrl = cmap(1, "signal", cancel_signal(&flag));
  res = fh_op(&h, o);
  CHECK_STR_EQ(fh_err_code(res.err), "request_aborted", "let go: the caller ends the wait");
  CHECK_INT_EQ(waited.released[0], 1, "let go: the answer in hand when the wait ends, once");
}

static void test_letgo_timeout(void) {
  if (!fh_present("timeout")) return;
  int released[2];
  for (int i = 0; i < 2; i++) {
    FhClock clock = fh_clock_new();
    LgServer srv = { { 200 }, 1, clock.t, 60, 1 == i, { 0 } };
    FhFeat feats[] = {{feature_timeout_new(), cmap(2, "ms", v_num(10), "now", fh_now_fn(&clock))}};
    FhHarness h = fh_make(fh_recorder(lg_reply, &srv, NULL), feats, 1);
    CHECK_STR_EQ(fh_err_code(fh_op(&h, op_load()).err), "timeout", "let go: the deadline passed");
    released[i] = srv.released[0];
  }
  char got[48];
  snprintf(got, sizeof(got), "late %d, beside an error %d", released[0], released[1]);
  CHECK_STR_EQ(got, "late 1, beside an error 1", "let go: the answer timeout refuses, once");
}

typedef struct {
  const char* shape;
  int released;
} LgCached;

static voxgig_value* lg_cached(void* ud, int64_t n, voxgig_value* fetchdef, Context* ctx,
                               PNError** err) {
  (void)n; (void)fetchdef; (void)ctx;
  LgCached* c = (LgCached*)ud;
  bool null_body = 0 == strcmp(c->shape, "a null body");
  voxgig_value* res = null_body || 0 == strcmp(c->shape, "read by its json")
    ? fh_response(200, cmap(1, "id", v_str("w1")), v_undef())
    : cmap(3, "status", v_num(200), "statusText", v_str("OK"), "headers",
        0 == strcmp(c->shape, "another type than JSON")
          ? cmap(1, "content-type", v_str("audio/wav")) : v_map());
  if (null_body) voxgig_map_set(voxgig_as_map(res), "body", v_null());
  setp(res, "stream", vfn(lg_stream, &c->released));
  *err = NULL;
  return res;
}

static void test_letgo_cache(void) {
  if (!fh_present("cache")) return;
  LgCached shapes[] = { { "no reader", 0 }, { "a null body", 0 }, { "read by its json", 0 },
    { "another type than JSON", 0 } };
  for (int i = 0; i < 4; i++) {
    FhFeat feats[] = {{feature_cache_new(), v_undef()}};
    FhHarness h = fh_make(fh_recorder(lg_cached, &shapes[i], NULL), feats, 1);
    fh_op(&h, op_load_path("/w/1"));
  }
  char got[96];
  snprintf(got, sizeof(got), "no reader %d, a null body %d, read by its json %d, another type than JSON %d",
    shapes[0].released, shapes[1].released, shapes[2].released, shapes[3].released);
  CHECK_STR_EQ(got, "no reader 1, a null body 1, read by its json 0, another type than JSON 0",
    "let go: the answer a replay stands in for, its body unread, once");
}

static voxgig_value* ft_transfer(const char* direction, const char* key, voxgig_value* value) {
  voxgig_value* t = cmap(2, "slot", v_str("audio"), "direction", v_str(direction));
  if (NULL != key) setp(t, key, value);
  return cmap(1, "transfer", t);
}

static void test_metrics_audit_bytes_moved(void) {
  if (!fh_present("metrics,audit")) return;
  voxgig_value* sunk = v_list();
  Feature* mf = feature_metrics_new();
  Feature* af = feature_audit_new();
  FhFeat feats[] = {{mf, v_undef()}, {af, cmap(1, "sink", vfn(collect_fn, sunk))}};
  FhHarness h = fh_make(NULL, feats, 2);
  FhOpSpec a = ak_load(ak_audio());
  a.ctrl = ft_transfer("read", "count", v_num(5));
  fh_op(&h, a);
  FhOpSpec b = ak_load(ak_audio());
  b.ctrl = ft_transfer("read", "bytes", v_str("abc"));
  fh_op(&h, b);
  FhOpSpec c; memset(&c, 0, sizeof(c));
  c.entity = "episode"; c.op = "update"; c.reqdata = ak_audio(); c.body = v_str("four");
  c.ctrl = ft_transfer("write", NULL, NULL);
  fh_op(&h, c);
  FhOpSpec d; memset(&d, 0, sizeof(d));
  d.entity = "episode"; d.op = "list";
  fh_op(&h, d);
  voxgig_value* t = feature_track(mf);
  voxgig_value* total = getp(getp(t, "total"), "bytes");
  CHECK(8 == to_int(getp(total, "read")) && 4 == to_int(getp(total, "written")),
    "metrics: total bytes read 8, written 4");
  voxgig_value* load = getp(getp(getp(t, "ops"), "episode.load:audio"), "bytes");
  CHECK(8 == to_int(getp(load, "read")) && 0 == to_int(getp(load, "written")),
    "metrics: episode.load:audio read 8");
  CHECK(v_is_noval(getp(getp(getp(t, "ops"), "episode.list"), "bytes")),
    "metrics: a bucket without a transfer keeps its shape");
  int64_t want[] = { 5, 3, 4 };
  for (int i = 0; i < 3; i++) {
    voxgig_value* r = voxgig_getelem(sunk, v_int(i), v_undef());
    CHECK(v_str_eq(getp(r, "slot"), "audio") && want[i] == to_int(getp(r, "bytes")),
      "audit: a transfer's record names its slot and bytes");
  }
  voxgig_value* last = voxgig_getelem(sunk, v_int(3), v_undef());
  CHECK(v_is_noval(getp(last, "slot")) && v_is_noval(getp(last, "bytes")),
    "audit: a plain operation's record has neither");
  char* text = voxgig_jsonify(clist(2, t, sunk), NULL);
  CHECK(NULL == strstr(text, "abc") && NULL == strstr(text, "four"), "nothing holds the bytes");
  free(text);
}

#if defined(__has_include)
#if __has_include("validate.h")
#include "validate.h"
#define FT_VALIDATE 1
#endif
#endif

#if defined(FT_VALIDATE)
static voxgig_value* FT_REPORTS = NULL;

static void ft_report(voxgig_value* report, void* ud) {
  (void)ud;
  voxgig_list_push(voxgig_as_list(FT_REPORTS), voxgig_retain(report));
}

static FhOpResult ft_validated_as(const char* mode, bool strict, const BinaryField* given, size_t ngiven,
                                  voxgig_value* lifted, voxgig_value* reqdata) {
  char open[8];
  snprintf(open, sizeof(open), "%c$OPEN%c", (char)96, (char)96);
  voxgig_value* spec = cmap(1, "episode", cmap(1, "op", cmap(1, "create",
    cmap(3, open, v_bool(true), "title", v_str("`$STRING`"), "audio", v_str("`$STRING`")))));
  Feature* f = feature_validate_new();
  FhFeat feats[] = {{f, cmap(2, "strict", v_bool(strict), "mode", v_str(mode))}};
  FhHarness h = fh_make(NULL, feats, 1);
  feature_validate_spec(f, spec);
  FT_REPORTS = v_list();
  feature_validate_on_invalid(f, ft_report, NULL);
  FhOpSpec o; memset(&o, 0, sizeof(o));
  o.entity = "episode"; o.op = "create";
  o.reqdata = reqdata;
  o.given = given;
  o.ngiven = ngiven;
  o.lifted = lifted;
  return fh_op(&h, o);
}

static FhOpResult ft_validated(bool strict, const BinaryField* given, size_t ngiven,
                               voxgig_value* lifted, voxgig_value* title) {
  return ft_validated_as("throw", strict, given, ngiven, lifted, cmap(1, "title", title));
}
#endif

static void test_validate_holds_an_action_to_what_its_own_route_takes(void) {
  if (!fh_present("validate")) return;
#if defined(FT_VALIDATE)
  Feature* f = feature_validate_new();
  FhFeat feats[] = {{f, v_map()}};
  FhHarness h = fh_make(NULL, feats, 1);
  feature_validate_spec(f, cmap(1, "episode", cmap(2,
    "op", cmap(1, "create", cmap(2, "`$OPEN`", v_bool(true), "title", v_str("`$STRING`"))),
    "action", cmap(1, "create", cmap(1, "publish",
      cmap(2, "title", v_str("`$ANY`"), "shelf", v_str("`$STRING`")))))));
  const char* cases[][3] = {{"publish", "shelf", NULL}, {"publish", "title", "shelf"},
    {NULL, "shelf", "title"}, {"copy", "title", NULL}};
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    const char *action = cases[i][0], *lacks = cases[i][2];
    FhOpSpec o; memset(&o, 0, sizeof(o));
    o.entity = "episode"; o.op = "create";
    o.reqdata = cmap(1, cases[i][1], v_str("a"));
    o.point = NULL == action ? v_map() : cmap(1, "select", cmap(1, "$action", v_str(action)));
    FhOpResult res = fh_op(&h, o);
    CHECK((NULL == lacks) == res.ok, "validate: an action is held to what its own route takes");
    char named[32];
    snprintf(named, sizeof(named), "field %s", NULL == lacks ? "" : lacks);
    CHECK(res.ok || (NULL != res.err && NULL != strstr(res.err->msg, named)), "validate: and names what it lacks");
  }
#endif
}

static void test_validate_binary_content(void) {
  if (!fh_present("validate")) return;
#if defined(FT_VALIDATE)
  BinaryField one[] = { { "audio", binary_bytes("RIFF", 4, NULL, "audio/wav") } };
  CHECK(ft_validated(false, one, 1, NULL, v_str("t")).ok, "validate: a source is file content");
  CHECK(ft_validated(true, one, 1, NULL, v_str("t")).ok, "validate: and under strict");
  BinaryField two[] = { { "audio", binary_bytes("a", 1, NULL, NULL) },
    { "audio", binary_bytes("b", 1, NULL, NULL) } };
  CHECK(ft_validated(false, two, 2, NULL, v_str("t")).ok, "validate: a list of sources");
  CHECK(ft_validated(false, NULL, 0, cmap(1, "audio", clist(2, v_str("x"), v_str("y"))), v_str("t")).ok,
    "validate: a list of strings is content");
  FhOpResult bad = ft_validated(false, NULL, 0, cmap(1, "audio", v_num(7)), v_str("t"));
  CHECK_STR_EQ(fh_err_code(bad.err), "validate_failed", "validate: a number is not content");
  CHECK(NULL != bad.err && NULL != strstr(bad.err->msg, "audio to be file content"),
    "validate: the message names the field");
  FhOpResult none = ft_validated(false, NULL, 0, NULL, v_str("t"));
  CHECK(!none.ok && NULL != none.err && NULL != strstr(none.err->msg, "audio"),
    "validate: a required binary field left out still fails");
  ft_validated(false, NULL, 0, cmap(1, "audio", v_str("SECRET-CONTENT")), v_num(1));
  char* reported = voxgig_jsonify(FT_REPORTS, NULL);
  CHECK(0 < voxgig_list_len(voxgig_as_list(FT_REPORTS)) && NULL == strstr(reported, "SECRET-CONTENT"),
    "validate: onInvalid never receives the content");
  free(reported);

  const char* modes[] = {"throw", "report"};
  for (int m = 0; m < 2; m++) {
    for (int64_t count = 1; count <= 2; count++) {
      ft_validated_as(modes[m], false, NULL, 0, cmap(1, "audio", v_num(7)),
        cmap(2, "title", 1 == count ? v_str("t") : v_num(5), "password", v_str("hunter22")));
      CHECK(1 == voxgig_list_len(voxgig_as_list(FT_REPORTS)), "validate: a wrong file reaches onInvalid once");
      voxgig_value* report = voxgig_getelem(FT_REPORTS, v_int(0), v_undef());
      voxgig_value* errs = getp(report, "errs");
      CHECK(voxgig_is_list(errs) && (size_t)count == voxgig_list_len(voxgig_as_list(errs)),
        "validate: with every error of the call");
      char* first = voxgig_stringify(voxgig_getelem(errs, v_int(0), v_undef()), -1);
      CHECK(NULL != strstr(first, "audio to be file content"), "validate: the file's first");
      free(first);
      CHECK(v_str_eq(getp(getp(report, "data"), "password"), "[redacted]"), "validate: and a masked record");
    }
  }
#endif
}

// =============================================================================
// the origins of the API
// =============================================================================

// Prices itself, and notes each request as bare or the API's.
static voxgig_value* rep_origin_noted(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)ctx; *e = NULL;
  voxgig_list_push(voxgig_as_list((voxgig_value*)ud), v_str(is_bare(fd) ? "bare" : "api"));
  return fh_response(200, v_map(), cmap(1, "x-cost", v_str("5")));
}

static void test_origin_cost_ratelimit_and_cache_leave_a_bare_request_out_of_what_they_count(void) {
  if (!fh_present("cost,ratelimit,cache")) return;
  FhClock clock = fh_clock_new();
  Feature* cost = feature_cost_new();
  Feature* rate = feature_ratelimit_new();
  Feature* cache = feature_cache_new();
  FhFeat feats[] = {
    {cost, cmap(1, "header", v_str("x-cost"))},
    {rate, cmap(4, "rate", v_num(1), "burst", v_num(3), "now", fh_now_fn(&clock),
                "sleep", fh_sleep_fn(&clock))},
    {cache, cmap(1, "ttl", v_num(10000))},
  };
  voxgig_value* sent = v_list();
  FhHarness h = fh_make(fh_recorder(rep_origin_noted, sent, NULL), feats, 3);
  for (int i = 0; i < 2; i++) {
    CtxSpec cs;
    memset(&cs, 0, sizeof(cs));
    PNError* err = NULL;
    voxgig_value* res = bare_request(make_context_util(cs, h.rootctx), "https://files.test/file",
                                     cmap(1, "method", v_str("GET")), &err);
    CHECK(NULL == err && 200 == to_int(getp(res, "status")), "origin: a bare request");
  }
  CHECK(v_eq(sent, clist(2, v_str("bare"), v_str("bare"))), "origin: both bare requests sent");
  voxgig_value* priced = feature_track(cost);
  CHECK_INT_EQ(to_int(getp(getp(priced, "total"), "attempts")), 0, "origin: no attempt priced");
  CHECK(v_is_noval(getp(priced, "last")), "origin: no price recorded");
  CHECK_INT_EQ(fh_track_int(cache, "miss") + fh_track_int(cache, "hit"), 0, "origin: none seen by the cache");

  fh_op(&h, op_load_path("/w/1"));
  CHECK_STR_EQ(get_str(getp(feature_track(cost), "last"), "source"), "header", "origin: priced by its header");
  fh_op(&h, op_load_path("/w/1"));
  CHECK(v_eq(sent, clist(3, v_str("bare"), v_str("bare"), v_str("api"))), "origin: one API request sent");
  CHECK_INT_EQ(to_int(getp(getp(feature_track(cost), "total"), "attempts")), 1, "origin: one attempt priced");
  CHECK_INT_EQ(fh_track_int(cache, "miss"), 1, "origin: one answer stored");
  CHECK_INT_EQ(fh_track_int(cache, "hit"), 1, "origin: one answer replayed");

  // The bucket holds three, so what is left of it shows what was taken.
  fh_op(&h, op_load_path("/w/2"));
  fh_op(&h, op_load_path("/w/3"));
  CHECK_INT_EQ(fh_track_int(rate, "throttled"), 0, "origin: a token for each API request");
  fh_op(&h, op_load_path("/w/4"));
  CHECK_INT_EQ(fh_track_int(rate, "throttled"), 1, "origin: and for no more");
}

// Prices itself, and names the URL that gave it, as this SDK's transport does,
// where the case has one.
static voxgig_value* rep_origin_answered(void* ud, int64_t n, voxgig_value* fd, Context* ctx, PNError** e) {
  (void)n; (void)fd; (void)ctx; *e = NULL;
  voxgig_value* res = fh_response(200, v_map(), cmap(1, "x-cost", v_str("5")));
  if (ud) setp(res, "url", v_str((const char*)ud));
  return res;
}

// The source of the price of a load on this point, NULL for none, whose answer
// names this URL, NULL for none.
static const char* priced_by(FhHarness* h, Feature* cost, voxgig_value* point) {
  FhOpSpec o = op_load_path("/planet/p01");
  o.point = point;
  CHECK(fh_op(h, o).ok, "origin: the priced load");
  const char* source = get_str(getp(feature_track(cost), "last"), "source");
  return source ? source : "";
}

static FhFeat pricing(Feature* cost) {
  FhFeat out = {cost, cmap(2, "header", v_str("x-cost"), "unit", v_num(1))};
  return out;
}

static void test_origin_cost_reads_a_price_only_from_an_answer_on_the_apis_origins(void) {
  if (!fh_present("cost")) return;
  const struct { const char* answered; voxgig_value* point; const char* source; } hops[] = {
    {"https://files.test/landed", declaring("https://files.test/v1"), "header"},
    {"https://elsewhere.test/landed", declaring("https://files.test/v1"), "unit"},
    {"https://files.test/landed", NULL, "unit"},
  };
  for (size_t i = 0; i < 3; i++) {
    Feature* cost = feature_cost_new();
    FhFeat feats[] = {pricing(cost)};
    FhHarness h = fh_make(fh_recorder(rep_origin_answered, (void*)hops[i].answered, NULL), feats, 1);
    CHECK_STR_EQ(priced_by(&h, cost, hops[i].point), hops[i].source, hops[i].answered);
  }
}

static void test_origin_cost_reads_a_price_from_an_answer_that_names_no_origin(void) {
  if (!fh_present("cost")) return;
  const char* bases[] = { "", "http://api.test" };
  for (size_t i = 0; i < 2; i++) {
    Feature* cost = feature_cost_new();
    FhFeat feats[] = {pricing(cost)};
    FhHarness h = fh_make_opts(cmap(1, "base", v_str(bases[i])),
                               fh_recorder(rep_origin_answered, NULL, NULL), feats, 1);
    // A transport given a relative URL, which its answer does not name either.
    h.base = "";
    CHECK_STR_EQ(priced_by(&h, cost, NULL), "header", bases[i]);
  }
}

static void test_origin_cost_behind_the_cache_reads_no_price_from_another_origins_answer(void) {
  if (!fh_present("cache,cost")) return;
  Feature* cost = feature_cost_new();
  Feature* cache = feature_cache_new();
  FhFeat feats[] = {{cache, cmap(1, "ttl", v_num(10000))}, pricing(cost)};
  Fetcher* server = fh_recorder(rep_origin_answered, "https://elsewhere.test/landed", NULL);
  FhHarness h = fh_make(server, feats, 2);
  const char* rounds[] = { "origin: stored", "origin: replayed" };
  for (size_t i = 0; i < 2; i++) {
    CHECK_STR_EQ(priced_by(&h, cost, declaring("https://files.test/v1")), "unit", rounds[i]);
  }
  CHECK_INT_EQ(fh_track_int(cache, "miss"), 1, "origin: one answer stored");
  CHECK_INT_EQ(fh_track_int(cache, "hit"), 1, "origin: one answer replayed");
}

int main(void) {
  // netsim
  RUN(test_netsim_fixed_latency_then_delegate);
  RUN(test_netsim_ranged_latency_in_min_max);
  RUN(test_netsim_equal_min_max_latency_exact);
  RUN(test_netsim_fail_times_returns_retryable_status);
  RUN(test_netsim_fail_every_fails_every_nth);
  RUN(test_netsim_fail_rate_with_seed_deterministic);
  RUN(test_netsim_error_times_connection_error);
  RUN(test_netsim_offline_fails_every_call);
  RUN(test_netsim_rate_limit_times_429_retry_after);
  RUN(test_netsim_keeps_the_last_max_records);
  RUN(test_netsim_inactive_does_not_wrap);
  RUN(test_netsim_body_cut);
  RUN(test_netsim_body_corrupt);
  RUN(test_netsim_body_stall);
  RUN(test_netsim_body_untouched);
  RUN(test_netsim_body_transfer_only);
  // retry
  RUN(test_retry_retries_transient_then_succeeds);
  RUN(test_retry_gives_up_after_budget);
  RUN(test_retry_does_not_retry_non_retryable_status);
  RUN(test_retry_retries_transport_error_then_returns_it);
  RUN(test_retry_a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is);
  RUN(test_retry_a_fingerprint_that_is_none_is_refused_once);
  RUN(test_retry_record_masks_a_secret_its_error_quotes);
  RUN(test_retry_retries_nil_transport_result);
  RUN(test_retry_honours_server_retry_after);
  RUN(test_retry_keeps_the_last_max_records);
  RUN(test_retry_inactive_does_not_wrap);
  // timeout
  RUN(test_timeout_slow_request_times_out);
  RUN(test_timeout_fast_request_passes);
  RUN(test_timeout_ms_zero_disables);
  RUN(test_timeout_inactive_does_not_wrap);
  RUN(test_timeout_records_reported_lapse);
  RUN(test_timeout_leaves_transfer_lapse);
  RUN(test_timeout_a_deadline_ends_the_retry_beneath_it);
  // ratelimit
  RUN(test_ratelimit_throttles_once_burst_spent);
  RUN(test_ratelimit_burst_defaults_to_rate_and_refills);
  RUN(test_ratelimit_inactive_does_not_wrap);
  // cache
  RUN(test_cancel_ends_the_retry_backoff);
  RUN(test_cancel_ends_the_netsim_latency);
  RUN(test_cancel_ends_the_ratelimit_wait);
  RUN(test_cancel_signal_reads_its_flag);

  RUN(test_cache_serves_repeated_read_from_cache);
  RUN(test_cache_does_not_cache_non_get);
  RUN(test_cache_does_not_cache_non_2xx);
  RUN(test_cache_each_answer_has_a_body_of_its_own);
  RUN(test_cache_a_byte_order_mark_stays_in_the_text_alone);
  RUN(test_cache_values_come_back_as_the_transport_gave_them);
  RUN(test_cache_keeps_what_a_wrapper_beneath_it_changed);
  RUN(test_cache_a_miss_takes_the_value_the_transport_read_and_reads_no_text);
  RUN(test_cache_hands_on_unread_what_it_will_not_store);
  RUN(test_cache_asks_each_time_for_an_answer_that_hands_out_a_link);
  RUN(test_cache_a_max_of_zero_or_below_stores_nothing);
  RUN(test_cache_bounds_the_text_of_the_store);
  RUN(test_cache_an_entry_gives_its_text_back);
  RUN(test_cache_passes_other_than_json_by_unread);
  RUN(test_cache_refetches_after_ttl);
  RUN(test_cache_evicts_oldest_past_max);
  RUN(test_cache_inactive_does_not_wrap);
  RUN(test_cache_keys_on_request_headers);
  RUN(test_cache_leaves_out_a_header_written_anew_for_each_call);
  RUN(test_cache_idempotency_keys_keep_two_equal_writes_apart);
  RUN(test_cache_a_write_drops_its_collection);
  RUN(test_cache_control_prevents_storing);
  RUN(test_cache_max_age_caps_the_ttl);
  RUN(test_cache_siphash_matches_the_reference_vectors);
  // idempotency
  RUN(test_idempotency_adds_key_to_mutating_ops);
  RUN(test_idempotency_adds_key_by_http_method);
  RUN(test_idempotency_leaves_reads_untouched);
  RUN(test_idempotency_preserves_caller_key_custom_header);
  RUN(test_idempotency_injected_keygen);
  RUN(test_idempotency_key_draws_do_not_follow_from_each_other);
  RUN(test_idempotency_inactive_is_noop);
  // rbac
  RUN(test_rbac_denies_before_any_call);
  RUN(test_rbac_allows_held_permission);
  RUN(test_rbac_op_rule_and_wildcard_grant);
  RUN(test_rbac_default_allow_and_deny_true);
  RUN(test_rbac_inactive_is_noop);
  // metrics
  RUN(test_metrics_counts_ok_and_err_per_op);
  RUN(test_metrics_injected_clock);
  RUN(test_metrics_inactive_records_nothing);
  RUN(test_sensitive_names_metrics_sink_gets_each_such_operation);
  RUN(test_sensitive_names_cost_sink_gets_each_such_actor_and_operation);
  RUN(test_cost_fractions_have_a_point);
  // telemetry
  RUN(test_telemetry_opens_spans_and_propagates_headers);
  RUN(test_telemetry_records_failed_span);
  RUN(test_telemetry_injected_idgen_and_clock);
  RUN(test_telemetry_keeps_the_last_max_spans);
  RUN(test_telemetry_inactive_records_nothing);
  // debug
  RUN(test_debug_a_max_of_zero_or_below_keeps_nothing);
  RUN(test_debug_redacts_and_honours_onentry_max);
  RUN(test_debug_captures_failures);
  RUN(test_debug_injected_clock_and_custom_redact);
  RUN(test_debug_inactive_records_nothing);
  RUN(test_debug_trace_off_by_default_and_on_records_context_spec_fetchdef);
  RUN(test_debug_trace_keeps_the_body_size_never_a_sensitive_field);
  // audit
  RUN(test_audit_a_max_of_zero_or_below_keeps_nothing);
  RUN(test_audit_one_record_per_op_sink_actor);
  RUN(test_audit_default_actor_anonymous);
  RUN(test_audit_injected_clock);
  RUN(test_audit_inactive_records_nothing);
  // action keys
  RUN(test_action_keys_rbac_record_granted_action_refused);
  RUN(test_action_keys_rbac_action_granted_record_refused);
  RUN(test_action_keys_rbac_action_falls_back_to_operation);
  RUN(test_action_keys_rbac_data_op_reads_reqdata);
  RUN(test_action_keys_metrics_counted_apart);
  RUN(test_action_keys_audit_record_names_action);
  RUN(test_action_keys_cost_priced_apart);
  RUN(test_action_keys_cost_action_falls_back_to_operation_rate);
  RUN(test_action_keys_rbac_record_cleans_the_action);
  RUN(test_action_keys_metrics_bucket_cleans_the_action);
  RUN(test_action_keys_cost_bucket_cleans_the_action);
  RUN(test_action_keys_sensitive_key_masks_the_action);
  // one call, one id
  RUN(test_telemetry_debug_audit_carry_one_calls_context_id);
  // clienttrack
  RUN(test_clienttrack_stable_client_id_unique_request_ids_ua);
  RUN(test_clienttrack_does_not_clobber_caller_ua);
  RUN(test_clienttrack_injected_idgen_fixed_session);
  RUN(test_clienttrack_inactive_stamps_nothing);
  // paging
  RUN(test_paging_follows_what_the_config_says);
  RUN(test_paging_stamps_page_limit_and_reads_headers);
  RUN(test_paging_body_cursor_and_explicit_cursor);
  RUN(test_paging_body_next_is_sent_as_the_cursor);
  RUN(test_paging_body_next_url_is_the_next_request);
  RUN(test_paging_link_next_url_is_the_next_request);
  RUN(test_paging_query_only_link_keeps_the_path);
  RUN(test_paging_path_relative_link_resolves_against_the_request);
  RUN(test_paging_foreign_link_ends_the_walk);
  RUN(test_paging_a_link_to_a_server_the_operation_declares_is_followed_there);
  RUN(test_paging_one_path_on_two_of_the_servers_is_two_requests);
  RUN(test_paging_a_path_in_a_link_from_a_declared_server_it_followed_stays_on_that_server);
  RUN(test_paging_cursor_mode_sends_a_slash_cursor);
  RUN(test_paging_non_list_not_paged);
  RUN(test_paging_inactive_stamps_nothing);
  // streaming
  RUN(test_streaming_streams_list_items);
  RUN(test_streaming_batches_with_chunksize);
  RUN(test_streaming_failed_result_is_not_streamed);
  RUN(test_streaming_empty_list_streams_nothing);
  RUN(test_streaming_non_list_not_streamed);
  RUN(test_streaming_inactive_is_noop);
  // proxy
  RUN(test_proxy_routes_through_proxy);
  RUN(test_proxy_bypasses_noproxy_hosts);
  RUN(test_proxy_fromenv_reads_https_proxy);
  RUN(test_proxy_fromenv_fills_an_empty_option);
  RUN(test_proxy_an_empty_url_is_no_url);
  RUN(test_proxy_no_url_is_noop);
  RUN(test_proxy_inactive_does_not_wrap);
  // composition
  RUN(test_composition_cache_hit_skips_simulated_failure);
  // file transfers
  RUN(test_retry_stream_reopened);
  RUN(test_retry_stream_spent);
  RUN(test_retry_stream_post_not_repeated);
  RUN(test_retry_stream_post_keyed);
  RUN(test_retry_bytes_unchanged);
  RUN(test_retry_download_body_not_retried);
  RUN(test_letgo_retry);
  RUN(test_letgo_timeout);
  RUN(test_letgo_cache);
  RUN(test_metrics_audit_bytes_moved);
  RUN(test_validate_binary_content);
  RUN(test_validate_holds_an_action_to_what_its_own_route_takes);
  // the origins of the API
  RUN(test_origin_cost_ratelimit_and_cache_leave_a_bare_request_out_of_what_they_count);
  RUN(test_origin_cost_reads_a_price_only_from_an_answer_on_the_apis_origins);
  RUN(test_origin_cost_reads_a_price_from_an_answer_that_names_no_origin);
  RUN(test_origin_cost_behind_the_cache_reads_no_price_from_another_origins_answer);

  printf("feature: %d behaviors run\n", TESTS);
  TEST_SUMMARY("feature");
}
