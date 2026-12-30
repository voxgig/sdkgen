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
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "ctest.h"
#include "ascii.h"

#include "hmac.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32)
#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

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
  const char* id;
  const char* secret;
} Over;

static Over over(void) {
  Over o;
  memset(&o, 0, sizeof(o));
  o.feature = cmap(1, "hmac", cmap(1, "active", v_bool(true)));
  o.statuses[0] = 200;
  o.nstatuses = 1;
  o.seam = cmap(2, "now", v_num(NOW), "nonce", v_str(NONCE));
  o.id = APIKEY;
  o.secret = SECRET;
  return o;
}

// The options of a client signing with the hmac scheme's id and secret.
static voxgig_value* signer(bool test, const char* id, const char* secret, const char* base) {
  voxgig_value* opts = credential(id, secret, scheme());
  voxgig_value* name = getp(scheme(), "name");
  place(opts, "test", cmap(1, "active", v_bool(test)), false);
  place(opts, "base", v_str(base), false);
  place(opts, "path", cmap(2, "prefix", v_str(""), "suffix", v_str("")), false);
  place(opts, "allow", cmap(1, "op", clist(2, v_str("direct"), v_str("graphql"))), false);
  place(opts, "auth", cmap(1, "scheme", voxgig_is_string(name) ? v_share(name) : v_str("")), false);
  return opts;
}

// Test mode answers from the mock unless the test feature is switched off,
// as these clients' own transport must answer.
static voxgig_value* unmocked(voxgig_value* feature) {
  if (!v_is_map(getpath2(shared_config(), "feature", "test"))) return feature;
  voxgig_value* off = cmap(1, "active", v_bool(false));
  if (v_is_list(feature)) {
    voxgig_value* items = v_clone(feature);
    setp(off, "name", v_str("test"));
    voxgig_list_push(voxgig_as_list(items), off);
    return items;
  }
  if (!v_is_map(feature)) return feature;
  voxgig_value* out = cmap(1, "test", off);
  voxgig_map* m = voxgig_as_map(feature);
  for (size_t i = 0; i < m->len; i++) setp(out, m->entries[i].key, m->entries[i].value);
  return out;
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
  voxgig_value* opts = signer(!o.live, o.id, o.secret, BASE);
  place(opts, "system", system, false);
  place(opts, "feature", unmocked(o.feature), false);
  return projectname_sdk_new(at_path(opts), err);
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
  return cmap(3, "active", v_bool(true), "delay", cmap(2, "min", v_int(1), "max", v_int(1)),
    "jitter", v_bool(false));
}

static voxgig_value* named(const char* name, voxgig_value* opts) {
  setp(opts, "name", v_str(name));
  return opts;
}

// The client signing with the format given in place of its API's: the
// format of the hmac scheme of the set it chose, which the client holds.
static void signing_as(ProjectNameSDK* sdk, voxgig_value* format) {
  voxgig_value* schemes = getp(option_value(sdk->rootctx, DERIVED.set), "scheme");
  voxgig_list* sl = v_is_list(schemes) ? voxgig_as_list(schemes) : NULL;
  voxgig_value* held = NULL;
  for (size_t i = 0; NULL == held && NULL != sl && i < sl->len; i++) {
    if (v_str_eq(getp(sl->items[i], "kind"), "hmac")) held = getp(sl->items[i], "hmac");
  }
  voxgig_map* fm = voxgig_as_map(format);
  for (size_t i = 0; i < fm->len; i++) setp(held, fm->entries[i].key, fm->entries[i].value);
}

static void hex_of(const unsigned char* bytes, size_t len, char* out) {
  for (size_t i = 0; i < len; i++) snprintf(out + 2 * i, 3, "%02x", bytes[i]);
}

