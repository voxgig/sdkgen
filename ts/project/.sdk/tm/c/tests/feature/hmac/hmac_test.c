// Behavioural tests for the hmac feature - the c port of
// tm/ts/test/feature/hmac/Hmac.test.ts. The client is in test mode unless a
// case says otherwise, and its system.fetch records what it is sent.
//
// This file lives in the tests/feature/ container on purpose: `target add`
// trims it, with the feature source, for a project whose model does not
// select `hmac`.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include "ctest.h"

#include "hmac.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int CASES = 0;
#define RUN(fn)                                                                 \
  do {                                                                         \
    CASES++;                                                                   \
    fn();                                                                      \
  } while (0)

// The vendor's published example request, and the same request as a POST.
#define APIKEY "api_0c169931aa624727a6d7202ab1e9d320"
#define SECRET "6bf6b48e1794489598bbef89aab69948"
#define NONCE "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
#define NOW 1664932648.0
#define BASE "https://api.payconex.net"
#define PATH "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
#define GET_HEADER "Hmac id=\"" APIKEY "\", nonce=\"" NONCE "\", timestamp=\"1664932648\", " \
  "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""
#define POSTED_BODY "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}"
#define POSTED_HEADER "Hmac id=\"" APIKEY "\", nonce=\"" NONCE "\", timestamp=\"1664932648\", " \
  "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""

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

static voxgig_value* scheme(void) {
  voxgig_value* schemes = getp(shared_config(), "schemes");
  voxgig_list* sl = v_is_list(schemes) ? voxgig_as_list(schemes) : NULL;
  for (size_t i = 0; NULL != sl && i < sl->len; i++) {
    if (v_str_eq(getp(sl->items[i], "kind"), "hmac")) return sl->items[i];
  }
  return NULL;
}

// The harness has no skip of its own, so a skip is a printed reason.
static bool skipped(const char* why) {
  if (NULL == why) return false;
  printf("SKIP hmac: %s\n", why);
  return true;
}

static const char* no_scheme(void) {
  return NULL == scheme() ? "this SDK's API declares no hmac scheme" : NULL;
}

// Equal as data: a map's keys in any order, a list's items in its own.
static bool deep_same(voxgig_value* a, voxgig_value* b) {
  if (v_is_map(a) && v_is_map(b)) {
    voxgig_map* am = voxgig_as_map(a);
    if (am->len != voxgig_as_map(b)->len) return false;
    for (size_t i = 0; i < am->len; i++) {
      if (!deep_same(am->entries[i].value, getp(b, am->entries[i].key))) return false;
    }
    return true;
  }
  if (v_is_list(a) && v_is_list(b)) {
    voxgig_list* al = voxgig_as_list(a);
    voxgig_list* bl = voxgig_as_list(b);
    if (al->len != bl->len) return false;
    for (size_t i = 0; i < al->len; i++) {
      if (!deep_same(al->items[i], bl->items[i])) return false;
    }
    return true;
  }
  char* at = voxgig_jsonify(a, NULL);
  char* bt = voxgig_jsonify(b, NULL);
  bool same = NULL != at && NULL != bt && 0 == strcmp(at, bt);
  free(at);
  free(bt);
  return same;
}

static const char* no_vendor(void) {
  if (NULL != no_scheme()) return no_scheme();
  return deep_same(json_parse(VENDOR_FORMAT), getp(scheme(), "hmac")) ? NULL
    : "this SDK's hmac scheme does not sign as the vendor example does";
}

static const char* without(const char* name) {
  static char why[96];
  if (v_is_map(getpath2(shared_config(), "feature", name))) return NULL;
  snprintf(why, sizeof(why), "this SDK was generated without the %s feature", name);
  return why;
}

static const char* either(const char* a, const char* b) {
  return NULL != a ? a : b;
}

static const char* header(void) {
  const char* name = get_str(getp(scheme(), "hmac"), "header");
  return NULL == name ? "" : name;
}

// ---- the recording transport ----------------------------------------------

#define MAX_SENT 8

typedef struct {
  voxgig_value* sent; // the fetchdefs, as sent
  int64_t statuses[MAX_SENT];
  int nstatuses;
} Wire;

static voxgig_value* wire_fetch(void* ud, voxgig_value* args) {
  Wire* w = (Wire*)ud;
  voxgig_value* fetchdef = voxgig_getelem(args, v_int(1), voxgig_new_undef());
  voxgig_list* sent = voxgig_as_list(w->sent);
  voxgig_list_push(sent, voxgig_clone(fetchdef));
  int n = (int)sent->len;
  int64_t status = w->statuses[(n < w->nstatuses ? n : w->nstatuses) - 1];
  return cmap(4,
    "status", v_num((double)status),
    "statusText", v_str(status >= 400 ? "ERR" : "OK"),
    "headers", cmap(1, "content-type", v_str("application/json")),
    "json", json_thunk(cmap(1, "id", v_str("i1"))));
}

