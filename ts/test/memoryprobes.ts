// Programs beside a generated c SDK that free all they are handed, so that what
// LeakSanitizer reports of them, and what a second run of a case leaves held, is
// the SDK's own.

// The cases of an SDK with a planet, and those of one with every feature, every
// plugin of the binary feature and both upload sessions. Two more are wrong:
// `lost` loses what it made, and `stale` reads a value that its call has freed.
const MEMORY_CASES = [
  'client', 'load', 'list', 'write', 'direct', 'graphql',
  'missing', 'refused-client', 'transport-failure', 'cut-short', 'own-feature', 'order',
  'test-mode', 'held', 'circular',
]

const EVERY_MEMORY_CASES = [
  'refused-argument', 'socket', 'paging', 'stream', 'files', 'partial', 'sessions',
  'callbacks', 'failing-callbacks', 'features', 'each-feature',
]


const MEMORY_PROBE = String.raw`
#include "api.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef EVERY
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

#define CHECK(cond, why) do { if (!(cond)) { \
  printf("memory-probe: failed %s (line %d)\n", why, __LINE__); exit(3); } } while (0)

// ---- values, each kept in one place and released once -----------------------

static voxgig_value* with(voxgig_value* map, const char* key, voxgig_value* own) {
  voxgig_map_set(voxgig_as_map(map), key, own);
  return map;
}

static voxgig_value* one(const char* key, voxgig_value* own) { return with(v_map(), key, own); }

// ---- the program's own transport ----------------------------------------------

static const char* SAYS = "";
static int ASKED = 0;
static voxgig_value* HELD = NULL;

static voxgig_value* answer(int status, const char* type, const char* body) {
  voxgig_value* out = one("status", v_num(status));
  with(out, "statusText", v_str(200 == status ? "OK" : "Not OK"));
  with(out, "headers", one("content-type", v_str(type)));
  with(out, "body", v_str(body));
  voxgig_value* data = json_parse(body);
  with(out, "unreadable", v_bool(v_is_noval(data)));
  with(out, "json", json_thunk(data));
  voxgig_release(data);
  return out;
}

static voxgig_value* json(int status, const char* body) { return answer(status, "application/json", body); }

#ifdef EVERY
static voxgig_value* on(const char* feature, voxgig_value* opts) {
  return one(feature, with(opts, "active", v_bool(true)));
}

// A file of 4096 bytes, poured a chunk at a time up to END.
static char WAVE[4096];
static size_t AT = 0;
static size_t END = 0;

static voxgig_value* pour(void* ud, voxgig_value* arg) {
  (void)ud;
  if (voxgig_is_string(arg) || END <= AT) return voxgig_new_undef();
  size_t n = END - AT < 1000 ? END - AT : 1000;
  AT += n;
  return voxgig_new_string_n(WAVE + AT - n, n);
}

// A body the SDK sends, whole or a chunk at a time: its length.
static size_t take(voxgig_value* body) {
  size_t n = voxgig_is_string(body) ? voxgig_string_len(body) : 0;
  voxgig_value* next = v_undef();
  for (bool more = voxgig_is_func(body); more;) {
    voxgig_value* chunk = call_vfn(body, next);
    more = voxgig_is_string(chunk) && 0 < voxgig_string_len(chunk);
    if (more) n += voxgig_string_len(chunk);
    voxgig_release(chunk);
  }
  voxgig_release(next);
  voxgig_release(body);
  return n;
}

static voxgig_value* file(voxgig_value* def) {
  if (0 == strcmp("PUT", get_str(def, "method"))) {
    take(getp(def, "body"));
    return json(200, "{\"id\":\"e01\"}");
  }
  voxgig_value* headers = getp(def, "headers");
  const char* range = get_str(headers, "range");
  memset(WAVE, 'w', sizeof(WAVE));
  AT = NULL == range ? 0 : (size_t)atoi(range + 6);
  END = 0 == strcmp("cut", SAYS) && NULL == range ? 2500 : sizeof(WAVE);
  voxgig_release(headers);
  char len[32], of[64];
  snprintf(len, sizeof(len), "%zu", sizeof(WAVE) - AT);
  snprintf(of, sizeof(of), "bytes %zu-%zu/%zu", AT, sizeof(WAVE) - 1, sizeof(WAVE));
  headers = one("content-type", v_str("audio/wav"));
  with(headers, "content-length", v_str(len));
  with(headers, "etag", v_str("\"v1\""));
  if (NULL != range) with(headers, "content-range", v_str(of));
  voxgig_value* out = one("status", v_num(NULL == range ? 200 : 206));
  with(out, "statusText", v_str("OK"));
  with(out, "headers", headers);
  return with(out, "stream", vfn(pour, NULL));
}

// The server of an upload session: what it holds of WHOLE. Its line drops at
// the second append.
static const uint8_t WHOLE[5000];
static size_t STORED = 0;
static int APPENDS = 0;

static voxgig_value* session(const char* url, voxgig_value* def) {
  const char* method = get_str(def, "method");
  bool opens = 0 == strcmp("POST", method);
  bool appends = !opens && 0 != strcmp("GET", method);
  if (opens) STORED = 0;
  if (appends) {
    size_t n = take(getp(def, "body"));
    if (2 == ++APPENDS) return one("__err__", v_str("the line went dead"));
    STORED += n;
  }
  char at[256];
  snprintf(at, sizeof(at), "{\"id\":\"s1\",\"size\":%zu,\"offset\":%zu}", sizeof(WHOLE), STORED);
  voxgig_value* out = json(opens ? 201 : 200, at);
  voxgig_value* headers = getp(out, "headers");
  if (opens) {
    snprintf(at, sizeof(at), "%s/s1", url);
    with(headers, "location", v_str(at));
  }
  snprintf(at, sizeof(at), "%zu", STORED);
  with(headers, "upload-offset", v_str(at));
  if (NULL != strstr(url, "upload")) with(headers, "tus-resumable", v_str("1.0.0"));
  else with(headers, "upload-complete", v_str(sizeof(WHOLE) == STORED ? "?1" : "?0"));
  voxgig_release(headers);
  return out;
}
#endif

static voxgig_value* serve(void* ud, voxgig_value* args) {
  (void)ud;
  const char* url = voxgig_as_string(voxgig_list_get(voxgig_as_list(args), 0));
  if (0 == strcmp("stale", SAYS)) HELD = voxgig_list_get(voxgig_as_list(args), 1);
  if (0 == strcmp("held", SAYS)) HELD = voxgig_retain(voxgig_list_get(voxgig_as_list(args), 1));
#ifdef EVERY
  if (NULL != strstr(url, "/audio")) return file(voxgig_list_get(voxgig_as_list(args), 1));
  if (NULL != strstr(url, "upload") || NULL != strstr(url, "part")) {
    return session(url, voxgig_list_get(voxgig_as_list(args), 1));
  }
#endif
  int asked = ASKED++;
  if (0 == strcmp("missing", SAYS)) return json(404, "{\"message\":\"no such planet\"}");
  if (0 == strcmp("refuses", SAYS)) return one("__err__", v_str("the line went dead"));
  if (0 == strcmp("nothing", SAYS)) return NULL;
  if (0 == strcmp("text", SAYS)) return v_str("no answer at all");
  if (0 == strcmp("short", SAYS)) return json(200, "{\"id\":\"p01\",\"tit");
  if (0 == strcmp("busy", SAYS) && 0 == asked) return json(503, "{}");
  if (0 == strcmp("errors", SAYS)) return json(200, "{\"errors\":[{\"message\":\"no field a\"}]}");
  const char* last = strrchr(url, '/');
  if (0 == strncmp("planet", NULL == last ? url : last + 1, 6)) {
    if (0 == strcmp("pages", SAYS)) {
      voxgig_value* out = json(200, 0 == asked ? "[{\"id\":\"p01\"},{\"id\":\"p02\"}]" : "[{\"id\":\"p03\"}]");
      voxgig_value* headers = getp(out, "headers");
      with(headers, "link", v_str(0 == asked ? "</planet?page=2>; rel=\"next\"" : "</planet?page=3>; rel=\"next\""));
      voxgig_release(headers);
      return out;
    }
    return json(200, "[{\"id\":\"p01\",\"title\":\"one\"},{\"id\":\"p02\",\"title\":\"two\"},{\"id\":\"p03\"}]");
  }
  return json(200, "{\"id\":\"p01\",\"title\":\"one\"}");
}

static DemoSDK* client_with(const char* says, voxgig_value* features, const char* key) {
  SAYS = says;
  ASKED = 0;
  voxgig_value* opts = one("system", one("fetch", vfn(serve, NULL)));
  if (NULL != key) {
#ifdef PAIR
    with(with(opts, "qkey", v_str("PROBE-QUERY")), "hkey", v_str(key));
#else
    with(opts, "apikey", v_str(key));
#endif
  }
  if (NULL != features) with(opts, "feature", features);
  PNError* err = NULL;
  DemoSDK* client = demo_sdk_new(opts, &err);
  voxgig_release(opts);
  CHECK(NULL != client, NULL == err ? "client" : err->msg);
  return client;
}

static DemoSDK* client_of(const char* says, voxgig_value* features) {
  return client_with(says, features, "PROBE-KEY");
}

static void failed_with(PNError* err, const char* code) {
  CHECK(NULL != err, "the call did not fail");
  if (0 != strcmp(code, err->code)) printf("memory-probe: %s: %s\n", err->code, err->msg);
  CHECK(0 == strcmp(code, err->code), code);
  char* text = pn_error_str(err);
  CHECK(NULL != text && 0 < strlen(text), "error text");
  free(text);
  voxgig_value* record = pn_error_to_value(err);
  voxgig_release(record);
  pn_error_free(err);
}

static void has_title(Entity* e, const char* title) {
  voxgig_value* data = e->vt->data(e, NULL);
  const char* got = get_str(data, "title");
  CHECK(NULL != got && 0 == strcmp(title, got), "title");
  voxgig_release(data);
}

// ---- the calls ------------------------------------------------------------------

static void load_one(DemoSDK* client, const char* code) {
  Entity* planet = demo_planet(client, NULL);
  voxgig_value* match = one("id", v_str("p01"));
  PNError* err = NULL;
  Entity* got = planet->vt->load(planet, match, NULL, &err);
  voxgig_release(match);
  if (NULL != code) failed_with(err, code);
  else {
    CHECK(NULL == err, NULL == err ? "" : err->msg);
    has_title(got, "one");
  }
  entity_free(planet);
}

static void t_client(void) { demo_sdk_free(client_of("", NULL)); }

static void t_load(void) {
  DemoSDK* client = client_of("", NULL);
  load_one(client, NULL);
  demo_sdk_free(client);
}

static void list_all(DemoSDK* client) {
  Entity* planet = demo_planet(client, NULL);
  PNError* err = NULL;
  Entity** all = planet->vt->list(planet, NULL, NULL, &err);
  CHECK(NULL == err && NULL != all[2] && NULL == all[3], "list");
  has_title(all[1], "two");
  entity_list_free(all);
  entity_free(planet);
}

static void t_list(void) {
  DemoSDK* client = client_of("", NULL);
  list_all(client);
  demo_sdk_free(client);
}

static void write_one(DemoSDK* client) {
  Entity* planet = demo_planet(client, NULL);
  PNError* err = NULL;
  voxgig_value* data = with(one("title", v_str("one")), "id", v_str("p01"));
  planet->vt->create(planet, data, NULL, &err);
  CHECK(NULL == err, NULL == err ? "" : err->msg);
  planet->vt->update(planet, data, NULL, &err);
  CHECK(NULL == err, NULL == err ? "" : err->msg);
  planet->vt->patch(planet, data, NULL, &err);
  CHECK(NULL == err, NULL == err ? "" : err->msg);
  voxgig_release(data);
  voxgig_value* match = one("id", v_str("p01"));
  planet->vt->remove(planet, match, NULL, &err);
  CHECK(NULL == err && planet->vt->deleted(planet), "remove");
  voxgig_release(match);
  Entity* other = planet->vt->make(planet);
  entity_free(other);
  entity_free(planet);
}

static void t_write(void) {
  DemoSDK* client = client_of("", NULL);
  write_one(client);
  demo_sdk_free(client);
}

static voxgig_value* fetchargs(void) {
  voxgig_value* args = one("path", v_str("/planet/{id}"));
  with(args, "params", one("id", v_str("p01")));
  return with(args, "query", one("deep", v_str("yes")));
}

static void t_direct(void) {
  const char* says[] = { "", "missing", "refuses", "short" };
  for (size_t i = 0; i < 4; i++) {
    DemoSDK* client = client_of(says[i], NULL);
    voxgig_value* args = fetchargs();
    PNError* err = NULL;
    voxgig_value* res = sdk_direct(client, args, &err);
    voxgig_value* ok = getp(res, "ok");
    CHECK(NULL == err && voxgig_as_bool(ok) == (0 == i), "direct");
    voxgig_release(ok);
    voxgig_release(res);
    voxgig_value* def = sdk_prepare(client, args, &err);
    CHECK(NULL == err && NULL != get_str(def, "url"), "prepare");
    voxgig_release(def);
    voxgig_release(args);
    demo_sdk_free(client);
  }
}

static void t_graphql(void) {
  const char* says[] = { "", "errors" };
  for (size_t i = 0; i < 2; i++) {
    DemoSDK* client = client_of(says[i], NULL);
    voxgig_value* vars = one("a", v_int(1));
    PNError* err = NULL;
    voxgig_value* res = sdk_graphql(client, "query { a }", vars, NULL, &err);
    CHECK(NULL == err && NULL != res, "graphql");
    voxgig_release(res);
    voxgig_release(vars);
    demo_sdk_free(client);
  }
}

// ---- the ways out of a call that fails --------------------------------------------

static void t_missing(void) {
  DemoSDK* client = client_of("missing", NULL);
  load_one(client, "request_status");
  demo_sdk_free(client);
}

static void t_refused_client(void) {
  voxgig_value* opts = one("base", v_int(7));
  PNError* err = NULL;
  DemoSDK* client = demo_sdk_new(opts, &err);
  CHECK(NULL == client && NULL != err, "a wrong type was accepted");
  pn_error_free(err);
  voxgig_release(opts);
}

static void t_transport_failure(void) {
  const char* says[] = { "refuses", "nothing", "text" };
  for (size_t i = 0; i < 3; i++) {
    DemoSDK* client = client_of(says[i], NULL);
    Entity* planet = demo_planet(client, NULL);
    voxgig_value* match = one("id", v_str("p01"));
    PNError* err = NULL;
    planet->vt->load(planet, match, NULL, &err);
    CHECK(NULL != err, says[i]);
    pn_error_free(err);
    voxgig_release(match);
    entity_free(planet);
    demo_sdk_free(client);
  }
}

static void t_cut_short(void) {
  DemoSDK* client = client_of("short", NULL);
  load_one(client, "response_json_invalid");
  demo_sdk_free(client);
}

// ---- a feature of the program's own -------------------------------------------------

typedef struct { Feature base; const char* does; int done; } Own;

static const char* own_name(Feature* f) { (void)f; return "own"; }
static bool own_active(Feature* f) { (void)f; return true; }
static voxgig_value* own_options(Feature* f) { (void)f; return NULL; }
static void own_init(Feature* f, Context* ctx, voxgig_value* opts) { (void)f; (void)ctx; (void)opts; }

static void own_hook(Feature* f, const char* name, Context* ctx) {
  Own* own = (Own*)f;
  if (0 == strcmp("PrePoint", name) && 0 == strcmp("refuse", own->does)) {
    ctx_out_set_point_err(ctx, context_make_error(ctx, "own_refused", "not today"));
  }
  if (0 == strcmp("PreSpec", name) && 0 == strcmp("unfit", own->does)) {
    PNError* unfit = context_make_error(ctx, "own_unfit", "not like this");
    ctx_out_set_spec_err(ctx, unfit);
  }
  if (0 == strcmp("PreRequest", name)) {
    voxgig_value* said = v_str("yes");
    setp(ctx->spec->headers, "x-own", said);
    voxgig_release(said);
  }
  if (0 == strcmp("PreDone", name)) {
    voxgig_value* record = context_to_value(ctx);
    voxgig_release(record);
    free(context_str(ctx));
    own->done++;
  }
}

static const FeatureVT OWN = { own_name, own_active, own_options, own_init, own_hook, NULL };

static Fetcher INNER;

static voxgig_value* own_fetch(Fetcher* self, Context* ctx, const char* url, voxgig_value* def, PNError** err) {
  voxgig_value* got = INNER.fn(&INNER, ctx, url, def, err);
  if (0 != strcmp("fail", (const char*)self->state)) return got;
  voxgig_release(got);
  *err = context_make_error(ctx, "own_failed", "an answer nobody wants");
  return NULL;
}

static void t_own_feature(void) {
  const char* does[] = { "read", "refuse", "unfit", "wrap", "fail" };
  const char* codes[] = { NULL, "own_refused", "own_unfit", NULL, "own_failed" };
  for (size_t i = 0; i < 5; i++) {
    DemoSDK* client = client_of("", NULL);
    Own own = { { &OWN }, does[i], 0 };
    sdk_features_push(client, &own.base);
    Fetcher fetcher = { own_fetch, (void*)does[i] };
    if (2 < i) {
      Utility* utility = context_util(sdk_get_root_ctx(client));
      INNER = *utility->fetcher;
      utility->fetcher = &fetcher;
    }
    load_one(client, codes[i]);
    CHECK(0 < own.done || NULL != codes[i], does[i]);
    demo_sdk_free(client);
  }
}

// ---- who goes first, and what is held past a call ------------------------------------------

static void t_order(void) {
  DemoSDK* client = client_of("", NULL);
  Entity* planet = demo_planet(client, NULL);
  PNError* err = NULL;
  Entity** all = planet->vt->list(planet, NULL, NULL, &err);
  demo_sdk_free(client);
  entity_free(planet);
  voxgig_value* match = one("id", v_str("p01"));
  all[2]->vt->load(all[2], match, NULL, &err);
  CHECK(NULL == err, NULL == err ? "" : err->msg);
  has_title(all[2], "one");
  voxgig_release(match);
  entity_list_free(all);
}

static void t_test_mode(void) {
  voxgig_value* seed = one("entity", one("planet",
    one("p01", with(one("id", v_str("p01")), "title", v_str("one")))));
  DemoSDK* client = test_sdk(seed, NULL);
  voxgig_release(seed);
  load_one(client, NULL);
  demo_sdk_free(client);
}

static void t_held(void) {
  DemoSDK* client = client_of("held", NULL);
  load_one(client, NULL);
  const char* method = get_str(HELD, "method");
  CHECK(NULL != method && 0 == strcmp("GET", method), "a value held past its call");
  voxgig_release(HELD);
  demo_sdk_free(client);
}

#ifdef EVERY
static void t_refused_argument(void) {
  DemoSDK* client = client_of("", on("validate", v_map()));
  Entity* planet = demo_planet(client, NULL);
  PNError* err = NULL;
  planet->vt->load(planet, NULL, NULL, &err);
  CHECK(NULL != err && 0 == ASKED, "a load without its id was sent");
  pn_error_free(err);
  err = NULL;
  voxgig_value* data = one("title", v_int(7));
  planet->vt->create(planet, data, NULL, &err);
  CHECK(NULL != err && 0 == ASKED, "a create with a wrong type was sent");
  pn_error_free(err);
  voxgig_release(data);
  entity_free(planet);
  demo_sdk_free(client);
}

// ---- the SDK's own transport, against a server of this program ------------------------

static int PORT = 0;

static void speak(int c, const char* text) {
  while ('\0' != *text) {
    ssize_t n = write(c, text, strlen(text));
    if (n <= 0) return;
    text += n;
  }
}

static pid_t server(void) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in at = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
  socklen_t len = sizeof(at);
  CHECK(0 == bind(fd, (struct sockaddr*)&at, sizeof(at)) && 0 == listen(fd, 16), "listen");
  getsockname(fd, (struct sockaddr*)&at, &len);
  PORT = ntohs(at.sin_port);
  pid_t child = fork();
  if (0 != child) {
    close(fd);
    return child;
  }
  for (;;) {
    int c = accept(fd, NULL, NULL);
    char head[8192];
    size_t have = 0;
    while (have < sizeof(head) - 1) {
      ssize_t n = read(c, head + have, sizeof(head) - 1 - have);
      if (n <= 0) break;
      have += (size_t)n;
      head[have] = '\0';
      if (NULL != strstr(head, "\r\n\r\n")) break;
    }
    if (NULL != strstr(head, "/planet/slow")) usleep(400 * 1000);
    if (NULL != strstr(head, "/planet/moved ")) {
      speak(c, "HTTP/1.1 302 Found\r\nLocation: /planet/p01\r\nContent-Length: 0\r\n\r\n");
    } else if (NULL != strstr(head, "/planet/short")) {
      speak(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 90\r\n\r\n{\"id\":");
    } else {
      speak(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 26\r\n\r\n"
        "{\"id\":\"p01\",\"title\":\"one\"}");
    }
    close(c);
  }
}

static void ask(const char* id, voxgig_value* features, bool works) {
  char base[64];
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", PORT);
  voxgig_value* opts = one("base", v_str(base));
  if (NULL != features) with(opts, "feature", features);
  PNError* err = NULL;
  DemoSDK* client = demo_sdk_new(opts, &err);
  voxgig_release(opts);
  CHECK(NULL != client, NULL == err ? "client" : err->msg);
  Entity* planet = demo_planet(client, NULL);
  voxgig_value* match = one("id", v_str(id));
  planet->vt->load(planet, match, NULL, &err);
  if (works) has_title(planet, "one");
  CHECK(works == (NULL == err), NULL == err ? id : err->msg);
  pn_error_free(err);
  voxgig_release(match);
  entity_free(planet);
  demo_sdk_free(client);
}

static void t_socket(void) {
  pid_t child = server();
  ask("p01", NULL, true);
  ask("moved", NULL, true);
  ask("short", NULL, false);
  ask("slow", on("timeout", one("ms", v_int(60))), false);
  kill(child, SIGKILL);
  waitpid(child, NULL, 0);
  ask("p01", NULL, false);
}

// ---- walks left half way -----------------------------------------------------------------

static void t_paging(void) {
  DemoSDK* client = client_of("pages", on("paging", v_map()));
  Entity* planet = demo_planet(client, NULL);
  voxgig_value* ctrl = one("paging", v_map());
  size_t seen = 0;
  for (int page = 0; page < 2; page++) {
    PNError* err = NULL;
    Entity** all = planet->vt->list(planet, NULL, ctrl, &err);
    CHECK(NULL == err, NULL == err ? "" : err->msg);
    for (size_t i = 0; NULL != all[i]; i++) seen++;
    entity_list_free(all);
    voxgig_value* paging = getp(ctrl, "paging");
    voxgig_value* more = getp(paging, "hasMore");
    CHECK(voxgig_is_bool(more) && voxgig_as_bool(more), "a walk that goes on");
    voxgig_release(more);
    voxgig_release(paging);
  }
  CHECK(0 < seen && 2 == ASKED, "pages");
  voxgig_release(ctrl);
  entity_free(planet);
  demo_sdk_free(client);
}

static void t_stream(void) {
  voxgig_value* off[] = { NULL, on("streaming", v_map()), on("streaming", one("chunk", one("size", v_int(2)))) };
  for (size_t i = 0; i < 3; i++) {
    DemoSDK* client = client_of("", off[i]);
    Entity* planet = demo_planet(client, NULL);
    PNError* err = NULL;
    voxgig_value* items = planet_stream(planet, "list", NULL, NULL, &err);
    CHECK(NULL == err && 2 <= voxgig_as_list(items)->len, "stream");
    voxgig_value* first = voxgig_retain(voxgig_as_list(items)->items[0]);
    voxgig_release(items);
    CHECK(voxgig_isnode(first), "the item read outlives its list");
    voxgig_release(first);
    entity_free(planet);
    demo_sdk_free(client);
  }
  DemoSDK* client = client_of("missing", on("streaming", v_map()));
  Entity* planet = demo_planet(client, NULL);
  PNError* err = NULL;
  CHECK(NULL == planet_stream(planet, "list", NULL, NULL, &err), "a failed stream");
  failed_with(err, "request_status");
  entity_free(planet);
  demo_sdk_free(client);
}

// ---- files ---------------------------------------------------------------------------------

static int stops(void* user, const uint8_t* chunk, size_t len) {
  (void)chunk;
  *(size_t*)user += len;
  return 2000 <= *(size_t*)user;
}

static size_t reads(void* user, uint8_t* buf, size_t n) {
  size_t left = *(size_t*)user;
  size_t take = left < n ? left : n;
  memset(buf, 'r', take);
  *(size_t*)user -= take;
  return take;
}

static DemoSDK* files_client(const char* says) {
  return client_of(says, on("binary", one("attempts", v_int(1))));
}

static Entity* episode_of(DemoSDK* client) {
  Entity* episode = demo_episode(client, NULL);
  voxgig_value* match = one("id", v_str("e01"));
  voxgig_release(episode->vt->matchv(episode, match));
  voxgig_release(match);
  return episode;
}

static void t_files(void) {
  DemoSDK* client = files_client("");
  Entity* episode = episode_of(client);
  BinaryHandle audio = episode_binary(episode, "audio");
  PNError* err = NULL;

  size_t len = 0;
  uint8_t* all = binary_handle_bytes(&audio, NULL, NULL, &len, &err);
  CHECK(NULL != all && sizeof(WAVE) == len && 'w' == all[len - 1], NULL == err ? "bytes" : err->msg);
  free(all);

  size_t seen = 0;
  CHECK(NULL == binary_handle_pipe(&audio, stops, &seen, NULL, NULL, &err) && NULL != err, "a sink that stops");
  pn_error_free(err);
  err = NULL;

  size_t left = 3000;
  BinarySource source = binary_stream(client, reads, &left, 3000, "in.wav", "audio/wav", &err);
  CHECK(NULL == err, NULL == err ? "" : err->msg);
  CHECK(episode == binary_handle_put(&audio, source, NULL, NULL, &err) && 0 == left,
    NULL == err ? "put" : err->msg);
  binary_source_free(&source);

  // The reader keeps what it reads from, whichever goes first.
  BinaryReadStream* open = binary_handle_stream(&audio, NULL, NULL, &err);
  CHECK(NULL != open, NULL == err ? "stream" : err->msg);
  uint8_t head[1500];
  CHECK(0 < binary_read_stream_read(open, head, sizeof(head), &err) && NULL == err, "the first read");
  entity_free(episode);
  demo_sdk_free(client);
  CHECK(0 < binary_read_stream_read(open, head, sizeof(head), &err) && NULL == err, "a later read");
  binary_read_stream_free(open);
}

static void t_partial(void) {
  char dir[] = "/tmp/memory-probe-XXXXXX";
  CHECK(NULL != mkdtemp(dir), "a folder");
  char path[64], sweep[64];
  snprintf(path, sizeof(path), "%s/audio.wav", dir);
  DemoSDK* client = files_client("cut");
  Entity* episode = episode_of(client);
  BinaryHandle audio = episode_binary(episode, "audio");
  PNError* err = NULL;
  voxgig_value* opts = one("keepPartial", v_bool(true));
  CHECK(NULL == binary_handle_save(&audio, path, opts, NULL, &err) && NULL != err && NULL != err->resume,
    NULL == err ? "a save cut short" : err->msg);
  PNError* failed = err;
  err = NULL;
  CHECK(episode == binary_handle_save_resume(&audio, path, failed->resume, NULL, NULL, &err),
    NULL == err ? "resumed" : err->msg);
  pn_error_free(failed);
  voxgig_release(opts);
  BinarySource saved = binary_path(client, path, NULL, "audio/wav", &err);
  CHECK(episode == binary_handle_put(&audio, saved, NULL, NULL, &err), NULL == err ? "put" : err->msg);
  binary_source_free(&saved);
  entity_free(episode);
  demo_sdk_free(client);
  snprintf(sweep, sizeof(sweep), "rm -r %s", dir);
  CHECK(0 == system(sweep), "the folder");
}

// Each dialect: an upload whose line drops, and its rest by the token.
static void t_sessions(void) {
  for (int tus = 0; tus < 2; tus++) {
    APPENDS = 0;
    DemoSDK* client = client_of("", on("binary", one("session",
      with(one("chunk", v_int(2000)), "attempts", v_int(1)))));
    Entity* sent = tus ? demo_upload(client, NULL) : demo_part(client, NULL);
    voxgig_value* size = one("size", v_int(sizeof(WHOLE)));
    PNError* err = NULL;
    sent->vt->create(sent, size, NULL, &err);
    CHECK(NULL == err, NULL == err ? "" : err->msg);
    voxgig_release(size);

    BinarySource whole = binary_bytes(WHOLE, sizeof(WHOLE), NULL, NULL);
    CHECK(NULL == entity_session_send(sent, whole, NULL, NULL, &err) && NULL != err && 2000 == STORED,
      "an upload whose line drops");
    pn_error_free(err);
    err = NULL;
    BinarySessionToken* token = entity_session_token(sent, &err);
    CHECK(NULL != token, NULL == err ? "token" : err->msg);
    char* text = binary_session_token_json(token);
    BinarySessionToken* read = binary_session_token_parse(text, strlen(text));
    free(text);
    binary_session_token_free(token);

    Entity* rest = entity_session_resume(sent, read, &err);
    CHECK(NULL != rest, NULL == err ? "resume" : err->msg);
    binary_session_token_free(read);
    entity_free(sent);
    CHECK(rest == entity_session_send(rest, whole, NULL, NULL, &err) && sizeof(WHOLE) == STORED,
      NULL == err ? "the rest" : err->msg);
    entity_free(rest);
    demo_sdk_free(client);
  }
}

// ---- what a program's functions keep, and fail with ----------------------------------------

static voxgig_value* KEPT = NULL;
static voxgig_value* SAME = NULL;

// What a function is given with it stays at one address, as the SDK keeps one
// record for each pair of the two.
static int COUNTED = 0;
static DemoSDK* OTHER = NULL;

static voxgig_value* keeps(void* ud, voxgig_value* record) {
  (*(int*)ud)++;
  voxgig_release(KEPT);
  KEPT = voxgig_retain(record);
  return NULL;
}

static voxgig_value* calls(void* ud, voxgig_value* record) {
  (void)record;
  load_one(*(DemoSDK**)ud, NULL);
  return v_undef();
}

static voxgig_value* same_answer(void* ud, voxgig_value* args) {
  (void)ud; (void)args;
  return v_share(SAME);
}

static void t_callbacks(void) {
  COUNTED = 0;
  DemoSDK* client = client_of("", on("audit", one("sink", vfn(keeps, &COUNTED))));
  load_one(client, NULL);
  demo_sdk_free(client);
  CHECK(1 == COUNTED && NULL != get_str(KEPT, "outcome"), "the record the sink kept");
  voxgig_release(KEPT);
  KEPT = NULL;

  OTHER = client_of("", NULL);
  client = client_of("", on("audit", one("sink", vfn(calls, &OTHER))));
  load_one(client, NULL);
  demo_sdk_free(client);
  demo_sdk_free(OTHER);

  SAME = json(200, "{\"id\":\"p01\",\"title\":\"one\"}");
  voxgig_value* opts = one("system", one("fetch", vfn(same_answer, NULL)));
  client = demo_sdk_new(opts, NULL);
  voxgig_release(opts);
  load_one(client, NULL);
  load_one(client, NULL);
  demo_sdk_free(client);
  voxgig_release(SAME);
}

static voxgig_value* only(voxgig_value* own) {
  voxgig_value* list = v_list();
  voxgig_list_push(voxgig_as_list(list), own);
  return list;
}

static voxgig_value* breaks(void* ud, voxgig_value* arg) {
  (void)arg;
  (*(int*)ud)++;
  return one("__err__", v_str("it broke"));
}

static void t_failing_callbacks(void) {
  COUNTED = 0;
  DemoSDK* client = client_of("", on("audit", one("sink", vfn(breaks, &COUNTED))));
  load_one(client, NULL);
  CHECK(1 == COUNTED, "a sink that fails");
  demo_sdk_free(client);

  client = client_with("", on("secrets", one("providers", only(vfn(breaks, &COUNTED)))), NULL);
  load_one(client, "secrets_resolve");
  CHECK(2 == COUNTED && 0 == ASKED, "a provider that fails");
  demo_sdk_free(client);

  client = files_client("");
  Entity* episode = episode_of(client);
  BinaryHandle audio = episode_binary(episode, "audio");
  voxgig_value* ctrl = one("progress", vfn(breaks, &COUNTED));
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* all = binary_handle_bytes(&audio, NULL, ctrl, &len, &err);
  CHECK(NULL != all && 2 < COUNTED, NULL == err ? "a progress that fails" : err->msg);
  free(all);
  voxgig_release(ctrl);
  entity_free(episode);
  demo_sdk_free(client);
}

// ---- the features that hold what earlier calls answered ---------------------------------------

static void t_features(void) {
  voxgig_value* features = on("cache", v_map());
  with(features, "retry", with(one("active", v_bool(true)), "delay", one("min", v_int(1))));
  with(features, "telemetry", one("active", v_bool(true)));
  with(features, "metrics", one("active", v_bool(true)));
  with(features, "audit", one("active", v_bool(true)));
  with(features, "debug", one("active", v_bool(true)));
  DemoSDK* client = client_of("busy", features);
  load_one(client, NULL);
  load_one(client, NULL);
  CHECK(2 == ASKED, "a retry, then an answer from the cache");
  demo_sdk_free(client);
}

// ---- each feature of the SDK alone, with what it needs to take part ----------------------------

static voxgig_value* key_of(void* ud, voxgig_value* arg) { (void)ud; (void)arg; return v_str("PROBE-KEY"); }

static voxgig_value* unheard(void* ud, voxgig_value* arg) { (void)ud; (void)arg; return NULL; }

static voxgig_value* alone(const char* name) {
  voxgig_value* opts = v_map();
  if (0 == strcmp("cost", name)) with(opts, "unit", v_num(1));
  if (0 == strcmp("log", name)) with(opts, "logger", vfn(unheard, NULL));
  if (0 == strcmp("proxy", name)) with(opts, "url", v_str("http://127.0.0.1:1"));
  if (0 == strcmp("rbac", name)) with(opts, "permissions", only(v_str("*")));
  if (0 == strcmp("secrets", name)) with(opts, "providers", only(vfn(key_of, NULL)));
  return on(name, opts);
}

static void t_each_feature(void) {
  voxgig_map* all = voxgig_as_map(voxgig_map_get(voxgig_as_map(shared_config()), "feature"));
  int ran = 0;
  for (size_t i = 0; i < all->len; i++) {
    const char* name = all->entries[i].key;
    if (0 == strcmp("test", name)) continue;
    DemoSDK* client = client_with("missing", alone(name), 0 == strcmp("secrets", name) ? NULL : "PROBE-KEY");
    load_one(client, "request_status");
    SAYS = "";
    load_one(client, NULL);
    list_all(client);
    write_one(client);
    demo_sdk_free(client);
    ran++;
  }
  CHECK(18 < ran, "too few features ran");
}
#endif

static void t_lost(void) {
  char* lost = (char*)malloc(77);
  memset(lost, 1, 77);
  printf("memory-probe: lost %d\n", lost[3]);
  lost = NULL;
}

// Reads what its call has freed, which the sanitizer must report.
static void t_stale(void) {
  DemoSDK* client = client_of("stale", NULL);
  load_one(client, NULL);
  printf("memory-probe: stale %s\n", get_str(HELD, "method"));
  demo_sdk_free(client);
}

// The program takes its own reference back out before it lets the value go.
static void t_circular(void) {
  voxgig_value* ring = one("id", v_str("p01"));
  with(ring, "self", voxgig_retain(ring));
  voxgig_value* opts = one("headers", voxgig_retain(ring));
  PNError* err = NULL;
  CHECK(NULL == demo_sdk_new(opts, &err), "an option that holds itself was accepted");
  failed_with(err, "options_invalid");
  voxgig_release(opts);

  DemoSDK* client = client_of("", NULL);
  Entity* planet = demo_planet(client, ring);
  for (size_t i = 0; i < 20; i++) {
    voxgig_release(planet->vt->data(planet, ring));
    voxgig_release(planet->vt->matchv(planet, ring));
    err = NULL;
    planet->vt->load(planet, NULL, NULL, &err);
    CHECK(NULL == err, NULL == err ? "" : err->msg);
    planet->vt->create(planet, ring, NULL, &err);
    failed_with(err, "request_body_encode");
  }
  entity_free(planet);
  demo_sdk_free(client);
  voxgig_map_erase(voxgig_as_map(ring), "self");
  voxgig_release(ring);
}

typedef struct { const char* name; void (*run)(void); } Case;

static const Case CASES[] = {
  { "client", t_client }, { "load", t_load }, { "list", t_list }, { "write", t_write },
  { "direct", t_direct }, { "graphql", t_graphql }, { "missing", t_missing },
  { "refused-client", t_refused_client }, { "transport-failure", t_transport_failure },
  { "cut-short", t_cut_short }, { "own-feature", t_own_feature }, { "order", t_order },
  { "test-mode", t_test_mode }, { "held", t_held }, { "circular", t_circular },
#ifdef EVERY
  { "refused-argument", t_refused_argument }, { "socket", t_socket }, { "paging", t_paging },
  { "stream", t_stream }, { "files", t_files }, { "partial", t_partial }, { "sessions", t_sessions },
  { "callbacks", t_callbacks }, { "failing-callbacks", t_failing_callbacks },
  { "features", t_features }, { "each-feature", t_each_feature },
#endif
};

// The two the sanitizer must report.
static const Case WRONG[] = { { "lost", t_lost }, { "stale", t_stale } };

static int run(const Case* cases, size_t n, const char* want) {
  int ran = 0;
  for (size_t i = 0; i < n; i++) {
    if (NULL != want && 0 != strcmp(cases[i].name, want)) continue;
    cases[i].run();
    ran++;
  }
  return ran;
}

static int run_all(const char* want) {
  int ran = run(CASES, sizeof(CASES) / sizeof(CASES[0]), want);
  return ran + (NULL == want ? 0 : run(WRONG, sizeof(WRONG) / sizeof(WRONG[0]), want));
}

// The sanitizer's count of the bytes not yet freed, those still held as well.
size_t __sanitizer_get_current_allocated_bytes(void);

// The case named, else every one the sanitizer must pass, and what is held once
// it has run again: the first run makes what lives as long as the process.
int main(int argc, char** argv) {
  const char* want = 1 < argc ? argv[1] : NULL;
  setvbuf(stdout, NULL, _IONBF, 0);
  int ran = run_all(want);
  long before = (long)__sanitizer_get_current_allocated_bytes();
  run_all(want);
  long after = (long)__sanitizer_get_current_allocated_bytes();
  printf("memory-probe: %s ran %d, and again held %ld more bytes\n", NULL == want ? "all" : want, ran, after - before);
  return 0;
}
`