// A field of the vendor's header value, into out.
static void field_of(const char* value, const char* name, char out[128]) {
  char key[32];
  snprintf(key, sizeof(key), "%s=\"", name);
  const char* at = NULL == value ? NULL : strstr(value, key);
  out[0] = '\0';
  if (NULL == at) return;
  at += strlen(key);
  size_t n = strcspn(at, "\"");
  if (n > 127) n = 127;
  memcpy(out, at, n);
  out[n] = '\0';
}

// Whether the vendor's format, keyed by the secret given, signs a request of
// that body as the value says; its nonce into nonce.
static bool verify_body(const char* method, const char* path, const char* value,
                        const char* secret, const char* body, char nonce[128]) {
  char timestamp[128], response[128];
  field_of(value, "nonce", nonce);
  field_of(value, "timestamp", timestamp);
  field_of(value, "response", response);
  unsigned char sum[32], mac[32];
  char bodyhash[65], expected[65];
  sek_sha256((const unsigned char*)body, strlen(body), sum);
  hex_of(sum, 32, bodyhash);
  char signing[512];
  snprintf(signing, sizeof(signing), "%s %s\n%s\n%s\n\n%s", method, path, nonce, timestamp,
    bodyhash);
  feature_hmac_sha256((const unsigned char*)secret, strlen(secret),
    (const unsigned char*)signing, strlen(signing), mac);
  hex_of(mac, 32, expected);
  return '\0' != nonce[0] && 0 == strcmp(response, expected);
}

static bool verify(const char* method, const char* path, const char* value, const char* secret,
                   char nonce[128]) {
  return verify_body(method, path, value, secret, "", nonce);
}

static bool is_content_type(const char* name) {
  const char* want = "content-type";
  for (; '\0' != *name && '\0' != *want; name++, want++) {
    char c = ('A' <= *name && *name <= 'Z') ? (char)(*name - 'A' + 'a') : *name;
    if (c != *want) return false;
  }
  return *name == *want;
}

// The fetcher beneath which the request reaches the signer untyped.
typedef struct {
  Fetcher* inner;
} Untyped;

static voxgig_value* untyped_fetch(Fetcher* self, Context* ctx, const char* url,
                                   voxgig_value* fetchdef, PNError** err) {
  Fetcher* inner = ((Untyped*)self->state)->inner;
  voxgig_value* def = voxgig_clone(fetchdef);
  voxgig_value* given = getp(fetchdef, "headers");
  voxgig_value* headers = v_map();
  voxgig_map* hm = v_is_map(given) ? voxgig_as_map(given) : NULL;
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    if (!is_content_type(hm->entries[i].key)) {
      setp(headers, hm->entries[i].key, v_share(hm->entries[i].value));
    }
  }
  setp(def, "headers", headers);
  return inner->fn(inner, ctx, url, def, err);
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

  voxgig_value* bodies[4] = { v_int(42), v_num(2.5), v_bool(true), v_bool(false) };
  const char* texts[4] = { "42", "2.5", "true", "false" };
  for (int i = 0; i < 4; i++) {
    char nonce[128];
    PNError* err = NULL;
    sdk = client(over(), &w, NULL);
    res = sdk_direct(sdk, cmap(3, "method", v_str("POST"), "path", v_str(PATH), "body", bodies[i]),
      &err);
    CHECK(NULL == err && res_ok(res), "post: a number or a boolean completes");
    fetchdef = voxgig_getelem(w.sent, v_int(0), voxgig_new_undef());
    CHECK_STR_EQ(get_str(fetchdef, "body"), texts[i], "post: its text as sent");
    CHECK(verify_body("POST", PATH, sent_header(&w, 0, "authorization"), SECRET, texts[i], nonce),
      "post: its text's signature");
  }
}