typedef struct {
  voxgig_value* feature;
  int64_t statuses[MAX_SENT];
  int nstatuses;
  voxgig_value* seam;
  bool live;
  const char* apikey;
  const char* secret;
} Over;

static Over over(void) {
  Over o;
  memset(&o, 0, sizeof(o));
  o.feature = cmap(1, "hmac", cmap(1, "active", v_bool(true)));
  o.statuses[0] = 200;
  o.nstatuses = 1;
  o.seam = cmap(2, "now", v_num(NOW), "nonce", v_str(NONCE));
  o.apikey = APIKEY;
  o.secret = SECRET;
  return o;
}

// A client of the hmac scheme whose transport records what it is sent and
// answers with the statuses given; NULL, with *err set, where it is refused.
static ProjectNameSDK* client(Over o, Wire* w, PNError** err) {
  memset(w, 0, sizeof(*w));
  w->sent = v_list();
  memcpy(w->statuses, o.statuses, sizeof(w->statuses));
  w->nstatuses = o.nstatuses;
  voxgig_value* system = v_is_map(o.seam) ? o.seam : v_map();
  setp(system, "fetch", vfn(wire_fetch, w));
  voxgig_value* name = getp(scheme(), "name");
  return projectname_sdk_new(cmap(10,
    "test", cmap(1, "active", v_bool(!o.live)),
    "apikey", v_str(o.apikey),
    "secret", v_str(o.secret),
    "base", v_str(BASE),
    "prefix", v_str(""),
    "suffix", v_str(""),
    "allow", cmap(1, "op", v_str("direct,graphql")),
    "auth", cmap(1, "scheme", voxgig_is_string(name) ? v_share(name) : v_str("")),
    "system", system,
    "feature", o.feature), err);
}

static voxgig_value* direct(ProjectNameSDK* sdk, const char* method, const char* body,
                            voxgig_value* headers) {
  voxgig_value* args = cmap(2, "method", v_str(method), "path", v_str(PATH));
  if (NULL != body) setp(args, "body", v_str(body));
  if (NULL != headers) setp(args, "headers", headers);
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(sdk, args, &err);
  CHECK(NULL == err, "sdk_direct never sets *err");
  return res;
}

static bool res_ok(voxgig_value* res) {
  voxgig_value* okv = getp(res, "ok");
  return voxgig_is_bool(okv) && voxgig_as_bool(okv);
}

static size_t nsent(Wire* w) {
  return voxgig_as_list(w->sent)->len;
}

static const char* sent_header(Wire* w, size_t i, const char* name) {
  voxgig_value* fetchdef = voxgig_getelem(w->sent, v_int((int64_t)i), voxgig_new_undef());
  return get_str(getp(fetchdef, "headers"), name);
}

static void record(ProjectNameSDK* sdk, int64_t* signed_, int64_t* refused) {
  *signed_ = -1;
  *refused = -1;
  for (size_t i = 0; i < sdk->features_len; i++) {
    Feature* f = sdk->features[i];
    if (0 != strcmp(f->vt->name(f), "hmac")) continue;
    voxgig_value* t = feature_track(f);
    *signed_ = to_int(getp(t, "signed"));
    *refused = to_int(getp(t, "refused"));
  }
}

static bool same(const char* a, const char* b) {
  return (NULL == a && NULL == b) || (NULL != a && NULL != b && 0 == strcmp(a, b));
}

static voxgig_value* retry(void) {
  return cmap(4, "active", v_bool(true), "minDelay", v_num(1), "maxDelay", v_num(1),
    "jitter", v_bool(false));
}

static voxgig_value* named(const char* name, voxgig_value* opts) {
  setp(opts, "name", v_str(name));
  return opts;
}

// ---- the cases --------------------------------------------------------------

static void t_get_signed_as_vendor(void) {
  if (skipped(no_vendor())) return;
  Wire w;
  ProjectNameSDK* sdk = client(over(), &w, NULL);
  voxgig_value* res = direct(sdk, "GET", NULL, NULL);
  CHECK(res_ok(res), "get: the request completes");
  CHECK_STR_EQ(sent_header(&w, 0, "authorization"), GET_HEADER, "get: the vendor's signature");
  int64_t s, r;
  record(sdk, &s, &r);
  CHECK_INT_EQ(s, 1, "get: signed once");
  CHECK_INT_EQ(r, 0, "get: refused none");
}

