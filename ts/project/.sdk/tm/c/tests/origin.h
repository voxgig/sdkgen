// The API, another server beside it, and a client whose features and transport
// a test chooses. One forked process serves both over the loopback interface,
// so the cases see what the SDK's own transport sends. 127.0.0.1 and localhost
// differ as hosts, so as origins.

#ifndef PROJECTNAME_TEST_ORIGIN_H
#define PROJECTNAME_TEST_ORIGIN_H

#include "feature_harness.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define KEY "APIKEY-canary-k4f8w2"
#define BEARER "BEARER-canary-b7d2x5"
#define REFRESH "REFRESH-canary-r3n6y8"
#define REFRESHED "REFRESHED-canary-t9q1z4"
#define OPT "OPTION-canary-o5h3j7"
#define COOKIE "COOKIE-canary-c2m8l6"
#define HSECRET "HMAC-secret-s6v4p9"
#define STATED "STATED-canary-l1k5m3"
#define CAPSIG "CAPSIG-p9o8i7u6y5"
#define CAPKEY "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
#define CAPTOKEN "captok-7"

// As a store signs a download, plain values beside the secret ones.
#define SIGNED "/file?X-Amz-Algorithm=HMAC-SHA256"                                   \
  "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest"            \
  "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=captok-7"       \
  "&X-Amz-Signature=CAPSIG-p9o8i7u6y5&response-content-type=application%2Foctet-stream" \
  "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

// The options that hold the signing key here: every SDK has them, and nothing
// these cases send reads them.
#define KEY_ID "path.prefix"
#define KEY_SECRET "path.suffix"

// A text in printf's form, kept for as long as the test runs.
__attribute__((format(printf, 1, 2))) FH const char* textf(const char* form, ...) {
  va_list args;
  va_start(args, form);
  va_list again;
  va_copy(again, args);
  int len = vsnprintf(NULL, 0, form, args);
  va_end(args);
  char* out = (char*)malloc((size_t)len + 1);
  vsnprintf(out, (size_t)len + 1, form, again);
  va_end(again);
  return out;
}

FH bool same_text(const char* a, const char* b) { return 0 == strcmp(a, b); }

// A copy of a map with one value of its own: the generated config is shared.
FH voxgig_value* with(voxgig_value* map, const char* key, voxgig_value* value) {
  voxgig_value* out = map_copied(map);
  setp(out, key, value);
  return out;
}

FH int sized(voxgig_value* list) { return (int)voxgig_as_list(list)->len; }

FH voxgig_value* item(voxgig_value* list, int i) { return voxgig_as_list(list)->items[i]; }

// ---- one request as a server received it --------------------------------------
// { at, origin, method, url, headers, body }, its header names in lower case.

FH const char* field(voxgig_value* arrival, const char* name) {
  const char* text = get_str(arrival, name);
  return NULL == text ? "" : text;
}

FH const char* header(voxgig_value* arrival, const char* name) {
  return field(getp(arrival, "headers"), name);
}

FH bool header_holds(voxgig_value* arrival, const char* text) {
  voxgig_value* headers = getp(arrival, "headers");
  for (size_t i = 0; voxgig_is_map(headers) && i < voxgig_as_map(headers)->len; i++) {
    if (NULL != strstr(voxgig_as_string(voxgig_as_map(headers)->entries[i].value), text)) return true;
  }
  return false;
}

FH bool holds(voxgig_value* arrival, const char* text) {
  return NULL != strstr(field(arrival, "url"), text) || header_holds(arrival, text);
}

// Its method and its whole URL.
FH const char* line(voxgig_value* arrival) {
  return textf("%s %s%s", field(arrival, "method"), field(arrival, "origin"), field(arrival, "url"));
}

// ---- the servers ----------------------------------------------------------------

// What the servers and the cases share: a request is in the log, as JSON,
// before its answer goes out.
typedef struct {
  // Where the API redirects a request for any other path of its own.
  char moved[128];
  bool spent;
  int signatures;
  char signature[16][320];
  size_t len;
  char log[1 << 20];
} World;

static World* WORLD = NULL;
static pid_t SERVERS = -1;
static const char* API = "";
// The other server, at the address an operation may declare, and under a name
// that nothing declares.
static const char* DECLARED = "";
static const char* OTHERHOST = "";

typedef struct {
  int status;
  const char* header;
  const char* body;
} Reply;

static const Reply OK_REPLY = { 200, "", "{\"ok\":true}" };

FH Reply empty_reply(int status) { return (Reply){ status, "", "{}" }; }