const GROWTH_PROBE = String.raw`
#include "api.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static long resident_kb(void) {
  long pages = 0;
  FILE* f = fopen("/proc/self/statm", "r");
  if (NULL == f || 1 != fscanf(f, "%*s %ld", &pages)) exit(3);
  fclose(f);
  return pages * (sysconf(_SC_PAGESIZE) / 1024);
}

static voxgig_value* with(voxgig_value* map, const char* key, voxgig_value* own) {
  voxgig_map_set(voxgig_as_map(map), key, own);
  return map;
}

static voxgig_value* serve(void* ud, voxgig_value* args) {
  (void)ud;
  const char* url = voxgig_as_string(voxgig_list_get(voxgig_as_list(args), 0));
  bool one = NULL != strstr(url, "/p01");
  voxgig_value* data = json_parse(one ? "{\"id\":\"p01\",\"title\":\"one\"}"
    : "[{\"id\":\"p01\",\"title\":\"one\"},{\"id\":\"p02\",\"title\":\"two\"}]");
  voxgig_value* out = with(with(v_map(), "status", v_num(200)), "statusText", v_str("OK"));
  with(out, "headers", with(v_map(), "content-type", v_str("application/json")));
  with(out, "json", json_thunk(data));
  voxgig_release(data);
  return out;
}

static void ends_well(PNError* err) {
  if (NULL == err) return;
  printf("growth: failed %s\n", err->msg);
  exit(3);
}

// growth <own | test> <calls> <features, or -> [keep: the program frees no list]
int main(int argc, char** argv) {
  bool own = 0 == strcmp("own", argv[1]);
  long calls = atol(argv[2]);
  bool keep = 4 < argc;

  voxgig_value* features = v_map();
  char* names = strdup(argv[3]);
  for (char* n = strtok(names, ",-"); NULL != n; n = strtok(NULL, ",-")) {
    with(features, n, with(v_map(), "active", v_bool(true)));
  }
  free(names);
  voxgig_value* opts = with(v_map(), "feature", features);

  PNError* err = NULL;
  DemoSDK* client = NULL;
  if (own) {
    with(opts, "system", with(v_map(), "fetch", vfn(serve, NULL)));
    client = demo_sdk_new(opts, &err);
    ends_well(err);
  } else {
    voxgig_value* seed = json_parse("{\"entity\":{\"planet\":{\"p01\":{\"id\":\"p01\",\"title\":\"one\"},"
      "\"p02\":{\"id\":\"p02\",\"title\":\"two\"}}}}");
    client = test_sdk(seed, opts);
    voxgig_release(seed);
  }
  voxgig_release(opts);

  Entity* planet = demo_planet(client, NULL);
  voxgig_value* match = with(v_map(), "id", v_str("p01"));
  long early = 0;
  for (long i = 1; i <= calls; i++) {
    if (0 == i % 2) {
      planet->vt->load(planet, match, NULL, &err);
      ends_well(err);
    } else {
      Entity** all = planet->vt->list(planet, NULL, NULL, &err);
      ends_well(err);
      if (NULL == all[1]) exit(3);
      if (!keep) entity_list_free(all);
    }
    if (calls / 10 == i) early = resident_kb();
  }
  long late = resident_kb();

  voxgig_release(match);
  entity_free(planet);
  demo_sdk_free(client);
  printf("growth: %s with %s: %ld KB after %ld calls, %ld KB after %ld\n",
    argv[1], argv[3], early, calls / 10, late, calls);
  return 0;
}
`