static void t_post_hashes_body(void) {
  if (skipped(no_vendor())) return;
  Wire w;
  ProjectNameSDK* sdk = client(over(), &w, NULL);
  voxgig_value* res = direct(sdk, "POST", POSTED_BODY, NULL);
  CHECK(res_ok(res), "post: the request completes");
  voxgig_value* fetchdef = voxgig_getelem(w.sent, v_int(0), voxgig_new_undef());
  CHECK_STR_EQ(get_str(fetchdef, "body"), POSTED_BODY, "post: the body as sent");
  CHECK_STR_EQ(sent_header(&w, 0, "authorization"), POSTED_HEADER, "post: the body's signature");
}

// SHA-512 is not carried: the client refuses a scheme that needs it instead.
static void t_rfc4231_case_2(void) {
  unsigned char mac[32];
  const char* key = "Jefe";
  const char* data = "what do ya want for nothing?";
  feature_hmac_sha256((const unsigned char*)key, strlen(key), (const unsigned char*)data,
    strlen(data), mac);
  char hex[65];
  for (int i = 0; i < 32; i++) snprintf(hex + 2 * i, 3, "%02x", mac[i]);
  CHECK_STR_EQ(hex, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "rfc 4231: case 2");
}

static void t_uncarried_digest_refused(void) {
  voxgig_value* s = cmap(2, "name", v_str("hmac"), "hmac",
    cmap(2, "digest", v_str("sha256"), "body", cmap(1, "digest", v_str("sha512"))));
  CHECK_STR_EQ(make_options_uncarried_digest(s), "sha512", "digest: sha512 is not carried");
  char* why = make_options_digest_refusal("SDK", "hmac", "sha512");
  CHECK(NULL != strstr(why, "'hmac' signs with sha512"), why);
  free(why);
  setp(getp(s, "hmac"), "body", cmap(1, "digest", v_str("sha256")));
  CHECK(NULL == make_options_uncarried_digest(s), "digest: sha256 is carried");
}

static void t_retry_signed_afresh(void) {
  if (skipped(either(no_scheme(), without("retry")))) return;
  voxgig_value* features[3] = {
    clist(2, named("hmac", cmap(1, "active", v_bool(true))), named("retry", retry())),
    clist(2, named("retry", retry()), named("hmac", cmap(1, "active", v_bool(true)))),
    cmap(2, "hmac", cmap(1, "active", v_bool(true)), "retry", retry()),
  };
  for (int i = 0; i < 3; i++) {
    Over o = over();
    o.feature = features[i];
    o.statuses[0] = 503;
    o.statuses[1] = 200;
    o.nstatuses = 2;
    o.seam = cmap(1, "now", v_num(NOW));
    Wire w;
    ProjectNameSDK* sdk = client(o, &w, NULL);
    CHECK(res_ok(direct(sdk, "GET", NULL, NULL)), "retry: the request completes");
    CHECK_INT_EQ(nsent(&w), 2, "retry: two attempts");
    CHECK(!same(sent_header(&w, 0, header()), sent_header(&w, 1, header())),
      "retry: one signature per attempt");
    int64_t s, r;
    record(sdk, &s, &r);
    CHECK_INT_EQ(s, 2, "retry: signed twice");
  }
}

static void t_cache_never_signed(void) {
  if (skipped(either(no_scheme(), without("cache")))) return;
  Over o = over();
  o.feature = cmap(2,
    "cache", cmap(2, "active", v_bool(true), "ttl", v_num(10000)),
    "hmac", cmap(1, "active", v_bool(true)));
  Wire w;
  ProjectNameSDK* sdk = client(o, &w, NULL);
  direct(sdk, "GET", NULL, NULL);
  direct(sdk, "GET", NULL, NULL);
  CHECK_INT_EQ(nsent(&w), 1, "cache: one request sent");
  int64_t s, r;
  record(sdk, &s, &r);
  CHECK_INT_EQ(s, 1, "cache: signed once");
}

// The value union carries no stream, so the body this signer cannot hash
// without buffering is a multipart one.
static void t_multipart_refused(void) {
  if (skipped(no_scheme())) return;
  voxgig_value* h = getp(scheme(), "hmac");
  char* sign = voxgig_jsonify(getp(h, "sign"), NULL);
  char* value = voxgig_jsonify(getp(h, "value"), NULL);
  bool hashes = NULL != strstr(sign, "\"bodyhash\"") || NULL != strstr(value, "\"bodyhash\"");
  free(sign);
  free(value);
  if (!hashes) {
    printf("SKIP hmac: this SDK's hmac scheme does not hash the body\n");
    return;
  }
  Wire w;
  ProjectNameSDK* sdk = client(over(), &w, NULL);
  voxgig_value* res = direct(sdk, "POST", "--x--",
    cmap(1, "content-type", v_str("multipart/form-data; boundary=x")));
  CHECK(!res_ok(res), "multipart: refused");
  const char* err = get_str(res, "err");
  CHECK(NULL != err && NULL != strstr(err, "a multipart body"), err ? err : "(no error)");
  CHECK_INT_EQ(nsent(&w), 0, "multipart: nothing sent");
  int64_t s, r;
  record(sdk, &s, &r);
  CHECK_INT_EQ(s, 0, "multipart: signed none");
  CHECK_INT_EQ(r, 1, "multipart: refused once");
}