FH Reply moved_to(int status, const char* to) {
  return (Reply){ status, textf("Location: %s\r\n", to), "" };
}

FH Reply api_reply(voxgig_value* sent, const char* path) {
  if (same_text(path, "/token")) {
    return (Reply){ 200, "", "{\"access_token\":\"" REFRESHED "\"}" };
  }
  // The token a client holds before its first call there is spent.
  if (same_text(path, "/guarded")) {
    bool open = WORLD->spent && holds(sent, REFRESHED);
    WORLD->spent = true;
    return open ? OK_REPLY : empty_reply(403);
  }
  if (same_text(path, "/up")) return moved_to(307, textf("%s/landed", DECLARED));
  if (same_text(path, "/up-other")) return moved_to(307, textf("%s/landed", OTHERHOST));
  if (same_text(path, "/away-back")) return moved_to(307, textf("%s/back", OTHERHOST));
  if (same_text(path, "/signed")) return moved_to(302, textf("%s%s", OTHERHOST, SIGNED));
  if (same_text(path, "/created")) {
    return (Reply){ 201, textf("Location: %s%s\r\n", OTHERHOST, SIGNED), "{\"id\":\"c1\"}" };
  }
  bool stays = same_text(path, "/home") || same_text(path, "/ok") || '\0' == WORLD->moved[0];
  return stays ? OK_REPLY : moved_to(307, WORLD->moved);
}

FH Reply other_reply(const char* path) {
  if (same_text(path, "/denied")) return empty_reply(403);
  if (same_text(path, "/unauthorized")) return empty_reply(401);
  if (same_text(path, "/hop")) return moved_to(302, textf("%s/landed", OTHERHOST));
  if (same_text(path, "/hop-same")) return moved_to(302, "/landed");
  if (same_text(path, "/back")) return moved_to(307, textf("%s/home", API));
  return (Reply){ 200, "X-Cost: 5\r\n", "{\"id\":\"landed\",\"title\":\"Landed\"}" };
}

FH bool read_more(int from, char* buf, size_t cap, size_t* len) {
  ssize_t got = read(from, buf + *len, cap - 1 - *len);
  if (got <= 0) return false;
  *len += (size_t)got;
  buf[*len] = '\0';
  return true;
}

FH void unchunk(char* body) {
  char* to = body;
  for (char* from = body;;) {
    size_t size = (size_t)strtoul(from, &from, 16);
    if (0 == size) break;
    memmove(to, from + 2, size);
    to += size;
    from += size + 4;
  }
  *to = '\0';
}

// A request read to its end, a repeated header's values joined; NULL for none.
FH voxgig_value* received(int from, const char* at) {
  static char buf[1 << 16];
  size_t len = 0;
  char* end = NULL;
  buf[0] = '\0';
  while (NULL == (end = strstr(buf, "\r\n\r\n"))) {
    if (!read_more(from, buf, sizeof(buf), &len)) return NULL;
  }

  voxgig_value* headers = v_map();
  for (const char* head = strstr(buf, "\r\n") + 2; head < end; head += strcspn(head, "\r") + 2) {
    size_t size = strcspn(head, ":");
    char* name = spelled(ct_part(head, size), false);
    const char* value = head + size + 1 + strspn(head + size + 1, " ");
    const char* text = textf("%.*s", (int)strcspn(value, "\r"), value);
    const char* before = get_str(headers, name);
    setp(headers, name, v_str(NULL == before ? text : textf("%s, %s", before, text)));
  }

  char* body = end + 4;
  bool chunks = NULL != get_str(headers, "transfer-encoding");
  size_t want = (size_t)strtoul(textf("0%s", field(headers, "content-length")), NULL, 10);
  while (chunks ? NULL == strstr(body, "0\r\n\r\n") : strlen(body) < want) {
    if (!read_more(from, buf, sizeof(buf), &len)) break;
  }
  if (chunks) unchunk(body);

  size_t method = strcspn(buf, " ");
  const char* url = buf + method + 1;
  return cmap(6, "at", v_str(at), "origin", v_str(textf("http://%s", field(headers, "host"))),
    "method", v_str(textf("%.*s", (int)method, buf)),
    "url", v_str(textf("%.*s", (int)strcspn(url, " "), url)),
    "headers", headers, "body", v_str(body));
}