// SHA-512 is not carried: the client refuses a scheme that needs it instead.
static void t_untyped_body_signed_as_sent(void) {
  if (skipped(no_scheme())) return;
  Wire w;
  ProjectNameSDK* sdk = client(over(), &w, NULL);
  voxgig_value* format = json_parse(VENDOR_FORMAT);
  setp(format, "sign", clist(11, v_str(""), v_str("method"), v_str(" "), v_str("path"),
    v_str("\n"), v_str("contenttype"), v_str("\n"), v_str("nonce"), v_str("\n"),
    v_str("timestamp"), v_str("")));
  signing_as(sdk, format);
  // The request reaches the signer untyped, whatever this SDK's default headers say.
  Utility* util = context_util(sdk->rootctx);
  static Untyped state;
  static Fetcher untyped = { untyped_fetch, &state };
  state.inner = util->fetcher;
  util->fetcher = &untyped;
  voxgig_value* res = direct(sdk, "POST", POSTED_BODY, NULL);
  CHECK(res_ok(res), "type: the request completes");
  // The transport adds no type of its own, so none is signed or sent.
  CHECK(NULL == sent_header(&w, 0, "content-type"), "type: sent untyped");
  char signing[512], response[128], expected[65];
  snprintf(signing, sizeof(signing), "POST " PATH "\n\n" NONCE "\n%lld", (long long)NOW);
  unsigned char mac[32];
  feature_hmac_sha256((const unsigned char*)SECRET, strlen(SECRET),
    (const unsigned char*)signing, strlen(signing), mac);
  hex_of(mac, 32, expected);
  field_of(sent_header(&w, 0, "authorization"), "response", response);
  CHECK_STR_EQ(response, expected, "type: the type sent is the type signed");
}

static void t_hex_key_signs_as_its_bytes(void) {
  if (skipped(no_scheme())) return;
  const char* secrets[2] = { "Jefe", "4a656665" };
  const char* decodes[2] = { "utf8", "hex" };
  const char* headers[2] = { NULL, NULL };
  for (int i = 0; i < 2; i++) {
    Over o = over();
    o.secret = secrets[i];
    Wire w;
    ProjectNameSDK* sdk = client(o, &w, NULL);
    voxgig_value* format = json_parse(VENDOR_FORMAT);
    setp(format, "decode", v_str(decodes[i]));
    signing_as(sdk, format);
    CHECK(res_ok(direct(sdk, "GET", NULL, NULL)), decodes[i]);
    int64_t s, r;
    record(sdk, &s, &r);
    CHECK_INT_EQ(s, 1, "hex: signed once");
    CHECK_INT_EQ(r, 0, "hex: refused none");
    headers[i] = sent_header(&w, 0, "authorization");
    char nonce[128];
    CHECK(verify("GET", PATH, headers[i], "Jefe", nonce), "hex: verifies keyed by Jefe");
  }
  CHECK(NULL != headers[0] && same(headers[0], headers[1]), "hex: the same signature");
}