static void t_seam_in_test_mode_only(void) {
  if (skipped(no_scheme())) return;
  Wire w1, w2, w3;
  direct(client(over(), &w1, NULL), "GET", NULL, NULL);
  direct(client(over(), &w2, NULL), "GET", NULL, NULL);
  CHECK(same(sent_header(&w1, 0, header()), sent_header(&w2, 0, header())),
    "seam: the same signature twice in test mode");

  Over o = over();
  o.live = true;
  direct(client(o, &w3, NULL), "GET", NULL, NULL);
  const char* live = sent_header(&w3, 0, header());
  CHECK(NULL != live && !same(live, sent_header(&w1, 0, header())), "seam: live signs afresh");
  CHECK(NULL != live && NULL == strstr(live, NONCE), "seam: live ignores the nonce option");
}

static void t_test_client_unsigned(void) {
  if (skipped(no_scheme())) return;
  Over o = over();
  o.apikey = "";
  o.secret = "";
  Wire w;
  ProjectNameSDK* sdk = client(o, &w, NULL);
  CHECK(res_ok(direct(sdk, "GET", NULL, NULL)), "unsigned: the request completes");
  CHECK(NULL == sent_header(&w, 0, header()), "unsigned: no signature");
  int64_t s, r;
  record(sdk, &s, &r);
  CHECK_INT_EQ(s, 0, "unsigned: signed none");
  CHECK_INT_EQ(r, 0, "unsigned: refused none");
}

static void t_live_without_feature_refused(void) {
  if (skipped(no_scheme())) return;
  Over o = over();
  o.live = true;
  o.feature = v_map();
  Wire w;
  PNError* err = NULL;
  ProjectNameSDK* sdk = client(o, &w, &err);
  CHECK(NULL == sdk && NULL != err, "inactive: refused at construction");
  CHECK(NULL != err && NULL != strstr(err->msg, "signs every request"),
    NULL != err ? err->msg : "(no error)");
}

static void t_nothing_reaches_a_diagnostic(void) {
  if (skipped(no_scheme())) return;
  const char* canary[2] = { "CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4" };
  Over o = over();
  o.apikey = canary[0];
  o.secret = canary[1];
  int64_t statuses[4] = { 200, 401, 200, 401 };
  memcpy(o.statuses, statuses, sizeof(statuses));
  o.nstatuses = 4;
  Wire w;
  ProjectNameSDK* sdk = client(o, &w, NULL);
  voxgig_value* results = v_list();
  const char* bodies[4] = { NULL, POSTED_BODY, NULL, POSTED_BODY };
  for (int i = 0; i < 4; i++) {
    voxgig_list_push(voxgig_as_list(results),
      direct(sdk, NULL == bodies[i] ? "GET" : "POST", bodies[i], NULL));
  }
  CHECK_INT_EQ(nsent(&w), 4, "sweep: every call sent");
  char* swept = voxgig_jsonify(results, NULL);
  for (int i = 0; i < 2; i++) {
    CHECK(NULL == strstr(swept, canary[i]), canary[i]);
    char* b64 = clean_base64(canary[i]);
    CHECK(NULL == strstr(swept, b64), b64);
    free(b64);
  }
  for (size_t i = 0; i < nsent(&w); i++) {
    const char* sig = sent_header(&w, i, header());
    CHECK(NULL != sig, "sweep: every call signed");
    CHECK(NULL == sig || NULL == strstr(swept, sig), "sweep: a signature was emitted");
  }
  free(swept);
}

int main(void) {
  RUN(t_get_signed_as_vendor);
  RUN(t_post_hashes_body);
  RUN(t_rfc4231_case_2);
  RUN(t_uncarried_digest_refused);
  RUN(t_retry_signed_afresh);
  RUN(t_cache_never_signed);
  RUN(t_multipart_refused);
  RUN(t_seam_in_test_mode_only);
  RUN(t_test_client_unsigned);
  RUN(t_live_without_feature_refused);
  RUN(t_nothing_reaches_a_diagnostic);

  // The generator's lane reads this line: a suite that RAN fewer cases than
  // it declares was trimmed, not passed.
  printf("hmac: ran %d case(s)\n", CASES);
  TEST_SUMMARY("hmac");
}