FH void serve_one(int from, const char* at) {
  voxgig_value* sent = received(from, at);
  if (NULL == sent) return;
  const char* entry = voxgig_jsonify(sent, NULL);
  int size = snprintf(WORLD->log + WORLD->len, sizeof(WORLD->log) - WORLD->len, "%s%s",
    0 == WORLD->len ? "" : ",", entry);
  WORLD->len += (size_t)size;

  const char* url = field(sent, "url");
  const char* path = textf("%.*s", (int)strcspn(url, "?"), url);
  bool api = same_text(at, "api");
  const char* signature = header(sent, "x-hmac");
  if (api && '\0' != signature[0] && WORLD->signatures < 16) {
    snprintf(WORLD->signature[WORLD->signatures++], sizeof(WORLD->signature[0]), "%s", signature);
  }
  Reply reply = api ? api_reply(sent, path) : other_reply(path);
  const char* answer = textf("HTTP/1.1 %d Answer\r\nContent-Type: application/json\r\n"
    "Content-Length: %lu\r\n%s\r\n%s", reply.status, (unsigned long)strlen(reply.body), reply.header,
    same_text(field(sent, "method"), "HEAD") ? "" : reply.body);
  for (size_t left = strlen(answer); 0 < left;) {
    ssize_t sent_now = write(from, answer, left);
    if (sent_now <= 0) return;
    answer += sent_now;
    left -= (size_t)sent_now;
  }
}

FH void serve_both(int api, int other, pid_t test) {
  struct pollfd ready[2] = { { api, POLLIN, 0 }, { other, POLLIN, 0 } };
  signal(SIGPIPE, SIG_IGN);
  while (test == getppid()) {
    if (poll(ready, 2, 1000) <= 0) continue;
    for (int i = 0; i < 2; i++) {
      int from = 0 == (ready[i].revents & POLLIN) ? -1 : accept(ready[i].fd, NULL, NULL);
      if (from < 0) continue;
      serve_one(from, 0 == i ? "api" : "other");
      shutdown(from, SHUT_WR);
      close(from);
    }
  }
}

FH int listener(int* port) {
  struct sockaddr_in addr;
  socklen_t len = sizeof(addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (0 != bind(fd, (struct sockaddr*)&addr, sizeof(addr)) || 0 != listen(fd, 16)) return -1;
  getsockname(fd, (struct sockaddr*)&addr, &len);
  *port = ntohs(addr.sin_port);
  return fd;
}

FH bool world_open(void) {
  int port[2] = { 0, 0 };
  int api = listener(&port[0]);
  int other = listener(&port[1]);
  void* shared = mmap(NULL, sizeof(World), PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  if (api < 0 || other < 0 || MAP_FAILED == shared) return false;
  WORLD = (World*)shared;
  API = textf("http://127.0.0.1:%d", port[0]);
  DECLARED = textf("http://127.0.0.1:%d", port[1]);
  OTHERHOST = textf("http://localhost:%d", port[1]);
  pid_t test = getpid();
  fflush(NULL);
  SERVERS = fork();
  if (0 == SERVERS) {
    serve_both(api, other, test);
    _exit(0);
  }
  close(api);
  close(other);
  return 0 < SERVERS;
}

FH void world_close(void) {
  kill(SERVERS, SIGKILL);
  waitpid(SERVERS, NULL, 0);
}

// Forgets what arrived.
FH void world_reset(void) {
  WORLD->len = 0;
  WORLD->log[0] = '\0';
}

// The servers as a case finds them.
FH void world_fresh(void) {
  world_reset();
  WORLD->moved[0] = '\0';
  WORLD->spent = false;
  WORLD->signatures = 0;
}

// What arrived at a server, "api" or "other", or at both, in order.
FH voxgig_value* arrivals(const char* at) {
  voxgig_value* all = json_parse(textf("[%s]", WORLD->log));
  if (NULL == at) return all;
  voxgig_value* out = v_list();
  for (int i = 0; i < sized(all); i++) {
    if (same_text(field(item(all, i), "at"), at)) {
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(item(all, i)));
    }
  }
  return out;
}

FH int refreshes(void) {
  int count = 0;
  voxgig_value* sent = arrivals("api");
  for (int i = 0; i < sized(sent); i++) count += same_text(field(item(sent, i), "url"), "/token");
  return count;
}

// Every canary a request to another origin must not carry, wherever it hides.
FH const char* leaked(voxgig_value* arrival) {
  static const char* const canaries[] = { KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET };
  static const char* const names[] = { "authorization", "cookie", "x-api-key", "x-hmac" };
  const char* found = "";
  for (size_t i = 0; i < sizeof(canaries) / sizeof(canaries[0]); i++) {
    bool out = holds(arrival, canaries[i]) || NULL != strstr(field(arrival, "body"), canaries[i]);
    if (out) found = textf("%s%s, ", found, canaries[i]);
  }
  for (int i = 0; i < WORLD->signatures; i++) {
    if (holds(arrival, WORLD->signature[i])) found = textf("%sa signature, ", found);
  }
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
    if ('\0' != header(arrival, names[i])[0]) found = textf("%s%s, ", found, names[i]);
  }
  return found;
}