#if !defined(_WIN32)
// Answers /first with a 307 to /second, and /second with what both requests carried.
static void serve_redirect(int fd) {
  char seen[2][1024];
  for (int n = 0; n < 2; n++) {
    int c = accept(fd, NULL, NULL);
    if (c < 0) return;
    char head[8192];
    size_t got = 0;
    while (got < sizeof(head) - 1) {
      ssize_t r = read(c, head + got, sizeof(head) - 1 - got);
      if (r <= 0) break;
      got += (size_t)r;
      head[got] = '\0';
      if (NULL != strstr(head, "\r\n\r\n")) break;
    }
    head[got] = '\0';
    size_t ml = strcspn(head, " ");
    const char* target = head + ml + 1;
    size_t tl = strcspn(target, " ");
    char auth[512] = "";
    for (const char* line = strstr(head, "\r\n"); NULL != line; line = strstr(line + 2, "\r\n")) {
      if (0 == ascii_ncasecmp(line + 2, "authorization:", 14)) {
        const char* v = line + 16;
        while (' ' == *v) v++;
        size_t vl = strcspn(v, "\r");
        if (vl > sizeof(auth) - 1) vl = sizeof(auth) - 1;
        memcpy(auth, v, vl);
        auth[vl] = '\0';
      }
    }
    // As a JSON string: the value's quotes escaped.
    size_t o = (size_t)snprintf(seen[n], sizeof(seen[n]), "{\"method\":\"%.*s\",\"path\":\"%.*s\","
      "\"authorization\":\"", (int)ml, head, (int)tl, target);
    for (const char* a = auth; *a && o < sizeof(seen[n]) - 4; a++) {
      if ('"' == *a || '\\' == *a) seen[n][o++] = '\\';
      seen[n][o++] = *a;
    }
    snprintf(seen[n] + o, sizeof(seen[n]) - o, "\"}");
    char reply[4096];
    if (0 == strncmp(target, "/first ", 7)) {
      snprintf(reply, sizeof(reply), "HTTP/1.1 307 Temporary Redirect\r\nLocation: /second\r\n"
        "Content-Length: 0\r\nConnection: close\r\n\r\n");
    } else {
      char body[3000];
      snprintf(body, sizeof(body), "{\"seen\":[%s,%s]}", seen[0], seen[1]);
      snprintf(reply, sizeof(reply), "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
        "Content-Length: %lu\r\nConnection: close\r\n\r\n%s", (unsigned long)strlen(body), body);
    }
    for (size_t at = 0, len = strlen(reply); at < len; ) {
      ssize_t w = write(c, reply + at, len - at);
      if (w <= 0) break;
      at += (size_t)w;
    }
    close(c);
  }
}
#endif

static void t_redirect_signed_afresh(void) {
  if (skipped(no_scheme())) return;
#if defined(_WIN32)
  printf("SKIP hmac: this platform has no POSIX sockets for a local server\n");
#else
  struct sockaddr_in addr;
  socklen_t alen = sizeof(addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  CHECK(0 <= fd && 0 == bind(fd, (struct sockaddr*)&addr, sizeof(addr)) && 0 == listen(fd, 4),
    "redirect: a loopback listener");
  getsockname(fd, (struct sockaddr*)&addr, &alen);
  fflush(NULL);
  pid_t server = fork();
  if (0 == server) {
    serve_redirect(fd);
    _exit(0);
  }
  close(fd);

  char base[64];
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", ntohs(addr.sin_port));
  voxgig_value* opts = signer(false, APIKEY, SECRET, base);
  place(opts, "feature", cmap(1, "hmac", cmap(1, "active", v_bool(true))), false);
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(opts), NULL);
  CHECK(NULL != sdk, "redirect: a live client");
  if (NULL == sdk) {
    kill(server, SIGKILL);
    waitpid(server, NULL, 0);
    return;
  }
  signing_as(sdk, json_parse(VENDOR_FORMAT));
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(sdk, cmap(2, "method", v_str("GET"), "path", v_str("/first")), &err);
  waitpid(server, NULL, 0);
  CHECK(res_ok(res), "redirect: the request completes");
  voxgig_value* seen = getp(getp(res, "data"), "seen");
  char nonces[2][128];
  const char* paths[2] = { "/first", "/second" };
  for (int i = 0; i < 2; i++) {
    voxgig_value* req = voxgig_getelem(seen, v_int(i), voxgig_new_undef());
    CHECK_STR_EQ(get_str(req, "path"), paths[i], "redirect: each path asked");
    CHECK(verify("GET", paths[i], get_str(req, "authorization"), SECRET, nonces[i]),
      "redirect: each request verifies over its own path");
  }
  CHECK(0 != strcmp(nonces[0], nonces[1]), "redirect: the nonces differ");
  int64_t s, r;
  record(sdk, &s, &r);
  CHECK_INT_EQ(s, 2, "redirect: signed twice");
  CHECK_INT_EQ(r, 0, "redirect: refused none");
#endif
}