// The ways a program's function may end other than by returning before any
// call begun later does, each with the calls the probe ends.
const LEAVE_CASES = { transport: 3, hook: 3, nested: 3, crossed: 7, under: 4 }


const LEAVE_PROBE = String.raw`
#include "api.h"

#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ucontext.h>

#define CHECK(cond, why) do { if (!(cond)) { \
  printf("leave-probe: failed %s (line %d)\n", why, __LINE__); exit(3); } } while (0)

static const char* WAY = "";
static DemoSDK* CLIENT = NULL;
static int CALLS = 0;

static bool way(const char* name) { return 0 == strcmp(name, WAY); }

static voxgig_value* with(voxgig_value* map, const char* key, voxgig_value* own) {
  voxgig_map_set(voxgig_as_map(map), key, own);
  return map;
}

static void load(void) {
  PNError* err = NULL;
  Entity* planet = demo_planet(CLIENT, NULL);
  voxgig_value* match = with(v_map(), "id", v_str("p01"));
  planet->vt->load(planet, match, NULL, &err);
  voxgig_release(match);
  CHECK(NULL == err, err->msg);
  voxgig_value* data = planet->vt->data(planet, NULL);
  const char* title = get_str(data, "title");
  CHECK(NULL != title && 0 == strcmp("one", title), "a call read another answer");
  voxgig_release(data);
  entity_free(planet);
  CALLS++;
}

// ---- two coroutines, each of which loads ----------------------------------------

static ucontext_t MAIN;
static ucontext_t LOADS[2];
static int RUNS = -1; // The coroutine that runs until its transport is asked

static void begin(int i) {
  static char stacks[2][1 << 20];
  getcontext(&LOADS[i]);
  LOADS[i].uc_stack.ss_sp = stacks[i];
  LOADS[i].uc_stack.ss_size = sizeof(stacks[i]);
  LOADS[i].uc_link = &MAIN;
  makecontext(&LOADS[i], load, 0);
  RUNS = i;
  swapcontext(&MAIN, &LOADS[i]);
}

static void finish(int i) { swapcontext(&MAIN, &LOADS[i]); }

// ---- the functions that leave ----------------------------------------------------

static jmp_buf OUT;
static bool LEAVES = false;

static void leave(void) {
  if (!LEAVES) return;
  LEAVES = false;
  longjmp(OUT, 1);
}

static voxgig_value* serve(void* ud, voxgig_value* args) {
  (void)ud;
  (void)args;
  voxgig_value* data = json_parse("{\"id\":\"p01\",\"title\":\"one\"}");
  if (way("nested")) {
    static int depth = 0;
    if (0 < depth) longjmp(OUT, 1);
    depth++;
    if (0 == setjmp(OUT)) load();
    depth--;
  } else if (!way("hook")) {
    leave();
  }
  if (0 <= RUNS) {
    int i = RUNS;
    RUNS = -1;
    swapcontext(&LOADS[i], &MAIN);
  }
  voxgig_value* out = with(with(v_map(), "status", v_num(200)), "statusText", v_str("OK"));
  with(out, "headers", with(v_map(), "content-type", v_str("application/json")));
  with(out, "json", json_thunk(data));
  voxgig_release(data);
  return out;
}

static const char* own_name(Feature* f) { (void)f; return "own"; }
static bool own_active(Feature* f) { (void)f; return true; }
static voxgig_value* own_options(Feature* f) { (void)f; return NULL; }
static void own_init(Feature* f, Context* ctx, voxgig_value* opts) { (void)f; (void)ctx; (void)opts; }
static void own_hook(Feature* f, const char* name, Context* ctx) {
  (void)f;
  (void)ctx;
  if (way("hook") && 0 == strcmp("PreSpec", name)) leave();
}

// ---- the ways -----------------------------------------------------------------------

static void jumps(void) {
  for (int i = 0; i < 3; i++) {
    LEAVES = true;
    if (0 == setjmp(OUT)) load();
    CHECK(!LEAVES, "nothing left the call");
  }
}

static void crossed(void) {
  begin(0);
  begin(1);
  load();
  finish(0);
  load();
  finish(1);
}

static voxgig_value* ends_the_first(void* ud, voxgig_value* arg) {
  (void)ud;
  (void)arg;
  finish(0);
  return v_int(7);
}

static voxgig_value* holds(void* ud, voxgig_value* arg) {
  (void)ud;
  voxgig_value* ends = vfn(ends_the_first, NULL);
  voxgig_value* seven = call_vfn(ends, arg);
  voxgig_value* out = json_thunk(seven);
  voxgig_release(seven);
  voxgig_release(ends);
  return out;
}

// A call ends while two function values run that were called beside it.
static void under(void) {
  begin(0);
  voxgig_value* outer = vfn(holds, NULL);
  voxgig_value* thunk = call_vfn(outer, outer);
  voxgig_value* seven = call_json(thunk);
  CHECK(voxgig_is_int(seven) && 7 == voxgig_as_int(seven), "a thunk of another call");
  voxgig_release(seven);
  voxgig_release(thunk);
  voxgig_release(outer);
}

int main(int argc, char** argv) {
  (void)argc;
  WAY = argv[1];
  setvbuf(stdout, NULL, _IONBF, 0);

  voxgig_value* opts = with(v_map(), "system", with(v_map(), "fetch", vfn(serve, NULL)));
  PNError* err = NULL;
  CLIENT = demo_sdk_new(opts, &err);
  CHECK(NULL != CLIENT, err->msg);
  voxgig_release(opts);
  static const FeatureVT OWN = { own_name, own_active, own_options, own_init, own_hook, NULL };
  Feature own = { .vt = &OWN };
  sdk_features_push(CLIENT, &own);

  load();
  if (way("transport") || way("hook")) jumps();
  if (way("crossed")) crossed();
  if (way("under")) under();
  load();
  load();
  demo_sdk_free(CLIENT);
  printf("leave-probe: %s, %d calls ended\n", WAY, CALLS);
  return 0;
}
`


export { EVERY_MEMORY_CASES, GROWTH_PROBE, LEAVE_CASES, LEAVE_PROBE, MEMORY_CASES, MEMORY_PROBE }