// ---- the client --------------------------------------------------------------

// PayConex's format, signing into a header of its own.
FH voxgig_value* hmac_scheme(void) {
  return json_parse("{\"name\":\"hmac\",\"kind\":\"hmac\","
    "\"slot\":{\"id\":\"" KEY_ID "\",\"secret\":\"" KEY_SECRET "\"},"
    "\"credential\":[\"" KEY_ID "\",\"" KEY_SECRET "\"],"
    "\"hmac\":{\"header\":\"x-hmac\","
    "\"value\":[\"Hmac id=\\\"\",\"id\",\"\\\", nonce=\\\"\",\"nonce\",\"\\\", timestamp=\\\"\","
    "\"timestamp\",\"\\\", response=\\\"\",\"signature\",\"\\\"\"],"
    "\"sign\":[\"\",\"method\",\" \",\"path\",\"\\n\",\"nonce\",\"\\n\",\"timestamp\",\"\\n\\n\","
    "\"bodyhash\",\"\"],"
    "\"digest\":\"sha256\",\"decode\":\"utf8\",\"output\":\"hex\","
    "\"body\":{\"digest\":\"sha256\",\"output\":\"hex\"},\"nonce\":{\"bytes\":32,\"output\":\"hex\"},"
    "\"time\":\"unix\",\"path\":\"path\"}}");
}

// The scheme a refreshed token goes to, beside the one that signs.
FH voxgig_value* bearer_scheme(void) {
  return json_parse("{\"name\":\"bearer\",\"kind\":\"bearer\",\"slot\":{\"token\":\"token\"},"
    "\"credential\":[\"token\"],"
    "\"auth\":{\"in\":\"header\",\"name\":\"Authorization\",\"prefix\":\"Bearer\"}}");
}

FH voxgig_value* auth_off(void) { return cmap(1, "active", v_bool(false)); }

// What the pipeline gives an API request before the transport.
FH voxgig_value* api_headers(void) {
  return cmap(4, "authorization", v_str("Bearer " BEARER), "x-api-key", v_str(KEY),
    "x-opt", v_str(OPT), "cookie", v_str("origin-probe=" COOKIE));
}

FH Fetcher* fetcher_with(FetchFn fn, void* state) {
  Fetcher* out = (Fetcher*)calloc(1, sizeof(Fetcher));
  *out = (Fetcher){ fn, state };
  return out;
}

// The state of a wrapper over the client's transport.
typedef struct {
  Fetcher* inner;
  void* how;
} Wrapped;

FH void* how_of(Fetcher* self) { return ((Wrapped*)self->state)->how; }

FH voxgig_value* handed(Fetcher* self, Context* ctx, const char* url, voxgig_value* def, PNError** err) {
  Fetcher* inner = ((Wrapped*)self->state)->inner;
  return inner->fn(inner, ctx, url, def, err);
}

// What a request came to: the transport's answer, or the error it ended in.
typedef struct {
  voxgig_value* value;
  PNError* err;
} Answer;

FH int status_of(Answer answer) {
  return NULL == answer.err && voxgig_is_map(answer.value) ? (int)to_int(getp(answer.value, "status")) : -1;
}

// What a case gives its client beside the world's API as its base.
typedef struct {
  FhFeat features[3];
  size_t nfeatures;
  // NULL for the SDK's own.
  Fetcher* transport;
  FetchFn wrap;
  void* how;
  voxgig_value* schemes;
} Case;

typedef struct {
  ProjectNameSDK* client;
  Utility* utility;
  Context* rootctx;
} Stack;

// A client of these options, each where this SDK sets it.
FH ProjectNameSDK* made(voxgig_value* options) {
  PNError* err = NULL;
  ProjectNameSDK* client = projectname_sdk_new(filled(options, NULL), &err);
  if (NULL == client) {
    fprintf(stderr, "origin: no client: %s\n", err->msg);
    abort();
  }
  return client;
}