#if !defined(_WIN32)
// Answers on two listeners, home and away: /first on home moves to /second on
// away, /second to /third there, /third back to /fourth on home. What each
// request carried goes to out as the items of a JSON list, the header only
// where it was sent.
static void serve_chain(const int fd[2], const int port[2], int out) {
  const char* origin[2] = { "home", "away" };
  struct pollfd ready[2] = { { fd[0], POLLIN, 0 }, { fd[1], POLLIN, 0 } };
  for (int n = 0; n < 4 && 0 < poll(ready, 2, 10000); n++) {
    int at = 0 != (ready[0].revents & POLLIN) ? 0 : 1;
    int c = accept(fd[at], NULL, NULL);
    if (c < 0) return;
    char head[8192];
    size_t got = 0;
    while (got < sizeof(head) - 1) {
      ssize_t r = read(c, head + got, sizeof(head) - 1 - got);
      if (r <= 0) break;
      got += (size_t)r;
      head[got] = '\0';
      if (NULL != strstr(head, "\r\n\r\n")) break;
    }
    head[got] = '\0';
    size_t ml = strcspn(head, " ");
    const char* target = head + ml + 1;
    size_t tl = strcspn(target, " ");
    const char* auth = NULL;
    size_t al = 0;
    for (const char* line = strstr(head, "\r\n"); NULL != line; line = strstr(line + 2, "\r\n")) {
      if (0 == ascii_ncasecmp(line + 2, "authorization:", 14)) {
        auth = line + 16;
        while (' ' == *auth) auth++;
        al = strcspn(auth, "\r");
      }
    }
    char seen[1024];
    size_t o = (size_t)snprintf(seen, sizeof(seen), "%s{\"origin\":\"%s\",\"method\":\"%.*s\","
      "\"path\":\"%.*s\"", 0 == n ? "" : ",", origin[at], (int)ml, head, (int)tl, target);
    if (NULL != auth) {
      o += (size_t)snprintf(seen + o, sizeof(seen) - o, ",\"authorization\":\"");
      for (size_t i = 0; i < al && o < sizeof(seen) - 4; i++) {
        if ('"' == auth[i] || '\\' == auth[i]) seen[o++] = '\\';
        seen[o++] = auth[i];
      }
      seen[o++] = '"';
    }
    snprintf(seen + o, sizeof(seen) - o, "}");
    if (write(out, seen, strlen(seen)) < 0) return;
    char location[64] = "";
    if (0 == strncmp(target, "/first ", 7)) {
      snprintf(location, sizeof(location), "http://127.0.0.1:%d/second", port[1]);
    } else if (0 == strncmp(target, "/second ", 8)) {
      snprintf(location, sizeof(location), "/third");
    } else if (0 == strncmp(target, "/third ", 7)) {
      snprintf(location, sizeof(location), "http://127.0.0.1:%d/fourth", port[0]);
    }
    char reply[512];
    if ('\0' != location[0]) {
      snprintf(reply, sizeof(reply), "HTTP/1.1 307 Temporary Redirect\r\nLocation: %s\r\n"
        "Content-Length: 0\r\nConnection: close\r\n\r\n", location);
    } else {
      snprintf(reply, sizeof(reply), "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
        "Content-Length: 11\r\nConnection: close\r\n\r\n{\"id\":\"i1\"}");
    }
    for (size_t sent = 0, len = strlen(reply); sent < len; ) {
      ssize_t w = write(c, reply + sent, len - sent);
      if (w <= 0) break;
      sent += (size_t)w;
    }
    close(c);
  }
}
#endif

static void t_redirect_left_never_signed_again(void) {
  if (skipped(no_scheme())) return;
#if defined(_WIN32)
  printf("SKIP hmac: this platform has no POSIX sockets for a local server\n");
#else
  int fd[2], port[2], wire[2];
  for (int i = 0; i < 2; i++) {
    struct sockaddr_in addr;
    socklen_t alen = sizeof(addr);
    fd[i] = socket(AF_INET, SOCK_STREAM, 0);
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    CHECK(0 <= fd[i] && 0 == bind(fd[i], (struct sockaddr*)&addr, sizeof(addr)) &&
      0 == listen(fd[i], 4), "chain: a loopback listener");
    getsockname(fd[i], (struct sockaddr*)&addr, &alen);
    port[i] = ntohs(addr.sin_port);
  }
  CHECK(0 == pipe(wire), "chain: a pipe from the server");
  fflush(NULL);
  pid_t server = fork();
  if (0 == server) {
    close(wire[0]);
    serve_chain(fd, port, wire[1]);
    _exit(0);
  }
  close(fd[0]);
  close(fd[1]);
  close(wire[1]);

  char base[64];
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", port[0]);
  voxgig_value* opts = signer(false, APIKEY, SECRET, base);
  place(opts, "feature", cmap(1, "hmac", cmap(1, "active", v_bool(true))), false);
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(opts), NULL);
  CHECK(NULL != sdk, "chain: a live client");
  if (NULL == sdk) {
    kill(server, SIGKILL);
    waitpid(server, NULL, 0);
    close(wire[0]);
    return;
  }
  signing_as(sdk, json_parse(VENDOR_FORMAT));
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(sdk, cmap(2, "method", v_str("GET"), "path", v_str("/first")), &err);
  waitpid(server, NULL, 0);
  char seen[8192] = "[";
  size_t got = 1;
  while (got < sizeof(seen) - 2) {
    ssize_t r = read(wire[0], seen + got, sizeof(seen) - 2 - got);
    if (r <= 0) break;
    got += (size_t)r;
  }
  close(wire[0]);
  seen[got++] = ']';
  seen[got] = '\0';
  CHECK(res_ok(res), "chain: the request completes");
  voxgig_value* reqs = json_parse(seen);
  const char* asked[4][2] = {
    { "home", "/first" }, { "away", "/second" }, { "away", "/third" }, { "home", "/fourth" },
  };
  CHECK_INT_EQ(v_is_list(reqs) ? (int64_t)voxgig_as_list(reqs)->len : -1, 4,
    "chain: four requests");
  for (int i = 0; i < 4; i++) {
    voxgig_value* req = voxgig_getelem(reqs, v_int(i), voxgig_new_undef());
    CHECK_STR_EQ(get_str(req, "origin"), asked[i][0], "chain: each origin in order");
    CHECK_STR_EQ(get_str(req, "path"), asked[i][1], "chain: each path in order");
    if (0 == i) {
      char nonce[128];
      CHECK(verify("GET", "/first", get_str(req, "authorization"), SECRET, nonce),
        "chain: the first request verifies");
    } else {
      char said[96];
      snprintf(said, sizeof(said), "chain: %s %s carries no signature", asked[i][0], asked[i][1]);
      CHECK(NULL == get_str(req, "authorization"), said);
    }
  }
  int64_t s, r;
  record(sdk, &s, &r);
  CHECK_INT_EQ(s, 1, "chain: signed once");
  CHECK_INT_EQ(r, 0, "chain: refused none");
#endif
}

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

// A body function, as a body plan hands the transport: never called here.
static voxgig_value* unread_body(void* ud, voxgig_value* arg) {
  (void)arg;
  (*(int*)ud)++;
  return voxgig_new_undef();
}