// A client as the generated constructor leaves it: the options, the clean
// registry, the check of a bare request in front of the transport, and the
// features' wrappers over it, in the order given. Its schemes are the case's,
// which this SDK need not declare.
FH Stack stack_of(Case how) {
  voxgig_value* given = cmap(3, "base", v_str(API),
    "headers", cmap(2, "x-opt", v_str(OPT), "cookie", v_str("origin-probe=" COOKIE)), "auth", auth_off());
  ProjectNameSDK* client = made(at_path(given));
  client->features_len = 0;
  client->signer = NULL;

  voxgig_value* options = at_path(given);
  place(options, option_path("auth.active"), v_bool(true), false);
  place(options, option_path(KEY_ID), v_str(KEY), false);
  place(options, option_path(KEY_SECRET), v_str(HSECRET), false);

  voxgig_value* own = shared_config();
  voxgig_value* defaults = voxgig_clone(getp(own, "options"));
  place(defaults, option_path("auth"), cmap(1, "active", v_bool(true)), true);
  voxgig_value* set = cmap(2, "name", v_str("origin"),
    "scheme", NULL == how.schemes ? clist(1, hmac_scheme()) : how.schemes);

  Utility* utility = sdk_get_utility(client);
  utility->fetcher = bare_guard(NULL == how.transport ? fetcher_with(fetcher_util, NULL) : how.transport);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.client = client;
  cs.utility = utility;
  cs.config = with(with(own, "options", defaults), "sets", clist(1, set));
  cs.options = options;
  cs.shared = v_map();
  cs.cleancfg = sdk_get_root_ctx(client)->cleancfg;
  Context* rootctx = make_context_util(cs, NULL);
  client->rootctx = rootctx;
  clean_add_util(rootctx, KEY);
  clean_add_util(rootctx, HSECRET);
  clean_add_util(rootctx, "origin-probe=" COOKIE);

  for (size_t i = 0; i < how.nfeatures; i++) {
    Feature* f = how.features[i].f;
    voxgig_value* on = voxgig_is_map(how.features[i].options) ? how.features[i].options : v_map();
    f->vt->init(f, rootctx, with(on, "active", v_bool(true)));
    sdk_features_push(client, f);
  }
  if (NULL != how.wrap) {
    Wrapped* state = (Wrapped*)calloc(1, sizeof(Wrapped));
    *state = (Wrapped){ utility->fetcher, how.how };
    utility->fetcher = fetcher_with(how.wrap, state);
  }
  return (Stack){ client, utility, rootctx };
}

// The context of a call on a point, NULL for none.
FH Context* called(Context* rootctx, voxgig_value* point) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.point = point;
  return make_context_util(cs, rootctx);
}

FH Context* call_of(Stack stack) { return called(stack.rootctx, NULL); }

// What the client masks in every call.
FH const char* kept(Stack stack) { return voxgig_jsonify(getp(stack.rootctx->cleancfg, "values"), NULL); }

// An API request on a point, as the pipeline hands one to the transport.
FH Answer asked(Stack stack, voxgig_value* point, const char* url) {
  Answer out = { NULL, NULL };
  out.value = utility_fetch(stack.utility, called(stack.rootctx, point), url,
    cmap(2, "method", v_str("GET"), "headers", api_headers()), &out.err);
  return out;
}

FH Answer bare(Context* ctx, const char* url, voxgig_value* given) {
  Answer out = { NULL, NULL };
  out.value = bare_request(ctx, url, given, &out.err);
  return out;
}

FH int signatures(Stack stack) {
  for (size_t i = 0; i < stack.client->features_len; i++) {
    Feature* f = stack.client->features[i];
    if (same_text(f->vt->name(f), "hmac")) return (int)fh_track_int(f, "signed");
  }
  return 0;
}

FH void add_feature(Case* how, const char* name, voxgig_value* options) {
  how->features[how->nfeatures++] = (FhFeat){ make_feature(name), options };
}

// The secrets feature's options, whose chain reads the signing key off the
// client's, exchanging its refresh token on these statuses.
FH voxgig_value* refreshing(voxgig_value* statuses) {
  return cmap(1, "exchange", cmap(4, "active", v_bool(true), "url", v_str(textf("%s/token", API)),
    "statuses", statuses, "refresh", v_str(REFRESH)));
}

FH voxgig_value* server_at(const char* url) { return cmap(1, "url", v_str(url)); }

FH voxgig_value* servers_of(voxgig_value* list) { return cmap(1, "servers", list); }

// A point that declares a server on an origin of its own.
FH voxgig_value* declaring(const char* server) {
  return servers_of(clist(1, server_at(textf("%s/api/2.0", server))));
}

#endif // PROJECTNAME_TEST_ORIGIN_H