// A multipart body, and a function body the transport reads as it sends,
// cannot be hashed without buffering.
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

  int reads = 0;
  Wire ws;
  ProjectNameSDK* streamed = client(over(), &ws, NULL);
  PNError* perr = NULL;
  voxgig_value* sres = sdk_direct(streamed, cmap(3, "method", v_str("PUT"), "path", v_str(PATH),
    "body", vfn(unread_body, &reads)), &perr);
  CHECK(NULL == perr, "sdk_direct never sets *err");
  CHECK(!res_ok(sres), "stream: refused");
  const char* serr = get_str(sres, "err");
  CHECK(NULL != serr && NULL != strstr(serr, "a stream body"), serr ? serr : "(no error)");
  CHECK_INT_EQ(nsent(&ws), 0, "stream: nothing sent");
  CHECK_INT_EQ(reads, 0, "stream: the body was not read");
  record(streamed, &s, &r);
  CHECK_INT_EQ(s, 0, "stream: signed none");
  CHECK_INT_EQ(r, 1, "stream: refused once");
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
  o.id = "";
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

// Whether the project requires the credential of the set the hmac scheme
// is sent alone in.
static bool required(void) {
  voxgig_value* sets = getp(shared_config(), "sets");
  voxgig_list* all = v_is_list(sets) ? voxgig_as_list(sets) : NULL;
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* held = getp(all->items[i], "scheme");
    voxgig_list* hl = v_is_list(held) ? voxgig_as_list(held) : NULL;
    if (NULL == hl || 1 != hl->len || !v_str_eq(getp(hl->items[0], "name"), get_str(scheme(), "name"))) {
      continue;
    }
    voxgig_value* ids = getp(all->items[i], "credential");
    return v_is_list(ids) && 0 < voxgig_as_list(ids)->len;
  }
  return false;
}

// Switched off by name: an empty map keeps a model default that turns it on.
// Refused at construction only where the project requires the credential;
// elsewhere the client is built and the server's 401 names the feature.
static void t_live_without_feature_refused(void) {
  if (skipped(no_scheme())) return;
  Over o = over();
  o.live = true;
  o.feature = cmap(1, "hmac", cmap(1, "active", v_bool(false)));
  Wire w;
  PNError* err = NULL;
  if (required()) {
    ProjectNameSDK* sdk = client(o, &w, &err);
    CHECK(NULL == sdk && NULL != err, "inactive: refused at construction");
    CHECK(NULL != err && NULL != strstr(err->msg, "signs every request"),
      NULL != err ? err->msg : "(no error)");
    return;
  }
  o.statuses[0] = 401;
  ProjectNameSDK* sdk = client(o, &w, &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "inactive: no client");
  if (NULL == sdk) return;
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "list";
  cs.point = cmap(5,
    "parts", v_list(),
    "args", cmap(1, "params", v_list()),
    "params", v_list(),
    "alias", v_map(),
    "transform", v_map());
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  if (NULL == make_spec_util(ctx, &err) || NULL == make_request_util(ctx, &err) ||
      NULL == make_response_util(ctx, &err)) {
    CHECK(false, NULL == err ? "inactive: a step failed" : err->msg);
    return;
  }
  CHECK_INT_EQ(nsent(&w), 1, "inactive: one request sent");
  CHECK(NULL == sent_header(&w, 0, header()), "inactive: the request went unsigned");
  PNError* said = NULL == ctx->result ? NULL : ctx->result->err;
  CHECK(NULL != said && 401 == ctx->result->status, "inactive: the request answered 401");
  const char* ending = ": the hmac feature is not active";
  size_t n = NULL == said || NULL == said->msg ? 0 : strlen(said->msg);
  bool named = strlen(ending) <= n && 0 == strcmp(said->msg + n - strlen(ending), ending);
  CHECK(named, NULL == said || NULL == said->msg ? "inactive: no message" : said->msg);
  if (named) printf("hmac: a client without the feature constructed and its 401 named the feature\n");
}

static void t_nothing_reaches_a_diagnostic(void) {
  if (skipped(no_scheme())) return;
  const char* canary[2] = { "CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4" };
  Over o = over();
  o.id = canary[0];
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
  RUN(t_untyped_body_signed_as_sent);
  RUN(t_redirect_signed_afresh);
  RUN(t_redirect_left_never_signed_again);
  RUN(t_hex_key_signs_as_its_bytes);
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
